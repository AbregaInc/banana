#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tools/agents/xcode-lock.sh -l build -- swiftc -parse-as-library -D BANANA_FEATURE_WHATSAPP -D BANANA_UNRELEASED \
    Banana/Model/MailUI/Pure/MailArrangement.swift Banana/Model/MailUI/Pure/MessagesRouting.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppSessionContacts.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppNames.swift \
    Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppRecovery.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppInbox.swift Banana/Model/ContactEntity.swift Banana/Views/EntityCard.swift Banana/Model/LinkPolicy.swift Banana/Views/Mail/MacWhatsAppText.swift Banana/Views/Mail/MacWhatsAppAttachment.swift Banana/Views/Mail/MacWhatsAppSticker.swift Banana/Views/Mail/MacMessagesLayout.swift Banana/Views/Mail/MessagesFocusControl.swift Banana/Views/Mail/WhatsAppPendingFooter.swift \
    tools/mac-messages-layout-tests/main.swift -o "$work/check"
"$work/check"
