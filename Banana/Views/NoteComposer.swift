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
    #if os(macOS) && BANANA_FEATURE_VOICE
    @StateObject private var voice = VoiceSession()
    @State private var correctionTracker = InAppDictationCorrectionTracker()
    #endif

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
                        #if os(macOS) && BANANA_FEATURE_VOICE
                        correctionTracker.textDidChange(to: text)
                        #endif
                    }
                    .accessibilityIdentifier("notes.composer")
                #if os(macOS) && BANANA_FEATURE_VOICE
                VoiceControls(voice: voice, start: startDictation)
                #endif
            }
            .padding(DS.Space.l)
            .safeAreaInset(edge: .bottom) {
                if let error = store.storageError {
                    Text(error).font(.callout).foregroundStyle(.red).padding()
                }
            }
            .navigationTitle(isNew ? "New note" : "Edit note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                SheetCancel { close() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .sheetConfirm()
                        .disabled(trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
            #if os(macOS) && BANANA_FEATURE_VOICE
            .onDisappear {
                correctionTracker.cancel()
                voice.cancel()
            }
            #endif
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
        #if os(macOS) && BANANA_FEATURE_VOICE
        correctionTracker.cancel()
        voice.cancel()
        #endif
        Drafts.note = ""
        Drafts.noteFor = ""
        ShellNavigation.shared.state.noteComposer = nil
        dismiss()
    }

    #if os(macOS) && BANANA_FEATURE_VOICE
    private func startDictation() {
        var hints = context?.attendees ?? []
        var parts = [text]
        if let eventTitle = context?.eventTitle { parts.append(eventTitle) }
        if let episodeTitle = context?.episodeTitle { parts.append(episodeTitle) }
        if let podcastTitle = context?.podcastTitle { parts.append(podcastTitle) }
        hints.append(contentsOf: VoiceVocabulary.extractContextHints(from: parts.joined(separator: "\n")))
        voice.start(conversation: false, hints: hints) { spoken in
            let cleaned = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                let updated = trimmed.isEmpty ? cleaned : "\(trimmed) \(cleaned)"
                text = updated
                correctionTracker.recordInsertion(updated)
            }
            return nil
        }
    }
    #endif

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
