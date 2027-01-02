#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct WhatsAppUnreadBand: View {
    let band: WhatsAppInbox.UnreadBand
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Rectangle()
                .fill(WhatsAppTheme.unreadPillInk(colorScheme).opacity(0.22))
                .frame(height: 0.5)
            Text(band.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WhatsAppTheme.unreadPillInk(colorScheme))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(WhatsAppTheme.unreadPillFill(colorScheme), in: Capsule())
                .fixedSize()
            Rectangle()
                .fill(WhatsAppTheme.unreadPillInk(colorScheme).opacity(0.22))
                .frame(height: 0.5)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(band.label)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(WhatsAppInbox.UnreadBand.identifier)
    }
}
#endif
