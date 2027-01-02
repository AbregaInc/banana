#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
output=${1:?Supply an output directory for the screenshots}
mkdir -p "$output"
output=$(cd "$output" && pwd)
mkdir -p .build/test-scratch
stage=$(mktemp -d "$PWD/.build/test-scratch/mac-messages.XXXXXX")
trap 'rm -rf "$stage"' EXIT
source=Banana/Views/Mail/MacMessagesView.swift
{
    sed -n '/^import /p' "$source"
    echo 'import Vision'
    sed -n '1,/^extension View {/p' Banana/Views/Controls.swift | sed '$d'
    echo 'extension View {'
    sed -n '/^    func unsavedDraftGuard(/,/^    }$/p' Banana/Views/SheetChrome.swift
    echo '}'
    sed -n '/^struct MacSheetFooter</,/^}$/p' Banana/Views/SheetChrome.swift
    sed -n '/^struct WhatsAppLinkView:/,/^struct WhatsAppNewPoll:/{ /^struct WhatsAppNewPoll:/!p; }' "$source"
    sed -n '/^struct WhatsAppNewPoll:/,$p' "$source" | sed '/^#endif$/d'
} >"$stage/Gallery.swift"
python3 - "$stage/Gallery.swift" <<'PYTHON'
from pathlib import Path
import sys
path = Path(sys.argv[1])
source = path.read_text()
start = source.index("struct WhatsAppConversationView:")
index = source.index("    var body: some View {", start)
source = source[:index] + source[index:].replace("    var body: some View {", """    var gallerySheet: String?
    @ViewBuilder var body: some View {
        if let name = gallerySheet, let selection = ComposeSheet(rawValue: name) { sheetContent(selection) }
        else { conversation }
    }

    private var conversation: some View {""", 1)
path.write_text(source + Path("tools/mac-messages-layout-tests/Gallery.swift").read_text())
PYTHON
cat Banana/Views/Mail/MacMessagesLayout.swift Banana/Views/Mail/MacWhatsAppAttachment.swift tools/mac-messages-layout-tests/GalleryStates.swift >"$stage/States.swift"
tools/agents/xcode-lock.sh -l build -- swiftc -parse-as-library -D BANANA_FEATURE_WHATSAPP -D BANANA_UNRELEASED \
  Shared/BananaDesign.swift Banana/Model/MailUI/Pure/MailArrangement.swift Banana/Model/MailUI/Pure/MessagesRouting.swift Banana/Model/WhatsAppThreadLoadState.swift Banana/Views/Mail/WhatsAppDesignPrimitives.swift Banana/Views/Mail/WhatsAppChatInspector.swift Banana/Model/MailUI/Pure/WhatsAppNewMessageModel.swift Banana/Views/Mail/WhatsAppPendingFooter.swift Banana/Views/Mail/WhatsAppUnreadBand.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppSessionContacts.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppNames.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppRecovery.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppInbox.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppModule.swift \
  Packages/MessagingSpike/Sources/LocalMessageDraft/LocalMessageDraft.swift Banana/Model/ContactEntity.swift Banana/Views/EntityCard.swift Banana/Model/LinkPolicy.swift \
  Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppDesktopLauncher.swift \
  Banana/Views/Mail/MacWhatsAppText.swift Banana/Views/Mail/MacWhatsAppSticker.swift "$stage/States.swift" \
  "$stage/Gallery.swift" -o "$stage/render"
magick -size 320x220 gradient:skyblue-darkgreen "$stage/first.jpg"
magick -size 240x320 gradient:coral-midnightblue "$stage/second.jpg"
ffmpeg -loglevel error -f lavfi -i 'color=c=steelblue:s=240x160:d=1' -pix_fmt yuv420p "$stage/clip.mp4"
magick -size 100x100 xc:none -fill '#F6BE44' -draw 'circle 50,50 50,9' \
  -fill '#382A19' -draw 'circle 35,41 35,36 circle 65,41 65,36' \
  -fill none -stroke '#382A19' -strokewidth 4 -draw 'arc 33,47 67,71 0,180' "$stage/sticker.webp"
ffmpeg -loglevel error -f lavfi -i 'sine=frequency=440:duration=1' "$stage/note.wav"
"$stage/render" "$output" "$stage"
