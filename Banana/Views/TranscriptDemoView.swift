#if BANANA_MODULE_PODCASTS
#if DEBUG && os(iOS)
import SwiftUI

struct TranscriptDemoView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var downloads: DownloadManager

    private static let episodeID = "transcript-demo-episode"

    @State private var showSheet = false

    var body: some View {
        Color(uiColor: .systemBackground)
            .task { start(); try? await Task.sleep(for: .seconds(1)); showSheet = true }
            .sheet(isPresented: $showSheet) { TranscriptView(episode: demoEpisode) }
    }

    private var demoEpisode: Episode {
        Episode(id: Self.episodeID, title: "Transcript Demo",
                audioURL: URL(string: "https://example.com/demo.m4a")!, pubDate: Date(), duration: 1049)
    }

    private func start() {
        let args = ProcessInfo.processInfo.arguments
        let flag = args.firstIndex(of: "--transcript-demo") ?? args.firstIndex(of: "--voicenote-demo")
        guard let i = flag, i + 1 < args.count else { return }
        let raw = args[i + 1]
        let audio: URL = raw.hasPrefix("/")
            ? URL(filePath: raw)
            : FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appending(path: (raw as NSString).lastPathComponent)
        PlaybackDiagnostics.shared.log("transcript-demo: audio",
                                       "\(audio.path(percentEncoded: false)) exists=\(FileManager.default.fileExists(atPath: audio.path(percentEncoded: false)))")

        let rate = 2.7
        let count = Int(1049 * rate)
        let sentences = [
            "The thing people underestimate is how much of this was decided before anyone wrote a line of code.",
            "You had a team that had shipped together twice already, so they skipped the arguments most groups spend a year having.",
            "And that turns out to matter more than the technology choice, which is the part everyone wants to talk about.",
            "By the time the first version went out, the interesting decisions were eighteen months behind them.",
            "What shipped was almost boring, and that was the point.",
            "Everything surprising had already happened in the room where they decided what not to build.",
        ].map { $0.split(separator: " ").map(String.init) }

        let twoVoices = ProcessInfo.processInfo.arguments.contains("--transcript-speakers")
        var words: [TranscriptWord] = []
        var n = 0
        var s = 0
        while n < count {
            let sentence = sentences[s % sentences.count]
            for (i, word) in sentence.enumerated() where n < count {
                let t = Double(n) / rate
                let token = (i == sentence.count - 1) ? word : word
                words.append(TranscriptWord(text: token, start: t, end: t + 0.3,
                                            speaker: twoVoices ? (s / 2) % 2 : nil))
                n += 1
            }
            s += 1
        }
        TranscriptStore.shared.save(Transcript(episodeID: Self.episodeID, source: .onDevice, words: words,
                                               speakerNames: twoVoices ? [0: "Maya Chen"] : [:]))

        _ = downloads.debugRegisterDownload(episodeID: Self.episodeID, file: audio)

        var podcast = Podcast(feedURL: URL(string: "https://example.com/feed")!, title: "Demo Feed")
        podcast.id = UUID(uuidString: "00000000-0000-0000-0000-0000000000DE")!
        podcast.episodes = [demoEpisode]
        player.play(demoEpisode, in: podcast)

        if ProcessInfo.processInfo.arguments.contains("--voicenote-demo") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                VoiceNoteStore.shared.player = player
                player.setPlaying(true, reason: "voicenote-demo: ensure playing")
                try? await Task.sleep(for: .seconds(1))
                let wasPlaying = player.isPlaying
                VoiceNoteStore.shared.beginCapture(kind: .podcastCapture)
                PlaybackDiagnostics.shared.log("voicenote-demo: wasPlaying before capture", "\(wasPlaying), duringCapture=\(player.isPlaying)")
                PlaybackDiagnostics.shared.log("voicenote-demo: began capture", "playerPlaying=\(player.isPlaying)")
                try? await Task.sleep(for: .seconds(4))
                VoiceNoteStore.shared.finishCapture()
                try? await Task.sleep(for: .seconds(1))
                let n = VoiceNoteStore.shared.notes.first
                PlaybackDiagnostics.shared.log("voicenote-demo: finished",
                    "notes=\(VoiceNoteStore.shared.notes.count) resumed=\(player.isPlaying) ctx=\(n?.context?.anchorLine ?? "nil") reminder=\(n?.reminderID ?? "nil")")
            }
        }
        player.seek(to: 520)
        player.setPlaying(false, reason: "demo: isolate initial scroll")
        PlaybackDiagnostics.shared.log("transcript-demo: seeded \(words.count) words, PAUSED @520s", "")
    }
}
#endif
#endif
