# Direct Mac messaging spike

Standalone Swift package with two independently importable connectors and a command-line host. BananaIMessage embeds Beeper's platform-imessage 0.26.5. BananaWhatsApp runs a caller-supplied wacli 0.27.0 executable backed by whatsmeow. The local BananaMacDirect and BananaMacLocalBeta Debug builds carry the WhatsApp account feature. BananaMacLocalBeta uses the Beta account container and installs as Banana Local Beta. iMessage is available in the standalone spike. Beta, stable, TestFlight and App Store distributions exclude both connectors. The local build uses Go to compile pinned, checksum-verified wacli source with Banana’s history classification patch, then signs the helper to inherit the app sandbox. The package requires macOS 15 or later. Drafting requires an available Apple on-device Foundation Model on macOS 26 or later.

From the repository root:

```sh
tools/agents/xcode-lock.sh swift test --package-path Packages/MessagingSpike -j 4
tools/agents/xcode-lock.sh swift build --package-path Packages/MessagingSpike -j 4
spike=Packages/MessagingSpike/.build/debug/messaging-spike
"$spike" --help
```

## iMessage

Use a test Mac account signed into Messages. The host process needs Messages data access and, for sending, Messages automation and Accessibility access. Beeper documents Full Disk Access on macOS 27. Its controller can open and move a Messages window. Run the live path only on a Mac available for that interaction.

```sh
"$spike" imessage chats
"$spike" imessage watch
```

Copy a thread ID from the chat response. In another terminal, set `thread` to that exact ID. History returns the most recent page. Watch emits JSON event batches. Draft uses recent text from the selected conversation. Send takes the reviewed text from standard input, checks that the thread resolves to the same ID, and returns the provider result.

```sh
"$spike" imessage history "$thread"
"$spike" imessage draft "$thread" > draft.txt
"$spike" imessage send "$thread" < draft.txt
```

## WhatsApp

Set `WACLI` to the absolute executable path from the [wacli 0.27.0 release](https://github.com/openclaw/wacli/releases/tag/v0.27.0). Pair displays a QR code for WhatsApp's Linked Devices screen. Watch maintains the local archive while other commands read it. The module uses a separate store under Application Support/Banana Messaging Spike. Set `BANANA_MESSAGING_SPIKE_DIR` to select an isolated state directory. Pair and watch use the same store as history and send.

```sh
"$spike" whatsapp pair
"$spike" whatsapp watch
```

In another terminal, list chats and set `thread` to the chosen chat's JID.

```sh
"$spike" whatsapp chats
"$spike" whatsapp history "$thread"
"$spike" whatsapp draft "$thread" > draft.txt
"$spike" whatsapp send "$thread" < draft.txt
```

Use `whatsapp checkpoint` before an incoming test message and `whatsapp changes "$checkpoint"` after it arrives. The response includes the affected chat and message IDs. Advance to the returned checkpoint after processing the page. Review or edit draft.txt before sending. The host has no automatic send or retry. On an ambiguous send error, inspect the original chat before retrying. A successful send response is distinct from a recipient delivery receipt.

## Scope and review findings

The spike demonstrates local connector operations and text drafting. In a direct development build, open Messages and choose Add account → WhatsApp from the account menu, or choose Add WhatsApp account in Settings → Accounts & calendars. Scan the code from Linked Devices on the phone. All accounts mixes email and WhatsApp, while All Mail shows email from every account and WhatsApp shows chats. Drafts survive reopening a conversation. If a send result is uncertain, inspect the conversation before retrying. Recipient-side delivery remains a live acceptance test. The live acceptance case needs a consenting peer and two groups with overlapping membership. Verify the recipient sees one reply in the selected group and that denying permissions preserves the draft.

The pinned Beeper implementation attempts to create indexes in the user's Messages database when opening its connection pool. It also contains a private SPI target and a SkyLight window-management bridge. A successful direct-edition test would not establish App Store eligibility for that binary. Review this dependency before linking it into a distributed target. Personal WhatsApp uses an unofficial client protocol and requires a separate service-terms review.

## Repairing earlier WhatsApp history on a Mac

Run the local history repair against the linked account store and the installed Local Beta helper. It checks the WhatsApp Desktop account, chat and message ID. The default run reports counts. Adding `--apply` writes a rebuildable classification index in the linked account store. Desktop message bodies and media stay in WhatsApp Desktop. Banana checks the current source record when reading an eligible text or photo.

```sh
python3 tools/whatsapp/repair-history.py --store "$account_store" --helper "$local_beta_helper"
python3 tools/whatsapp/repair-history.py --store "$account_store" --helper "$local_beta_helper" --apply
```

For gaps inside existing history, add `--request-history` to ask the linked phone for the messages preceding each gap. Run while the local connector is idle. The command reports how many windows failed and how many entries still lack an identified payload. Repeating it skips entries already classified.
