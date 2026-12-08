import SwiftUI

extension View {
    @ViewBuilder func sheetConfirm() -> some View {
        #if os(iOS)
        buttonStyle(.glassProminent)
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
        #else
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", action: action)
                .accessibilityIdentifier(identifier)
        }
        #endif
    }
}
