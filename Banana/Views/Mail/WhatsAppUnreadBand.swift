#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct WhatsAppUnreadBand: View {
    let band: WhatsAppInbox.UnreadBand

    var body: some View {
        Text(band.label)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: Rectangle())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(WhatsAppInbox.UnreadBand.identifier)
    }
}
#endif
