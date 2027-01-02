#!/usr/bin/env python3
"""The website's own rules, checked before a deploy.

    python3 LandingPage/check_site.py [folder]

Reads `LandingPage/site/` (or the folder named) as it would be served and fails (exit 1) when:
  - a page points at a file that isn't there, or an image has no size or no `alt`;
  - a link to TestFlight isn't the public one, or the page links to an App Store page other than
    the one `store.json` names (none until Apple publishes the app), or a page is out of step
    with `store.json` (`store_links.py`);
  - the copy says something `HANDOFF.md` rules out ("Claims to avoid"), names a feature that
    was switched off, quotes a price, or drops one of the qualifications it must carry;
  - the front page grows past its weight budget;
  - the link-preview video is missing, isn't a plain MP4, or is past what Messages downloads.

It also says whether the page is still hidden from search engines, which is a decision, not a
fault. `BananaTests/StoreListingTests.swift` holds the same rules for the App Store listing.
"""
from __future__ import annotations

import re
import sys
from html import escape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit
from xml.etree import ElementTree

sys.dont_write_bytecode = True

try:
    from PIL import Image
except ImportError:
    Image = None

SITE = Path(__file__).resolve().parent / "site"
from store_links import TESTFLIGHT
import store_links
OUTSIDE = {"https://app.bananatheapp.com/", "https://github.com/AbregaInc/banana",
           "https://developers.google.com/terms/api-services-user-data-policy",
           "https://myaccount.google.com/permissions",
           "https://www.nvidia.com/en-us/startups/"}

RETIRED = ["guided plan", "strength or stretch", "form guide", "re-plan", "replan", "bedside",
           "standby", "flyover", "workout plan"]
AVOID = ["ai-powered", "ai powered", "automatically organi", "never miss", "battery", "medical-grade",
         "medical grade", "recovery score", "readiness", "personal trainer", "every calendar",
         "syncs instantly", "sync instantly", "fully offline", "private by default", "collect no data",
         "no data collected", "replaces calendar", "replaces your calendar", "skip ads", "ad skip",
         "skips ads", "ad-free", "accurate", "precise", "adherence", "diagnos", "treat"]
PRICE = re.compile(r"[$€£]\s?\d|\bfree\b|\bpricing\b|\bsubscription\b|\bper month\b", re.I)
MEAL_CLAIM = re.compile(r"\b(?:food|meals?|nutrition)\b", re.I)
MEAL_QUALIFICATIONS = ("does not give medical advice", "Apple Intelligence", "approximate")
NO_WATCH = ["apple watch", "watchos"]
PRODUCT_PAGES = ["index.html", "about.html", "support.html"]

FRONT_PAGE_BUDGET = 900_000
ABOVE_THE_FOLD_BUDGET = 320_000
PREVIEW_BUDGET = 10_000_000
SOCIAL_IMAGE = "/assets/img/social-email-calendar.png"
SOCIAL_VIDEO = "/assets/video/social-email-calendar.mp4"


class Page(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.refs: list[str] = []
        self.links: list[str] = []
        self.images: list[dict[str, str | None]] = []
        self.ids: set[str] = set()
        self.text: list[str] = []
        self.meta: dict[str, str] = {}
        self._skip = 0

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        a = dict(attrs)
        if tag in ("script", "style"):
            self._skip += 1
        if a.get("id"):
            self.ids.add(a["id"])
        if tag == "img":
            self.images.append(a)
            self.refs.append(a.get("src") or "")
            self.text.append(a.get("alt") or "")
        if tag == "link" and a.get("href"):
            if a.get("rel") == "canonical":
                self.meta["canonical"] = a["href"]
            else:
                self.refs.append(a["href"])
        if tag == "script" and a.get("src"):
            self.refs.append(a["src"])
        if tag == "a" and a.get("href"):
            self.links.append(a["href"])
        if tag == "meta":
            key = a.get("name") or a.get("property")
            if key:
                self.meta[key] = a.get("content") or ""
                if key in ("description", "og:title", "og:description"):
                    self.text.append(a.get("content") or "")

    def handle_endtag(self, tag: str) -> None:
        if tag in ("script", "style"):
            self._skip -= 1

    def handle_data(self, data: str) -> None:
        if not self._skip:
            self.text.append(data)


def local(ref: str) -> Path | None:
    """The file a root-relative reference names, or None for one that leaves the site."""
    if not ref.startswith("/") or ref.startswith("//"):
        return None
    path = ref.split("#")[0].split("?")[0]
    target = SITE / ("index.html" if path == "/" else path.lstrip("/"))
    return target / "index.html" if target.is_dir() else target


def check() -> list[str]:
    faults: list[str] = []
    from mac_release import validate as validate_mac_release
    downloads = set()
    for channel, route in (("stable", "/download/mac"), ("beta", "/download/mac-beta")):
        try:
            if validate_mac_release(SITE, channel):
                downloads.add(route)
        except (AssertionError, ValueError, KeyError, OSError, TypeError) as error:
            faults.append(f"{route} configuration is invalid: {error}")
    css = (SITE / "styles.css").read_text(encoding="utf-8")
    css_files = [SITE / u.lstrip("/") for u in re.findall(r'url\("(/[^"]+)"\)', css)]
    for file in css_files:
        if not file.exists():
            faults.append(f"styles.css points at {file.relative_to(SITE)}, which isn't there")
    home = (SITE / "index.html").read_text(encoding="utf-8")
    home_files = [SITE / u.lstrip("/") for u in re.findall(r'url\("(/[^"]+)"\)', home)]
    for file in home_files:
        if not file.exists():
            faults.append(f"index.html points at {file.relative_to(SITE)}, which isn't there")

    try:
        app_store = store_links.app_store_url()
    except (ValueError, OSError) as error:
        faults.append(str(error)); app_store = None
    for name in store_links.PAGES:
        html = (SITE / name).read_text(encoding="utf-8")
        marked = {m.group(2) for m in store_links.REGION.finditer(html)}
        expected = {"index.html": {"schema", "header", "hero", "end"}, "support.html": {"get"}}[name]
        if marked != expected:
            faults.append(f"{name}: store regions {sorted(marked)}, expected {sorted(expected)}")
        elif store_links.render(html, app_store) != html:
            faults.append(f"{name} doesn't match store.json; run build_content.py")

    expected_header = store_links.editorial_header(app_store)
    expected_footer = [f'<li><a href="{escape(url)}">{label}</a></li>' for label, url in store_links.footer_links(app_store)]
    expected_hero = store_links.regions(app_store)["hero"]

    pages = {}
    for file in sorted(SITE.rglob("*.html")):
        name = str(file.relative_to(SITE))
        html = (SITE / name).read_text(encoding="utf-8")
        page = Page()
        page.feed(html)
        pages[name] = page
        if store_links.smart_banner(html, app_store) != html or (app_store and 'name="apple-itunes-app"' not in html):
            faults.append(f"{name}: Smart App Banner doesn't match store.json; run build_content.py")
        if name != "404.html":
            directory = re.search(r"<!--directory-->(.*?)<!--/directory-->", html, re.S)
            if not directory:
                faults.append(f"{name}: missing footer directory")
            else:
                for item in expected_footer:
                    if item not in directory.group(1):
                        faults.append(f"{name}: footer doesn't match store.json ({item})")
                if app_store is None and "apps.apple.com" in directory.group(1):
                    faults.append(f"{name}: footer links to App Store while store.json is empty")
        if name == "about.html" or name.startswith(("blog/", "calendar/", "compare/", "email/", "guides/", "local-ai/")):
            top = re.search(r'<header class="top shell">(.*?)</header>', html, re.S)
            if not top or expected_header not in top.group(1):
                faults.append(f"{name}: header CTA doesn't match store.json; run build_content.py")
            if name.startswith("compare/") and top and "https://app.bananatheapp.com/" in top.group(1):
                faults.append(f"{name}: comparison header links to the web companion")
        if name in ("calendar/index.html", "email/index.html", "local-ai/index.html") and expected_hero not in html:
            faults.append(f"{name}: intro download block doesn't match store.json; run build_content.py")
        for ref in page.refs:
            target = local(ref)
            if target is None:
                faults.append(f"{name} loads {ref!r} from outside the site")
            elif not target.exists():
                faults.append(f"{name} points at {ref}, which isn't there")
        for image in page.images:
            src = image.get("src")
            target = local(src or "")
            if "alt" not in image:
                faults.append(f"{name}: {src} has no alt (decoration takes an empty one)")
            if not (image.get("width") and image.get("height")):
                faults.append(f"{name}: {src} has no width and height, so the page jumps as it loads")
            elif target and target.is_file():
                stated = int(image["width"]) / int(image["height"])
                if target.suffix == ".svg":
                    try:
                        _, _, width, height = map(float, ElementTree.parse(target).getroot().attrib["viewBox"].split())
                        if width <= 0 or height <= 0:
                            raise ValueError("nonpositive image size")
                    except (ElementTree.ParseError, KeyError, ValueError):
                        faults.append(f"{name}: {src} has no valid SVG viewBox")
                        continue
                elif Image:
                    width, height = Image.open(target).size
                else:
                    continue
                if abs(stated - width / height) > 0.01:
                    faults.append(f"{name}: {src} is {width}x{height}, not the shape its width and height say")
        for link in page.links:
            if link.startswith("#"):
                if link[1:] not in page.ids:
                    faults.append(f"{name}: {link} leads nowhere on the page")
            elif link.startswith("/"):
                path = link.split("#")[0]
                if path in downloads:
                    continue
                if not (local(path).exists() or (path != "/" and local(path + ".html").exists())):
                    faults.append(f"{name}: {link} isn't a page of the site")
            elif "testflight.apple.com" in link:
                if link != TESTFLIGHT:
                    faults.append(f"{name}: {link} isn't the public TestFlight link")
            elif app_store and link == app_store:
                pass
            elif "apps.apple.com" in link or "itunes.apple.com" in link:
                faults.append(f"{name}: {link} — there is no App Store page yet")
            elif name.startswith(("blog/", "guides/", "compare/")) and urlsplit(link).scheme == "https" and urlsplit(link).hostname:
                pass
            elif not link.startswith("mailto:") and link not in OUTSIDE:
                faults.append(f"{name}: {link} leaves the site; add it to this check on purpose")

    front = pages["index.html"]
    text = re.sub(r"\s+", " ", " ".join(front.text))
    lowered = text.lower().replace("’", "'")
    for words in RETIRED:
        if words in lowered:
            faults.append(f"the page still says “{words}”, which the app no longer has")
    for words in AVOID:
        if words in lowered:
            faults.append(f"the page says “{words}”, which HANDOFF.md rules out")
    for name in PRODUCT_PAGES:
        page_text = " ".join(pages[name].text).lower()
        page_text += " " + (SITE / name).read_text(encoding="utf-8").split("</head>")[0].lower()
        for words in NO_WATCH:
            if words in page_text:
                faults.append(f"{name} names “{words}”; the App Store version has no Watch app")
    found = PRICE.search(text)
    if found:
        faults.append(f"the page talks about price (“{found.group(0)}”); pricing is undecided")
    required = ("Google account", *MEAL_QUALIFICATIONS) if MEAL_CLAIM.search(lowered) else ("Google account",)
    for words in required:
        if words.lower() not in lowered:
            faults.append(f"the page no longer says “{words}”")
    if app_store and app_store not in front.links:
        faults.append("store.json names an App Store page the front page doesn't link to")
    if TESTFLIGHT not in front.links:
        faults.append("the page has no link to the TestFlight")
    if front.meta.get("canonical") != "https://bananatheapp.com/":
        faults.append("the canonical address isn't https://bananatheapp.com/")
    if front.meta.get("og:image") != f"https://bananatheapp.com{SOCIAL_IMAGE}":
        faults.append(f"the homepage preview image isn't {SOCIAL_IMAGE}")
    elif not local(SOCIAL_IMAGE).is_file():
        faults.append(f"missing homepage preview image {SOCIAL_IMAGE}")
    elif Image and Image.open(local(SOCIAL_IMAGE)).size != (1200, 630):
        faults.append("the homepage preview image isn't 1200×630")
    faults += check_preview_video(front.meta)

    homepage_code = {file for ref in front.refs if (file := local(ref)) and file.suffix in {".css", ".js"} and file.is_file()}
    for file in homepage_code:
        home_files.extend(local(ref) for ref in re.findall(r'url\("(/[^"]+)"\)', file.read_text()))
    eager = [local(i["src"]) for i in front.images if i.get("loading") != "lazy"]
    lazy = [local(i["src"]) for i in front.images if i.get("loading") == "lazy"]
    shell = [SITE / "index.html", *home_files, *homepage_code]
    first = sum(f.stat().st_size for f in {*shell, *eager} if f and f.exists())
    whole = first + sum(f.stat().st_size for f in set(lazy) - set(eager) if f and f.exists())
    print(f"first screen {first / 1000:.0f} KB (budget {ABOVE_THE_FOLD_BUDGET // 1000}), "
          f"whole page {whole / 1000:.0f} KB (budget {FRONT_PAGE_BUDGET // 1000})")
    if first > ABOVE_THE_FOLD_BUDGET:
        faults.append(f"the first screen weighs {first / 1000:.0f} KB")
    if whole > FRONT_PAGE_BUDGET:
        faults.append(f"the whole page weighs {whole / 1000:.0f} KB")

    hidden = "noindex" in front.meta.get("robots", "")
    print("search engines: " + ("kept out (noindex)" if hidden else "allowed in"))
    from check_seo import check_seo
    faults += check_seo(SITE)
    return faults


def check_preview_video(meta: dict[str, str]) -> list[str]:
    """Messages plays og:video in the preview only when it is a downloadable MP4; a page or a
    stream would need a tap or show nothing."""
    faults = []
    video = meta.get("og:video", "").replace("https://bananatheapp.com", "")
    if video != SOCIAL_VIDEO:
        return [f"the preview video isn't {SOCIAL_VIDEO}"]
    if meta.get("og:video:secure_url") != meta.get("og:video"):
        faults.append("og:video:secure_url doesn't match og:video")
    if meta.get("og:video:type") != "video/mp4":
        faults.append("og:video:type isn't video/mp4")
    if (meta.get("og:video:width"), meta.get("og:video:height")) != ("1200", "630"):
        faults.append("og:video isn't stated as 1200×630")
    file = local(SOCIAL_VIDEO)
    if not file.exists():
        return faults + [f"{SOCIAL_VIDEO} isn't there (node LandingPage/record_social_video.mjs)"]
    if file.read_bytes()[4:8] != b"ftyp":
        faults.append(f"{SOCIAL_VIDEO} isn't an MP4")
    image = local(meta.get("og:image", "").replace("https://bananatheapp.com", ""))
    preview = file.stat().st_size + (image.stat().st_size if image and image.exists() else 0)
    print(f"link preview {preview / 1000:.0f} KB (Messages' limit {PREVIEW_BUDGET // 1_000_000} MB)")
    if preview > PREVIEW_BUDGET:
        faults.append(f"the preview image and video weigh {preview / 1_000_000:.1f} MB together")
    return faults


if __name__ == "__main__":
    if len(sys.argv) > 1:
        SITE = Path(sys.argv[1]).resolve()
    faults = check()
    for fault in faults:
        print("FAULT  " + fault)
    print("site check: " + (f"{len(faults)} fault(s)" if faults else "passed"))
    sys.exit(1 if faults else 0)
