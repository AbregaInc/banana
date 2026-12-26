#if BANANA_FEATURE_VOICE
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct VoiceControls: View {
    @ObservedObject var voice: VoiceSession
    var conversation = false
    var start: () -> Void
    var dismissKeyboard: (() -> Void)? = nil
    var appendToDraft = false
    var recordsOnRestart = true

    var body: some View {
        HStack(spacing: 8) {
            switch voice.phase {
            case .idle:
                mic
                if let dismissKeyboard {
                    Spacer()
                    icon("Dismiss keyboard", "keyboard.chevron.compact.down", "voice.dismiss", action: dismissKeyboard)
                }
            case .preparing:
                progress("Preparing…")
            case .optimizing:
                progress("Optimizing dictation…")
            case .offer(let bytes):
                Button { voice.install(bytes: bytes) } label: {
                    Text("Download dictation · \(size(bytes))")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("voice.download")
                Spacer(minLength: 0)
            case .downloading(let done, let total):
                if done == total {
                    progress("Finishing setup…")
                } else {
                    ProgressView(value: Double(done), total: Double(total))
                        .accessibilityLabel("Downloading dictation")
                    Text("\(size(done)) / \(size(total))").font(.footnote).monospacedDigit()
                }
            case .installed:
                Text("Ready offline")
                Spacer(minLength: 0)
                mic
            case .listening(let seconds):
                Image(systemName: "waveform").foregroundStyle(.red).accessibilityHidden(true)
                if let warning = voice.healthWarning {
                    Text(warning)
                        .lineLimit(1)
                        .accessibilityIdentifier("voice.listening.warning")
                } else if voice.partialTranscript.isEmpty {
                    Text("Listening").accessibilityIdentifier("voice.listening")
                } else {
                    Text(voice.partialTranscript)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .accessibilityIdentifier("voice.listening")
                }
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
                icon(conversation ? "Ask now" : "Insert dictation", "checkmark.circle.fill", "voice.finish",
                     action: voice.finish)
            case .stopping:
                Image(systemName: "waveform").foregroundStyle(.red).accessibilityHidden(true)
                Text("Stopping…").accessibilityIdentifier("voice.stopping")
                Spacer(minLength: 0)
            case .transcribing:
                progress("Transcribing…")
            case .awaitingInsertion(let issue):
                let message = issue == .selection ? "Place cursor" : issue == .rejected ? "Edit refused" : ""
                ViewThatFits {
                    HStack {
                        if !message.isEmpty { Text(message).font(.footnote).fixedSize() }
                        Spacer(minLength: 0)
                        insertButton(appendToDraft ? "Append to Draft" : "Insert at Cursor").fixedSize()
                    }
                    HStack {
                        if !message.isEmpty {
                            Text(message).font(.footnote).lineLimit(1).minimumScaleFactor(0.65).padding(.trailing, 8)
                        }
                        Spacer(minLength: 0)
                        insertButton(appendToDraft ? "Append" : "Insert").layoutPriority(1)
                    }
                }
            case .checkInsertion:
                Text("Check the edit").lineLimit(1).minimumScaleFactor(0.7).accessibilityIdentifier("voice.check_edit")
                Spacer(minLength: 0)
            case .waiting:
                progress("Thinking…")
            case .speaking:
                Text("Speaking").accessibilityIdentifier("voice.speaking")
                Spacer(minLength: 0)
                Button(action: voice.interruptReply) {
                    Text("Interrupt").frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("voice.interrupt")
            case .denied:
                Text("Microphone off")
                Spacer(minLength: 0)
                #if os(iOS)
                Link("Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                #else
                Link("System Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                #endif
            case .failed(let reason):
                let record = recordsOnRestart && voice.lastRecoveryID == nil
                let label = record ? "Record Again" : "Retry"
                ViewThatFits {
                    HStack {
                        Text(reason).font(.footnote).fixedSize().accessibilityIdentifier("voice.failure")
                        Spacer(minLength: 0)
                        Button(action: retry) {
                            Text(label).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.fixedSize()
                    }
                    HStack {
                        Text(reason == VoiceFailure.interrupted.localizedDescription ? "Interrupted" : reason)
                            .font(.footnote).lineLimit(1).minimumScaleFactor(0.65)
                            .accessibilityLabel(reason).accessibilityIdentifier("voice.failure")
                        Spacer(minLength: 0)
                        icon(label, record ? "mic.fill" : "arrow.clockwise", "voice.retry", action: retry)
                    }
                }
            }
            if voice.phase != .idle {
                icon(conversation ? "End conversation" : "Cancel dictation", "xmark", "voice.cancel",
                     action: voice.cancel)
            }
        }
        .buttonStyle(.borderless)
        .lineLimit(2)
        .font(.callout)
    }

    private func insertButton(_ label: String) -> some View {
        Button(action: voice.insertAtCursor) {
            Text(label).lineLimit(1).minimumScaleFactor(0.7)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(appendToDraft ? "Append to Draft" : "Insert at Cursor")
        .accessibilityIdentifier(appendToDraft ? "voice.append_to_draft" : "voice.insert_at_cursor")
    }

    private func retry() {
        if voice.lastRecoveryID != nil {
            voice.retryLastFailure()
        } else {
            start()
        }
    }

    private var mic: some View {
        icon(conversation ? "Talk to Banana" : "Dictate", conversation ? "waveform.circle.fill" : "mic.fill",
             conversation ? "assistant.voice" : "voice.dictate", action: start)
    }

    private func icon(_ label: String, _ symbol: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(symbol == "xmark" ? Color.secondary : Color.accentColor)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func progress(_ title: String) -> some View {
        ProgressView().controlSize(.small)
        Text(title)
        Spacer(minLength: 0)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct DictationSettings: View {
    @StateObject private var voice = VoiceSession()
    @ObservedObject private var vocabulary = VoiceVocabulary.shared
    @ObservedObject private var recovery = DictationRecoveryStore.shared
    @State private var status: DictationModel.Status?
    @State private var failure: String?
    @State private var confirming = false
    @State private var newTerm = ""
    @State private var newShortcutPhrase = ""
    @State private var newShortcutExpansion = ""
    @State private var newAliasObserved = ""
    @State private var newAliasTarget = ""
    #if os(macOS)
    @ObservedObject private var systemDictation = SystemDictationController.shared
    @AppStorage(MacAudioDeviceManager.preferredMicUIDKey) private var preferredMicUID = ""
    @AppStorage(MacAudioDeviceManager.avoidBluetoothMicKey) private var avoidBluetoothMic = true
    @AppStorage(SystemDictationController.duckAudioDefaultsKey) private var duckAudio = true
    @AppStorage("meetingDetectionEnabled") private var meetingDetectionEnabled = true
    @AppStorage("meetingSystemAudioEnabled") private var meetingSystemAudioEnabled = true
    @State private var inputDevices: [AudioInputDeviceInfo] = []
    #endif

    var body: some View {
        Group {
            Section("Offline dictation") {
                if case .ready = status {
                    Button("Remove dictation model", role: .destructive) { confirming = true }
                        .confirmationDialog("Remove offline dictation?", isPresented: $confirming) {
                            Button("Remove", role: .destructive) {
                                Task {
                                    do {
                                        try await DictationModel.shared.remove()
                                        await refresh()
                                    } catch { failure = error.localizedDescription }
                                }
                            }
                        }
                        .disabled(VoiceSession.inUse)
                } else if case .missing(let bytes) = status {
                    if voice.phase == .idle {
                        Button("Download · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))") {
                            voice.install(bytes: bytes)
                        }
                        .accessibilityIdentifier("voice.settings.download")
                    } else {
                        VoiceControls(voice: voice, start: { voice.install(bytes: bytes) }, recordsOnRestart: false)
                    }
                }
                #if os(macOS)
                if MacVoiceCapabilities.supportsSystemWideDictation {
                    Toggle(
                        "System-wide dictation",
                        isOn: Binding(
                            get: { systemDictation.isEnabled },
                            set: { systemDictation.setEnabled($0) }
                        )
                    )
                    if systemDictation.isEnabled {
                        Picker(
                            "Shortcut",
                            selection: Binding(
                                get: { systemDictation.shortcutPreset },
                                set: { systemDictation.updateShortcutPreset($0) }
                            )
                        ) {
                            ForEach(DictationShortcutPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        if !systemDictation.accessibilityGranted {
                            HStack {
                                Text("Accessibility access")
                                Spacer()
                                Button("Open Settings") {
                                    NSWorkspace.shared.open(SystemSettingsLink.accessibility.url)
                                }
                            }
                        }
                    }
                }
                Picker("Microphone", selection: $preferredMicUID) {
                    Text("System default").tag("")
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .id("voice.microphone")
                Toggle("Avoid Bluetooth headset mic", isOn: $avoidBluetoothMic)
                Toggle("Mute audio while dictating", isOn: $duckAudio)
                #if BANANA_MODULE_NOTES
                Toggle("Detect meetings", isOn: $meetingDetectionEnabled)
                    .id("voice.meetings")
                Toggle("Capture meeting audio", isOn: $meetingSystemAudioEnabled)
                #endif
                #endif
                if !recovery.failedDictations.isEmpty {
                    DisclosureGroup("Recoverable dictations (\(recovery.failedDictations.count))") {
                        ForEach(recovery.failedDictations) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    Text("\(Int(item.durationSeconds.rounded()))s")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if recovery.retryGuard.isRetrying(item.id) {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Button("Retry") {
                                    retryRecovered(item.id)
                                }
                                .buttonStyle(.borderless)
                                .disabled(recovery.retryGuard.isRetrying(item.id))
                                Button("Discard \(item.startedAt.formatted(date: .omitted, time: .shortened))", systemImage: "xmark.circle.fill") {
                                    recovery.discard(item.id)
                                }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .buttonStyle(.borderless)
                                .disabled(recovery.retryGuard.isRetrying(item.id))
                            }
                        }
                    }
                }
                if let failure { Text(failure) }
            }
            .task { await refresh() }
            .onChange(of: voice.phase) { _, phase in
                if phase == .installed { Task { await refresh() } }
            }
            .onDisappear { voice.cancel() }

            Section("Personal vocabulary") {
                HStack {
                    TextField("Name or term", text: $newTerm)
                        .onSubmit(addTerm)
                        .accessibilityIdentifier("voice.vocab.input")
                    Button("Add", action: addTerm)
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        .accessibilityIdentifier("voice.vocab.add")
                }
                ForEach(vocabulary.customTerms, id: \.self) { term in
                    HStack {
                        Text(term)
                        Spacer()
                        Button("Remove \(term)", systemImage: "minus.circle.fill") {
                            vocabulary.removeTerm(term)
                        }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("voice.vocab.remove.\(term)")
                    }
                }
                .onDelete { vocabulary.removeTerms(at: $0) }
                if !vocabulary.visibleDerivedEntries.isEmpty {
                    DisclosureGroup("Learned (\(vocabulary.visibleDerivedEntries.count))") {
                        ForEach(Array(vocabulary.visibleDerivedEntries.prefix(40)), id: \.term) { entry in
                            HStack {
                                Text(entry.term)
                                Spacer()
                                Button("Remove \(entry.term)", systemImage: "minus.circle.fill") {
                                    vocabulary.suppressDerivedTerm(entry.term)
                                }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("voice.vocab.suppress.\(entry.term)")
                            }
                        }
                    }
                    .accessibilityIdentifier("voice.vocab.learned")
                }
            }
            .id("voice.vocabulary")

            Section("Spoken shortcuts") {
                TextField("Spoken phrase", text: $newShortcutPhrase)
                TextField("Expansion", text: $newShortcutExpansion)
                    .onSubmit(addShortcut)
                Button("Add shortcut", action: addShortcut)
                    .disabled(!canAddShortcut)
                ForEach(vocabulary.shortcuts) { shortcut in
                    HStack {
                        Text("\(shortcut.phrase) \u{2192} \(shortcut.expansion)")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Remove \(shortcut.phrase)", systemImage: "minus.circle.fill") {
                            vocabulary.removeShortcut(shortcut.phrase)
                        }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                    }
                }
            }
            .id("voice.shortcuts")

            Section("Corrections") {
                TextField("Heard as", text: $newAliasObserved)
                TextField("Replace with", text: $newAliasTarget)
                    .onSubmit(addAlias)
                Button("Add correction", action: addAlias)
                    .disabled(!canAddAlias)
                ForEach(vocabulary.aliases) { alias in
                    HStack {
                        Text("\(alias.observed) \u{2192} \(alias.target)")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Remove \(alias.observed)", systemImage: "minus.circle.fill") {
                            vocabulary.removeAlias(alias.observed)
                        }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                    }
                }
            }
            .id("voice.corrections")
        }
    }

    private func addTerm() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        vocabulary.addTerm(trimmed)
        newTerm = ""
    }

    private var canAddShortcut: Bool {
        VoiceVocabulary.canAddShortcut(phrase: newShortcutPhrase, expansion: newShortcutExpansion)
    }

    private var canAddAlias: Bool {
        VoiceVocabulary.canAddAlias(observed: newAliasObserved, target: newAliasTarget)
    }

    private func addShortcut() {
        guard canAddShortcut else { return }
        vocabulary.addShortcut(phrase: newShortcutPhrase, expansion: newShortcutExpansion)
        newShortcutPhrase = ""
        newShortcutExpansion = ""
    }

    private func addAlias() {
        guard canAddAlias else { return }
        vocabulary.addAlias(observed: newAliasObserved, target: newAliasTarget)
        newAliasObserved = ""
        newAliasTarget = ""
    }

    private func retryRecovered(_ id: UUID) {
        guard recovery.beginRetry(id) else { return }
        failure = nil
        Task {
            defer { recovery.endRetry(id) }
            do {
                let text = try await recovery.transcribe(id)
                #if os(macOS)
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(text, forType: .string) else {
                    throw VoiceFailure.recording
                }
                #else
                UIPasteboard.general.string = text
                #endif
                recovery.discard(id)
                ToastCenter.shared.notify("Copied recovered dictation")
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func refresh() async {
        #if os(macOS)
        inputDevices = MacAudioDeviceManager.inputDevices()
        systemDictation.refreshAccessibilityStatus()
        #endif
        do {
            status = try await DictationModel.shared.status()
            failure = nil
            voice.cancel()
        } catch { failure = error.localizedDescription }
    }
}
#endif
