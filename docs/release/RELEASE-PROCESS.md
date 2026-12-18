# How Banana is released

One trunk, flags for what differs, the owner's word for anything that leaves this Mac for Apple or for
production. This page is the rule; the scripts enforce it where they can, and say so where they cannot.

Start every release, deploy and upload with:

```sh
python3 tools/release/status.py        # what is live where, what is approved, what was deployed last
```

## 1. The rules

1. **One trunk: `main`.** Everything that ships comes from a commit on `main`. No `release/*` branch holds
   shipped work, and no channel has a branch of its own. A change reaches users by reaching `main`.
2. **Channels differ by flags, not by branches or cherry-picks.** What an app carries is set in
   `Config/Base.xcconfig` per build configuration (section 3); what the service lets an account do is set on
   the server (feature access). The service carries every capability, always; an app asks for what its
   flags allow.
3. **The owner's word, recorded, before anything goes outward** (section 4): to Apple (an upload, a
   submission, listing text, screenshots, the public TestFlight group) and to production (the service). The
   word is for one action, one build and one commit, it expires, and the action spends it.
4. **Every deploy contains what is live.** A deploy that does not drops what the service serves. This is
   how two people deploying from two branches undo each other.
5. **One deploy at a time per target, and every deploy is recorded.**
6. **Production is deployed from `main`.** `--hotfix` is the one named exception, for broken production.
7. **Apps are released by tagging `main`.** `ship-beta.sh` and `ship-stable.sh` fetch, switch the worktree to
   `origin/main` detached (a clean tree only; local `main` may be checked out in another worktree) and re-run
   from there, so any pool worktree can release and none releases its own branch. The Mac tag
   (`mac-beta-v…`, `mac-v…`) names the released commit; the site feed is committed on top and pushed to `main`
   before the site is published.

## 2. Where each thing ships from

| Channel | Source | Flags | Command | Gate |
|---|---|---|---|---|
| **Beta service** (`beta-api`) | any commit that contains the live revision | all capabilities | `tools/release/deploy-service.sh beta` | contains-live, lock, log: **enforced** |
| **Production service** (`api`) | a commit **on `main`** | all capabilities; features gated per account on the server | `tools/release/deploy-service.sh prod --yes-prod` | on-main, contains-live, owner's approval, lock, log: **enforced** |
| **Website** (`bananatheapp.com`) | **clean `main`** | static assets (`LandingPage/store.json`) | `LandingPage/publish.sh` | HEAD = `origin/main`, on `main` or detached (never a feature branch), clean tree, `check_site.py`, log: **enforced** |
| **Beta** | `origin/main` | Full feature set with Watch, Mail and WhatsApp on the Beta service | `tools/release/ship-beta.sh` for Mac Beta, add `--testflight` for TestFlight or `--public-beta` with notes for external testing | Approve each upload, Mac notarization and publication, external testing and device installs separately |
| **Stable** | `origin/main` | Plan, calendar and Assistant on production, with no optional modules or Watch app | `tools/release/ship-stable.sh` for iOS and Mac App Store uploads plus direct Mac (`--hold-mac-app-store` while the Mac launch evidence is missing), then `tools/asc-submit.py N --version V --whats-new F --wait 60 --apply` for review | Approve uploads, Mac notarization and publication, and App Review separately |
| **Owner device** | any commit | Primary identity on production with Workouts, Food, Notes, Podcasts, trip learning, Mail (`BANANA_OWNER_MAIL=NO` leaves it out) and the Watch app; no WhatsApp | `tools/ios-install.sh owner [device-id]`, or `--build-only` | typed yes, owner-variant check, never archived or uploaded: **enforced** |
| **App Store listing** | `tools/app-store/metadata` | flavour of the listing | `update-draft.py`, `upload-assets.py` (`--apply`) | owner's approval: **enforced** |

"Enforced" means the script refuses without it (tests in `tools/tests/`). "Convention" means it is a rule
people and agents keep, and nothing stops a script that is run anyway.

## 3. The flags

`Config/Base.xcconfig` (per configuration) and `Config/Modules.json` decide what each app carries.

| Setting | Stable and App Store | Beta and TestFlight |
|---|---|---|
| App identity | Primary | Primary with the `.beta` suffix |
| Service and cloud configuration | Production | Beta |
| Module selection | `BANANA_APP_STORE_MODULES` (empty) | All user modules plus trip learning and WhatsApp |
| `BANANA_LOCAL_EMAIL` | NO | YES |
| `BANANA_LOCAL_AI` | YES | YES |
| Apple configuration | `AppStore` | `TestFlight` |
| Mac direct update feed | `mac` | `mac-beta` |

The Apple build settings distinguish the two distribution methods. Stable and App Store share the same
feature list and privacy manifest. The direct Mac app also carries the Sparkle updater and its entitlements.
TestFlight uses the separate Beta app record in App Store Connect. Its iOS archive includes the matching
Beta Watch companion and widget. Its Mac app and helper executables use the sandbox. A TestFlight
build cannot be attached to a Stable App Store draft. Use an App Store build for review.

Stable app metadata is generated. `tools/modules/modules.py generate` writes its Info.plist,
entitlements and privacy manifest from the full ones, leaving out what each left-out module owns (its
permissions, background modes, Bonjour services, framework links, resources) and rewriting purpose strings
that described it.

Code that is compiled with no module on must not name a module's own types (the first 1.0.2 archive failed
65 times because the Assistant named Food, Notes and Workouts types outside their fences). `tools/modules/fences.py`
checks that from the source in a second; `testflight.sh ... appstore` runs it before it archives, and the module
check in `check-release.sh` finds the same leftovers in the finished binary.

**Turning an optional module on for the App Store is two deliberate edits**, so it cannot happen by
accident: its name in `BANANA_APP_STORE_MODULES` *and* in `Config/Modules.json` `appStore.allowedModules`.
Without both, `modules.py generate` stops, a test fails, and `tools/check-release.sh` refuses the archive.
Adding one is a release decision for the owner, with App Review's history (4.8, 2.5.1, 2.5.4, 5.2.5) in mind.

## 4. The owner's word

```sh
python3 tools/release/approval.py status
python3 tools/release/approval.py approve upload appstore:ios:205 --quote "<the owner's words>"
```

For `upload`, use `appstore:ios:N` and `appstore:mac:N` for the primary app or `beta:ios:N` and
`beta:mac:N` for TestFlight. Use `stable:direct:N` or `beta:direct:N` for Mac notarization and publication.
Each upload checks the source revision. Other actions include `submit N` for review, `listing text` or
`listing screens`, `beta N` for the public TestFlight group, and `deploy prod` for production.

Only the person acting for the owner records one, **after the owner's message that names this action and
build**, and `--quote` is that message word for word. An agent never records one from its own judgement,
from another agent's message, or from an earlier build's "yes". Approvals live in `~/.config/banana/approvals`
(not the repo), last four hours, and are spent by the action that uses them. Preparing and checking a build
(`prepare`, `check`) never leaves this Mac and needs no approval.

Also the owner's, by convention: merging with an admin override, `--replace-baseline`, `--hotfix`, and
installing a build on his devices.

## 5. Releasing a service change

1. Merge the change to `main` (a reviewed PR). The service's tests run in the deploy.
2. `python3 tools/release/status.py`: what is live, and whether anyone is deploying.
3. **Beta:** `tools/release/deploy-service.sh beta`. Tell the other agents (a message to each) before and
   after; the log shows the last three deploys at the top of every run.
4. **Production:** `--dry-run` first (it takes no lock and records nothing), then the owner's approval, then
   `tools/release/deploy-service.sh prod --yes-prod`.
5. A new D1 query gets an `EXPLAIN QUERY PLAN` test before it ships: an unindexed one read about eight
   million rows a run and overloaded the database (27 Nov 2026).

**Migrations** are additive, and the script refuses one that is not. A destructive one is its own reviewed
step, applied *after* the code that no longer needs the old shape is live.

### Production baseline converged onto `main` (done, 2 Dec 2026)

Production (`api`) converged from the curated `00eff112` baseline onto `main` at `236a0dd1` on 2 Dec 2026: migrations `0032` to `0036` and `0039` were applied before deploy, `236a0dd1` shipped with `--replace-baseline --defer-migration 0038_drop_mail_grants.sql` after restoring `GET /v1/assistant/model-catalog`, and `0038_drop_mail_grants.sql` was applied immediately after. From now on every production deploy ships directly from `main` with no `--replace-baseline`.

## 6. Releasing an app

1. `main` has what you mean to ship; the flags are right (section 3); `python3 -m unittest discover -s tools/tests`.
2. **Version and build.** Use the version chosen by the owner. Give the direct Mac and App Store releases the same Stable version. The build number is one past
   the highest seen anywhere, Mac tags *and* App Store Connect (`status.py` prints it), so one number names one
   commit in every channel.
3. **Prepare, never upload yet:** `BANANA_TESTFLIGHT_VERSION=V tools/testflight.sh ios N prepare appstore`
   (and `mac`). Use `prepare beta` for TestFlight. Each command checks its archive before exporting.
   The two Apple apps use distinct build numbers. Never reuse a number for different channels.
4. **Mac App Store only:** the launch gate needs passing evidence of the exact archive (`tools/release/README.md`,
   "Mac App Store launch gate"): visible tests in a dedicated test account on an idle desktop.
5. **The owner approves** (section 4), per upload, per platform. Then `upload`, then (a separate word) the submission.
6. Tag the commit, keep the archive and dSYM for every submitted build, and run `status.py` to confirm.

## 7. What went wrong, so it does not again

| What happened | The rule it became |
|---|---|
| A fix was deployed to production although the phone's Beta app uses the Beta service | Services are named in the log and `status.py`; production needs the owner's recorded approval |
| Two agents deployed the Beta service from stacked branches | Every deploy must contain the live revision; a lock queues them; each is logged |
| Production served a curated copy of a branch, so fixes were cherry-picked onto it | Production deploys from `main`; capabilities are gated by flags, not by what a branch holds |
| An unindexed query overloaded the database for every account | A query plan test per new query |
| A PR merged with an admin override | Owner's word, by convention, named in section 4 |
| App Store builds lined up as "1.0.5" in TestFlight and "1.0.1" at Apple, with separate build counters | One build sequence across channels; `status.py` prints the next |
| `LandingPage/publish.sh` had no branch or clean-tree check, so running it from an old checkout could overwrite the live site | `publish.sh` requires a clean tree whose HEAD is `origin/main`, on `main` or detached (a release worktree pushes its feed commit to `main` first), runs content/site checks with zero diff, and records every deploy in `deploy_log.py` |
