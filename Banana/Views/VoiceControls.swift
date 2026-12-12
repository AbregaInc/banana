#if os(iOS)
import SwiftUI

struct VoiceControls: View {
    @ObservedObject var voice: VoiceSession
    var conversation = false
    var start: () -> Void
    var dismissKeyboard: (() -> Void)? = nil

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
                    progress("Checking download…")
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
                Text("Listening").accessibilityIdentifier("voice.listening")
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
                icon(conversation ? "Ask now" : "Insert dictation", "checkmark.circle.fill", "voice.finish",
                     action: voice.finish)
            case .transcribing:
                progress("Transcribing…")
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
                Link("Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
            case .failed(let reason):
                Text(reason).font(.footnote).accessibilityIdentifier("voice.failure")
                Spacer(minLength: 0)
                Button(action: start) {
                    Text("Retry").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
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

    private var mic: some View {
        icon(conversation ? "Talk to Banana" : "Dictate", conversation ? "waveform.circle.fill" : "mic.fill",
             conversation ? "assistant.voice" : "voice.dictate", action: start)
    }

    private func icon(_ label: String, _ symbol: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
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
    @State private var status: DictationModel.Status?
    @State private var failure: String?
    @State private var confirming = false

    var body: some View {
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
                    VoiceControls(voice: voice, start: { voice.install(bytes: bytes) })
                }
            }
            if let failure { Text(failure) }
        }
        .task { await refresh() }
        .onChange(of: voice.phase) { _, phase in
            if phase == .installed { Task { await refresh() } }
        }
        .onDisappear { voice.cancel() }
    }

    private func refresh() async {
        do {
            status = try await DictationModel.shared.status()
            failure = nil
            voice.cancel()
        } catch { failure = error.localizedDescription }
    }
}
#endif
