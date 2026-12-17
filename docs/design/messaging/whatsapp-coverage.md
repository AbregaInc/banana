# WhatsApp coverage in Banana Local Beta

The original audit compared the local Mac edition with wacli, mautrix-whatsapp and whatsapp-web.js. The table records the starting point. The implementation inventory below tracks subsequent changes.

| Area | Available at audit | Missing at audit |
| --- | --- | --- |
| Polls | Incoming question, ordered options, counts, select, change and retract a ballot. Attributed updates modify the poll. | Create a poll, add an option, inspect individual voters, jump from a historical update to a poll on another page. |
| Photos and identity | Incoming images, grouped albums, stickers, participant portraits, person cards and resolved mentions. | Group conversation photos, opening a full-size profile photo, a full-screen album viewer and authoring a structured mention. |
| Voice, video and files | Connector metadata can produce a caption, filename or type label. | Play voice notes, audio, video or video notes, open documents, attach files or record media to send. |
| Replies and message actions | Send text, display inbound quotes, send and remove reactions. | Compose a quote anchored to a particular message, forward, edit or delete a sent message, inspect reaction authors. |
| Shared entities | Person cards for recognized senders and mentions. | Import or inspect shared vCards, open a location on a map, follow a live location, act on a group invitation. |
| Interactive messages | Fallback content where supplied by the connector. | Pick from business buttons or lists, respond to a WhatsApp event, inspect payment requests or product cards. |
| Conversation state | Inbox previews, unread indication, drafts and partial group notices. | Per-message delivery/read receipts, typing and recording indicators, call actions, pinned-message navigation and disappearing-message setting controls. |
| History and restrictions | Recovery notices, revoked-message text and a phone-only view-once notice. | An old vote whose target and type were both discarded cannot be reliably distinguished from a literal text message. Missing decryption keys and privacy-hidden photos also limit what can be shown. |

## Previously reported regressions

| Report | Regression coverage or remaining uncertainty |
| --- | --- |
| Selecting a conversation collapsed the reader or centered the inbox in an empty window | Offscreen split-view tests resize the divider, change selection and measure both panes at two widths. |
| Incoming group text appeared on the outgoing side under “You” | Group attribution checks the linked identity and verified phone/LID mappings. The layout test checks incoming and outgoing bubble positions. |
| Participant numbers, raw mentions and broken links appeared in messages and quotes | Directory, alternate identity, rich text and quote fixtures cover unresolved participants, duplicate names, clickable links and contact-card destinations. |
| Email avatars and WhatsApp senders did not open the contact card | Cards share a typed endpoint. Offscreen tests exercise the card and photo lookup. Live entry-point clicks remain outside the headless test. |
| Reactions used a separate row or could not be sent | The picker appears on hover or keyboard focus. Counts overlap the bubble, and the action checks the target message. |
| One two-photo album produced a header plus several “Sent image” rows | Timeline grouping preserves chat, sender and order. The album opens in Quick Look. Missing files retain a retry action. |
| Stickers, quoted replies, WhatsApp emphasis and raw URLs displayed as ordinary text | Fixtures exercise animated WebP decoding, rich-text spans, punctuation, quoted originals and selection geometry. |
| Empty payloads displayed “(message)” or implied sync would eventually succeed | Classification distinguishes pending recovery, restricted content, group notices, unavailable history and ordinary text. |
| An old local build still showed Mail or failed to link and a later build crashed | Linking, account addition and crash-free operation on a real linked session still need smoke testing for each installed build. |
| Users wanted mail and WhatsApp mixed, an email-only view and familiar account setup | The local module has shared inbox, mail-only and WhatsApp scopes and a WhatsApp entry in Add Account. |
| Poll vote events appeared as standalone text and portraits were missing | Ballots fold into the exact original poll. Profile requests use the active sync owner, a scoped cache and a fallback. |
| With an unread filter on, reading one chat marked the following chats read in turn | The list model tests cover the rule for mail and WhatsApp: a chat is read only when the person placed the cursor on it, and the chat being read stays in the list when the poll reports it read first. A linked account has not exercised the receipts. |
| Reading a chat or choosing Mark Read did not show as read in WhatsApp | Both sent only WhatsApp’s `markChatAsRead` chat-state change and no read receipt, so the sender saw no blue ticks and the owner’s phone had no own-read receipt to clear the chat. A connector test against wacli’s fake WhatsApp client counted one chat-state change and no receipt for each, and a fake sync owner recorded requests without `receipts`. A read now sends receipts first and then the chat-state change, on the Mac, on a phone linked directly and through the Mac for a phone that uses it, and is saved, shown at once and retried as described under Conversation state. Package, phone connector, transport and queue tests cover the requests, the reported counts, persistence, retry, refusal and the inbox row. A linked account has not shown the badge clearing or the blue ticks. |
| A chat’s … menu had no Report a Problem | Every page’s … menu is a `PageMenu`, which ends with Report a Problem, and `tools/source_rules.py` refuses an ellipsis menu that is neither a `PageMenu` nor a row’s own menu. A WhatsApp chat reports its kind, transport, connection, the IDs of the messages shown and what is still waiting to send, never message text. A phone UI test opens the item from a chat. |
| A reaction waited for WhatsApp before it showed, and the phone hid it behind a React submenu | Reactions share the outbox and per-chat queue of sent messages: one per message, shown at once, saved across relaunches, resumed, retried from the bubble and replaced by the confirmed reaction without a flicker. Package tests cover replacement, relaunch, reconciliation and the five-minute window for a reaction that never comes back. A phone UI test holds a message, reacts, sees the reaction at once, sees Retry when delivery fails and finds the reaction after a relaunch. Live delivery has not been run against a linked account. |
| A group record with no content and no classification appeared as an outgoing bubble reading “Message content missing from Banana’s history” | A record with no text, media, reaction, notice or connector kind is kept out of the timeline, the chat-list preview and the read boundary on every device, including rows already stored. A contentless row keeps its stored direction, so a sender match never makes it outgoing. The connector stores a kind for every contentless record: the stub type, the payload field names, `messageContextInfo` or `empty`, and those two never replace an earlier kind. The placeholder remains for a quoted reply whose own text the history lacks. Phone and iPad draw classified notices centred, as the Mac does. Inbox, recovery, archive and connector tests trace a sanitized owner-participant record through parse, store, history page, timeline, preview and bubble side. The peer archive still dates a chat by its newest row of any kind. |
| Opening a group chat on the phone landed above the latest message | The phone reader scrolled to the latest message once, when the first page arrived, and kept that offset while rows above it grew. On a seeded 75-message group the latest message ended 1,326 points below the composer: photo thumbnails replacing their placeholders added about 1,110 points and sender portraits about 160, all within 0.1 s of the scroll. A top-up that slipped 24 rows into the window without changing the last message added 291 points more and never scrolled, because the reader only followed a new last message while it still counted itself at the bottom. The reader now holds a target: the latest message, the message a search opened, or the first message shown before Earlier messages. Every change in content or visible height moves it back to that target until the person drags or scrolls the reader themselves; stopping at the bottom holds the latest again. Package tests cover the hold, phone UI tests open the seeded group, open it at a message the way a search result does, and load Earlier messages, and check the message stays in view while photos and portraits load. A top-up through a live Mac has not been run. |
| A group member could not be messaged or saved as a contact | A WhatsApp person card, on the phone, iPad and Mac, offers Message for every participant the app can address, a phone number or a linked identity: it opens the existing direct chat or a new one with that person. Add to Contacts appears once the card has looked for a saved contact and found none, whenever a phone number is known, including a linked identity that maps to one. The phone and iPad push the system unknown-contact card with the name and number filled in, which offers Create New Contact and Add to Existing Contact; the Mac hands a vCard to Contacts. Mac checks cover the rules, a linked identity that maps to a number, and the vCard; phone UI tests cover a member with a number, a linked identity without one, the system card's Create New Contact and Add to Existing Contact, saving and returning to the card, and opening the new chat. The save test runs only when the UI test runner has Contacts access, and deletes the contact it creates. |
| Some photos opened on the Mac as a `.jfif` file that Preview could not show | The helper names a download with the first extension Go lists for its MIME type, and for `image/jpeg` that is `.jfif`, which macOS maps to a dynamic type that is not an image, so Quick Look and Preview could not render it; 35 of about 1,100 photos on the owner’s Mac had it. A downloaded file now opens under a name whose type conforms to the type WhatsApp sent, or, without a usable type, to the type read from the image bytes: the Mac adds a hard link with the system’s preferred extension beside the helper’s file, which the helper keeps, and sends that name, and so `image/jpeg`, to a phone that uses it; a phone renames its saved copy and its media index entry the next time the message opens. A file whose extension already fits stays as it is. Unit tests cover every pairing of saved extension and sent type, a photo with no stated type, and a link that follows a replaced download; a copy of an affected photo checked on the Mac reads as `public.jpeg` after the fix and as a dynamic type before. Opening it in the running app has not been checked. |
| Every member tag change in a group showed as a “Group member tag updated” line | A tag change is a `GROUP_MEMBER_LABEL_CHANGE` protocol message, and Banana gave it a notice while WhatsApp shows the tag under the person’s name. One group on the owner’s phone archive had 17 such lines in an afternoon, 22 across five groups in two days. Protocol messages other than the disappearing-message timer now stay out of the chat, the inbox preview, search and the read position on every device; an `INITIAL_SECURITY_NOTIFICATION_SETTING_SYNC` record that read “Unsupported WhatsApp message” goes with them. Package tests cover the timeline, preview and read position for live and previously classified records. A group still sorts by its newest record of any kind, so a tag change can move it up the inbox, and the tag itself is not yet shown under the name. |

## Implementation inventory

A checked item has a local implementation. Network delivery, microphone capture, Contacts import and actions in the official WhatsApp app require separate verification. The helper transport harness uses a temporary store, synthetic message IDs and an isolated sync owner.

### Polls

- [x] Create a poll
- [x] Add an option to an existing poll when its author allows it
- [x] Inspect voters and their selections
- [x] Open the original poll from a historical vote

### Pictures and identity

- [x] Display group portraits
- [x] Open the full-size profile picture
- [x] Browse every photo in an album
- [x] Compose a structured participant mention

### Media

- [x] Play audio and voice notes
- [x] Play video, GIF video and round video notes
- [x] Open documents
- [x] Attach and send files
- [x] Record and send audio. The local edition uses AVAudioRecorder for capture and the Mac’s FFmpeg installation for Ogg Opus encoding.

### Message actions

- [x] Reply to a specific message
- [x] Forward a message
- [x] Edit sent text
- [x] Delete a sent message for everyone
- [x] Inspect reaction authors

### Shared content

- [x] Inspect and import shared vCards
- [x] Open shared coordinates in Maps
- [ ] Follow live-location updates — Linked devices can show a saved position and its timestamp. Banana directs users to the phone for ongoing updates.
- [x] Inspect and act on group invites

### Interactive content

- [x] Select business buttons and list rows
- [x] Respond to a WhatsApp event
- [x] Inspect payment requests
- [x] Inspect product cards

### Conversation state

- [x] Show delivery and read receipts
- [x] Show typing and recording activity
- [x] Send read receipts when a chat is read. Reading marks through the newest inbound message shown and Mark Read covers every unread inbound message: the device sends WhatsApp read receipts for the newest 100 of those messages (`chats mark-read --receipts` on the Mac, `read-receipts` in the phone connector), then marks the chat read in WhatsApp’s chat state, and the read is taken when either reaches WhatsApp. A read or unread is saved on the device before the inbox shows it, waits while WhatsApp or the Mac is out of reach, goes again on reconnect, and when refused is dropped and the chat shows unread again; Mark Read also says so. A phone that uses the Mac hands it to the Mac, which keeps it the same way. Each attempt writes one `💬 read` journal line: `receipts 2 read, chat marked read, 412 ms` on a device that holds the link (`read-self` when the owner’s read receipts are off and the sender is not told), `read taken by Mac in 180 ms` or `read queued for Mac in 95 ms` on a phone that uses the Mac, `waiting, try 2: WhatsApp is offline.` and `given up: <reason>`.
- [ ] Handle call actions — The conversation menu opens the official Mac app. A phone-number chat opens directly. Group and opaque-ID chats require selection there. Banana has no calling engine.
- [x] Navigate to pinned messages
- [x] Change the WhatsApp timer for new messages. The conversation menu offers Off, 24 hours, 7 days and 90 days. The local edition keeps its archive, including existing imports and media, by owner choice.

### Unavailable history

- [x] Handle a historical vote without a recoverable target
- [x] Handle missing decryption keys
- [x] Respect profile-photo visibility

### Additional message families found during the source comparison

| Family | Local behavior and remaining limits |
| --- | --- |
| Poll result snapshot | Shows the supplied question, choices and counts. A snapshot has no voting controls. |
| Orders, invoices and payments | Shows the supplied order title, invoice note or request amount. Checkout, invoice attachments, transfers and refunds remain in WhatsApp. |
| Scheduled calls and sticker packs | Shows call title and local time, or the shared pack name, publisher and caption. Pack installation stays in WhatsApp. |
| Phone-number requests, status mentions, keep-in-chat changes and channel invitations | Identifies the event. Sharing a number, opening a status, changing retention and administering channels remain in WhatsApp. |
| Business templates and interactive Flows | Stored quick replies and list rows with explicit IDs are actionable. WhatsApp lists Flows among unsupported linked-device features. |

### Live checks on the local Mac

A dedicated group with a verified roster of one received the test messages. WhatsApp acknowledged text, a poll, four successive ballot states, an edit, a quoted reply, deletion of that reply, a document, a voice note, a forward and adding and removing a reaction. The official Mac app independently contained the poll, the edited text, the document, the voice note and the forward. The connector store held the retracted ballot and the edit and deletion flags. An open poll and event fixture also received acknowledged add-option and RSVP operations. The additional choice persisted in Banana’s poll store. A separate live check changed the group timer, read it back from WhatsApp, restored the original duration and read it back again. No existing conversation was used for these mutations.

The closed connector database on this Mac had no SQLite WAL sidecars. The read-only history and identity projections now use the same checkpointed-file handling as wacli. Tests exercise both an active WAL and a closed store.

### Verification limits

Card actions for vCards, product details, invitations, poll additions, pins and events depend on structured fields. Older rows from a connector that discarded those fields gain actions when the original payload is received again. Plain text alone never authorizes a message mutation. A missing target, message secret, chat permission, or visible portrait remains unavailable.

WhatsApp lists live location among the unsupported linked-device features. The official Mac app handles calls. [Linked-device limitations](https://faq.whatsapp.com/378279804439436/) · [Mac calling](https://faq.whatsapp.com/1153602608602452/?cms_platform=mac-desktop)
| The phone’s WhatsApp list went empty for minutes after Banana restarted on the Mac | At launch the Mac shared its list before reading it. The phone received no chats, and every shared conversation was withdrawn, then sent again once the list arrived. The phone kept the empty list until its next fetch, up to eight minutes. The Mac now shares a list, synced or answered directly, only after reading that account’s chats since it last cleared them: at launch, when WhatsApp access returns, and after linking another account. A model test covers the rule. A relaunch with a linked account has not been run. |

## Evidence and regression practice

For each new or changed message family, trace a real protocol payload or a sanitized fixture from connector event through persisted history, conversation preview, chat row and available actions. Include live and historical delivery, duplicates, replacements, retractions, missing parents, inaccessible content and same-name participants where relevant. Preserve ordinary text that resembles a connector fallback. For writes, check account, chat, target, acknowledged selection and ambiguous failure. Use a fixture recipient or a fake sync owner for outbound verification.

Inspect light and dark offscreen renders at narrow and normal widths. For permission- or session-dependent content, exercise the transition from unavailable to available while the same row remains visible. Record separately whether persistence, rendering, connector routing and a real network operation were verified. Update this table when support changes.

The mautrix converter separates poll creation, response and target identity, as well as the media and interactive families audited above. Its avatar implementation distinguishes a hidden photo from a fetch failure. [Message conversion](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/msgconv/from-whatsapp.go) · [Polls](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/msgconv/wa-poll.go) · [Avatars](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/connector/userinfo.go)

whatsapp-web.js keeps the parent message key when a poll is missing and represents deselection with an empty selection. wacli stores the latest ballot per voter and provides the encrypted vote operation used by Banana. [WhatsApp Web vote model](https://github.com/pedroslopez/whatsapp-web.js/blob/38eb45b2759450cc6fccb6a7a3f2cbc3bdb87db2/src/structures/PollVote.js) · [wacli poll commands](https://github.com/openclaw/wacli/blob/v0.27.0/cmd/wacli/poll_cmd.go)

Run the messaging package tests and the offscreen Mac messages layout tests for data and presentation changes. For poll transport, run `python3 tools/whatsapp/test_poll_transport.py "<local beta app>/Contents/Helpers/wacli"`. It uses a temporary store and a fake sync owner.

### Mac screenshot review

Run `tools/mac-messages-layout-tests/gallery.sh <output-directory>` to render the conversation, composer, linking flow, message families and sheets with a synthetic account. The renderer uses the shipping SwiftUI definitions, supplies its own history, contacts and media, and mounts sheets directly. It requires ImageMagick and FFmpeg. Each transcript is captured at 330 and 540 points in both appearances. The basic layout suite captures the split inbox and profile cards with `BANANA_MESSAGES_RENDER_DIR=<output-directory> tools/mac-messages-layout-tests/run.sh`.

Compare the old and new screenshots of the same fixture side by side. Inspect bubble alignment, sender runs, the visible transcript above the composer, picture framing, sheet contents and the reading position around a page boundary. The Apple Messages guide and the WhatsApp Mac App Store gallery show the reference layouts. [Apple Messages](https://support.apple.com/guide/messages/icht35827/mac) · [WhatsApp for Mac](https://apps.apple.com/us/app/whatsapp-messenger/id310633997?platform=mac)

`ReviewScreens.swift` compares before and after images with Vision text recognition for the compact composer, sender grouping, incoming and outgoing alignment, history continuity, reply drafts, shared contacts and roster results. Reference screenshots and inspection galleries belong in ignored local evidence. These captures exercise view presentation with synthetic data. System pickers, menu tracking, external app handoffs, microphone permissions, live transport and physical scroll latency require separate checks.

The mixed inbox and the WhatsApp account view share Inbox and Secondary placement on this Mac. New conversations start in Inbox. The row context menu moves a conversation in either direction. Inbox filters can hide read email and read WhatsApp chats independently. Each provider filters before pagination and placement. Existing unread-only preferences carry over to both filters. Drafts use their own list. Local placement keys include the provider, account and conversation ID.

The local Mac search field uses the linked account’s message index and opens the selected historical message. Of WhatsApp’s protocol messages only the disappearing-message timer appears in a chat. The rest, group member tag changes among them, stay out of the chat, its preview, search and the read position, live or previously classified.

After linking, the local Mac edition starts the connector at launch. It verifies the Desktop account, imports visible conversations and available records transactionally, and primes account-scoped portraits. The Desktop pass preserves deletion records, hidden chats, existing messages and read state. Standard attachments use verified local files up to the connector’s 100 MB limit. Unknown Desktop-only payloads retain their place and can be opened in WhatsApp. The linked phone supplies richer wire data where available.

The live connector requests earlier history for direct and group chats with a local message anchor, one chat at a time. It tries the linked identity and phone identity, saves per-chat outcomes, and backs off when the phone is unavailable. Reaching the oldest record the phone will return doesn’t establish lifetime completeness. Neither linking nor history import requires sending a chat message.

WhatsApp saves fetched profile thumbnails and full-size pictures in the linked account’s private folder. Group and participant cards share them with the inbox. Mail and calendar cards can read a saved picture when the linked person has one unambiguous international phone number. If macOS denies Desktop archive access, WhatsApp settings offers a folder picker while linked-phone sync continues.

An edit updates its original bubble in place. The linked archive keeps the earliest known position for an edited message across repeated deliveries. When an older archive places a message after its own edit, Banana uses the edit time as an upper bound until an earlier original is available. A verified WhatsApp Desktop record can supply the original sent time. Both repairs also update an affected inbox timestamp.

With Focus set to unread WhatsApp chats, Inbox keeps the selected row visible when its read state changes. Secondary always shows both read and unread chats. Leaving that row reapplies the unread filter. When a row leaves and the cursor lands on a neighbour, the pane shows that conversation and leaves it unread until the person selects it. The same holds for the conversation shown on entering a list. Opening the latest messages in the active reader marks through the displayed inbound message ID. Background windows and older history pages leave the read position alone. On-demand history pages preserve the live unread count.

## Local iPhone and iPad edition

Build the Debug configuration of the `BananaLocalBeta` scheme. When built with `BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED`, Mail uses the unified classic inbox (`MessagesCompositeSource` wrapping `MailSource`, backed by `MessagesInboxController` for Inbox and Secondary, account scopes, Focus rules and local WhatsApp snoozes) across `MailSection`, `MailListColumn`, `MailReadingPane`, `ShellSearch`, and `WideShell`. The standalone greenfield inbox prototypes and the `-mobileMixedInboxEnabled` toggle have been retired, while WhatsApp linking and `Disconnect WhatsApp` (`unlink`) live under Settings → Accounts & calendars → WhatsApp (`MobileWhatsAppSettings`). Linking requests full history (`AutoHistory`) and the connector requests gaps from the primary phone. WhatsApp controls how much history it returns. The local archive is excluded from device backups.

| Surface | Mobile behavior |
| --- | --- |
| Inbox | Email threads and WhatsApp chats share chronological order. Account scopes, independent unread filters, search, and Inbox and Secondary folders apply on both devices. Routing preferences are stored per installation. |
| Reading | iPhone pushes a conversation. iPad keeps the list alongside the reader at regular widths. Reading through the newest incoming message preserves the selected chat in a filtered list until leaving it. |
| Conversation | Incoming and outgoing text, replies to the chat, quotes, links, mention details, polls, reactions, photo albums, stickers and attachment previews use the local archive. The composer retains its draft when delivery is uncertain. |
| Contact cards | Inside a conversation, tap a sender name, portrait, or mention for their contact card. A verified phone number or email address can match a saved Contacts entry, including its photo and native details. Message opens the person’s direct chat, or a new one, and Add to Contacts offers the system card with the name and number filled in when no saved contact matches. |
| Connectivity | A foreground session connects directly to WhatsApp. Suspended delivery and WhatsApp push notifications are outside this implementation. |
| Profile pictures | Chat rows, the conversation title, group sender names and contact cards show the picture the paired Mac holds. The contact card opens the full-size picture. A row without one keeps its initials. |
| Desktop-specific actions | Mobile does not yet expose the desktop attachment and voice-note composer, poll creation, message editing and forwarding. A phone asks WhatsApp for no profile pictures itself. |

The connector build runs the mobile archive regression test on the host, covering an unlinked store, chronological history, continuation, unread filtering, search, and offline mutation handling. Simulator review can open a seeded conversation with `--mail --mail-fixtures --messages-open-chat <fixture-chat-jid>`. Live delivery requires a linked test account.

Holding a message lifts it with the system context menu: a row of six reactions on top, then More Reactions and Copy. A reaction of your own outside the six takes the last place in the row. Double-tapping a message opens the same row in a popover above it. Reactions sit in a pill overlapping the bubble’s lower edge; tapping it lists who reacted, with your own reaction first and Tap to remove. Choosing your current reaction again removes it. VoiceOver offers React, Copy and Show reactions on each message. A reaction shows at once, a spinner appears when delivery takes longer than a quarter second, a clock while a Mac relay holds it, and a failure keeps the reaction with Retry and Dismiss under the bubble. On the Mac, a right-click shows the same reactions as a palette, then Reply, Copy and the message’s own actions; the reaction count opens the list of who reacted.

The shell’s Search or ask field searches mail and WhatsApp. Search by chat name to find an archived conversation. Search for archived chats through Desktop Link requires a connected Mac with support for the same query. The row menu and trailing swipe offer Unarchive for archived results. Archiving affects the whole WhatsApp chat. Snooze stays in Banana and returns the chat to its original lane.

With focus outside a text field, E archives, Shift-E moves a chat back to the inbox, Z undoes the last supported change, U toggles read status, H opens Snooze and R focuses the WhatsApp composer. The pane and full conversation share the reply command so only the visible editor takes focus. Star and Forward are message actions in WhatsApp and have no conversation shortcut.

Check a direct link and a Mac relay with the same sequence. Archive a chat and immediately undo it, then archive again and find the chat by name. Unarchive from search and verify the inbox on the paired phone. In both the pane and full conversation, press R and type the shortcut letters. They should go into the draft without changing the inbox. Verify new links show Banana followed by the device name when available.

On iPhone, request a phone-number linking code in Banana and enter it in WhatsApp’s linked-device settings on the same phone. For Banana Desktop Link, Settings accepts either a live scan of the Mac pairing QR or a screenshot selected from Photos.

Paired mobile devices exchange missing message records with the Mac over the encrypted direct Desktop Link. The sender and receiver compare the WhatsApp account identity from their local sessions. Cursors belong to both archive instances and advance after an acknowledged page. A replay keeps existing records and read positions. Imported messages retain available sender, quote, reaction and standard attachment metadata; media bytes, historical poll ballots, app credentials and device encryption sessions are outside this transfer. Chat routing and snooze preferences remain per installation.

A phone or iPad that uses the Mac's WhatsApp without its own link keeps a receive-only copy of the Mac's archive. It takes the account from the Mac's relay state and stores records in the same local archive, with no WhatsApp session. `whatsapp.archive.page.v1` delivers the newest messages first, then walks back through history by time, and replays the Mac's message change journal since the last pass. An edited record replaces the phone's copy, and a revoked, deleted or withheld record is removed from it. A change position the Mac no longer retains walks that Mac again. The position is saved beside the archive for each Mac archive, so a second Mac starts its own walk and the first resumes where it stopped. Once the phone holds the Mac's chat list, `whatsapp.archive.recent.v1` fetches the newest 75 messages of every chat that is unread or had a message in the last seven days, unread chats first, before the walk continues; 75 is the conversation's first page, so such a chat opens from the local copy. The plan and its position are saved with the walk, and its records land through the same idempotent write. A page of 24 rows is requested every five seconds through the cloud relay or Tailscale. On the local network the phone asks for up to 2,000 rows, the 512 KB reply cap sizes each page, and passes follow each other without a pause. A pass in flight holds a background task and continues while iOS allows; a failed pass is tried again after 5, 10, 20, 40 and then 60 seconds. Once a pass the Mac counts the rows left to walk, and the Accounts menu and the end of the inbox read “Backfilling, about 4 min left” from that count and the measured rate, “Backfilling” before a rate is known, and “Backfill paused” after a failed pass. The row count and the count of rows left are optional fields: a Mac on an earlier build answers 24 rows and no count, and declines the recent operation, after which the phone walks as before and offers it again in an hour. Linking the phone directly keeps the copy when the linked account matches and removes the copied records after pairing when it differs. An account reset removes the copy. The exchange uses Desktop Link with the cloud relay allowed, and stores nothing in the service. Conversations and search read the local copy. A reachable Mac supplies the newest page of an open conversation, and search asks the Mac until the walk has finished. Media stays on the Mac and downloads on demand. Poll ballots and receipts reach the phone through the Mac's newest page only. A Mac on an earlier build declines the operation and the phone keeps reading conversations from the Mac as before.

The chat list a Mac hands a phone directly holds its newest 200 chats and every unread chat beyond them, up to 200 more; the copy published through the service stays at the newest 200. A chat is titled by the name the Mac resolved, and the Mac reads its contact directory again within ten seconds when a read came back incomplete.

The phone's journal records the sync in counts and milliseconds: `state adopted`, `thread fetched`, `portraits`, `recent`, `recent complete` and `pass` lines under `💬 relay`, `💬 portraits` and `💬 archive`.

The archive tests use synthetic stores. The exchange has not been run against a linked account.

Profile pictures reach a phone or iPad through `whatsapp.hub.portrait.v1`. The phone names a chat or person and a size, and the Mac answers from its saved pictures or fetches one as its own inbox would, within the reply size used for media. The phone keeps each picture under Application Support beside the hub media, outside device backups, by account, identity and size. A person known by a phone number and a linked identity shares one picture. `whatsapp.hub.portraits.v1` fetches the pictures of the listed chats together, up to 64 a request, when the Mac becomes reachable and when the list changes, without waiting for rows; the Mac fills its own saved pictures when it hands a phone the chat list. A Mac on an earlier build declines the batch and rows ask one at a time as before. A row on screen asks; a row that scrolls away before its turn is dropped. A cancelled request says nothing about the Mac, and one failed picture does not pause the others; two failures in a row do. A saved picture shows at once and is confirmed with the Mac once a day by its version, so an unchanged picture is not sent again. No picture is remembered for fifteen minutes. A Mac on an earlier build declines the operation and the phone stops asking for an hour, and an unreachable Mac is retried with growing pauses. A phone linked to WhatsApp itself uses the same pictures when a paired Mac holds the same account. The store tests use synthetic pictures; the exchange has not been run against a linked account.

A Mac names a person from both of its stores, read whole with each directory load: the name given in Banana, the saved name, the business name, then the push name. A linked identity and its phone number share one name. The chat list a Mac sends to a phone resolves its chats first and carries their names. The tests use synthetic stores.

An action a phone queues in the cloud is carried out by one Mac. A Mac linked to the action's WhatsApp account writes a claim record of its own, completes a round trip with the service, and acts only when its claim is the first the service received. A Mac whose claim came later waits for the receipt. When the first claim is two minutes old with no receipt, a read, archive, reaction or vote is claimed again and carried out, and a message is marked delivery unconfirmed and is not sent. A Mac on an earlier build ignores claims and acts at once. A message whose direct attempt had no reply and was then queued can still be sent by a second Mac. The claim tests run two sync engines against an in-memory service; two linked Macs have not been exercised.

### Mobile screenshot review

Capture the intact application shell on both shared test simulators before editing, after each design iteration, and from the build selected for installation. Use the same Notes toolbar, mixed inbox, open group conversation, open newsletter with its body visible, empty Secondary inbox and shell search on each pass. Inspect the actual screenshots side by side. Check the reading column, sender and preview hierarchy, unread marks, last bubble, and composer clearance above the floating controls. The synthetic conversation includes an incoming message, an outgoing reply and a link. The seed also holds a busy group, Trail club (`2@g.us`), with 96 messages from six members, photos that load from local files, members known by a number and by a linked identity. `--messages-open-message busy-041` with `--messages-open-chat 2@g.us` opens it at a message the way a search result does.

Verify that the account selection limits the available folders and keeps supported folders when switching accounts. In All accounts, compare All messages with All mail. Under WhatsApp, All chats includes read and Secondary conversations. Focus is available only in Inbox. A fresh installation shows all inbox email and unread WhatsApp chats. Change either rule, close the settings, and toggle Focus off and on to discard temporary changes. Save as default applies only to the displayed channels. Move an unread chat to Secondary, mark it read and verify that it stays in Secondary when activity resumes. Check the existing notification settings separately.

With the Local Beta simulator app built, run these commands for each stage. Add `--interactions` to run the default inbox, group sender card and send-and-archive UI tests against the seeded iPhone app. The capture copies the app to a disposable bundle, seeds its own archive, and removes that copy. Tesseract checks that each requested scene has appeared and checks that Main and Secondary appear side by side at the reference toolbar height, and that the composer is visible below the last message. Inspect the selected segment and its glass capsule beside the filter in both appearances.

```sh
source tools/config.sh
tools/agents/xcode-lock.sh -l sim-phone -l sim-pad -- \
  python3 tools/whatsapp/capture_mobile_panel.py "$SIMULATOR_APP" "$CAPTURE_DIRECTORY" \
    --phone "$BANANA_SIM_PHONE" --pad "$BANANA_SIM_PAD" --accessibility
python3 tools/whatsapp/test_panel_screenshots.py "$CAPTURE_DIRECTORY"
```
