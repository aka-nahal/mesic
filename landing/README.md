# Mesic landing page

A static site served by a Cloudflare Worker (Workers static assets, no server code).

```
landing/
  wrangler.toml      Worker config: serves ./public, 404.html for unknown paths
  public/
    index.html       the page
    style.css        styles
    main.js          scroll reveal, install tabs, copy buttons
    404.html         not-found page
    _headers         security and cache headers
    favicon.svg
    img/             original SVG characters (mascot, friend, stickers)
```

## Preview locally

```sh
cd landing
npx wrangler dev        # http://localhost:8787
```

Any static server works too, e.g. `python3 -m http.server -d public`.

## Deploy

```sh
cd landing
npx wrangler login      # once, opens the browser
npx wrangler deploy
```

It deploys as the `mesic-landing` Worker on `*.workers.dev`. To use your own domain, add a
custom domain to the Worker in the Cloudflare dashboard (Workers & Pages → mesic-landing →
Settings → Domains & Routes). No account ID or token is stored in this folder: wrangler uses
your login, or `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID` in CI.

## Art

The characters in `public/img/` are original SVG drawings made for this page (no copied or
generated art). Each one is a plain `<img>`, so you can swap any file for your own artwork
with the same name. Their small animations (blink, head bob, spinning record) live inside the
SVG and stop when the visitor prefers reduced motion.

## Screenshots

The "A look inside" section uses drawn placeholders. To use real screenshots, put them in
`public/img/` and replace each `<div class="mock ...">` in `index.html` with
`<img src="/img/name.png" alt="...">`.
