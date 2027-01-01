# Banana's website

`site/` contains the static website for bananatheapp.com. The homepage uses HTML, CSS, and one script for the Email and Calendar story, booking example, and device carousel. Blog posts, guides, and comparison pages are generated from Markdown.

| File | What it is |
| --- | --- |
| `site/index.html`, `site/home.css`, `site/home.js` | Homepage and the Email, Calendar, Assistant, and Booking stories. The HTML shows the completed story for reduced motion and browsers without JavaScript. |
| `site/privacy.html`, `site/terms.html`, `site/styles.css` | The policy and terms, and the styles they (and 404) use. |
| `site/404.html`, `site/robots.txt`, `site/_headers` | Not-found page, crawler rules, cache and safety headers. |
| `site/assets/img/` | Made by `build_site.py`. Don't edit by hand. |
| `site/assets/fonts/` | IBM Plex Mono for the front page; Instrument Serif and Nunito for the others (SIL Open Font Licence, texts alongside). |
| `site/assets/img/social-email-calendar.png`, `site/assets/video/social-email-calendar.mp4` | Homepage link previews at 1200×630. Editorial and Calendar pages can still use the existing `social.png`. |
| `record_social_video.mjs` | Captures the homepage still and video from the same layout. Run `npm ci` first and use ffmpeg. Pass `--image-only` for the still alone or set `BANANA_CHROMIUM_CHANNEL=chrome` to use installed Chrome. |
| `build_site.py` | Turns marketing captures into site images, exports the current icon master and copies the retained social artwork. |
| `check_site.py` | The site's rules: links, images, claims, weight. Run before a deploy. |
| `wrangler.toml` | Cloudflare Workers settings (static files only). |

## Change it and publish it

```sh
python3 LandingPage/build_site.py      # after tools/app-store/generate.py --flavour email-launch
python3 LandingPage/check_site.py      # must pass
LandingPage/publish.sh                # builds/checks content, then deploys (Wrangler login required)
```

To look at it first: `cd LandingPage/site && python3 -m http.server 8000`.

## Email launch homepage

The opening animation follows a scheduling email through a calendar check, a reply, and the Busy blocks that update across calendars. The feature sections use native Email, Plan, and Ask Banana captures. The Ask Banana section shows the iPhone conversation on smaller screens and Chat next to Calendar on wider screens.

The screenshot carousel loops through iPhone, iPad, and Mac. It advances every five seconds while in view and stops autoplay for the rest of the page visit after interaction. It honors reduced motion. Open `/#screenshots` in the local preview to check the carousel.

For changes to the homepage or launch copy, build the content and run the site checks.

```sh
uv run --locked LandingPage/build_content.py
python3 LandingPage/check_site.py
```

Current visual identity: IBM Plex Mono, the dimensional yellow mascot, cream/ink/yellow and pastel
scene panels. The earlier editorial-serif concept is historical. `Brand/README.md` and the
current-direction note at the top of `HANDOFF.md` describe the shared website/store identity.
The site builder uses the current icon master and retains the calendar-scene social artwork.

## When Banana is on the App Store

`store.json`'s `appStoreUrl` is the switch. Empty, the pages offer the direct Mac download and the
iPhone and iPad TestFlight beta. Set it to the address App Store Connect gives the published app
(`https://apps.apple.com/app/…/id…`), run `uv run --locked LandingPage/build_content.py` and
`check_site.py`. All public install links and structured data then point to the App Store.
TestFlight stays separate. Existing direct Mac installations keep the signed updater and download
endpoint. `store_links.py` holds the copy for both states.

The Calendar, Email, and Assistant images use native captures from
`AppStore/Generated/email-launch/raw/`. The homepage iPad Day view is captured separately
in `assets/screenshots/email-launch/ipad/raw/`. Run `python3 LandingPage/build_site.py captures`
after updating the captures.

## Lines that will go out of date

- **The policy and the terms are dated 9 November 2026.** Change the date with any change to them.
  The policy describes the Banana account and its service; keep it in step with
  `docs/design/ACCOUNTS.md` and `Service/`.
- The download area lists iPhone and iPad on iOS 26.1 and Mac on macOS 26. The published App Store configuration and the prepared Email launch media have their own listing profiles. [Platform targets](../project.yml) · [Store media](../tools/app-store/README.md)
- The copy rules are `HANDOFF.md`'s: no App Store link until `store.json` names one, price, testimonial, user count or
  launch date; nothing under “Claims to avoid”; podcast ad skipping is not mentioned.

Node tooling: use Node 24.22.1 (October 2026 security release), pinned in this folder’s `package.json` and the repository’s `.node-version`. The deployed site is static Workers assets and does not run Node.

Brand exports use the approved dimensional mascot in `Brand/`. Run `tools/app-store/brand.py`
for native/website icons; `build_site.py` also synchronizes the cloud app’s separate
`Service/public/app/assets/mark.svg` and favicon. Deploy both Service environments after
changing those assets. Icon URLs are versioned in the page shells to avoid stale browser caches.

## Blog publishing

The blog is for engineering stories and product development, not a help center. Calendar guides are generated separately from `content/guides/` at `/guides/<filename>/` using the same draft and date rules. The Calendar overview lives in `templates/calendar.html`.

The public blog is `/blog/`; articles live at `/blog/<filename>/`. RSS is `/blog/feed.xml`.
The blog, about page, feed and sitemap are generated by `build_content.py` using pinned
MIT-licensed markdown-it-py 4.0.0, with HTML disabled. No client framework or CMS is required.
The dependency lock is `build_content.py.lock` (`uv run --locked` respects it).

The product overviews come from `templates/calendar.html`, `templates/email.html`, and
`templates/local_ai.html`. Comparison articles live in `content/compare/` and specify
`Calendar comparison` or `Email comparison` in their metadata. The category controls which
list they appear in and whether the comparison points to Calendar or Email.

1. Copy `content/post-template.md` into `content/posts/your-url-slug.md`.
2. Write the title, description, real publication/update dates, category and Markdown body.
   Keep `draft = true` while working. A missing draft flag fails rather than publishing.
   The first paragraph should answer the title's question; use `##` headings, real examples,
   useful internal links and sources for external claims. Never invent testimonials or results.
3. Preview drafts separately:
   `uv run --locked LandingPage/build_content.py --preview --out /tmp/banana-blog-preview`.
   Serve that folder with `python3 -m http.server 8898 --directory /tmp/banana-blog-preview`.
   Preview pages carry noindex and a preview banner. Never deploy the preview folder.
4. When ready, set `draft = false`, set the publication date, and run `LandingPage/publish.sh`.
   The command regenerates only published content in `site/`, validates every page, and deploys.
   Future-dated posts wait until a build on/after their date; there is no background scheduler.
5. Commit the post and generated outputs together. Keep published URLs stable; add a redirect
   for a deliberate rename. Updating a post must use its actual edit date, not a daily build date.

The current byline links to the real Banana team at `/about#team`; add a genuine author profile
before changing the byline. Markdown images currently fail the build so no unsized images slip
in; add image dimensions/template support before publishing inline photos. Text links work.
RSS currently supplies summaries with links to full articles. The preview is local, not authenticated;
only bind a draft server to a trusted interface and stop it when finished.

Checks (run from the repository root):

```sh
uv run --with markdown-it-py==4.0.0 --with markdownify==1.2.0 python -m unittest discover -s LandingPage -p test_content.py
uv run --locked LandingPage/build_content.py
python3 LandingPage/check_site.py
# With Wrangler dev running on port 8897; headless, no desktop input:
volta run --node 24.22.1 node LandingPage/check_layout.mjs
```

`check_site.py` includes sitemap coverage, metadata, structured-data parsing, internal anchors,
article links, and the existing claims/image/byte checks. The homepage budget includes the linked
styles, scripts, and their decorative assets. This is a byte check,
not a physical frame/input performance result. See `docs/seo/2026-10-27-review.md` for the audit,
remaining account-level work and the recurring content review checklist.

The content build generates the footer, `/llms.txt` and a Markdown alternate for each sitemap URL. Directory pages use `index.md`. Other pages use the page name plus `.md`. Markdown and the reading index use absolute production links. Run the normal content build when page copy changes.
