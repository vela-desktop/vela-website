#!/usr/bin/env node
// Announce new journal entries on Discord and Matrix, once they are live.
//
//   node scripts/announce.mjs [--dry-run]
//
// Run by deploy/autodeploy.sh after every check. It reads the live site's
// English feed, so every link already works. Each channel keeps its own history
// in $ANNOUNCE_STATE (default ~/announced), so a failed post is retried on
// the next run without posting twice to the other channel.
//
// Configuration, from the environment (deploy/systemd: EnvironmentFile):
//   DISCORD_WEBHOOK_URL    a channel's webhook (Channel settings → Integrations)
//   MATRIX_HOMESERVER      e.g. https://matrix.velade.org
//   MATRIX_ACCESS_TOKEN    of the account that posts, already in the room
//   MATRIX_ROOM            a room ID (!abc:velade.org) or alias (#news:velade.org)
// A channel without its settings is skipped.
//
// The first run, with no state file, only records the entries that exist,
// so the journal's back catalogue is never posted. Entries published more
// than MAX_AGE_DAYS ago are never announced either.
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const SITE = process.env.DEPLOY_PATH ? join(process.env.DEPLOY_PATH, 'current') : '/var/www/velade.org/current';
const STATE = process.env.ANNOUNCE_STATE || join(homedir(), 'announced');
const MAX_AGE_DAYS = 14;
const DRY_RUN = process.argv.includes('--dry-run');

const decode = (text) =>
  text
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&amp;/g, '&');

/** The items of a feed the site builds (src/lib/feed.ts). */
function readFeed() {
  const file = join(SITE, 'rss.xml');
  if (!existsSync(file)) return [];
  const xml = readFileSync(file, 'utf8');
  return [...xml.matchAll(/<item>([\s\S]*?)<\/item>/g)].map(([, item]) => {
    const field = (name) => decode(item.match(new RegExp(`<${name}>([\\s\\S]*?)</${name}>`))?.[1] ?? '').trim();
    const link = field('link');
    return {
      title: field('title'),
      description: field('description'),
      link,
      published: new Date(field('pubDate')),
    };
  });
}

function loadState() {
  if (!existsSync(STATE)) return null;
  return new Set(readFileSync(STATE, 'utf8').split('\n').filter(Boolean));
}

function saveState(state) {
  if (DRY_RUN) return;
  writeFileSync(STATE, [...state].sort().join('\n') + '\n');
}

function message(entry) {
  return `New on the Vela blog: ${entry.title}\n${entry.description}\n${entry.link}`;
}

function discordMessage(entry) {
  // Only the explicit prefix should ping, even if the feed mentions @here or @everyone.
  return `@everyone\n${message(entry).replace(/@(everyone|here)/gi, '@\u200b$1')}`;
}

function matrixHtml(entry) {
  const escape = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  return `New on the Vela blog: <a href="${entry.link}"><b>${escape(entry.title)}</b></a><br>${escape(entry.description)}`;
}

async function check(response, what) {
  if (!response.ok) throw new Error(`${what}: ${response.status} ${(await response.text()).slice(0, 200)}`);
}

const channels = {
  discord: process.env.DISCORD_WEBHOOK_URL && {
    format: discordMessage,
    async post(text) {
      const response = await fetch(process.env.DISCORD_WEBHOOK_URL, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ content: text, allowed_mentions: { parse: ['everyone'] } }),
        signal: AbortSignal.timeout(15_000),
      });
      await check(response, 'Discord');
    },
  },
  matrix: process.env.MATRIX_HOMESERVER &&
    process.env.MATRIX_ACCESS_TOKEN &&
    process.env.MATRIX_ROOM && {
      format: message,
      async post(text, entry) {
        const server = process.env.MATRIX_HOMESERVER.replace(/\/$/, '');
        const auth = { Authorization: `Bearer ${process.env.MATRIX_ACCESS_TOKEN}` };
        let room = process.env.MATRIX_ROOM;
        if (room.startsWith('#')) {
          const response = await fetch(`${server}/_matrix/client/v3/directory/room/${encodeURIComponent(room)}`, {
            headers: auth,
            signal: AbortSignal.timeout(15_000),
          });
          await check(response, `Matrix alias ${room}`);
          room = (await response.json()).room_id;
        }
        const html = matrixHtml(entry);
        // The same transaction ID for the same entry: if a run dies after the
        // homeserver got the message, the retry doesn't post it again.
        const txn = createHash('sha256').update(entry.link).digest('hex').slice(0, 32);
        const response = await fetch(
          `${server}/_matrix/client/v3/rooms/${encodeURIComponent(room)}/send/m.room.message/${txn}`,
          {
            method: 'PUT',
            headers: { ...auth, 'Content-Type': 'application/json' },
            body: JSON.stringify({ msgtype: 'm.notice', body: text, format: 'org.matrix.custom.html', formatted_body: html }),
            signal: AbortSignal.timeout(15_000),
          },
        );
        await check(response, 'Matrix');
      },
    },
};

async function main() {
  const entries = readFeed();
  if (entries.length === 0) {
    console.log(`announce: no feed at ${SITE}; nothing to do.`);
    return;
  }

  let state = loadState();
  if (state === null) {
    state = new Set(Object.keys(channels).flatMap((name) => entries.map((entry) => `${name} ${entry.link}`)));
    saveState(state);
    console.log(`announce: first run; recorded ${entries.length} existing entries without posting them.`);
    return;
  }

  const oldest = Date.now() - MAX_AGE_DAYS * 86_400_000;
  let failed = false;
  for (const [name, channel] of Object.entries(channels)) {
    if (!channel) {
      // A channel set up later starts from then on, not with the entries it missed.
      for (const entry of entries) state.add(`${name} ${entry.link}`);
      saveState(state);
      continue;
    }
    // Oldest first, so a day with two entries posts them in order.
    for (const entry of [...entries].reverse()) {
      const key = `${name} ${entry.link}`;
      if (state.has(key) || entry.published.valueOf() < oldest) continue;
      const text = channel.format(entry);
      if (DRY_RUN) {
        console.log(`announce (dry run): ${name} ← ${text.replace(/\n/g, ' | ')}`);
        continue;
      }
      try {
        await channel.post(text, entry);
        state.add(key);
        saveState(state);
        console.log(`announce: posted "${entry.title}" to ${name}.`);
      } catch (error) {
        failed = true;
        console.error(`announce: ${name}: ${error.message}; will try again on the next run.`);
        break;
      }
    }
  }
  process.exitCode = failed ? 1 : 0;
}

await main();
