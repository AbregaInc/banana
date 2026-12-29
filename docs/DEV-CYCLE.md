# Dev cycle — how to change this app without breaking the one the owner uses

Current cross-platform consolidation and rollout plan: [Banana Cloud, feature access and release channels](design/CLOUD-AND-RELEASE-PLAN.md) (4 November 2026). Implementation status and acceptance criteria are tracked there.

Written after a session that cost a day: a debug build was uninstalled from the production
iPhone to clear a stale Shortcuts registration. That single command deleted the app's data
container, revoked **every** permission grant, and removed the paired Watch app. Reinstalling
restored none of it. The rest of the day was spent discovering the consequences one at a time —
missing reminders, a dead Watch app, permissions that could not be re-requested — each found by
the owner before it was found here.

None of that was necessary. The Mac already had the answer and it wasn't used.

## Choose the channel explicitly

Use Dev for manual development installs. The [release process](release/RELEASE-PROCESS.md)
defines the public channels. Production uses the App Store. TestFlight uses the primary iPhone
and iPad identity with Watch, so it replaces the App Store installation on that device. It uses
the Beta service, cloud container and credential group. Mac Beta is a direct download.

The following table describes the separate local Beta installation used for fixtures.

| | Production | Beta (test here) |
|---|---|---|
| iPhone and iPad | `com.boris.banana` | `com.boris.banana.beta` — "Banana Next", green icon. TestFlight's "Banana Beta" uses `com.boris.banana` |
| Mac | `com.boris.banana` | `com.boris.banana.beta` — "Banana Beta" (was `.mac.beta` until 18 Oct 2026) |

Separate bundle ids mean separate data containers, separate TCC permission grants, and separate
Home Screen icons. These isolate app storage, not external accounts: two apps connected to the
same Google calendar can still affect the same provider data. The write safeguards below remain
required.

```sh
tools/ios-install.sh beta
tools/mac-install.sh beta

tools/ios-install.sh prod      # prompts for confirmation
tools/ios-install.sh owner     # production identity with the optional modules; prompts for confirmation
tools/mac-install.sh prod
```

**Manual development installs** use `tools/ios-install.sh dev <device-udid>` and
`tools/mac-install.sh dev`. These require an explicitly selected target and permission to install.
See [build presets](design/FEATURE-ACCESS.md#build-presets).

**Beta requires an account grant for Body.** The grant covers Workouts, Sleep, Trends,
Food and Taken. Health access also requires the appropriate Apple permissions. The paired Watch
receives a time limit from iPhone. See [feature access](design/FEATURE-ACCESS.md#body-on-beta).

| Outside the app | Stable | Beta |
|---|---|---|
| Google Calendar | connected accounts with Google write permission | connected accounts with Google write permission |
| Gmail | Email disabled | account-level Email access and a Gmail modify grant from Google |
| Google sign-ins (keychain) | `com.boris.banana.google-accounts` | `com.boris.banana.beta.google-accounts`: signing in or out of one never touches the other |
| Apple Reminders | every list | reads and changes every list (including "Banana Beta"; isolated Dev/Pi builds stay fenced to "Banana Dev" / "Banana Pi") |
| Apple Health | Omitted in the App Store preset | Eligible iPhone users can read and save with permission. Pi and Dev keep writes off. |
| Nearby devices | `_banana-audio._tcp` | `_banana-beta._tcp` |

App-specific write rules are covered by `AppVariantTests`. Reconnect in Settings › Accounts renews Google permissions.

**Beta uses a separate staging iCloud namespace.** iPhone Beta and Mac Beta share
`iCloud.com.boris.banana.beta` and the matching KVS identity, so settings, progress, backups, voice
notes, and transcripts sync between them exactly as they do in production. Neither Beta App ID is
entitled for `iCloud.com.boris.banana`, and Beta code has no legacy-container fallback, so it cannot
read or write production sync data. TestFlight embeds the Watch app and complication, Calendar
widgets and alarm Live Activity. The Beta agenda and Watch calendar each have a separate keychain
group. A local development install does not add a second copy of the TestFlight widgets.

## Never do these

- **`devicectl device uninstall`.** Deletes the data container, revokes every TCC grant, removes
  the paired Watch app. Install-over preserves all three. There is no problem this solves that
  a beta install doesn't solve better.
- **Install to a production device without being asked.** Build, commit, say what's ready. The
  decision to put something on a device belongs to the person whose device it is.
- **`screencapture` of the whole screen.** It captures whatever else is on the desktop. Use the
  Simulator, or a window-scoped capture.
- **`git --no-optional-locks`.** It suppresses the index refresh, so `git status` reports a clean
  tree over real uncommitted changes. Work committed today nearly went missing this way. If git
  is slow or hanging, the cause is usually a wedged `fsmonitor--daemon`:
  `git config core.fsmonitor false`.


## The Watch, and why the pair drifts

A Watch app can arrive three different ways, and they do not stay in step:

| Route | Installs the Watch app? | Notes |
|---|---|---|
| `devicectl device install` to the iPhone | **No** | Install-over of the phone app only. The Watch keeps whatever it had. |
| TestFlight | Yes, via Watch app on iPhone → Available Apps | The only route that reliably pairs both sides at the same build. |
| Xcode, BananaWatch scheme | Yes, that build only | Leaves the Watch ahead of or behind the phone. |

Development builds **cannot** be installed from the Watch app on iPhone — that route is for
App Store and TestFlight builds. It fails with no useful error, which reads as the Watch being
broken rather than the build being ineligible.

**For a distributed Watch build**, use the iOS TestFlight archive and verify the phone and
Watch versions match. The companion travels with the iOS build. Use the Watch app’s Available
Apps section to install it after installing the phone build.

### Telling what is actually on each

**Settings › Versions** shows this iPhone's build and, once the Watch app has connected, the
Watch's — with a warning when they differ. The Watch reports its version alongside its episode
inventory on activation, so opening the Watch app is enough to refresh it.

Check that row **before** debugging anything that spans both devices. A session was lost to a
Watch running older code while every symptom pointed somewhere else.

## Verify in this order

1. **Simulator.** Most UI is fully verifiable here — onboarding, empty states, pickers, list
   rows, map routes. Costs nothing and touches no real data.
2. **Beta on device.** Anything needing real hardware: Apple Intelligence, live calendar and
   reminder data, notifications, background behaviour.
3. **Production.** Only what genuinely cannot be tested elsewhere — chiefly the Watch app — and
   only with explicit agreement first.

## Permissions are expensive; treat them that way

A granted permission is slow to rebuild and, in some states, impossible to re-request: iOS does
not list an app under Settings › Privacy for a permission still in `notDetermined`, so there is
nothing for the user to toggle. The app has to be able to ask.

Every permission now has a request path in **Settings › Permissions** that does not depend on
onboarding. Onboarding runs once and never again — `onboardingCompleted` survives an iCloud
restore — so it must never be the only place a permission can be requested. When adding a
permission, add it there too.

Two failure modes to check for by hand, because both have shipped here more than once:

- **A request that returns the request's own value instead of the recorded status.** `try?`
  turns a throw into `false` even when the grant landed, and macOS can report a request granted
  while recording something less. Always re-read `authorizationStatus` and return that.
- **A cached authorization flag nothing refreshes.** EventKit and MusicKit authorization are not
  observable, so a computed property never tells SwiftUI anything changed and the "not connected"
  card stays on screen after a successful grant. Mirror it in a stored `@Published`, and re-read
  it on foreground.

## Cloud Dev

Use the separate Dev identity when testing the staging cloud service:

```sh
tools/ios-install.sh dev <device-udid>
tools/mac-install.sh dev
```

Both select `DevelopmentCloud`. Configure `BANANA_GOOGLE_CLIENT_DEV`,
`BANANA_GOOGLE_SERVER_CLIENT_DEV`, and `BANANA_SERVICE_HOST_DEV` in the ignored local
configuration. The installer refuses missing settings or settings shared with production.
The native Dev client belongs to the staging Google project; its web client authorizes
server access. Staging accepts that native audience through `GOOGLE_DEV_APP_CLIENT_ID`.
Existing staging client audiences remain valid. Never add the Dev audience to production.

Dev has separate app storage and credentials, uses Banana Cloud staging, and compiles Email.
Email access still requires the existing Banana account's feature eligibility. Local Beta
remains available for experimental features and fixtures; TestFlight uses the primary app identity.
