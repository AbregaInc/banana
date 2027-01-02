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
    @State private var poster: CGImage?
    @State private var durationText: String?
    @State private var loading = false
    @State private var failed = false
    @State private var request: UUID?
    @Environment(\.colorScheme) private var colorScheme

    private var document: Bool { message.MediaType == "document" }
    private var audio: Bool { message.MediaType == "audio" }
    private var video: Bool { message.MediaType == "video" || message.MediaType == "gif" }
    private var title: String {
        if document { return message.Filename.flatMap { $0.isEmpty ? nil : $0 } ?? "Document" }
        return audio ? "Voice message" : "Video"
    }
    private var fileExtensionLabel: String {
        let ext = (message.Filename.map { URL(filePath: $0).pathExtension } ?? "").uppercased()
        return ext.isEmpty ? "FILE" : ext
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let player {
                Group {
                    if audio { AudioControls(player: player) }
                    else { PlayerControls(player: player).frame(height: 170).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                }
                .frame(idealWidth: 240, maxWidth: 290)
                .onDisappear { player.pause() }
            } else if document {
                Button { request = UUID() } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07))
                                .frame(width: 36, height: 36)
                            if loading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: failed ? "arrow.clockwise" : "doc.fill")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(DS.Palette.quietText)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failed ? "Retry \(title)" : title)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(fileExtensionLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.Palette.quietText)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(8)
                    .frame(minWidth: 200, maxWidth: 280, alignment: .leading)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(loading)
            } else if audio {
                Button { request = UUID() } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(WhatsAppTheme.sendButtonFill(colorScheme))
                                .frame(width: 30, height: 30)
                            if loading {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: failed ? "arrow.clockwise" : "play.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: failed ? 0 : 1)
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 2) {
                                ForEach(0..<18, id: \.self) { bar in
                                    let heights: [CGFloat] = [6, 10, 14, 8, 16, 12, 18, 10, 7, 15, 13, 9, 17, 11, 8, 14, 10, 6]
                                    Capsule()
                                        .fill(Color.primary.opacity(0.28))
                                        .frame(width: 2.5, height: heights[bar % heights.count])
                                }
                            }
                            Text(failed ? "Retry voice message" : (durationText ?? "Voice message"))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(DS.Palette.quietText)
                        }
                    }
                    .padding(.vertical, 2)
                    .frame(minWidth: 200, maxWidth: 260, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(loading)
            } else {
                Button { request = UUID() } label: {
                    ZStack {
                        if let poster {
                            Image(poster, scale: 2, label: Text("Video"))
                                .resizable()
                                .scaledToFill()
                                .frame(width: 240, height: 150)
                                .clipped()
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.black.opacity(colorScheme == .dark ? 0.45 : 0.12))
                                .frame(width: 240, height: 140)
                        }
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.55))
                                .frame(width: 44, height: 44)
                            if loading {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: failed ? "arrow.clockwise" : "play.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .offset(x: failed ? 0 : 1.5)
                            }
                        }
                        if let durationText {
                            Text(durationText)
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                .padding(8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                }
                .buttonStyle(.plain)
                .disabled(loading)
                .task(id: message.id) {
                    guard video, poster == nil, let local = message.BananaMediaFile,
                          FileManager.default.fileExists(atPath: local) else { return }
                    let url = URL(filePath: local)
                    let asset = AVURLAsset(url: url)
                    if let secs = try? await asset.load(.duration).seconds, secs.isFinite, secs > 0 {
                        durationText = Duration.seconds(Int(secs.rounded())).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
                    }
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 480, height: 320)
                    if let cg = try? await generator.image(at: .zero).image {
                        poster = cg
                    }
                }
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

    private struct AudioControls: View {
        let player: AVPlayer
        @State private var seconds = 0.0
        @State private var duration = 0.0
        @State private var observer: Any?
        @State private var scrubbing = false
        @State private var playing = false
        @State private var rate: Float = 1.0
        @Environment(\.colorScheme) private var colorScheme

        private var speedLabel: String {
            rate == 1.0 ? "1×" : (rate == 1.5 ? "1.5×" : "2×")
        }

        private func cycleRate() {
            rate = rate == 1.0 ? 1.5 : (rate == 1.5 ? 2.0 : 1.0)
            if playing { player.rate = rate }
        }

        var body: some View {
            HStack(spacing: 8) {
                Button {
                    if playing { player.pause() }
                    else {
                        if duration > 0 && seconds >= duration - 0.1 { player.seek(to: .zero) }
                        player.playImmediately(atRate: rate)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(WhatsAppTheme.sendButtonFill(colorScheme))
                            .frame(width: 28, height: 28)
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: playing ? 0 : 1)
                    }
                }
                .buttonStyle(.plain).accessibilityLabel(playing ? "Pause audio" : "Play audio")
                VStack(alignment: .leading, spacing: 2) {
                    Slider(value: Binding(get: { min(seconds, max(duration, 0.1)) }, set: { value in
                        seconds = value
                        if !scrubbing { player.seek(to: CMTime(seconds: value, preferredTimescale: 600)) }
                    }), in: 0...max(duration, 0.1)) { editing in
                        scrubbing = editing
                        if !editing { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
                    }
                    .controlSize(.mini).disabled(duration <= 0).accessibilityLabel("Playback position")
                    HStack {
                        Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
                        Spacer(minLength: 4)
                        if duration > 0 {
                            Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
                        }
                    }
                    .font(.caption2).monospacedDigit().foregroundStyle(DS.Palette.quietText)
                }
                Button(action: cycleRate) {
                    Text(speedLabel)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback speed \(speedLabel)")
            }
            .onReceive(player.publisher(for: \.timeControlStatus)) { playing = $0 != .paused }
            .task {
                guard let item = player.currentItem, let length = try? await item.asset.load(.duration).seconds,
                      !Task.isCancelled, length.isFinite, length > 0 else { return }
                duration = length
            }
            .onAppear {
                observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { time in
                    MainActor.assumeIsolated {
                        if !scrubbing, time.seconds.isFinite { seconds = max(0, time.seconds) }
                    }
                }
            }
            .onDisappear {
                if let observer { player.removeTimeObserver(observer); self.observer = nil }
            }
        }
    }

    private struct PlayerControls: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.controlsStyle = .floating
            view.showsFullScreenToggleButton = true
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
            try convert(["-f","m4af","-d","aac",url.path(percentEncoded: false),output.path(percentEncoded: false)], output: output)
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
            try convert(["-nostdin","-loglevel","error","-i",source.path(percentEncoded: false),"-vn","-ac","1","-ar","48000","-c:a","libopus","-b:a","32k","-f","ogg",output.path(percentEncoded: false)],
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
        VStack(spacing: 0) {
            HStack {
                Text("Voice Message")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 48)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if WhatsAppAudio.voiceEncoder == nil {
                    Text("Voice recording isn’t available on this Mac.")
                        .font(.callout)
                        .foregroundStyle(DS.Palette.quietText)
                } else if recording {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(DS.Palette.danger)
                            .frame(width: 10, height: 10)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(Duration.seconds(Int(recorder?.currentTime ?? 0)).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                        }
                        Spacer()
                        Button("Stop") { recorder?.stop(); recording = false }
                            .buttonStyle(.secondary)
                    }
                } else if let file {
                    HStack(spacing: 10) {
                        Button {
                            player = try? AVAudioPlayer(contentsOf: file)
                            player?.play()
                        } label: {
                            Label("Listen", systemImage: "play.fill")
                        }
                        .buttonStyle(.secondary)
                        Button("Record Again") { discard() }
                            .buttonStyle(.secondary)
                    }
                } else {
                    Button {
                        Task { await record() }
                    } label: {
                        Label("Start Recording", systemImage: "mic.fill")
                    }
                    .buttonStyle(.secondary)
                }
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(DS.Palette.danger)
                }
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            MacSheetFooter {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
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
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(file == nil || recording)
            }
        }
        .frame(width: 360)
        .disabled(busy)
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
