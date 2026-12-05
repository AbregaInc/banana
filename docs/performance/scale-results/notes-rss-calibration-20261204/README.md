# Proposed Notes Simulator RSS alerts

Use 353 MiB for the one-day Notes workload and 376 MiB for seven days as **provisional review alerts** on the stock iOS 27.0 iPhone 17 Pro Simulator with Xcode 27.2. A crossing warrants a paired rerun against the recorded build. Using either number to block a release would require evidence across additional sessions and a demonstrated effect on users. The existing gate still reports against its historical baselines.

| Notes workload | Historical build median | Current build median | Calibration allowance | Proposed alert | Highest current holdout |
|---|---:|---:|---:|---:|---:|
| One day | 359.65 MiB | 351.36 MiB | 1.25 MiB | 353 MiB | 351.48 MiB |
| Seven days | 396.10 MiB | 354.06 MiB | 21.39 MiB | 376 MiB | 355.39 MiB |

The historical build is the closest committed version of the original paged workload. The original iOS 26.5 baseline came from a dirty checkout. The current binary came from the instrumented working tree and matched the SHA-256 recorded by the preceding full regression suite. The optional memory checkpoints were off for these runs. [Build identities and per-launch measurements](measurements.json)

Each of twelve rounds launched both Release builds at both history sizes in fresh processes. Build order alternated each round and tier order was balanced. Both ran the Notes route with the reviewed counts. All 48 receipts matched the original operation names, workload counts, budgets and checksums. All absolute component checks passed and every host-monitor interval was clean.

The rule was set before the first paired result. For each tier, take the current median from rounds 1–8, add the larger of the two builds’ observed within-build ranges over those rounds, and round upward to a whole MiB. Rounds 9–12 were held out. All four current holdouts per tier and an earlier clean full-suite reading from the identical binary fell below the proposed alerts. These few launches on one host cannot establish a long-term false-alarm rate.

The seven-day allowance reflects a real 374.41 MiB current-build observation. Keep monitoring the distribution as well as individual crossings. A shift from occasional high readings to consistently high readings would deserve investigation even below 376 MiB. Keep the original iOS 26.5 series for historical comparison and measure device memory pressure independently.

[Original baseline and policy](../../regression-baseline.json) · [Historical rebuild comparison](../../benchmark-review-20261125.md#rebuilding-the-historical-workload-on-the-current-simulator)
