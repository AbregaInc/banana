#if BANANA_MODULE_PODCASTS
import Foundation
import os

struct SkipPlanInputs {
    var episode: Episode
    var podcast: Podcast
    var localAudioURL: URL?
    var audioByteCount: Int64?
    var declaredSlots: DeclaredAdSlots?
    var transcript: Transcript?
}

@MainActor
protocol EpisodeSkipPlanBuilding {
    func buildPlan(from inputs: SkipPlanInputs) async -> EpisodeSkipPlan?
}

struct NoSkipPlanBuilder: EpisodeSkipPlanBuilding {
    func buildPlan(from inputs: SkipPlanInputs) async -> EpisodeSkipPlan? { nil }
}

@MainActor
final class SkipPlanService: ObservableObject {
    private static let log = Logger(subsystem: "com.boris.banana", category: "adskip")

    let store: SkipPlanStore

    var builder: any EpisodeSkipPlanBuilding = SkipPlanDetector()

    weak var library: PodcastLibrary?
    weak var downloads: DownloadManager?

    var onPlanReady: ((String) -> Void)?

    var onPlanShareable: ((String) -> Void)?

    private var buildsInFlight: Set<String> = []
    private var probed: Set<String> = []

    init(store: SkipPlanStore? = nil) {
        self.store = store ?? SkipPlanStore()
    }

    var corrections: SkipCorrectionBook { store.corrections }

    func audioByteCount(for episodeID: String) -> Int64? {
        if let url = downloads?.localURL(for: episodeID),
           let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64 {
            return size
        }
        return store.declaredSlots(for: episodeID)?.byteCount
    }

    func plan(for episodeID: String) -> EpisodeSkipPlan? {
        store.plan(for: episodeID, audioByteCount: audioByteCount(for: episodeID))
    }

    func forget(episodeID: String) {
        store.forgetPlan(for: episodeID)
    }

    func retiredDetectors(forShow podcastID: UUID) -> [SkipSource] {
        store.retiredDetectors(forShow: podcastID)
    }

    func recordCorrection(for span: SkipSpan, podcastID: UUID) {
        store.recordCorrection(for: span, podcastID: podcastID)
        objectWillChange.send()
    }

    func recordWatchCorrection(episodeID: String, spanID: String) {
        guard let plan = store.record(for: episodeID)?.plan,
              let span = plan.spans.first(where: { $0.id == spanID }) else { return }
        recordCorrection(for: span, podcastID: plan.podcastID)
    }

    func adopt(_ slots: DeclaredAdSlots, episode: Episode?, podcast: Podcast?) {
        store.store(slots)
        guard let episode, let podcast else { return }
        requestBuild(episode: episode, podcast: podcast, reason: "declared slots")
    }

    func prefetchDeclaredSlots(episode: Episode, podcast: Podcast) {
        probeStream(episode: episode, podcast: podcast)
    }

    func probeStream(episode: Episode, podcast: Podcast, freshOnly: Bool = false) {
        if freshOnly, let existing = store.declaredSlots(for: episode.id),
           !existing.isFresh(at: Date()) {
            probed.remove(episode.id)
            store.forgetDeclaredSlots(for: episode.id)
        }
        guard !probed.contains(episode.id) else { return }
        guard store.declaredSlots(for: episode.id) == nil else { return }
        probed.insert(episode.id)
        let episodeID = episode.id
        let url = episode.audioURL
        Task { @MainActor [weak self] in
            guard let slots = await Self.probe(episodeID: episodeID, url: url) else { return }
            guard let self else { return }
            Self.log.notice("stream headers captured for \(episodeID, privacy: .public): \(slots.headers.count, privacy: .public) ad header(s)")
            self.adopt(slots, episode: episode, podcast: podcast)
        }
    }

    private nonisolated static func probe(episodeID: String, url: URL) async -> DeclaredAdSlots? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode < 400 else { return nil }
        let declaredLength = http.expectedContentLength
        let byteCount: Int64? = declaredLength > 0 ? Int64(declaredLength) : nil
        let slots = DeclaredAdSlots.capture(
            episodeID: episodeID, headers: http.allHeaderFields, byteCount: byteCount)
        return slots.isEmpty && byteCount == nil ? nil : slots
    }

    func requestBuild(episode: Episode, podcast: Podcast, reason: String) {
        guard !buildsInFlight.contains(episode.id) else { return }

        let byteCount = audioByteCount(for: episode.id)
        let localURL = downloads?.localURL(for: episode.id)
        let declared = store.declaredSlots(for: episode.id)
        let transcript = TranscriptStore.shared.has(episode.id)

        if let existing = store.record(for: episode.id),
           existing.plan.isValid(forByteCount: byteCount),
           !existing.improvedBy(transcript: transcript,
                                declaredSlots: declared != nil,
                                localAudio: localURL != nil) {
            return
        }

        buildsInFlight.insert(episode.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.buildsInFlight.remove(episode.id) }
            let inputs = SkipPlanInputs(
                episode: episode,
                podcast: podcast,
                localAudioURL: localURL,
                audioByteCount: byteCount,
                declaredSlots: declared,
                transcript: transcript
                    ? await TranscriptStore.shared.localTranscriptAsync(for: episode.id)
                    : nil)
            guard var built = await self.builder.buildPlan(from: inputs) else { return }
            if built.audioByteCount == nil { built.audioByteCount = byteCount }
            if built.builtAt == nil { built.builtAt = Date() }
            self.store.store(StoredSkipPlan(
                plan: built,
                usedTranscript: inputs.transcript != nil,
                usedDeclaredSlots: inputs.declaredSlots != nil,
                usedLocalAudio: inputs.localAudioURL != nil))
            let automatic = built.automaticSpans.count
            Self.log.notice("plan built for \(episode.id, privacy: .public) (\(reason, privacy: .public)): \(built.spans.count, privacy: .public) span(s), \(automatic, privacy: .public) automatic")
            self.onPlanReady?(episode.id)
            self.onPlanShareable?(episode.id)
        }
    }

    func watchPayload(for episodeID: String) -> Data? {
        guard let plan = store.record(for: episodeID)?.plan else { return nil }
        var trimmed = store.corrections.applied(to: plan)
        trimmed.spans = trimmed.automaticSpans
        trimmed.audioByteCount = nil
        guard !trimmed.spans.isEmpty else { return nil }
        return try? JSONEncoder().encode(trimmed)
    }

    func pruneToLibrary() {
        guard let library else { return }
        let known = Set(library.podcasts.lazy.flatMap(\.episodes).map(\.id))
        guard !known.isEmpty else { return }
        store.prune(keeping: known)
    }
}
#endif
