#if BANANA_FEATURE_VOICE
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct VoiceActionButton: View {
    let title: String
    let symbol: String
    let identifier: String
    var confirmation = false
    var showsTitle = false
    var target = DS.Row.controlTarget
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if showsTitle {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            Text(title).font(.callout.weight(.medium)).fixedSize()
                            glyph
                        }
                        glyph
                    }
                } else {
                    glyph
                }
            }
            .foregroundStyle(confirmation ? DS.Palette.accent : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(title)
    }

    private var glyph: some View {
        Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .dynamicTypeSize(...DS.Typeface.gridLargest)
            .frame(width: target, height: target)
    }
}

struct VoiceListeningBar: View {
    let seconds: Int
    let transcript: String
    let warning: String?
    var prompt = "Listening"
    var cancelTitle = "Cancel dictation"
    var finishTitle = "Insert dictation"
    let cancel: () -> Void
    let finish: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            VoiceActionButton(title: cancelTitle, symbol: "xmark", identifier: "voice.cancel", action: cancel)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "waveform").foregroundStyle(.red).accessibilityHidden(true)
            }
            status
            if !typeSize.isAccessibilitySize, warning == nil {
                Text(elapsed).monospacedDigit().foregroundStyle(DS.Palette.quietText).fixedSize().accessibilityHidden(true)
            }
            VoiceActionButton(title: finishTitle, symbol: "checkmark.circle.fill", identifier: "voice.finish",
                              confirmation: true, action: finish)
        }
        .font(.callout)
    }

    private var elapsed: String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    private var status: some View {
        Text(warning ?? (transcript.isEmpty ? prompt : transcript))
            .lineLimit(1)
            .truncationMode(warning == nil && !transcript.isEmpty ? .head : .tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .privacySensitive(warning == nil && !transcript.isEmpty)
            .accessibilityLabel(warning ?? (transcript.isEmpty ? prompt : "\(prompt), \(transcript)"))
            .accessibilityValue(elapsed)
            .accessibilityIdentifier(warning == nil ? "voice.listening" : "voice.listening.warning")
    }
}

struct VoiceControls: View {
    @ObservedObject var voice: VoiceSession
    var conversation = false
    var start: () -> Void
    var dismissKeyboard: (() -> Void)? = nil
    var appendToDraft = false
    var recordsOnRestart = true

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if case .listening(let seconds) = voice.phase {
                VoiceListeningBar(seconds: seconds, transcript: voice.partialTranscript, warning: voice.healthWarning,
                                  cancelTitle: cancelTitle, finishTitle: conversation ? "Ask now" : "Insert dictation",
                                  cancel: voice.cancel, finish: voice.finish)
            } else if voice.phase == .idle {
                if let dismissKeyboard {
                    VoiceActionButton(title: "Dismiss keyboard", symbol: "keyboard.chevron.compact.down",
                                      identifier: "voice.dismiss", action: dismissKeyboard)
                }
                Spacer(minLength: 0)
                mic
            } else {
                VoiceActionButton(title: cancelTitle, symbol: "xmark", identifier: "voice.cancel", action: voice.cancel)
                activity
            }
        }
        .frame(minHeight: DS.Row.controlTarget)
        #if os(macOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.borderless)
        #endif
        .lineLimit(1)
        .font(.callout)
    }

    private var cancelTitle: String {
        switch voice.phase {
        case .installed, .denied, .failed, .offer, .checkInsertion: return "Dismiss"
        case .downloading: return "Cancel download"
        case .optimizing: return "Cancel setup"
        default: return conversation ? "End conversation" : "Cancel dictation"
        }
    }

    @ViewBuilder private var activity: some View {
        switch voice.phase {
        case .idle, .listening:
            EmptyView()
        case .preparing:
            progress("Preparing…")
        case .optimizing:
            progress("Optimizing…")
        case .offer(let bytes):
            let action = conversation ? "Download and talk" : "Download and dictate"
            Spacer(minLength: 0)
            Button { voice.install(bytes: bytes) } label: {
                ViewThatFits {
                    Text("\(action) · \(size(bytes))").fixedSize()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(action)
                        Text(size(bytes)).font(.caption)
                    }
                    .fixedSize()
                    HStack(spacing: DS.Space.xs) {
                        Image(systemName: "arrow.down.circle").dynamicTypeSize(...DS.Typeface.gridLargest)
                        Text(size(bytes))
                        Image(systemName: conversation ? "waveform" : "mic.fill").dynamicTypeSize(...DS.Typeface.gridLargest)
                    }
                }
                .frame(minHeight: DS.Row.controlTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(action), \(size(bytes))")
            .accessibilityHint("Recording begins after setup if you allow microphone access")
            .accessibilityIdentifier("voice.download")
        case .downloading(let done, let total):
            if done >= total {
                progress("Finishing setup…")
            } else {
                ProgressView(value: Double(done), total: Double(max(1, total)))
                    .accessibilityLabel("Downloading dictation")
                ViewThatFits(in: .horizontal) {
                    Text("\(size(done)) / \(size(total))").fixedSize()
                    Text(Double(done) / Double(max(1, total)), format: .percent.precision(.fractionLength(0)))
                }
                .font(.footnote).monospacedDigit()
            }
        case .installed:
            Text("Ready offline")
            Spacer(minLength: 0)
            if recordsOnRestart { mic }
        case .stopping:
            Text("Stopping…").accessibilityIdentifier("voice.stopping")
            Spacer(minLength: 0)
        case .transcribing:
            progress("Transcribing…")
        case .awaitingInsertion(let issue):
            let message = issue == .selection ? "Selection changed" : issue == .rejected ? "Edit refused" : ""
            if !message.isEmpty { Text(message).font(.footnote) }
            Spacer(minLength: 0)
            insertButton.layoutPriority(1)
        case .checkInsertion:
            Text("Check the edit").accessibilityIdentifier("voice.check_edit")
            Spacer(minLength: 0)
        case .waiting:
            progress("Thinking…")
        case .speaking:
            Text("Speaking").accessibilityIdentifier("voice.speaking")
            Spacer(minLength: 0)
            Button(action: voice.interruptReply) {
                Text("Interrupt").frame(minHeight: DS.Row.controlTarget).contentShape(Rectangle())
            }
            .accessibilityIdentifier("voice.interrupt")
        case .denied:
            Text("Microphone off")
            Spacer(minLength: 0)
            #if os(iOS)
            Link("Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                .frame(minHeight: DS.Row.controlTarget)
            #else
            Link("System Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            #endif
        case .failed(let reason):
            let record = recordsOnRestart && voice.lastRecoveryID == nil
            let label = record ? "Record Again" : "Retry"
            Text(reason == VoiceFailure.interrupted.localizedDescription ? "Interrupted" : reason)
                .font(.footnote)
                .accessibilityLabel(reason)
                .accessibilityIdentifier("voice.failure")
                .help(reason)
            Spacer(minLength: 0)
            VoiceActionButton(title: label, symbol: record ? "mic.fill" : "arrow.clockwise",
                              identifier: "voice.retry", action: retry)
        }
    }

    private var insertButton: some View {
        let title = appendToDraft ? "Append to Draft" : "Insert at Cursor"
        return Button(action: voice.insertAtCursor) {
            ViewThatFits(in: .horizontal) {
                Text(title).fixedSize()
                Text(appendToDraft ? "Append" : "Insert")
            }
            .frame(minWidth: DS.Row.controlTarget, minHeight: DS.Row.controlTarget).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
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
        VoiceActionButton(title: conversation ? "Talk to Banana" : "Dictate",
                          symbol: conversation ? "waveform" : "mic.fill",
                          identifier: conversation ? "assistant.voice" : "voice.dictate", showsTitle: true, action: start)
            .accessibilityHint(conversation ? "Ask a question out loud" : "Insert speech as text without sending")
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
    @State private var specialization: String?
    @AppStorage(DictationResidency.optimizedModelKey) private var optimizedModel = ""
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
            Section {
                if case .ready = status {
                    if voice.phase != .idle {
                        VoiceControls(voice: voice, start: voice.optimizeInstalledModel, recordsOnRestart: false)
                    } else if let specialization, optimizedModel != specialization {
                        Button("Optimize for this device", action: voice.optimizeInstalledModel)
                            .disabled(VoiceSession.inUse)
                            .accessibilityHint("Prepare offline dictation without turning on the microphone")
                            .accessibilityIdentifier("voice.settings.optimize")
                    }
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
                        .disabled(VoiceSession.inUse || voice.phase != .idle)
                } else if case .missing(let bytes) = status {
                    if voice.phase == .idle {
                        Button("Download and optimize · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))") {
                            voice.install(bytes: bytes)
                        }
                        .accessibilityHint("Prepare offline dictation without turning on the microphone")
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
            } header: {
                if status == .ready, let specialization, optimizedModel == specialization, voice.phase == .idle {
                    Text("Offline dictation · Optimized")
                } else {
                    Text("Offline dictation")
                }
            }
            .task { await refresh() }
            .onChange(of: voice.phase) { previous, phase in
                guard previous != .installed else { return }
                switch phase {
                case .idle, .failed, .installed: Task { await refresh() }
                default: break
                }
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
            let phase = voice.phase
            let current = try await DictationModel.shared.status()
            guard !Task.isCancelled, phase == voice.phase else { return }
            status = current
            specialization = DictationResidency.installedSpecialization
            failure = nil
            if phase == .installed { voice.cancel() }
        } catch { failure = error.localizedDescription }
    }
}
#endif
