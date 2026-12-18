#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
output=${1:?Supply an output directory for the screenshots}
mkdir -p "$output"
output=$(cd "$output" && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
source=Banana/Views/Mail/MacMessagesView.swift
{
    sed -n '/^import /p' "$source"
    echo 'import Vision'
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
  Banana/Model/MailUI/Pure/MailArrangement.swift Banana/Model/MailUI/Pure/MessagesRouting.swift Banana/Views/Mail/WhatsAppPendingFooter.swift Banana/Views/Mail/WhatsAppUnreadBand.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppSessionContacts.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppNames.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppRecovery.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppInbox.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppModule.swift \
  Packages/MessagingSpike/Sources/LocalMessageDraft/LocalMessageDraft.swift Banana/Model/ContactEntity.swift Banana/Views/EntityCard.swift Banana/Model/LinkPolicy.swift \
  Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppDesktopLauncher.swift \
  Banana/Views/Mail/MacWhatsAppText.swift Banana/Views/Mail/MacWhatsAppSticker.swift "$stage/States.swift" \
  "$stage/Gallery.swift" -o "$stage/render"
magick -size 320x220 gradient:skyblue-darkgreen "$stage/first.jpg"
magick -size 240x320 gradient:coral-midnightblue "$stage/second.jpg"
ffmpeg -loglevel error -f lavfi -i 'color=c=steelblue:s=240x160:d=1' -pix_fmt yuv420p "$stage/clip.mp4"
magick "$stage/first.jpg" -resize 96x96 "$stage/sticker.webp"
ffmpeg -loglevel error -f lavfi -i 'sine=frequency=440:duration=1' "$stage/note.wav"
"$stage/render" "$output" "$stage"
