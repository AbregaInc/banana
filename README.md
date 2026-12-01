# Banana

Banana is a daily planner and assistant for iPhone, iPad, Mac, and Apple Watch, paired with an AGPL-3.0 backend and web companion in [`Service/`](Service/README.md). The native clients are built in Swift with UIKit, AppKit, and SwiftUI around multi-account Google Calendar coordination, fast timeline rendering at large event counts, local MLX tool execution with `pi-durable`, and self-hostable sync.

[App Store](https://apps.apple.com/us/app/banana-daily-planner/id6792318022) | [Mac Stable](https://bananatheapp.com/download/mac) | [Mac Beta](https://bananatheapp.com/download/mac-beta) | [TestFlight](https://testflight.apple.com/join/47yxmU8U) | [Web app](https://app.bananatheapp.com/) | [Site](https://bananatheapp.com/)

<p align="center">
  <img src="docs/readme/assets/mac-assistant.png" width="820" alt="Banana for Mac showing five-day calendar across three Google accounts with travel-time blocks and the Ask or add assistant panel">
  <br>
  <sub>Five-day Plan view across three Google accounts on macOS with travel buffers and the Ask or add assistant panel.</sub>
</p>

<table>
  <tr>
    <td align="center" width="25%">
      <img src="docs/readme/assets/phone-plan.png" width="200" alt="Banana iPhone Day view showing events, overdue reminders, and travel buffers">
      <br>
      <sub>Day timeline, reminders, and transit buffers</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/readme/assets/phone-busy.png" width="200" alt="Banana iPhone onboarding showing cross-calendar Busy copies across three Google accounts">
      <br>
      <sub>Cross-calendar Busy block setup</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/readme/assets/phone-assistant.png" width="200" alt="Banana iPhone Ask or add assistant showing schedule summary routed to a paired Mac">
      <br>
      <sub>Assistant queries routed to your Mac</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/readme/assets/phone-desktop-link.png" width="200" alt="Banana Desktop Link settings showing local network and Tailscale status">
      <br>
      <sub>Desktop Link over LAN or Tailscale</sub>
    </td>
  </tr>
</table>

## What it does

### Multi-account Google Calendar and Busy blocks

- Combines calendars across multiple Google accounts alongside reminders and system wake alarms (`AlarmKit`) in one timeline.
- [Busy blocks](https://bananatheapp.com/guides/how-busy-blocks-work/) mirror your occupied windows onto other selected calendars as generic `Busy` events without exposing event titles, deduplicate existing third-party busy copies such as Reclaim copies, and add walking or driving buffers around located events.
- Includes 1-on-1 scheduling links served through [`Service/`](Service/README.md) at `book.bananatheapp.com/<slug>`.

### Local AI and Desktop Link

- Natural-language search, schedule Q&A, and calendar edits run through structured native tool calls backed by `pi-durable` (`1.7.0`, pinned in [`Config/Package.resolved`](Config/Package.resolved)).
- On Apple silicon Macs running macOS 26.2 or later, Banana bundles [`mlx-serve`](docs/design/PI-LOCAL-MODEL.md) (`26.11.4`) and picks a quantized MLX model sized to your Mac's unified memory in [`PinnedModelFiles.swift`](Banana/Pi/PinnedModelFiles.swift) (`MacInferenceTier.select`). Downloads run only when you start them (`LocalModelDownloadPolicy`) and verify every file with SHA-256:

| Mac unified memory | Pinned Hugging Face model | Download | Runtime RAM | Notes |
| --- | --- | --- | --- | --- |
| 32 GiB or more | `mlx-community/gemma-4-26b-a4b-it-4bit` | 15.4 GB | ~13.5 to 17.9 GB | Default high-memory tier |
| 24 GiB | `mlx-community/NVIDIA-Nemotron-3.5-Bolt-E4B-OptiQ-4bit` | 6.56 GB | ~6.2 to 8.5 GB | Vision sidecar omitted |
| Under 24 GiB / fallback | `mlx-community/Qwen3.5-4B-4bit` | 3.1 GB | ~3.8 to 4.7 GB | Compact local fallback |

- When no Mac model or Desktop Link endpoint is active, Banana falls back to Apple Foundation Models on supported OS releases.
- **Desktop Link** ([`Banana/Pi/`](Banana/Pi/)) connects iPhone and iPad to a paired Mac's local model over your LAN, over Tailscale, or through an end-to-end encrypted relay using `HKDF-SHA256` and `ChaCha20-Poly1305` (`ChaChaPoly.seal` / `open` in [`DesktopCloudRelay.swift`](Banana/Pi/DesktopCloudRelay.swift)).

### Wake alarms and optional modules

- All channels include `AlarmKit` wake alarms that fire through system silent mode and optionally hand off playback to subscribed podcasts or Apple Music once you open the app (details in [`docs/features/alarm-podcast-fitness.md`](docs/features/alarm-podcast-fitness.md)).
- Non-App-Store builds optionally compile in HealthKit workouts (`workouts`), food/nutrition logs (`food`), speech-transcribed voice notes (`notes`), podcast playback and Apple Watch sync (`podcasts`), and Beta-only Gmail (`email`). Excluded modules are stripped at build time along with their linked frameworks, entitlements, Info.plist usage descriptions, background modes, and privacy manifest entries via [`Config/Modules.json`](Config/Modules.json).

## Channels and build flags

A single `main` branch feeds all four distribution channels using build flags in [`Config/Base.xcconfig`](Config/Base.xcconfig) and [`docs/release/RELEASE-PROCESS.md`](docs/release/RELEASE-PROCESS.md):

| Channel | Distribution | Modules flag | Email | Local AI |
| --- | --- | --- | --- | --- |
| App Store | App Store Connect (iOS/iPadOS) | `BANANA_APP_STORE_MODULES` empty (Plan + Assistant only) | `BANANA_LOCAL_EMAIL = NO` | `YES` |
| Stable | TestFlight + direct Mac download | `BANANA_MODULES` enables `workouts`, `food`, `notes`, `podcasts` | `BANANA_LOCAL_EMAIL = NO` | `YES` |
| Beta | Beta TestFlight + Mac Beta | `BANANA_MODULES` enables all modules (`BANANA_UNRELEASED = YES`) | `BANANA_LOCAL_EMAIL = YES` | `YES` |
| Web / API | Hosted or self-hosted [`Service/`](Service/README.md) | Node 24 LTS + SQLite or Cloudflare Workers (D1, R2, Durable Objects) | N/A | N/A |

## Engineering and measured performance

- **Strict UI latency budgets** ([`docs/performance/ui-performance-contract.md`](docs/performance/ui-performance-contract.md)): 8.3 ms frame budget for 120 Hz ProMotion, direct manipulation p95 under 10 ms (flagged above 20 ms), general UI transitions targeted at 32 to 50 ms, and a 100 ms hard ceiling including cold caches ([`docs/performance/regression-testing.md`](docs/performance/regression-testing.md)).
- **Physical device calendar benchmark** ([full trace writeup](https://bananatheapp.com/blog/optimizing-calendar-rendering-with-ai/)): replacing `UIScrollView` calendar grids with `UICollectionView` (`UIHostingConfiguration` on iOS, `NSCollectionView` on macOS) was measured with Instruments Animation Hitches on an iPhone 14 Pro loaded with 36,500 events across 12 calendars over 365 days:
  - Week view scroll app update dropped from 14.9 to 15.1 ms p50 (46.1 to 47.6 ms p95, 90.9 to 100.9 ms max) to 2.3 to 2.4 ms p50 (7.2 to 7.3 ms p95, 12.0 to 12.7 ms max).
  - Day block preparation mean dropped from 29.1 ms (104 to 108 blocks) to 16.4 ms (48 blocks).
  - Rendered block image memory dropped from 14.4 MB to 10.0 MB.
- **Idempotent provider operation journal** ([`Service/src/provider-operation.js`](Service/src/provider-operation.js), [`Service/src/operation-sweep.js`](Service/src/operation-sweep.js)): mutating requests write to a SQLite/D1 `provider_operations` table keyed by `(account_id, operation_id)` with SHA-256 canonical request hashes and encrypted dispatch/response blobs. Stale unsent calendar edits return HTTP 412 instead of overwriting newer edits or sending late guest notifications, while dispatched writes reconcile against the provider before retry.
- **Test suites**: 333 Swift test files in `BananaTests/` and 54 Node test files (631 tests in [`Service/README.md`](Service/README.md)) in `Service/test/`.

## Privacy, sync, and self-hosting

- Native calendar and email traffic talks directly to Google unless you turn on web access, booking links, cross-device module sync, or the Desktop Link cloud relay ([`docs/design/ACCOUNTS.md`](docs/design/ACCOUNTS.md)).
- Web/sync sign-in exchanges a Google `serverAuthCode`, shares sessions on Apple hardware via iCloud Keychain, and encrypts provider tokens at rest in `Service/` using `AES-256-GCM` bound to `google_sub` ([`Service/src/crypto.js`](Service/src/crypto.js)).
- Account deletion requires a fresh Google sign-in check, revokes stored Google tokens, and deletes all database rows for the account.
- Health data sync stays off unless explicit consent is recorded, and non-App-Store health/audio/photo privacy keys are omitted from the App Store `PrivacyInfo.xcprivacy` ([`Config/Modules.json`](Config/Modules.json)).
- `Service/` uses plain JavaScript handlers and SQL shared by two supported backends: Cloudflare Workers (D1, R2, Durable Objects) or self-hosted Node 24 LTS with local SQLite (`DATABASE_PATH` and `DATA_DIR`).

## Run it yourself

### 1. Backend API and web preview (no Apple hardware required)

Requires Node `24.22.1` or newer (`24.x` LTS, see `.node-version`). Run the entire backend and web test suite offline against in-memory SQLite with fake Google and APNs transports:

```bash
cd Service
npm ci
npm test
```

Start a local self-hosted server backed by SQLite and a local object directory:

```bash
cd Service
DATABASE_PATH=./banana.db DATA_DIR=./data PORT=8787 npm start
```

Or launch the local UI preview script without Google OAuth credentials via [`Service/tools/web-preview.mjs`](Service/tools/web-preview.mjs):

```bash
cd Service
node tools/web-preview.mjs
```

Open `http://localhost:8899/__preview/login` in a browser to inspect the login, app, and booking pages. See [`Service/README.md`](Service/README.md) for Cloudflare deployment and environment variables.

### 2. Simulator and demo suites (Apple silicon Mac)

Requires an Apple silicon Mac, Xcode `27.1` (with the iOS `26.1+` and watchOS platform runtimes installed), `xcodegen`, and resolved Swift packages in [`Config/Package.resolved`](Config/Package.resolved):

```bash
xcodegen generate
open Banana.xcodeproj
```

Run the sample-data tests ([`docs/testing/demo-mode.md`](docs/testing/demo-mode.md)) or UI test suite from the terminal:

```bash
./tools/demo-tests.sh models
./tools/ui-tests.sh phone
```

### 3. Build for your own iPhone, iPad, and Mac

Copy [`Config/Local.example.xcconfig`](Config/Local.example.xcconfig) to `Config/Local.xcconfig` (gitignored), add your Apple Development Team and bundle identifier prefix, regenerate the Xcode project, and run the install scripts:

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig
xcodegen generate
./tools/ios-install.sh
./tools/mac-install.sh
```

## Current limitations

- **Apple platforms only for native UI**: native clients target `iOS 26.1+`, `iPadOS 26.1+`, `macOS 26.0+`, and `watchOS`. Android, Linux, and Windows have no native app.
- **Web companion scope**: `app.bananatheapp.com` handles account settings, calendar selection, busy-block alerts, booking links, and account deletion rather than full timeline editing.
- **Google Calendar only**: CalDAV, iCloud Calendar, and Microsoft 365 calendar accounts are not supported yet.
- **Email module availability**: Gmail support (`BANANA_MODULE_EMAIL`) is compiled only in Beta builds and source (`BANANA_UNRELEASED = YES`), not App Store or Stable releases.
- **Local MLX and Xcode requirements**: embedded `mlx-serve` inference requires an Apple silicon Mac on `macOS 26.2+` with sufficient unified memory for the chosen model tier; building the full Xcode project requires Apple's watchOS platform component installed.

## Project layout

| Path | Contents |
| --- | --- |
| `Banana/` | iOS and iPadOS app source (`Banana/Pi/` contains local AI and Desktop Link) |
| `BananaMac/` | macOS native app |
| `BananaWatch/`, `BananaWatchWidget/`, `BananaWidget/` | watchOS app and WidgetKit extensions |
| `Shared/` | Shared Swift models and utilities |
| `Service/` | AGPL-3.0 backend API and web app (Node 24 + SQLite or Cloudflare Workers) |
| `Config/` | [`Base.xcconfig`](Config/Base.xcconfig), [`Local.example.xcconfig`](Config/Local.example.xcconfig), [`Modules.json`](Config/Modules.json), and [`Package.resolved`](Config/Package.resolved) |
| `BananaTests/`, `BananaUITests/`, `BananaMacUITests/` | Swift unit/integration suites and iOS/macOS UI test targets |
| `BananaNativePerformanceUITests/`, `PerformanceHarness/`, `PerformanceInfrastructure/` | Instruments performance harnesses and frame-budget test targets |
| `LandingPage/` | Website, documentation guides, and engineering blog posts |
| `tools/` | Build, install, release verification, and privacy-check scripts |
| `docs/` | Architecture notes, performance contracts, release workflow, and [`publication/readiness.md`](docs/publication/readiness.md) |

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md), [`CLA.md`](CLA.md), and [`SECURITY.md`](SECURITY.md). Bug fixes and performance patches are welcome by pull request. User-facing UI changes start with an issue and mockups referencing [`docs/design/UX-PRINCIPLES.md`](docs/design/UX-PRINCIPLES.md). Commits pushed to public branches must pass `./tools/private-text-check.sh --commit HEAD`.

## License

- Native Apple apps, shared Swift libraries, and developer tooling: `GPL-3.0-only` ([`LICENSE`](LICENSE)).
- Hosted and self-hosted backend and web app (`Service/`): `AGPL-3.0-only` ([`Service/LICENSE`](Service/LICENSE)).
- Commercial licensing options, third-party notices, and publication checks: [`LICENSING.md`](LICENSING.md), [`NOTICE.md`](NOTICE.md), and [`docs/publication/readiness.md`](docs/publication/readiness.md).
