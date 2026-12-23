# Mesic landing page

A static site served by a Cloudflare Worker (Workers static assets, no server code).

```
landing/
  docs/              docs page sources, one file per page (edit these)
  scripts/build-docs.py  wraps them into public/docs/ (shared header, sidebar, footer)
  wrangler.toml      Worker config: serves ./public, 404.html for unknown paths, custom domain
  public/
    index.html       the page
    style.css        styles (desktop sizes are written against 1440px and scale with the window)
    main.js          motion (GSAP + ScrollTrigger + SplitText + Lenis) and tabs / rail state
    docs/            generated docs pages (/docs/, /docs/<page>/) and docs.js; see below
    404.html         not-found page (uses style.css)
    _headers         security and cache headers
    favicon.svg
    fonts/           self-hosted fonts and their licences
    vendor/          pinned third-party scripts and their licences
    img/             image slots (WebP, see below)
    img/share.jpg    1200x630 preview image for shared links (og:image)
    img/docs/        admin panel and app screenshots, shared with the repo README
```

## Preview locally

```sh
cd landing
npx wrangler dev --port 8790      # http://127.0.0.1:8790
```

Any static server works too, e.g. `python3 -m http.server -d public`.

## Docs

The docs at `/docs/` are written in `docs/<page>.html`: a header comment with `title:` and
`description:`, then `<section id="..."><h2>...</h2>...</section>` blocks. The page list and
sidebar order are in `NAV` in `scripts/build-docs.py`. After editing, run

```sh
python3 landing/scripts/build-docs.py
```

and commit the regenerated `public/docs/`. The script fails on a page missing from `NAV`, a
duplicate id, or a link to a docs page or section that doesn't exist. `public/docs/docs.js`
highlights the current section and sends old one-page anchors (`/docs/#docker`...) to their
new pages.

## Deploy

Pushing to `main` deploys automatically: Cloudflare Workers Builds watches `landing/` on
`main` (trigger "Deploy main", root directory `landing`, deploy command `npx wrangler deploy`).
Build logs are in the Cloudflare dashboard under Workers & Pages → mesic-landing → Builds.

To deploy by hand instead:

```sh
cd landing
npx wrangler login      # once, opens the browser
npx wrangler deploy
```

It deploys as the `mesic-landing` Worker on `mesic.lonedetective.moe` (see `wrangler.toml`).
No account ID or token is stored in this folder: wrangler uses your login, or
`CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID` in CI.

## Motion

- The hero is pinned for 495px on desktop: the title shrinks and fades word by word, and a
  wordmark scales down into the logo. Header fades in at ~480px, the section rail at ~380px.
- Headings reveal line by line from a mask, scrubbed with scroll. Images and cards fade in and out.
- A fixed deep-pink layer fades in behind the five feature articles and out before the demo panel.
- The self-host section has a 900px sticky frame pinned for 4,680px: the card track rises, then
  runs sideways (also pinned on phones).
- Loops: hero wordmark drift (42s), use-case marquee rows (65s, opposite directions) and card
  float (7-8s), letter rows that drift with scroll, a lyric line that moves on every 2.2s.
- `prefers-reduced-motion: reduce`: no Lenis, no GSAP, no pins, scrubs or loops; the page is a
  plain stacked layout. If the scripts fail to load, the same static layout is used.

## Third-party files

| File | Version | Licence |
|---|---|---|
| `vendor/gsap.min.js`, `vendor/ScrollTrigger.min.js`, `vendor/SplitText.min.js` | GSAP 3.14.2 | GSAP Standard "no charge" licence (not MIT): https://gsap.com/standard-license, see `vendor/LICENSE-gsap.txt` |
| `vendor/lenis.min.js` | Lenis 1.3.30 | MIT, `vendor/LICENSE-lenis.txt` |
| `fonts/figtree-latin.woff2` | Figtree (variable, 400-900, latin) | SIL OFL 1.1, `fonts/OFL-figtree.txt` |
| `fonts/great-vibes-latin-400.woff2` | Great Vibes 400 (@fontsource/great-vibes 5.2.5) | SIL OFL 1.1, `fonts/OFL-great-vibes.txt` |

All were downloaded from cdn.jsdelivr.net at the pinned versions. To update one, download the
new file to the same path and change the version here.

## Colours

Pink only. `--primary #d42a6c` (headings, buttons), `--pink-text #c0215e` (labels),
`--sea #b01e58` (deep pink grounds; white text on it is 6.6:1), `--tint #fbd7e5`,
`--mist #fdeaf2`, `--frost #fef3f7`, accent `--peach #ffd3bf`, plus warm neutrals
(`--ink #33121f`, `--muted #6f5560`).

## Image slots

Every image is `public/img/<slot>.webp`. To swap one, replace the file with your own image of the
same aspect ratio (any format: change the `src` extension in `index.html` if it is not WebP). The
box size is fixed in CSS, so a different file still fits. Cut-outs are saved on a transparent
canvas of the slot's ratio with the figure standing on the bottom edge.
"Cut-out" means the reference design uses a transparent PNG/WebP (a subject with no background);
"rectangle" means a full, opaque image.

| Slot file | Where | Size (px) | Type |
|---|---|---|---|
| `hero.webp` | Hero, centre, above the drifting wordmark | 772 x 1008 | cut-out |
| `intro.webp` | "What makes Mesic different?", under the text | 670 x 851 | cut-out |
| `stream-1.webp` ... `stream-4.webp` | Fast streaming, four circles (cropped round) | 248 x 248 | rectangle |
| `lyrics-stage.webp` | Synced lyrics, large image on the right | 873 x 1309 | cut-out |
| `lyrics-thumb-1.webp` ... `lyrics-thumb-7.webp` | Synced lyrics, row of seven small images | 144 x 216 | cut-out |
| `together-a.webp` | Listen together, lower tilted photo | 322 x 398 | rectangle |
| `together-b.webp` | Listen together, left tilted photo | 365 x 437 | rectangle |
| `together-c.webp` | Listen together, top tilted photo | 324 x 399 | rectangle |
| `now-playing.webp` | Offline downloads, cover in the peach player card | 274 x 281 | rectangle |
| `apps.webp` | Apps, above the tabbed panel (overlaps its top) | 1152 x 864 | cut-out |
| `use-cases.webp` | Use cases, centre of the card orbit (floats) | 807 x 606 | cut-out |
| `self-host-1.webp` | Self-host card track, third card | 588 x 648 | rectangle |
| `self-host-2.webp` | Self-host card track, fifth card (peach ground) | 588 x 648 | rectangle |
| `download.webp` | Download section, left column (shown at 1.14x) | 658 x 1152 | cut-out |
