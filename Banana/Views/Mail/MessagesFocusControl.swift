#if !BANANA_PUBLIC && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

enum MessagesFocusBackground {
    case tint
    case barPlatter
    case glass
}

struct MessagesFocusControl<Settings: View>: View {
    let enabled: Bool
    let modified: Bool
    var background: MessagesFocusBackground = .tint
    let toggle: () -> Void
    @ViewBuilder let settings: () -> Settings
    #if DEBUG
    @State private var configuring = ProcessInfo.processInfo.arguments.contains("--messages-focus-settings")
    #else
    @State private var configuring = false
    #endif

    #if os(macOS)
    private let target: CGFloat = 28
    #else
    private let target: CGFloat = 44
    #endif

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Image(systemName: enabled ? "checkmark" : "line.3.horizontal.decrease")
                        .font(.caption.weight(.bold))
                    VStack(spacing: 0) {
                        Text("Focus").font(.subheadline.weight(.semibold))
                        if modified { Text("Modified").font(.caption2) }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 9)
                .frame(minHeight: target)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Focus")
            .accessibilityValue(modified ? "On, modified" : enabled ? "On" : "Off")
            .accessibilityAddTraits(enabled ? .isSelected : [])
            .accessibilityIdentifier("messages.inbox.filter.toggle")
            .help(enabled ? "Turn off Focus" : "Turn on Focus")

            Rectangle().fill(.primary.opacity(0.22)).frame(width: 1, height: 16)

            Button { configuring = true } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Configure Focus")
            .accessibilityIdentifier("messages.inbox.filter.config")
            .help("Configure Focus")
        }
        .fixedSize()
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.accentColor : Color.primary)
        .modifier(MessagesFocusBackdrop(background: background, enabled: enabled, inset: modified || target < 44 ? 0 : 5))
        .popover(isPresented: $configuring) { settings() }
    }
}

private struct MessagesFocusBackdrop: ViewModifier {
    let background: MessagesFocusBackground
    let enabled: Bool
    let inset: CGFloat

    func body(content: Content) -> some View {
        switch background {
        case .tint:
            content.background {
                Capsule().fill(enabled ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    .padding(.vertical, inset)
            }
        case .barPlatter:
            content
        case .glass:
            content.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}
#endif
