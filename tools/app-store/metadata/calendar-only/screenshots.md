# Calendar-only App Store screenshots

Captured from a Debug simulator build with exactly the App Store app's modules (none:
`tools/app-store/flavours/calendar-only.xcconfig` gives it `BANANA_APP_STORE_MODULES`, and the
generator refuses a build that carries any other set). Sample data only: the store-capture week,
three dummy accounts (`me@plan.test`, `me@work.test`, `me@home.test`; in the left menu on iPad and in
Settings on iPhone) and Noor Haddad's booking link. No Apple Watch set: this app has no Watch app. Scenes, captions
and crops are in `tools/app-store/flavours/calendar-only.json`.

| # | iPhone 6.9" | iPad 13" (landscape) | Mac | Headline |
|---|---|---|---|---|
| 1 | Plan, Day | Plan, Week | Plan, 5-day week | Every calendar in one day. / Many calendars. One you. |
| 2 | Plan, Week | Plan, Day with the event beside it | Assistant, in the panel beside the week | Your week at a glance. / Every detail, beside your day. / Ask it about your day. |
| 3 | New event, "Lunch with Sam Friday at 1" | New event over the day | Search or ask: "review" | Add it the way you'd say it. / Find it. Or ask for it. |
| 4 (Mac) | | | Routines | Make room for your routines. |
| 4 | Assistant: "What's on tomorrow?", "When am I free?" (written-out answers) | Same, "On your Mac" beside the composer | | Ask it about your day. |
| 5 | Search or ask: "review" | Same, results under the toolbar field | | Find it. Or ask for it. |
| 6 | Routines | Routines | | Make room for your routines. |
| 7 | Forecast opened from Plan, scrolled to Apple Weather's mark | Forecast over the week | | The weather for your plans. |
| 8 | Settings › Accounts & calendars, three accounts | | | Every account. One plan. |
| 9 | Settings › Desktop Link, a Mac linked | | | Linked to your Mac. |
| 10 | Settings › Booking | | | Let people book you. |

Notes
- The Assistant scene is a written-out conversation (`AssistantStore.injectStoreCaptureConversation`,
  `--assistant-canned`): a simulator cannot run a model. Its answers describe the capture's own tomorrow.
  iPhone and iPad show as linked to a Mac (`DesktopAssistantLink.injectStoreCapturePairing`, `--settings-desktop-link`),
  so "On your Mac" and the Desktop Link page are what the app shows once linked.
- The forecast always opens on the week and Apple Weather's mark and legal link
  (`--scroll-bottom`), guideline 5.2.5; `StoreListingTests` holds every set to it.
- The forecast opens from Plan's weather button (`--open-weather`), as a tap does, on every
  device; on a narrow phone the button is in Today's place on the current period.
- Booking is not in the iPad set: alone in landscape it is a narrow form on an empty screen.
- Generate: `python3 -u tools/app-store/generate.py --flavour calendar-only --platform iphone
  --ios-udid <phone>` (then `--platform ipad --keep-output --ios-udid <pad>`). Output:
  `AppStore/Generated/calendar-only/`, copied to `LandingPage/assets/screenshots/calendar-only/`.
- The Mac set opens real windows, so it waits for a slot the owner picks:
  `python3 -u tools/app-store/generate.py --flavour calendar-only --platform mac --keep-output`.
- No Mac forecast shot: a Mac sheet is a window of its own, and the capture of it came back as
  the whole window shrunk with the sheet inside, so the Mac set is the week and Routines.
