+++
title = "From 15 ms to 2.3 ms in our calendar renderer"
description = "With 36,500 events on an iPhone 14 Pro, replacing the full-day view tree with reusable cells cut Week scrolling from 15 ms to 2.3 ms per update and cut day preparation by 44 percent."
published = 2026-10-29
updated = 2026-12-09
author = "Banana team"
category = "Engineering"
draft = false
image = "/assets/img/blog/calendar-rendering-ai-og.png"
image_alt = "Banana Day and Week performance fixtures showing Week scrolling cut from 15 ms to 2.3 ms per update on an iPhone 14 Pro."
+++

With 36,500 events across 12 calendars on an iPhone 14 Pro, scrolling our Week view took 15 ms of app work per update. Replacing the full-day view tree with reusable cells cut that to 2.3 ms, and cut day preparation from 29 ms to 16 ms.

Banana is a native planning app that merges Google calendars from multiple accounts into one day across iPhone, iPad, and Mac. We want the app to run at 120 fps on displays that support it. We are not there yet, and this calendar work is part of closing the gap.

```video
src: /assets/blog/optimizing-calendar-rendering-with-ai/ipad-calendar-fixture.mp4
poster: /assets/blog/optimizing-calendar-rendering-with-ai/ipad-day-performance.png
width: 1600
height: 1200
caption: Day and Week on iPad · 3,000 synthetic events across 12 calendars.
alt: Banana iPad Day and Week calendar performance fixture, scrolling through populated views
```

Each calendar event draws a title, time, icons, and background. Our old Day and Week views put the entire day's SwiftUI view tree inside a `UIScrollView`. We replaced that container with a `UICollectionView` that creates and reuses cells only as events enter the screen. Event placement and block drawing stayed the same.

We reached this design through an **AI-driven performance hill climb**. We set the workload and performance targets, then had a coding agent build alternatives, run device comparisons, investigate failures, and iterate. The agent wrote both the renderer changes and the tests that judged them.

## Before and after

| | Old Day view | New Day view |
| --- | --- | --- |
| Scroll host | `UIScrollView` | `UICollectionView` |
| Event views | Full day's SwiftUI view tree | Reusable cells requested by the viewport |
| Event placement | Existing calendar geometry | Same geometry |
| Block drawing | Prepared event blocks | Same drawing path |
| Blocks prepared to show one day | 104 to 108 | 48 |
| Preparation work, iPhone 14 Pro | 29.1 ms mean | 16.4 ms mean |

These numbers measure the main-thread work Banana spends drawing and caching event blocks when a day appears. We ran a 30-day fixture with 100 new events per day on an iPhone 14 Pro, alternating eight launches in old, new, new, old order.

| Launch | Day view | Blocks drawn | Total preparation work |
| --- | --- | ---: | ---: |
| 1 | Old | 108 | 37.751 ms |
| 2 | New | 48 | 16.348 ms |
| 3 | New | 48 | 16.721 ms |
| 4 | Old | 104 | 27.031 ms |
| 5 | Old | 104 | 27.126 ms |
| 6 | New | 48 | 16.029 ms |
| 7 | New | 48 | 16.562 ms |
| 8 | Old | 105 | 24.499 ms |

Launch 1 starts cold and pays an 8.4 ms first block. The other old launches land at 24.5 to 27.1 ms, while the new launches stay at 16.0 to 16.7 ms every time. Memory held by displayed block images dropped from 14.4 MB to 10.0 MB.

Individual blocks did not get faster to draw. We simply drew fewer of them. The total sums several preparation jobs rather than a single frame or time to first paint. An October 10 run in the iPhone Simulator showed the same shape (107 blocks and 95 ms against 45 blocks and 38 ms), though Simulator timings run on Mac cores and do not replace phone measurements.

## View virtualization and cell recycling

**View virtualization** keeps event data and positions in memory, and creates views only when an event enters the screen. **Cell recycling** lets the scroll container hand an off-screen cell to a new event instead of allocating a fresh one.

We split the calendar into three layers, placement, view lifetime, and drawing. Placement computes overlap lanes and event frames. The collection view owns cell lifetime. A cell builds its SwiftUI content only when asked.

Here is a shortened version of the item passed to the viewport.

```swift
struct CalendarViewportItem {
    let id: String
    let frame: CGRect
    let content: () -> AnyView
}
```

The `content` closure lets us describe an event's frame without building its view upfront. On iOS, [UIHostingConfiguration](https://developer.apple.com/documentation/swiftui/uihostingconfiguration) puts the SwiftUI content inside each reusable UIKit cell. Mac uses a separate AppKit `NSCollectionView` host.

```diagram
src: /assets/blog/optimizing-calendar-rendering-with-ai/calendar-viewport.svg
caption: How the calendar chooses which event views to build
alt: Flowchart showing event data and positions staying available while cells are created or reused only for events in the viewport, and drawings are reused while their inputs match
```

Splitting those three layers gave the agent smaller experiments to run. It could swap the scroll host without touching placement or drawing, then test drawing changes on their own.

It also left the remaining costs in plain sight. Our fixed-frame layout still scans cached attributes to find which events intersect the screen. Reusable cells shrink the live view tree, and they do not remove placement work or shrink calendar history in memory.

## Libraries and tools we evaluated

We checked existing calendar libraries before building our own host.

| Library | What we evaluated | What it meant for this calendar |
| --- | --- | --- |
| [CalendarKit](https://github.com/richardtop/CalendarKit) | Day timeline, event pool, and overlap layout, pinned in our isolated benchmark | Useful iOS comparator. Its event-view lifecycle still needed changes, and it had no AppKit host. |
| [KVKCalendar](https://github.com/kvyatkovskys/KVKCalendar) | Multi-day timeline and custom event-view hooks, also pinned in the benchmark | Closest mobile week-view option. Its hooks did not give us the vertical virtualization we wanted. |
| [HorizonCalendar](https://github.com/airbnb/HorizonCalendar) | Incremental visible-item lookup and view reuse | Useful architecture reference. Its month grid was not a drop-in hourly event timeline. |

We also read the source of [JZCalendarWeekView](https://github.com/zjfjack/JZCalendarWeekView), which uses reusable collection-view cells, and macOS [ScheduleKit](https://github.com/gservera/ScheduleKit). Maintenance, platform fit, and how much rendering code we would still own weighed against adopting them, so we did not run full benchmarks on those two.

The shipping path uses UIKit and AppKit collection views with SwiftUI cells. We also tested Core Graphics, Core Text, and [Skia with Metal](https://skia.org/docs/) for drawing. The Skia prototypes still had visual mismatches and cache bugs, so we kept them out of shipping builds.

To measure changes, we drove scrolling, paging, selection, and reuse with **XCTest**, and captured Time Profiler and Animation Hitches traces with **Instruments**. Our scripts ran `xctrace` and `simctl`, plus image diffs to catch visual regressions, while keeping gesture duration, drawing time, and frame delivery separate.

## What the agent had to preserve

Reusing cells creates tricky lifecycle bugs. A drawing job can finish after its cell has moved on to another event. A cached image goes stale after a title edit, a resize, a dark-mode switch, or a text-size change. That is **cache invalidation**. The renderer may reuse a drawing only while every input still matches, and evicting a cache entry must leave the current event visible until a replacement arrives.

We separated immutable drawing inputs from gestures, accessibility, and pending edits. The cell owns interactions, while the cached image stays pure art.

Overnight events add another edge case because one event appears in two day columns. We give each visible piece a day-specific identity while keeping its taps and edits tied to the original occurrence, so recycling never mistakes one half for a separate event.

The hill climb had to hold every one of those rules while chasing speed. We kept reference paths behind explicit flags, froze the workload, and kept failed runs on disk. Loosening a budget never counted as a win.

## Hardware behind the numbers

Our build and Simulator machine is a **MacBook Pro with an M1 Max, 10 CPU cores, 32 GPU cores, and 64 GB unified memory**. Because it is a shared development machine, other builds can compete for CPU, memory, and GPU, so run order and host load matter.

The October 10 Simulator run used the **iPhone 17 Pro Simulator on iOS 26.5** on that Mac. All physical numbers come from two dedicated test devices.

| Physical device | Calendar tests |
| --- | --- |
| iPhone 14 Pro, A16, iOS 27.0.1 | Preparation runs, scrolling, paging, cache recovery, renderer experiments, Instruments traces, and the matched old/new scroll runs below |
| iPad Pro 12.9-inch, fifth generation, M1, iPadOS 27.0.1 | Preparation runs, scrolling, paging, cache recovery, renderer experiments, Instruments traces, and matched scroll runs in both orientations |

We keep Simulator and device numbers strictly separate. Fast code on an M1 Max never proves fast code on an iPhone.

## On the phone, Week got fast and Day did not

Preparation happens when a day loads. What matters next is what happens while your finger moves. On October 29 we ran a matched comparison on the iPhone 14 Pro with the same isolated fixture app, 36,500 events across 12 calendars and 365 days, the same 16 up-and-down swipes, and an eight-second Instruments trace in old, new, new, old order.

We read the app update intervals from Animation Hitches. The old host is `UIScrollView` with the full-day SwiftUI tree, and the new host is `UICollectionView` with reusable cells. We traced each host twice, so a cell like "14.9, 15.1 ms" shows the first run and then the second.

| View | Host | Updates in window | p50 | p95 | Max | Over 8.3 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Week | Old host | 230, 218 | 14.9, 15.1 ms | 46.1, 47.6 ms | 90.9, 100.9 ms | all |
| Week | New host | 605, 599 | 2.3, 2.4 ms | 7.2, 7.3 ms | 12.7, 12.0 ms | 17, 20 |
| Day | Old host | 630, 637 | 1.9, 2.0 ms | 3.1, 3.1 ms | 157, 159 ms | 8, 8 |
| Day | New host | 665, 634 | 2.0, 2.2 ms | 7.7, 7.4 ms | 149, 144 ms | 29, 22 |

```diagram
src: /assets/blog/optimizing-calendar-rendering-with-ai/update-intervals-iphone14pro.svg
caption: Share of app updates finishing within a given time, old host versus new, on the iPhone 14 Pro. Dashed line marks one 120 Hz frame.
alt: Two cumulative distribution panels. In Week, the old host takes 11 to 100 ms while the new host finishes most updates under 8.3 ms. In Day, both hosts finish most updates under 8.3 ms, with the old host slightly faster.
```

Week is where virtualization pays off. On the old host, the median update took 15 ms, not a single update fit inside a 120 Hz frame, and the screen dropped to 60 Hz and below. On the new host, the median dropped to 2.3 ms, p95 stayed at 7.2 ms, the worst update hit 12.7 ms, and the display mostly held its 8.3 ms cadence.

Day did not improve while scrolling. The old host built the entire day's view tree upfront, so scrolling afterward was nearly free. The new host configures cells as you scroll. It still stays under 8.3 ms at p95, and it triggers about three times as many over-budget updates. On Day, faster load time trades off against slightly heavier scroll work.

Both Day hosts also hit the same 150 ms stall roughly every 2.7 seconds. Because the new host neither caused nor fixed it, we profiled it that evening.

While the phone was on the desk, we also tested an old code comment noting that UIKit cell prefetching was turned off and never measured. In a matched four-run comparison, turning prefetching on raised median updates on both views (Day from 2.2 to 2.7 ms, Week from 2.3 to 2.9 ms) and improved nothing. It stays off. Negative results save us from shipping bad guesses, and the harness makes each one cost twenty minutes instead of a release.

These timings come from eight-second app-update windows on one phone. They do not measure touch-to-screen latency.

## On the iPad, orientation changes the tail

The next day we ran the same matrix over USB on the M1 iPad Pro in both landscape and portrait, using the same app, workload, window, and run order. The iPad shows far more of the calendar at once, 93 to 111 Week cells and 40 to 59 Day cells, compared with a few dozen on the phone. Each cell again shows both accepted runs.

| View | Orientation | Host | p50 | p95 | Worst update | Over 8.3 ms |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Week | Landscape | Old host | 11.8, 11.5 ms | 14.4, 13.6 ms | 43, 42 ms | all |
| Week | Landscape | New host | 2.3, 2.3 ms | 12.7, 12.4 ms | 20, 21 ms | 79, 92 |
| Week | Portrait | Old host | 11.3, 10.9 ms | 13.5, 13.3 ms | 46, 45 ms | all |
| Week | Portrait | New host | 2.5, 2.5 ms | 8.6, 10.5 ms | 116, 125 ms | 28, 51 |
| Day | Landscape | Old host | 0.8, 1.3 ms | 1.6, 1.9 ms | 41, 42 ms | 6, 6 |
| Day | Landscape | New host | 1.6, 1.7 ms | 7.2, 9.5 ms | 49, 68 ms | 23, 36 |
| Day | Portrait | Old host | 0.5, 0.6 ms | 1.3, 1.2 ms | 40, 40 ms | 12, 12 |
| Day | Portrait | New host | 2.2, 2.2 ms | 9.4, 9.8 ms | 90, 95 ms | 32, 43 |

Week improves in the same direction as the phone, with less headroom. The old host sits at 11 to 12 ms at the median and misses every 120 Hz frame, while the new host drops to 2.3 to 2.5 ms. Because the iPad draws two to three times as many cells at once, per-cell work pushes p95 over budget (12.5 ms in landscape, 8.6 to 10.5 ms in portrait), and portrait hits a 116 to 125 ms tail that landscape does not.

Day widens the phone's tradeoff. The old prebuilt tree scrolls in under a millisecond at the median, while the new host takes 1.6 to 2.2 ms with worst updates of 49 to 95 ms. Both hosts also share an unattributed 40 ms update in every iPad run that is separate from the phone stall below.

Orientation is part of the data, because tails differ by two to six times between portrait and landscape. We also kept our trace validator strict. Our analyzer rejected six of ten portrait traces on the new host because one or two of roughly 450 updates lacked a matching GPU row in Instruments. Instead of loosening the rule, we kept the failed traces as evidence and ran extra matrices until every cell had two clean runs.

For load-time preparation on the iPad in landscape (two rounds of old, new, new, old launches), the old host drew 103 to 106 blocks in 42.8 ms on average, and the new host drew 51 to 54 blocks in 28.5 ms. That is 34 percent less work, compared with 44 percent on the phone, because the larger screen leaves fewer blocks off-screen to skip. An earlier partial portrait run pointed closer to 20 percent, and because the collector did not record orientation yet, we report the landscape run with that caveat.

## Finding and fixing the 150 ms stall the same evening

We recorded eight seconds of Day scrolling on the iPhone with Time Profiler attached and isolated every main-thread stall over 100 ms. Three spikes appeared at 2.25 s, 5.00 s, and 7.95 s.

One stack accounted for 95 percent of main-thread time inside those spikes. A plan card sitting above the calendar asked the occurrence store for the next alert Banana would send. Inside a SwiftUI body evaluation, the store answered by scanning all 36,500 events and checking each one against muted-calendar settings. Outside those spikes, that stack took under 2 percent of CPU. Neither scroll host caused it because the card sits above both.

We cached the alert candidates, keyed on a timeline revision counter and the muted-calendar set, so a view update costs one lookup. Four unit tests lock down that behavior. Re-measured on the same iPhone 14 Pro, two runs per cell, the spikes vanished.

| View | Host | p50 | p95 | p99 | Worst update |
| --- | --- | ---: | ---: | ---: | ---: |
| Day | Old host | 2.0, 1.9 ms | 3.1, 3.0 ms | 8.1, 39.7 ms | 59, 45 ms (was 157, 159) |
| Day | New host | 2.4, 2.2 ms | 7.0, 7.0 ms | 11.2, 13.2 ms | 37, 36 ms (was 149, 144) |
| Week | New host | 2.2, 2.4 ms | 7.4, 7.4 ms | 11.3, 10.4 ms | 22, 14 ms |

Medians and p95 stayed flat because this was a periodic stall, not per-frame work. Worst Day updates dropped by about 110 ms on both hosts, leaving a 36 to 59 ms tail as the next target.

This is how the hill climb works day to day. Swapping the scroll host was the big move, and the harness we built to judge it caught an unrelated bug that we fixed in one afternoon because the trace pointed straight at the line.

## What is still slow

At 120 fps, each frame gets 8.3 ms. We also target under 10 ms at p95 and 20 ms max for direct touch feedback. Cutting preparation and median Week work gives us headroom, and we still have slow tails to chase down on physical hardware.

After the alert-scan fix, Day still shows 36 to 59 ms tail updates on the iPhone 14 Pro. On the iPad Pro, the new host still hits worst updates of 49 to 68 ms in landscape Day, 90 to 95 ms in portrait Day, and 116 to 125 ms in portrait Week. Those windows include work beyond drawing, and we still need to attribute them and measure touch-to-screen latency directly.

## Source and reproduction

The calendar renderer and benchmark harness are open source in [AbregaInc/banana on GitHub](https://github.com/AbregaInc/banana).
