#if os(macOS) && BANANA_AI
import SwiftUI

struct LocalModelDownloadBanner: View {
    @ObservedObject private var model = LocalModel.shared

    private static var isStoreCapture: Bool {
        #if DEBUG
        AssistantStore.isStoreCapture
        #else
        false
        #endif
    }

    var body: some View {
        if !AppSupport.isPiVerification,
           !AppSupport.isDesignCapture,
           !Self.isStoreCapture,
           !AssistantStore.shared.isDiagnostic,
           let manifest = model.manifest,
           model.showsInlineBanner {
            banner(name: manifest.name)
                .padding(DS.Space.s)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("localModel.banner")
        }
    }

    @ViewBuilder
    private func banner(name: String) -> some View {
        switch model.state {
        case .missing:
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(model.hasPartialDownload
                     ? "Resume \(name) (\(Self.formattedSize(model.remainingBytes)) left)"
                     : "\(name) (\(Self.formattedSize(model.totalBytes)))")
                    .font(.callout.weight(.medium))
                HStack(spacing: DS.Space.s) {
                    Spacer(minLength: 0)
                    Button("Not Now", role: .cancel) { model.deferDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.defer")
                    Button(model.hasPartialDownload ? "Resume" : "Download") { model.startDownload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.download")
                }
            }
        case .downloading(let received, let total):
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                ProgressView(value: Double(received), total: Double(max(total, 1)))
                    .accessibilityValue("\(Self.formattedSize(received)) of \(Self.formattedSize(total))")
                HStack(spacing: DS.Space.s) {
                    Text("Downloading \(name) — \(Self.formattedSize(received)) of \(Self.formattedSize(total))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Cancel", role: .cancel) { model.cancelDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.cancel")
                }
            }
        case .verifying:
            HStack(spacing: DS.Space.s) {
                ProgressView().controlSize(.small)
                Text("Verifying \(name)…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { model.cancelDownload() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("localModel.cancel")
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Label {
                    Text(reason).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.footnote)
                HStack(spacing: DS.Space.s) {
                    Spacer(minLength: 0)
                    Button("Not Now", role: .cancel) { model.deferDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.defer")
                    Button("Retry") { model.startDownload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.retry")
                }
            }
        case .ready:
            EmptyView()
        }
    }

    private static func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct LocalModelSettingsSection: View {
    @ObservedObject private var model = LocalModel.shared
    @ObservedObject private var inference = MacLocalInference.shared
    @ObservedObject private var subscription = MacSubscriptionInference.shared
    @State private var confirmingRemoval = false
    @State private var confirmingVoiceReset = false
    @State private var showingDiagnostics = false
    @State private var testingSubscription = false
    @State private var subscriptionCheckResult: MacSubscriptionInference.ConnectionCheckResult?

    private var selectedSubscription: SubscriptionCLIProvider? {
        model.selectedSubscriptionProvider
    }

    private var usesAppleIntelligence: Bool {
        model.preferredChoiceID == LocalModelSelectionPolicy.appleChoiceID
    }

    private var engineLabel: String {
        LocalModelSettingsPresentation.engineLabel(
            usesAppleIntelligence: usesAppleIntelligence,
            serverModel: model.manifest?.profile.serverModel,
            supportsMlxServe: MacLocalInference.supportsMlxServe,
            subscriptionProvider: selectedSubscription
        )
    }

    private var contextLabel: String {
        LocalModelSettingsPresentation.contextLabel(
            usesAppleIntelligence: usesAppleIntelligence,
            contextWindow: model.manifest?.profile.contextWindow,
            subscriptionProvider: selectedSubscription
        )
    }

    private func metricsSummary(_ metrics: MacLocalInference.InferenceMetrics) -> String {
        LocalModelSettingsPresentation.metricsSummary(
            decodeTokensPerSecond: metrics.decodeTokensPerSecond,
            ttftMs: metrics.ttftMs,
            cachedPromptTokens: metrics.cachedPromptTokens,
            totalMs: metrics.totalMs
        )
    }

    var body: some View {
        Section {
            Picker("Model", selection: Binding(
                get: { model.preferredChoiceID },
                set: { model.selectChoice($0) }
            )) {
                ForEach(model.availableOptions) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .accessibilityIdentifier("localModel.settings.picker")

            if let provider = selectedSubscription {
                Picker("Reasoning", selection: Binding(
                    get: { subscription.effort(for: provider) },
                    set: { subscription.setEffort($0, for: provider) }
                )) {
                    ForEach(SubscriptionEffortLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .accessibilityIdentifier("subscriptionModel.settings.effort")

                switch subscription.availability(for: provider) {
                case .available:
                    EmptyView()
                case .missingCLI:
                    LabeledContent {
                        Button("Check Again") {
                            subscription.refreshAvailability()
                        }
                        .accessibilityIdentifier("subscriptionModel.settings.recheck")
                    } label: {
                        Label {
                            Text(model.statusLine).foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                case .sandboxed:
                    Label {
                        Text(model.statusLine).foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            } else if model.manifest != nil {
                localModelStorageRow
            }

            #if !BANANA_PUBLIC
            if selectedSubscription == nil && model.tier == .large && model.isReady
                && (MailVoiceAdapterStore.sftTrainingEnabled || MailVoiceAdapterManager.shared.hasStoredAdapters) {
                LocalModelVoiceAdapterRows(confirmingVoiceReset: $confirmingVoiceReset)
            }
            #endif
        }
        Section {
            if let provider = selectedSubscription, subscription.availability(for: provider).isAvailable {
                LabeledContent {
                    HStack(spacing: DS.Space.s) {
                        if testingSubscription {
                            ProgressView().controlSize(.small)
                        }
                        Button("Test") {
                            Task {
                                testingSubscription = true
                                subscriptionCheckResult = await subscription.testConnection(for: provider)
                                testingSubscription = false
                            }
                        }
                        .disabled(testingSubscription)
                        .accessibilityIdentifier("subscriptionModel.settings.test")
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connection")
                        if let result = subscriptionCheckResult, result.provider == provider {
                            Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(result.succeeded ? .green : .orange)
                                .font(.caption)
                                .accessibilityIdentifier("subscriptionModel.settings.testResult")
                        }
                    }
                }
            }
            LabeledContent("Model info") {
                Button("Details…") {
                    showingDiagnostics = true
                }
                .accessibilityIdentifier("localModel.settings.diagnostics")
            }
        }
        .sheet(isPresented: $showingDiagnostics) {
            diagnosticsSheet
        }
        .onAppear {
            subscription.refreshAvailability()
        }
        .onChange(of: model.preferredChoiceID) { _, _ in
            subscriptionCheckResult = nil
        }
        .modifier(LocalModelVoiceResetDialog(isPresented: $confirmingVoiceReset))
        .confirmationDialog(
            "Remove \(model.manifest?.name ?? "local model")?",
            isPresented: $confirmingRemoval,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { model.removeModel() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let manifest = model.manifest {
                Text("Frees \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file)). Banana uses Apple Intelligence until you download it again.")
            }
        }
    }

    @ViewBuilder
    private var localModelStorageRow: some View {
        switch model.state {
        case .missing:
            LabeledContent {
                HStack(spacing: DS.Space.s) {
                    if model.hasPartialDownload {
                        Button("Remove…", role: .destructive) { confirmingRemoval = true }
                            .accessibilityIdentifier("localModel.settings.remove")
                    }
                    Button(model.hasPartialDownload ? "Resume" : "Download") {
                        model.startDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("localModel.settings.download")
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-device model")
                    Text(model.hasPartialDownload
                         ? "\(ByteCountFormatter.string(fromByteCount: model.remainingBytes, countStyle: .file)) remaining"
                         : ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .downloading(let received, let total):
            HStack(spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(received), total: Double(max(total, 1)))
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Cancel", role: .cancel) { model.cancelDownload() }
                    .accessibilityIdentifier("localModel.settings.cancel")
            }
        case .verifying:
            LabeledContent("Verifying download…") {
                HStack(spacing: DS.Space.s) {
                    ProgressView().controlSize(.small)
                    Button("Cancel", role: .cancel) { model.cancelDownload() }
                        .accessibilityIdentifier("localModel.settings.cancel")
                }
            }
        case .ready:
            LabeledContent {
                Button("Remove…", role: .destructive) { confirmingRemoval = true }
                    .accessibilityIdentifier("localModel.settings.remove")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-device model")
                    if let manifest = model.manifest {
                        Text(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case .failed:
            LabeledContent {
                HStack(spacing: DS.Space.s) {
                    if model.hasPartialDownload {
                        Button("Remove…", role: .destructive) { confirmingRemoval = true }
                            .accessibilityIdentifier("localModel.settings.remove")
                    }
                    Button("Retry") { model.startDownload() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("localModel.settings.retry")
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-device model")
                    Text(model.statusLine)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var diagnosticsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Model Details")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.top, 20)
            Form {
                Section {
                    LabeledContent("Engine", value: engineLabel)
                    if let provider = selectedSubscription {
                        LabeledContent("Active model", value: subscription.resolvedModel(for: provider).displayName)
                            .accessibilityIdentifier("subscriptionModel.settings.resolvedModel")
                    }
                    LabeledContent("Context", value: contextLabel)
                    if let metrics = inference.lastMetrics {
                        LabeledContent("Last response", value: metricsSummary(metrics))
                            .accessibilityIdentifier("localModel.settings.metrics")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Done") { showingDiagnostics = false }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if !BANANA_PUBLIC
private struct LocalModelVoiceAdapterRows: View {
    @ObservedObject private var voiceAdapter = MailVoiceAdapterManager.shared
    @Binding var confirmingVoiceReset: Bool

    var body: some View {
        if MailVoiceAdapterStore.sftTrainingEnabled {
            Toggle("Personalize mail voice", isOn: Binding(
                get: { voiceAdapter.state.enabled },
                set: { voiceAdapter.setEnabled($0) }
            ))
            .accessibilityIdentifier("localModel.settings.voiceAdapter.toggle")
            LabeledContent {
                if voiceAdapter.hasStoredAdapters {
                    Button("Reset…", role: .destructive) { confirmingVoiceReset = true }
                        .accessibilityIdentifier("localModel.settings.voiceAdapter.reset")
                } else {
                    Text(voiceAdapter.statusLabel)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("localModel.settings.voiceAdapter.status")
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mail voice")
                    if voiceAdapter.hasStoredAdapters {
                        Text(voiceAdapter.statusLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("localModel.settings.voiceAdapter.status")
                    }
                }
            }
        } else if voiceAdapter.hasStoredAdapters {
            LabeledContent("Mail voice") {
                Button("Reset…", role: .destructive) { confirmingVoiceReset = true }
                    .accessibilityIdentifier("localModel.settings.voiceAdapter.reset")
            }
        }
    }
}
#endif

private struct LocalModelVoiceResetDialog: ViewModifier {
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        #if !BANANA_PUBLIC
        content.confirmationDialog(
            "Reset personalized mail voice?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { MailVoiceAdapterManager.shared.resetAdapter() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the trained voice adapter and uses the base model.")
        }
        #else
        content
        #endif
    }
}
#endif
