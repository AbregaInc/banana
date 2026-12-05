# Calendar viewport descriptors

Run `python3 tools/calendar-viewport-item-tests/run.py --out NEW_DIRECTORY` on Mac.
The runner extracts the real viewport descriptor definitions, compiles them with
SwiftUI, and preserves sources, compiler output and the result. It avoids the app's
service graph and UIKit. Calendar-core CI runs the same check.

Checks cover distinct overnight cell identities, move callbacks, interaction flags,
fractional and partially clipped meeting frames, and deferred artwork construction.
Both whole and clipped tiles must forward the meeting action. Pixel parity,
cell recycling, scrolling speed and physical input latency require the app checks.
Real-app Week checks use `ScaleStressUITests.testNativeWeekCalendarScroll` with no renderer opt-in flag and the unchanged stress workload.
The old SwiftUI comparison is available in the pinned checkout described in the [regression testing guide](../../docs/performance/regression-testing.md).
