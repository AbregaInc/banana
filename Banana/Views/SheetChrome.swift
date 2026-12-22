import SwiftUI

extension View {
    @ViewBuilder func sheetConfirm() -> some View {
        #if os(iOS)
        buttonStyle(.glassProminent)
        #else
        self
        #endif
    }

    func sheetSpansSideBar() -> some View {
        modifier(SheetSpansSideBar())
    }

    func discardUnsavedChangesDialog(
        isPresented: Binding<Bool>,
        onDiscard: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            "Discard unsaved changes?",
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive, action: onDiscard)
            Button("Keep editing", role: .cancel) {}
        }
    }
}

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
                .accessibilityIdentifier(identifier)
                .disabled(disabled)
        }
        #endif
    }
}
