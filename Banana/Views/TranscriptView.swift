#if BANANA_MODULE_PODCASTS
import SwiftUI

struct TranscriptView: View {
    let episode: Episode
    var embedded = false
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var downloads: DownloadManager
    @ObservedObject private var coordinator = TranscriptCoordinator.shared
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.dismiss) private var dismiss

    @State private var transcript: Transcript?
    @State private var phrases: [Phrase] = []
    @State private var speakerLabels: [Int: String] = [:]
    @State private var credits: EpisodeCredits?
    @State private var activeWordIndex: Int?
    @State private var activePhraseID: Phrase.ID?

    private var status: TranscriptCoordinator.Status { coordinator.status(for: episode.id) }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack {
                    content
                        .navigationTitle("Transcript")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            SheetClose { dismiss() }
                        }
                }
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 620)
                #endif
            }
        }
        .task {
            updateActiveCursor(for: player.preciseTime())
            await load()
        }
        .task(id: "\(visibility.isActive)-\(player.isPlaying)") {
            guard visibility.isActive, player.isPlaying else { return }
            while !Task.isCancelled {
                updateActiveCursor(for: player.preciseTime())
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .background {
            TranscriptClockObserver(isPlaying: player.isPlaying) { newValue in
                updateActiveCursor(for: newValue)
            }
        }
        .onChange(of: downloads.state(episode.id)) { _, new in
            if new == .downloaded, transcript == nil, case .unavailable = status {
                Task { await load(force: true) }
            }
        }
        .onChange(of: coordinator.status(for: episode.id)) { _, new in
            if case .ready = new, transcript == nil { Task { await showTranscript() } }
        }
    }

    @ViewBuilder private var content: some View {
        if let transcript, !phrases.isEmpty {
            karaoke(transcript)
        } else {
            placeholder
        }
    }

    private func karaoke(_ transcript: Transcript) -> some View {
        ScrollViewReader { proxy in
            GeometryReader { outer in
                ScrollView {
                    if let credits { creditsHeader(credits) }
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(phrases) { phrase in
                            let activeWordInPhrase = phrase.contains(activeWordIndex) ? activeWordIndex : nil
                            let speakerName = phrase.startsTurn ? phrase.speaker.flatMap { speakerLabels[$0] } : nil
                            TranscriptPhraseRow(
                                phrase: phrase,
                                words: transcript.words,
                                speakerName: speakerName,
                                activeWordInPhrase: activeWordInPhrase,
                                embedded: embedded,
                                viewportHeight: outer.size.height,
                                onTap: { player.seek(to: max(0, phrase.start - 0.15)) }
                            )
                            .equatable()
                            .id(phrase.id)
                        }
                    }
                    .padding()
                }
            }
            .onChange(of: activePhraseID) { _, id in
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--transcript-demo") {
                    PlaybackDiagnostics.shared.log("transcript: phrase→\(id.map(String.init) ?? "nil")",
                                                   "clock=\(String(format: "%.1f", player.preciseTime())) word=\(activeWordIndex.map(String.init) ?? "nil")")
                }
                #endif
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: phrasesReady) { _, ready in
                guard ready, let id = activePhraseID else { return }
                proxy.scrollTo(id, anchor: .center)
            }
            .onAppear {
                guard let id = activePhraseID else { return }
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private var phrasesReady: Bool { !phrases.isEmpty }

    private func creditsHeader(_ c: EpisodeCredits) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let host = c.host { creditRow("Host", host) }
            if !c.guests.isEmpty { creditRow("Guests", c.guests.joined(separator: ", ")) }
            if !c.narrators.isEmpty {
                creditRow("Narrators", c.narrators.map { narrator in
                    narrator.role == .primary ? "\(narrator.name) (primary)" : narrator.name
                }.joined(separator: ", "))
            }
            ForEach(c.others, id: \.self) { creditRow("", $0) }
        }
        .font(.footnote)
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .padding([.horizontal, .top])
    }

    private func creditRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !label.isEmpty {
                Text(label).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            }
            Text(value)
            Spacer(minLength: 0)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 16) {
            switch status {
            case .preparing:
                ProgressView()
                Text("Downloading the speech model…").font(.headline)
            case .working(let p):
                ProgressView(value: p) { Text("Transcribing on device…") }
                    .padding(.horizontal, 40)
                if let eta = coordinator.eta(for: episode.id), eta > 5 {
                    Text("\(Int(p * 100))% · about \(Int((eta / 60).rounded())) min left")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
                }
            case .unavailable:
                Image(systemName: "text.badge.xmark").font(.largeTitle).foregroundStyle(.secondary)
                Text("No transcript available").font(.headline)
            case .deferredForPlayback:
                Image(systemName: "moon.zzz").font(.largeTitle).foregroundStyle(.secondary)
                Text("Queued until playback stops").font(.headline)
                Button("Try now") { Task { await load(force: true) } }
                    .buttonStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                Text("Couldn't build a transcript").font(.headline)
                Button("Try again") { Task { await load(force: true) } }
                    .buttonStyle(.secondary)
            default:
                ProgressView("Preparing transcript…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var podcast: Podcast? {
        library.podcasts.first { $0.episodes.contains { $0.id == episode.id } }
    }

    @ViewBuilder private var downloadToTranscribe: some View {
        switch downloads.state(episode.id) {
        case .downloading:
            ProgressView("Downloading\u{2026}")
        case .waitingForWiFi:
            Text("Waiting for Wi-Fi").font(.subheadline).foregroundStyle(.secondary)
        case .downloaded:
            EmptyView()
        default:
            if let podcast {
                Button("Transcribe") {
                    downloads.download(episode, podcast: podcast, allowCellular: NetworkMonitor.shared.isCheap)
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("transcript.download")
            }
        }
    }

    private func updateActiveCursor(for time: TimeInterval) {
        var cursor = TranscriptCursor(wordIndex: activeWordIndex, phraseID: activePhraseID)
        guard cursor.update(for: time, transcript: transcript, phrases: phrases) else { return }
        if activeWordIndex != cursor.wordIndex { activeWordIndex = cursor.wordIndex }
        if activePhraseID != cursor.phraseID { activePhraseID = cursor.phraseID }
    }

    private func load(force: Bool = false) async {
        #if os(iOS)
        if !force,
           episode.availableTranscriptSources.isEmpty,
           !player.isPlaying,
           (episode.duration ?? 0) > 600,
           !TranscriptStore.shared.has(episode.id),
           ContinuedTranscription.start(episode) {
            return
        }
        #endif
        let job = Task { await coordinator.ensureTranscript(for: episode, force: force) }
        let produced = await job.value
        await showTranscript(prefetched: force ? nil : produced)
    }

    private func showTranscript(prefetched: Transcript? = nil) async {
        let result: Transcript?
        if let prefetched {
            result = prefetched
        } else {
            result = await TranscriptStore.shared.transcriptAsync(for: episode.id)
        }
        let words = result?.words ?? []
        let prepared = await Task.detached(priority: .userInitiated) {
            (phrases: Phrase.segment(words), labels: result?.speakerLabels ?? [:])
        }.value
        transcript = result
        speakerLabels = prepared.labels
        phrases = prepared.phrases
        updateActiveCursor(for: player.preciseTime())
        credits = await coordinator.credits(for: episode)
    }
}

private struct TranscriptClockObserver: View {
    @EnvironmentObject var clock: PlaybackClock
    let isPlaying: Bool
    let onTimeChange: (Double) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: clock.time) { _, newValue in
                if !isPlaying {
                    onTimeChange(newValue)
                }
            }
    }
}

private struct TranscriptPhraseRow: View, Equatable {
    let phrase: Phrase
    let words: [TranscriptWord]
    let speakerName: String?
    let activeWordInPhrase: Int?
    let embedded: Bool
    let viewportHeight: CGFloat
    let onTap: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.phrase == rhs.phrase
            && lhs.speakerName == rhs.speakerName
            && lhs.activeWordInPhrase == rhs.activeWordInPhrase
            && lhs.embedded == rhs.embedded
            && lhs.viewportHeight == rhs.viewportHeight
    }

    var body: some View {
        let isActive = activeWordInPhrase != nil
        VStack(alignment: .leading, spacing: 14) {
            if let speakerName {
                Text(speakerName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DS.Palette.accent)
                    .padding(.top, DS.Space.s)
                    .padding(.bottom, -DS.Space.s)
                    .opacity(isActive ? 1 : 0.6)
                    .accessibilityIdentifier("transcript.speaker")
            }
            phraseText
                .font(embedded ? .body : .title3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isActive ? 1 : 0.6)
                .background { activeProbe }
                .onTapGesture(perform: onTap)
        }
    }

    @ViewBuilder private var phraseText: some View {
        if let activeWordInPhrase {
            Text(phrase.attributedText(in: words, activeWord: activeWordInPhrase, accent: DS.Palette.accent))
        } else {
            Text(phrase.text)
        }
    }

    @ViewBuilder private var activeProbe: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--transcript-demo"), activeWordInPhrase != nil {
            GeometryReader { g in
                Color.clear.onAppear {}.onChange(of: g.frame(in: .scrollView).midY) { _, y in
                    let pct = viewportHeight > 0 ? Int(y / viewportHeight * 100) : -1
                    PlaybackDiagnostics.shared.log("transcript: active phrase midY=\(Int(y))",
                                                   "viewport=\(Int(viewportHeight)) (\(pct)% down — 50% is centered)")
                }
            }
        }
        #endif
    }
}
#endif
