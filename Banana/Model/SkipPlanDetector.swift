#if BANANA_MODULE_PODCASTS
import Foundation
import os

@MainActor
final class SkipPlanDetector: EpisodeSkipPlanBuilding {

    private let log = Logger(subsystem: "com.boris.banana", category: "adskip")

    private var boilerplate: PodcastBoilerplateLibrary
    private var sponsors: PodcastSponsorLibrary
    private let directory: URL
    private let transcripts: TranscriptStore

    init(directory: URL = AppSupport.directory, transcripts: TranscriptStore = .shared) {
        self.directory = directory
        self.transcripts = transcripts
        self.boilerplate = PodcastBoilerplateLibrary.load(from: directory)
        self.sponsors = PodcastSponsorLibrary.load(from: directory)
    }

    func buildPlan(from inputs: SkipPlanInputs) async -> EpisodeSkipPlan? {
        let episodeID = inputs.episode.id
        var findings: [SkipSpan] = []

        if let slots = inputs.declaredSlots, !slots.isEmpty {
            let spans = PodcastAdServerHeaders.spans(fromHeaders: slots.headers)
            if !spans.isEmpty { log.info("[adskip] \(episodeID, privacy: .public): \(spans.count) declared") }
            findings += spans
        }

        if let url = inputs.localAudioURL, let prefix = Self.readPrefix(of: url) {
            let spans = PodcastAudioSeams.spans(in: prefix)
            if !spans.isEmpty { log.info("[adskip] \(episodeID, privacy: .public): \(spans.count) seam") }
            findings += spans
        }

        if let words = inputs.transcript?.words.map({ SpokenWord(text: $0.text, start: $0.start, end: $0.end) }),
           !words.isEmpty {
            learnFromEarlierEpisodes(of: inputs.podcast, excluding: episodeID)

            let corpus = boilerplate[inputs.podcast.id]
            findings += corpus.openingSpans(in: words, episodeID: episodeID)
            findings += sponsors[inputs.podcast.id].spans(in: words, episodeID: episodeID)

            boilerplate.learn(podcastID: inputs.podcast.id, episodeID: episodeID, words: words)
            sponsors.learn(podcastID: inputs.podcast.id, episodeID: episodeID, words: words)
            persistLearnedState()
        }

        guard !findings.isEmpty else { return nil }

        return SkipPlanBuilder.build(episodeID: episodeID,
                                     podcastID: inputs.podcast.id,
                                     findings: findings,
                                     audioDuration: inputs.episode.duration,
                                     audioByteCount: inputs.audioByteCount,
                                     builtAt: Date(),
                                     corrections: WakeCoordinator.shared.skipPlans.corrections)
    }

    private static func readPrefix(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024) else { return nil }

        let scan = PodcastAudioSeams.scan(head)
        let wanted = PodcastAudioSeams.minimumPrefixByteCount(for: scan) ?? (4 * 1024 * 1024)
        guard wanted > head.count else { return head }

        try? handle.seek(toOffset: 0)
        return try? handle.read(upToCount: wanted)
    }

    private func learnFromEarlierEpisodes(of podcast: Podcast, excluding episodeID: String) {
        for episode in podcast.episodes where episode.id != episodeID {
            guard let transcript = transcripts.transcript(for: episode.id), !transcript.words.isEmpty else { continue }
            let words = transcript.words.map { SpokenWord(text: $0.text, start: $0.start, end: $0.end) }
            boilerplate.learn(podcastID: podcast.id, episodeID: episode.id, words: words)
            sponsors.learn(podcastID: podcast.id, episodeID: episode.id, words: words)
        }
    }

    private func persistLearnedState() {
        do {
            try boilerplate.save(to: directory)
            try sponsors.save(to: directory)
        } catch {
            log.error("[adskip] could not persist learned state: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
