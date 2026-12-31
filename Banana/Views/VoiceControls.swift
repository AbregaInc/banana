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
    var quiet = false
    var target = DS.Row.controlTarget
    let action: () -> Void
    @State private var hovering = false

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
            .foregroundStyle(foregroundTint)
            #if os(macOS)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(quiet && hovering ? Color.primary.opacity(0.08) : .clear)
                    .frame(width: 26, height: 26)
            )
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(title)
    }

    private var foregroundTint: Color {
        if confirmation { return DS.Palette.accent }
        if quiet { return hovering ? Color.primary : Color.secondary }
        return Color.primary
    }

    private var glyph: some View {
        Group {
            if confirmation {
                Image(systemName: symbol)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(DS.FilledControl.action.foreground, DS.FilledControl.action.background)
            } else {
                Image(systemName: symbol)
            }
        }
        .font(quiet ? .system(size: 13.5, weight: .medium) : .title3.weight(.medium))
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
    @State private var showingShortcuts = false
    @State private var showingCorrections = false
    #if os(macOS)
    @EnvironmentObject private var onboarding: OnboardingStore
    @ObservedObject private var systemDictation = SystemDictationController.shared
    @AppStorage(MacAudioDeviceManager.preferredMicUIDKey) private var preferredMicUID = ""
    @AppStorage(MacAudioDeviceManager.avoidBluetoothMicKey) private var avoidBluetoothMic = true
    @AppStorage(SystemDictationController.duckAudioDefaultsKey) private var duckAudio = true
    @State private var inputDevices: [AudioInputDeviceInfo] = []
    #endif

    private var isModelOptimized: Bool {
        status == .ready && specialization != nil && optimizedModel == specialization
    }

    var body: some View {
        Group {
            #if os(macOS)
            Section("Dictation") {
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
                            LabeledContent("Accessibility") {
                                Button("Open Settings…") {
                                    MacPermissionGuide.shared.show(onboarding: onboarding, selected: .accessibility)
                                }
                            }
                        }
                    }
                }
                Toggle("Mute audio while dictating", isOn: $duckAudio)
                if !recovery.failedDictations.isEmpty {
                    recoverableDictationsRow
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
            }

            Section("Audio") {
                Picker("Microphone", selection: $preferredMicUID) {
                    Text("System default").tag("")
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .id("voice.microphone")
                Toggle("Ignore Bluetooth headset microphones", isOn: $avoidBluetoothMic)
            }
            #endif

            Section("Personal Vocabulary") {
                HStack(spacing: DS.Space.s) {
                    #if os(macOS)
                    TextField("", text: $newTerm, prompt: Text("Name or term"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addTerm)
                        .accessibilityIdentifier("voice.vocab.input")
                    Button("Add", action: addTerm)
                        .buttonStyle(.bordered)
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        .accessibilityIdentifier("voice.vocab.add")
                    #else
                    TextField("Name or term", text: $newTerm)
                        .onSubmit(addTerm)
                        .accessibilityIdentifier("voice.vocab.input")
                    Button("Add", action: addTerm)
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        .accessibilityIdentifier("voice.vocab.add")
                    #endif
                }
                ForEach(vocabulary.customTerms, id: \.self) { term in
                    HStack {
                        Text(term)
                        Spacer()
                        Button {
                            vocabulary.removeTerm(term)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                        }
                        .iconButton()
                        .accessibilityLabel("Remove \(term)")
                        .accessibilityIdentifier("voice.vocab.remove.\(term)")
                    }
                }
                .onDelete { vocabulary.removeTerms(at: $0) }
                if !vocabulary.visibleDerivedEntries.isEmpty {
                    DisclosureGroup {
                        ForEach(Array(vocabulary.visibleDerivedEntries.prefix(40)), id: \.term) { entry in
                            HStack {
                                Text(entry.term)
                                Spacer()
                                Button {
                                    vocabulary.suppressDerivedTerm(entry.term)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                                }
                                .iconButton()
                                .accessibilityLabel("Remove \(entry.term)")
                                .accessibilityIdentifier("voice.vocab.suppress.\(entry.term)")
                            }
                        }
                    } label: {
                        Text("Learned (\(vocabulary.visibleDerivedEntries.count))")
                            .accessibilityIdentifier("voice.vocab.learned")
                    }
                }
            }
            .id("voice.vocabulary")

            Section("Text Replacements & Corrections") {
                #if os(macOS)
                LabeledContent("Text replacements") {
                    HStack(spacing: DS.Space.s) {
                        Text(vocabulary.shortcuts.isEmpty ? "None" : "\(vocabulary.shortcuts.count)")
                            .foregroundStyle(.secondary)
                        Button("Edit…") { showingShortcuts = true }
                            .buttonStyle(.bordered)
                    }
                }
                .id("voice.shortcuts")
                .sheet(isPresented: $showingShortcuts) {
                    macShortcutsSheet
                }

                LabeledContent("Corrections") {
                    HStack(spacing: DS.Space.s) {
                        Text(vocabulary.aliases.isEmpty ? "None" : "\(vocabulary.aliases.count)")
                            .foregroundStyle(.secondary)
                        Button("Edit…") { showingCorrections = true }
                            .buttonStyle(.bordered)
                    }
                }
                .id("voice.corrections")
                .sheet(isPresented: $showingCorrections) {
                    macCorrectionsSheet
                }
                #else
                DisclosureGroup(
                    vocabulary.shortcuts.isEmpty ? "Text replacements" : "Text replacements (\(vocabulary.shortcuts.count))",
                    isExpanded: $showingShortcuts
                ) {
                    TextField("Spoken phrase", text: $newShortcutPhrase)
                    TextField("Expansion", text: $newShortcutExpansion)
                        .onSubmit(addShortcut)
                    Button("Add Replacement", action: addShortcut)
                        .disabled(!canAddShortcut)
                    ForEach(vocabulary.shortcuts) { shortcut in
                        HStack {
                            Text("\(shortcut.phrase) \u{2192} \(shortcut.expansion)")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button {
                                vocabulary.removeShortcut(shortcut.phrase)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                            }
                            .iconButton()
                            .accessibilityLabel("Remove \(shortcut.phrase)")
                        }
                    }
                }
                .id("voice.shortcuts")

                DisclosureGroup(
                    vocabulary.aliases.isEmpty ? "Corrections" : "Corrections (\(vocabulary.aliases.count))",
                    isExpanded: $showingCorrections
                ) {
                    TextField("Heard as", text: $newAliasObserved)
                    TextField("Replace with", text: $newAliasTarget)
                        .onSubmit(addAlias)
                    Button("Add Correction", action: addAlias)
                        .disabled(!canAddAlias)
                    ForEach(vocabulary.aliases) { alias in
                        HStack {
                            Text("\(alias.observed) \u{2192} \(alias.target)")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button {
                                vocabulary.removeAlias(alias.observed)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                            }
                            .iconButton()
                            .accessibilityLabel("Remove \(alias.observed)")
                        }
                    }
                }
                .id("voice.corrections")
                #endif
            }

            Section("Offline Dictation") {
                offlineModelRow
                #if os(iOS)
                if !recovery.failedDictations.isEmpty {
                    recoverableDictationsRow
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
                #endif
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
        }
    }

    @ViewBuilder
    private var offlineModelRow: some View {
        if case .ready = status {
            if voice.phase != .idle {
                VoiceControls(voice: voice, start: voice.optimizeInstalledModel, recordsOnRestart: false)
            } else {
                #if os(macOS)
                LabeledContent {
                    HStack(spacing: DS.Space.s) {
                        if let specialization, optimizedModel != specialization {
                            Button("Optimize", action: voice.optimizeInstalledModel)
                                .buttonStyle(.bordered)
                                .disabled(VoiceSession.inUse)
                                .accessibilityIdentifier("voice.settings.optimize")
                        }
                        Button("Remove…", role: .destructive) { confirming = true }
                            .buttonStyle(.bordered)
                            .disabled(VoiceSession.inUse || voice.phase != .idle)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speech model")
                        Text(isModelOptimized ? "Optimized for this Mac" : "Installed · Not optimized")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .confirmationDialog("Remove offline dictation model?", isPresented: $confirming) {
                    Button("Remove", role: .destructive) {
                        Task {
                            do {
                                try await DictationModel.shared.remove()
                                await refresh()
                            } catch { failure = error.localizedDescription }
                        }
                    }
                }
                #else
                if let specialization, optimizedModel != specialization {
                    Button("Optimize for This Device", action: voice.optimizeInstalledModel)
                        .disabled(VoiceSession.inUse)
                        .accessibilityIdentifier("voice.settings.optimize")
                }
                Button("Remove Dictation Model", role: .destructive) { confirming = true }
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
                #endif
            }
        } else if case .missing(let bytes) = status {
            if voice.phase == .idle {
                #if os(macOS)
                LabeledContent {
                    Button("Download") { voice.install(bytes: bytes) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("voice.settings.download")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speech model")
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                #else
                Button("Download and optimize · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))") {
                    voice.install(bytes: bytes)
                }
                .accessibilityHint("Prepare offline dictation without turning on the microphone")
                .accessibilityIdentifier("voice.settings.download")
                #endif
            } else {
                VoiceControls(voice: voice, start: { voice.install(bytes: bytes) }, recordsOnRestart: false)
            }
        } else {
            LabeledContent("Speech model") {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var recoverableDictationsRow: some View {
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
                    Button {
                        recovery.discard(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                    }
                    .iconButton()
                    .accessibilityLabel("Discard \(item.startedAt.formatted(date: .omitted, time: .shortened))")
                    .disabled(recovery.retryGuard.isRetrying(item.id))
                }
            }
        }
    }

    #if os(macOS)
    private var macShortcutsSheet: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Text Replacements")
            VStack(alignment: .leading, spacing: DS.Space.m) {
                HStack(spacing: DS.Space.s) {
                    TextField("", text: $newShortcutPhrase, prompt: Text("Spoken phrase"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Spoken phrase")
                    TextField("", text: $newShortcutExpansion, prompt: Text("Replacement text"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Replacement text")
                        .onSubmit(addShortcut)
                    Button("Add", action: addShortcut)
                        .buttonStyle(.secondary)
                        .disabled(!canAddShortcut)
                }
                if vocabulary.shortcuts.isEmpty {
                    ContentUnavailableView("No Text Replacements", systemImage: "text.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    List(vocabulary.shortcuts) { shortcut in
                        HStack {
                            Text("\(shortcut.phrase) \u{2192} \(shortcut.expansion)")
                            Spacer()
                            Button("Remove", role: .destructive) {
                                vocabulary.removeShortcut(shortcut.phrase)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .listStyle(.bordered)
                    .frame(minHeight: 160)
                }
            }
            .padding(DS.Space.xl)
            MacSheetFooter {
                Button("Done") { showingShortcuts = false }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460)
    }

    private var macCorrectionsSheet: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Corrections")
            VStack(alignment: .leading, spacing: DS.Space.m) {
                HStack(spacing: DS.Space.s) {
                    TextField("", text: $newAliasObserved, prompt: Text("Heard as"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Heard as")
                    TextField("", text: $newAliasTarget, prompt: Text("Replace with"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Replace with")
                        .onSubmit(addAlias)
                    Button("Add", action: addAlias)
                        .buttonStyle(.secondary)
                        .disabled(!canAddAlias)
                }
                if vocabulary.aliases.isEmpty {
                    ContentUnavailableView("No Corrections", systemImage: "character.textbox")
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    List(vocabulary.aliases) { alias in
                        HStack {
                            Text("\(alias.observed) \u{2192} \(alias.target)")
                            Spacer()
                            Button("Remove", role: .destructive) {
                                vocabulary.removeAlias(alias.observed)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .listStyle(.bordered)
                    .frame(minHeight: 160)
                }
            }
            .padding(DS.Space.xl)
            MacSheetFooter {
                Button("Done") { showingCorrections = false }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460)
    }
    #endif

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
