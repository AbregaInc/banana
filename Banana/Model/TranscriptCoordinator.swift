#if BANANA_MODULE_PODCASTS
import Foundation
import Combine
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

@MainActor
final class TranscriptCoordinator: ObservableObject {
    static let shared = TranscriptCoordinator()

    static let overnightTaskID = "com.boris.banana.transcribe.overnight"

    enum Status: Equatable {
        case idle
        case preparing
        case working(Double)
        case ready
        case unavailable
        case deferredForPlayback
        case failed
    }

    @Published private(set) var status: [String: Status] = [:]

    weak var library: PodcastLibrary?
    weak var downloads: DownloadManager?
    var diarizer: Diarizer { SpeakerLabelling.diarizer }

    private var inFlight: Set<String> = []
    private var startedAt: [String: Date] = [:]
    private var publisherAttempted: Set<String> = []
    private var creditsInFlight: [String: Task<CreditsExtractor.Outcome, Never>] = [:]
    private var creditsUnavailableThisSession: Set<String> = []
    #if os(macOS)
    private var macBatchTask: Task<Void, Never>?
    #endif

    var powerSummary: String { inFlight.isEmpty ? "idle" : "\(inFlight.count)active" }

    private init() {
        sweepOrphanedSegments()
    }

    private func sweepOrphanedSegments() {
        Task.detached(priority: .utility) {
            let tmp = FileManager.default.temporaryDirectory
            let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
            for name in names where name.hasPrefix("seg-") && name.hasSuffix(".caf") {
                try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
            }
        }
    }

    private static let failCountsKey = "transcribeFailCounts"
    private static let maxFailures = 3

    private var failCounts: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Self.failCountsKey) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.failCountsKey) }
    }

    private func noteFailure(_ id: String) {
        var counts = failCounts
        counts[id, default: 0] += 1
        failCounts = counts
        if counts[id, default: 0] >= Self.maxFailures {
            clearPartial(id)
            Log.wake.error("transcribe: \(id, privacy: .public) failed \(Self.maxFailures) times — parked (delete/re-download to retry)")
        }
    }

    private func isParked(_ id: String) -> Bool { failCounts[id, default: 0] >= Self.maxFailures }

    func discardPartial(_ episodeID: String) {
        clearPartial(episodeID)
        var counts = failCounts
        if counts.removeValue(forKey: episodeID) != nil { failCounts = counts }
    }

    func eta(for episodeID: String) -> TimeInterval? {
        guard case .working(let p) = status(for: episodeID), p > 0.02,
              let started = startedAt[episodeID] else { return nil }
        let elapsed = Date().timeIntervalSince(started)
        return max(0, elapsed / p - elapsed)
    }

    func status(for episodeID: String) -> Status {
        if TranscriptStore.shared.has(episodeID) { return .ready }
        return status[episodeID] ?? .idle
    }

    @discardableResult
    func ensureTranscript(for episode: Episode, force: Bool = false,
                          keepAwake: Bool = true) async -> Transcript? {
        let id = episode.id
        let existing = force ? nil : await TranscriptStore.shared.transcriptAsync(for: id)
        if let existing,
           existing.source == .feed
                || episode.availableTranscriptSources.isEmpty
                || publisherAttempted.contains(id) {
            status[id] = .ready
            return existing
        }
        guard !Task.isCancelled, !inFlight.contains(id) else { return nil }
        inFlight.insert(id)
        let power = PowerTrace.begin("transcription")
        defer {
            inFlight.remove(id)
            PowerTrace.end(power)
            if Task.isCancelled, status[id] != .ready { status[id] = .idle }
        }
        status[id] = .working(0)

        for source in episode.availableTranscriptSources {
            guard !Task.isCancelled else { return nil }
            if let payload = await TranscriptionService.feedTranscript(from: source),
               !payload.words.isEmpty, !Task.isCancelled {
                let transcript = await finalize(
                    episodeID: id, words: payload.words, source: .feed,
                    speakerNames: payload.speakerNames)
                if !Task.isCancelled { _ = await credits(for: episode) }
                status[id] = .ready
                return transcript
            }
        }
        guard !Task.isCancelled else { return nil }
        if !episode.availableTranscriptSources.isEmpty { publisherAttempted.insert(id) }
        if let existing {
            status[id] = .ready
            return existing
        }

        let engine = LocalTranscriptionEngine.selected
        let engineAvailable = engine == .parakeet
            ? TranscriptionService.parakeetAvailable : TranscriptionService.onDeviceAvailable
        if #available(iOS 26, *), engineAvailable,
           let fileURL = downloads?.localURL(for: id) {
            if WakeCoordinator.shared.player.isPlaying {
                status[id] = .deferredForPlayback
                scheduleOvernight()
                return nil
            }

            #if os(iOS)
            if keepAwake {
                KeepAwake.acquire()
                let job = Task { await self.transcribeLocal(episode, fileURL: fileURL, engine: engine) }
                let assertion = AppBackgroundTask(named: "transcribe") { job.cancel() }
                defer { assertion.end(); KeepAwake.release() }
                return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            }
            #endif
            return await transcribeLocal(episode, fileURL: fileURL, engine: engine)
        }
        status[id] = .unavailable
        return nil
    }

    @available(iOS 26, *)
    private func transcribeLocal(_ episode: Episode, fileURL: URL, engine: LocalTranscriptionEngine) async -> Transcript? {
        let id = episode.id
        startedAt[id] = Date()
        defer { startedAt[id] = nil }
        let podcast = library?.podcasts.first { $0.episode(id) != nil }
        #if BANANA_FEATURE_VOICE
        let boostTerms = VoiceVocabulary.shared.podcastBoostTerms(
            podcastTitle: podcast?.title,
            author: podcast?.author,
            episodeTitle: episode.title,
            summary: episode.summary
        )
        #else
        let boostTerms: [String] = []
        #endif

        do {
            if engine == .parakeet {
                let stageHandler: @Sendable (TranscriptionService.Stage) -> Void = { [weak self] stage in
                    Task { @MainActor in
                        switch stage {
                        case .installingModel: self?.status[id] = .preparing
                        case .transcribing(let progress): self?.status[id] = .working(progress)
                        }
                    }
                }
                let rawWords = try await TranscriptionService.transcribeParakeet(
                    fileURL: fileURL,
                    vocabularyTerms: boostTerms,
                    stage: stageHandler
                )
                try Task.checkCancellation()
                #if BANANA_FEATURE_VOICE
                let corrected = VoiceVocabulary.correct(words: rawWords, terms: boostTerms)
                #else
                let corrected = rawWords
                #endif
                let transcript = await finalize(
                    episodeID: id, words: corrected, source: .parakeet, audio: fileURL)
                if !Task.isCancelled { _ = await credits(for: episode) }
                clearPartial(id)
                if failCounts[id] != nil { discardPartial(id) }
                status[id] = .ready
                return transcript
            }

            let rawWords = try await transcribeResumable(
                id: id,
                fileURL: fileURL,
                contextualStrings: Array(boostTerms.prefix(90))
            )
            try Task.checkCancellation()
            #if BANANA_FEATURE_VOICE
            let corrected = VoiceVocabulary.correct(words: rawWords, terms: boostTerms)
            #else
            let corrected = rawWords
            #endif
            let transcript = await finalize(episodeID: id, words: corrected, source: .onDevice, audio: fileURL)
            if !Task.isCancelled { _ = await credits(for: episode) }
            clearPartial(id)
            if failCounts[id] != nil { discardPartial(id) }
            status[id] = .ready
            return transcript
        } catch {
            if Task.isCancelled || error is CancellationError { status[id] = .idle; return nil }
            Log.wake.error("transcribe FAILED for \(id, privacy: .public) — \(String(describing: error), privacy: .public)")
            noteFailure(id)
            status[id] = .failed
            return nil
        }
    }

    private struct Partial: Codable {
        var words: [TranscriptWord]
    }

    private nonisolated static let rewindSeconds = 10.0

    @available(iOS 26, *)
    private func transcribeResumable(
        id: String,
        fileURL: URL,
        contextualStrings: [String] = []
    ) async throws -> [TranscriptWord] {
        try Task.checkCancellation()
        let total = TranscriptionService.duration(of: fileURL)
        guard total > 0 else { return [] }

        var kept: [TranscriptWord] = await withCheckedContinuation { continuation in
            Self.partialIO.async { continuation.resume(returning: Self.loadPartialWords(id)) }
        }
        try Task.checkCancellation()
        let savedThrough = kept.last?.end ?? -.infinity
        var startAt = 0.0
        if let last = kept.last?.end {
            startAt = max(0, last - Self.rewindSeconds)
            kept.removeAll { $0.end > startAt }
            Log.wake.notice("transcribe: resuming \(id, privacy: .public) at \(Int(startAt))s of \(Int(total))s")
        }
        guard startAt < total - 0.5 else { return kept }

        let base = kept
        let work = Task.detached(priority: .utility) { () -> [TranscriptWord] in
            func checkpoint(after end: Double) -> @Sendable ([TranscriptWord]) -> Void {
                { words in Self.appendPartial(id, newWords: words.filter { $0.end > end }) }
            }

            if startAt <= 0.01 {
                let stageHandler: @Sendable (TranscriptionService.Stage) -> Void = { [weak self] stage in
                    Task { @MainActor in
                        switch stage {
                        case .installingModel: self?.status[id] = .preparing
                        case .transcribing(let progress):
                            self?.status[id] = .working(progress * 0.9)
                        }
                    }
                }
                return try await TranscriptionService.transcribeOnDevice(
                    fileURL: fileURL,
                    contextualStrings: contextualStrings,
                    stage: stageHandler,
                    checkpoint: checkpoint(after: savedThrough))
            }

            let maxSlice = 30.0 * 60.0
            var produced: [TranscriptWord] = []
            var cursor = startAt
            var firstSlice = true

            while cursor < total - 0.5 {
                try Task.checkCancellation()
                let sliceStart = firstSlice ? cursor : max(startAt, cursor - Self.rewindSeconds)
                let sliceEnd = min(total, sliceStart + maxSlice)
                let durableEnd = firstSlice ? savedThrough : (produced.last?.end ?? base.last?.end ?? -.infinity)

                if !firstSlice {
                    produced.removeAll { $0.end > sliceStart }
                }

                let stageHandler: @Sendable (TranscriptionService.Stage) -> Void = { [weak self] stage in
                    Task { @MainActor in
                        switch stage {
                        case .installingModel:
                            self?.status[id] = .preparing
                        case .transcribing(let progress):
                            let absolute = (sliceStart + progress * (sliceEnd - sliceStart)) / total
                            self?.status[id] = .working(absolute * 0.9)
                        }
                    }
                }
                let words = try await TranscriptionService.transcribeSegment(
                    fileURL: fileURL,
                    startSeconds: sliceStart,
                    seconds: sliceEnd - sliceStart,
                    priority: .utility,
                    retention: .processLifetime,
                    contextualStrings: contextualStrings,
                    stage: stageHandler,
                    checkpoint: checkpoint(after: durableEnd))
                produced.append(contentsOf: words)
                Self.replacePartial(id, with: base + produced)
                cursor = sliceEnd
                firstSlice = false
            }
            return produced
        }

        let words = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        return base + words
    }

    private nonisolated static let partialsDir: URL = {
        let dir = AppSupport.directory
            .appendingPathComponent("Transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private nonisolated static func partialURL(_ id: String) -> URL {
        Self.partialsDir.appendingPathComponent("partial-\(id.replacingOccurrences(of: "/", with: "_")).json")
    }
    private nonisolated static let partialIO =
        DispatchQueue(label: "com.boris.banana.partialio", qos: .utility)

    private nonisolated static func partialNDJSONURL(_ id: String) -> URL {
        Self.partialsDir.appendingPathComponent("partial-\(id.replacingOccurrences(of: "/", with: "_")).ndjson")
    }

    private nonisolated static func loadPartialWords(_ id: String) -> [TranscriptWord] {
        if let data = try? Data(contentsOf: Self.partialNDJSONURL(id)) {
            let decoder = JSONDecoder()
            return data.split(separator: 0x0A).compactMap { try? decoder.decode(TranscriptWord.self, from: $0) }
        }
        if let data = try? Data(contentsOf: partialURL(id)),
           let legacy = try? JSONDecoder().decode(Partial.self, from: data) {
            writeReplacement(id, words: legacy.words)
            return legacy.words
        }
        return []
    }

    private nonisolated static func replacePartial(_ id: String, with words: [TranscriptWord]) {
        partialIO.async { writeReplacement(id, words: words) }
    }

    private nonisolated static func writeReplacement(_ id: String, words: [TranscriptWord]) {
        let url = partialNDJSONURL(id)
        var data = Data()
        let encoder = JSONEncoder()
        do {
            for word in words {
                data.append(try encoder.encode(word))
                data.append(0x0A)
            }
            try data.write(to: url, options: .atomic)
            try? FileManager.default.removeItem(at: partialURL(id))
        } catch {
            Log.wake.error("Could not replace transcription checkpoint: \(error.localizedDescription)")
        }
    }

    private nonisolated static func appendPartial(_ id: String, newWords: [TranscriptWord]) {
        guard !newWords.isEmpty else { return }
        let url = partialNDJSONURL(id)
        Self.partialIO.async {
            var data = Data()
            let encoder = JSONEncoder()
            for word in newWords {
                guard let line = try? encoder.encode(word) else { continue }
                data.append(line)
                data.append(0x0A)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else if !FileManager.default.fileExists(atPath: partialURL(id).path) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func clearPartial(_ id: String) {
        let ndjsonURL = Self.partialNDJSONURL(id)
        let legacyURL = Self.partialURL(id)
        Self.partialIO.async {
            try? FileManager.default.removeItem(at: ndjsonURL)
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }

    private func finalize(episodeID: String, words: [TranscriptWord],
                          source: Transcript.Source, audio: URL? = nil,
                          speakerNames: [Int: String] = [:]) async -> Transcript {
        var labelled = words
        if !Task.isCancelled, diarizer.isAvailable, let audio, let turns = try? await diarizer.diarize(fileURL: audio, progress: nil) {
            labelled = Diarization.label(words, with: turns)
        }
        let transcript = Transcript(
            episodeID: episodeID, source: source, words: labelled,
            speakerNames: speakerNames)
        let winner = await TranscriptStore.shared.saveAsync(transcript)
        return winner
    }

    func credits(for episode: Episode) async -> EpisodeCredits? {
        let id = episode.id
        if let cached = CreditsCache.load(id) { return cached.isEmpty ? nil : cached }
        if creditsUnavailableThisSession.contains(id) { return nil }
        if let inFlight = creditsInFlight[id] {
            let outcome = await inFlight.value
            guard case .credits(let credits) = outcome else { return nil }
            return (credits?.isEmpty ?? true) ? nil : credits
        }
        guard CreditsExtractor.available, let notes = episode.summary, !notes.isEmpty else { return nil }
        let title = episode.title
        let task = Task<CreditsExtractor.Outcome, Never> { @MainActor [weak self] in
            defer { self?.creditsInFlight[id] = nil }
            let outcome = await CreditsExtractor.extract(title: title, showNotes: notes)
            switch outcome {
            case .credits(let credits):
                if let credits { CreditsCache.save(id, credits) }
            case .permanentlyUnavailable:
                self?.creditsUnavailableThisSession.insert(id)
            }
            return outcome
        }
        creditsInFlight[id] = task
        let outcome = await task.value
        guard case .credits(let credits) = outcome else { return nil }
        return (credits?.isEmpty ?? true) ? nil : credits
    }

    private static let streamedKey = "transcribeAfterStreamedListen"

    func noteStreamedListen(_ episodeID: String) {
        guard !TranscriptStore.shared.has(episodeID) else { return }
        var pending = Set(UserDefaults.standard.stringArray(forKey: Self.streamedKey) ?? [])
        guard pending.insert(episodeID).inserted else { return }
        UserDefaults.standard.set(Array(pending), forKey: Self.streamedKey)
    }

    private func fetchStreamedEpisodesForNextBatch() {
        var pending = Set(UserDefaults.standard.stringArray(forKey: Self.streamedKey) ?? [])
        guard !pending.isEmpty, let library, let downloads else { return }
        for podcast in library.podcasts {
            for episode in podcast.episodes where pending.contains(episode.id) {
                if TranscriptStore.shared.has(episode.id) || downloads.isDownloaded(episode.id) {
                    pending.remove(episode.id)
                    continue
                }
                guard !isParked(episode.id) else { pending.remove(episode.id); continue }
                downloads.downloadForTranscription(episode, podcast: podcast)
            }
        }
        UserDefaults.standard.set(Array(pending), forKey: Self.streamedKey)
    }

#if os(iOS)
    func registerBackgroundTasks() {
        library = WakeCoordinator.shared.library
        downloads = WakeCoordinator.shared.downloads

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.overnightTaskID, using: nil) { [weak self] task in
            guard let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            let worker = Task { @MainActor in await self?.runOvernight(task) }
            task.expirationHandler = { worker.cancel() }
        }

    }

    func scheduleOvernight() {
        let request = BGProcessingTaskRequest(identifier: Self.overnightTaskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        do {
            try BGTaskScheduler.shared.submit(request)
            Log.wake.notice("overnight transcribe: scheduled")
        } catch {
            Log.wake.error("overnight transcribe: submit FAILED — \(error.localizedDescription, privacy: .public)")
        }
    }

    func pendingEpisodes() -> [Episode] {
        guard let library, let downloads else {
            Log.wake.error("overnight transcribe: no library/downloads wired")
            return []
        }
        return library.podcasts.lazy.flatMap(\.episodes)
            .filter { downloads.isDownloaded($0.id) && !TranscriptStore.shared.has($0.id) && !self.isParked($0.id) }
            .sorted { ($0.duration ?? .greatestFiniteMagnitude) < ($1.duration ?? .greatestFiniteMagnitude) }
    }

    private func runOvernight(_ task: BGProcessingTask) async {
        scheduleOvernight()

        defer { task.expirationHandler = nil }

        guard #available(iOS 26, *), TranscriptionService.onDeviceAvailable else {
            task.setTaskCompleted(success: false); return
        }
        guard !WakeCoordinator.shared.player.isPlaying else {
            Log.wake.notice("overnight transcribe: deferred because audio is playing")
            task.setTaskCompleted(success: false)
            return
        }

        fetchStreamedEpisodesForNextBatch()
        for episode in pendingEpisodes() {
            guard !Task.isCancelled else { break }
            guard await ensureTranscript(for: episode, keepAwake: false) != nil, !Task.isCancelled else { continue }
            if let podcast = library?.podcasts.first(where: { p in p.episodes.contains { $0.id == episode.id } }) {
                WakeCoordinator.shared.skipPlans.requestBuild(
                    episode: episode, podcast: podcast, reason: "transcript")
            }
        }
        task.setTaskCompleted(success: !Task.isCancelled)
    }
#else
    func registerBackgroundTasks() {}
    func scheduleOvernight() {
        guard LocalTranscriptionEngine.selected == .parakeet,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              macBatchTask == nil else { return }
        macBatchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.library?.whenLoaded()
            self.fetchStreamedEpisodesForNextBatch()
            guard !WakeCoordinator.shared.player.isPlaying else {
                self.macBatchTask = nil
                return
            }
            guard let library = self.library, let downloads = self.downloads else {
                self.macBatchTask = nil
                return
            }
            let episodes = library.podcasts.lazy.flatMap(\.episodes)
                .filter {
                    downloads.isDownloaded($0.id)
                        && !TranscriptStore.shared.has($0.id)
                        && !self.isParked($0.id)
                }
                .sorted {
                    ($0.duration ?? .greatestFiniteMagnitude)
                        < ($1.duration ?? .greatestFiniteMagnitude)
                }
            for episode in episodes where !Task.isCancelled {
                guard !ProcessInfo.processInfo.isLowPowerModeEnabled,
                      !WakeCoordinator.shared.player.isPlaying else { break }
                _ = await self.ensureTranscript(for: episode, keepAwake: false)
            }
            self.macBatchTask = nil
        }
    }
#endif
}

private enum CreditsCache {
    private static let dir: URL = {
        let d = AppSupport.directory
            .appendingPathComponent("Credits", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private static func url(_ id: String) -> URL {
        dir.appendingPathComponent("\(id.replacingOccurrences(of: "/", with: "_")).json")
    }
    static func load(_ id: String) -> EpisodeCredits? {
        guard let data = try? Data(contentsOf: url(id)) else { return nil }
        return try? JSONDecoder().decode(EpisodeCredits.self, from: data)
    }
    static func save(_ id: String, _ credits: EpisodeCredits) {
        if let data = try? JSONEncoder().encode(credits) { try? data.write(to: url(id), options: .atomic) }
    }
}
#endif
