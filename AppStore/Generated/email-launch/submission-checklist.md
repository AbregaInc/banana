# Email launch media

The capture configuration enables Email and local AI alongside Calendar. It uses the integrated Email launch branch, native app UI, and sample data. The App Store set covers iPhone, iPad, and Mac.

Use the images in `screenshots/` for the product-page galleries. Optional artwork is in `creative/en-US/`. Use clips in `previews/` with the matching device set in App Store Connect. Review the listing against the exact App Store build when Email is approved for release. Confirm Google sign-in and the reviewer’s test account on that build, and reconcile the app privacy answers with the Email data flows before submission.

Use a regular reviewer account with sample conversations. Exercise a Calendar-only connection,
a Gmail connection without Contacts, an upgrade from the current store build, and disconnection.
Verify that existing Calendar clients keep their transport during staging. No account grant is
needed for production Email. Follow the [coordinated launch](../../../../docs/release/RELEASE-PROCESS.md#coordinated-email-launch)
and wait for manual release approval for both platforms.

App Store Connect changes require the owner's recorded approval for the candidate. The currently published calendar listing has its own package.
