#if BANANA_MODULE_NOTES
import SwiftUI

struct NoteComposer: View {
    let target: String

    @ObservedObject private var store = VoiceNoteStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var context: VoiceNote.Context?
    @State private var attachContext = true
    @FocusState private var focused: Bool

    static let new = "new"

    init(target: String) {
        self.target = target
        let existing = UUID(uuidString: target).flatMap { id in
            VoiceNoteStore.shared.note(id)
        }
        let draft = Drafts.noteFor == target && !Drafts.note.isEmpty ? Drafts.note : nil
        _text = State(initialValue: draft ?? existing?.transcript ?? "")
        _context = State(initialValue: target == Self.new ? VoiceNoteStore.shared.currentPodcastContext() : nil)
    }

    private var isNew: Bool { target == Self.new }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                if let context {
                    Toggle(isOn: $attachContext) {
                        HStack(spacing: DS.Space.s) {
                            IconTile(systemImage: "headphones", tint: DS.Palette.Feature.podcasts)
                            Text(Self.contextLine(context))
                                .font(.subheadline)
                                .lineLimit(2)
                        }
                    }
                    .formControls()
                    .accessibilityHint("Keeps the episode and the moment with the note")
                }
                NoteTextEditor(text: $text, focused: $focused)
                    .onChange(of: text) {
                        Drafts.note = text
                        Drafts.noteFor = target
                    }
                    .accessibilityIdentifier("notes.composer")
            }
            .padding(DS.Space.l)
            .safeAreaInset(edge: .bottom) {
                if let error = store.storageError {
                    Text(error).font(.callout).foregroundStyle(.red).padding()
                }
            }
            .navigationTitle(isNew ? "New note" : "Edit note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .sheetConfirm()
                        .disabled(trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 320, idealHeight: 420)
        #endif
    }

    private func save() {
        if isNew {
            guard store.addWrittenNote(text, context: attachContext ? context : nil) != nil else { return }
        } else if let id = UUID(uuidString: target) {
            guard store.updateText(id, to: text) else { return }
        }
        close()
    }

    private func close() {
        Drafts.note = ""
        Drafts.noteFor = ""
        ShellNavigation.shared.state.noteComposer = nil
        dismiss()
    }

    static func contextLine(_ context: VoiceNote.Context) -> String {
        let title = context.episodeTitle ?? context.podcastTitle ?? "This episode"
        guard let timestamp = context.timestamp else { return title }
        return "\(title) at \(VoiceNote.Context.clock(timestamp))"
    }
}

struct NoteComposerTarget: Identifiable {
    let id: String
}
#endif
