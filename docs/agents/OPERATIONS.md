# Agent operations on the shared Mac

Read the section for what you are about to do. `AGENTS.md` holds the rules; this holds the how.

## Worktree pool

A new worktree starts with an empty `.build` (15–25 min of cold builds). Reuse the pool
`Banana-work-1` … `Banana-work-4`, beside the other worktrees.

- Idle = no `.agent-owner` file. Claim one: `echo "$$ <task> $(date)" > .agent-owner`, then
  `git switch -c <branch> origin/<base>`. If all are taken and fewer than four exist,
  `git worktree add --detach ../Banana-work-N`. Outside the pool only when all four are taken; say so.
- Commit before leaving; remove `.agent-owner` when done; leave `.build` in place.
- `Banana-release` and `Banana-stable` are not pool worktrees.

## Builds and locks

- `banana_xcode` / `banana_xcodebuild` (`tools/config.sh`) pass `-jobs $BUILD_JOBS`, the shared
  compilation cache (`~/Library/Caches/banana-xcode-cas`) and the locks. Simulator builds add
  `ARCHS=arm64`. Release, TestFlight and archive builds are not cached. Figures:
  `docs/performance/build-pipeline.md`.
- Locks (`tools/agents/xcode-lock.sh`, `--status` shows holders): `build` for any compile,
  `sim-phone` / `sim-pad` per simulator, and a guard per derived-data folder.
  `banana_xcode` and `tools/ui-tests.sh` take their own; a bare compiling command goes through
  `tools/agents/xcode-lock.sh CMD`.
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
