+++
title = "The end screenshot passed while the calendar jumped 353 points"
description = "End-state UI tests pass even when a calendar jumps under your finger during a fast swipe or after checking off a reminder. How we measured every frame on a physical phone and iPad."
published = 2026-12-04
updated = 2026-12-09
author = "Banana team"
category = "Engineering"
draft = true
+++

Swipe twice quickly in our Day view, and the final screenshot showed the right date. In the screen recording, the calendar had jumped 353 points past the finger on the way there.

An ordinary UI test never catches that. You drive a gesture or tap a button, wait for the screen to settle, and check the final state. If the right date is on screen or the reminder is checked off, the test turns green while the view lurches under the user's eye.

We ran into this across two Calendar bugs, one while your finger is moving and one while it stays still. In both cases, we pointed a coding agent at a physical iPhone 14 Pro and M1 iPad Pro in the background, measuring every frame instead of only the end state (using the same device setup from our [earlier calendar renderer work](/blog/optimizing-calendar-rendering-with-ai/)).

## When the finger moves

Day view reuses three columns as you page forward and back. Originally, two quick flicks in a row sometimes advanced only one day because the second flick landed while the first was still coasting.

We stored the requested destination date so two flicks always landed two days ahead. When we recorded the iPhone 14 Pro screen, we saw a jump during the gesture itself. When a reusable column switched dates under an active drag, UIKit still measured the next touch from the old origin. The grid shot 353 points past the finger in portrait, and 694 points in landscape.

We then moved the origin along with the active gesture. That worked on two flicks, then broke on four fast flicks in a row. When the grid recycled a column too early, it hit its edge and shifted the date by up to 182 points in portrait and 360 points in landscape.

We then waited until the old and new visible date ranges overlapped before reusing a column. That passed 15 column changes in a row. When we tried reversing direction mid-coast, the grid slipped 12 points.

That last failure gave us the full rule. Day view now rotates its three columns only when the old and new visible ranges overlap and the finger is moving toward the pending date. Across six physical iPhone runs in portrait and landscape, all 84 measured column changes tracked the finger within rounding, including eight flicks forward and eight back.

## When the finger stays still

Checking off the last reminder in Calendar broke the opposite case, when your finger moves zero points. Tap the reminder, the reminder bar above the calendar collapses, and the meetings underneath jump up even though you never scrolled.

Part of the bug was simple. Our scroll code checked the grid's local frame instead of its position in the window, so it missed the shift when the bar above collapsed. In a related iPhone test with all-day rows changing height, the hour ruler moved 36 points while the scroll view still reported the same offset of 560.

The harder part is everything else arriving around that tap. Banana marks the reminder complete right away so the tap feels instant. An older calendar sync can still arrive showing the reminder open. A newer sync arrives confirming it is done. You might tap Undo in the middle. Any of those updates can reload the grid and bump what you are reading.

Our agent ran a frame-by-frame probe on a physical iPhone 14 Pro and M1 iPad Pro in Week view across that full sequence, tapping the reminder, delivering stale and confirming syncs, tapping Undo, and repeating both actions with refreshes arriving before and after each one. On every display frame, the probe recorded the on-screen rectangle of at least six visible meetings and the hour ruler. It also moved a separate meeting to a new time and back so a frozen view could not pass the test.

We fixed the window position check and stopped redundant syncs from reloading existing cells. Across all four interleaved stages on both devices, every visible meeting and the hour ruler moved **0 points**. No unchanged refresh triggered a layout, and the rescheduled meeting moved to its new time and returned.

An end-state check is easy to automate, and it hides the motion users feel. Once the agent replayed real gestures and recorded every frame on physical hardware, both bugs turned into numbers we could drive to zero.
