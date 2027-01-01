"""Publishing failures must never silently become public pages."""
from datetime import date
from pathlib import Path
import re
import struct
from tempfile import TemporaryDirectory
import tomllib
import unittest
import xml.etree.ElementTree as ET
from build_content import build, read_post, MD

TODAY = date(2026, 10, 27)
SOURCE = '''+++
title = "Publishing test article"
description = "A test description for publication rules."
published = 2026-10-27
updated = 2026-10-27
author = "Banana team"
category = "Engineering"
draft = false
+++
A paragraph for the publishing fixture.
'''

REPO = Path(__file__).resolve().parents[1]

class ScriptHeaderTests(unittest.TestCase):
    def test_every_script_run_with_uv_keeps_its_dependency_header(self):
        """A `# /// script` block is how `uv run` finds a script's packages; it is not a comment."""
        scripts = []
        for p in list((REPO/'LandingPage').glob('*.py')) + list((REPO/'tools').rglob('*.py')):
            text = p.read_text(errors='ignore')
            rel = p.relative_to(REPO).as_posix()
            if text.startswith('#!/usr/bin/env -S uv run') or f'uv run {rel}' in text or f'uv run --locked {rel}' in text:
                scripts.append(rel)
                self.assertTrue('# /// script\n' in text, f'{rel} is run with uv run but has no dependency header')
        self.assertIn('LandingPage/build_content.py', scripts)

    def test_build_header_matches_its_lock(self):
        header = (REPO/'LandingPage/build_content.py').read_text().split('# ///', 2)[1]
        lock = (REPO/'LandingPage/build_content.py.lock').read_text()
        for pin in ('markdown-it-py==4.0.0', 'markdownify==1.2.0'):
            self.assertIn(pin, header)
            name, version = pin.split('==')
            self.assertIn(f'{{ name = "{name}", specifier = "=={version}" }}', lock)

class PublishingTests(unittest.TestCase):
    def test_drafts_and_future_posts_are_not_in_html_rss_or_sitemap(self):
        with TemporaryDirectory() as temp:
            root = Path(temp); content = root / 'posts'; content.mkdir()
            (content/'visible.md').write_text(SOURCE)
            (content/'draft.md').write_text(SOURCE.replace('draft = false','draft = true').replace('Publishing test article','UNPUBLISHED DRAFT'))
            (content/'future.md').write_text(SOURCE.replace('2026-10-27','2027-10-27').replace('Publishing test article','FUTURE POST'))
            out = root/'site'; build(out, content, TODAY)
            self.assertTrue((out/'blog/visible/index.html').exists())
            self.assertFalse((out/'blog/draft/index.html').exists())
            self.assertFalse((out/'blog/future/index.html').exists())
            for p in out.rglob('*'):
                if p.is_file():
                    self.assertNotIn('UNPUBLISHED DRAFT',p.read_text()); self.assertNotIn('FUTURE POST',p.read_text())
    def test_unpublishing_removes_the_previously_generated_page(self):
        with TemporaryDirectory() as temp:
            root = Path(temp); content=root/'posts';content.mkdir(); p=content/'post.md';p.write_text(SOURCE)
            out=root/'site';build(out,content,TODAY)
            self.assertTrue((out/'blog/post/index.html').is_file())
            p.write_text(SOURCE.replace('draft = false','draft = true'));build(out,content,TODAY)
            self.assertFalse((out/'blog/post/index.html').exists())
            self.assertNotIn('/blog/post/',(out/'sitemap.xml').read_text())
    def test_preview_can_show_drafts_but_marks_pages_noindex(self):
        with TemporaryDirectory() as temp:
            root=Path(temp);content=root/'posts';content.mkdir()
            (content/'draft.md').write_text(SOURCE.replace('draft = false','draft = true'))
            build(root/'site',content,TODAY,preview=True)
            page=(root/'site/blog/draft/index.html').read_text()
            self.assertIn('noindex,nofollow',page);self.assertIn('Local preview',page)
    def test_a_listed_author_is_the_byline_and_the_schema_author(self):
        with TemporaryDirectory() as temp:
            root=Path(temp);content=root/'posts';content.mkdir()
            (content/'authors.toml').write_text('["Noor Haddad"]\nid = "noor-haddad"\nurl = "https://plan.example/noor"\n')
            (content/'post.md').write_text(SOURCE.replace('author = "Banana team"','author = "Noor Haddad"'))
            build(root/'site',content,TODAY)
            page=(root/'site/blog/post/index.html').read_text()
            self.assertIn('By <a href="https://plan.example/noor">Noor Haddad</a>',page)
            self.assertIn('"author": {"@id": "https://bananatheapp.com/about#noor-haddad"}',page)
            self.assertNotIn('By <a href="/about#team">Banana team</a>',page)
    def test_the_team_byline_still_links_to_the_about_page(self):
        with TemporaryDirectory() as temp:
            root=Path(temp);content=root/'posts';content.mkdir()
            (content/'post.md').write_text(SOURCE)
            build(root/'site',content,TODAY)
            self.assertIn('By <a href="/about#team">Banana team</a>',(root/'site/blog/post/index.html').read_text())
    def test_an_unlisted_author_fails(self):
        with TemporaryDirectory() as temp:
            p=Path(temp)/'post.md';p.write_text(SOURCE.replace('author = "Banana team"','author = "Someone Else"'))
            with self.assertRaises(ValueError): read_post(p,TODAY)
    def test_missing_explicit_draft_state_and_bad_dates_fail(self):
        for text in [SOURCE.replace('draft = false',''), SOURCE.replace('updated = 2026-10-27','updated = 2026-10-26'), SOURCE.replace('updated = 2026-10-27','updated = 2026-10-28')]:
            with TemporaryDirectory() as temp:
                p=Path(temp)/'post.md';p.write_text(text)
                with self.assertRaises(ValueError): read_post(p,TODAY)
    def test_no_raw_html_or_executable_link_is_rendered(self):
        rendered=MD.render('<script>alert(1)</script>\n\n[x](javascript:alert(1))')
        self.assertNotIn('<script>',rendered);self.assertNotIn('href="javascript:',rendered)
    def test_table_too_wide_for_a_phone_becomes_labelled_cards(self):
        wide=MD.render('| View | Host | p50 | p95 | Max |\n| --- | --- | ---: | ---: | ---: |\n| Week | Old host | 14.9 · 15.1 ms | 46.1 · 47.6 ms | 90.9 · 100.9 ms |\n')
        self.assertIn('class="table-scroll table-stack"',wide);self.assertIn('<table role="table">',wide)
        self.assertIn('data-label="p95"',wide);self.assertIn('role="cell"',wide);self.assertIn('class="measure"',wide)
    def test_table_that_fits_a_phone_stays_a_table(self):
        narrow=MD.render('| Launch | Day view | Blocks drawn |\n| --- | --- | ---: |\n| 1 | Old | 108 |\n')
        self.assertIn('<div class="table-scroll" ',narrow);self.assertNotIn('data-label',narrow);self.assertNotIn('role="cell"',narrow)
    def test_diagram_caption_link_is_marked_to_open_the_dialog(self):
        src='/assets/blog/optimizing-calendar-rendering-with-ai/calendar-viewport.svg'
        rendered=MD.render(f'```diagram\nsrc: {src}\ncaption: A diagram\n```\n')
        self.assertIn(f'<a class="diagram-full" href="{src}">Open full size</a>',rendered)
        self.assertIn('.diagram-full',(Path(__file__).parent/'site/editorial.js').read_text())

    def test_diagram_separates_svg_from_enlarge_button(self):
        from bs4 import BeautifulSoup

        src = '/assets/blog/optimizing-calendar-rendering-with-ai/calendar-viewport.svg'
        rendered = MD.render(f'```diagram\nsrc: {src}\nalt: Viewport flowchart\ncaption: A diagram\n```\n')
        soup = BeautifulSoup(rendered, 'html.parser')
        figure = soup.select_one('figure[data-diagram]')
        self.assertIsNotNone(figure)
        frame = figure.select_one('.diagram-frame')
        self.assertIsNotNone(frame)
        self.assertIsNotNone(frame.find('svg'))
        button = figure.select_one('button.diagram-open')
        self.assertIsNotNone(button)
        self.assertIsNone(button.find('svg'))
        visible = button.get_text(' ', strip=True)
        self.assertEqual(visible, 'Enlarge diagram')
        self.assertTrue((button.get('aria-label') or '').startswith(visible))

    def test_published_blog_diagrams_separate_svg_from_enlarge_button(self):
        from bs4 import BeautifulSoup

        site_dir = REPO / 'LandingPage/site/blog'
        checked = 0
        for page_path in sorted(site_dir.glob('*/index.html')):
            soup = BeautifulSoup(page_path.read_text(), 'html.parser')
            for figure in soup.select('figure[data-diagram]'):
                frame = figure.select_one('.diagram-frame')
                button = figure.select_one('button.diagram-open')
                self.assertIsNotNone(frame, str(page_path))
                self.assertIsNotNone(frame.find('svg'), str(page_path))
                self.assertIsNotNone(button, str(page_path))
                self.assertIsNone(button.find('svg'), str(page_path))
                visible = button.get_text(' ', strip=True)
                self.assertEqual(visible, 'Enlarge diagram', str(page_path))
                self.assertTrue((button.get('aria-label') or '').startswith(visible), str(page_path))
                checked += 1
        self.assertGreaterEqual(checked, 6)
    def test_no_duplicate_h1_or_unsized_markdown_image(self):
        for extra in ['\n# Another title\n','\n![image](/assets/img/social.png)\n']:
            with TemporaryDirectory() as temp:
                p=Path(temp)/'post.md';p.write_text(SOURCE+extra)
                with self.assertRaises(ValueError):read_post(p,TODAY)
    def test_metadata_is_escaped_in_html_and_schema(self):
        with TemporaryDirectory() as temp:
            root=Path(temp);content=root/'posts';content.mkdir()
            (content/'post.md').write_text(SOURCE.replace('Publishing test article','</script><b>Title</b>'))
            build(root/'site',content,TODAY)
            text=(root/'site/blog/post/index.html').read_text()
            self.assertNotIn('</script><b>',text);self.assertIn('&lt;b&gt;Title',text);self.assertIn('\\u003c',text)

    def test_every_published_post_diagram_is_valid_accessible_svg(self):
        posts_dir = REPO / 'LandingPage/content/posts'
        site_dir = REPO / 'LandingPage/site'
        checked = 0
        for post in sorted(posts_dir.glob('*.md')):
            parts = post.read_text().split('+++', 2)
            meta = tomllib.loads(parts[1])
            if meta.get('draft'):
                continue
            for block in re.findall(r'```diagram\n(.*?)```', parts[2], re.S):
                fields = dict(line.partition(':')[::2] for line in block.strip().splitlines() if ':' in line)
                src = fields['src'].strip()
                svg_path = site_dir / src.lstrip('/')
                self.assertTrue(svg_path.is_file(), f'Missing diagram SVG: {src}')
                root = ET.parse(svg_path).getroot()
                self.assertEqual(root.tag, '{http://www.w3.org/2000/svg}svg')
                box = [float(v) for v in root.attrib['viewBox'].split()]
                self.assertEqual(len(box), 4)
                self.assertGreater(box[2], 0)
                self.assertGreater(box[3], 0)
                has_aria_label = bool((root.attrib.get('aria-label') or '').strip())
                title_el = root.find('{http://www.w3.org/2000/svg}title')
                desc_el = root.find('{http://www.w3.org/2000/svg}desc')
                has_title_desc = bool(
                    (root.attrib.get('aria-labelledby') or '').strip()
                    and title_el is not None and (title_el.text or '').strip()
                    and desc_el is not None and (desc_el.text or '').strip()
                )
                self.assertTrue(has_aria_label or has_title_desc, f'Diagram missing accessible label: {src}')
                checked += 1
        self.assertGreaterEqual(checked, 4)

    def test_every_published_post_has_a_1200x630_og_image(self):
        posts_dir = REPO / 'LandingPage/content/posts'
        site_dir = REPO / 'LandingPage/site'
        checked = 0
        for post in sorted(posts_dir.glob('*.md')):
            meta = tomllib.loads(post.read_text().split('+++', 2)[1])
            if meta.get('draft'):
                continue
            image = meta.get('image')
            image_alt = meta.get('image_alt')
            self.assertIsInstance(image, str, f'{post.name}: missing image')
            self.assertTrue(image.startswith('/assets/'), f'{post.name}: invalid image path {image!r}')
            self.assertIsInstance(image_alt, str, f'{post.name}: missing image_alt')
            self.assertTrue(image_alt.strip(), f'{post.name}: empty image_alt')
            image_path = site_dir / image.lstrip('/')
            self.assertTrue(image_path.is_file(), f'{post.name}: OG image file not found: {image}')
            header = image_path.read_bytes()[:24]
            self.assertEqual(header[:8], b'\x89PNG\r\n\x1a\n', f'{post.name}: OG image must be PNG')
            width, height = struct.unpack('>II', header[16:24])
            self.assertEqual((width, height), (1200, 630), f'{post.name}: expected 1200x630, got {width}x{height}')
            checked += 1
        self.assertGreaterEqual(checked, 4)

    def test_narrated_video_renders_captions_without_muted_autoplay(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            posts = root / 'posts'
            posts.mkdir()
            (posts / 'film.md').write_text(
                '+++\ntitle = "Film"\ndescription = "Narrated clip."\npublished = 2026-12-14\nupdated = 2026-12-14\n'
                'author = "Banana team"\ncategory = "Engineering"\ndraft = false\n+++\n'
                'Lead paragraph.\n\n'
                '```video\n'
                'src: /assets/blog/four-local-models-one-private-assistant/app/demo.mp4\n'
                'poster: /assets/blog/four-local-models-one-private-assistant/app/demo-poster.jpg\n'
                'captions: /assets/blog/four-local-models-one-private-assistant/app/demo.vtt\n'
                'audio: true\n'
                'width: 1920\n'
                'height: 1080\n'
                'caption: Walkthrough film.\n'
                '```\n'
            )
            post = read_post(posts / 'film.md', date(2026, 12, 14))
            self.assertIn('<track kind="captions" src="/assets/blog/four-local-models-one-private-assistant/app/demo.vtt" srclang="en" label="English" default>', post['body'])
            self.assertNotIn('data-autoplay', post['body'])
            self.assertNotIn(' muted ', post['body'])

    def test_interactive_app_renders_bundle_and_keeps_fallback_article(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            posts = root / 'posts'
            posts.mkdir()
            (posts / 'rich.md').write_text(
                '+++\ntitle = "Rich"\ndescription = "Interactive post."\npublished = 2026-12-14\nupdated = 2026-12-14\n'
                'author = "Banana team"\ncategory = "Engineering"\ndraft = false\n'
                'interactive_app = "/assets/blog/four-local-models-one-private-assistant/app/bundle.json"\n+++\n'
                'Fallback summary.\n'
            )
            out = root / 'site'
            build(out, posts, date(2026, 12, 14))
            html = (out / 'blog/rich/index.html').read_text()
            self.assertIn('id="interactive-post-root"', html)
            self.assertIn('<script type="module" src="/assets/blog/four-local-models-one-private-assistant/app/assets/', html)
            self.assertIn('<noscript><link rel="stylesheet" href="/editorial.css', html)
            self.assertIn('Fallback summary.', (out / 'blog/rich/index.md').read_text())


class StoreSwitchTests(unittest.TestCase):
    """store.json's appStoreUrl is the one switch between the beta links and the App Store."""
    URL = 'https://apps.apple.com/app/banana-daily-planner/id1234567890'
    SITE = Path(__file__).parent / 'site'

    def test_every_main_menu_links_to_the_source(self):
        for name in ('index.html', 'about.html', 'blog/index.html', 'calendar/index.html', 'email/index.html', 'compare/index.html'):
            menu = (self.SITE / name).read_text().split('<nav', 1)[1].split('</nav>', 1)[0]
            self.assertIn('href="https://github.com/AbregaInc/banana"', menu, name)

    def test_email_uses_standard_release_downloads(self):
        from bs4 import BeautifulSoup
        import store_links

        home = BeautifulSoup((self.SITE / 'index.html').read_text(), 'html.parser')
        email = BeautifulSoup((self.SITE / 'email/index.html').read_text(), 'html.parser')
        local_ai = BeautifulSoup((self.SITE / 'local-ai/index.html').read_text(), 'html.parser')
        self.assertIsNotNone(home.select_one('#email-feature a[href="/email/"]'))
        for page in (home, email, local_ai):
            links = [link['href'] for link in page.select('.intro .download-actions a')]
            self.assertEqual(links, [store_links.app_store_url() or store_links.MAC])
            self.assertEqual(page.select_one('.intro .download-actions + .beta-link a')['href'], store_links.TESTFLIGHT)
            self.assertIsNone(page.select_one('a[href="/download/mac-beta"]'))

    def test_subpage_headers_local_ai_and_footers_follow_store_switch(self):
        from bs4 import BeautifulSoup
        import store_links

        comparison_source = (
            '+++\n'
            'title = "Banana vs Sample"\n'
            'description = "Compare Banana with Sample."\n'
            'published = 2026-10-27\n'
            'updated = 2026-10-27\n'
            'author = "Banana team"\n'
            'category = "Calendar comparison"\n'
            'draft = false\n'
            'competitor = "Sample"\n'
            'question = "How do they compare?"\n'
            'summary = "A short summary."\n'
            'banana_fit = "Fits Banana."\n'
            'competitor_fit = "Fits Sample."\n'
            '+++\n'
            'Comparison body paragraph.\n'
        )
        for store_url in (self.URL, None):
            with self.subTest(store=store_url), TemporaryDirectory() as temp:
                root = Path(temp)
                posts = root / 'posts'
                guides = root / 'guides'
                compare = root / 'compare'
                for folder in (posts, guides, compare):
                    folder.mkdir()
                (posts / 'note.md').write_text(SOURCE)
                (guides / 'guide.md').write_text(SOURCE.replace('Engineering', 'Calendar guide'))
                (compare / 'banana-vs-sample.md').write_text(comparison_source)
                (compare / 'banana-vs-mail.md').write_text(comparison_source.replace('Calendar comparison', 'Email comparison'))
                out = root / 'site'
                build(out, posts, TODAY, store=store_url)
                subpages = [
                    'about.html',
                    'blog/index.html',
                    'blog/note/index.html',
                    'guides/index.html',
                    'guides/guide/index.html',
                    'compare/index.html',
                    'compare/banana-vs-sample/index.html',
                    'compare/banana-vs-mail/index.html',
                    'calendar/index.html',
                    'email/index.html',
                    'local-ai/index.html',
                ]
                expected_href = store_url or store_links.MAC
                expected_label = 'App Store' if store_url else 'Download for Mac'
                expected_footer = [(expected_label, expected_href), ("TestFlight", store_links.TESTFLIGHT)]
                self.assertEqual(store_links.footer_links(store_url), expected_footer)
                for rel in subpages:
                    soup = BeautifulSoup((out / rel).read_text(), 'html.parser')
                    cta = soup.select_one('header.top nav a.button')
                    self.assertIsNotNone(cta, rel)
                    self.assertEqual(cta['href'], expected_href, rel)
                    self.assertEqual(cta.get_text(strip=True), expected_label, rel)
                    header_hrefs = [a['href'] for a in soup.select('header.top a[href]')]
                    self.assertNotIn('https://app.bananatheapp.com/', header_hrefs, rel)
                    footer_pairs = [(a.get_text(strip=True), a['href']) for a in soup.select('footer .site-directory a')]
                    for pair in expected_footer:
                        self.assertIn(pair, footer_pairs, rel)
                    if store_url:
                        self.assertNotIn(store_links.MAC, [href for _, href in footer_pairs], rel)
                    else:
                        self.assertFalse(any('apps.apple.com' in href for _, href in footer_pairs), rel)
                local_ai = BeautifulSoup((out / 'local-ai/index.html').read_text(), 'html.parser')
                actions = [a['href'] for a in local_ai.select('.intro .download-actions a')]
                self.assertEqual(actions, [expected_href])
                if store_url:
                    self.assertIsNotNone(local_ai.select_one('.intro a.app-store-badge img[alt="Download on the App Store"]'))
                else:
                    self.assertIsNone(local_ai.select_one('.intro a.app-store-badge'))
                self.assertEqual(local_ai.select_one('.intro .beta-link a')['href'], store_links.TESTFLIGHT)

    def test_launch_pages_treat_email_as_part_of_the_release(self):
        from bs4 import BeautifulSoup

        for path in [self.SITE / name for name in
                     ('index.html', 'email/index.html', 'calendar/index.html', 'local-ai/index.html',
                      'about.html', 'support.html', 'privacy.html')] + list(self.SITE.glob('compare/*/index.html')):
            text = BeautifulSoup(path.read_text(), 'html.parser').get_text(' ', strip=True)
            self.assertNotRegex(text.lower(), r'mac beta|separate beta|enabled accounts|email is unavailable')

    def test_homepage_lists_production_features_plus_email(self):
        from bs4 import BeautifulSoup

        home = BeautifulSoup((self.SITE / 'index.html').read_text(), 'html.parser')
        for feature in ('email-feature', 'calendar-feature', 'ask-banana', 'booking-feature'):
            self.assertIsNotNone(home.select_one(f'main #{feature}'))
        text = home.main.get_text(' ', strip=True).lower()
        self.assertNotRegex(text, r'\b(?:workouts|sleep|food|notes|podcasts)\b')

    def test_launch_screenshots_use_the_served_images_at_their_native_ratio(self):
        from bs4 import BeautifulSoup
        from PIL import Image

        for filename, selectors in (
            ('index.html', '#email-feature img, #screenshots figure img, #ask-banana figure img, #ask-banana source'),
            ('email/index.html', '.email-proof img'),
        ):
            page = BeautifulSoup((self.SITE / filename).read_text(), 'html.parser')
            images = page.select(selectors)
            self.assertEqual(len(images), 6 if filename == 'index.html' else 2)
            for image in images:
                source = image.get('src') or image['srcset']
                with self.subTest(filename=filename, source=source):
                    if image.name == 'img':
                        self.assertTrue(image['alt'])
                    with Image.open(self.SITE / source.lstrip('/')) as asset:
                        self.assertEqual(asset.format, 'WEBP')
                        self.assertEqual(asset.size, (int(image['width']), int(image['height'])))

    def test_comparison_hub_groups_email_and_calendar(self):
        from bs4 import BeautifulSoup

        hub = BeautifulSoup((self.SITE / 'compare/index.html').read_text(), 'html.parser')
        email = BeautifulSoup((self.SITE / 'email/index.html').read_text(), 'html.parser')
        categories = {kind: [link['href'] for link in hub.select(f'#{kind} .compare-list a')]
                      for kind in ('email', 'calendar')}
        self.assertEqual(len(categories['email']), 5)
        self.assertEqual(len(categories['calendar']), 10)
        self.assertEqual(categories['email'], [link['href'] for link in email.select('.compare-list a')])
        for href in categories['email'] + categories['calendar']:
            page = BeautifulSoup((self.SITE / href.strip('/') / 'index.html').read_text(), 'html.parser')
            self.assertIsNotNone(page.select_one('main a[href="/local-ai/"]'))
            self.assertIsNotNone(page.select_one('main a[href="/email/"]'))
            headers = [cell.get_text() for cell in page.select('tbody td:first-child')]
            self.assertIn('Where drafting runs' if href in categories['email'] else 'Email', headers)

    def test_every_indexable_page_links_to_local_ai(self):
        from urllib.parse import urlsplit
        from xml.etree import ElementTree
        from bs4 import BeautifulSoup

        pages = ElementTree.parse(self.SITE / 'sitemap.xml').findall('.//{*}loc')
        for locator in pages:
            path = urlsplit(locator.text).path
            name = path + ('index.html' if path.endswith('/') else '.html')
            page = BeautifulSoup((self.SITE / name.lstrip('/')).read_text(), 'html.parser')
            self.assertIsNotNone(page.select_one('footer a[href="/local-ai/"]'), path)

    def test_email_launch_uses_the_public_app_and_the_native_settings_routes(self):
        home = (self.SITE / 'index.html').read_text()
        support = (self.SITE / 'support.html').read_text()
        email = (self.SITE / 'email/index.html').read_text()
        for page in (home, support, email):
            self.assertIn('Banana 1.1', page)
            self.assertIn('Gmail', page)
        for page in (support, email):
            self.assertIn('Settings › Accounts &amp; calendars', page)
            self.assertIn('Settings › Mail', page)
            self.assertNotIn('Email accounts menu', page)
        privacy = (self.SITE / 'privacy.html').read_text()
        self.assertIn('before you open them', privacy)
        self.assertIn('Cloudflare', privacy)
        self.assertIn('checks Gmail for changes', privacy)
        for page in (support, privacy):
            self.assertIn('href="https://myaccount.google.com/permissions">Google account permissions</a>', page)
            self.assertNotIn('>myaccount.google.com/permissions</a>', page)

    def test_configured_switch_matches_the_published_pages(self):
        import store_links
        url = store_links.app_store_url()
        for name in store_links.PAGES:
            html = (self.SITE/name).read_text()
            self.assertEqual(store_links.render(html, url), html)

    def test_public_downloads_use_the_store_and_preserve_the_testflight_link(self):
        import json, store_links
        home = store_links.render((self.SITE/'index.html').read_text(), self.URL)
        self.assertIn(f'<a class="btn" href="{self.URL}">App Store</a>', home)
        hero = store_links.regions(self.URL)['hero']
        self.assertIn(f'<a class="app-store-badge" href="{self.URL}">', hero)
        self.assertIn('alt="Download on the App Store"', hero)
        self.assertEqual(home.count(store_links.APP_STORE_BADGE), 1)
        self.assertNotIn(store_links.MAC, home)
        self.assertIn(store_links.TESTFLIGHT, home)
        schema = json.loads(home.split('<script type="application/ld+json">')[1].split('</script>')[0])
        app = next(n for n in schema['@graph'] if n['@type'] == 'SoftwareApplication')
        self.assertEqual(app['downloadUrl'], self.URL)
        prelaunch = store_links.render(home, None)
        self.assertNotIn(self.URL, prelaunch)
        self.assertIn('href="/download/mac"', prelaunch)
        self.assertIn(store_links.TESTFLIGHT, prelaunch)
        self.assertEqual(store_links.render(prelaunch, self.URL), home)
        self.assertIn(self.URL, store_links.render((self.SITE/'support.html').read_text(), self.URL))

    def test_marketing_pages_and_reader_exports_do_not_link_to_a_separate_mac_release(self):
        import store_links
        if store_links.app_store_url():
            for page in self.SITE.rglob('*'):
                if page.suffix in {'.html', '.md'} and 'assets' not in page.parts:
                    with self.subTest(page=page.relative_to(self.SITE)):
                        self.assertNotRegex(page.read_text(), re.escape(store_links.MAC) + r'(?=["\')?#])')

    def test_editorial_header_follows_the_install_destination(self):
        from bs4 import BeautifulSoup
        import store_links
        with TemporaryDirectory() as temp:
            root = Path(temp)
            posts = root / 'posts'
            posts.mkdir()
            for url in (None, self.URL):
                build(root/'site', posts, TODAY, store=url)
                blog = BeautifulSoup((root/'site/blog/index.html').read_text(), 'html.parser')
                self.assertEqual(blog.select_one('header.top a.button')['href'], url or store_links.MAC)

    def test_build_writes_the_about_page_for_the_switch(self):
        with TemporaryDirectory() as temp:
            root = Path(temp); content = root/'posts'; content.mkdir()
            build(root/'site', content, TODAY, store=self.URL)
            about = (root/'site/about.html').read_text()
            self.assertIn(self.URL, about); self.assertNotIn('Apple Watch', about)

    def test_about_introduces_ben_anner_in_html_and_markdown(self):
        with TemporaryDirectory() as temp:
            content = Path(temp) / 'posts'
            content.mkdir()
            site = Path(temp) / 'site'
            build(site, content, TODAY, store=self.URL)
            about = (site / 'about.html').read_text()
            section = about.split('<section aria-labelledby="ben-anner">', 1)[1].split('</section>', 1)[0]
            self.assertIn('<h2 id="ben-anner">Meet Ben Anner</h2>', section)
            self.assertIn('Ben Anner is Banana’s mascot.', section)
            self.assertIn('src="/assets/img/mark-192.webp', section)
            self.assertNotIn('Ben Nanner', about)
            markdown = (site / 'about.md').read_text()
            self.assertIn('## Meet Ben Anner', markdown)
            self.assertLess(markdown.index(self.URL), markdown.index('## Meet Ben Anner'))

    def test_only_an_app_store_app_address_is_accepted(self):
        import store_links
        for bad in ['https://example.com/app/id1234567890', 'https://apps.apple.com/', 'apps.apple.com/app/id1234567890']:
            with TemporaryDirectory() as temp:
                config = Path(temp)/'store.json'; config.write_text('{"appStoreUrl": "%s"}' % bad)
                with self.assertRaises(ValueError): store_links.app_store_url(config)

if __name__=='__main__':unittest.main()
