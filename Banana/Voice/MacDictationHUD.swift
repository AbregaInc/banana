#if BANANA_FEATURE_VOICE
import Foundation

enum MacVoiceCapabilities {
    static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    static var supportsSystemWideDictation: Bool {
        !isSandboxed
    }
}

#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class MacDictationHUD {
    private var panel: DictationHUDPanel?

    func show(controller: SystemDictationController) {
        if panel == nil {
            panel = DictationHUDPanel(controller: controller)
        }
        panel?.reposition()
        panel?.orderFrontRegardless()
    }

    func repositionIfVisible() {
        panel?.reposition()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class DictationHUDPanel: NSPanel {
    init(controller: SystemDictationController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 52),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = NSHostingView(rootView: MacDictationHUDView(controller: controller))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func reposition() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let fitting = contentView?.fittingSize ?? NSSize(width: 340, height: 52)
        let width = max(240, min(fitting.width, 440))
        let height = max(44, fitting.height)
        let origin = NSPoint(
            x: frame.midX - width / 2,
            y: frame.minY + 18
        )
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    }
}

private struct MacDictationHUDView: View {
    @ObservedObject var controller: SystemDictationController

    var body: some View {
        HStack(spacing: 10) {
            switch controller.hudPhase {
            case .hidden:
                EmptyView()

            case .preparing:
                ProgressView()
                    .controlSize(.small)
                Text("Preparing…")
                    .font(.callout)
                Button {
                    controller.cancelFromHUD()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel dictation")

            case .listening(let seconds, let handsFree):
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                if let warning = controller.healthWarning {
                    Text(warning)
                        .font(.callout)
                        .lineLimit(1)
                } else if !controller.partialTranscript.isEmpty {
                    Text(controller.partialTranscript)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    Text(handsFree ? "Listening" : "Speak")
                        .font(.callout.weight(.medium))
                }
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button {
                    controller.stopAndCommitFromHUD()
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Finish dictation")
                Button {
                    controller.cancelFromHUD()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel dictation")

            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                Text("Transcribing…")
                    .font(.callout)

            case .offerModel(let bytes):
                Text("Download dictation \u{00B7} \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                    .font(.callout)
                    .lineLimit(1)
                Button("Download") {
                    controller.downloadModelFromHUD(bytes: bytes)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                dismissButton

            case .downloading(let done, let total):
                if done >= total {
                    ProgressView().controlSize(.small)
                    Text("Optimizing dictation…").font(.callout)
                } else {
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                        .frame(width: 90)
                    Text("\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file))")
                        .font(.footnote)
                        .monospacedDigit()
                }
                Button {
                    controller.cancelModelDownloadFromHUD()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel download")

            case .ready:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Dictation ready")
                    .font(.callout.weight(.medium))
                dismissButton

            case .needsMicrophone:
                Text("Microphone off")
                    .font(.callout)
                Button("Open Settings") {
                    NSWorkspace.shared.open(SystemSettingsLink.microphone.url)
                    controller.dismissHUD()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                dismissButton

            case .needsAccessibility(let copiedToClipboard):
                Text(copiedToClipboard ? "Copied \u{00B7} Allow Accessibility to paste" : "Allow Accessibility to dictate")
                    .font(.callout)
                    .lineLimit(1)
                Button("Open Settings") {
                    NSWorkspace.shared.open(SystemSettingsLink.accessibility.url)
                    controller.dismissHUD()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                dismissButton

            case .failed(let message, let retry):
                VStack(alignment: .leading, spacing: 2) {
                    Text(message)
                        .font(.callout)
                        .lineLimit(1)
                    if let subtitle = retry?.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let retry {
                    Button("Retry") {
                        switch retry {
                        case .recovery(let recoveryID):
                            controller.retryRecoveryFromHUD(recoveryID)
                        case .downloadModel(let bytes):
                            controller.downloadModelFromHUD(bytes: bytes)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                dismissButton

            case .vocabularySuggestion(let suggestion):
                Text("Add \u{201C}\(suggestion.target)\u{201D}?")
                    .font(.callout)
                    .lineLimit(1)
                Button("Add") {
                    controller.acceptVocabularySuggestion(suggestion)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                dismissButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(.separator.opacity(0.45), lineWidth: 1)
        }
    }

    private var dismissButton: some View {
        Button {
            controller.dismissHUD()
        } label: {
            Image(systemName: "xmark")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Dismiss")
    }
}
#endif
#endif
