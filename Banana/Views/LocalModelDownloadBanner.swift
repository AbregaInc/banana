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
                .background(Color.primary.opacity(DS.Tint.soft), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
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
                     ? "Resume \(name) · \(LocalModelDownloadPolicy.formatGigabytes(model.remainingBytes)) GB left"
                     : "\(name) · \(LocalModelDownloadPolicy.formatGigabytes(model.totalBytes)) GB")
                    .font(.callout.weight(.medium))
                HStack(spacing: DS.Space.s) {
                    Button("Not now", role: .cancel) { model.deferDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.defer")
                    Spacer(minLength: 0)
                    Button(model.hasPartialDownload ? "Resume" : "Download") { model.startDownload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.download")
                }
            }
        case .downloading(let received, let total):
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                ProgressView(value: Double(received), total: Double(max(total, 1)))
                    .accessibilityValue("\(LocalModelDownloadPolicy.formatGigabytes(received)) of \(LocalModelDownloadPolicy.formatGigabytes(total)) GB")
                HStack(spacing: DS.Space.s) {
                    Text("Downloading \(name) · \(LocalModelDownloadPolicy.formatGigabytes(received)) of \(LocalModelDownloadPolicy.formatGigabytes(total)) GB")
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
                Text("Checking \(name)…")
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
                Label(reason, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: DS.Space.s) {
                    Button("Not now", role: .cancel) { model.deferDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("localModel.defer")
                    Spacer(minLength: 0)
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
}

struct LocalModelSettingsSection: View {
    @ObservedObject private var model = LocalModel.shared
    @ObservedObject private var inference = MacLocalInference.shared
    @State private var confirmingRemoval = false
    @State private var confirmingVoiceReset = false
    @State private var showingDiagnostics = false

    private var usesAppleIntelligence: Bool {
        model.preferredChoiceID == LocalModelSelectionPolicy.appleChoiceID
    }

    private var capacityLabel: String {
        LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: usesAppleIntelligence,
            contextWindow: model.manifest?.profile.contextWindow
        )
    }

    private var engineLabel: String {
        LocalModelSettingsPresentation.engineLabel(
            usesAppleIntelligence: usesAppleIntelligence,
            serverModel: model.manifest?.profile.serverModel,
            supportsMlxServe: MacLocalInference.supportsMlxServe
        )
    }

    private var contextLabel: String {
        LocalModelSettingsPresentation.contextLabel(
            usesAppleIntelligence: usesAppleIntelligence,
            contextWindow: model.manifest?.profile.contextWindow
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
        Section("Local model") {
            Picker("Active model", selection: Binding(
                get: { model.preferredChoiceID },
                set: { model.selectChoice($0) }
            )) {
                ForEach(model.availableOptions) { option in
                    if let bytes = option.totalBytes {
                        Text("\(option.title) · \(LocalModelDownloadPolicy.formatGigabytes(bytes)) GB\(option.isDownloaded ? "" : " (download)")")
                            .tag(option.id)
                    } else {
                        Text(option.title).tag(option.id)
                    }
                }
            }
            .accessibilityIdentifier("localModel.settings.picker")

            LabeledContent("Status", value: model.statusLine)
            LabeledContent("Capacity", value: capacityLabel)

            if model.manifest != nil {
                switch model.state {
                case .missing:
                    Button(model.hasPartialDownload
                           ? "Resume Download (\(LocalModelDownloadPolicy.formatGigabytes(model.remainingBytes)) GB left)"
                           : "Download \(LocalModelDownloadPolicy.formatGigabytes(model.totalBytes)) GB") {
                        model.startDownload()
                    }
                    .accessibilityIdentifier("localModel.settings.download")
                    if model.hasPartialDownload {
                        Button("Remove Partial Files…", role: .destructive) { confirmingRemoval = true }
                            .accessibilityIdentifier("localModel.settings.remove")
                    }
                case .downloading(let received, let total):
                    ProgressView(value: Double(received), total: Double(max(total, 1)))
                    Button("Cancel Download", role: .cancel) { model.cancelDownload() }
                        .accessibilityIdentifier("localModel.settings.cancel")
                case .verifying:
                    Button("Cancel Check", role: .cancel) { model.cancelDownload() }
                        .accessibilityIdentifier("localModel.settings.cancel")
                case .ready:
                    Button("Remove Model…", role: .destructive) { confirmingRemoval = true }
                        .accessibilityIdentifier("localModel.settings.remove")
                case .failed:
                    Button("Retry Download") { model.startDownload() }
                        .accessibilityIdentifier("localModel.settings.retry")
                    if model.hasPartialDownload {
                        Button("Remove Partial Files…", role: .destructive) { confirmingRemoval = true }
                            .accessibilityIdentifier("localModel.settings.remove")
                    }
                }
            }

            #if !BANANA_PUBLIC
            if model.tier == .large && model.isReady
                && (MailVoiceAdapterStore.sftTrainingEnabled || MailVoiceAdapterManager.shared.hasStoredAdapters) {
                LocalModelVoiceAdapterRows(confirmingVoiceReset: $confirmingVoiceReset)
            }
            #endif

            DisclosureGroup("Diagnostics", isExpanded: $showingDiagnostics) {
                LabeledContent("Engine", value: engineLabel)
                LabeledContent("Context", value: contextLabel)
                if let metrics = inference.lastMetrics {
                    LabeledContent("Last response", value: metricsSummary(metrics))
                        .accessibilityIdentifier("localModel.settings.metrics")
                }
            }
            .accessibilityIdentifier("localModel.settings.diagnostics")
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
                Text("Frees \(LocalModelDownloadPolicy.formatGigabytes(manifest.totalBytes)) GB. Banana uses Apple Intelligence until you download it again.")
            }
        }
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
            LabeledContent("Mail voice", value: voiceAdapter.statusLabel)
                .accessibilityIdentifier("localModel.settings.voiceAdapter.status")
        }
        if voiceAdapter.hasStoredAdapters {
            Button("Reset Mail Voice…", role: .destructive) { confirmingVoiceReset = true }
                .accessibilityIdentifier("localModel.settings.voiceAdapter.reset")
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
