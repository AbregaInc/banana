#if BANANA_MODULE_PODCASTS
import Foundation
import SwiftUI
import MultipeerConnectivity
import CryptoKit

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    enum State: Equatable {
        case none
        case waitingForWiFi
        case downloading(Double)
        case downloaded
        case failed
    }

    @Published private(set) var states: [String: State] = [:]

    @MainActor
    final class ProgressTicker: ObservableObject {
        @Published fileprivate(set) var fractions: [String: Double] = [:]
    }
    let progressTicker = ProgressTicker()

    weak var connectivity: PhoneConnectivity?
    var onPeerSettings: ((Data) -> Void)? {
        didSet {
            PodcastPeerTransfer.shared.onSettingsReceived = { [weak self] data in
                self?.onPeerSettings?(data)
            }
        }
    }

    func broadcastPeerSettings(_ data: Data) {
        PodcastPeerTransfer.shared.broadcastSettings(data)
    }

    static var peerPairingToken: String { PodcastPeerTransfer.loadGroupToken() }

    static func setPeerPairingToken(_ token: String) {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        UserDefaults.standard.set(cleaned, forKey: PodcastPeerTransfer.tokenOverrideKey)
    }
    weak var library: PodcastLibrary?
    weak var settings: AppSettings?
    weak var skipPlans: SkipPlanService?

    @Published private(set) var catalogRevision = 0
    var downloadedEpisodeIDs: Set<String> { Set(index.keys) }
    private var index: [String: String] = [:] {
        didSet { if oldValue != index { catalogRevision &+= 1 } }
    }
    private var manualDownloads: Set<String> = []
    private var transferred: Set<String> = []
    private var taskEpisode: [Int: String] = [:]
    private var taskPodcast: [Int: UUID] = [:]
    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var peerTasks: [String: Task<Void, Never>] = [:]

    var powerSummary: String {
        let held = states.values.filter {
            if case .waitingForWiFi = $0 { return true }
            return false
        }.count
        return "\(activeTasks.count + peerTasks.count)active/\(held)held"
    }

    private lazy var wifiSession: URLSession = Self.makeSession(id: Self.wifiSessionID,
                                                                cellular: false, delegate: self)
    private lazy var cellularSession: URLSession = Self.makeSession(id: Self.cellularSessionID,
                                                                    cellular: true, delegate: self)

    static let wifiSessionID = "com.boris.banana.downloads.wifi"
    static let cellularSessionID = "com.boris.banana.downloads.cellular"

    private var backgroundCompletionHandlers: [String: () -> Void] = [:]
    private var reattachTask: Task<Void, Never>?
    #if os(iOS)
    private var peerServingAllowed = false
    #else
    private var peerServingAllowed = true
    #endif

    private static func makeSession(id: String, cellular: Bool, delegate: URLSessionDelegate) -> URLSession {
        let config = URLSessionConfiguration.background(withIdentifier: id)
        config.allowsCellularAccess = cellular
        config.allowsConstrainedNetworkAccess = cellular
        config.allowsExpensiveNetworkAccess = cellular
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private var downloadsDir: URL {
        let dir = AppSupport.directory
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var lastPercent: [String: Int] = [:]
    private var resumeData: [String: Data] = [:]
    private var resumeDataOrder: [String] = []
    private static let maxResumeCheckpoints = 6
    private var persistenceDeferralDepth = 0
    private var indexDirty = false
    private var manualDirty = false

    private var indexURL: URL { downloadsDir.appendingPathComponent("index.json") }
    private var transferredURL: URL { downloadsDir.appendingPathComponent("transferred.json") }
    private var manualURL: URL { downloadsDir.appendingPathComponent("manual.json") }
    private var instructedURL: URL { downloadsDir.appendingPathComponent("watch-instructed.json") }

    private var watchInstructedAt: [String: Date] = [:]

    override init() {
        super.init()
        #if PERFORMANCE_TESTING && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--perf-enable-peer-serving") {
            peerServingAllowed = true
        }
        #endif
        loadIndex()
        if let data = try? Data(contentsOf: transferredURL),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            transferred = decoded
        }
        if let data = try? Data(contentsOf: manualURL),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            manualDownloads = decoded
        }
        if let data = try? Data(contentsOf: instructedURL),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
            watchInstructedAt = decoded
        }
        reattachTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.reattachBackgroundTasks()
            self?.reattachTask = nil
        }
        if !index.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.startPeerSharing()
            }
        }
        LaunchClock.mark("downloads.init")
    }

    func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.wifiSessionID || identifier == Self.cellularSessionID else {
            completion()
            return
        }
        reattachTask?.cancel()
        reattachTask = nil
        backgroundCompletionHandlers[identifier] = completion
        adoptTasks(in: identifier == Self.wifiSessionID ? wifiSession : cellularSession)
    }

    private func reattachBackgroundTasks() {
        adoptTasks(in: wifiSession)
        adoptTasks(in: cellularSession)
    }

    private func adoptTasks(in session: URLSession) {
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self else { return }
                for task in tasks {
                    guard let download = task as? URLSessionDownloadTask,
                          let (episodeID, podcastID) = Self.identity(of: task) else { continue }
                    self.taskEpisode[task.taskIdentifier] = episodeID
                    self.taskPodcast[task.taskIdentifier] = podcastID
                    self.activeTasks[episodeID] = download
                    if self.index[episodeID] == nil { self.states[episodeID] = .downloading(0) }
                }
            }
        }
    }

    nonisolated private static func identity(of task: URLSessionTask) -> (episodeID: String, podcastID: UUID?)? {
        guard let desc = task.taskDescription, desc.count > 36 else { return nil }
        let podcastID = UUID(uuidString: String(desc.prefix(36)))
        let episodeID = String(desc.dropFirst(37))
        return episodeID.isEmpty ? nil : (episodeID, podcastID)
    }

    private func saveManual() {
        guard persistenceDeferralDepth == 0 else {
            manualDirty = true
            return
        }
        if let data = try? JSONEncoder().encode(manualDownloads) {
            try? data.write(to: manualURL, options: .atomic)
        }
    }

    private func withDeferredPersistence(_ work: () -> Void) {
        persistenceDeferralDepth += 1
        work()
        persistenceDeferralDepth -= 1
        guard persistenceDeferralDepth == 0 else { return }
        if indexDirty {
            indexDirty = false
            saveIndex()
        }
        if manualDirty {
            manualDirty = false
            saveManual()
        }
    }

    func markTransferred(_ episodeID: String) {
        transferred.insert(episodeID)
        if let data = try? JSONEncoder().encode(transferred) {
            try? data.write(to: transferredURL, options: .atomic)
        }
        if watchInstructedAt.removeValue(forKey: episodeID) != nil {
            saveWatchInstructed()
        }
    }

    func reconcileWatchInventory(_ present: Set<String>) {
        let stale = transferred.subtracting(present)
        guard !stale.isEmpty else { return }
        Log.sync.notice("phone: forgetting \(stale.count, privacy: .public) transfer(s) the Watch no longer has")
        transferred.subtract(stale)
        if let data = try? JSONEncoder().encode(transferred) {
            try? data.write(to: transferredURL, options: .atomic)
        }
        for id in stale { watchInstructedAt.removeValue(forKey: id) }
        saveWatchInstructed()
        backfillWatch()
    }

    func backfillWatch() {
        guard let library, connectivity != nil else { return }
        for podcast in library.podcasts where podcast.syncToWatch {
            for episode in podcast.episodes {
                guard isDownloaded(episode.id), !transferred.contains(episode.id) else { continue }
                if let instructed = watchInstructedAt[episode.id] {
                    guard Date().timeIntervalSince(instructed) > 3600 else { continue }
                    markWatchInstructed(episode.id)
                    if let fileURL = localURL(for: episode.id) {
                        sendFile(episodeID: episode.id, title: episode.title, podcast: podcast, fileURL: fileURL)
                    }
                } else {
                    sendToWatch(episode: episode, podcast: podcast)
                }
            }
        }
    }

    func refreshFeedsAndReconcile(
        staleAfter: TimeInterval = 4 * 3600,
        force: Bool = false,
        allowBackgroundExecution: Bool = false
    ) async {
        guard let library else { return }
        await library.refreshAllStale(
            staleAfter: staleAfter,
            force: force,
            allowBackgroundExecution: allowBackgroundExecution
        )
        #if os(iOS)
        guard allowBackgroundExecution || AppVisibility.shared.isActive else { return }
        #endif
        var shouldPushManifest = false
        for podcast in library.podcasts {
            if podcast.downloadRule.count > 0 { shouldPushManifest = true }
            reconcile(podcast, pushManifest: false)
        }
        if shouldPushManifest { pushWatchManifest() }
    }

    private func markWatchInstructed(_ episodeID: String) {
        watchInstructedAt[episodeID] = Date()
        saveWatchInstructed()
    }

    private func saveWatchInstructed() {
        if let data = try? JSONEncoder().encode(watchInstructedAt) {
            try? data.write(to: instructedURL, options: .atomic)
        }
    }

    private func classifyNarratorVoiceIfNeeded(episode: Episode, podcast: Podcast) {
        guard !podcast.mutedVoiceGenders.isEmpty else { return }
        let credit = NarratorCredit.name(in: episode.summary)
        let narrator = credit.map { NarratorCredit.canonical($0, among: podcast.narratorRoster) }
        if let narrator, NarratorVoiceStore.shared.reading(forNarrator: narrator) != nil { return }
        guard NarratorVoiceStore.shared.reading(for: episode.id) == nil else { return }
        guard let url = localURL(for: episode.id) else { return }
        Task { @MainActor in
            guard let reading = await NarratorVoiceDetector.read(fileURL: url) else { return }
            NarratorVoiceStore.shared.record(
                .init(gender: reading.gender, confidence: reading.confidence,
                      windowsUsed: reading.windowsUsed, decidedAt: Date()),
                for: episode.id, narrator: narrator)
        }
    }

    func isDownloaded(_ episodeID: String) -> Bool { index[episodeID] != nil }

    #if DEBUG
    func markDownloadedForPreview(_ episodeIDs: [String]) {
        for id in episodeIDs { index[id] = "preview-\(id)" }
        objectWillChange.send()
    }
    #endif

    func localURL(for episodeID: String) -> URL? {
        guard let name = index[episodeID] else { return nil }
        let url = downloadsDir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func state(_ episodeID: String) -> State {
        states[episodeID] ?? (index[episodeID] == nil ? .none : .downloaded)
    }

    func startPeerSharing() {
        guard peerServingAllowed,
              !ProcessInfo.processInfo.arguments.contains("--perf-disable-peer-serving")
        else { return }
        PodcastPeerTransfer.shared.startServing(from: self)
    }

    func setPeerServingAllowed(_ allowed: Bool) {
        guard peerServingAllowed != allowed else { return }
        peerServingAllowed = allowed
        if allowed {
            if !index.isEmpty { startPeerSharing() }
        } else {
            PodcastPeerTransfer.shared.stopServing()
        }
    }

    func download(_ episode: Episode, podcast: Podcast, allowCellular: Bool = false) {
        guard index[episode.id] == nil else { return }

        if isInFlight(episode.id) {
            guard allowCellular, case .waitingForWiFi = state(episode.id) else { return }
            cancel(episode.id)
        }

        manualDownloads.insert(episode.id)
        saveManual()
        startDownload(episode, podcast: podcast, allowCellular: allowCellular)
    }

    private func autoDownload(_ episode: Episode, podcast: Podcast) {
        guard index[episode.id] == nil else { return }
        if isInFlight(episode.id) { return }
        startDownload(episode, podcast: podcast, allowCellular: false)
    }

    func downloadForTranscription(_ episode: Episode, podcast: Podcast) {
        autoDownload(episode, podcast: podcast)
    }

    private func isInFlight(_ episodeID: String) -> Bool {
        switch state(episodeID) {
        case .downloading, .waitingForWiFi: return true
        default: return false
        }
    }

    func startWaitingForWiFi() {
        objectWillChange.send()
    }

    private func startDownload(_ episode: Episode, podcast: Podcast, allowCellular: Bool) {
        startPeerSharing()
        if NetworkMonitor.shared.isCheap, resumeData[episode.id] == nil {
            states[episode.id] = .downloading(0)
            let episodeID = episode.id
            peerTasks[episodeID] = Task { @MainActor [weak self] in
                guard let self else { return }
                let staged = await PodcastPeerTransfer.shared.fetch(
                    episodeID: episodeID,
                    sourceURL: episode.audioURL
                )
                guard !Task.isCancelled else {
                    if let staged { try? FileManager.default.removeItem(at: staged) }
                    return
                }
                self.peerTasks[episodeID] = nil
                if let staged {
                    PlaybackDiagnostics.shared.log("peer audio: cache hit", PlaybackDiagnostics.personal(episode.title))
                    let ext = episode.audioURL.pathExtension.isEmpty
                        ? "mp3" : episode.audioURL.pathExtension
                    self.finishDownload(
                        episodeID: episodeID,
                        podcastID: podcast.id,
                        tempURL: staged,
                        ext: ext
                    )
                } else {
                    PlaybackDiagnostics.shared.log("peer audio: web fallback", PlaybackDiagnostics.personal(episode.title))
                    self.startNetworkDownload(
                        episode,
                        podcast: podcast,
                        allowCellular: allowCellular
                    )
                }
            }
            return
        }
        startNetworkDownload(episode, podcast: podcast, allowCellular: allowCellular)
    }

    private func startNetworkDownload(_ episode: Episode, podcast: Podcast, allowCellular: Bool) {
        let session = allowCellular ? cellularSession : wifiSession
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: episode.id) {
            resumeDataOrder.removeAll { $0 == episode.id }
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: URLRequest(url: episode.audioURL))
        }
        task.taskDescription = "\(podcast.id.uuidString)|\(episode.id)"
        taskEpisode[task.taskIdentifier] = episode.id
        taskPodcast[task.taskIdentifier] = podcast.id
        activeTasks[episode.id] = task

        let held = !allowCellular && !NetworkMonitor.shared.isCheap
        states[episode.id] = held ? .waitingForWiFi : .downloading(0)
        task.resume()
    }

    func downloadAll(_ episodes: [Episode], podcast: Podcast, allowCellular: Bool = false) {
        withDeferredPersistence {
            for episode in episodes {
                download(episode, podcast: podcast, allowCellular: allowCellular)
            }
        }
    }

    func cancel(_ episodeID: String) {
        if let peerTask = peerTasks.removeValue(forKey: episodeID) {
            peerTask.cancel()
            PodcastPeerTransfer.shared.cancel(episodeID: episodeID)
            states[episodeID] = nil
            progressTicker.fractions[episodeID] = nil
            manualDownloads.remove(episodeID)
            saveManual()
            return
        }
        guard let task = activeTasks[episodeID] else { return }
        taskEpisode[task.taskIdentifier] = nil
        taskPodcast[task.taskIdentifier] = nil
        activeTasks[episodeID] = nil
        task.cancel()
        states[episodeID] = nil
        progressTicker.fractions[episodeID] = nil
        lastPercent[episodeID] = nil
        resumeData[episodeID] = nil
        resumeDataOrder.removeAll { $0 == episodeID }
        manualDownloads.remove(episodeID)
        saveManual()
    }

    func delete(_ episodeID: String) {
        if let name = index[episodeID] {
            try? FileManager.default.removeItem(at: downloadsDir.appendingPathComponent(name))
        }
        index[episodeID] = nil
        manualDownloads.remove(episodeID)
        states[episodeID] = nil
        resumeData[episodeID] = nil
        resumeDataOrder.removeAll { $0 == episodeID }
        saveIndex()
        saveManual()
        TranscriptCoordinator.shared.discardPartial(episodeID)
        skipPlans?.forget(episodeID: episodeID)
        NarratorVoiceStore.shared.forget(episodeID: episodeID)

        if transferred.remove(episodeID) != nil {
            if let data = try? JSONEncoder().encode(transferred) {
                try? data.write(to: transferredURL, options: .atomic)
            }
        }
        if watchInstructedAt.removeValue(forKey: episodeID) != nil {
            saveWatchInstructed()
        }
        connectivity?.deleteEpisode(episodeID)
    }

    func observeCompletions() {
        NotificationCenter.default.addObserver(
            forName: .podcastEpisodesCompleted, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let podcastID = note.userInfo?["podcastID"] as? UUID,
                      let episodeIDs = note.userInfo?["episodeIDs"] as? [String] else { return }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: ToastCenter.window + .seconds(1))
                    guard let self, let podcast = self.library?.podcast(podcastID) else { return }
                    for id in episodeIDs { self.deleteIfPlayed(id, podcast: podcast) }
                }
            }
        }
    }

    func deleteIfPlayed(_ episodeID: String, podcast: Podcast, pushManifest: Bool = true) {
        guard index[episodeID] != nil, podcast.completed.contains(episodeID) else { return }
        let keep = Set(podcast.nextUnplayed(podcast.downloadRule.count) {
            NarratorVoiceStore.shared.voice(episodeID: $0, narrator: $1)
        }.map(\.id))
        guard !keep.contains(episodeID) else { return }
        delete(episodeID)
        if pushManifest { pushWatchManifest() }
    }

    func removePlayedDownloads() {
        guard let library else { return }
        withDeferredPersistence {
            for podcast in library.podcasts {
                for episode in podcast.episodes where index[episode.id] != nil && podcast.completed.contains(episode.id) {
                    deleteIfPlayed(episode.id, podcast: podcast, pushManifest: false)
                }
            }
        }
        pushWatchManifest()
    }

    func removeAllDownloads(for podcast: Podcast) {
        withDeferredPersistence {
            for episode in podcast.episodes where index[episode.id] != nil {
                delete(episode.id)
            }
        }
    }

    func reconcile(_ podcast: Podcast, pushManifest: Bool = true) {
        guard podcast.downloadRule.count > 0 else { return }
        let wanted = podcast.nextUnplayed(podcast.downloadRule.count) {
            NarratorVoiceStore.shared.voice(episodeID: $0, narrator: $1)
        }
        let keep = Set(wanted.map(\.id))

        for episode in wanted where index[episode.id] == nil {
            if case .downloading = state(episode.id) { continue }
            autoDownload(episode, podcast: podcast)
        }
        withDeferredPersistence {
            for episode in podcast.episodes where index[episode.id] != nil && !keep.contains(episode.id) {
                let played = podcast.completed.contains(episode.id)
                guard played || !manualDownloads.contains(episode.id) else { continue }
                delete(episode.id)
            }
        }
        if pushManifest { pushWatchManifest() }
    }

    func resyncWatch() {
        guard let library, connectivity != nil else { return }
        for podcast in library.podcasts where podcast.syncToWatch {
            for episode in podcast.episodes {
                guard isDownloaded(episode.id), let fileURL = localURL(for: episode.id) else { continue }
                markWatchInstructed(episode.id)
                sendFile(episodeID: episode.id, title: episode.title, podcast: podcast, fileURL: fileURL)
            }
        }
        pushWatchManifest()
    }

    var watchPendingCount: Int {
        guard let library else { return 0 }
        var count = 0
        for podcast in library.podcasts where podcast.syncToWatch {
            for episode in podcast.episodes
            where isDownloaded(episode.id) && !transferred.contains(episode.id) {
                count += 1
            }
        }
        return count
    }

    func pushWatchManifest() {
        guard let library, let connectivity else { return }
        var ids: [String] = []
        for podcast in library.podcasts where podcast.syncToWatch {
            for episode in podcast.episodes where isDownloaded(episode.id) { ids.append(episode.id) }
        }
        connectivity.syncWatchManifest(ids)
    }

    #if DEBUG
    func debugRegisterDownload(episodeID: String, file: URL) -> URL? {
        let name = "cpu-probe.\(file.pathExtension)"
        let dest = downloadsDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: file, to: dest) } catch { return nil }
        index[episodeID] = name
        states[episodeID] = nil
        saveIndex()
        return dest
    }
    #endif

    #if PERFORMANCE_TESTING
    func performanceRegisterDownloads(episodeIDs: [String], fixture: URL) throws -> URL {
        let ext = fixture.pathExtension.isEmpty ? "m4a" : fixture.pathExtension
        let name = "performance-fixture.\(ext)"
        let destination = downloadsDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: fixture, to: destination)
        } catch {
            try FileManager.default.copyItem(at: fixture, to: destination)
            try? FileManager.default.removeItem(at: fixture)
        }
        for episodeID in episodeIDs {
            index[episodeID] = name
            states[episodeID] = nil
        }
        saveIndex()
        return destination
    }
    #endif

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        index = decoded
    }

    private func saveIndex() {
        guard persistenceDeferralDepth == 0 else {
            indexDirty = true
            return
        }
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    fileprivate func finishDownload(episodeID: String, podcastID: UUID?, tempURL: URL, ext: String,
                                    declaredSlots: DeclaredAdSlots? = nil) {
        progressTicker.fractions[episodeID] = nil
        lastPercent[episodeID] = nil
        resumeData[episodeID] = nil
        resumeDataOrder.removeAll { $0 == episodeID }
        let name = "\(UUID().uuidString).\(ext)"
        let dest = downloadsDir.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: tempURL, to: dest)
        } catch {
            states[episodeID] = .failed
            return
        }
        index[episodeID] = name
        states[episodeID] = nil
        saveIndex()

        let owner = podcastID.flatMap { library?.podcast($0) }
        let downloaded = owner?.episodes.first(where: { $0.id == episodeID })
        if let declaredSlots {
            skipPlans?.adopt(declaredSlots, episode: downloaded, podcast: owner)
        } else if let downloaded, let owner {
            skipPlans?.forget(episodeID: episodeID)
        NarratorVoiceStore.shared.forget(episodeID: episodeID)
            skipPlans?.requestBuild(episode: downloaded, podcast: owner, reason: "download")
            classifyNarratorVoiceIfNeeded(episode: downloaded, podcast: owner)
        }

        if let owner, owner.syncToWatch, let downloaded {
            sendToWatch(episode: downloaded, podcast: owner)
        }
    }

    fileprivate func peerFile(episodeID: String, sourceURL: String) -> URL? {
        guard let local = localURL(for: episodeID) else { return nil }
        #if DEBUG
        if episodeID == "verify-peer-episode" { return local }
        #endif
        guard let library else { return local }
        let knownSource = library.podcasts.lazy
            .compactMap { $0.episode(episodeID) }.first?
            .audioURL.absoluteString
        return knownSource == sourceURL ? local : nil
    }

    private func sendToWatch(episode: Episode, podcast: Podcast) {
        guard !transferred.contains(episode.id) else { return }
        markWatchInstructed(episode.id)
        connectivity?.sendDownloadInstruction(episodeID: episode.id, title: episode.title,
                                              podcast: podcast.title, url: episode.audioURL,
                                              skipPlan: skipPlans?.watchPayload(for: episode.id))
    }

    func pushSkipPlanToWatch(_ episodeID: String) {
        guard transferred.contains(episodeID) || watchInstructedAt[episodeID] != nil,
              let payload = skipPlans?.watchPayload(for: episodeID) else { return }
        connectivity?.sendSkipPlan(episodeID: episodeID, payload: payload)
    }

    func sendFileFallback(_ episodeID: String) {
        guard let library, let fileURL = localURL(for: episodeID) else { return }
        for podcast in library.podcasts {
            if let episode = podcast.episode(episodeID) {
                markWatchInstructed(episodeID)
                sendFile(episodeID: episodeID, title: episode.title, podcast: podcast, fileURL: fileURL)
                return
            }
        }
    }

    private func sendFile(episodeID: String, title: String, podcast: Podcast, fileURL: URL) {
        let quality = podcast.watchAudioQuality ?? settings?.watchAudioQuality ?? .original
        let plan = skipPlans?.watchPayload(for: episodeID)
        guard let bitrate = quality.bitrate else {
            connectivity?.sendEpisode(fileURL: fileURL, episodeID: episodeID, title: title,
                                      podcast: podcast.title, skipPlan: plan)
            return
        }
        let podcastTitle = podcast.title
        Task { [weak self] in
            let out = Self.outboxURL(episodeID)
            if await AudioTranscoder.transcode(fileURL, to: out, bitrate: bitrate, sampleRate: quality.sampleRate) {
                self?.connectivity?.sendEpisode(fileURL: out, episodeID: episodeID, title: title, podcast: podcastTitle, cleanup: true, skipPlan: plan)
            } else {
                self?.connectivity?.sendEpisode(fileURL: fileURL, episodeID: episodeID, title: title, podcast: podcastTitle, skipPlan: plan)
            }
        }
    }

    private static func outboxURL(_ episodeID: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WatchOutbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(episodeID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(digest).m4a")
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        let carried = Self.identity(of: downloadTask)?.episodeID
        Task { @MainActor in
            guard let episodeID = self.taskEpisode[id] ?? carried else { return }
            let percent = Int(fraction * 100)
            guard percent != self.lastPercent[episodeID] else { return }
            self.lastPercent[episodeID] = percent
            if case .downloading = self.state(episodeID) {} else {
                self.states[episodeID] = .downloading(0)
            }
            self.progressTicker.fractions[episodeID] = fraction
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        let ext = downloadTask.originalRequest?.url?.pathExtension.isEmpty == false
            ? downloadTask.originalRequest!.url!.pathExtension : "mp3"
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: staged)

        let carried = Self.identity(of: downloadTask)
        let declaredSlots: DeclaredAdSlots? = {
            guard let episodeID = carried?.episodeID,
                  let response = downloadTask.response as? HTTPURLResponse else { return nil }
            let length = response.expectedContentLength
            let slots = DeclaredAdSlots.capture(episodeID: episodeID, headers: response.allHeaderFields,
                                                byteCount: length > 0 ? Int64(length) : nil)
            return slots.isEmpty ? nil : slots
        }()
        Task { @MainActor in
            guard let episodeID = self.taskEpisode[id] ?? carried?.episodeID else {
                try? FileManager.default.removeItem(at: staged)
                return
            }
            let podcastID = self.taskPodcast[id] ?? carried?.podcastID
            self.taskEpisode[id] = nil; self.taskPodcast[id] = nil
            self.activeTasks[episodeID] = nil
            self.finishDownload(episodeID: episodeID, podcastID: podcastID, tempURL: staged, ext: ext,
                                declaredSlots: declaredSlots)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled,
           nsError.userInfo[NSURLSessionDownloadTaskResumeData] == nil {
            return
        }
        let id = task.taskIdentifier
        let carried = Self.identity(of: task)?.episodeID
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            if let episodeID = self.taskEpisode[id] ?? carried {
                self.states[episodeID] = .failed
                self.progressTicker.fractions[episodeID] = nil
                self.lastPercent[episodeID] = nil
                if let resume {
                    self.resumeData[episodeID] = resume
                    self.resumeDataOrder.removeAll { $0 == episodeID }
                    self.resumeDataOrder.append(episodeID)
                    while self.resumeDataOrder.count > Self.maxResumeCheckpoints {
                        let evicted = self.resumeDataOrder.removeFirst()
                        self.resumeData[evicted] = nil
                    }
                }
                self.taskEpisode[id] = nil; self.taskPodcast[id] = nil
                self.activeTasks[episodeID] = nil
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            guard let identifier = session.configuration.identifier else { return }
            let handler = self.backgroundCompletionHandlers.removeValue(forKey: identifier)
            handler?()
        }
    }
}

private struct PodcastPeerMessage: Codable {
    enum Kind: String, Codable { case request, settings, hello, proof }

    let kind: Kind
    let requestID: UUID
    let episodeID: String
    let sourceURL: String
    var payload: Data?
}

@MainActor
private final class PodcastPeerTransfer: NSObject {
    static let shared = PodcastPeerTransfer()

    private struct Pending {
        let episodeID: String
        let sourceURL: URL
        let continuation: CheckedContinuation<URL?, Never>
        var timeout: Task<Void, Never>
    }

    private static let serviceType = AppVariant.current.peerServiceType
    private static let tokenKey = "podcastPeerGroupToken.v1"
    private let groupToken: String
    private let groupDigest: String
    private let peerID: MCPeerID
    private lazy var session = MCSession(
        peer: peerID,
        securityIdentity: nil,
        encryptionPreference: .required
    )
    private lazy var advertiser = MCNearbyServiceAdvertiser(
        peer: peerID,
        discoveryInfo: ["group": groupDigest],
        serviceType: Self.serviceType
    )
    private lazy var browser = MCNearbyServiceBrowser(
        peer: peerID,
        serviceType: Self.serviceType
    )

    private weak var provider: DownloadManager?
    private var isServing = false
    private var isBrowsing = false
    private var lastStopped: Date?
    private var stopTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var pending: [UUID: Pending] = [:]
    private var authenticated: Set<MCPeerID> = []
    private var challenges: [MCPeerID: Data] = [:]
    private static let mostResourceBytes = 2 * 1024 * 1024 * 1024

    var onSettingsReceived: ((Data) -> Void)?
    private var latestSettingsPayload: Data?
    private var settingsDeliveryUntil: Date?

    func broadcastSettings(_ data: Data) {
        latestSettingsPayload = data
        sendSettings(to: Array(authenticated))
        settingsDeliveryUntil = Date().addingTimeInterval(PeerBrowsePacing.settingsWindow)
        startBrowsingIfNeeded()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(PeerBrowsePacing.settingsWindow + 1))
            self?.stopBrowsingIfIdle()
        }
    }

    private func sendSettings(to peers: [MCPeerID]) {
        let peers = peers.filter(authenticated.contains)
        guard !peers.isEmpty,
              let payload = latestSettingsPayload,
              let data = try? JSONEncoder().encode(PodcastPeerMessage(
                kind: .settings,
                requestID: UUID(),
                episodeID: "",
                sourceURL: "",
                payload: payload))
        else { return }
        try? session.send(data, toPeers: peers, with: .reliable)
    }

    private override init() {
        let token = Self.loadGroupToken()
        groupToken = token
        groupDigest = Self.digest(token)
        let device = ProcessInfo.processInfo.hostName
        peerID = MCPeerID(displayName: "\(String(device.prefix(38)))-\(UUID().uuidString.prefix(8))")
        super.init()
        session.delegate = self
        advertiser.delegate = self
        browser.delegate = self
    }

    func startServing(from provider: DownloadManager) {
        self.provider = provider
        guard !isServing else { return }
        isServing = true
        advertiser.startAdvertisingPeer()
    }

    func stopServing() {
        guard isServing else { return }
        isServing = false
        advertiser.stopAdvertisingPeer()
    }

    func fetch(episodeID: String, sourceURL: URL) async -> URL? {
        guard NetworkMonitor.shared.isCheap else { return nil }
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(PeerBrowsePacing.requestTimeout))
                    guard !Task.isCancelled else { return }
                    self?.resolve(requestID: requestID, file: nil)
                }
                pending[requestID] = Pending(
                    episodeID: episodeID,
                    sourceURL: sourceURL,
                    continuation: continuation,
                    timeout: timeout
                )
                startBrowsingIfNeeded()
                sendRequest(requestID: requestID)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolve(requestID: requestID, file: nil)
            }
        }
    }

    func cancel(episodeID: String) {
        let matches = pending.filter { $0.value.episodeID == episodeID }.map(\.key)
        for requestID in matches { resolve(requestID: requestID, file: nil) }
    }

    private var needsBrowser: Bool {
        PeerBrowsePacing.needsBrowser(pending: !pending.isEmpty, settingsUntil: settingsDeliveryUntil, now: Date())
    }

    private func startBrowsingIfNeeded() {
        guard needsBrowser else { return }
        stopTask?.cancel()
        stopTask = nil
        guard !isBrowsing, startTask == nil else { return }
        let wait = PeerBrowsePacing.startDelay(now: Date(), lastStopped: lastStopped)
        guard wait > 0 else {
            isBrowsing = true
            browser.startBrowsingForPeers()
            return
        }
        startTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.startTask = nil
            self.startBrowsingIfNeeded()
        }
    }

    private func stopBrowsingIfIdle() {
        guard pending.isEmpty, stopTask == nil else { return }
        guard isBrowsing else {
            if !needsBrowser {
                startTask?.cancel()
                startTask = nil
            }
            return
        }
        stopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(PeerBrowsePacing.linger))
            guard !Task.isCancelled, let self else { return }
            self.stopTask = nil
            guard self.pending.isEmpty, self.isBrowsing else { return }
            if self.needsBrowser { return self.stopBrowsingIfIdle() }
            self.isBrowsing = false
            self.lastStopped = Date()
            self.browser.stopBrowsingForPeers()
        }
    }

    private func sendRequest(requestID: UUID, to peers: [MCPeerID]? = nil) {
        guard let value = pending[requestID],
              let data = try? JSONEncoder().encode(PodcastPeerMessage(
                kind: .request,
                requestID: requestID,
                episodeID: value.episodeID,
                sourceURL: value.sourceURL.absoluteString
              )) else { return }
        let destinations = (peers ?? Array(authenticated)).filter(authenticated.contains)
        guard !destinations.isEmpty else { return }
        try? session.send(data, toPeers: destinations, with: .reliable)
    }

    private func sendAllRequests(to peer: MCPeerID) {
        for requestID in pending.keys { sendRequest(requestID: requestID, to: [peer]) }
    }

    private func serve(_ message: PodcastPeerMessage, to peer: MCPeerID) {
        switch message.kind {
        case .hello: return answer(message, from: peer)
        case .proof: return admit(message, from: peer)
        case .request, .settings: break
        }
        guard authenticated.contains(peer) else { return }
        if message.kind == .settings {
            if let payload = message.payload { onSettingsReceived?(payload) }
            return
        }
        guard message.kind == .request,
              let file = provider?.peerFile(
                episodeID: message.episodeID,
                sourceURL: message.sourceURL
              ) else { return }
        session.sendResource(
            at: file,
            withName: message.requestID.uuidString.lowercased(),
            toPeer: peer
        ) { error in
            if let error {
                PlaybackDiagnostics.shared.log("peer audio: send failed", error.localizedDescription)
            }
        }
    }

    private func receiveResource(named name: String, from peer: MCPeerID, at temporaryURL: URL?, error: Error?) {
        guard error == nil,
              authenticated.contains(peer),
              let requestID = UUID(uuidString: name),
              pending[requestID] != nil,
              let temporaryURL,
              let size = (try? FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber)?.intValue,
              size > 0, size <= Self.mostResourceBytes else { return }
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("peer-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: temporaryURL, to: staged)
            resolve(requestID: requestID, file: staged)
        } catch {
            resolve(requestID: requestID, file: nil)
        }
    }

    private func resourceStarted(named name: String, from peer: MCPeerID) {
        guard authenticated.contains(peer), let requestID = UUID(uuidString: name) else { return }
        pending[requestID]?.timeout.cancel()
        pending[requestID]?.timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30 * 60))
            guard !Task.isCancelled else { return }
            self?.resolve(requestID: requestID, file: nil)
        }
    }

    private func peerDiscovered() {
        #if DEBUG
        let grace: Duration = ProcessInfo.processInfo.arguments.contains("--verify-peer-client")
            ? .seconds(30) : .seconds(6)
        #else
        let grace: Duration = .seconds(6)
        #endif
        for requestID in pending.keys {
            pending[requestID]?.timeout.cancel()
            pending[requestID]?.timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: grace)
                guard !Task.isCancelled else { return }
                self?.resolve(requestID: requestID, file: nil)
            }
        }
    }

    private func resolve(requestID: UUID, file: URL?) {
        guard let value = pending.removeValue(forKey: requestID) else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        value.timeout.cancel()
        value.continuation.resume(returning: file)
        stopBrowsingIfIdle()
    }

    static let tokenOverrideKey = "podcastPeerGroupToken.manual"
    private static let tokenCacheKey = "podcastPeerGroupToken.cache"

    static func loadGroupToken() -> String {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--peer-token"), index + 1 < arguments.count {
            return arguments[index + 1]
        }
        #endif
        if let manual = UserDefaults.standard.string(forKey: tokenOverrideKey), !manual.isEmpty {
            return manual
        }
        let store = NSUbiquitousKeyValueStore.default
        store.synchronize()
        if let existing = store.string(forKey: tokenKey), !existing.isEmpty {
            UserDefaults.standard.set(existing, forKey: tokenCacheKey)
            return existing
        }
        if let cached = UserDefaults.standard.string(forKey: tokenCacheKey), !cached.isEmpty {
            return cached
        }
        let created = UUID().uuidString.lowercased()
        store.set(created, forKey: tokenKey)
        store.synchronize()
        UserDefaults.standard.set(created, forKey: tokenCacheKey)
        return created
    }

    private static func digest(_ value: String) -> String {
        let hash = SHA256.hash(data: Data(value.utf8))
        return hash.prefix(9).map { String(format: "%02x", $0) }.joined()
    }

    private var groupKey: SymmetricKey { SymmetricKey(data: Data(groupToken.utf8)) }

    fileprivate func invitationProof(for peer: MCPeerID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(peer.displayName.utf8), using: groupKey))
    }

    fileprivate func invitationValid(_ context: Data?, for peer: MCPeerID) -> Bool {
        guard let context else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(context, authenticating: Data(peer.displayName.utf8), using: groupKey)
    }

    private func challenge(_ peer: MCPeerID) {
        var rng = SystemRandomNumberGenerator()
        let nonce = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
        challenges[peer] = nonce
        send(PodcastPeerMessage(kind: .hello, requestID: UUID(), episodeID: "", sourceURL: "", payload: nonce), to: [peer])
    }

    private func answer(_ message: PodcastPeerMessage, from peer: MCPeerID) {
        guard let nonce = message.payload, nonce.count == 16 else { return }
        guard !challenges.values.contains(nonce), peer.displayName != peerID.displayName else {
            PlaybackDiagnostics.shared.log("peer audio: refused to answer a reflected challenge", PlaybackDiagnostics.personal(peer.displayName))
            session.cancelConnectPeer(peer)
            return
        }
        let proof = Data(HMAC<SHA256>.authenticationCode(for: Self.proofMessage(nonce: nonce, challenger: peer, responder: peerID), using: groupKey))
        send(PodcastPeerMessage(kind: .proof, requestID: message.requestID, episodeID: "", sourceURL: "", payload: proof), to: [peer])
    }

    private func admit(_ message: PodcastPeerMessage, from peer: MCPeerID) {
        guard peer.displayName != peerID.displayName,
              let nonce = challenges.removeValue(forKey: peer), let proof = message.payload,
              HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Self.proofMessage(nonce: nonce, challenger: peerID, responder: peer), using: groupKey)
        else {
            PlaybackDiagnostics.shared.log("peer audio: peer failed the token check", PlaybackDiagnostics.personal(peer.displayName))
            session.cancelConnectPeer(peer)
            return
        }
        authenticated.insert(peer)
        sendAllRequests(to: peer)
        sendSettings(to: [peer])
    }

    private static func proofMessage(nonce: Data, challenger: MCPeerID, responder: MCPeerID) -> Data {
        PeerProof.message(nonce: nonce, challenger: challenger.displayName, responder: responder.displayName)
    }

    private func send(_ message: PodcastPeerMessage, to peers: [MCPeerID]) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        try? session.send(data, toPeers: peers, with: .reliable)
    }
}

extension PodcastPeerTransfer: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        Task { @MainActor in
            let valid = self.invitationValid(context, for: peerID)
            invitationHandler(valid, valid ? self.session : nil)
        }
    }

    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didNotStartAdvertisingPeer error: Error
    ) {
        PlaybackDiagnostics.shared.log("peer audio: advertise failed", error.localizedDescription)
    }
}

extension PodcastPeerTransfer: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        Task { @MainActor in
            guard peerID != self.peerID, info?["group"] == self.groupDigest else { return }
            self.peerDiscovered()
            browser.invitePeer(
                peerID,
                to: self.session,
                withContext: self.invitationProof(for: self.peerID),
                timeout: 5
            )
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        didNotStartBrowsingForPeers error: Error
    ) {
        PlaybackDiagnostics.shared.log("peer audio: browse failed", error.localizedDescription)
    }
}

extension PodcastPeerTransfer: MCSessionDelegate {
    nonisolated func session(
        _ session: MCSession,
        peer peerID: MCPeerID,
        didChange state: MCSessionState
    ) {
        Task { @MainActor in
            guard state == .connected else {
                self.authenticated.remove(peerID)
                self.challenges[peerID] = nil
                return
            }
            self.challenge(peerID)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? JSONDecoder().decode(PodcastPeerMessage.self, from: data) else { return }
        Task { @MainActor in self.serve(message, to: peerID) }
    }

    nonisolated func session(
        _ session: MCSession,
        didReceive stream: InputStream,
        withName streamName: String,
        fromPeer peerID: MCPeerID
    ) {}

    nonisolated func session(
        _ session: MCSession,
        didStartReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        with progress: Progress
    ) {
        Task { @MainActor in self.resourceStarted(named: resourceName, from: peerID) }
    }

    nonisolated func session(
        _ session: MCSession,
        didFinishReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        at localURL: URL?,
        withError error: Error?
    ) {
        Task { @MainActor in
            self.receiveResource(named: resourceName, from: peerID, at: localURL, error: error)
        }
    }
}
#endif
