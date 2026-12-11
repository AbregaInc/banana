#if os(macOS)
import SwiftUI

struct MacSharedToolbar: ViewModifier {
    let section: AppSection
    let railShown: Bool
    let panel: WorkspacePanel?
    let togglePanel: (WorkspacePanel) -> Void
    @State private var layout = Layout.standard

    private enum Layout: Equatable {
        case narrow, standard, wide

        init(width: CGFloat) {
            if width < 715 { self = .narrow }
            else if width < 825 { self = .standard }
            else { self = .wide }
        }

        var leading: CGFloat { self == .narrow ? 228 : 294 }
        var search: CGFloat {
            switch self {
            case .narrow: 136
            case .standard: 176
            case .wide: 272
            }
        }
        var trailing: CGFloat { self == .narrow ? 152 : self == .standard ? 176 : 206 }
    }

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(MacToolbarSlotsKey.self) { slots in
                Color.clear
                    .frame(width: 0, height: 0)
                    .toolbar {
                        ToolbarItem(placement: .navigation) { ShellRailToggle() }
                        ToolbarItem(placement: .navigation) {
                            leading(slots.leading)
                                .frame(width: layout.leading, height: 36, alignment: .leading)
                                .environment(\.wideShell, true)
                        }
                        .sharedBackgroundVisibility(.hidden)
                        ToolbarItem(placement: .principal) {
                            ShellWideField(search: .shared)
                                .frame(width: layout.search)
                        }
                        .sharedBackgroundVisibility(.hidden)
                        ToolbarItem(placement: .primaryAction) {
                            HStack(spacing: DS.Space.s) {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: DS.Space.s) {
                                        slots.status
                                        slots.actions
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    HStack(spacing: DS.Space.s) { slots.actions }
                                }
                                .labelStyle(.iconOnly)
                                .frame(maxWidth: .infinity, alignment: .trailing)

                                if section == .plan {
                                    panelButton(.details, label: "Details", symbol: panel == .details ? "info.circle.fill" : "info.circle")
                                }
                                #if BANANA_AI
                                MacToolbarChatButton(isOpen: panel == .chat) { togglePanel(.chat) }
                                #endif
                            }
                            .frame(width: layout.trailing, height: 36, alignment: .trailing)
                            .environment(\.wideShell, true)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
            }
            .toolbar(removing: .title)
            .toolbarBackground(.background, for: .windowToolbar)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .onGeometryChange(for: Layout.self) { geometry in
                Layout(width: geometry.size.width - (railShown ? 0 : 78))
            } action: { layout = $0 }
    }

    private func panelButton(_ kind: WorkspacePanel, label: String, symbol: String) -> some View {
        Button { togglePanel(kind) } label: {
            Image(systemName: symbol)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(panel == kind ? "Hide \(label)" : "Show \(label)")
        .accessibilityLabel(panel == kind ? "Hide \(label.lowercased())" : "Show \(label.lowercased())")
        .accessibilityIdentifier(kind == .details ? "shell.details" : "shell.ai")
    }

    @ViewBuilder private func leading(_ page: AnyView?) -> some View {
        if let page {
            page
        } else {
            PageTitleText(title: section.sidebarHome.title)
        }
    }
}

private struct MacToolbarChatButton: View {
    let isOpen: Bool
    let action: () -> Void
    @ObservedObject private var field = ShellSearch.shared.fieldMode

    private var placement: BananaControlPlacement {
        if isOpen { return .top }
        return field.mode == .idle ? .topTrailing : .trailing
    }

    var body: some View {
        let shape = BananaIconTile.shape(for: 36)
        Button(action: action) {
            BananaAIIcon(placement: placement, size: 26)
                .frame(width: 36, height: 36)
                .contentShape(shape)
        }
        .buttonStyle(.borderless)
        .glassEffect(.regular.interactive(), in: shape)
        .overlay {
            if isOpen {
                shape.strokeBorder(DS.Palette.accent.opacity(0.6), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .help(isOpen ? "Hide Chat" : "Show Chat")
        .accessibilityLabel(isOpen ? "Hide chat" : "Show chat")
        .accessibilityIdentifier("shell.ai")
    }
}

private struct MacToolbarSlotsKey: PreferenceKey {
    struct Value {
        var leading: AnyView?
        var status: AnyView?
        var actions: AnyView?
    }

    static let defaultValue = Value()

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        if let leading = next.leading { value.leading = leading }
        if let status = next.status { value.status = status }
        if let actions = next.actions { value.actions = actions }
    }
}

extension View {
    func macToolbarLeading<Controls: View>(@ViewBuilder _ controls: () -> Controls) -> some View {
        let view = AnyView(controls())
        return transformPreference(MacToolbarSlotsKey.self) { $0.leading = view }
    }

    func macToolbarActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        let view = AnyView(actions())
        return transformPreference(MacToolbarSlotsKey.self) { $0.actions = view }
    }

    func macToolbarStatus<Status: View>(@ViewBuilder _ status: () -> Status) -> some View {
        let view = AnyView(status())
        return transformPreference(MacToolbarSlotsKey.self) { $0.status = view }
    }
}
#endif
