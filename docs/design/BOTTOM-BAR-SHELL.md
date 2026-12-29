# One navigation layer: the bottom bar (phone) and the rail (wide)

The compact bar shows **More**, a single **Search or ask** field, then **Mail** and **Plan**.
The grid, Mail and Plan buttons show icons only. The selected page has a tinted background.
VoiceOver announces names, counts and selection. Expanded menus and sidebars keep their labels.
Both primary destinations take one tap. Plan keeps its name because it includes tasks and
events. If Mail is off, the first other enabled page takes its place. Sheets never occupy
a shortcut. The phone's More menu excludes the shortcuts. The iPad drawer includes all pages
and temporarily replaces the shortcuts. The wide layout keeps its sidebar and one toolbar.

## Where it applies

By width (`ShellLayout`, measured at the root of the shell), never by device:

- **Under 1,100 pt** (a phone either way up, an iPad upright, any split or Slide Over): the
  bottom-bar shell. An iPad upright is the phone's layout with wider pages: Plan shows its week,
  Mail its list and reader side by side under one top row ("Inbox ⌄ 40" … "•••"), and the reader
  has the subject with one "•••" in place of the row of icons (approved images, 7 Nov 2026).
- **1,100 pt and up** (an iPad on its side) and the Mac's window: the rail and one top toolbar
  (*Wide*, below).

In the shells Mail has no sample-mail strip and no rule under its top rows; the standalone
`--mail` page keeps both.

The standalone screenshot and test routes (`--plan`, `--wellness`, `--mail`, …) draw a page
without the shell and keep its own controls; `--ui-preview` draws the shell.

## The pieces

| Piece | Where | What |
|---|---|---|
| `ShellRules.swift` | `Banana/Model` | Pure: which pages are listed (`ShellPage.listed`), what the field shows (`ShellFieldMode`), where the player sits (`ShellPlayerPlacement`), how a plan title matches (`ShellSearchRules`). Unit-tested. |
| `ShellSearch` | `Banana/Views/Shell/ShellSearch.swift` | The field's words and results. Its own object: a keystroke redraws the field and the results, never the shell or the page. |
| `ShellBottomBar`, `ShellSwitcherOverlay`, `ShellResultsOverlay`, `ShellPlayerCapsule`, `ShellPlayerChip` | `Banana/Views/Shell/PhoneShell.swift` | The compact shell. |
| `PageTitleMenu`, `PageTitleText`, `BodyTitleMenu`, `\.bottomBarShell` | `Banana/Views/PageChrome.swift` | A page's one top row. With `bottomBarShell` set, `ReviewToolbarItem` and the + draw nothing, and "…" loses Settings and Assistant. |

The bar, player and top row use system glass. The phone’s More menu uses an opaque background
and full-width rows at least 48 pt high. If the available height is too short, the rows scroll.
Results, rows and the page stay solid.

The compact footer has a clear background. Each group of controls keeps its own glass surface.
SwiftUI pages, the Mail list and the Plan grid use the system’s soft bottom scroll edge to blur
content as it passes beneath the controls. Wide layouts use the automatic edge style.
Feedback capsules keep their own opaque surfaces. The shell uses [SwiftUI’s native safe-area bar](https://developer.apple.com/documentation/swiftui/view/safeareabar%28edge%3Aalignment%3Aspacing%3Acontent%3A%29) for content insets and scroll-edge treatment.
The skip notice follows the measured footer bounds at every width. A regular Undo toast clears
both the footer and the skip notice. The page switcher stays above transient feedback.


## Every old control and its new place (phone)

| Before | Now |
|---|---|
| Tab bar | Mail and Plan on the right. More on the left shows other enabled pages. Tap again or tap the dimmed page to close it. |
| Review: the chart button at the top left of every page | The switcher's **Review**, on the subject of the page showing (a sheet, as before) |
| "…" › Settings | The switcher's **Settings** (a sheet, as before) |
| "…" › Assistant | The Banana logo inside the field |
| "…" › Routines | Stays in "…" |
| The + at the top right of every page (the one list of everything) | **The field**: with nothing typed, choose Add for the full list, this page's kinds first. Picking one opens it on its page (`onAdd`), as the + list did. `PageChrome`'s one-add rule holds: there is one way to add per page, and it is the same on every page. Mail's compose stays at the inbox's top right (the design) |
| Now-playing bar (`tabViewBottomAccessory`) | A glass capsule just above the bar: artwork, show and episode, play/pause, a chevron that hides it. Hidden, it is a round artwork with a progress ring at the left end of the field: tap brings it back, a swipe left stops playback (VoiceOver: "Stop playback" action) |
| Apple Music wake bar | The same place, as a glass capsule |
| **Plan** Day · Week switch | Under the period picker's chevron ("Week ⌄") |
| **Plan** date line (back, name, Today, weather, forward); then (6–8 Nov) a title ("Today ⌄", "This week ⌄") with "‹ Today ›" at the right | The paging group every shell has (`PlanPagingRow`, the toolbar's `PlanPagingToolbar` drawn as a row; the owner, 8 Nov 2026): "‹", the period picker ("Week ⌄" with the dates beside it, "Nov 2–8"), "›", then Today only away from the current period (`PlanPaging.showsToday`, one rule on every device, the owner, 9 Nov 2026); the weather beside it; "…" at the right. On the current period the weather is in the row at every width; paged away, Today comes back and, where both don't fit, the weather gives way first. Then the dates move under the name, and only on the narrowest go (`PlanPaging.topRowLayouts`); the targets stay 44 pt and the name is never cut. The row is Plan's own view, not the bar's toolbar (which moved its items into an overflow menu with room to spare). Swiping still steps |
| **Plan** list icon beside each day number (Week) | Gone: the day's letter and number select the day and, with anything on it, open its whole list, as the icon did |
| **Plan** "Needs attention" row (and, 6–9 Nov, a count on the period picker with the list under its chevron) | Gone as a place of its own (the owner, 9 Nov 2026: "they should be unified"). Each item (a routine past its time, a meal to review, a dose due) is a chip in today's row beside the reminders and routines, on every device, with the reminders' look and actions: the circle does it, the words open it (`PlanAttentionChips`). No header and no count. Where the row wraps and there are more than fit, the last chip is "+N more" and opens them all; the row that scrolls sideways shows every one. The Mac has them in today's To do column |
| **Plan** magnifier (Google Calendar search) | The field. Plan results come from the timeline on the device; "Search all calendars" under them opens the same calendar search with the words in it |
| **Plan** booking share button | "…" |
| **Plan** all-day band and reminders band | One row of chips that scrolls sideways: the day's all-day events (Day), routines with no time, reminders. None wait behind "+N more" |
| **Body** Workouts · Food · Taken switch | "Workouts ⌄" title menu, with what is waiting in each |
| **Notes**, **Library** | Their name at the left; "…" at the right |
| **Mail** search row | The field; Mail's results open the conversation inside Mail's own search of the same words, so Back and the cursor work; an × beside the place's name returns to the inbox |
| **Mail** Accounts menu row | The place menu under the title ("Inbox ⌄") › Accounts |
| **Mail** conversation: Back and six icons | Back with the place's name, and "…" (newer, older, reply, reply to all, forward, star, unread, archive). On the bar the field reads "Reply or ask" and starts a reply; a round Archive sits beside it |
| **Mail** conversation read oldest first, reply under the last message | Newest first on every layout (`MailReadingOrder`): it opens at the top on the latest message, older ones going down; bodies load in that order. A reply being written, or the mark of a kept draft, sits under the subject, above the newest message it answers. The sender of each message opens Details |

The bar steps away while a keyboard is up for anything but the field (a note, a form), and the
switcher and page shortcuts step aside while the field is in use. The assistant stays in the field.

## Wide: the rail and one toolbar (iPad, Mac)

Approved the same evening as direction B ("ipad rail plus top bar B and Mac also same. same for
mail"), and narrowed on 7 Nov to an iPad on its side and the Mac. No bottom bar there.

| Before | Now |
|---|---|
| iPad sidebar / floating top tab strip; Mac source list | Small icons and labeled rows, with separate disclosures for Plan accounts and Mail accounts and folders. The 202-point native Mac column contains the traffic lights and hides from the toolbar or View › Hide Sidebar (⌃⌘S). In a wide iPad window the 206-point sidebar stays beside the page. At narrower widths its existing Pages button opens the sidebar over the page, and selecting a destination dismisses it. |
| Review row | A rail button (the page Review, as before) |
| Routines row / tab | "…" on every page (`MoreMenu`), and the menu bar's section commands |
| Assistant row (iPad) / "Ask or add" toolbar button (Mac) | The Banana logo opens or closes chat. With a query it becomes a send arrow. Chat opens in the inspector beside the current page. |
| The +, top right | The field, focused with nothing typed (as on the phone). C still creates on the Mac |
| **Plan** (iPad) Day · Week switch; then (7–8 Nov) back, forward, Today and "Week ⌄" in the toolbar with the date line's back, name, Today and forward again under it | The Mac's toolbar, three groups (HIG, Toolbars; the owner, 9 Nov 2026; `PlanPagingToolbar`, one view on both): "‹", Today only away from the current period, "›"; then "Week ⌄" with the dates beside it ("Nov 2–8"; Day and Week under the chevron) and the weather; then the field and "…" (booking share, refresh, briefing, availability, setup, Routines) at the right, where the field is on every page. The rail hides like a system sidebar (its button at the toolbar's leading edge, ⌃⌘S) and stays as left. No date line under the toolbar (the owner, 8 Nov 2026: "duplicate week controls") |
| **Plan** (Mac) toolbar | Previous, Today, date range, view menu (Day, 3 Days, 5 Days, Week), then Next, together on the left. Today stays visible and is disabled in the current period. Search is centered and becomes an icon in a narrow window. "…" holds sharing and Refresh. The View and Go menus carry the same commands. |
| **Body** switch (Workouts · Food) | "Workouts ⌄" title menu |
| **Mail** (iPad on its side): search row, accounts row, the column of places, the place's name over the list | One row: "Inbox ⌄" (places, accounts), the field, "…" (reply, reply to all, forward, archive, star, unread, new message); then the list and the reader, with the details closed until `]`. Swipes and keys unchanged |
| **Mail** (Mac) | The place menu and "…" share the window toolbar with Search. The sidebar also offers an account picker and quick links for Inbox, Starred, Sent, and Drafts when Mail is enabled in the build. |

## Badges

The old tab bar's badges, from the same counts (`ActionItems.Counts`, kept by `ActionBadges`),
plus Mail's (`ShellBadge`):

- **Plan**: overdue reminders.
- **Body**: meals to log or check, and doses due and not yet marked (the old Body tab's count).
- **Mail**: the unified Inbox's unread conversations (across accounts), as the mail source
  publishes them with the places (`MailPlaces.mailboxCounts[.inbox].unread`, a `MailCount`):
  the live source counts them on the index's queue (`unread = 1` on the view's partial index,
  capped at 10,000 with "+"), at most once a second and after each commit that touches a view,
  only while the places are observed; kept in `ActionBadges.mailInbox`. The Inbox title keeps
  its own number (conversations, read or not). Mail's store opens two seconds after launch when
  Mail is on, so the badge is there before Mail is opened: it opens the index and reads; no
  network, no sync starts until Mail is shown. Not on the app icon.
- **Notes, Library, Review, Settings**: none.

Each shortcut carries its own count. More adds up only the other pages. During composition
it covers every page while the shortcuts are hidden. Sidebar rows carry individual counts.
Visual badges cap at 99+. VoiceOver reads the page name, selection and count.

## Mail's Details

One rule for every layout (`MailArrangement.detailsPlacement`): Details open as the column at the
right of the reading pane where the page lays out beside itself and has room for it (an iPad on
its side, the Mac), and as a sheet everywhere else (a phone, an iPad upright, a conversation open
full width): half height to start, pulled to full, with Done. Two ways in, the same everywhere:
"…" › Details (the reader's "…", or Mail's "…" in the toolbar), and Message details
on the sender’s contact card. Builds without contact cards open Details directly from the sender.
`]` and the reader's icon row still toggle the column on its side.

What the field finds hangs under the toolbar's middle (`ShellWideResults`), a solid panel; a
click beside it puts it away, and Esc does on the Mac.

## Mail composer

The bottom field grows into `MailComposerBox`. The session keeps its size in
`MailNavigation.dock` and its draft in `MailComposerModel`.

- **Reading while writing.** Reply opens above the keyboard. The reader brings the message being
  answered into view. Once the reader moves by hand or with the message arrows, growing the
  reply leaves the reading position alone. Scroll in either direction to read. Hiding the keyboard
  or opening a picker keeps the draft open at the same size.
- **Resize.** Drag the grip up or use Expand to fill the reader. Tap the grip or pull it down
  one step to return to a docked reply, then again to minimize. VoiceOver can adjust the grip.
  The gesture uses actual vertical travel. A short flick or a sideways movement has no effect.
  A long pull on the grip puts the draft away. An unfinished address stays open for correction.
- **Minimized.** Tap the draft preview to resume in the last field. Drag up on the preview to
  resume or down to put it away. Send and its menu have separate targets. Discard is available
  from the toolbar and the draft menu. Failed drafts with unsaved edits require confirmation.
- **Layout.** Docked text grows from two to four lines on iOS. Long content scrolls between
  the grip and the actions. On short screens, first the grip and then the actions join the
  scrolling content to leave room for typing. When there is enough height, a docked reply
  keeps part of the thread visible. Expand uses all of the available height.
- **Audience.** Reply All is the default. The menu at the start of To also offers Reply and
  Forward. If both replies have the same audience, the menu shows only Reply and Forward.
  R replies and Return replies to all. Changing the audience preserves manually added recipients,
  including blind copies. Switching between a reply and a forward creates a different draft.
  A switch that would lose an added file keeps the original draft open.
- **Addresses.** While writing in a docked iOS reply, show the first recipient and counts for
  any others. Tap the summary to edit. Keep unfinished input, suggestions and focused fields
  open. The copy control names the fields still hidden. To, Cc and Bcc share a column. When
  an address needs more width, wrap it in the shared column while edit, remove and typing
  targets fit. Otherwise stack the labels. Put the add button for a missing copy field on
  the preceding visible row. Suggestions align with the active field. When there are multiple
  senders, keep From in the header through expansion, collapse and focus changes.
  In a new message or forward, entering the body with familiar, settled recipients folds
  the addresses into an editable summary. Keep the subject editable and omit its label
  only when populated. Keep fields open for unfamiliar addresses, sender warnings or pending
  edits. Sheets, cards, accessibility sizes and an open inline chooser put From first in
  the form above all recipient fields. At accessibility sizes the save
  status gets the width of the form, the sender's address sits under the name and the typing
  field wraps when the last address needs the space. Opening From within the form keeps the
  selected sender on the button and lists the alternatives below it. Tap the button again to
  keep the current sender. New messages and forwards show Subject and start in To.
  Group To, Cc, Bcc, From and Subject with a shared system text style and contiguous
  control targets. Stacked fields keep a small gap between groups. Suggestions start at
  the typed text. Compact layouts put the full address below the name. Return accepts
  the highlighted suggestion. Show its Return symbol after arrow navigation. Emphasize
  the matching letters and omit decorative initials at larger text sizes. The address
  becomes a recipient only after acceptance.
- **Signature.** Keep the full signature selectable. Its menu removes it from this draft.
  Add signature restores it. Keep the signature control in the same header position in
  both box heights. Expansion reveals the text below the body with no second menu.
  Failed sender changes restore the confirmed address and show a warning under From.
  A failed signature restore keeps Add signature available and identifies the signature.
- **Writing space.** Compare full composers at equal available heights, measuring the
  editable body. Let the body use spare height. Docked replies leave room for the thread.
  Sender, signature, reply style, recipient names, counts, labels and subject share one
  Dynamic Type style. Use color to distinguish secondary labels. Keep address edit and
  remove targets at full height even when the visible space between rows is smaller.
- **Writing tools.** Use the Banana logo for Write with Banana wherever the assistant is
  available. Keep the header, formatting and footer actions on their physical sides
  across interface and writing directions. Send stays on the right. Localize field
  order and reading direction within the draft.
- **Writing direction.** Automatic follows paragraph content. The direction control in
  formatting overrides only the current message editor. It leaves surrounding controls,
  drafts and outgoing text unchanged. Automatic restores content-based direction.
- **Controls.** Use a plain disclosure for the reply mode. Keep the full touch area around
  the label and around each tool. Address and file tokens have distinct edit or preview and
  remove targets. Show a single file's size once. Keep totals for multiple files and always
  show a size warning for an oversized attachment.
- **Send.** The main action sends with the choice shown on it. An archive symbol inside the
  action means Send and Archive. The chevron changes that choice and offers Send Later where
  supported. Keep the options available when the message is empty. Send needs a recipient
  in To, Cc or Bcc. A typed address still goes through validation. An empty reply needs text or
  an attachment. Pending imports, sender changes, audience switches and unfinished link or time
  selection keep Send unavailable. Finishing work never automatically sends a draft.
- **Scheduling.** When any preset and its time cannot fit side by side, put the time below
  the label for every choice. Keep the sending device and delivery conditions visible.
- **Tools.** The attachment menu includes Photos when space is tight. Compact controls keep
  formatting and scheduling available under Add. Where available, the assistant replaces
  the actions with its instruction field and offers Undo for its draft.
- **Other layouts.** On a phone the switcher steps away while writing. On an upright iPad
  the composer grows beside the switcher. A wide iPad or Mac uses the reader pane. The
  standalone `--mail` route keeps the card and sheet in `MailComposerView`. The sheet has
  a native Close button. Close, Back and changing threads check unfinished edits before
  leaving. Choosing files from a minimized draft reopens that draft.

## Search or ask

After 24 ms without an edit, search runs the existing providers. Each edit cancels pending work. Results appear only for the current trimmed query of two or more characters.

- **Plan**: the occurrences already in memory (the same list the assistant searches), by word
  prefix; what is next first, then the most recent past. Five shown.
- **Mail**: `MailSource.observeList` on a search scope of the words, five rows — the same path
  Mail's own search runs, so the sample mailbox and Gmail answer alike. Only with Mail on.
- **Notes**: `VoiceNoteStore.matchingNotes`, the list's own search.

Return runs the local search immediately. The last three distinct searches submitted or
opened from a match are held in memory. Typing alone and sending to the assistant do not
add to this list. In builds with `BANANA_AI`, tap the Banana logo to open chat or use the arrow
(⌘Return) to send the field's words. Results inside chat restores the query in one action.
Compact chat uses a sheet. Wide chat leaves the current page interactive. Builds without the
assistant keep the search field and omit its chat controls.

## Not done / open

- Notes and Workouts keep their own filter rows under the top row (`LiveFilterSearch`): they
  filter by date, kind and more than the field's words. Whether the field should take them over
  is the owner's call.
- Week mode steps weeks from the title menu only; the date line's swipe went with it.
