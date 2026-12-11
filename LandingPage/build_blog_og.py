"""Generate 1200x630 PNG social preview cards for Banana blog posts."""
from __future__ import annotations

import functools
from html import escape
import http.server
from pathlib import Path
import re
import socket
import threading

from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
SITE_DIR = HERE / "site"
OUT_DIR = SITE_DIR / "assets" / "img" / "blog"

CARDS: tuple[dict[str, str], ...] = (
    {
        "slug": "why-on-device-sft-lost-to-prompting",
        "kicker": "Engineering · Local email voice",
        "headline": "On-device LoRA lost to a prompt.",
        "stat": "Base won 11 to 2",
        "subline": "21 blind ratings · 100 held-out threads",
        "visual": "/assets/blog/why-on-device-sft-lost-to-prompting/why-sft-flipped.svg",
        "caption": "Head-to-head drafts · Gemma 4 26B",
    },
    {
        "slug": "fourteen-seconds-to-open-mail",
        "kicker": "Engineering · iPhone Mail launch",
        "headline": "Fourteen seconds to open Mail.",
        "stat": "Disk reads → 10 ms",
        "subline": "1.48 GB search log · SwiftUI now leads",
        "visual": "/assets/blog/fourteen-seconds-to-open-mail/mail-flames.svg",
        "caption": "iPhone 14 Pro · main-thread CPU samples",
    },
    {
        "slug": "building-my-own-agent-harness",
        "kicker": "Engineering · Email agent",
        "headline": "Unsafe replies, 33 → 1.",
        "stat": "237 real threads",
        "subline": "Pi Durable off the shelf · tools & context",
        "visual": "/assets/blog/building-my-own-agent-harness/ask-owner-iphone.png",
        "caption": "Ask instead of guess · iPhone, sample data",
    },
)


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _render_visual(site_path: str) -> str:
    asset = SITE_DIR / site_path.lstrip("/")
    if not asset.is_file():
        raise FileNotFoundError(f"Visual asset not found: {asset}")
    if asset.suffix == ".svg":
        svg = re.sub(r"<\?xml[^>]*\?>\s*", "", asset.read_text(encoding="utf-8")).strip()
        return f'<div class="visual-svg">{svg}</div>'
    return f'<img class="visual-img" src="{escape(site_path)}" alt="">'


def _card_html(card: dict[str, str]) -> str:
    visual_html = _render_visual(card["visual"])
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<style>
@font-face {{
  font-family: "IBM Plex Mono";
  font-weight: 400;
  font-display: swap;
  src: url("/assets/fonts/IBMPlexMono-400.woff2") format("woff2");
}}
@font-face {{
  font-family: "IBM Plex Mono";
  font-weight: 700;
  font-display: swap;
  src: url("/assets/fonts/IBMPlexMono-700.woff2") format("woff2");
}}
* {{ box-sizing: border-box; }}
html, body {{
  margin: 0;
  width: 1200px;
  height: 630px;
  overflow: hidden;
  background: #fbf6ea;
  color: #221d38;
  font-family: "IBM Plex Mono", ui-monospace, Menlo, monospace;
}}
.canvas {{
  width: 1200px;
  height: 630px;
  padding: 44px 52px;
  display: grid;
  grid-template-columns: 452px 1fr;
  column-gap: 40px;
  align-items: center;
}}
.left {{
  height: 100%;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
}}
.brand {{
  display: inline-flex;
  align-items: center;
  gap: 14px;
  font-size: 28px;
  font-weight: 700;
  letter-spacing: -0.02em;
}}
.brand img {{
  width: 44px;
  height: 44px;
  display: block;
  border-radius: 10px;
}}
.copy {{
  display: flex;
  flex-direction: column;
  gap: 18px;
}}
.kicker {{
  font-size: 17px;
  color: #625a78;
  line-height: 1.3;
}}
h1 {{
  margin: 0;
  font-size: 46px;
  font-weight: 700;
  line-height: 1.08;
  letter-spacing: -0.04em;
}}
.stat {{
  font-size: 31px;
  font-weight: 700;
  line-height: 1.15;
  letter-spacing: -0.03em;
}}
.subline {{
  font-size: 17px;
  color: #625a78;
  line-height: 1.45;
}}
.domain {{
  font-size: 17px;
  color: #625a78;
}}
.right {{
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  justify-content: center;
  gap: 12px;
}}
.frame {{
  width: 100%;
  background: #fbf6ea;
  border: 2.5px solid #221d38;
  border-radius: 14px;
  box-shadow: 7px 7px 0 #ffd84a;
  overflow: hidden;
  padding: 0;
}}
.visual-svg svg {{
  display: block;
  width: 100%;
  height: auto;
  max-height: 455px;
}}
.visual-img {{
  display: block;
  width: 100%;
  height: auto;
  max-height: 445px;
  object-fit: contain;
  border-radius: 8px;
}}
.caption {{
  font-size: 14px;
  color: #625a78;
}}
</style>
</head>
<body>
<div class="canvas">
  <div class="left">
    <div class="brand"><img src="/assets/img/mark-192.webp" width="44" height="44" alt="">Banana</div>
    <div class="copy">
      <div class="kicker">{escape(card["kicker"])}</div>
      <h1>{escape(card["headline"])}</h1>
      <div class="stat">{escape(card["stat"])}</div>
      <div class="subline">{escape(card["subline"])}</div>
    </div>
    <div class="domain">bananatheapp.com</div>
  </div>
  <div class="right">
    <div class="frame">{visual_html}</div>
    <div class="caption">{escape(card["caption"])}</div>
  </div>
</div>
</body>
</html>
"""


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    port = _free_port()
    handler = functools.partial(_QuietHandler, directory=str(SITE_DIR))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{port}"
    temp_pages: list[Path] = []

    try:
        with sync_playwright() as p:
            browser = p.chromium.launch(headless=True)
            context = browser.new_context(viewport={"width": 1200, "height": 630}, device_scale_factor=1)
            for card in CARDS:
                slug = card["slug"]
                temp_path = SITE_DIR / f".og-render-{slug}.html"
                temp_path.write_text(_card_html(card), encoding="utf-8")
                temp_pages.append(temp_path)

                page = context.new_page()
                page.goto(f"{base}/{temp_path.name}", wait_until="networkidle")
                page.evaluate("() => document.fonts.ready")
                page.evaluate("() => Promise.all([...document.images].map(i => i.decode().catch(() => {})))")
                out_path = OUT_DIR / f"{slug}-og.png"
                page.screenshot(path=str(out_path))
                page.close()
                print(f"Wrote {out_path} ({out_path.stat().st_size} bytes)")
            context.close()
            browser.close()
    finally:
        for temp_path in temp_pages:
            temp_path.unlink(missing_ok=True)
        server.shutdown()


if __name__ == "__main__":
    main()
