import SwiftUI

struct DesktopLinkStatusGlyph: View {
    let indicator: AssistantDesktopIndicator
    var font: Font = .body

    var body: some View {
        switch indicator.status {
        case .hidden:
            EmptyView()
        case .connectedToMac:
            Image(systemName: indicator.symbolName)
                .font(font)
                .foregroundStyle(.primary)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(DS.Palette.success)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: .black.opacity(0.18), radius: 0.75, y: 0.25)
                        .offset(x: 2, y: 1)
                }
        case .onDeviceMacReady:
            Image(systemName: indicator.symbolName)
                .font(font)
                .foregroundStyle(.secondary)
        case .checkingMac:
            Image(systemName: indicator.symbolName)
                .font(font)
                .foregroundStyle(.secondary.opacity(0.6))
        case .macUnavailable:
            Image(systemName: indicator.symbolName)
                .font(font)
                .symbolRenderingMode(.palette)
                .foregroundStyle(DS.Palette.warning, .secondary)
        }
    }
}

struct ShellDesktopLinkIndicator: View {
    var font: Font = .subheadline
    var trailingPadding: CGFloat = 0
    var triggersProbe = false
    var accessibilityHidden = false

    #if os(iOS) && BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    @ObservedObject private var link = DesktopAssistantLink.shared

    private var indicator: AssistantDesktopIndicator {
        AssistantDesktopIndicator.resolve(
            isPaired: link.isPaired,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: link.lastConnectedModel != nil,
            isChecking: link.isProbingAvailability || !link.hasProbedAvailability,
            deviceName: DeviceRole.current.name,
            hostName: link.targetHost?.name,
            modelName: link.lastConnectedModel?.name,
            routeLabel: link.lastConnectedRoute?.rawValue
        )
    }

    var body: some View {
        if indicator.status != .hidden {
            DesktopLinkStatusGlyph(indicator: indicator, font: font)
                .padding(.trailing, trailingPadding)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(indicator.accessibilityLabel)
                .accessibilityValue(indicator.accessibilityValue)
                .accessibilityIdentifier("shell.desktopLink.status")
                .accessibilityHidden(accessibilityHidden)
                .task(id: triggersProbe ? link.targetHost?.id : nil) {
                    guard triggersProbe, link.isPaired else { return }
                    await link.probeAvailabilityIfNeeded()
                }
        }
    }
    #else
    var body: some View {
        EmptyView()
    }
    #endif
}
