import Foundation
import os

private let dlLog = Logger(subsystem: "com.boris.banana", category: "sync")

@MainActor
final class WatchDownloadManager: NSObject, ObservableObject {
    static let shared = WatchDownloadManager()

    struct ActiveDownload: Identifiable { let id: String; let title: String; var fraction: Double }
    @Published private(set) var active: [ActiveDownload] = []

    static let sessionIdentifier = "com.boris.banana.watchdl"
    private var backgroundCompletion: (() -> Void)?
    private var tasks: [Int: Meta] = [:]
    private var restoringTasks = true
    private var pendingDownloads: [(Meta, URL)] = []
    private var enqueuedAt: [String: Date] = [:]
    nonisolated private static let lastBucket = OSAllocatedUnfairLock<[Int: Int]>(initialState: [:])

    private struct Meta: Codable, Sendable {
        let id: String
        let title: String
        let podcast: String
        let ext: String
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        adoptBackgroundTasks()
    }

    func download(episodeID: String, title: String, podcast: String, url: URL) {
        if WatchEpisodeStore.shared.episodes.contains(where: { $0.id == episodeID }) {
            WatchSyncManager.shared.confirmEpisodeOnWatch(episodeID)
            return
        }
        let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        let meta = Meta(id: episodeID, title: title, podcast: podcast, ext: ext)
        if restoringTasks {
            if !pendingDownloads.contains(where: { $0.0.id == episodeID }) {
                pendingDownloads.append((meta, url))
            }
            return
        }
        enqueue(meta, from: url)
    }

    private func enqueue(_ meta: Meta, from url: URL) {
        guard tasks.values.allSatisfy({ $0.id != meta.id }) else { return }
        let task = session.downloadTask(with: url)
        task.taskDescription = Self.encode(meta)
        tasks[task.taskIdentifier] = meta
        enqueuedAt[meta.id] = Date()
        active.append(ActiveDownload(id: meta.id, title: meta.title, fraction: 0))
        dlLog.notice("watch: direct-download start \(meta.id)")
        task.resume()
    }

    func escalateStalled() {
        guard !restoringTasks else { return }
        let now = Date()
        let stalled = Set(active.compactMap { download -> String? in
            let age = now.timeIntervalSince(enqueuedAt[download.id] ?? .distantPast)
            let neverStarted = download.fraction < 0.05 && age > 180
            let crawling = age > 3600
            return (neverStarted || crawling) ? download.id : nil
        })
        guard !stalled.isEmpty else { return }
        session.getAllTasks { sessionTasks in
            for task in sessionTasks {
                guard let meta = Self.decode(task.taskDescription), stalled.contains(meta.id) else { continue }
                dlLog.notice("watch: direct-download stalled \(meta.id) — cancelling to trigger file fallback")
                task.cancel()
            }
        }
    }

    private func adoptBackgroundTasks() {
        restoringTasks = true
        session.getAllTasks { [weak self] sessionTasks in
            let recovered: [(Int, Meta)] = sessionTasks.compactMap { task in
                Self.decode(task.taskDescription).map { (task.taskIdentifier, $0) }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                for (taskID, meta) in recovered {
                    self.tasks[taskID] = meta
                    if !self.active.contains(where: { $0.id == meta.id }) {
                        self.active.append(ActiveDownload(id: meta.id, title: meta.title, fraction: 0))
                    }
                }
                self.restoringTasks = false
                let pending = self.pendingDownloads
                self.pendingDownloads.removeAll(keepingCapacity: false)
                for (meta, url) in pending {
                    self.enqueue(meta, from: url)
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    self?.escalateStalled()
                }
            }
        }
    }

    nonisolated private static func encode(_ meta: Meta) -> String? {
        try? JSONEncoder().encode(meta).base64EncodedString()
    }

    nonisolated private static func decode(_ description: String?) -> Meta? {
        guard let description,
              let data = Data(base64Encoded: description) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    func awaitBackgroundEvents() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            backgroundCompletion = { continuation.resume() }
            adoptBackgroundTasks()
        }
    }
}

extension WatchDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        let id = downloadTask.taskIdentifier
        let bucket = Int(fraction * 20)
        let changed = Self.lastBucket.withLock { table in
            let prev = table[id] ?? 0
            if prev == bucket { return false }
            table[id] = bucket
            return true
        }
        guard changed else { return }
        let desc = downloadTask.taskDescription
        Task { @MainActor in
            guard let meta = self.tasks[id] ?? Self.decode(desc) else { return }
            self.tasks[id] = meta
            if !self.active.contains(where: { $0.id == meta.id }) {
                self.active.append(ActiveDownload(id: meta.id, title: meta.title, fraction: 0))
            }
            guard let idx = self.active.firstIndex(where: { $0.id == meta.id }) else { return }
            guard Int(self.active[idx].fraction * 20) != bucket else { return }
            self.active[idx].fraction = fraction
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: staged)
        let id = downloadTask.taskIdentifier
        Self.lastBucket.withLock { $0[id] = nil }
        let carried = Self.decode(downloadTask.taskDescription)
        Task { @MainActor in
            guard let meta = self.tasks[id] ?? carried else {
                try? FileManager.default.removeItem(at: staged)
                dlLog.error("watch: completed background download had no recoverable metadata")
                return
            }
            self.tasks[id] = nil
            self.active.removeAll { $0.id == meta.id }
            self.enqueuedAt[meta.id] = nil
            guard WatchEpisodeStore.shared.add(
                episodeID: meta.id,
                title: meta.title,
                podcast: meta.podcast,
                from: staged,
                ext: meta.ext
            ) else {
                try? FileManager.default.removeItem(at: staged)
                dlLog.error("watch: direct-download staging failed \(meta.id) — requesting file fallback")
                WatchSyncManager.shared.requestFileFallback(meta.id)
                return
            }
            dlLog.notice("watch: direct-download finished \(meta.id)")
            WatchSyncManager.shared.confirmEpisodeOnWatch(meta.id)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let id = task.taskIdentifier
        Self.lastBucket.withLock { $0[id] = nil }
        let carried = Self.decode(task.taskDescription)
        Task { @MainActor in
            guard let meta = self.tasks[id] ?? carried else {
                dlLog.error("watch: failed background download had no recoverable metadata")
                return
            }
            self.tasks[id] = nil
            self.active.removeAll { $0.id == meta.id }
            self.enqueuedAt[meta.id] = nil
            dlLog.error("watch: direct-download failed \(meta.id) — requesting file fallback (\(error.localizedDescription))")
            WatchSyncManager.shared.requestFileFallback(meta.id)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
