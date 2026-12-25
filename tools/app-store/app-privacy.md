# App Privacy answers (App Store Connect › App Privacy)

## Production Email update

The public listing needs an **Emails or Text Messages** declaration for the mailbox content kept by the service. Select App Functionality, linked to the user, with tracking off. Review Contacts for the optional sender photos. Check the app's own manifest, embedded SDKs, attachment extraction, retention and deletion against the final archives and published policy before confirming the shared answers in App Store Connect. Only publish after owner approval.

The table inventories the full source tree. The production candidate includes Email and omits Body, Notes and Podcasts. Use the generated production manifest to scope the inventory. Preserve all disclosures applicable to any live platform. The separate Beta configuration does not determine these responses.

## The first questions

- Do you or your third-party partners collect data from this app? **Yes.**
- Tracking (for every type below): **No.** Banana has no ads or ad SDKs and does not combine
  data with third-party data for advertising or send it to data brokers. Approved guest access
  and service providers are described separately in the privacy policy.

## Each data type

"Linked" means kept against the Banana account. Purposes: tick only those listed.

| Category | Type | Collected | Linked | Tracking | Purposes | Why |
|---|---|---|---|---|---|---|
| Contact Info | **Name** | yes | yes | no | App Functionality | Google profile name retained for the connected account and invitation display |
| Contact Info | **Phone Number** | yes | yes | no | App Functionality | host number entered in native Booking settings when guests should call the host |
| Contact Info | **Physical Address** | yes | yes | no | App Functionality | in-person address entered in native Booking settings and synced in the booking type |
| Contact Info | **Email Address** | yes | yes | no | App Functionality | the Google accounts that make the Banana account |
| Health & Fitness | **Health** | yes | yes | no | App Functionality | with the person's yes: what Banana reads from Apple Health, meals, supplements, medication and doses, kept so the iPad and Mac show them |
| Health & Fitness | **Fitness** | yes | yes | no | App Functionality | with the same yes: workouts with their samples, workout plans |
| Location | **Precise Location** | yes | yes | no | App Functionality | workout routes, where an episode was listened to (if turned on), saved places |
| Contacts | **Contacts** | yes | yes | no | App Functionality | guest picks and optional Google contact photos for senders |
| User Content | **Photos or Videos** | yes | yes | no | App Functionality | meal photos |
| User Content | **Audio Data** | yes | yes | no | App Functionality | voice notes' recordings |
| User Content | **Emails or Text Messages** | yes | yes | no | App Functionality | Gmail message headers, bodies, drafts and attachment content stored for sync and search |
| User Content | **Other User Content** | yes | yes | no | App Functionality | routines, alarms, a day's changes, reminders' timing, podcasts and listening, note text, event alert titles |
| Search History | **Search History** | yes | yes | no | App Functionality | food search picks: the words searched and the food chosen |
| Identifiers | **User ID** | yes | yes | no | App Functionality | the Banana account id |
| Identifiers | **Device ID** | yes | yes | no | App Functionality | a random id per device and its push address |
| Usage Data | **Product Interaction** | yes | yes | no | App Functionality, Analytics | playback progress/listening history synced across devices; optional usage counts per account when signed in |
| Diagnostics | **Crash Data** | yes | **no** | no | Analytics | MetricKit crash reports, no account (DIAGNOSTICS.md) |
| Diagnostics | **Performance Data** | yes | **no** | no | Analytics | MetricKit daily metrics, no account |
| Diagnostics | **Other Diagnostic Data** | yes | yes | no | Analytics | what failed, in the usage counts |
| Other Data | **Other Data Types** | yes | yes | no | App Functionality, Analytics | settings, which modules are on, calendar ids watched; the setup counts |

Not collected by the main app (leave unticked): Other User Contact Info,
Payment Info, Credit Info, Other Financial Info, Sensitive Info, Coarse Location,
Gameplay Content, Customer Support, Browsing History, Purchase History, Advertising
Data, Other Usage Data.

These notes cover the full inventory. Only carry a category into the shared listing when a distributed platform collects it.
- **Search History** is ticked because the picks are kept on the service. A search itself goes to
  Open Food Facts or the NIH, or Apple's podcast directory, and is answered there; that alone is
  not collection.
- **Coarse Location** stays unticked: the service gets the time zone, not a place. Weather and
  travel go to Apple, not to us.
- **Health and Fitness are not used for Analytics.** The change stream counts a health change only
  as type and operation, with no account and no day (DATA-PLATFORM.md §9).
- Native identity and Booking collect name, phone number and physical address outside the sync catalogue.
  Review those fields with the linked App Functionality disclosures.
- Usage sharing is on by default from build 110 and can be changed in Settings. Reconcile Product
  Interaction, Other Diagnostic Data and Other Data Types with Analytics. Check the separate
  treatment of crash and performance data. Playback progress also serves functional sync in
  builds with Podcasts. Keep the production answers scoped to what public builds collect.

## Review before publishing

Verify each active platform and its data processors against [Apple’s privacy categories](https://developer.apple.com/app-store/app-privacy-details/). Changing the embedded manifest does not update the public App Store answers.

The sender picture service associates hashed contact addresses and photo links with the account. Review Contacts for linked App Functionality and confirm deletion after revocation. Disclose the service’s public image lookups, including domain or address hash, separately from a person’s own contacts. Check that opt-out, account disconnection and deletion remove the expected server and local copies. Verify the handling of attachments processed for text search separately from Mac reply drafting.
