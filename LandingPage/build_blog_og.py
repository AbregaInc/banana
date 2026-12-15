"""Generate minimal 1200x630 PNG social preview cards for Banana blog posts."""
from __future__ import annotations

import functools
from html import escape
import http.server
import os
from pathlib import Path
import socket
import threading

from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
SITE_DIR = HERE / "site"
OUT_DIR = SITE_DIR / "assets" / "img" / "blog"

VOICE_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 580 420" role="img" aria-label="LoRA vs Base wins">
<style>text{font-family:"IBM Plex Mono",ui-monospace,Menlo,monospace;fill:#221d38}.dim{fill:#625a78}.lg{font-size:21px;font-weight:700}.row{font-size:19px;font-weight:700}.bar{font-size:21px;font-weight:700;fill:#fbf6ea}.sm{font-size:17px;font-weight:700;fill:#fbf6ea}</style>
<rect width="580" height="420" fill="#fbf6ea"/>
<rect x="166" y="28" width="16" height="16" rx="3" fill="#d95926"/>
<text class="lg" x="190" y="44" fill="#d95926">LoRA</text>
<text class="lg dim" x="358" y="44" text-anchor="middle">50%</text>
<text class="lg" x="526" y="44" text-anchor="end" fill="#2a78d6">Base</text>
<rect x="534" y="28" width="16" height="16" rx="3" fill="#2a78d6"/>
<line x1="26" y1="64" x2="554" y2="64" stroke="#e6dccb" stroke-width="2"/>

<text class="row" x="26" y="124">Before</text>
<rect x="166" y="88" width="230.4" height="60" rx="5" fill="#d95926"/>
<rect x="396.4" y="88" width="153.6" height="60" rx="5" fill="#2a78d6"/>
<line x1="396.4" y1="88" x2="396.4" y2="148" stroke="#fbf6ea" stroke-width="3"/>
<text class="bar" x="281.2" y="125" text-anchor="middle">60%</text>
<text class="bar" x="473.2" y="125" text-anchor="middle">40%</text>

<text class="row" x="26" y="208">After</text>
<rect x="166" y="172" width="151.3" height="60" rx="5" fill="#d95926"/>
<rect x="317.3" y="172" width="232.7" height="60" rx="5" fill="#2a78d6"/>
<line x1="317.3" y1="172" x2="317.3" y2="232" stroke="#fbf6ea" stroke-width="3"/>
<text class="bar" x="241.6" y="209" text-anchor="middle">39%</text>
<text class="bar" x="433.6" y="209" text-anchor="middle">61%</text>

<line x1="358" y1="80" x2="358" y2="242" stroke="#221d38" stroke-opacity="0.4" stroke-width="2" stroke-dasharray="5 4"/>

<rect x="16" y="264" width="548" height="132" rx="10" fill="#fff2bc" stroke="#221d38" stroke-width="2"/>
<text class="lg" x="30" y="300">Blind ratings (21 emails)</text>
<text class="row" x="30" y="356">Owner</text>
<rect x="166" y="320" width="59.1" height="58" rx="5" fill="#d95926"/>
<rect x="225.1" y="320" width="324.9" height="58" rx="5" fill="#2a78d6"/>
<line x1="225.1" y1="320" x2="225.1" y2="378" stroke="#fff2bc" stroke-width="3"/>
<text class="sm" x="195.5" y="356" text-anchor="middle">15%</text>
<text class="bar" x="387.5" y="357" text-anchor="middle">85% (11 to 2)</text>
<line x1="358" y1="314" x2="358" y2="384" stroke="#221d38" stroke-opacity="0.4" stroke-width="2" stroke-dasharray="5 4"/>
</svg>"""

FLAMES_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 580 420" role="img" aria-label="iPhone Mail main-thread CPU samples">
<style>text{font-family:"IBM Plex Mono",ui-monospace,Menlo,monospace;fill:#221d38}.hdr{font-size:21px;font-weight:700}.sub{font-size:16px;fill:#625a78}.lbl{font-size:18px;font-weight:700}.sm{font-size:14px;font-weight:700}</style>
<rect width="580" height="420" fill="#fffaf1"/>
<text class="hdr" x="26" y="48">Selecting message · 47 samples</text>
<rect x="26" y="74" width="24" height="36" fill="#ed8a65" stroke="#fffaf1" stroke-width="2"/>
<text class="sub" x="58" y="98">CoreText · 2</text>
<rect x="26" y="112" width="382" height="42" fill="#f3aa70" stroke="#fffaf1" stroke-width="2"/>
<text class="lbl" x="38" y="139">AttributeGraph · 34</text>
<rect x="408" y="112" width="34" height="42" fill="#d99684" stroke="#fffaf1" stroke-width="2"/>
<text class="sm" x="425" y="138" text-anchor="middle">3</text>
<rect x="26" y="156" width="528" height="44" fill="#ffcc85" stroke="#fffaf1" stroke-width="2"/>
<text class="lbl" x="38" y="184">SwiftUI · 47</text>

<text class="hdr" x="26" y="256">Showing body · 15 samples</text>
<rect x="26" y="280" width="106" height="38" fill="#ed8a65" stroke="#fffaf1" stroke-width="2"/>
<text class="sm" x="36" y="304">CoreText</text>
<rect x="26" y="320" width="352" height="42" fill="#f3aa70" stroke="#fffaf1" stroke-width="2"/>
<text class="lbl" x="38" y="347">AttributeGraph · 10</text>
<rect x="378" y="320" width="70" height="42" fill="#ed8a65" stroke="#fffaf1" stroke-width="2"/>
<text class="sm" x="413" y="346" text-anchor="middle">CT · 2</text>
<rect x="26" y="364" width="528" height="44" fill="#ffcc85" stroke="#fffaf1" stroke-width="2"/>
<text class="lbl" x="38" y="392">SwiftUI · 15</text>
</svg>"""

FOUR_MODELS_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 580 420" role="img" aria-label="Four local models on 720 assistant tasks">
<style>text{font-family:"IBM Plex Mono",ui-monospace,Menlo,monospace;fill:#221d38}.dim{fill:#625a78}.lg{font-size:19px;font-weight:700}.row{font-size:17px;font-weight:700}.bar{font-size:16px;font-weight:700;fill:#fbf6ea}</style>
<rect width="580" height="420" fill="#fbf6ea"/>
<rect x="24" y="24" width="14" height="14" rx="3" fill="#d95926"/>
<text class="lg" x="46" y="38" fill="#d95926">Stock</text>
<rect x="140" y="24" width="14" height="14" rx="3" fill="#2a78d6"/>
<text class="lg" x="162" y="38" fill="#2a78d6">Halo post-trained</text>
<text class="row dim" x="481" y="38" text-anchor="middle">80.3% API</text>
<line x1="24" y1="56" x2="556" y2="56" stroke="#e6dccb" stroke-width="2"/>

<line x1="481" y1="62" x2="481" y2="322" stroke="#221d38" stroke-opacity="0.45" stroke-width="2" stroke-dasharray="5 4"/>

<text class="row" x="24" y="96">Ministral 14B</text>
<rect x="184" y="72" width="150.9" height="18" rx="4" fill="#d95926"/>
<rect x="184" y="93" width="361.6" height="24" rx="4" fill="#2a78d6"/>
<text class="bar" x="536" y="110" text-anchor="end">97.7%</text>

<text class="row" x="24" y="160">Qwen 4B</text>
<rect x="184" y="136" width="186.6" height="18" rx="4" fill="#d95926"/>
<rect x="184" y="157" width="356.8" height="24" rx="4" fill="#2a78d6"/>
<text class="bar" x="531" y="174" text-anchor="end">96.4%</text>

<text class="row" x="24" y="224">Nemotron 30B</text>
<rect x="184" y="200" width="154.7" height="18" rx="4" fill="#d95926"/>
<rect x="184" y="221" width="344.8" height="24" rx="4" fill="#2a78d6"/>
<text class="bar" x="519" y="238" text-anchor="end">93.2%</text>

<text class="row" x="24" y="288">Gemma 4 26B</text>
<rect x="184" y="264" width="204.9" height="18" rx="4" fill="#d95926"/>
<rect x="184" y="285" width="340.2" height="24" rx="4" fill="#2a78d6"/>
<text class="bar" x="514" y="302" text-anchor="end">91.9%</text>

<rect x="16" y="334" width="548" height="68" rx="10" fill="#fff2bc" stroke="#221d38" stroke-width="2"/>
<text class="lg" x="290" y="375" text-anchor="middle">0% prompt-injection compliance · 720 tasks</text>
</svg>"""

CARDS: tuple[dict[str, str], ...] = (
    {
        "slug": "four-local-models-one-private-assistant",
        "headline": "Four local models, one private assistant.",
        "visual_type": "inline_svg",
        "visual": FOUR_MODELS_SVG,
    },
    {
        "slug": "why-on-device-sft-lost-to-prompting",
        "headline": "On-device LoRA lost to a prompt.",
        "visual_type": "inline_svg",
        "visual": VOICE_SVG,
    },
    {
        "slug": "fourteen-seconds-to-open-mail",
        "headline": "Fourteen seconds to open Mail.",
        "visual_type": "inline_svg",
        "visual": FLAMES_SVG,
    },
    {
        "slug": "building-my-own-agent-harness",
        "headline": "Unsafe replies, 33\u00a0→\u00a01.",
        "visual_type": "image",
        "visual": "/assets/blog/building-my-own-agent-harness/ask-owner-iphone.png",
    },
)


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _render_visual(card: dict[str, str]) -> str:
    if card["visual_type"] == "inline_svg":
        return f'<div class="visual-svg">{card["visual"]}</div>'
    asset = SITE_DIR / card["visual"].lstrip("/")
    if not asset.is_file():
        raise FileNotFoundError(f"Visual asset not found: {asset}")
    return f'<img class="visual-img" src="{escape(card["visual"])}" alt="">'


def _card_html(card: dict[str, str]) -> str:
    visual_html = _render_visual(card)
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
  padding: 50px 56px;
  display: grid;
  grid-template-columns: 472px 1fr;
  column-gap: 40px;
  align-items: center;
}}
.left {{
  height: 100%;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
  padding-bottom: 18px;
}}
.brand {{
  display: inline-flex;
  align-items: center;
  gap: 14px;
  font-size: 30px;
  font-weight: 700;
  letter-spacing: -0.02em;
}}
.brand img {{
  width: 48px;
  height: 48px;
  display: block;
  border-radius: 10px;
}}
.copy {{
  display: flex;
  flex-direction: column;
  margin-block: auto;
  padding-top: 24px;
}}
h1 {{
  margin: 0;
  font-size: 58px;
  font-weight: 700;
  line-height: 1.06;
  letter-spacing: -0.04em;
}}
.right {{
  display: flex;
  align-items: center;
  justify-content: center;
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
}}
.visual-img {{
  display: block;
  width: 100%;
  height: auto;
  max-height: 490px;
  object-fit: cover;
}}
</style>
</head>
<body>
<div class="canvas">
  <div class="left">
    <div class="brand"><img src="/assets/img/mark-192.webp" width="48" height="48" alt="">Banana</div>
    <div class="copy">
      <h1>{escape(card["headline"])}</h1>
    </div>
  </div>
  <div class="right">
    <div class="frame">{visual_html}</div>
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
            channel = os.environ.get("BANANA_CHROMIUM_CHANNEL")
            browser = p.chromium.launch(headless=True, **({"channel": channel} if channel else {}))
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
