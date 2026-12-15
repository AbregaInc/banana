# TestFlight materials

Use `description.txt` and `review-notes.txt` for the separate Banana Beta app. Verify instructions against
the candidate and provide current What to Test notes for the build. The primary app uses the App Store
release process. A TestFlight upload and sharing with external testers require separate approvals.

## Historical rollout for build 82

These materials describe the main Banana app distributed through TestFlight, not the
separate development-installed Banana Beta app. Both iOS and Mac build 82 are VALID,
assigned to the existing groups, and available for internal testing. External testing
is READY_FOR_BETA_SUBMISSION; no beta review submission has been created under the
owner's Apple review hold. The unpublished public App Store drafts select 82 with
MANUAL release.

Review access uses the native isolated sample-data mode. No Google review credentials
are supplied, and successful sample flows do not establish live integration acceptance
or Apple's acceptance of demo mode as a credential substitute. Keep the exact access
instructions current for subsequent builds. See docs/release/dimensional-brand-82.md
for retained functional evidence and device/performance limits.

The campaign matches bananatheapp.com: “Many calendars. One you.” Podcast ad skipping
remains outside the marketing claims. Never run asc-public-beta.py without --no-submit
while the owner review hold applies.
