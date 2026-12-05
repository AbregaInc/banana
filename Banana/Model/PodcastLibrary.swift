#if BANANA_MODULE_PODCASTS
import SwiftUI
import Foundation
import os

@MainActor
final class PodcastLibrary: ObservableObject {
    private nonisolated static let log = Logger(subsystem: "com.boris.banana", category: "podcastLibrary")

    @Published private(set) var podcasts: [Podcast] = [] { didSet { ownershipRevision &+= 1 } }
    private var ownershipRevision: UInt64 = 0
    private var reservations = EpisodeReservations()

    private func reserveEpisodes(_ episodes: [Episode], for feed: URL) async throws -> (kept: [Episode], claim: EpisodeReservations.Claim) {
        while true {
            try Task.checkCancellation()
            let revision = ownershipRevision
            let snapshot = podcasts
            let available = try await Task.detached(priority: .utility) {
                try EpisodeOwnership.unclaimed(episodes, feedURL: feed, among: snapshot)
            }.value
            if revision == ownershipRevision { return reservations.reserve(available.kept, for: feed) }
        }
    }

    private var catalog: PodcastCatalog?
    @Published var isWorking = false
    @Published var errorMessage: String?

    private var fileURL: URL {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("podcasts.json")
    }

    init() {
        let fileURL = fileURL
        let progressURL = progressURL
        let checkpointURL = checkpointURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let catalogResult: Result<(PodcastCatalog, [Podcast]), Error> = Result {
                let catalog = try PodcastCatalog.open(at: fileURL.deletingLastPathComponent().appendingPathComponent("podcast-catalog.sqlite"))
                return (catalog, try catalog.load(legacyURL: fileURL))
            }
            let stored = (try? Data(contentsOf: progressURL))
                .flatMap { try? JSONDecoder().decode(StoredProgress.self, from: $0) }
            let checkpoint = Self.readCheckpoints(checkpointURL)
            await MainActor.run { [weak self] in self?.finishLoad(catalogResult, stored, checkpoint) }
        }
        LaunchClock.mark("library.init")
    }

    private(set) var isLoaded = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var catalogLoadFailed = false
    private var catalogSaveIsUnsafe = false
    #if PERFORMANCE_TESTING
    private var usesPerformanceCatalogue = false
    #endif
    #if DEBUG
    private var usesPreviewCatalogue = false
    #endif

    private func finishLoad(_ catalogOutcome: Result<(PodcastCatalog, [Podcast]), Error>, _ stored: StoredProgress?,
                            _ checkpoint: [PlayheadCheckpoint]) {
        #if DEBUG
        if usesPreviewCatalogue {
            isLoaded = true
            for waiter in loadWaiters { waiter.resume() }
            loadWaiters.removeAll()
            return
        }
        #endif
        let decoded: [Podcast]
        switch catalogOutcome {
        case let .success((catalog, values)):
            self.catalog = catalog
            decoded = values
        case let .failure(error):
            decoded = []
            catalogLoadFailed = true
            catalogSaveIsUnsafe = true
            errorMessage = "The podcast library could not be opened. Your stored library has been preserved. \(error.localizedDescription)"
            Self.log.error("Catalog load failed: \(error.localizedDescription, privacy: .public)")
        }
        if podcasts.isEmpty {
            podcasts = decoded
        } else if !decoded.isEmpty {
            let existing = Set(podcasts.map(\.id))
            podcasts.append(contentsOf: decoded.filter { !existing.contains($0.id) })
        }
        applyStoredProgress(stored)
        adoptSyncStamps(stored)
        applyCheckpoints(checkpoint)
        isLoaded = true
        LaunchClock.mark("library.loaded")
        for waiter in loadWaiters { waiter.resume() }
        loadWaiters.removeAll()
        if !podcasts.isEmpty && !decoded.isEmpty && podcasts.count != decoded.count {
            save()
        }
    }

    func whenLoaded() async {
        if isLoaded { return }
        await withCheckedContinuation { loadWaiters.append($0) }
    }

    #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
    func injectStress(_ values: [Podcast]) {
        usesPreviewCatalogue = true
        podcasts = values
    }
    #endif

    func podcast(_ id: UUID) -> Podcast? { podcasts.first { $0.id == id } }

    @discardableResult
    func addPodcast(from urlString: String) async -> UUID? {
        await whenLoaded()
        guard !catalogSaveIsUnsafe else { return nil }
        let cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let normalized = cleaned.contains("://") ? cleaned : "https://\(cleaned)"
        guard let url = URL(string: normalized) else {
            errorMessage = "That doesn't look like a valid URL."
            return nil
        }
        if podcasts.contains(where: { $0.feedURL == url }) {
            errorMessage = "You're already subscribed to that feed."
            return nil
        }

        isWorking = true
        defer { isWorking = false }
        do {
            guard case .fresh(let feed, let etag, let lastModified) = try await FeedParser.load(url) else {
                return nil
            }
            let owned = try await reserveEpisodes(feed.episodes, for: url)
            defer { reservations.release(owned.claim) }
            if owned.kept.count < feed.episodes.count { Self.log.notice("subscribe: \(feed.episodes.count - owned.kept.count) episode ids already belong to another show, left out") }
            var podcast = Podcast(
                feedURL: url,
                title: feed.title,
                author: feed.author,
                artworkURL: feed.artworkURL,
                episodes: owned.kept
            )
            podcast.etag = etag
            podcast.lastModified = lastModified
            if let catalog {
                let incoming = podcast
                podcast = try await Task.detached(priority: .utility) { try catalog.stage(incoming) }.value
            }
            if let existing = podcasts.first(where: { $0.feedURL == url }) { return existing.id }
            podcasts.append(podcast)
            save()
            episodesArrived()
            ControlChangeReporter.changed(.show, podcast.id.uuidString)
            return podcast.id
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }

    private static let lastFullRefreshKey = "podcastFeedsRefreshedAt"
    private var refreshingAll = false
    private var suppressFeedErrors = false

    func refreshAllStale(
        staleAfter: TimeInterval = 4 * 3600,
        force: Bool = false,
        allowBackgroundExecution: Bool = false
    ) async {
        guard !refreshingAll else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastFullRefreshKey) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > staleAfter else { return }
        refreshingAll = true
        suppressFeedErrors = !force
        isWorking = true
        defer {
            isWorking = false
            refreshingAll = false
            suppressFeedErrors = false
        }
        var anySucceeded = false
        var pendingUpdates: [FeedUpdate] = []
        var completedSweep = true
        for id in podcasts.map(\.id) {
            #if os(iOS)
            guard allowBackgroundExecution || AppVisibility.shared.isActive else {
                completedSweep = false
                break
            }
            #endif
            switch await refreshOutcome(id, managesWorkingState: false) {
            case .failed:
                break
            case .unchanged:
                anySucceeded = true
            case .changed(let update):
                anySucceeded = true
                pendingUpdates.append(update)
            }
        }
        if applyFeedUpdates(pendingUpdates) { save() }
        if anySucceeded && completedSweep {
            UserDefaults.standard.set(Date(), forKey: Self.lastFullRefreshKey)
        }
    }

    @discardableResult
    func refresh(_ id: UUID) async -> Bool {
        switch await refreshOutcome(id, managesWorkingState: true) {
        case .failed:
            return false
        case .unchanged:
            return true
        case .changed(let update):
            if applyFeedUpdates([update]) { save() }
            return true
        }
    }

    private struct FeedUpdate {
        let claim: EpisodeReservations.Claim
        let id: UUID
        let feed: Podcast
        let etag: String?
        let lastModified: String?
    }

    private enum RefreshOutcome {
        case failed, unchanged, changed(FeedUpdate)
    }

    private func refreshOutcome(
        _ id: UUID,
        managesWorkingState: Bool
    ) async -> RefreshOutcome {
        guard let requested = podcasts.first(where: { $0.id == id }) else { return .failed }
        if managesWorkingState { isWorking = true }
        defer { if managesWorkingState { isWorking = false } }
        do {
            let result = try await FeedParser.load(requested.feedURL,
                                                   etag: requested.etag,
                                                   lastModified: requested.lastModified)
            guard case .fresh(let feed, let etag, let lastModified) = result else {
                return .unchanged
            }
            let owned = try await reserveEpisodes(feed.episodes, for: requested.feedURL)
            var staged = false
            defer { if !staged { reservations.release(owned.claim) } }
            if owned.kept.count < feed.episodes.count { Self.log.notice("refresh: \(feed.episodes.count - owned.kept.count) episode ids already belong to another show, left out") }
            let incoming = Podcast(id: id, feedURL: requested.feedURL, title: feed.title,
                                   author: feed.author, artworkURL: feed.artworkURL, episodes: owned.kept)
            let stored: Podcast
            if let catalog {
                stored = try await Task.detached(priority: .utility) { try catalog.stage(incoming) }.value
            } else { stored = incoming }
            staged = true
            return .changed(FeedUpdate(
                claim: owned.claim, id: id,
                feed: stored,
                etag: etag,
                lastModified: lastModified
            ))
        } catch {
            if !suppressFeedErrors {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            return .failed
        }
    }

    @discardableResult
    private func applyFeedUpdates(_ updates: [FeedUpdate]) -> Bool {
        guard !updates.isEmpty else { return false }
        var updatedPodcasts = podcasts
        var changed = false
        for update in updates {
            defer { reservations.release(update.claim) }
            guard let idx = updatedPodcasts.firstIndex(where: { $0.id == update.id }) else { continue }
            updatedPodcasts[idx].title = update.feed.title
            updatedPodcasts[idx].author = update.feed.author
            updatedPodcasts[idx].artworkURL = update.feed.artworkURL
            updatedPodcasts[idx].adoptEpisodes(from: update.feed)
            updatedPodcasts[idx].etag = update.etag
            updatedPodcasts[idx].lastModified = update.lastModified
            changed = true
        }
        if changed {
            podcasts = updatedPodcasts
            episodesArrived()
        }
        return changed
    }

    func remove(_ id: UUID) {
        guard isLoaded else { return }
        if let podcast = podcasts.first(where: { $0.id == id }) {
            for episode in podcast.episodes {
                TranscriptStore.shared.delete(episode.id)
                TranscriptCoordinator.shared.discardPartial(episode.id)
            }
        }
        if live?.podcastID == id { live = nil }
        let wasSubscribed = podcasts.contains { $0.id == id }
        podcasts.removeAll { $0.id == id }
        save()
        if wasSubscribed { ControlChangeReporter.deleted(.show, id.uuidString) }
    }

    private func settingsChanged(_ id: UUID) {
        ControlChangeReporter.changed(.podcast, id.uuidString)
    }

    var onCloudSettingsApplied: ((_ old: Podcast, _ new: Podcast) -> Void)?
    var onShowsArrivedFromCloud: ((Set<UUID>) -> Void)?
    var onEpisodesArrived: (() -> Void)?

    private func episodesArrived() {
        onEpisodesArrived?()
        SpaceSyncLaunch.replay(types: [PodcastProgressAdapter.type, "podcast.settings"])
    }
    var onShowRemovedFromCloud: ((Podcast) -> Void)?
    fileprivate var showsArrived: Set<UUID> = []
    fileprivate var showsArrivedFlush: Task<Void, Never>?

    func setDirection(_ direction: PlayDirection, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].direction != direction else { return }
        podcasts[idx].direction = direction
        save()
        settingsChanged(id)
    }

    func setSpeed(_ speed: Double, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].speed != speed else { return }
        podcasts[idx].speed = speed
        save()
        settingsChanged(id)
    }

    func setAutoSkipSeconds(_ seconds: Int, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].autoSkipSeconds != max(0, seconds) else { return }
        podcasts[idx].autoSkipSeconds = max(0, seconds)
        save()
        settingsChanged(id)
    }

    func setDownloadRule(_ rule: DownloadRule, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].downloadRule != rule else { return }
        podcasts[idx].downloadRule = rule
        save()
        settingsChanged(id)
    }

    func setSyncToWatch(_ on: Bool, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].syncToWatch != on else { return }
        podcasts[idx].syncToWatch = on
        save()
        settingsChanged(id)
    }

    func setVoiceGenderMuted(_ muted: Bool, gender: VoiceGender, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }),
              podcasts[idx].mutedVoiceGenders.contains(gender) != muted else { return }
        if muted { podcasts[idx].mutedVoiceGenders.insert(gender) }
        else { podcasts[idx].mutedVoiceGenders.remove(gender) }
        save()
        settingsChanged(id)
    }

    func setNarratorMuted(_ muted: Bool, narrator: String, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }),
              podcasts[idx].mutedNarrators.contains(narrator) != muted else { return }
        if muted { podcasts[idx].mutedNarrators.insert(narrator) }
        else { podcasts[idx].mutedNarrators.remove(narrator) }
        save()
        settingsChanged(id)
    }

    func setAutomaticAdSkip(_ enabled: Bool?, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].skipsAdsAutomatically != enabled else { return }
        podcasts[idx].skipsAdsAutomatically = enabled
        save()
        settingsChanged(id)
    }

    func setWatchAudioQuality(_ quality: WatchAudioQuality?, for id: UUID) {
        guard let idx = podcasts.firstIndex(where: { $0.id == id }), podcasts[idx].watchAudioQuality != quality else { return }
        podcasts[idx].watchAudioQuality = quality
        save()
        settingsChanged(id)
    }

    private struct LiveProgress: Sendable {
        var podcastID: UUID
        var episodeID: String
        var position: Double
        var at: Date
    }
    private var live: LiveProgress?

    private var remoteBatchDepth = 0
    private var deferredProgressSave = false
    private var deferredCurrentChanged = false
    private var deferredCompletions: [UUID: [String]] = [:]
    private var remoteBatchOwnerIndex: [String: Int]?

    func applyingRemoteBatch(_ body: () -> Void) {
        remoteBatchDepth += 1
        if remoteBatchDepth == 1 {
            commitLiveProgress()
            var owner: [String: Int] = [:]
            for (i, p) in podcasts.enumerated() {
                for e in p.episodes { owner[e.id] = i }
                for id in p.positions.keys { owner[id] = i }
                for id in p.completed { owner[id] = i }
            }
            remoteBatchOwnerIndex = owner
        }
        body()
        remoteBatchDepth -= 1
        if remoteBatchDepth == 0 {
            remoteBatchOwnerIndex = nil
            if deferredProgressSave { deferredProgressSave = false; saveProgress() }
            if deferredCurrentChanged { deferredCurrentChanged = false; onCurrentEpisodeChanged?() }
            let completions = deferredCompletions
            deferredCompletions = [:]
            for (podcastID, episodeIDs) in completions { announceCompleted(podcastID: podcastID, episodeIDs: episodeIDs) }
        }
    }

    private func announceCompleted(podcastID: UUID, episodeIDs: [String]) {
        NotificationCenter.default.post(
            name: .podcastEpisodesCompleted,
            object: nil,
            userInfo: ["podcastID": podcastID, "episodeIDs": episodeIDs])
    }

    func updateProgress(podcastID: UUID, episodeID: String, position: Double) {
        let now = Date()
        live = LiveProgress(podcastID: podcastID, episodeID: episodeID, position: position, at: now)
        stampProgress(episodeID, now)
        pendingCloudPush.insert(episodeID)
    }

    func commitLiveProgress() {
        guard let live else { return }
        guard let idx = podcasts.firstIndex(where: { $0.id == live.podcastID }) else {
            self.live = nil
            return
        }
        podcasts[idx].currentEpisodeID = live.episodeID
        podcasts[idx].positions[live.episodeID] = live.position
        podcasts[idx].lastPlayedAt = live.at
        self.live = nil
    }

    func markCompleted(podcastID: UUID, episodeID: String) {
        markCompleted(podcastID: podcastID, episodeIDs: [episodeID])
    }

    func markCompleted(podcastID: UUID, episodeIDs: [String]) {
        commitLiveProgress()
        guard let idx = podcasts.firstIndex(where: { $0.id == podcastID }) else { return }
        var podcast = podcasts[idx]
        for id in episodeIDs {
            podcast.completed.insert(id)
            podcast.positions[id] = nil
            noteLocalProgress(id)
            pendingCloudPush.insert(id)
        }
        podcasts[idx] = podcast
        saveProgress()
        announceCompleted(podcastID: podcastID, episodeIDs: episodeIDs)
    }

    func markUnplayed(podcastID: UUID, episodeID: String) {
        markUnplayed(podcastID: podcastID, episodeIDs: [episodeID])
    }

    func markUnplayed(podcastID: UUID, episodeIDs: [String], restoring positions: [String: Double] = [:]) {
        commitLiveProgress()
        guard let idx = podcasts.firstIndex(where: { $0.id == podcastID }) else { return }
        for id in episodeIDs {
            podcasts[idx].completed.remove(id)
            if let position = positions[id] { podcasts[idx].positions[id] = position }
            noteLocalProgress(id)
            pendingCloudPush.insert(id)
        }
        saveProgress()
    }

    private var progressSyncedAt: [String: Date] = [:]

    func progressStamp(for episodeID: String) -> Date? { progressSyncedAt[episodeID] }

    weak var player: PlayerController?

    var onCurrentEpisodeChanged: (() -> Void)?

    func resumeTarget() -> (episodeID: String, at: Date)? {
        podcasts
            .compactMap { podcast -> (String, Date)? in
                guard let id = podcast.currentEpisodeID,
                      podcast.episode(id) != nil,
                      !podcast.completed.contains(id),
                      let at = podcast.lastPlayedAt else { return nil }
                return (id, at)
            }
            .max { $0.1 < $1.1 }
            .map { (episodeID: $0.0, at: $0.1) }
    }

    func remoteReportShouldTakeCurrent(episodeID: String, at: Date) -> Bool {
        let loaded = player?.currentEpisode?.id
        let playingSomethingElse = (player?.isPlaying ?? false) && loaded != episodeID
        guard !playingSomethingElse else { return false }
        guard let loaded, loaded != episodeID else { return true }
        return at > (progressStamp(for: loaded) ?? .distantPast)
    }

    private func stampProgress(_ episodeID: String, _ at: Date) {
        progressSyncedAt[episodeID] = at
    }

    func noteLocalProgress(_ episodeID: String) { stampProgress(episodeID, Date()) }

    private var pendingCloudPush: Set<String> = []

    @discardableResult
    func applyRemoteProgress(episodeID: String, position: Double, completed: Bool,
                             at rawAt: Date, makeCurrent: Bool = true, pushToCloud: Bool = true) -> Bool {
        if remoteBatchDepth == 0 { commitLiveProgress() }
        let idx: Int?
        if let remoteBatchOwnerIndex {
            idx = remoteBatchOwnerIndex[episodeID]
        } else {
            idx = podcasts.firstIndex(where: {
                $0.episode(episodeID) != nil || $0.positions[episodeID] != nil || $0.completed.contains(episodeID)
            })
        }
        guard let idx else { return false }
        if PlaybackSyncClock.isSkewed(rawAt) {
            Log.sync.notice("phone: remote stamp for \(episodeID, privacy: .public) is in the future — clock skew, clamping")
        }
        let at = PlaybackSyncClock.received(rawAt)
        if let prev = progressSyncedAt[episodeID] {
            if ProgressTie.isTie(prev, at) {
                let local = ProgressTie.Copy(completed: podcasts[idx].completed.contains(episodeID),
                                             position: podcasts[idx].positions[episodeID])
                guard ProgressTie.beats(.init(completed: completed, position: position), local) else { return false }
            } else if prev > at {
                return false
            }
        }
        stampProgress(episodeID, at)
        if completed {
            let newlyFinished = podcasts[idx].completed.insert(episodeID).inserted
            podcasts[idx].positions[episodeID] = nil
            if podcasts[idx].currentEpisodeID == episodeID { podcasts[idx].currentEpisodeID = nil }
            if newlyFinished {
                let podcastID = podcasts[idx].id
                if remoteBatchDepth > 0 { deferredCompletions[podcastID, default: []].append(episodeID) }
                else { announceCompleted(podcastID: podcastID, episodeIDs: [episodeID]) }
            }
        } else {
            podcasts[idx].completed.remove(episodeID)
            podcasts[idx].positions[episodeID] = position
            if makeCurrent, (podcasts[idx].lastPlayedAt ?? .distantPast) < at {
                podcasts[idx].currentEpisodeID = episodeID
                podcasts[idx].lastPlayedAt = at
            }
        }
        if pushToCloud { pendingCloudPush.insert(episodeID) }
        if remoteBatchDepth > 0 { deferredProgressSave = true } else { saveProgress() }
        if remoteBatchDepth > 0 { deferredCurrentChanged = true } else { onCurrentEpisodeChanged?() }
        return true
    }

    struct ProgressValue { var position: Double; var completed: Bool; var updatedAt: Date }

    func progressValue(episodeID: String) -> ProgressValue? {
        if let live, live.episodeID == episodeID {
            return ProgressValue(position: live.position, completed: false, updatedAt: live.at)
        }
        for p in podcasts {
            if p.completed.contains(episodeID) {
                return ProgressValue(position: 0, completed: true,
                                     updatedAt: progressSyncedAt[episodeID] ?? p.lastPlayedAt ?? Date())
            }
            if let pos = p.positions[episodeID] {
                return ProgressValue(position: pos, completed: false,
                                     updatedAt: progressSyncedAt[episodeID] ?? p.lastPlayedAt ?? Date())
            }
        }
        return nil
    }

    func knowsEpisode(_ id: String) -> Bool {
        if let remoteBatchOwnerIndex { return remoteBatchOwnerIndex[id] != nil }
        return podcasts.contains { $0.episode(id) != nil || $0.positions[id] != nil || $0.completed.contains(id) }
    }

    func knownEpisodeIDs() -> Set<String> {
        var ids = Set<String>()
        for p in podcasts {
            for e in p.episodes { ids.insert(e.id) }
            ids.formUnion(p.positions.keys)
            ids.formUnion(p.completed)
        }
        return ids
    }

    func allProgressEpisodeIDs() -> [String] {
        var ids = Set<String>()
        for p in podcasts { ids.formUnion(p.positions.keys); ids.formUnion(p.completed) }
        if let live { ids.insert(live.episodeID) }
        return Array(ids)
    }

    func localWinsTie(episodeID: String, position: Double, completed: Bool, at rawAt: Date) -> Bool {
        guard let prev = progressSyncedAt[episodeID],
              ProgressTie.isTie(prev, PlaybackSyncClock.received(rawAt)),
              let podcast = podcasts.first(where: {
                  $0.episode(episodeID) != nil || $0.positions[episodeID] != nil || $0.completed.contains(episodeID)
              }) else { return false }
        let local = ProgressTie.Copy(completed: podcast.completed.contains(episodeID),
                                     position: podcast.positions[episodeID])
        return ProgressTie.beats(local, .init(completed: completed, position: position))
    }

    @discardableResult
    func applyCloudProgress(episodeID: String, position: Double, completed: Bool, at: Date) -> Bool {
        applyRemoteProgress(
            episodeID: episodeID, position: position, completed: completed, at: at,
            makeCurrent: remoteReportShouldTakeCurrent(episodeID: episodeID, at: at),
            pushToCloud: false)
    }

    private func flushCloudPush() {
        guard !pendingCloudPush.isEmpty else { return }
        let ids = Array(pendingCloudPush)
        pendingCloudPush.removeAll()
        SyncReport.changed(PodcastProgressAdapter.type, ids)
    }

    func nextInPool(_ ids: [UUID]) -> (episode: Episode, podcast: Podcast)? {
        for id in ids {
            guard let p = podcast(id), let ep = p.nextEpisode(voiceOf: NarratorVoiceStore.shared.lookup()),
                  !p.completed.contains(ep.id) else { continue }
            return (ep, p)
        }
        return nil
    }

    @discardableResult
    func saveLiveProgressCheckpoint(enqueueCloud: Bool = false) -> Bool {
        #if PERFORMANCE_TESTING
        guard !usesPerformanceCatalogue else { return true }
        #endif
        guard let live else { return true }
        let checkpoint = PlayheadCheckpoint(
            podcastID: live.podcastID,
            episodeID: live.episodeID,
            position: live.position,
            at: live.at)
        progressCheckpoints[checkpoint.episodeID] = checkpoint
        do { try writeCheckpoints() } catch { return false }
        if enqueueCloud { flushCloudPush() }
        return true
    }

    func saveProgressSnapshot() { saveProgress() }

    func savePlaybackTransition() {
        guard live != nil else { return }
        guard saveLiveProgressCheckpoint(enqueueCloud: true) else {
            saveProgress()
            return
        }
        compactPlaybackProgress()
    }

    #if DEBUG
    func injectSampleForPreview() {
        let episodeCount: Int? = ProcessInfo.processInfo.arguments.contains("--shell-long-feed") ? 40 : nil
        let previousIDs = Dictionary(podcasts.map { ($0.feedURL, $0.id) }, uniquingKeysWith: { first, _ in first })
        usesPreviewCatalogue = true
        struct PreviewShow {
            let title: String
            let author: String
            let artworkAsset: String
            let episodes: [String]
            let unplayed: Int
        }
        let shows = [
            PreviewShow(
                title: "Acquired",
                author: "Ben Gilbert and David Rosenthal",
                artworkAsset: "acquired",
                episodes: [
                    "The Complete History & Strategy of Costco",
                    "Microsoft Volume II",
                    "Rolex: Timeless Excellence",
                    "The Mars Inc. Story",
                ],
                unplayed: 1),
            PreviewShow(
                title: "ACQ2",
                author: "Ben Gilbert and David Rosenthal",
                artworkAsset: "acq2",
                episodes: [
                    "Building an Enduring Franchise",
                    "The Business of Winning",
                    "Scaling Past the First Product",
                ],
                unplayed: 2),
            PreviewShow(
                title: "Complex Systems",
                author: "Patrick McKenzie (patio11)",
                artworkAsset: "complex-systems",
                episodes: [
                    "How money actually moves between banks",
                    "The infrastructure behind boring magic",
                    "Reading the fine print, professionally",
                ],
                unplayed: 1),
            PreviewShow(
                title: "Gamecraft",
                author: "Mitch Lasky and Blake Robbins",
                artworkAsset: "gamecraft",
                episodes: [
                    "The Rise of Live Services",
                    "Distribution Is Destiny",
                    "Platforms, Stores, and Power",
                ],
                unplayed: 2),
            PreviewShow(
                title: "Stepchange",
                author: "Ben Shwab Eidelson and Anay Shah",
                artworkAsset: "step-change",
                episodes: [
                    "Solar's Exponential Decade",
                    "Batteries: The Grid's New Backbone",
                ],
                unplayed: 1),
            PreviewShow(
                title: "Get Sleepy",
                author: "Slumber Studios",
                artworkAsset: "get-sleepy",
                episodes: [
                    "The Lighthouse by the Bay",
                    "A Slow Train Through the Alps",
                    "The Night Gardener",
                ],
                unplayed: 1),
        ]
        podcasts = shows.enumerated().map { index, show in
            let artworkURL = URL(
                string: "https://preview.banana.invalid/artwork/\(show.artworkAsset).jpg")!
            if let asset = Bundle.main.url(
                    forResource: show.artworkAsset, withExtension: "jpg"),
               let data = try? Data(contentsOf: asset) {
                ImageCache.shared.injectPreviewOriginal(data, for: artworkURL)
            }
            let titles = episodeCount.map { count in
                (0..<max(1, count)).map { i in
                    show.episodes[i % show.episodes.count] + (i >= show.episodes.count ? " · \(i + 1)" : "")
                }
            } ?? show.episodes
            let episodes = titles.enumerated().map { episodeIndex, episodeTitle in
                var episode = Episode(
                    id: "preview-\(index)-\(episodeIndex)",
                    title: episodeTitle,
                    audioURL: URL(
                        string: "https://preview.banana.invalid/audio/\(index)-\(episodeIndex).m4a")!,
                    pubDate: Date().addingTimeInterval(
                        Double(-(episodeIndex * 6 + index + 1)) * 86_400),
                    duration: [3_900, 2_400, 5_100, 1_800][episodeIndex % 4]
                )
                episode.summary = "<p>\(episodeTitle) — the full story, from the founding to today.</p>"
                    + "<p>Sponsored by <a href=\"https://example.com/offer\">Example</a>.</p>"
                    + "<ul><li>00:00 Intro</li><li>12:30 The early years</li><li>41:05 What came next</li></ul>"
                return episode
            }
            let feedURL = URL(string: "https://preview.banana.invalid/feed/\(show.artworkAsset).xml")!
            var podcast = Podcast(
                id: previousIDs[feedURL] ?? UUID(),
                feedURL: feedURL,
                title: show.title,
                author: show.author,
                artworkURL: artworkURL,
                episodes: episodes
            )
            podcast.completed = episodeCount == nil ? Set(episodes.dropFirst(show.unplayed).map(\.id)) : []
            return podcast
        }
        isLoaded = true
    }

    func debugSeed(_ seeded: [Podcast]) {
        podcasts = seeded
        save()
    }
    func debugCatalogueURL() -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("podcast-catalog.sqlite")
    }
    func debugProgressURL() -> URL { progressURL }
    func debugWaitForProgressCompaction() async {
        while let compactingProgress { await compactingProgress.value }
    }
    #endif

    #if PERFORMANCE_TESTING
    func installPerformanceFixture(_ seeded: [Podcast]) {
        usesPerformanceCatalogue = true
        live = nil
        podcasts = seeded
    }
    #endif

    private var progressURL: URL {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("progress.json")
    }

    private var checkpointURL: URL {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("live-progress.json")
    }

    private struct PlayheadCheckpoint: Codable, Sendable {
        var podcastID: UUID
        var episodeID: String
        var position: Double
        var at: Date
    }

    private var progressCheckpoints: [String: PlayheadCheckpoint] = [:]
    private var progressEpoch = 0
    private var compactingProgress: Task<Void, Never>?
    private var wantsProgressCompaction = false

    nonisolated private static func readCheckpoints(_ url: URL) -> [PlayheadCheckpoint] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        if let checkpoints = try? decoder.decode([PlayheadCheckpoint].self, from: data) { return checkpoints }
        return (try? decoder.decode(PlayheadCheckpoint.self, from: data)).map { [$0] } ?? []
    }

    private func applyCheckpoints(_ checkpoints: [PlayheadCheckpoint]) {
        progressCheckpoints.removeAll(keepingCapacity: true)
        for checkpoint in checkpoints.sorted(by: { $0.at < $1.at }) {
            applyCheckpoint(checkpoint)
            progressCheckpoints[checkpoint.episodeID] = checkpoint
        }
    }

    private func writeCheckpoints() throws {
        if let one = progressCheckpoints.values.first, progressCheckpoints.count == 1 {
            try JSONEncoder().encode(one).write(to: checkpointURL, options: .atomic)
        } else if progressCheckpoints.isEmpty {
            if FileManager.default.fileExists(atPath: checkpointURL.path) {
                try FileManager.default.removeItem(at: checkpointURL)
            }
        } else {
            try JSONEncoder().encode(Array(progressCheckpoints.values)).write(to: checkpointURL, options: .atomic)
        }
    }

    private struct StoredProgress: Codable {
        var positions: [String: [String: Double]] = [:]
        var completed: [String: [String]] = [:]
        var currentEpisodeID: [String: String] = [:]
        var lastPlayedAt: [String: Date] = [:]
        var syncedAt: [String: Date]?
    }

    private func applyStoredProgress(_ stored: StoredProgress?) {
        guard let stored else { return }
        for i in podcasts.indices {
            let key = podcasts[i].id.uuidString
            if let positions = stored.positions[key] { podcasts[i].positions = positions }
            if let completed = stored.completed[key] { podcasts[i].completed = Set(completed) }
            if let current = stored.currentEpisodeID[key] { podcasts[i].currentEpisodeID = current }
            if let played = stored.lastPlayedAt[key] { podcasts[i].lastPlayedAt = played }
        }
    }

    private func applyCheckpoint(_ checkpoint: PlayheadCheckpoint) {
        guard let idx = podcasts.firstIndex(where: {
            $0.id == checkpoint.podcastID
                && $0.episode(checkpoint.episodeID) != nil
        }) else { return }
        let fullStamp = progressSyncedAt[checkpoint.episodeID] ?? .distantPast
        guard checkpoint.at > fullStamp else { return }
        podcasts[idx].positions[checkpoint.episodeID] = checkpoint.position
        if (podcasts[idx].lastPlayedAt ?? .distantPast) <= checkpoint.at {
            podcasts[idx].currentEpisodeID = checkpoint.episodeID
            podcasts[idx].lastPlayedAt = checkpoint.at
        }
        progressSyncedAt[checkpoint.episodeID] = checkpoint.at
        pendingCloudPush.insert(checkpoint.episodeID)
    }

    private var stampMigrationPendingCleanup = false

    private func adoptSyncStamps(_ stored: StoredProgress?) {
        if let synced = stored?.syncedAt {
            progressSyncedAt = synced
        } else {
            progressSyncedAt = (UserDefaults.standard.dictionary(forKey: "progressSyncedAt") as? [String: Double] ?? [:])
                .mapValues { Date(timeIntervalSince1970: $0) }
            stampMigrationPendingCleanup = !progressSyncedAt.isEmpty
        }
    }

    func clearProgressForAccountChange() {
        live = nil
        for index in podcasts.indices {
            podcasts[index].positions = [:]
            podcasts[index].completed = []
            podcasts[index].currentEpisodeID = nil
            podcasts[index].lastPlayedAt = nil
        }
        progressSyncedAt = [:]
        pendingCloudPush.removeAll()
        saveProgress(reporting: false)
    }

    private func saveProgress(reporting: Bool = true) {
        #if PERFORMANCE_TESTING
        guard !usesPerformanceCatalogue else { return }
        #endif
        guard !catalogLoadFailed else {
            Self.log.fault("saveProgress() refused: podcasts.json failed to decode this launch, so an empty catalogue isn't trustworthy — writing now would overwrite a perfectly valid progress.json with emptiness derived from the broken catalogue. The original catalog files have been preserved.")
            return
        }
        let sp = Signpost.begin("saveProgress")
        defer { Signpost.end(sp) }
        progressEpoch += 1
        let stored = Self.makeProgress(progressEntries(), live: live, stamps: progressSyncedAt)
        guard let data = try? JSONEncoder().encode(stored) else { return }
        do {
            try data.write(to: progressURL, options: .atomic)
            progressCheckpoints.removeAll(keepingCapacity: true)
            try? writeCheckpoints()
            if stampMigrationPendingCleanup {
                UserDefaults.standard.removeObject(forKey: "progressSyncedAt")
                stampMigrationPendingCleanup = false
            }
        } catch {}
        guard reporting else { return }
        flushCloudPush()
    }

    private struct ProgressEntry: Sendable {
        var key: String
        var positions: [String: Double]
        var completed: Set<String>
        var current: String?
        var played: Date?
    }

    private func progressEntries() -> [ProgressEntry] {
        podcasts.map {
            ProgressEntry(key: $0.id.uuidString, positions: $0.positions, completed: $0.completed,
                          current: $0.currentEpisodeID, played: $0.lastPlayedAt)
        }
    }

    nonisolated private static func makeProgress(_ entries: [ProgressEntry], live: LiveProgress?,
                                                 stamps: [String: Date]) -> StoredProgress {
        var stored = StoredProgress()
        var known = Set<String>()
        for entry in entries {
            stored.positions[entry.key] = entry.positions
            stored.completed[entry.key] = Array(entry.completed)
            stored.currentEpisodeID[entry.key] = entry.current
            stored.lastPlayedAt[entry.key] = entry.played
            known.formUnion(entry.positions.keys)
            known.formUnion(entry.completed)
        }
        if let live {
            let key = live.podcastID.uuidString
            stored.positions[key, default: [:]][live.episodeID] = live.position
            stored.currentEpisodeID[key] = live.episodeID
            stored.lastPlayedAt[key] = live.at
            known.insert(live.episodeID)
        }
        stored.syncedAt = stamps.filter { known.contains($0.key) }
        return stored
    }

    private func compactPlaybackProgress() {
        #if PERFORMANCE_TESTING
        guard !usesPerformanceCatalogue else { return }
        #endif
        guard isLoaded, !catalogLoadFailed else { return }
        guard compactingProgress == nil else { wantsProgressCompaction = true; return }
        let epoch = progressEpoch
        let entries = progressEntries(), live = live, stamps = progressSyncedAt
        let included = progressCheckpoints
        let destination = progressURL
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".progress-\(UUID().uuidString)")
        compactingProgress = Task { [weak self] in
            let prepared = await Task.detached(priority: .utility) {
                do {
                    let stored = Self.makeProgress(entries, live: live, stamps: stamps)
                    try JSONEncoder().encode(stored).write(to: staged)
                    return true
                } catch { return false }
            }.value
            defer {
                try? FileManager.default.removeItem(at: staged)
                if let self {
                    self.compactingProgress = nil
                    if self.wantsProgressCompaction {
                        self.wantsProgressCompaction = false
                        self.compactPlaybackProgress()
                    }
                }
            }
            guard let self, prepared, self.progressEpoch == epoch, !self.catalogLoadFailed else { return }
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try FileManager.default.moveItem(at: staged, to: destination)
                }
                for (id, checkpoint) in included where self.progressCheckpoints[id]?.at == checkpoint.at {
                    self.progressCheckpoints[id] = nil
                }
                try self.writeCheckpoints()
            } catch {
                Self.log.error("Playback progress compaction could not finish: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func save() {
        #if PERFORMANCE_TESTING
        guard !usesPerformanceCatalogue else { return }
        #endif
        guard !catalogSaveIsUnsafe else {
            Self.log.fault("save() refused: the catalog failed to open or migrate. Existing files were preserved.")
            return
        }
        #if DEBUG
        guard !usesPreviewCatalogue else { return }
        #endif
        guard let catalog else { return }
        do {
            let persisted = try catalog.save(podcasts)
            if podcasts != persisted { podcasts = persisted }
            Task.detached(priority: .utility) { try? catalog.reclaimRetiredSnapshots() }
            saveProgress()
        } catch {
            errorMessage = "The podcast library could not be saved. \(error.localizedDescription)"
        }
    }
}

extension Notification.Name {
    static let podcastEpisodesCompleted = Notification.Name("banana.podcast.episodesCompleted")
}

extension PodcastLibrary: CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        guard isLoaded else { return [:] }
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        for podcast in podcasts {
            switch kind {
            case .show: items[podcast.id.uuidString] = try? encoder.encode(PodcastSubscription(podcast))
            case .podcast: items[podcast.id.uuidString] = try? encoder.encode(PodcastSettings(podcast))
            default: break
            }
        }
        return items
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        guard isLoaded, let uuid = UUID(uuidString: id) else { return isLoaded }
        switch kind {
        case .show: return applyCloudShow(uuid, item: item)
        case .podcast: return applyCloudSettings(uuid, item: item)
        default: return true
        }
    }

    private func applyCloudShow(_ id: UUID, item: Data?) -> Bool {
        guard let item else {
            guard let podcast = podcasts.first(where: { $0.id == id }) else { return true }
            remove(id)
            onShowRemovedFromCloud?(podcast)
            return true
        }
        guard let subscription = try? JSONDecoder().decode(PodcastSubscription.self, from: item) else { return true }
        if podcasts.contains(where: { $0.id == id }) { return true }
        if podcasts.contains(where: { $0.feedURL == subscription.feedURL }) { return true }
        podcasts.append(subscription.podcast(id: id))
        save()
        noteShowArrived(id)
        return true
    }

    private func applyCloudSettings(_ id: UUID, item: Data?) -> Bool {
        guard let item else { return true }
        guard let index = podcasts.firstIndex(where: { $0.id == id }) else { return false }
        guard let settings = try? JSONDecoder().decode(PodcastSettings.self, from: item) else { return true }
        let old = podcasts[index]
        let new = settings.applied(to: old)
        guard new != old else { return true }
        podcasts[index] = new
        save()
        onCloudSettingsApplied?(old, new)
        return true
    }

    private func noteShowArrived(_ id: UUID) {
        showsArrived.insert(id)
        showsArrivedFlush?.cancel()
        showsArrivedFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            let ids = self.showsArrived
            self.showsArrived.removeAll()
            self.onShowsArrivedFromCloud?(ids)
        }
    }
}

extension PodcastLibrary: ProgressSyncSource {
    func syncProgressEpisodeIDs() -> [String] { allProgressEpisodeIDs() }

    func syncProgress(_ episodeID: String) -> EpisodeProgressRecord? {
        guard let value = progressValue(episodeID: episodeID) else { return nil }
        let stamp: Date?
        if let live, live.episodeID == episodeID {
            stamp = live.at
        } else {
            stamp = progressSyncedAt[episodeID]
                ?? podcasts.first(where: { $0.positions[episodeID] != nil || $0.completed.contains(episodeID) })?.lastPlayedAt
        }
        return EpisodeProgressRecord(position: value.completed ? 0 : value.position, completed: value.completed, updatedAt: stamp)
    }

    func applySyncedProgress(_ episodeID: String, _ progress: EpisodeProgressRecord) -> Bool {
        applyCloudProgress(episodeID: episodeID, position: progress.position, completed: progress.completed,
                           at: progress.updatedAt ?? .distantPast)
    }

    func applyingSyncedBatch(_ body: () -> Void) { applyingRemoteBatch(body) }
}
#endif
