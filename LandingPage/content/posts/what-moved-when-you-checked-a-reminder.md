+++
title = "What moved when you checked a reminder?"
description = "A calendar can end on the right day and still jump under your hand. We followed six meetings through a reminder tap, an undo, and the updates arriving in between."
published = 2026-12-04
updated = 2026-12-04
author = "Banana team"
category = "Engineering"
draft = true
+++

Put your finger on a meeting in Week view. With your other hand, check off a reminder above it. When you lift your finger from the meeting, what should be underneath?

The same meeting, in the same place. Yet if you describe the interaction as a software test, it’s easy to write “tap the reminder, verify that it’s complete” and go home with a green check.

In our [first calendar performance post](/blog/optimizing-calendar-rendering-with-ai/), we hill climbed the renderer by timing the work it did during a scroll. This time the question was where an event appeared between one frame and the next. We learned how to measure that on a gesture with an obvious wrong answer. Swipe twice quickly and Day would sometimes advance just once.

Remembering the requested date fixed that. Two flicks took you two days. But the iPhone recording showed a jump, so we measured how far the grid travelled beyond the finger. In portrait it was **353 points**. Day reuses three columns as you page. When a column changed dates under an active drag, the next touch was still being measured from the old origin. Our first fix had made the screenshot at the end look perfect.

That gave us a way to hill climb. We could replay the same flicks and compare the finger and column positions immediately before reuse and on the very next movement. Moving their origins together helped, but four fast flicks could still push the grid against its edge. Waiting until the old and new date ranges overlapped passed all 15 column changes we observed in the next run. We kept those sequences and tried reversing direction while the grid was still coasting. It jumped 12 points.

That last miss explained when overlap was enough. We could reuse a column under the finger while it was moving toward the pending date. If the finger turned back, we had to wait. Across the next six iPhone runs, in portrait and landscape, all 84 measured column changes followed the finger within rounding, including eight flicks out and eight back. Each time a version passed, we kept the gesture that had beaten its predecessor.

## When the finger stays still

Back to the reminder. What should the grid do when the finger travels **zero** points? In a related iPhone test, changing the height of the all-day band moved the hour ruler 36 points while its scroll offset stayed exactly 560. The offset was measured from the top of the grid, and the top of the grid had moved. Checking off the last reminder in a row poses the same problem. To keep a meeting in place, the calendar has to account for where the grid itself sits on the screen.

And the tap is only the first update. Banana shows the completion immediately. A calendar read already in flight can arrive with the reminder still open. A later read can confirm what the person already sees. Treat each delivery as a fresh reason to lay out the day and a single tap gives the calendar several chances to move the meeting.

So we changed what we watched. On an iPhone 14 Pro and an M1 iPad, the test tapped the visible reminder, tapped Undo, and delivered calendar updates around those actions. At each display callback it recorded the on-screen rectangle of every meeting visible at the start, along with the position of the hour ruler. We also made it check that a genuinely rescheduled meeting could be found at its new time. A frozen screen would make a wonderfully stable calendar right up until you needed it to tell the truth.

In the recorded Week runs, at least six meetings were visible on each device. Through all four interleaved update stages, none went missing. Their largest measured shift was **zero points**. The hour ruler stayed put too. Repeated deliveries of unchanged data triggered zero grid layouts. That answered the question we started with. The reminder changed state, and the reader kept their place.

## What was Mail doing before the words appeared?

For Mail, the equivalent of following a meeting was watching for the first paragraph someone could read. We opened the same prepared 1,200-paragraph email on the same iPhone, alternating two ways of starting the read across six fresh launches per version. Queuing the read left it waiting 42–60 ms behind the opening screen. Starting it immediately cut that wait to 2–4 ms. In the recordings, the first readable paragraphs appeared at a median of 91 ms after finger lift, down from 145. But when we evicted the prepared text, the rebuild competed with the opening screen and the head start mostly disappeared. We kept both cases in the test. Someone opening that email for the first time would have little use for the better number.

On a cold open, we still had a gap to explain. Was the main thread busy receiving the message or laying out the screen? We took a Time Profiler capture on the iPhone 14 Pro and cut two flame graphs from that one opening. The upper graph covers the UI update that handled selection. The lower one covers the update in which the reader appeared.

```diagram
src: /assets/blog/what-moved-when-you-checked-a-reminder/mail-flames.svg
alt: Selection has 47 main-thread CPU samples, including 34 through AttributeGraph and three through the reader model’s receive method. Body appearance has 15 samples, including five through CoreText.
caption: One cold open of a 1,200-paragraph message. Read each stack from the bottom up. Width is the share of that panel’s CPU samples. The overview keeps four named parts of the stack.
```

We’d had our eye on the code that receives the message. In the selection graph, only three of 47 samples passed through that method. In 34, SwiftUI was inside AttributeGraph, the framework it uses to track dependencies between views and data. Text work was more prominent when the body appeared. Five of those 15 samples passed through CoreText. That gave us a reason to test the cost of opening the reader from the inbox before trying to speed up the receive method. Each graph covers one update in one opening. To judge a change, we’d still replay the tap and look for the first readable paragraph. [Full selection flame graph](/assets/blog/what-moved-when-you-checked-a-reminder/selection-update.svg) · [Full body appearance flame graph](/assets/blog/what-moved-when-you-checked-a-reminder/body-appearance-update.svg)

The part of hill climbing I’d borrow for the next interaction is what happened after those 15 clean column changes. We could have run the same gesture a hundred more times. Instead we asked what would happen if someone changed their mind halfway through a swipe. That’s where the next 12 points were hiding.
