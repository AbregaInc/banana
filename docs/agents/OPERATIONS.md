# Agent operations on the shared Mac

Read the section for what you are about to do. `AGENTS.md` holds the rules; this holds the how.

## Workspaces

Use the assigned workspace for development, builds and tests. Keep it after finishing unless the owner asks to remove it.

Create additional worktrees only for isolation such as a conflicting branch or independent release.
Record the task and why it needs isolation in the new checkout with
`python3 tools/agents/storage.py --claim "task and reason"`. The record lives in Git worktree metadata.
The review log lists branches, duplicate tips, merges into the local origin/main reference and
possible inactivity after seven days. Review local changes and ignored files before requesting removal.

## Storage

Run `tools/clean-builds.sh --nightly --dry-run` to preview automatic retention across registered worktrees.
Run `python3 tools/agents/install-storage.py` to install or update the user LaunchAgent on the shared Mac.
It copies the tools into ~/.config/banana-agents and uses the primary checkout for discovery.
Check ~/Library/Logs/Banana/storage.log for activity and free space. Stop scheduling with
`launchctl bootout gui/$(id -u)/local.banana.storage` and remove ~/Library/LaunchAgents/local.banana.storage.plist.

- At 03:15 local time, expire idle compilation output after 24 hours, .build/test-scratch after
  48 hours, and finalized research scratch and builds after seven days. Put .keep-build in a build
  folder to retain it. Active worktrees, ownership markers and Git locks defer automated deletion.
- Use private/research/<study>/{datasets,scripts,results,reports,scratch,builds}. Verify inputs,
  final results and reports before touching <study>/.finalized. Remove the marker before reopening.
- The compiler cache budget is 15 GiB. Keep two timestamped rollback apps per channel.
- Target 150 GiB free. Hourly checks at :15 below 100 GiB notify and shorten idle compilation
  retention to six hours. Below 50 GiB the build lock runs cleanup first. It clears the compiler
  cache only over its budget or below 20 GiB free. Below 20 GiB after cleanup the build stops. Notifications repeat at most twice daily per tier.
- The nightly job only removes generated directories and expired scratch. Keep release packages,
  debug symbols, datasets, model weights, VMs and conversation history outside disposable paths.

## Builds and locks

- `banana_xcode` / `banana_xcodebuild` (`tools/config.sh`) pass `-jobs $BUILD_JOBS`, the shared
  compilation cache (`~/Library/Caches/banana-xcode-cas`) and the locks. Simulator builds add
  `ARCHS=arm64`. Release, TestFlight and archive builds are not cached. Figures:
  `docs/performance/build-pipeline.md`.
- Locks (`tools/agents/xcode-lock.sh`, `--status` shows holders): `build` for any compile,
  `sim-phone` / `sim-pad` per simulator, and a guard per derived-data folder.
  `banana_xcode` and `tools/ui-tests.sh` take their own; a bare compiling command goes through
  `tools/agents/xcode-lock.sh CMD`.
- A release goes first. `ship-beta.sh` holds a `release` lock from its plan to the Mac install:
  new `build` and simulator jobs wait for it, while jobs already running finish beside its
  builds. Its optimized unit tests still wait for those to end, so timing budgets run on a quiet Mac.
- One derived-data folder per purpose, reused: `.build/sim` (simulator builds and tests),
  `.build/mac-check` (Mac compile checks). A build made to answer one question is deleted when
  answered. `tools/clean-builds.sh [--worktrees]` before a final report; `.keep-build` keeps a folder.

## Simulators

- Phone `6DFFC0F9-AA09-41C8-B868-FB0D9CC28255`, iPad `43EFC551-5368-4F79-9E52-E3DB87A72F48`
  (`$BANANA_SIM_PHONE` / `$BANANA_SIM_PAD`). Name them by UDID; erase rather than create; never one
  per run or agent. One another agent booted is in use.
- Keep the test simulator booted; `tools/ui-tests.sh` resets instead of erasing (`FRESH=1` erases).
- Serial UI tests use the simslim profile (`tools/simulators/README.md`); `BANANA_SIM_MODE=stock`
  for system-integration tests. A slim run never replaces a stock reference or loosens a budget.

## UI tests

- `tools/ui-tests.sh [phone|pad] [Class[/test] ...]`; `tools/ui-tests.sh phone timing` for clock tests.
  Run the classes a change touches; the whole suite is for before TestFlight.
- Wait for state (`waitForExistence`, `waitUntil` in `Ready.swift`), not time.
- Read a failure before rerunning (`sample <pid>` on a query timeout). Check memory first
  (`top -l 1 -n 0 | grep PhysMem`, `sysctl vm.swapusage`): with swap full every test times out.
- Time-of-day tests skip, adapt or use a fixed clock.

## Instruments captures

Each device capture leaves 1–2.5 GB on the Mac (`$TMPDIR/instruments*.ktrace`) and the same on
the device, which the Mac cannot remove.

- `profile-device.py` removes its Mac copy; `tools/clean-builds.sh` sweeps the rest.
- Restart the device after a trace session (`idevicediagnostics restart -u UDID`, with the owner's
  word). Budget ~1.6 GB device storage per capture; read `AmountDataAvailable` from
  `ideviceinfo -u UDID -q com.apple.disk_usage` (`TotalDataAvailable` counts purgeable space).

## Public tree

- Install the guard once: `git config core.hooksPath tools/git-hooks` (pre-push runs
  `tools/private-text-check.sh` and refuses on a hit, a tracked `private/` file or a missing deny list).
- After copying device evidence into `docs/`:
  `tools/redact-evidence.py --deny ~/.config/banana/public-export.deny <folder>`.
