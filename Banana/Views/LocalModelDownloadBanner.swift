#if os(macOS) && BANANA_AI
import SwiftUI

/// Explicit inline prompt and progress control for downloading the Mac's pinned local model.
///
/// Observes `LocalModel.shared` in this leaf view alone so parent composer/chat trees only invalidate
/// when download or verification state actually changes.
struct LocalModelDownloadBanner: View {
    @ObservedObject private var model = LocalModel.shared

    /// A marketing capture of the Assistant (`AssistantStore.injectStoreCaptureConversation`) shows
    /// the conversation, not a prompt to download a model.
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

/// Settings control for downloading, cancelling, retrying, or removing the Mac's pinned local model.
struct LocalModelSettingsSection: View {
    @ObservedObject private var model = LocalModel.shared
    @State private var confirmingRemoval = false

    var body: some View {
        Section("Local model") {
            if let manifest = model.manifest {
                LabeledContent("Model", value: manifest.name)
                LabeledContent("Status", value: model.statusLine)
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
            } else {
                LabeledContent("Status", value: model.statusLine)
            }
        }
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
#endif
