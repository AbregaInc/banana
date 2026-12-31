#if BANANA_MODULE_NOTES
import SwiftUI

struct NoteComposer: View {
    let target: String

    @ObservedObject private var store = VoiceNoteStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var initialText: String
    @State private var confirmingDiscard = false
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
        let initial = draft ?? existing?.transcript ?? ""
        _text = State(initialValue: initial)
        _initialText = State(initialValue: existing?.transcript ?? "")
        _context = State(initialValue: target == Self.new ? VoiceNoteStore.shared.currentPodcastContext() : nil)
    }

    private var hasUnsavedChanges: Bool {
        trimmed != initialText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func requestClose() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            close()
        }
    }

    private var isNew: Bool { target == Self.new }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader(isNew ? "New Note" : "Edit Note")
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
                    .padding(.horizontal, DS.Space.xl)
                    .accessibilityHint("Keeps the episode and the moment with the note")
                }
                NoteTextEditor(text: $text, focused: $focused)
                    .padding(.horizontal, DS.Space.xl - 5)
                    .onChange(of: text) {
                        Drafts.note = text
                        Drafts.noteFor = target
                        #if BANANA_FEATURE_VOICE
                        correctionTracker.textDidChange(to: text)
                        #endif
                    }
                    .accessibilityIdentifier("notes.composer")
                #if BANANA_FEATURE_VOICE
                if voice.phase != .idle {
                    VoiceControls(voice: voice, start: startDictation, appendToDraft: true)
                        .padding(.horizontal, DS.Space.xl)
                }
                #endif
                if let error = store.storageError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(.horizontal, DS.Space.xl)
                }
            }
            .padding(.vertical, DS.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            MacSheetFooter {
                #if BANANA_FEATURE_VOICE
                if voice.phase == .idle {
                    Button(action: startDictation) {
                        Label("Dictate", systemImage: "mic.fill")
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("voice.mic")
                }
                #endif
            } trailing: {
                Button("Cancel") { requestClose() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("sheet.cancel")
                Button("Save") { save() }
                    .buttonStyle(.primary)
                    .disabled(trimmed.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 460, idealWidth: 500, maxWidth: .infinity, minHeight: 320, idealHeight: 380, maxHeight: .infinity)
        .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { close() }
        .onAppear { focused = true }
        #if BANANA_FEATURE_VOICE
        .onChange(of: target) {
            correctionTracker.cancel()
            voice.cancel()
        }
        .onDisappear {
            correctionTracker.cancel()
            voice.cancel()
        }
        #endif
        #else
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
                SheetCancel { close() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .sheetConfirm()
                        .disabled(trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .ipadPageSheet()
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
        correctionTracker.cancel()
        var hints = context?.attendees ?? []
        var parts = [text]
        if let eventTitle = context?.eventTitle { parts.append(eventTitle) }
        if let episodeTitle = context?.episodeTitle { parts.append(episodeTitle) }
        if let podcastTitle = context?.podcastTitle { parts.append(podcastTitle) }
        hints.append(contentsOf: VoiceVocabulary.extractContextHints(from: parts.joined(separator: "\n")))
        voice.startAppending(hints: hints, read: { text }, write: { text = $0 }) { updated in
            correctionTracker.recordInsertion(updated)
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
