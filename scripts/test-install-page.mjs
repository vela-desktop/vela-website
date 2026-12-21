// Check what Copy gives readers after Astro renders and highlights the commands.
// Bash only parses these snippets. Nothing on the page gets executed.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';

const page = readFileSync('dist/install/index.html', 'utf8');
const blocks = [...page.matchAll(/<pre\b[^>]*data-language="(?:sh|bash)"[^>]*><code>([\s\S]*?)<\/code>/g)]
  .map(([, html]) => html.replace(/<[^>]+>/g, '')
    .replace(/&#x([\da-f]+);/gi, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(Number(dec)))
    .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'").replaceAll('&amp;', '&').trim());

const quick = blocks.find((code) => code.includes('https://velade.org/install.sh'));
assert.ok(quick, 'Missing the one-line installer');
assert.match(quick, /^bash -o pipefail -c 'curl .* \| bash'$/, 'A failed curl must fail the pipeline');
assert.ok(blocks.some((code) => code.includes('vela-update --check')), 'Missing the update check');

for (const code of blocks) {
  execFileSync('bash', ['-n', '-c', code], { stdio: ['ignore', 'inherit', 'inherit'] });
  const commands = code.replace(/(^|\s)#.*$/gm, '').replace(/\\\n/g, ' ').trim();
  const updates = commands.match(/(?:^|[\s/])vela-update(?=\s|$)/g) ?? [];
  assert.ok(updates.length <= 1, 'Separate the updater actions into different Copy blocks\n' + code);
  assert.doesNotMatch(commands, /vela-update\/packages\//, 'Use the updater for rollback');
  for (const line of commands.split('\n').slice(0, -1)) {
    if (/^\s*(git clone|cd|cmake)\s/.test(line)) {
      assert.match(line, /&&\s*$/, 'Stop on failure before running the next command\n' + code);
    }
  }
}
console.log('Checked %d command blocks on Install.', blocks.length);
