# WhatsApp coverage in Banana Local Beta

This is a source audit of the direct-edition Mac UI. A connector command, a decoded string, and an interactive Banana control are three different levels of support.

| Area | Available in Banana | Missing from the Mac UI |
| --- | --- | --- |
| Polls | Incoming question, ordered options, counts, select, change and retract a ballot. Attributed updates modify the poll. | Create a poll, add an option, inspect individual voters, jump from a historical update to a poll on another page. |
| Photos and identity | Incoming images, grouped albums, stickers, participant portraits, person cards and resolved mentions. | Group conversation photos, opening a full-size profile photo, a full-screen album viewer and authoring a structured mention. |
| Voice, video and files | Connector metadata can produce a caption, filename or type label. | Play voice notes, audio, video or video notes, open documents, attach files or record media to send. |
| Replies and message actions | Send text, display inbound quotes, send and remove reactions. | Compose a quote anchored to a particular message, forward, edit or delete a sent message, inspect reaction authors. |
| Shared entities | Person cards for recognized senders and mentions. | Import or inspect shared vCards, open a location on a map, follow a live location, act on a group invitation. |
| Interactive messages | Fallback content where supplied by the connector. | Pick from business buttons or lists, respond to a WhatsApp event, inspect payment requests or product cards. |
| Conversation state | Inbox previews, unread indication, drafts and partial group notices. | Per-message delivery/read receipts, typing and recording indicators, call actions, pinned-message navigation and disappearing-message setting controls. |
| History and restrictions | Recovery notices, revoked-message text and a phone-only view-once notice. | An old vote whose target and type were both discarded cannot be reliably distinguished from a literal text message. Missing decryption keys and privacy-hidden photos also limit what can be shown. |

## Evidence and regression practice

For each new or changed message family, trace a real protocol payload or a sanitized fixture from connector event through persisted history, conversation preview, chat row and available actions. Include live and historical delivery, duplicates, replacements, retractions, missing parents, inaccessible content and same-name participants where relevant. Preserve ordinary text that resembles a connector fallback. For writes, check account, chat, target, acknowledged selection and ambiguous failure. Use a fixture recipient or a fake sync owner for outbound verification.

Inspect light and dark offscreen renders at narrow and normal widths. For permission- or session-dependent content, exercise the transition from unavailable to available while the same row remains visible. Record separately whether persistence, rendering, connector routing and a real network operation were verified. Update this table when support changes.

The mautrix converter separates poll creation, response and target identity, as well as the media and interactive families audited above. Its avatar implementation distinguishes a hidden photo from a fetch failure. [Message conversion](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/msgconv/from-whatsapp.go) · [Polls](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/msgconv/wa-poll.go) · [Avatars](https://github.com/mautrix/whatsapp/blob/b966ff0b805ffdcfb9bbc3fcdea31cecc382207e/pkg/connector/userinfo.go)

whatsapp-web.js keeps the parent message key when a poll is missing and represents deselection with an empty selection. wacli stores the latest ballot per voter and provides the encrypted vote operation used by Banana. [WhatsApp Web vote model](https://github.com/pedroslopez/whatsapp-web.js/blob/38eb45b2759450cc6fccb6a7a3f2cbc3bdb87db2/src/structures/PollVote.js) · [wacli poll commands](https://github.com/openclaw/wacli/blob/v0.27.0/cmd/wacli/poll_cmd.go)

Run the messaging package tests and the offscreen Mac messages layout tests for data and presentation changes. For poll transport, run `python3 tools/whatsapp/test_poll_transport.py "<local beta app>/Contents/Helpers/wacli"`. It uses a temporary store and a fake sync owner.
