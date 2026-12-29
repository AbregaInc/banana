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

enum DictationHUDPlacement {
    static let width: CGFloat = 400
    static let inset: CGFloat = 16

    static func caret(_ bounds: CGRect, primaryTop: CGFloat) -> CGRect? {
        guard bounds.minX.isFinite, bounds.maxY.isFinite, bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite else { return nil }
        return CGRect(x: bounds.minX, y: primaryTop - bounds.maxY, width: max(1, bounds.width), height: bounds.height)
    }

    static func frame(visible: CGRect, height: CGFloat, caret: CGRect?) -> CGRect {
        let margin = min(inset, visible.width / 4, visible.height / 4)
        let size = CGSize(width: min(width, visible.width - 2 * margin),
                          height: min(max(44, height), visible.height - 2 * margin))
        let origin = CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - margin - size.height)
        var frame = CGRect(origin: origin, size: size)
        if let caret, frame.insetBy(dx: -margin, dy: -margin).intersects(caret) {
            frame.origin.y = visible.minY + margin
        }
        return frame
    }
}

#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class MacDictationHUD {
    private var panel: DictationHUDPanel?
    private var placement: Task<Void, Never>?

    func show(controller: SystemDictationController) {
        if panel == nil {
            panel = DictationHUDPanel(controller: controller)
        }
        if controller.hudPhase == .preparing {
            placement?.cancel()
            panel?.caret = nil
        }
        panel?.reposition()
        panel?.orderFrontRegardless()
    }

    func repositionIfVisible() {
        panel?.reposition()
    }

    func avoidCaret(in target: MacPasteTransactionController.FocusedTargetProbe) {
        guard let panel, case .editable = target.assessment, let top = NSScreen.screens.first?.frame.maxY else { return }
        placement?.cancel()
        placement = Task { [weak panel] in
            let bounds = await Task.detached(priority: .utility) { Self.caretBounds(in: target) }.value
            guard !Task.isCancelled, let bounds, let panel else { return }
            panel.caret = DictationHUDPlacement.caret(bounds, primaryTop: top)
            panel.reposition()
        }
    }

    nonisolated private static func caretBounds(in target: MacPasteTransactionController.FocusedTargetProbe) -> CGRect? {
        guard let element = target.element, let start = target.verificationBefore?.caretLocation, start >= 0 else { return nil }
        var range = CFRange(location: start, length: 0)
        var result: CFTypeRef?
        var bounds = CGRect.zero
        guard let value = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                       value, &result) == .success,
              let result, CFGetTypeID(result) == AXValueGetTypeID(),
              AXValueGetValue(unsafeBitCast(result, to: AXValue.self), .cgRect, &bounds) else { return nil }
        return bounds
    }

    func hide() {
        placement?.cancel()
        placement = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class DictationHUDPanel: NSPanel {
    var caret: CGRect?

    init(controller: SystemDictationController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: DictationHUDPlacement.width, height: DS.Row.minHeight),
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
        let target = caret.flatMap { bounds in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)) }
        }
        guard let screen = target ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let next = DictationHUDPlacement.frame(visible: screen.visibleFrame,
                                                height: contentView?.fittingSize.height ?? DS.Row.minHeight, caret: caret)
        if frame != next { setFrame(next, display: true) }
    }
}

private struct MacDictationHUDView: View {
    @ObservedObject var controller: SystemDictationController

    var body: some View {
        HStack(spacing: DS.Space.s) {
            switch controller.hudPhase {
            case .hidden:
                EmptyView()

            case .preparing:
                VoiceActionButton(title: "Cancel dictation", symbol: "xmark", identifier: "voice.cancel",
                                  action: controller.cancelFromHUD)
                ProgressView().controlSize(.small)
                Text("Preparing…").font(.callout)
                Spacer(minLength: 0)

            case .listening(let seconds, let handsFree):
                VoiceListeningBar(seconds: seconds, transcript: controller.partialTranscript, warning: controller.healthWarning,
                                  prompt: handsFree ? "Listening" : "Speak", finishTitle: "Finish dictation",
                                  cancel: controller.cancelFromHUD, finish: controller.stopAndCommitFromHUD)

            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                Text("Transcribing…")
                    .font(.callout)

            case .offerModel(let bytes):
                dismissButton
                Text("Offline dictation \u{00B7} \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                actionButton("Download") {
                    controller.downloadModelFromHUD(bytes: bytes)
                }

            case .downloading(let done, let total):
                VoiceActionButton(title: "Cancel download", symbol: "xmark", identifier: "voice.cancel",
                                  action: controller.cancelModelDownloadFromHUD)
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
                Spacer(minLength: 0)

            case .ready:
                dismissButton
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Dictation ready")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 0)

            case .needsMicrophone:
                dismissButton
                Text("Microphone off")
                    .font(.callout)
                Spacer(minLength: 0)
                actionButton("Open Settings") {
                    NSWorkspace.shared.open(SystemSettingsLink.microphone.url)
                    controller.dismissHUD()
                }

            case .needsAccessibility(let copiedToClipboard):
                dismissButton
                Text(copiedToClipboard ? "Copied \u{00B7} Allow Accessibility to paste" : "Allow Accessibility to dictate")
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                actionButton("Open Settings") {
                    NSWorkspace.shared.open(SystemSettingsLink.accessibility.url)
                    controller.dismissHUD()
                }

            case .failed(let message, let retry):
                dismissButton
                VStack(alignment: .leading, spacing: 2) {
                    Text(message)
                        .font(.callout)
                        .lineLimit(1)
                    if let subtitle = retry?.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(DS.Palette.quietText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let retry {
                    actionButton("Retry") {
                        switch retry {
                        case .recovery(let recoveryID):
                            controller.retryRecoveryFromHUD(recoveryID)
                        case .downloadModel(let bytes):
                            controller.downloadModelFromHUD(bytes: bytes)
                        }
                    }
                }

            case .vocabularySuggestion(let suggestion):
                dismissButton
                Text("Add \u{201C}\(suggestion.target)\u{201D}?")
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                actionButton("Add") {
                    controller.acceptVocabularySuggestion(suggestion)
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.xs)
        .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(.separator.opacity(0.45), lineWidth: 1)
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(DS.FilledControl.action.foreground)
        }
        .buttonStyle(.borderedProminent)
        .tint(DS.FilledControl.action.background)
        .controlSize(.small)
        .fixedSize()
    }

    private var dismissButton: some View {
        VoiceActionButton(title: "Dismiss", symbol: "xmark", identifier: "voice.hud.dismiss", action: controller.dismissHUD)
    }
}
#endif
#endif
