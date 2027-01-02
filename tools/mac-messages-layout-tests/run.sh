#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/test-scratch
work=$(mktemp -d "$PWD/.build/test-scratch/mac-messages.XXXXXX")
trap 'rm -rf "$work"' EXIT
{
    echo 'import SwiftUI'
    sed -n '/^struct MacSheetFooter</,/^}$/p' Banana/Views/SheetChrome.swift
    sed -n '/^struct WhatsAppPrivateReplyContext:/,/^}$/p' Banana/Model/Sync/Adapters/MessagingRelaySync.swift
} > "$work/Chrome.swift"
tools/agents/xcode-lock.sh -l build -- swiftc -parse-as-library -D BANANA_FEATURE_WHATSAPP -D BANANA_UNRELEASED \
    Banana/Model/MailUI/Pure/MailArrangement.swift Banana/Model/MailUI/Pure/MessagesRouting.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppSessionContacts.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppNames.swift \
    Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppRecovery.swift Packages/MessagingSpike/Sources/BananaWhatsApp/WhatsAppInbox.swift Banana/Model/ContactEntity.swift Banana/Views/EntityCard.swift Banana/Model/LinkPolicy.swift Banana/Views/Mail/MacWhatsAppText.swift Banana/Views/Mail/MacWhatsAppAttachment.swift Banana/Views/Mail/MacWhatsAppSticker.swift Banana/Views/Mail/MacMessagesLayout.swift Banana/Views/Mail/MessagesFocusControl.swift Banana/Views/Mail/WhatsAppPendingFooter.swift Banana/Views/Mail/WhatsAppDesignPrimitives.swift Shared/BananaDesign.swift \
    tools/mac-messages-layout-tests/main.swift "$work/Chrome.swift" -o "$work/check"
"$work/check"
