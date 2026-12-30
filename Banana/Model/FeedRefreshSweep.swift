#if BANANA_MODULE_PODCASTS
import Combine
import Foundation

struct FeedRefreshTarget: Sendable {
    let id: UUID
    let feedURL: URL
    let etag: String?
    let lastModified: String?

    init(id: UUID, feedURL: URL, etag: String? = nil, lastModified: String? = nil) {
        self.id = id
        self.feedURL = feedURL
        self.etag = etag
        self.lastModified = lastModified
    }

    init(_ podcast: Podcast) {
        self.id = podcast.id
        self.feedURL = podcast.feedURL
        self.etag = podcast.etag
        self.lastModified = podcast.lastModified
    }
}

struct FeedRefreshUpdate: @unchecked Sendable {
    let claim: EpisodeReservations.Claim
    let id: UUID
    let feed: Podcast
    let etag: String?
    let lastModified: String?
}

enum FeedRefreshOutcome: @unchecked Sendable {
    case failed(Error)
    case cancelled
    case unchanged
    case changed(FeedRefreshUpdate)
}

struct FeedRefreshSweepResult: @unchecked Sendable {
    let anySucceeded: Bool
    let completedSweep: Bool
    let updates: [FeedRefreshUpdate]
    let firstError: Error?
}

enum FeedRefreshSweep {
    static let defaultMaxConcurrency = 4

    static func refreshFeed(
        _ target: FeedRefreshTarget,
        session: URLSession = .shared,
        catalog: PodcastCatalog?,
        reserve: @escaping @Sendable ([Episode], URL) async throws -> (kept: [Episode], claim: EpisodeReservations.Claim),
        release: @escaping @Sendable (EpisodeReservations.Claim) async -> Void,
        onDroppedEpisodes: (@Sendable (Int) -> Void)? = nil
    ) async -> FeedRefreshOutcome {
        do {
            try Task.checkCancellation()
            let result = try await FeedParser.load(
                target.feedURL,
                etag: target.etag,
                lastModified: target.lastModified,
                session: session
            )
            try Task.checkCancellation()
            guard case .fresh(let feed, let etag, let lastModified) = result else {
                return .unchanged
            }
            let owned = try await reserve(feed.episodes, target.feedURL)
            do {
                try Task.checkCancellation()
                let dropped = feed.episodes.count - owned.kept.count
                if dropped > 0 {
                    onDroppedEpisodes?(dropped)
                }
                let incoming = Podcast(
                    id: target.id,
                    feedURL: target.feedURL,
                    title: feed.title,
                    author: feed.author,
                    artworkURL: feed.artworkURL,
                    episodes: owned.kept
                )
                let stored: Podcast
                if let catalog {
                    stored = try await Task.detached(priority: .utility) {
                        try catalog.stage(incoming)
                    }.value
                } else {
                    stored = incoming
                }
                try Task.checkCancellation()
                return .changed(FeedRefreshUpdate(
                    claim: owned.claim,
                    id: target.id,
                    feed: stored,
                    etag: etag,
                    lastModified: lastModified
                ))
            } catch {
                await release(owned.claim)
                throw error
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return .cancelled
            }
            return .failed(error)
        }
    }

    static func run(
        targets: [FeedRefreshTarget],
        maxConcurrency: Int = defaultMaxConcurrency,
        visibility: AppVisibility? = nil,
        worker: @escaping @Sendable (FeedRefreshTarget) async -> FeedRefreshOutcome
    ) async -> FeedRefreshSweepResult {
        if let visibility {
            let active = await MainActor.run { visibility.isActive }
            guard active else {
                return FeedRefreshSweepResult(
                    anySucceeded: false,
                    completedSweep: false,
                    updates: [],
                    firstError: nil
                )
            }
        }
        guard !targets.isEmpty else {
            return FeedRefreshSweepResult(
                anySucceeded: false,
                completedSweep: true,
                updates: [],
                firstError: nil
            )
        }

        let limit = max(1, maxConcurrency)
        let gate = VisibilityGate(active: true)
        let sweepTask = Task { () -> FeedRefreshSweepResult in
            await executeSlidingWindow(
                targets: targets,
                limit: limit,
                gate: gate,
                worker: worker
            )
        }

        let visibilitySubscription: CancellableBox?
        if let visibility {
            visibilitySubscription = await MainActor.run {
                if !visibility.isActive {
                    gate.deactivate()
                    sweepTask.cancel()
                    return CancellableBox(nil)
                }
                let cancellable = visibility.$isActive.sink { active in
                    if !active {
                        gate.deactivate()
                        sweepTask.cancel()
                    }
                }
                return CancellableBox(cancellable)
            }
        } else {
            visibilitySubscription = nil
        }
        defer { visibilitySubscription?.cancel() }

        return await withTaskCancellationHandler {
            await sweepTask.value
        } onCancel: {
            sweepTask.cancel()
        }
    }

    private static func executeSlidingWindow(
        targets: [FeedRefreshTarget],
        limit: Int,
        gate: VisibilityGate,
        worker: @escaping @Sendable (FeedRefreshTarget) async -> FeedRefreshOutcome
    ) async -> FeedRefreshSweepResult {
        var nextIndex = 0
        var anySucceeded = false
        var completedSweep = true
        var pendingUpdates: [FeedRefreshUpdate] = []
        var firstError: Error?

        await withTaskGroup(of: FeedRefreshOutcome.self) { group in
            func enqueueNext() -> Bool {
                guard nextIndex < targets.count else { return false }
                guard !Task.isCancelled, gate.isActive else {
                    completedSweep = false
                    return false
                }
                let target = targets[nextIndex]
                nextIndex += 1
                group.addTask {
                    await worker(target)
                }
                return true
            }

            for _ in 0..<min(limit, targets.count) {
                if !enqueueNext() { break }
            }

            while let outcome = await group.next() {
                switch outcome {
                case .failed(let error):
                    if firstError == nil { firstError = error }
                case .cancelled:
                    break
                case .unchanged:
                    anySucceeded = true
                case .changed(let update):
                    anySucceeded = true
                    pendingUpdates.append(update)
                }

                if Task.isCancelled || !gate.isActive {
                    completedSweep = false
                    group.cancelAll()
                } else {
                    _ = enqueueNext()
                }
            }
        }

        if Task.isCancelled || !gate.isActive || nextIndex < targets.count {
            completedSweep = false
        }

        return FeedRefreshSweepResult(
            anySucceeded: anySucceeded,
            completedSweep: completedSweep,
            updates: pendingUpdates,
            firstError: firstError
        )
    }

    private final class VisibilityGate: @unchecked Sendable {
        private let lock = NSLock()
        private var active: Bool

        init(active: Bool) {
            self.active = active
        }

        var isActive: Bool {
            lock.withLock { active }
        }

        func deactivate() {
            lock.withLock { active = false }
        }
    }

    private final class CancellableBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancellable: AnyCancellable?

        init(_ cancellable: AnyCancellable?) {
            self.cancellable = cancellable
        }

        func cancel() {
            let stored = lock.withLock { () -> AnyCancellable? in
                let current = cancellable
                cancellable = nil
                return current
            }
            stored?.cancel()
        }
    }
}
#endif
