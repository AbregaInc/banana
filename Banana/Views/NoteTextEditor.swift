#if BANANA_MODULE_NOTES
import SwiftUI

struct NoteTextEditor: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    private let placeholder: LocalizedStringKey = "Note"
    var body: some View {
        TextEditor(text: $text)
            .focused(focused)
            .font(.body)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(DS.Palette.quietText)
                        .padding(.top, 8)
                        #if os(iOS)
                        .padding(.leading, 8)
                        #else
                        .padding(.leading, 5)
                        #endif
                        .allowsHitTesting(false)
                }
            }
    }
}
#endif
