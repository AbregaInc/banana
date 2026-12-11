+++
title = "Fourteen seconds to open Mail"
description = "Opening Mail on an iPhone took up to 14 seconds. We let a coding agent chase each delay on a physical phone and iPad until disk reads hit 10 ms and only SwiftUI remained."
published = 2026-12-09
updated = 2026-12-09
author = "Banana team"
category = "Engineering"
draft = false
image = "/assets/img/blog/fourteen-seconds-to-open-mail-og.png"
image_alt = "Fourteen seconds to open Mail: disk reads dropped to 10 ms on iPhone 14 Pro, leaving SwiftUI and AttributeGraph on the main thread."
+++

Opening Mail on an iPhone was taking 5.5 to 14 seconds before the screen drew. One 4 KB search database sat behind a 1.48 GB log file, and SQLite read all of it on every cold launch.

Small teams usually stop after fixing a stall that big. Getting all the way to the bottom takes a slow loop. You verify the cause, write a fix, test on physical hardware, and measure again to see what was hiding underneath. We ran that full loop by handing the problem to a coding agent on a physical iPhone 14 Pro and M1 iPad Pro in the background, using the same setup from our [earlier calendar renderer work](/blog/optimizing-calendar-rendering-with-ai/).

## Why Mail took seconds to launch

Phone logs showed three separate delays running at launch.

SQLite writes new changes to a separate log file before folding them back into the main database. We had turned off automatic folding for Mail's databases so our own code could manage it, except only the index and intent stores ever ran that code. Mail's search database stayed at 4 KB while its log grew to 1.48 GB untouched since October. On every cold launch, SQLite read that entire log before Mail could show anything. Even on fast Mac storage in the Simulator, a 1.4 GB search log pushed store startup from 4 ms to about 400 ms. We turned automatic folding back on at 8 MiB and drained oversized logs in the background after Mail started.

At launch, Mail also checked for unsent local edits and pending deletes. Both queries scanned all 540,000 message rows instead of starting from the small tables that hold those changes. We rewrote both queries to read the small tables first. In our 540,000 message test, that startup check dropped from about 99 ms to 45 ms on a fresh launch, and from 77 ms to 12 ms on repeat opens.

Meanwhile, Calendar was competing with Mail for the main thread. Our phone and iPad shell keeps inactive tabs alive behind the screen you see. In the 15 seconds before Mail drew on the phone, the hidden Calendar grid ran 24 view updates and rebuilt 11 days of calendar layout. We now pause hidden tabs until you switch back, which cut that background work to zero.

## Why a cached email still paused

Once launch was fast, tapping a long email already stored on the phone still left a blank reader screen before the first paragraph appeared.

We put a 1,200 paragraph HTML email into local SQLite with no network calls and recorded the iPhone 14 Pro screen. Using OCR on the video frames, we timed the gap from finger lift to the first readable text. Across six fresh launches, a message whose text was already prepared took a median of **145 ms**.

App timestamps showed why. After you tapped a row, the disk read did not start for 42 to 50 ms. `MailReaderModel` launched the read in a standard `@MainActor` `Task`, so it waited in line behind SwiftUI opening the reader screen.

We switched to `Task.immediate` so the read starts right when you tap the row, letting SQLite work while the screen opens. We alternated six fresh launches of each version on the same iPhone 14 Pro.

| 1,200 paragraph local message, 6 fresh launches each | Queued `Task` median | `Task.immediate` median |
| --- | ---: | ---: |
| Prepared text on disk | 145 ms (119 to 162) | 91 ms (83 to 121) |
| Prepared text cleared, rebuilt from HTML | 162 ms (153 to 170) | 155 ms (131 to 169) |

Prepared reads started in 2 to 3 ms instead of 42 to 50 ms, and four of six launches showed readable text under 100 ms. When we cleared the prepared text and forced a rebuild from HTML, the gain faded. The HTML parser had to compete with the screen transition, which stretched the parse from about 50 ms to 94 ms.

## When disk reads hit 10 ms, SwiftUI took over

Next we sped up storage and parsing directly. `MailBlobStore.forDisplay` now hands text to the screen before writing the cached copy back to disk, decodes the first 256 paragraphs of large messages before reading the rest, and runs a faster HTML parser. On the same 1,200 paragraph cold open, the storage call dropped to **9 to 10 ms** on both the iPhone 14 Pro and the M1 iPad Pro.

Even after storage finished in 9 to 10 ms, the text sat idle for **21 to 33 ms** on the phone and 18 to 24 ms on the iPad, waiting to return to the main thread while UIKit and SwiftUI built the reader screen. In a Time Profiler capture on the phone, that wait reached 59.5 ms.

We recorded the main thread on the iPhone 14 Pro during one cold open.

```diagram
src: /assets/blog/fourteen-seconds-to-open-mail/mail-flames.svg
alt: Two main-thread flame graphs. During selection, 34 of 47 samples included AttributeGraph and three included MailReaderModel.received. When the body appeared, five of 15 included CoreText.
caption: One cold open on the iPhone 14 Pro. Read each stack from the bottom up. Each panel has its own scale.
```

Our own code (`MailReaderModel.received(_:)`) appeared in 3 of the 47 selection samples. SwiftUI appeared in all 47, with its layout engine (`AttributeGraph`) in 34 while it built the reader screen. When the body appeared, 10 of 15 samples were `AttributeGraph` and 5 were `CoreText`. You can open the full [selection graph](/assets/blog/fourteen-seconds-to-open-mail/selection-update.svg) and [body appearance graph](/assets/blog/fourteen-seconds-to-open-mail/body-appearance-update.svg).

Once disk work dropped to 10 ms, we knew where to spend time next. Cold opens are no longer slow because of SQLite or HTML parsing. They wait on SwiftUI building the reader screen, and that is where the next background run starts.
