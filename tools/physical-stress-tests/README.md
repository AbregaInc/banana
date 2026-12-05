# Physical full-app stress review

This extends the existing app fixture path to a separately signed iPhone/iPad
review app. It does not select an experimental renderer. Normal app targets do
not define `STRESS_DEVICE_AUDIT` and retain their existing behavior.

The review build must define both `DEBUG` and `STRESS_DEVICE_AUDIT`, use bundle ID
`com.boris.banana.stressreview`, and launch with `--disable-icloud`, exactly one
of `--plan`, `--mail`, `--notes` or `--library`, and `--stress-actionable-calendar --stress-days N`
(N = 1...365). Missing launch
requirements fail before normal AppSupport access. Notes cloud access is disabled,
fixture Google writes are rejected, and fixture stores use a fresh temporary
directory. No Calendar renderer flag is required. This app is not a connected
production-account review build.

For replacement-renderer acceptance, build the fixture from the **Beta** scheme
with `BANANA_BETA` as well as the fixture flags. The normal Beta is the user's
replacement build; the non-Beta app remains their comparison. An isolated fixture
must not replace either installed app or borrow their account credentials.

Run the launch-policy checks separately from performance measurement:

```sh
tools/agents/xcode-lock.sh python3 tools/physical-stress-tests/run.py --out .build/physical-stress-policy-run
```

This runs both ordinary/review configurations and verifies that
`STRESS_DEVICE_AUDIT` without `DEBUG` fails to compile. Calendar-core CI retains
these checks and their logs.
The full iOS app must be compiled and validated on the spare phone and iPad before
claiming this path works; these pure policy checks do not establish build, data
isolation, functional or performance acceptance. Testing a primary phone requires explicit user authorization.

## Physical Calendar UI checks

`project.yml` defines a standalone XCTest runner using the existing
`BananaUITests/ScaleStressUITests.swift`. `PHYSICAL_STRESS_UI_TESTS` binds it to
`com.boris.banana.stressreview`, never the production or Beta app. Install the
separately signed review app first; this runner neither builds nor installs it.
Build this project with automatic signing, then run its generated `.xctestrun`
against an explicitly selected test device. Initial focused cases are
`testNativeWeekInitialSelectedDayVisible`, `testNativeDayCalendarScroll`,
`testNativeWeekCalendarScroll` and `testNativeWeekRotation`. The startup case
checks that today's day-list control lies inside the actual native viewport and
is hittable. Its retained viewport trace diagnoses selection versus actual
position, including the deferred startup width reset; it does not measure latency.

The physical launch helper retains 90 days of Mail, 365 days of Calendar, 5,000
notes and 20,000 podcast episodes unless a case explicitly overrides a flag.
Each physical launch selects one of Plan, Mail, Notes and Podcasts and uses the
isolated fixture stores. The Notes and Podcasts cases open identifiable records
and scroll across page boundaries. Mail opening and Calendar movement use
UIKit contact timestamps and a calibrated screen recording for visible response.

`testDefaultVariedDayArtwork` and `testDefaultVariedWeekArtwork` exercise the
release-channel SwiftUI event artwork without renderer flags. The corresponding
`testPreparedVariedDayArtwork` and `testPreparedVariedWeekArtwork` cases require
visible prepared images or direct canvases. Both paths check the full 36,500
varied events, 12 calendars, distinct daily and weekly patterns, a populated
native viewport before and after scrolling, and the exact selected event’s detail.
Each retains screenshots and installed workload metadata. The prepared path also
checks for explicit preparation failures.

The physical runner accepts `STRESS_DEVICE_ORIENTATION=portrait` or `landscape`
in its test environment to exercise a flow in a specific window shape. It restores
the previous orientation when the device reported one.

### Stationary Calendar updates

Run `testStationaryDayPreservesReadingPositionAcrossRefreshCompletionAndUndo` and
`testStationaryWeekPreservesReadingPositionAcrossRefreshCompletionAndUndo`. The
tests leave the viewport in place during duplicate snapshots, reordered equal-time
events, provider insertion, removal, rescheduling, a stale read, a confirming
read and a title edit. XCTest taps the visible reminder and the Undo toast.
Rescheduling starts with a mounted cell. The meeting must reach its new grid
position or appear at its new time in overflow, then return to its original cell.
Week exercises both the reading day and a neighbouring visible day.
The assertions check the visible meeting and hour position, expected row changes,
membership reloads, repeated work and the edited title. Each physical run
also records native contact times and control bounds. The probe reads layout and
cell-configuration counters on the main actor immediately before each publication
and at the end of its observation window. Each action records how many hosting
configurations came from a model update, cell dequeue or `willDisplay`.
Its display samples track event and ruler position throughout the window.
The movie analysis also totals layouts and configurations across completion,
the stale read and the confirming read. UIKit can dequeue the same cells on
either side of a provider callback. The combined count includes them once and
the individual stage counters and assertions stay visible.

The Day and Week `DuringInterleavedRefreshAndReminderActions` cases also run
completion and undo with a provider update on either side of the mutation.
At each display callback the probe checks the window rectangle of every meeting
visible before the first action. It records missing meetings, changes in all four
rectangle components, hour-ruler movement and reminder state. When the reminder
band changes height, the timed viewport moves. The test retains the raw viewport
and scroll-offset deltas and requires their difference to stay zero.

Export the test attachments and copy its `Documents/stationary-calendar.json`
from the isolated app immediately after that test. The analyzer matches the
contacts to the native action windows and checks the measured reminder rectangle
in the screen recording. Its timing bounds retain the uncertainty from clock
calibration and sparse recorded frames. The report also gives the narrower range
when every marker admits a common clock offset.

To measure whether the hour labels themselves jumped, add `--ruler-region X Y WIDTH HEIGHT`
with a window-point rectangle enclosing several visible hour labels throughout completion and
Undo. The analyzer compares every recorded frame between the settled states with the frame
before contact and keeps the largest vertical displacement, including a jump that later
reverses. A blank or ambiguous region yields an unmeasured result. This option uses SciPy
and resolves whole points at the movie’s recorded frame times.

`testStationaryDayCompletionControlWithoutOverlappingReads` and its Week
counterpart repeat the gestures and observation windows with the stale and
confirming reads withheld. Compare these runs with the normal cases to identify
layout work that also occurs while the reminder settles on its own.
The report gives horizontal and vertical displacement of the reading anchor
for each update, along with the hour ruler’s displacement and any missing samples.
For row timing, it preserves the last unchanged and first changed native geometry
observations relative to finger lift. A long gap between display callbacks makes
that interval wider. The movie analyzer measures the reminder’s recorded region for
both actions and also measures the Undo button’s region during Undo. Each result
names its rectangle in window points. When only a constant movie-to-device clock
offset yields a usable interval, the analyzer reports that estimate separately
and keeps the full-envelope measurement unmeasured. New manual replays also record
the optimistic store mutation and native grid apply/layout boundaries on the touch
clock. The analyzer reports their union between lift and the first changed geometry
callback. Time outside those calls may include SwiftUI, UIKit, or work between
callbacks. Nested layouts contribute only once.
For a matched replay, pass the earlier report’s `anchor`, `rescheduleGeometry.editedID`
and `rescheduleGeometry.neighbouringDay.editedID` as the test-runner environment
values `STRESS_CALENDAR_READING_ANCHOR`, `STRESS_CALENDAR_EDITED_ID` and
`STRESS_CALENDAR_NEIGHBOUR_ID`. Use the same fixture date and orientation. A
requested item must be mounted before its move. Day takes only the first two values.
Pass `--match-workload prior-stationary-calendar.json` to the movie analysis to
verify those targets, the provider-read setting and the action order. Keep the
device, build, orientation and text size in the run receipt.

`testCrowdedWeekKeepsOverflowedMeetingsReachable` opens the dated header that
shows the overflow count, searches its day list and opens the exact meeting.
The lane regression independently verifies that the meeting exceeds the grid’s
capacity at the measured phone and tablet Week widths.
`testCrowdedWeekKeepsReadableTilesAndOverflowAtAccessibilityTextSize` opens the
same date at the default and largest accessibility text sizes. It checks that
the enlarged hour gutter changes the mounted layout, measures a visible meeting
against the text-scaled tile width, and opens an omitted meeting from the count.

```sh
python3 tools/physical-stress-tests/stationary-presentation.py attachments \
  --native-report stationary-calendar.json --out stationary-presentation.json
```

### Flame graphs for an individual action

Use the Time Profiler table and matching symbols from the same recording. Identify
the app PID in the trace TOC and use the trace clock for the observed action.
For a long Animation Hitches update, use its start and duration once even if two
surface rows report the identical interval. Keep the gesture recording and ruler
measurement alongside the CPU evidence.

For a stationary Calendar run, generate the action windows directly from the
probe report, the trace TOC and the app’s exported Animation Hitches updates.
Use the PID from the recording. The following selection includes every app
update longer than 100 ms within completion and Undo. Omit the duration option
to profile each action from its recorded start through its last display callback.
The tool checks complete coverage, excludes clock-uncertain edges and records
the input digests. For real reminder taps, also pass
`--presentation stationary-presentation.json` from the matching movie analysis.
Those action windows begin at the verified finger-down event. Add
`--lift-to-geometry` to measure sampled CPU from finger lift through the first
changed geometry callback and exclude later settling work. Retain the app
identity and its matching symbols with the trace.
The boundary margin covers TOC precision and observed probe-clock drift.
Attribution assumes the probe and recording share a wall-clock reference.
Use the contact and movie measurements for input-to-visible latency.

```sh
python3 tools/physical-stress-tests/stationary_scope.py trace stationary-calendar.json \
  --pid "$APP_PID" --phase reminder-completion --phase reminder-undo \
  --app-updates-over-ms 100 --out private/calendar-scope.json
python3 tools/physical-stress-tests/flamegraph.py trace/time-profile.xml private/calendar-scope.json \
  --out private/calendar-graphs --renderer /path/to/flamegraph.pl
```

For an action with independently recorded trace-clock boundaries, export the
Time Profiler table and supply its scope directly.

```sh
xcrun xctrace export --input recording.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output time-profile.xml
shasum -a 256 time-profile.xml
python3 tools/physical-stress-tests/flamegraph.py time-profile.xml scope.json \
  --out private/action-graphs --renderer /path/to/flamegraph.pl
```

`scope.json` names the PID, thread scope and one or more half-open nanosecond
intervals per action. Supply the actual digest and intervals from the recording.

```json
{
  "traceSHA256": "<export SHA-256>",
  "pid": 1234,
  "thread": "main",
  "phases": {"reminder-completion": [[1000000000, 1100000000]]}
}
```

Width represents inclusive sampled CPU weight. The exporter retains missing
backtraces and unresolved leaves in the totals. Use `all` for a storage
operation that moves between worker threads. Each output includes the weighted
folded stacks and their digests. The SVG supports search and zoom.
For byte-identical regeneration, reuse the XML, scope and renderer. The reference
renderer is Brendan Gregg’s FlameGraph v1.0 at commit
`a8d807a11c0f22871134324bda709618ca482b58`, with `flamegraph.pl` SHA-256
`4a373447ce1fed5e37708c689f10e6e852a69f87d3cb9bf36913f15a6fdba0dd`.
Keep raw device exports local. [Upstream renderer](https://github.com/brendangregg/FlameGraph/tree/a8d807a11c0f22871134324bda709618ca482b58)

### Physical component and redraw measurements

Use the same signed app for each device. Check the selected device's
`AmountDataAvailable` before the run and select a new local results folder.

```sh
python3 tools/physical-stress-tests/components.py --device '<device-udid>' \
  --app '/path/to/Banana Stress Review.app' --out '/path/to/new-results'
```

The runner performs the four dataset sizes and four foreground redraw cases
from the persistent suite. It checks the operations, raw samples, output
checksums, time budgets and requested screen, and records physical memory.
A fresh launch identifier ties each result to its process. The stock Simulator
runner retains its own historical comparison policy.

## Day swipe recordings and redraw counts

`testDaySwipesKeepTheTimeInPortrait` and `testDaySwipesKeepTheTimeInLandscape`
drive the same four Day gestures on the phone and iPad. Each starts on a populated
timeline, checks the exact destination date and vertical offset after each swipe,
then compares visible event identities on return. Each restores the starting
orientation when XCTest reports it. The JSON attachment includes viewport geometry
and cumulative counts from SwiftUI and the native collection.

To inspect the transition itself, set `PreferredScreenCaptureFormat` to
`screenRecording` and `SystemAttachmentLifetime` to `keepAlways` in a copy of the
generated test configuration; keep its relative test-bundle paths resolvable.
Retain the original recording privately. The recording uses variable frame
timestamps and may omit long stretches of identical pixels. Analyze motion inside
the timeline separately from controls above it. A final screenshot only shows the
settled page.

```sh
python3 tools/physical-stress-tests/summarize-day-swipes.py day-swipes.xcresult --out day-swipes.json
```

On builds with gesture telemetry, `releaseToSettledMS` measures time from the native drag-release callback
to the scroll delegate's completion on that device. The recording and geometry show what moved during
this interval. Touch-to-first-frame latency requires its own timestamped presentation measurement.


Export one orientation test's attachments with `xcresulttool export attachments`.
The motion analyzer uses FFmpeg, NumPy and Pillow. If the test rotates after
recording starts, inspect an image during a drag and pass `--rotation clockwise`
or `--rotation counterclockwise` to put the text upright.

```sh
python3 tools/physical-stress-tests/day-swipe-motion.py attachments --out motion.json
```

The analyzer counts changed images separately in the event area and the left
32 points of the ruler, during the drag and around release. Its output retains
the number of recorded samples in each interval. Display-rate and input latency
measurements require independent presentation timestamps.

The summary reports the movement of the same hour in window coordinates. It
also reports how many times the app prepared days, applied collection data,
reloaded membership, configured cells and performed layout. A cell configuration
updates content. A body evaluation or layout pass can finish without a pixel change.

### Interrupting a Day swipe

Run `ScaleStressUITests/testConsecutiveDayFlicksDuringTheCoast` in each orientation. Set the runner environment variable `STRESS_DEVICE_ORIENTATION` to `portrait` or `landscape`. The test sends the touches in one XCTest event record so the framework does not wait for the grid to settle between flicks. A finger travels 56% of the viewport in 138 ms and lifts at 145 ms. The next touch starts 115 ms after lift. The sequences include forward paging, reversals and repeated flicks beyond the three reusable columns.

The attachments retain the physical offsets, selected dates, ruler position, returned event identities and native gesture callbacks. At a column change, the old and new offsets must represent the same position on the same date. The first input after the change must still follow the finger. Check the final date as well. The Objective-C event helper is compiled into the physical XCTest runner only and checks the recorder's selectors at runtime.

### First readable Mail paragraphs

Run the physical `ScaleStressUITests` cases for an in-memory body (`testLongMailBodyPresentationAfterARealRowTap`), a reopened SQLite store (`testPreparedMailBodyPresentationAfterADiskRead`) and the retained HTML after its prepared copy has been evicted (`testMailBodyPresentationAfterRebuildingAnEvictedCopy`). Each selects a real row with one tap in the full reader layout, scrolls into the message and returns to the original paragraph. The disk cases run the production blob reader and parser with an isolated synthetic account. They require exactly one disk read after the lift and verify all 1,200 blocks. On a wide iPad, `testMailReadingPanePresentationAfterARealRowTap` measures the first readable paragraphs in the normal split pane. The recording analyzer reads pixels inside the selected reader's bounds for each layout.

Export one test's attachments before running the analyzer. FFmpeg, ffprobe and Tesseract must be on the path.

For a single disk read, `openingParagraph.diskToParagraph` splits the observed
time at row selection, the start and end of the read, and the first frame with
the opening sentence confirmed inside the reader. The last interval includes
recording and display timing uncertainty. Its conservative lower bound is zero:
an earlier OCR miss cannot establish when the text became visible. The report
also gives an upper bound conditional on one clock offset fitting every marker.

The caller measures `diskReadMS` across its entire asynchronous read. With a
`storeReturned` timestamp, the report also separates time through the storage
call from time waiting for its caller to resume on the main actor. A prepared
hit can publish an opening while the complete storage call is still running.

For a progressively decoded prepared hit, the native receipt also records the
availability and size of the opening from the same SQLite revision. The analyzer
uses that timestamp for presentation bounds and retains the time the complete
body returned. The isolated app records publication, appearance of the matching
reader, and its first observed UIKit commit phase after appearance. Those three
events share the native touch clock. The commit observer is passive. The video
independently establishes that the expected words appeared on screen.

`testDiskBackedMailScrollPastOpeningParagraphs` reaches past paragraph 90.
Each measured sample contains one swipe. A viewport snapshot on each side
verifies that readable paragraphs moved in the requested direction, and the
test returns to its original first paragraph after the measurements.
`testPreparedLongMailCanBeReadThroughItsLastParagraph` and
`testRebuiltLongMailCanBeReadThroughItsLastParagraph` scroll until the complete
1,200th paragraph of the prepared or rebuilt message is on screen.
`testCompletingPreparedMailKeepsTheReadableParagraphInPlace` holds the full result
in the isolated fixture while XCTest measures the opening. Tapping the test clock
releases the same read. XCTest checks the reader's actual block count and the
first paragraph's screen rectangle on both sides of the handoff.

```sh
xcrun xcresulttool export attachments --path run.xcresult \
  --test-id 'ScaleStressUITests/testPreparedMailBodyPresentationAfterADiskRead()' \
  --output-path prepared-attachments
python3 tools/physical-stress-tests/mail-presentation.py prepared-attachments --out prepared.json
```

The fixture changes five colored squares before the gesture, records their display-link target times, and stops the link. A passive recognizer timestamps the actual row touch. The analyzer matches successive color changes to recording timestamps and finds the first image with section one and at least one of sections two through six. Read the previous frame time, transition spread and selection timestamp together. XCTest's variable recording cadence limits the precision of any one result.

The `openingParagraph` result requires the complete sentence in its on-screen row and a second body section in the same video frame. During navigation the inbox preview can cross that row with the same wording. The lower bound comes from the earliest native availability of that body or opening. An OCR miss in an earlier frame cannot establish invisibility. Older recordings without row bounds can still measure the two-section result.

## Plugged-in power during Mail and Calendar runs

For the always-on iPad case, run the following alongside a known review-app fixture.
The M1 measurements used Python 3.12, `pymobiledevice3==11.64.0`, and Xcode's
paired developer connection. The collector reads diagnostics and writes one JSON
line per sample, including the time of an unavailable reading.

```sh
python3 tools/physical-stress-tests/sample-power.py \
  --device '<authorized-device-udid>' --seconds 900 --interval 60 --out plugged-power.jsonl
```

On the tested iPad, `SystemPowerIn`, `SystemLoad`, and signed `BatteryPower` are in
milliwatts. A negative battery reading means the battery is supplying part of the
device load. The adapter's reported wattage is a separate field. Each reading
includes the screen and the rest of the system. To attribute a window to an app,
match it to the fixture's foreground journal and process counters, record charging
conditions, and report startup separately from the settled screen. Preserve individual
readings because plugging in and crossing into full charge change the interpretation.

For a foreground power control, launch the same isolated app with the same `--plan` fixture
and add `--stress-empty-scene`. The app prepares its stores, mounts a system-background surface
and records “empty scene appeared” in its fixture journal. The normal Plan launch mounts the
calendar. Use the same signed build, orientation, brightness and monitoring for both, alternate
their order, and verify foreground journal intervals. A different image on the display can
also change measured whole-device watts. `testEmptyPowerControlPreparesTheSameFixtureWithoutMountingCalendar`
checks the control and waits for the full dataset.

`testDaySwipeRoundTripHitches` measures UIKit scrolling and deceleration signposts over five
forward-and-back Day iterations. It checks tomorrow and the starting date in each iteration.
Use the test environment's orientation override for both phone and tablet and retain each metric's
unit and raw samples. Inspect each result bundle with `xcresulttool get test-results metrics`.
Record the frame count alongside the hitch count. XCTest can report zero for both even
when the native viewport moved and the signpost has a positive duration. In that case the
gesture check still establishes travel. Measure frame deadlines with the Instruments trace.

## Integrated Calendar scrolling traces

Build the standalone UI runner after changing its test source, and install the
isolated review app. Then capture a bounded Instruments trace while XCTest
scrolls its real native Day or Week viewport:

```sh
python3 tools/physical-stress-tests/profile-scroll.py \
  --device '<authorized-physical-device-udid>' \
  --instruments-device '<device name> (27.0.1)' \
  --xctestrun .build/physical-stress-ui-dd/Build/Products/PhysicalStressUITests_iphoneos27.0-arm64.xctestrun \
  --mode Week --out .build/NEW-INTEGRATED-WEEK-TRACE
```

The runner permits only the spare phone and test iPad, attaches only when exactly
one `Banana Stress Review.app` process is found, and preserves partial/failed
captures. It reuses the existing bounded Instruments collector and frame reporter.
The physical test requires 36,500 events, 12 calendars and 365 different daily
patterns, then performs 16 up/down pairs. This captures part of a sustained
scrolling session. Inspect actual process attribution, capture/gesture overlap,
schema completeness and refresh rate before interpreting the trace. It does not
measure input-to-visible latency, cold navigation, mutations or concurrent sync.
A successful recording or XCTest result alone is never performance acceptance.

For disk-backed Mail, pass `--require-opening-budget` to `mail-presentation.py` when
checking the 100 ms ceiling. It requires one verified 1,200-block disk read and the complete
sentence in its recorded row. The matching body's first model publication supplies
the earliest possible appearance when the probe records it. Older recordings use
the time the body became available. The calibrated movie supplies the upper bound.
An interval wholly within budget passes. An interval
wholly above budget fails. An interval spanning 100 ms is inconclusive and exits
unsuccessfully, as does missing evidence. The JSON retains the observations in all cases.

To profile the cold tap, set `STRESS_MAIL_TRACE_RUN` to a fresh uppercase UUID in the
physical XCTest runner environment. Run `testMailBodyPresentationAfterRebuildingAnEvictedCopy`.
After confirming the inbox row and hidden reader, the runner writes the UUID to
`tmp/mail-trace-<UUID>.ready` in its own app container. Attach Time Profiler to the
review app PID with `profile-device.py --signposts --notify-started <unique-host-notification>`.
When the host receives the recording-started notification, copy a file containing the
same UUID to the exact path `tmp/mail-trace-<UUID>.start` in the runner container.
The runner then taps the real row and performs its usual assertions.

The `MailStoreReturned` and `MailReaderResumed` events bracket the reader's return
to the main actor. Use their timestamps from the same trace and PID to select main-thread
Time Profiler samples. CPU samples show running work. A gap with few samples needs
scheduling evidence before attributing it to a blocked thread. Keep the unprofiled
recordings for visible-latency acceptance.

Run `python3 tools/physical-stress-tests/mail_handoff.py events.xml --pid <app-pid>`
on the os-signpost export to reproduce the overlap with main-thread UIKit updates,
Core Animation commits and accessibility automation. The output preserves each interval's
full bounds and the portion inside the handoff. A commit can be nested in an update,
so adding their durations would double-count time.

To isolate the cost of entering the reader, run the same original-only body read on the
booted English-language phone Simulator. Provide the Release build of the isolated app.

```sh
python3 tools/physical-stress-tests/mail-reader-routes.py --device <simulator-udid> \
  --app "/path/to/Banana Stress Review.app" --out private/mail-reader-routes
```

Each launch starts from a fresh fixture. The three routes start in the inbox, return to
that same inbox after reading a different message, or switch directly from that message.
The runner exercises every ordering and checks screenshots before the command and after
the second and third paragraphs appear. The clock measures the handoff from the storage
worker back to the main actor. The screenshots establish reachability only.

Use the current exact Instruments name/version from `xcrun xctrace list devices`.
A retained attempt using the phone UDID could not resolve a running PID; the
same PID attached using its listed name/version. The runner therefore records
both identifiers explicitly. This is an observed attachment workaround, not a
general claim that Instruments cannot accept UDIDs. The scroll case explicitly
requires portrait before measurement.

Use `--template 'Time Profiler'` for an exploratory CPU capture with the same
interaction case. Resolve symbols using the exact matching app dSYM before
interpreting samples; inclusive stack weights overlap and are not frame timings.
`--cell-host-policy preserve` keeps the hosting configuration when a cell leaves
the screen and when UIKit dequeues it again. The default `clear` releases it.
The dense scroll tests record recycled cells, retained configurations and content
views updated in place. They require the selected policy to occur during the
measured gestures. Both policies require a rebuilt UI runner and an app
containing the ablation. Keep comparisons matched and validate state identity,
memory retention and gesture behavior before changing the production default.


For supplementary capacity exploration, use `--density 1`, `10` or `30` with
`--mode Day` or `Week`. The default remains 100/day, with its original fixture
assertions intact. Sparse cases assert the requested retained count and weekly
volume, keep 365 calendar days and all other app datasets unchanged, and retain
actual daily extrema, calendar distribution and pattern diversity in the workload
attachment. They use the default cell policy; combining a reduced density with
the reuse ablation is rejected. Rebuild the UI runner before using these cases.

Compare repeated runs on the same installed binary and viewport. The initial
geometry attachment includes the instantiated cell count: an empty visible time
range must not be reported as dense-event rendering acceptance. These traces
sample scrolling only; even a passing sparse trace cannot establish a maximum
supported daily/weekly capacity without representative busy windows, paging,
repeats, cache lifecycle and input-to-visible evidence. Preserve failing densities
and the original 100/day target separately.

## Matched old/new viewport comparison

`compare-viewports.py run` captures, for each of Day and Week, four `profile-scroll.py` traces
in reference/native/native/reference order (`--viewport reference` selects the pre-virtualization
host through the historical checkout described in the [regression testing guide](../../docs/performance/regression-testing.md). That reference host is a
SwiftUI `ScrollView`, so the test scrolls `scrollViews.firstMatch` there). `summarize` prints a
table from each run's `analysis.json`. The first such run is
`docs/performance/scale-results/calendar-viewport-device-20261029/`.

Building the review app on 29 October 2026 (Xcode 27.1): the BananaBeta scheme, Release, with
`SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEBUG STRESS_DEVICE_AUDIT'`,
`GCC_PREPROCESSOR_DEFINITIONS='$(inherited) DEBUG=1'`, `PRODUCT_BUNDLE_IDENTIFIER=com.boris.banana.stressreview`
and `CODE_SIGN_ENTITLEMENTS=tools/physical-stress-tests/StressReview.entitlements` (no HealthKit,
push, iCloud or WeatherKit, so the wildcard team profile signs it without an Xcode account).
Do not override `PRODUCT_NAME` on the command line: it applies to the Swift package resource
bundles too and the build fails with "Multiple commands produce". Instead copy the built
`Banana Beta.app` to `Banana Stress Review.app`, rename the executable, set `CFBundleExecutable`
and a distinct `CFBundleDisplayName`, dump the entitlements Xcode signed into the original
(`codesign -d --entitlements :file`, which carries `application-identifier` and the team), and
re-sign the copy with them; a plain empty entitlements file fails installation with
"missing the application-identifier entitlement". Install with `devicectl device install app`.

## Calendar’s first visible movement

Run `ScaleStressUITests/testFirstVisibleDayMotionDuringARealFlick` with the isolated app on a physical iPhone. Set the runner’s `STRESS_DEVICE_ORIENTATION` to `portrait` or `landscape`. The test alternates four directions, verifies the expected date and saves native touch samples and the viewport at rest. Export the test’s attachments with `xcrun xcresulttool export attachments`. Run `python3 tools/physical-stress-tests/calendar-presentation.py <attachments> --out motion.json` with FFmpeg, NumPy and SciPy installed. It uses the original movie timestamps, follows the event grid separately from the pinned ruler, and preserves the last stationary and first reliably shifted image. The interval between recorded frames limits the precision of the result.
