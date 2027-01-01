# Banana: rules for agents

How-to for builds, worktrees, simulators, UI tests and traces: [docs/agents/OPERATIONS.md](docs/agents/OPERATIONS.md).

## Product

- Cut taglines, helper text and secondary labels; if a screen needs them, fix the layout.
- Decide for the user, developer and agent experience together, without breaking anything.
- UI changes follow [DESIGN.md](DESIGN.md) and [UX principles](docs/design/UX-PRINCIPLES.md):
  native conventions, accessibility, truthful feedback; verify the states you touched.

## Every fix is general

Fix the broken rule, not the reported case: no special cases keyed on a calendar id, address pattern,
account, name, device or example. Name the invariant, make the code hold it for every input, and show
the reported case passing as one instance. If the general fix changes behaviour for others, measure it.
Mail parser layout fixes follow the [replay review workflow](tools/reports/mail-review/README.md#verify-every-parser-layout-change),
with before/after screenshots inspected at the reported and phone widths.

WhatsApp changes follow the [message coverage and regression workflow](docs/design/messaging/whatsapp-coverage.md).

## The shared Mac

- Compile only through `banana_xcode` (`tools/config.sh`) or `tools/agents/xcode-lock.sh`; never a bare
  `xcodebuild` build or test.
- Work, build and test in the assigned workspace. Create another only for necessary isolation.
  Record its task and reason with `python3 tools/agents/storage.py --claim "task and reason"`.
- Put disposable test data in `.build/test-scratch/`. Use `private/research/<study>/` for research.
  Keep inputs, scripts, results and reports outside `scratch/` and `builds/`. Mark a study
  `.finalized` only after verifying the retained data. See the retention rules in OPERATIONS.md.
- Reuse the two test simulators by UDID. Never create a simulator per task.
- Delete what you built to answer a question; run `tools/clean-builds.sh` before a final report.
- Keep workspaces and worktrees after finishing unless the owner asks to remove them.
- While the owner works on the Mac: no Simulator or app windows, no focus changes, no synthetic input.

## The tree is public

No names, team or key ids, device UDIDs, client ids or private addresses in sources, docs, tests or
evidence. Sample persona: Noor Haddad (`noor@plan.example`); "the owner", "the spare phone";
placeholders like `<device-udid>`. Private notes go in ignored `private/`. The pre-push hook enforces this.

## Releases and deploys

Rules: [docs/release/RELEASE-PROCESS.md](docs/release/RELEASE-PROCESS.md). Start with
`python3 tools/release/status.py`.

- Releases are tagged `origin/main`, shipped only by `tools/release/ship-beta.sh` / `ship-stable.sh` /
  `deploy-service.sh`; channels differ by flags in `Config/Base.xcconfig`.
- Nothing goes to Apple or production without the owner's word for that action, build and commit,
  recorded with `tools/release/approval.py` (quote his message). No `--admin`, `--replace-baseline` or
  `--hotfix` without it.
- Private Beta exception: a single request from the owner in the current turn to ship Beta (e.g.,
  "ship beta" or "ship beta to all devices and channels") authorizes merging the active PR into `main`
  (including `--admin`), notarizing and publishing the next Mac Beta Direct build, uploading the next
  iOS/iPadOS/Watch TestFlight build, and installing on connected devices without a second confirmation
  round-trip—record that message with `tools/release/approval.py` against the resulting `main` commit
  and next build number. Separate explicit approval is still required for `--public-beta`, App Store
  uploads/submissions, and production deploys.
- Production service runs a curated baseline: branch from the `/v1/source` revision and cherry-pick.
- Tell the other agents before and after a Beta service deploy.
- A new database query ships with an `EXPLAIN QUERY PLAN` test.

## Performance

Before changing rendering, data access, observation, caching, sync or playback, read
`docs/performance/ui-performance-contract.md` and `docs/performance/regression-testing.md`.
Budgets: 8.3 ms frames, direct input p95 < 10 ms (max 20), UI max 100 ms (goal 50, ideally ~32).
Show each optimisation with a reproducible before/after; never update a baseline, loosen a budget,
drop a scenario or discard failed runs to pass. Simulator results don't prove 120 Hz or input latency.
Optimistic actions keep durable failures and retries.

## Libraries first

Before building a substantial component, check native frameworks and maintained libraries (platform
support, rendering, licence, accessibility), benchmark candidates on this project's stress workloads,
and document the gap if you still build it.

No code comments: names, types and tests carry the meaning. The pre-commit hook (`tools/source_rules.py`) checks it.
Always write tests for changed behaviour.
