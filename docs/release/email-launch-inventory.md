# Banana Email launch inventory

## Coordinated production release

Follow the [current release sequence](RELEASE-PROCESS.md#coordinated-email-launch).
Email ships to everyone with the production app. Gmail permission is required to connect a
mailbox. Use the [Email listing](../../tools/app-store/metadata/email-launch/en-US/), confirm
reviewer access without any trial grants, and hold public changes for one launch window.
The inventory below records the earlier planning baseline and does not establish current readiness.

## Website candidate

The website candidate is in [LandingPage/site](../../LandingPage/site/). It presents Email as part of the regular release alongside Calendar, Assistant, and Booking. The homepage, Email overview, comparisons, About, Support, Privacy Policy, metadata, and reader exports use release copy. The download buttons point to the App Store and the standard Mac download. TestFlight is a text link below them.

Confirm Google approval and that the linked App Store and Mac builds include Email before publishing this candidate. Overnight drafting is described as a Mac feature. The current drafting tools can check calendars, so the hero shows the person moving the event and Banana updating the Busy blocks.

Inventory as of 5 December 2026. The public homepage and About page still say Email is planned. Support explains how to connect Google Calendar. The live Privacy Policy already covers Gmail and Google Contacts in the separate Banana Beta app, with a Limited Use statement. The published agent-harness article still says Mail is in Beta while Google reviews Gmail access.

**The decision that drives the copy and assets is which channel gets Email first.** Map App Store, public TestFlight, direct Mac Stable, direct Mac Beta and web separately. For each, record supported devices and OS versions, account eligibility, and whether this release includes sender photos, notifications and AI drafting. Use the same matrix for screenshots, download links, review materials and public claims.

## Google review and disclosures

| Surface | What to verify or update |
| --- | --- |
| Public homepage, Privacy Policy and OAuth Branding | Make the Gmail client functionality clear on the homepage while accurately describing its current availability. Confirm the production consent screen points to the public homepage and same-domain Privacy Policy, and that the app name, logo, support contact, authorized domains and redirect URLs match. [Google brand verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/brand-verification) |
| [Privacy Policy](../../LandingPage/site/privacy.html) | The Beta section is already live, despite the older reviewer draft marking publication pending. Reconcile the policy with the build under review and the production service, including messages, attachments, drafts and sending, Gmail push, server and device copies, storage and retention, sender pictures and Contacts, third parties, account disconnect and deletion, and any AI processing in scope. Keep the Limited Use disclosure. Update the availability wording and policy date when the applicable channel changes. Regenerate its Markdown export. [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy) |
| Production OAuth Data Access and review package | The [reviewer reply draft](google-oauth-verification-reply.md) records requests for scope justifications, an exact Console-to-app scope match and a fresh video. Check the current reviewer thread and Console against the exact candidate, including Gmail, both Contacts scopes and the Calendar/sign-in scopes. Confirm reviewer access and the restricted-scope security assessment status. Google classifies `gmail.modify` as restricted and requires an assessment when the data is stored on or transmitted through servers. [Gmail scopes](https://developers.google.com/workspace/gmail/api/auth/scopes) |

## Homepage launch redesign

The homepage tells one story today. Three calendars feed into one day, then the page explains Busy blocks and shows that day in the app. Email changes the product story from the first headline through the final download. Give Gmail and Calendar each a visible place on the page, with a real product view near each claim. Decide how much prominence each gets once the first shipping channel is set.

| Current section | Copy, layout and assets to revisit |
| --- | --- |
| Header and footer | Give visitors a direct way to find Mail and Calendar. Pick the primary download for the build that carries Mail. Regenerate the footer directory if Mail gets a page. |
| Hero | Replace “Many calendars. One you.” and its Calendar-only subhead with a product promise that includes Gmail and Calendar. Put recognizable product UI near the headline and the eligible download. |
| Animated calendar scene | The Work, Personal and Studio artwork, moving Busy blocks, connectors and final daily plan all explain Calendar. Move the scene to the Calendar portion of the page or rework the lead visual to show both parts of Banana. Keep the text alternative and reduced-motion view in sync with the chosen visual. |
| Busy blocks and “Also on your plan” | Group the Busy-block mini-diagram, guide link and travel, weather, reminders and routines under Calendar. Give Mail comparable product evidence, such as an inbox, a readable thread or a real triage action, using only workflows in the release. |
| Device gallery | The existing iPhone, iPad and Mac images show Plan. Capture a matching set of Calendar and Mail views from eligible builds using sample data. Choose which shot leads on small screens. Update responsive crops, captions, image descriptions and the iPad/Mac switch and enlargement behavior for any new views. The [asset builder](../../LandingPage/build_site.py) currently imports Calendar-only captures. |
| “Coming later,” FAQ and closing download | Rework the roadmap section and Calendar-only account explanation. Answer Gmail compatibility, which build includes Mail and how to connect it. Match the closing download links and device requirements to the hero. |

Review the new homepage at phone and desktop widths. A visitor should be able to identify Gmail and Calendar, see what Mail looks like, and find a download that includes it. Check the static reduced-motion presentation, keyboard navigation and screenshot enlargement if retained.

## Website and previews

| Surface | What to prepare for launch |
| --- | --- |
| [Homepage source](../../LandingPage/site/index.html) | Update the sections above together so the launch copy, scene, gallery, metadata and download links describe the same product. |
| Open Graph and social previews | Update the homepage title and description, OG title and description, image alt text, and X card output. Replace or add the 1200×630 image via the [asset builder](../../LandingPage/build_site.py) and account for the separate [OG video](../../LandingPage/record_social_video.mjs) used in Messages. Review the calendar-focused default image and alt text in [the content builder](../../LandingPage/build_content.py), which feed multiple pages. Preserve relevant page-specific previews. Check live unfurls and cached previews after publication. |
| [About and download copy](../../LandingPage/store_links.py) | Replace the generated “Email and other modules are planned” line when applicable. Update support and download channel copy through its source, and keep `store.json` as the source of the actual App Store URL. Verify the App Store, Stable DMG, Beta DMG and TestFlight links against what each build contains. |
| [Support](../../LandingPage/site/support.html) and [Terms](../../LandingPage/site/terms.html) | Add the Gmail setup path, missing or denied permission recovery, Workspace admin restrictions, how to disconnect and delete, and how users can tell whether their build includes Mail. Review Terms and the footer’s trademark line for Gmail references or newly applicable provisions. |
| Search and site navigation | Update homepage search metadata and the generated `SoftwareApplication` structured data. A dedicated Mail page is a launch content decision. If added, give it a canonical URL, an entry in the navigation and sitemap, and its own social preview. Regenerate the footer directory, `llms.txt` and Markdown alternates through the [site build](../../LandingPage/README.md). Keep Calendar guides and comparisons focused on Calendar, and check shared product claims and CTAs. |
| [Published agent-harness article](../../LandingPage/content/posts/building-my-own-agent-harness.md) | Update the time-sensitive Beta and pending-review paragraph when its availability changes. Keep general Mail and Pi Durable drafting availability distinct. Refresh canonical HTML and Markdown from the source. Prepare launch notes or an announcement using the verified feature and platform list. |

## Distribution and adjacent surfaces

| Surface | What to prepare if the channel ships Email |
| --- | --- |
| App Store | Replace the calendar-only [listing inputs](../../tools/app-store/metadata/calendar-only/en-US/) where applicable, including description, promotional text, keywords, What’s New, screenshots and any preview video. Prepare App Review notes and demo access for the exact build. Reassess App Privacy answers and the generated privacy manifest for the Gmail and Contacts data flow. |
| TestFlight and direct Mac | Update [TestFlight materials](../../tools/app-store/testflight/) for any participating group. Prepare Mac GitHub release notes and Sparkle feed notes for any participating direct channel. Confirm that website CTAs and support copy lead to the right build. |
| Release gates and in-app consent | The current [build configuration](../../Config/Base.xcconfig) and [archive check](../../tools/check-release.sh) restrict Email. A broader release also needs a deliberate change to channel eligibility and the service’s [Email feature gate](../../Service/src/feature-access.js). Verify first connection, existing-user reauthorization, partial or denied grants, reconnect and disconnect on each shipping channel. Follow the [release process](RELEASE-PROCESS.md) for separate Apple and production approvals. |
| GitHub and external links | Update the [README’s availability table and data-flow claims](../../README.md), release notes, and any public profiles or launch posts that still describe Banana as calendar-only. Keep the native app’s availability separate from the web workspace’s actual capabilities. |

## Historical publish order, superseded by the coordinated release

1. Reconcile the live homepage and policy with the Google review package while describing current availability accurately.
2. Prepare public launch copy, screenshots, social image and video, and channel-specific distribution materials in parallel.
3. Switch launch claims and download links as each eligible build becomes publicly available. Regenerate the site, run its content and layout checks, then verify live links, privacy and support pages, and shared previews.

## Implementation and verification checklist

Baseline observed on 5 December. All 23 live sitemap URLs returned an Open Graph image tag. Twenty-two use the same calendar image and the calendar-rendering article has its own. Replacing the shared image in place therefore changes previews across the site. The current local checker passes at 190 KB for the first screen, 327 KB for the full page and 725 KB for the combined image and video.

- [ ] **Capture list.** For each supported device, plan the exact inbox, conversation and action to capture, the sample Gmail account, and the build/channel. Trace each image to its uses in the hero, device gallery, Mail feature page if added, social previews, App Store and announcements. Include responsive crops and enlarged images. Preserve a Plan capture where it supports a Calendar claim. Use [the store capture manifest](../../tools/app-store/manifest.json) and [screenshot recipes](../../tools/app-store/metadata/calendar-only/screenshots.md) for the store set. Review the [App Store preview storyboard](../../tools/app-store/app-preview-storyboard.md) if a preview ships.
- [ ] **Preview production.** Replace or supplement the retained [calendar social artwork](../../LandingPage/assets/brand/social-calendar-scene.png) at its source. The [video recorder](../../LandingPage/record_social_video.mjs) targets elements inside the existing calendar scene, so revise its shot list and selectors if the composition changes. Review title, description, URL, image/video dimensions and alt text together. The [asset cache rules](../../LandingPage/site/_headers) cache image and video paths for a day. Decide on versioned URLs or cache invalidation and check actual refreshed unfurls in Messages and the share targets used at launch.
- [ ] **Generated pages and app links.** Update the Calendar-only introduction baked into [reader exports](../../LandingPage/reader_exports.py), where a new Mail route is grouped, and the footer’s hard-coded link list. Check generated Markdown, canonical headers, sitemap and internal links. Inspect the Calendar overview, comparison and guide hubs, About, Support, Privacy, Terms, and the 404 page for shared metadata or navigation. If publishing an announcement as a post, verify its RSS entry, dates and article preview. Verify that web and booking pages describe their own capabilities and link back to the right public pages.
- [ ] **Distribution assets and routing.** Match the App Store copy, screenshot ordering, locale and device sets, App Privacy answers and review notes to the exact listing and candidate. Check TestFlight description and test instructions for the actual group. For direct Mac, verify the [download redirects](../../LandingPage/site/_redirects), per-channel Sparkle feed and release metadata, and the GitHub release download against each other. Test both fresh download and update paths for the channels that change.
- [ ] **Checker coverage.** [The site checker](../../LandingPage/check_site.py) assumes three room images, fixed OG asset paths and mandatory homepage wording about Apple Intelligence and medical advice. Review those assumptions when content moves. Keep checks for truthful claims, public routes, previews and all downloaded assets, including any new art injected by JavaScript. Preserve the existing 320 KB first-screen, 900 KB full-page and 10 MB combined preview budgets. Extend [the layout check](../../LandingPage/check_layout.mjs) to cover any new Mail route and verify the hero, gallery and CTAs at narrow and wide widths. Run the [live audit](../../LandingPage/audit_live.py) after publication and check keyboard, reduced-motion and image-loading behavior for the changed sections.
- [ ] **Final availability check.** Compare what the live site, OAuth consent and policy, store pages, public TestFlight description, direct Mac downloads and release announcements promise. For every advertised Mail download, confirm a first-time user can get the right build, connect an eligible Gmail account and open the inbox. Confirm the Calendar-only path still works on channels that have yet to ship Mail.
