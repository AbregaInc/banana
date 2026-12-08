#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import AVKit
import QuickLook
import SwiftUI

struct MacWhatsAppAttachment: View {
    let message: WhatsAppText
    let load: (Bool) async throws -> URL
    @State private var player: AVPlayer?
    @State private var temporaryMedia: URL?
    @State private var preview: URL?
    @State private var loading = false
    @State private var failed = false
    @State private var request: UUID?

    private var document: Bool { message.MediaType == "document" }
    private var audio: Bool { message.MediaType == "audio" }
    private var title: String {
        if document { return message.Filename.flatMap { $0.isEmpty ? nil : $0 } ?? "Document" }
        return audio ? "Play audio" : "Play video"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let player {
                PlayerControls(player: player, audio: audio)
                    .frame(idealWidth: 240,maxWidth: 280).frame(height: audio ? 36 : 160)
                    .onDisappear { player.pause() }
            } else {
                Button { request = UUID() } label: {
                    if loading { ProgressView().controlSize(.small) }
                    else { Label(failed ? "Retry " + title.lowercased() : title, systemImage: document ? "doc" : "play.circle.fill") }
                }.buttonStyle(.plain).disabled(loading)
            }
            if let caption = message.MediaCaption, !caption.isEmpty { Text(verbatim: caption).textSelection(.enabled) }
        }.quickLookPreview($preview)
        .onDisappear {
            player?.pause()
            player = nil
            request = nil
            if let temporaryMedia { try? FileManager.default.removeItem(at: temporaryMedia); self.temporaryMedia = nil }
        }
        .task(id: request) {
            guard request != nil else { return }
            loading = true
            defer { loading = false }
            do {
                let url = try await load(failed)
                try Task.checkCancellation()
                if document { preview = url }
                else {
                    let source = try await WhatsAppAudio.playableURL(url, audio: audio)
                    if Task.isCancelled {
                        if source != url { try? FileManager.default.removeItem(at: source) }
                        return
                    }
                    temporaryMedia = source == url ? nil : source
                    let next = AVPlayer(url: source)
                    player = next
                    next.play()
                }
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private struct PlayerControls: NSViewRepresentable {
        let player: AVPlayer
        let audio: Bool
        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.controlsStyle = audio ? .inline : .floating
            view.showsFullScreenToggleButton = !audio
            view.player = player
            return view
        }
        func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
    }
}

enum WhatsAppAudio {
    static func playableURL(_ url: URL, audio: Bool) async throws -> URL {
        if try await AVURLAsset(url: url).load(.isPlayable) { return url }
        guard audio else { throw CocoaError(.fileReadCorruptFile) }
        return try await Task.detached(priority: .utility) {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            guard try input.read(upToCount: 4) == Data("OggS".utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            try convert(["-f","m4af","-d","aac",url.path,output.path], output: output)
            return output
        }.value
    }

    static var voiceEncoder: URL? {
        ["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(filePath: $0) }
    }

    static func voiceFile(from source: URL) async throws -> URL {
        guard let encoder = voiceEncoder else { throw CocoaError(.executableNotLoadable) }
        return try await Task.detached(priority: .utility) {
            let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".ogg")
            try convert(["-nostdin","-loglevel","error","-i",source.path,"-vn","-ac","1","-ar","48000","-c:a","libopus","-b:a","32k","-f","ogg",output.path],
                        output: output, executable: encoder)
            return output
        }.value
    }

    static func convert(_ args: [String], output: URL, executable: URL = URL(filePath: "/usr/bin/afconvert")) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: output)
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}
struct WhatsAppVoiceNote: View {
    let submit: (URL) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: AVAudioRecorder?
    @State private var recording = false
    @State private var busy = false
    @State private var file: URL?
    @State private var player: AVAudioPlayer?
    @State private var error: String?
    @State private var visible = true

    var body: some View {
        VStack(alignment: .leading,spacing: 14) {
            Text("Voice message").font(.headline)
            if WhatsAppAudio.voiceEncoder == nil { Text("Voice recording requires FFmpeg in this local build.").font(.caption) }
            if recording {
                TimelineView(.periodic(from: .now,by: 1)) { _ in
                    Text(Duration.seconds(Int(recorder?.currentTime ?? 0)).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))).monospacedDigit()
                }
                Button("Stop recording") { recorder?.stop(); recording = false }
            } else if let file {
                HStack {
                    Button("Listen") { player = try? AVAudioPlayer(contentsOf: file); player?.play() }
                    Button("Record again") { discard() }
                }
            } else {
                Button("Start recording") { Task { await record() } }.disabled(WhatsAppAudio.voiceEncoder == nil)
            }
            if let error { Text(error).font(.caption) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send") {
                    guard let file else { return }
                    player?.stop()
                    busy = true
                    Task {
                        do {
                            let opus = try await WhatsAppAudio.voiceFile(from: file)
                            defer { try? FileManager.default.removeItem(at: opus) }
                            if visible {
                                if await submit(opus) { dismiss() }
                                else { error = "Send unconfirmed. Check the conversation before retrying." }
                            }
                        } catch { self.error = "Couldn’t prepare the voice message. Your recording is still here." }
                        busy = false
                    }
                }.disabled(file == nil || recording)
            }
        }.padding().frame(width: 300).disabled(busy)
        .onDisappear { visible = false; discard() }
    }

    private func record() async {
        busy = true
        defer { busy = false }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            error = "Allow microphone access in System Settings to record a voice message."
            return
        }
        guard visible else { return }
        do {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            file = url
            let next = try AVAudioRecorder(url: url,settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
            guard next.record() else { throw CocoaError(.fileWriteUnknown) }
            recorder = next
            recording = true
            error = nil
        } catch { discard(); self.error = "Couldn’t start recording." }
    }

    private func discard() {
        player?.stop()
        recorder?.stop()
        recording = false
        recorder = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }
}
#endif
