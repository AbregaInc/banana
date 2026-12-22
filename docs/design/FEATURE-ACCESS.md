# Feature access

Implementation status: production and staging run `20a230c3` with schema 0020.
Production has no eligibility grants. On 6 November, the existing owner account in staging
received Calendar Cloud and Email testing access until 13 November, after every registered
device reported protocol 1. The existing Beta account was reconnected on 6 November: staging
now has a Calendar server token with list/event scopes and status `ok`. Live Beta Calendar reads now succeed after the Workers transport fix. Gmail consent and
remaining cross-device acceptance remain outstanding; eligibility alone does not grant Google permissions.
Primary iOS/iPad and Mac TestFlight build 97 uses `11ec3140`; distribution evidence is recorded in
[the rollout plan](CLOUD-AND-RELEASE-PLAN.md). Live-provider and device acceptance remain open.
Deploy service/schema support before the clients. Guarded Calendar reads/writes and Mail
reads/label operations exist; complete provider migration and cloud Mail remain unfinished.

Eligibility belongs to the existing authenticated Banana account. The `feature_access` table
is environment-local and defaults to no grants. A connected Google identity is sufficient to
identify the Banana account; Gmail consent is not required to decide tester eligibility.
Never copy an account ID from one deployment into another expecting the same person.

`GET /v1/account` returns a versioned `featureAccess` policy and each linked Google's actual
server-side capabilities. Eligibility, the saved module choice, compiled support, provider
scopes and Beta write restrictions remain separate checks. Missing/unknown policy denies
experimental access. Provider capability is false without a usable server token even if the
identity is linked. Native Calendar tokens do not prove that the server has Calendar access.

The client caches policy for at most 15 minutes, bound to a hash of the service host and
Banana session. The expiry can be shorter for a timed grant. It refreshes account state while
running and on foreground entry. A failed refresh does not extend eligibility. Changing the
session invalidates cached access; a late account response from an earlier session is ignored.
Mail navigation remembers a previously offered module for 24 hours after its live eligibility
expires or is withdrawn. The first loss starts the grace period; repeated denials and failed
refreshes never extend it. The deadline survives relaunch, is bound to the same session and
account, and resets only after a fresh positive policy. Session changes clear it immediately.
Account and eligibility updates wake an already visible Mail source when access recovers;
hidden sources remain inactive. This changes neither the saved module choice nor local data. Live Gmail requests and new
consent still require fresh eligibility; grace never authorizes provider access. Content-free
live/visible/grace transitions and their reason are written to the app journal. Explicit timed
server grants still expire at their configured deadline; presentation grace does not renew them.
An already dispatched request can finish. Fixture visibility does not enable live transport.

Future cloud feature endpoints must call `featureAllowed` against current server state for
each operation. A client's cached policy is never a server authorization credential. Calendar
and Mail endpoints enforce those gates against current account policy. The registered-device
protocol guard rejects provider migration while a known older client remains; it does
not revoke Google credentials held by an old installation.

## Body on Beta

The Beta service uses migration `0049_fitness_access.sql`. Apply it before deploying the
policy reader. The table starts empty. Use the administration command below with
`--environment beta --feature fitness` for the confirmed Banana account. Verify a single
enabled account and the registered devices before distributing. Never grant access to a
second account during this trial.

The grant controls Workouts, Sleep, Trends, Food, Taken and Watch fitness together. The client
requires a current policy even for an open-ended grant. There is no visibility grace period.
Sign-out, revocation on refresh and expiry hide Body while preserving module preferences,
local records, pending edits and sync consent. Core wake plans remain independent. The Watch
receives the phone policy deadline, without an account identifier. Open Beta on the paired
iPhone to renew access before starting an offline workout. Active recordings can finish.
Unacknowledged recordings remain on the Watch for retry. Podcasts and Agenda remain available.

The account grant does not provide Apple Health permission or sync consent. The iPhone can
save a recorded workout and its available route only with permission. Apple Health is a
system store shared across builds. Use synthetic records on a test device for write checks.
Pi and Dev keep Health writing disabled. Previously installed builds retain their earlier
behavior until updated.

## Administration

Use the account ID from the selected deployment's authenticated account/administrative
inventory. Keep real account IDs and operational output outside the public repository.
The tool validates without changing anything unless `--apply` is supplied:

```sh
python3 Service/tools/feature-access.py --environment beta \
  --account '<existing-account-id>' --feature email --access grant \
  --expires '2026-12-01T00:00:00Z'
```

Run the same command with `--apply` to execute using the operator's existing Wrangler
credentials through the pinned Wrangler 4.158.0 CLI (`npx`). The tool requires an explicit receipt
confirming exactly one updated account. Missing accounts, incompatible registered devices and
ambiguous responses return a nonzero exit status. It never creates an account or removes an old
device to bypass the migration guard. Installing Dev beside legacy Beta does not upgrade Beta’s
registration: the existing app must run a compatible build. Revoke with `--access revoke --apply` and omit expiry.
Grants are not deployed as seeds, inferred from email addresses, or enabled for every Beta user.

## Build presets

| Scheme | Configuration | Purpose |
|---|---|---|
| BananaAppStore / BananaMacAppStore | AppStore | Production service and primary identity with the approved feature set |
| BananaBeta | TestFlight | Primary identity, Beta service and data, account-gated Email and Body, Watch companion and complication, Calendar widgets and alarm Live Activity |
| BananaMacBetaDirect | Release | Direct Mac download with the Beta service, separate identity and Sparkle updates |
| BananaDev / BananaMacDev | DevelopmentCloud | Separate `.dev` identity, explicit Dev OAuth/service settings, no legacy iCloud |
| Existing local Beta/Pi presets | Existing local configuration | Fixtures and local experiments; not distribution archives |

Dev settings are blank by default. Populate the `*_DEV` keys in ignored `Config/Local.xcconfig`
only after provisioning an isolated development backend, Google clients and signing profiles.
These schemes do not provision those resources or silently fall back to Beta/production.
The Dev credential services, local root, Bonjour service and Reminders list are separate.
Google writes still use Beta's test-account safeguards. Signed Mac Dev is installed alongside the
primary app. Signed Dev `11692682` is installed on both phones, iPad and Mac, with coexistence
verified. Staging Calendar consent is stored; Gmail consent and live-provider acceptance remain open.

Stable and iOS TestFlight share the existing App Store Connect record. TestFlight replaces
Stable on a device. The Beta service uses separate data. Group membership controls build
access, while account grants control feature availability.
Production policy/schema support is deployed; explicit grants and provider validation remain.

Archive checks inspect the primary app identity: Email requires the `testflight` channel and
a bundle identifier equal to `BananaPrimaryBundleIdentifier`. A nested app cannot authorize
a Stable archive. Use `AppStore` for public submission. The release tools check the
channel and upload receipt before changing a draft. These checks do not constitute Apple/Google approval.
