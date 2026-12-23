#!/usr/bin/env python3
"""Builds the docs pages: landing/docs/<slug>.html -> landing/public/docs/<slug>/index.html.

Each source file starts with a comment holding `title:` and `description:` lines, followed by the
page body: <section id="..."><h2>...</h2>...</section> blocks (the first may hold an <h1>). This
script wraps every page in the shared header, sidebar (all pages, plus the sections of the current
page, taken from its <h2>s), previous/next links and footer. The output is committed, so the site
needs no build step: run this after editing a source file.

    python3 landing/scripts/build-docs.py
"""
import html
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "docs"
OUT = ROOT / "public" / "docs"
SITE = "https://mesic.lonedetective.moe"

# (group, [(slug, sidebar label)]). The slug "index" is /docs/ itself.
NAV = [
    ("Get started", [
        ("index", "Overview"),
        ("install", "Install the server"),
        ("first-steps", "First steps"),
    ]),
    ("Listen", [
        ("apps", "Mesic app"),
        ("web-player", "Web player"),
        ("offline", "Offline & downloads"),
        ("playlists", "Playlists & discovery"),
        ("social", "Friends & listening together"),
    ]),
    ("Manage", [
        ("library", "Your library"),
        ("admin", "Admin panel"),
        ("maintenance", "Updates & backups"),
    ]),
    ("Reference", [
        ("configuration", "Configuration"),
        ("subsonic", "Subsonic apps"),
        ("api", "APIs"),
        ("security", "Security & privacy"),
        ("troubleshooting", "Troubleshooting"),
        ("development", "Development"),
    ]),
]

PAGES = [(slug, label) for _, items in NAV for slug, label in items]


def href(slug: str) -> str:
    return "/docs/" if slug == "index" else f"/docs/{slug}/"


def strip_tags(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", s)).strip()


def parse(path: Path):
    text = path.read_text(encoding="utf-8")
    m = re.match(r"\s*<!--(.*?)-->\s*", text, re.S)
    if not m:
        sys.exit(f"{path}: missing the header comment")
    meta = {}
    for line in m.group(1).strip().splitlines():
        k, _, v = line.partition(":")
        meta[k.strip()] = v.strip()
    for k in ("title", "description"):
        if not meta.get(k):
            sys.exit(f"{path}: header needs `{k}:`")
    body = text[m.end():].rstrip() + "\n"
    sections = []
    for sm in re.finditer(r'<section id="([^"]+)">\s*(?:<p class="eyebrow[^"]*">.*?</p>\s*)?<h([12])>(.*?)</h\2>', body, re.S):
        if sm.group(2) == "2":  # the <h1> section is the page itself
            sections.append((sm.group(1), strip_tags(re.sub(r'<span class="doc-tag">.*?</span>', "", sm.group(3)))))
    ids = re.findall(r'\sid="([^"]+)"', body)
    dup = {i for i in ids if ids.count(i) > 1}
    if dup:
        sys.exit(f"{path}: duplicate ids {sorted(dup)}")
    return meta, body, sections


def sidebar(cur: str, sections) -> str:
    out = ['<nav class="doc-toc" id="doc-toc" aria-label="Docs">']
    for group, items in NAV:
        out.append(f'  <p class="doc-toc-group">{html.escape(group)}</p>')
        out.append('  <ol role="list">')
        for slug, label in items:
            if slug == cur:
                out.append(f'    <li class="is-cur"><a href="{href(slug)}" aria-current="page">{html.escape(label)}</a>')
                if sections:
                    out.append('      <ol class="doc-toc-sub" role="list">')
                    for sid, title in sections:
                        out.append(f'        <li><a href="#{sid}">{html.escape(title)}</a></li>')
                    out.append("      </ol>")
                out.append("    </li>")
            else:
                out.append(f'    <li><a href="{href(slug)}">{html.escape(label)}</a></li>')
        out.append("  </ol>")
    out.append("</nav>")
    return "\n".join(out)


def pager(cur: str) -> str:
    i = [s for s, _ in PAGES].index(cur)
    parts = ['<nav class="doc-pager" aria-label="Previous and next page">']
    if i > 0:
        s, label = PAGES[i - 1]
        parts.append(f'  <a class="doc-prev" href="{href(s)}"><small>Previous</small>{html.escape(label)}</a>')
    if i + 1 < len(PAGES):
        s, label = PAGES[i + 1]
        parts.append(f'  <a class="doc-next" href="{href(s)}"><small>Next</small>{html.escape(label)}</a>')
    parts.append("</nav>")
    return "\n".join(parts)


TEMPLATE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title_full}</title>
<meta name="description" content="{description}">
<meta name="theme-color" content="#d42a6c">
<meta property="og:title" content="{title_full}">
<meta property="og:description" content="{description}">
<meta property="og:type" content="website">
<meta property="og:url" content="{url}">
<meta property="og:image" content="https://mesic.lonedetective.moe/img/share.jpg">
<meta name="twitter:card" content="summary_large_image">
<link rel="canonical" href="{url}">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="preload" href="/fonts/figtree-latin.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="/style.css">
</head>
<body class="docs-page">
<!-- Generated by landing/scripts/build-docs.py from landing/docs/{slug}.html. Edit that file, not this one. -->

<a class="skip" href="#main">Skip to content</a>

<header class="nav">
  <a class="logo" href="/" aria-label="Mesic home">
    <svg class="mark" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16"/><rect class="b" x="15" y="22" width="8" height="24" rx="4"/><rect class="b" x="28" y="12" width="8" height="40" rx="4"/><rect class="b" x="41" y="25" width="8" height="15" rx="4"/></svg>
    <span>Mesic</span>
  </a>
  <nav class="nav-right" aria-label="Main">
    <a class="nav-text nav-gh" href="https://github.com/aka-nahal/mesic" rel="noopener">GitHub</a>
    <span class="nav-sep" aria-hidden="true"></span>
    <a class="nav-text" href="/docs/" aria-current="page">Docs</a>
    <a class="pill pill-ghost" href="/#self-host">Self-host</a>
    <a class="pill pill-primary" href="/#download">Download</a>
  </nav>
</header>

<div class="docs">
<button class="doc-menu-btn" type="button" aria-expanded="false" aria-controls="doc-toc" hidden>Docs menu</button>
{sidebar}

  <main class="doc-body" id="main">
{body}
{pager}
  </main>
</div>

<footer class="foot">
  <div class="foot-in">
    <div class="foot-bottom">
      <p>Made by <a href="https://lonedetective.moe" rel="noopener">Lone Detective</a> (<a href="https://github.com/aka-nahal" rel="noopener">GitHub</a>) · Design by <a href="https://github.com/YashitaRathi" rel="noopener">YashitaRathi</a></p>
      <nav aria-label="Legal">
        <a href="https://github.com/aka-nahal/mesic/blob/main/landing/docs/{slug}.html" rel="noopener">Edit this page</a>
        <a href="https://github.com/aka-nahal/mesic/blob/main/LICENSE" rel="noopener">License</a>
        <a href="https://github.com/aka-nahal/mesic" rel="noopener">Source</a>
        <a href="#main">Back to top</a>
      </nav>
    </div>
  </div>
</footer>
<script src="/docs/docs.js" defer></script>
</body>
</html>
"""


def main():
    seen = set()
    for slug, _ in PAGES:
        src = SRC / f"{slug}.html"
        if not src.exists():
            sys.exit(f"missing {src}")
        meta, body, sections = parse(src)
        title_full = "Docs · Mesic" if slug == "index" else f"{meta['title']} · Mesic docs"
        page = TEMPLATE.format(
            title_full=html.escape(title_full),
            description=html.escape(meta["description"]),
            url=SITE + href(slug),
            slug=slug,
            sidebar=sidebar(slug, sections),
            body=body.rstrip(),
            pager=pager(slug),
        )
        dest = OUT / "index.html" if slug == "index" else OUT / slug / "index.html"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(page, encoding="utf-8")
        seen.add(src.name)
    extra = sorted(p.name for p in SRC.glob("*.html") if p.name not in seen)
    if extra:
        sys.exit(f"not in NAV: {extra}")
    # Internal links must point at a page (and, with a #fragment, at an id on it).
    ids = {}
    for slug, _ in PAGES:
        ids[href(slug)] = set(re.findall(r'\sid="([^"]+)"', (SRC / f"{slug}.html").read_text()))
    bad = []
    for slug, _ in PAGES:
        for link in re.findall(r'href="(/docs/[^"]*)"', (SRC / f"{slug}.html").read_text()):
            path, _, frag = link.partition("#")
            if path == "/docs/docs.js":
                continue
            if path not in ids or (frag and frag not in ids[path]):
                bad.append(f"{slug}: {link}")
        for frag in re.findall(r'href="#([^"]+)"', (SRC / f"{slug}.html").read_text()):
            if frag not in ids[href(slug)]:
                bad.append(f"{slug}: #{frag}")
    if bad:
        sys.exit("broken links:\n  " + "\n  ".join(bad))
    print(f"built {len(PAGES)} pages")


if __name__ == "__main__":
    main()
