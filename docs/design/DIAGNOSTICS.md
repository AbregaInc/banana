# Crash and performance reports

Decided 19 Oct 2026, for the App Store release. Apple's Organizer shows crashes, hangs and energy
only for people who opted in to sharing with developers, a day or two late. Banana sends its own
copy of the same MetricKit reports to the Banana service, anonymously, only after the person enables
Settings › About › Share usage. It is on until turned off.

## What goes

`DiagnosticReports` (Banana/Model, iPhone, iPad and Mac) subscribes to MetricKit:

| Kind | From | Signature |
|---|---|---|
| `crash` | `MXCrashDiagnostic` | exception type, signal, code, termination reason |
| `hang` | `MXHangDiagnostic` | |
| `cpu` | `MXCPUExceptionDiagnostic` (the background-kill class) | |
| `disk` | `MXDiskWriteExceptionDiagnostic` | |
| `metrics` | the daily `MXMetricPayload`: launch, responsiveness, battery, memory, storage | |

Each report is MetricKit's own `jsonRepresentation()`: call stacks as binary UUIDs and offsets,
timings, device model, OS, region format, the app's build. A batch adds platform, channel
(App Store, TestFlight, dev), version and OS. Never the account's session, so nothing ties a report
to a person; the service keeps no address.

Reports wait in `diagnostics-outbox.json` (Application Support, newest 20, each at most 60 KB) and
go ten at a time on launch, on coming forward and as MetricKit delivers. Turning Share usage off
throws away what waits. `Metrics` (iOS) still writes its own reading into the playback journal.

## The service

`POST /v1/diagnostics` (`Service/src/diagnostics.js`): an allow-list like the usage batch; a
report off the list or over 64 KB is dropped alone; at most 20,000 a day across everyone (a flood
stops there, 429). Rows in `diagnostics` (migration 0008); the 15-minute job deletes them after
90 days.

To read them: `npx wrangler d1 execute DB --remote --command "SELECT kind, signature, version,
COUNT(*) FROM diagnostics GROUP BY 1, 2, 3 ORDER BY 4 DESC"` from `Service/`. A crash's
`payload` is the call-stack tree: symbolicate with `atos` against the dSYM of that build
(docs: crash stack symbolication).

## Declared

App Privacy: Crash Data and Performance Data, Analytics, not linked, no tracking. The privacy
policy's "Crash and performance reports" section goes live with the first build that sends them.

## Problem reports

Spikes caught in the app (storms, CPU, power, memory, hangs), each MetricKit diagnostic again with
the log around it, Report a problem and ratings on answers go to `POST /v1/reports`
([PROBLEM-REPORTS.md](PROBLEM-REPORTS.md)).

## Automatic assistant performance

`PerformanceTelemetry` uploads model, tool and turn summaries automatically when the app has a
configured service. It does not consult Share usage. Simulator, tests, audit and Pi verification
runs do not send real analytics. Existing usage counters and MetricKit/problem reports have their
existing separate settings.

The client constructs measurements from model/runtime names, broad hardware/memory tier,
thermal/power state, bucketed duration, context/output/cache token counts, serialized payload byte
buckets, input/output presence and tool/model call counts. Tool and model names are normalized to
known public names or other. It sends no prompts, responses, tool arguments/results, content hashes,
account/device/conversation identifiers or exact client timestamps.

Model signposts use MetricKit on earlier supported systems. StateReporting adds busy labels for
model/tool/turn/load/queue on OS 27+, with no metadata. Provider and inference records overlap;
do not add their durations. Missing counters remain unknown. Buffered completion time is not TTFT.
Native bridge calls are counted; JavaScript-only tools and model internals are outside this count.

Matching summaries combine locally, with at most 128 combinations and counts capped at 10000.
Byte/token buckets are 0, 1–256, 257–1024, 1025–4096, 4097–16384, 16385–65536, 65537+ and unknown.
Per-turn calls are 0, 1, 2, 3–5, 6–10 and 11+. Duration buckets are <10, 10–49, 50–99, 100–499,
500–999, 1000–4999, 5000–14999, 15000–59999 and 60000+ milliseconds.

Upload runs after a 60-second opportunity and from existing foreground/send hooks. Batches drain
ten combinations at a time through an ephemeral session without cookies or account credentials.
A transient failure delays another attempt by five minutes. A rate limit delays it by one hour.
Pending observations retain their original version for up to four versions. Counts are approximate.
queue caps, process death and ambiguous acknowledgments may lose or duplicate observations.

`POST /v1/performance` uses the existing diagnostics storage and abuse limits. It projects measurement
fields and accepts new measurement values without a strict field/value validation rollout. Unknown
content fields are omitted. It retains the existing bounded batch/body transport handling. Received
at is rounded to a day. Network infrastructure sees the source address for delivery and temporary
abuse protection; it is not stored with these observations.

## Feature outcomes

Assistant feature outcomes use the same transport and require Share usage to be on. Turning it off
removes those queued counters. The automatic performance records above remain independent.
The two populations can overlap. Do not add model, inference, tool, workflow and UI counts together.

- Mail records separate message decisions, attempts, overnight summaries and views. A draft counts
  only after a local save. A provider upload or delivery to a second device needs separate verification.
  A manual or overnight note, no-reply decision or question is distinct from a displayed draft.
  A deferred pass can be retried and a retry can finish later. Counts do not identify unique messages.
- Dictation records transfer, setup through model preparation, readiness from the recording request,
  stop to final text, and individual decoding stages. A WAV retry has its own duration. The first
  decode and its retry can overlap the overall wait. Reused work may have run before stop.
  Initial setup excludes time deciding whether to download. Permission denial is an outcome.
- Assistant submission, voice delivery, first speech, playback, meeting summary and question,
  transcription and structured generation are separate stages. A completed call does not verify
  a correct answer. Token rates require measured tokens and time. Missing first-token samples are
  unknown, including calls that return one buffered response.

Run the read-only Beta query with an inclusive start date and an exclusive end date in UTC.

```sh
python3 -B tools/telemetry/ai_health.py --start 2026-12-01 --end 2026-12-08
python3 -B -m unittest discover -s tools/telemetry -p test_ai_health.py
python3 -B tools/telemetry/verify_pipeline.py
```

Open the generated index under `private/research/beta-ai-health/`. Its distributions are
count-weighted bucket ranges for completed stage observations. Report counts describe stored rows,
and cannot determine installs, active people or population coverage. An empty filter can reflect
older clients, a disabled setting, a pending upload or no activity. No lookup selects user content.

The offline pipeline check runs the Swift collector on a Mac with simulated iPhone, iPad and Mac
distribution settings. It passes the serialized batches through the service validator and the report
query in a temporary SQLite database. It checks consent, counts, stage names and timing buckets.
It sends nothing to Beta. Verify live collection separately after an enabled client has been used.

Performance rows have no automatic expiry. The cleanup job excludes kind=performance; the existing
90-day expiry still applies to other diagnostics. App Store Connect
Analytics and Xcode Organizer remain available for Apple's engagement and performance reports.

Checks: from Service, `node --test test/performance.test.js test/diagnostics.test.js test/usage.test.js`.
From the repository, run
`tools/agents/xcode-lock.sh python3 tools/performance-telemetry-tests/run.py --out .build/performance-telemetry-check`.
Tests cover automatic uploads independent of usage sharing, field projection, bounded queues and
retention beyond 90 days. Full app compilation and physical-device Apple report delivery are separate
checks. Deploy the server before shipping the client.

Merge verification: full Mac Beta Debug build passed with compilation caching disabled; the collector
also passed typechecking for the iOS 26.1 simulator SDK target. Eighteen service tests and six Swift
collector tests passed, including suppression of uploads during verification launches even when an
outbox already exists. Changed-file source rules and diff whitespace checks passed. Physical-device
MetricKit/StateReporting delivery remains a release check; nothing was deployed by these checks.
