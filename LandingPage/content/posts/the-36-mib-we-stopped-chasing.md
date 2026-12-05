+++
title = "Could the old build pass its own memory test?"
description = "Banana’s Notes benchmark was 36 MiB over budget. Removing 11,000 records still left it over budget. Could the build that set the budget pass it today?"
published = 2026-12-04
updated = 2026-12-04
author = "Banana team"
category = "Engineering"
draft = true
+++

Banana’s Notes benchmark said we were 36 MiB over budget. Before changing the app to win that memory back, we wanted to know one thing. Could the build that gave us the budget still pass the test?

We’d learned to trust a red test. In our [calendar investigation](/blog/optimizing-calendar-rendering-with-ai/), a hitch you could feel while scrolling led us to a card that searched 36,500 events every time it needed the next alert. With Notes, the evidence was a pair of numbers. On the iPhone Simulator, our test process peaked at about 351 MiB of resident memory. Its limit was 315.

The obvious suspect was the test library. Banana loaded 1,000 notes and 10,000 podcast episodes as part of the workload. We tried leaving them all out. The peak fell by about 13 MiB. Even with zero notes, Notes still failed.

That made the other number more interesting. Where had 315 come from? An earlier run had peaked at 299 MiB, and we’d given it 16 MiB of headroom. But that run used the iOS 26.5 Simulator. Today’s used iOS 27.0. We’d been reading the difference as a bill for changes we’d made to Banana. We’d never asked the old build what the same workload cost it today.

We couldn’t recover the exact build. The original checkout had uncommitted edits. So we rebuilt the closest committed version, restored the full test library, and gave both builds the same one-day workload on the same Simulator. Each got a fresh process. We alternated which went first and checked that both produced the same answers.

**The older build used more memory in all twelve pairs.** Across the first eight pairs, the older build’s median peak was about 360 MiB. The current build’s was 351. Rolling back the app would have taken us further over budget.

That result leaves a question open. We still don’t know exactly why the old measurement was so much lower. But we do know enough to make the engineering decision in front of us. The 36 MiB gap, on its own, gives us no reason to rewrite Notes.

We’ve proposed a small change to what happens the next time this alert fires. Keep the full library. Launch the reference build alongside the candidate. Before asking someone to find 36 MiB in the code, find out whether those 36 MiB show up when you run the old code, too.
