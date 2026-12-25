#if BANANA_MODULE_NOTES
#if os(iOS)
import SwiftUI
import UIKit

struct VoiceCaptureView: View {
    @ObservedObject var store = VoiceNoteStore.shared
    @ObservedObject var recorder = VoiceNoteStore.shared.recorder
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 28) {
            switch store.captureState {
            case .recording:
                recordingContent
            case .failed(let failure, _):
                failureContent(failure)
            case .idle:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .presentationDetents([.medium])
        .interactiveDismissDisabled(store.captureState.blocksInteractiveDismissal)
    }

    @ViewBuilder
    private var recordingContent: some View {
        Spacer()

        if let ctx = capturedContext, let anchor = ctx.anchorLine {
            VStack(spacing: 6) {
                Text("Recording a note about").font(.footnote).foregroundStyle(.secondary)
                Text(anchor).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
            }
            .padding(.horizontal, DS.Space.xxl)
        } else {
            Text("Recording a note").font(.headline)
        }

        ZStack {
            Circle().stroke(DS.Palette.danger.opacity(DS.Tint.fill), lineWidth: 6).frame(width: 180, height: 180)
            Circle()
                .stroke(DS.Palette.danger, lineWidth: 6)
                .frame(width: 120 + CGFloat(recorder.level) * 90,
                       height: 120 + CGFloat(recorder.level) * 90)
                .animation(.easeOut(duration: 0.08), value: recorder.level)
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(DS.Palette.danger)
        }

        Text(timeString(recorder.elapsed))
            .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())

        Spacer()

        VStack(spacing: DS.Space.m) {
            Button { store.finishCapture() } label: {
                Label("Save", systemImage: "checkmark")
            }
            .buttonStyle(.primaryPage)
            .accessibilityIdentifier("voiceCapture.save")

            Button(role: .destructive) { store.cancelCapture() } label: {
                Text("Discard")
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("voiceCapture.discard")
        }
        .padding(.horizontal, DS.Space.xl)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func failureContent(_ failure: VoiceCaptureFailure) -> some View {
        Spacer()

        VStack(spacing: DS.Space.m) {
            Image(systemName: failure == .permissionDenied ? "mic.slash" : "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(DS.Palette.danger)
                .accessibilityHidden(true)

            Text(failure.title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("voiceCapture.failure.title")

            if let message = failure.message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("voiceCapture.failure.message")
            }
        }
        .padding(.horizontal, DS.Space.xxl)

        Spacer()

        VStack(spacing: DS.Space.m) {
            if failure.showsSettingsAction {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Label("Open Settings", systemImage: "gear")
                }
                .buttonStyle(.primaryPage)
                .accessibilityIdentifier("voiceCapture.openSettings")
            }

            if failure.showsRetryAction {
                Button { store.retryCapture() } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.primaryPage)
                .accessibilityIdentifier("voiceCapture.retry")
            }

            Button { store.dismissCaptureFailure() } label: {
                Text("Dismiss")
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("voiceCapture.dismiss")
        }
        .padding(.horizontal, DS.Space.xl)
        .padding(.bottom, 20)
    }

    private var capturedContext: VoiceNote.Context? { store.liveContext }

    private func timeString(_ s: TimeInterval) -> String {
        String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}
#endif
#endif
