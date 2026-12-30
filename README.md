# velade.org

The website of [Vela](https://github.com/vela-desktop/vela), a modern Linux desktop
environment: a product presentation and a development journal, built with
[Astro](https://astro.build/) as a fully static site and served by Apache.

## Develop

Requires Node.js 22.12 or newer.

```sh
npm install
npm run dev          # http://localhost:4321, drafts included
npm run build        # type-check and build to dist/ (drafts excluded)
bash scripts/test-install.sh  # offline tests of the built installer
node scripts/test-install-page.mjs  # check the commands readers copy
npm run preview      # serve dist/ locally
```

The *What's new* page, the *Releases* pages (`/releases/`, one per version, with
the notes written on GitHub) and the latest Beta release on *Install* are read from the
GitHub API at build time (`src/lib/vela.ts`). Without network access the build
still succeeds and those parts point to GitHub instead; set `GITHUB_TOKEN` to
raise the API rate limit.

Astro generates `/install.sh` from `src/lib/install.sh`. The command on Install
and the homepage points at the local script in `npm run dev` on loopback.
Static builds, including `npm run preview`, show the production command.
The installer asks for Beta or Experimental before making changes. Both
the installer and manual steps use the same release tag and Cosign checksums
for Beta on supported distributions. When GitHub is unavailable at build time,
the v0.2.0 updater still finds the latest Beta at install time. Experimental
starts from `main`. On unsupported distributions, the user must type an
available target before any changes. Both channels then use the updater from
`main` because older tags lack `--allow-unsupported`. Beta still verifies the
signed release package.

Before any downloads or `sudo`, the installer checks for `vela` and `vela-git`
in every available package database. It stops if another package manager
owns either package or both channels are installed. Extra tools alone don't
change the target. The installer checks again after confirmation and after
cloning Vela. It passes the original package name (or `none`) in
`VELA_EXPECTED_PACKAGE` so current updaters can check it under the update
lock. Older tagged updaters lack this last check.

On unsupported systems, repeat the choice for each update.
For a rollback, run the updater from a current checkout of `main` with the
same target and an explicit tag or commit.

The tests simulate the package managers, downloads and updater without sudo.

## Writing for the journal

Entries live in `src/content/blog/`. Either a single file, or a folder with the
entry and its images together:

```
src/content/blog/frame-clock.md              → /blog/frame-clock/
src/content/blog/frame-clock/index.md        → /blog/frame-clock/  (images alongside)
```

Front matter:

```yaml
---
title: "How the frame clock learns latency"     # required
seoTitle: "How Vela's frame clock learns latency"  # optional; the whole <title> in search results
description: "One or two sentences for lists, feeds and previews."   # required; under ~155 characters
pubDate: 2026-10-20T18:30:00+02:00               # required; the time orders entries published the same day
updatedDate: 2026-10-24                          # optional
draft: true                                      # optional; drafts never reach production
cover: ./cover.webp                              # optional, relative to the entry
coverAlt: "What the cover shows"                 # required when cover is set
tags: ["Renderer", "Wayland"]                    # optional
release: "0.2.0"                                 # optional; the version it announces, linked from /releases/0.2.0/
---
```

- Search results show the page title as `<title> — Vela, Linux desktop`. When
  that still doesn't say what the entry is about ("On customization"), set
  `seoTitle` to a complete title instead, with the words people search for.
  Social previews keep `title`.
- Drafts are visible in `npm run dev` with a *Draft* badge. Production builds
  leave them out of pages, the journal index, the RSS feed and the sitemap.
- Entries without a cover get a generated one cut from Vela's wallpaper, and a
  matching social preview image with the title (`src/lib/og.ts`).
- Use `.mdx` when an entry needs components. `src/components/mdx/` provides
  `Figure` (optimized image with caption; `width="content" | "wide" | "full"`),
  `Aside` (a set-apart note) and `BarChart` (benchmarks and comparisons: up to
  three series, drawn at build time, with the data as a table underneath; put
  Vela first so it keeps its color, and say how it was measured in `source`).
  The draft `formatting-reference.mdx` shows every component.
- Math is TeX: `$…$` inline, `$$` on the lines before and after a display
  formula. It becomes MathML at build time (KaTeX, `src/lib/markdown-plugins.mjs`),
  so pages load no math script or fonts. Keep plain numbers as text (`4×`, `125%`):
  as math they get operator spacing and lose the weight of bold text around them.
  A literal dollar sign is `\$`.
- `src/content/blog/formatting-reference.mdx` is a draft showing every supported
  element. It stays a draft; use it as a template.

The build fails on invalid front matter, so mistakes are caught before publishing.

Every entry ends with entries on the same topics (most tags in common, then
the newest, leaving out the pager's two), a link to the Matrix space and a
button that copies its address. The journal index has a search field: after
the build, Pagefind indexes the entries (`src/lib/pagefind.mjs`) into
`dist/pagefind/`, one index per language, and the field loads it on first use.
It only works on a built site (`npm run build && npm run preview`), not in
`astro dev`, and stays hidden without JavaScript.

### Translations

An entry can also be published in another language. The translation goes in
`src/content/translations/<lang>/`, named like the original:

```
src/content/blog/frame-clock.mdx                  → /blog/frame-clock/
src/content/translations/it/frame-clock.mdx       → /it/blog/frame-clock/
```

Its front matter is `title`, `description` and `pubDate`, plus optionally
`seoTitle`, `updatedDate`, `draft` and `coverAlt`; tags and cover come from the
original. The two pages link to each other ("Leggi in italiano" / "Read in
English") and declare each other with `hreflang`, in the sitemap too. A
translation has its own social preview image. Each language with at least one
translation also gets its own journal index (`/it/blog/`, which says how many
entries are only in English), topic pages (`/it/blog/topics/<tag>/`) and RSS
feed (`/it/rss.xml`); tag names can be translated with `tagName()` in
`src/lib/i18n.ts`, while their URLs stay the English slug. When the original
changes, update the translation and set its `updatedDate`.

Languages are listed in `src/lib/i18n.ts`, with the words around an entry
(byline, dates, pager, index, search) in each; a new one also needs adding to the sitemap's
`i18n` option in `astro.config.mjs`. A translation in a language not listed
there, or of an entry that doesn't exist, fails the build. A draft translation
(`draft: true`) can be written first and waits for its original.

## Project layout

```
astro.config.mjs        site URL, fonts, Markdown pipeline, integrations
src/consts.ts           site metadata, links, supported GPUs and distributions,
                        the pinned Cosign release, roadmap list
src/lib/i18n.ts         journal languages and the words around an entry in each
src/styles/             tokens.css (design tokens), global.css, prose.css
src/components/home/    the five homepage chapters
src/components/journal/ journal layouts: index, topic page, search, feature, card,
                        row, cover, empty state
src/layouts/            Base (every page), Page (Markdown pages), Article (journal entries)
src/pages/              routes: /, /blog/, /blog/<entry>/, /blog/topics/<tag>/, the
                        same under /<lang>/, /changes/, /install/, /faq/, /privacy/,
                        /rss.xml, /<lang>/rss.xml, /robots.txt, 404
src/assets/             screenshots, brand artwork, fonts
.github/workflows/      CI: type-check, build, link check, Lighthouse on desktop and
                        mobile (lighthouserc.json, lighthouserc.mobile.json)
deploy/apache/          production Apache virtual host
deploy/nginx/           equivalent Nginx configuration (alternative)
scripts/deploy.sh       build and publish a release
docs/                   design.md, deployment.md
```

To change typefaces, see *Typography is meant to change* in
[docs/design.md](docs/design.md).

## Deploy

The site is plain static files behind Nginx Proxy Manager Plus and Apache on a
Debian VM — no Node.js at runtime. Everything is described in
[docs/deployment.md](docs/deployment.md); once the VM is prepared:

```sh
DEPLOY_HOST=deploy@<vm-address> scripts/deploy.sh
```

## Assets and licenses

- Screenshots, the Vela logo and the wallpaper come from the
  [Vela repository](https://github.com/vela-desktop/vela) and are licensed under
  GPL-3.0-or-later. Website-specific crops and the corrected wallpaper copy are
  described in [docs/design.md](docs/design.md#assets).
- Fonts are licensed under the SIL Open Font License 1.1; the license texts are in
  `src/assets/fonts/`: Instrument Sans, Newsreader, JetBrains Mono.
