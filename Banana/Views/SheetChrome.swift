import SwiftUI

extension View {
    @ViewBuilder func sheetConfirm() -> some View {
        #if os(iOS)
        modifier(SheetConfirmStyle())
        #else
        self
        #endif
    }

    @ViewBuilder func ipadPageSheet() -> some View {
        #if os(iOS)
        presentationSizing(.page)
        #else
        self
        #endif
    }

    func sheetSpansSideBar() -> some View {
        modifier(SheetSpansSideBar())
    }

    func unsavedDraftGuard(
        hasUnsavedChanges: Bool,
        isConfirmingDiscard: Binding<Bool>,
        onDiscard: @escaping () -> Void
    ) -> some View {
        interactiveDismissDisabled(hasUnsavedChanges)
            .confirmationDialog("Discard unsaved edits?", isPresented: isConfirmingDiscard, titleVisibility: .visible) {
                Button("Discard edits", role: .destructive, action: onDiscard)
                    .accessibilityIdentifier("sheet.discardEdits")
                Button("Keep editing", role: .cancel) {}
                    .accessibilityIdentifier("sheet.keepEditing")
            }
    }
}

#if os(iOS)
private struct SheetConfirmStyle: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .buttonStyle(.borderedProminent)
                .tint(DS.Palette.accent)
                .foregroundStyle(Color.white)
        } else {
            content
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
        }
    }
}
#endif

private struct SheetSpansSideBar: ViewModifier {
    @Environment(\.verticalBarShell) private var verticalBar

    func body(content: Content) -> some View {
        content.ignoresSafeArea(.container, edges: verticalBar ? .horizontal : [])
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder func sideBarRole(_ role: SideBarControls.Role) -> some ToolbarContent {
        #if os(iOS)
        switch SideBarControls.place(of: role) {
        case .sideBar: verticalBarPreferred()
        case .topRow: horizontalBarOnly()
        }
        #else
        self
        #endif
    }
}

struct SheetClose: ToolbarContent {
    var identifier = "sheet.close"
    let action: () -> Void

    init(id identifier: String = "sheet.close", _ action: @escaping () -> Void) {
        self.identifier = identifier
        self.action = action
    }

    var body: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close, action: action)
                .accessibilityIdentifier(identifier)
        }
        .sideBarRole(.dismiss)
        #else
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", action: action)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(identifier)
        }
        #endif
    }
}

struct SheetCancel: ToolbarContent {
    var identifier = "sheet.cancel"
    var disabled = false
    let action: () -> Void

    init(id identifier: String = "sheet.cancel", disabled: Bool = false, _ action: @escaping () -> Void) {
        self.identifier = identifier
        self.disabled = disabled
        self.action = action
    }

    var body: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close, action: action)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier(identifier)
                .disabled(disabled)
        }
        .sideBarRole(.dismiss)
        #else
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", action: action)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(identifier)
                .disabled(disabled)
        }
        #endif
    }
}

#if os(macOS)
struct MacSheetHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    init(_ title: String, subtitle: String? = nil) where Trailing == EmptyView {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: DS.Space.s)
                trailing
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 48)
            Divider()
        }
    }
}

struct MacSheetFooter<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    init(@ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.leading = leading()
        self.trailing = trailing()
    }

    init(@ViewBuilder trailing: () -> Trailing) where Leading == EmptyView {
        self.leading = EmptyView()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: DS.Space.s) {
                leading
                Spacer(minLength: DS.Space.m)
                trailing
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.m)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
#endif
