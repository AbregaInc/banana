import XCTest

final class FeedRefreshSweepTests: XCTestCase {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DelayedFeedURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func makeCatalog() throws -> (PodcastCatalog, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FeedRefreshSweepTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalog = try PodcastCatalog.open(at: directory.appending(path: "catalog.sqlite"))
        return (catalog, directory)
    }

    private func rssData(showTitle: String, episodeIDs: [String], pubDate: String = "Tue, 10 Jun 2025 12:00:00 +0000") -> Data {
        let items = episodeIDs.map { id in
            """
            <item>
              <guid>\(id)</guid>
              <title>Episode \(id)</title>
              <pubDate>\(pubDate)</pubDate>
              <enclosure url="https://cdn.example.test/\(id).mp3" type="audio/mpeg" length="1024"/>
            </item>
            """
        }.joined()
        return Data("""
        <rss version="2.0"><channel><title>\(showTitle)</title>\(items)</channel></rss>
        """.utf8)
    }

    override func tearDown() {
        DelayedFeedURLProtocol.reset()
        super.tearDown()
    }

    func testMockNetworkBenchmarkOverlapsRequestsUpToConcurrencyCapAndBeatsSequential() async throws {
        XCTAssertGreaterThan(FeedRefreshSweep.defaultMaxConcurrency, 1)
        XCTAssertLessThanOrEqual(FeedRefreshSweep.defaultMaxConcurrency, 6)

        let (catalog, tempDir) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let feedCount = 24
        let perFeedDelay: TimeInterval = 0.04
        var targets: [FeedRefreshTarget] = []
        var routes: [URL: DelayedFeedRoute] = [:]
        for index in 0..<feedCount {
            let url = URL(string: "https://benchmark.example.test/feed-\(index).xml")!
            targets.append(FeedRefreshTarget(id: UUID(), feedURL: url))
            routes[url] = DelayedFeedRoute(
                statusCode: 200,
                delay: perFeedDelay,
                etag: "etag-\(index)",
                data: rssData(showTitle: "Show \(index)", episodeIDs: ["bench-\(index)-1"])
            )
        }
        DelayedFeedURLProtocol.configure(routes: routes)

        let store = ReservationBox()
        let start = ContinuousClock.now
        let result = await FeedRefreshSweep.run(
            targets: targets,
            maxConcurrency: FeedRefreshSweep.defaultMaxConcurrency
        ) { target in
            await FeedRefreshSweep.refreshFeed(
                target,
                session: session,
                catalog: catalog,
                reserve: { episodes, feedURL in
                    try await store.reserve(episodes, for: feedURL)
                },
                release: { claim in
                    await store.release(claim)
                }
            )
        }
        let elapsed = ContinuousClock.now - start

        XCTAssertTrue(result.completedSweep)
        XCTAssertTrue(result.anySucceeded)
        XCTAssertNil(result.firstError)
        XCTAssertEqual(result.updates.count, feedCount)
        XCTAssertTrue(result.updates.allSatisfy { $0.feed.episodeSnapshot != nil })

        let stats = DelayedFeedURLProtocol.snapshot()
        XCTAssertGreaterThan(stats.maxInFlight, 1, "Refresh sweep must overlap feeds concurrently")
        XCTAssertLessThanOrEqual(stats.maxInFlight, FeedRefreshSweep.defaultMaxConcurrency)
        XCTAssertLessThan(elapsed, .milliseconds(700), "Concurrent refresh must beat sequential latency")

        for update in result.updates {
            await store.release(update.claim)
        }
        let empty = await store.isEmpty
        XCTAssertTrue(empty)
    }

    func testSlowOrFailingFeedDoesNotBlockUnrelatedHealthyFeeds() async throws {
        let (catalog, tempDir) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let slowURL = URL(string: "https://hosts.example.test/slow.xml")!
        let failingURL = URL(string: "https://hosts.example.test/failing.xml")!
        var targets: [FeedRefreshTarget] = [
            FeedRefreshTarget(id: UUID(), feedURL: slowURL),
            FeedRefreshTarget(id: UUID(), feedURL: failingURL),
        ]
        var routes: [URL: DelayedFeedRoute] = [
            slowURL: DelayedFeedRoute(
                statusCode: 200,
                delay: 0.45,
                etag: "slow",
                data: rssData(showTitle: "Slow Show", episodeIDs: ["slow-1"])
            ),
            failingURL: DelayedFeedRoute(
                statusCode: 503,
                delay: 0.01,
                etag: nil,
                data: Data("unavailable".utf8)
            ),
        ]
        var healthyURLs: [URL] = []
        for index in 0..<8 {
            let url = URL(string: "https://hosts.example.test/fast-\(index).xml")!
            healthyURLs.append(url)
            targets.append(FeedRefreshTarget(id: UUID(), feedURL: url))
            routes[url] = DelayedFeedRoute(
                statusCode: 200,
                delay: 0.02,
                etag: "fast-\(index)",
                data: rssData(showTitle: "Fast \(index)", episodeIDs: ["fast-\(index)-1"])
            )
        }
        DelayedFeedURLProtocol.configure(routes: routes)

        let store = ReservationBox()
        let completionRecorder = CompletionRecorder()
        let result = await FeedRefreshSweep.run(
            targets: targets,
            maxConcurrency: FeedRefreshSweep.defaultMaxConcurrency
        ) { target in
            let outcome = await FeedRefreshSweep.refreshFeed(
                target,
                session: session,
                catalog: catalog,
                reserve: { episodes, feedURL in
                    try await store.reserve(episodes, for: feedURL)
                },
                release: { claim in
                    await store.release(claim)
                }
            )
            completionRecorder.record(target.feedURL)
            return outcome
        }

        XCTAssertTrue(result.completedSweep)
        XCTAssertTrue(result.anySucceeded)
        XCTAssertNotNil(result.firstError)
        XCTAssertEqual(result.updates.count, 9)

        let order = completionRecorder.order()
        let slowPosition = try XCTUnwrap(order.firstIndex(of: slowURL))
        for url in healthyURLs {
            let fastPosition = try XCTUnwrap(order.firstIndex(of: url))
            XCTAssertLessThan(fastPosition, slowPosition, "Slow host must not block unrelated healthy feeds")
        }

        for update in result.updates {
            await store.release(update.claim)
        }
        let empty = await store.isEmpty
        XCTAssertTrue(empty)
    }

    func testConcurrentRefreshesResolveSharedEpisodeOwnershipAndReleaseAllClaims() async throws {
        let (catalog, tempDir) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let urlA = URL(string: "https://ownership.example.test/a.xml")!
        let urlB = URL(string: "https://ownership.example.test/b.xml")!
        let targets = [
            FeedRefreshTarget(id: UUID(), feedURL: urlA),
            FeedRefreshTarget(id: UUID(), feedURL: urlB),
        ]
        DelayedFeedURLProtocol.configure(routes: [
            urlA: DelayedFeedRoute(
                statusCode: 200,
                delay: 0.02,
                etag: "a",
                data: rssData(showTitle: "Show A", episodeIDs: ["shared-ep", "only-a"])
            ),
            urlB: DelayedFeedRoute(
                statusCode: 200,
                delay: 0.02,
                etag: "b",
                data: rssData(showTitle: "Show B", episodeIDs: ["shared-ep", "only-b"])
            ),
        ])

        let store = ReservationBox()
        let result = await FeedRefreshSweep.run(targets: targets, maxConcurrency: 4) { target in
            await FeedRefreshSweep.refreshFeed(
                target,
                session: session,
                catalog: catalog,
                reserve: { episodes, feedURL in
                    try await store.reserve(episodes, for: feedURL)
                },
                release: { claim in
                    await store.release(claim)
                }
            )
        }

        XCTAssertTrue(result.completedSweep)
        XCTAssertEqual(result.updates.count, 2)
        let sharedOwners = result.updates.filter { $0.feed.episodeIDs().contains("shared-ep") }
        XCTAssertEqual(sharedOwners.count, 1, "Shared episode ID must belong to exactly one show")
        XCTAssertTrue(result.updates.contains { $0.feed.episodeIDs().contains("only-a") })
        XCTAssertTrue(result.updates.contains { $0.feed.episodeIDs().contains("only-b") })

        for update in result.updates {
            await store.release(update.claim)
        }
        let emptyAfterSuccess = await store.isEmpty
        XCTAssertTrue(emptyAfterSuccess)

        let cancelledTask = Task {
            await FeedRefreshSweep.refreshFeed(
                targets[0],
                session: session,
                catalog: catalog,
                reserve: { episodes, feedURL in
                    let owned = try await store.reserve(episodes, for: feedURL)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return owned
                },
                release: { claim in
                    await store.release(claim)
                }
            )
        }
        let cancelledOutcome = await cancelledTask.value
        guard case .cancelled = cancelledOutcome else {
            return XCTFail("Expected cancelled outcome when task cancels after reservation")
        }
        let emptyAfterCancel = await store.isEmpty
        XCTAssertTrue(emptyAfterCancel, "Cancelled feed refresh must release its reservation claim")
    }

    @MainActor
    func testMovingToBackgroundCancelsInFlightFetchesWithoutAdvancingRefreshTimestamp() async throws {
        let (catalog, tempDir) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        var targets: [FeedRefreshTarget] = []
        var routes: [URL: DelayedFeedRoute] = [:]
        for index in 0..<12 {
            let url = URL(string: "https://bg.example.test/feed-\(index).xml")!
            targets.append(FeedRefreshTarget(id: UUID(), feedURL: url))
            let delay: TimeInterval = index < 2 ? 0.02 : 2.0
            routes[url] = DelayedFeedRoute(
                statusCode: 200,
                delay: delay,
                etag: "bg-\(index)",
                data: rssData(showTitle: "BG \(index)", episodeIDs: ["bg-\(index)-1"])
            )
        }
        DelayedFeedURLProtocol.configure(routes: routes)

        let visibility = AppVisibility()
        let store = ReservationBox()
        let finishedCounter = AtomicCounter()
        let start = ContinuousClock.now
        let result = await FeedRefreshSweep.run(
            targets: targets,
            maxConcurrency: FeedRefreshSweep.defaultMaxConcurrency,
            visibility: visibility
        ) { target in
            let outcome = await FeedRefreshSweep.refreshFeed(
                target,
                session: session,
                catalog: catalog,
                reserve: { episodes, feedURL in
                    try await store.reserve(episodes, for: feedURL)
                },
                release: { claim in
                    await store.release(claim)
                }
            )
            if case .changed = outcome, finishedCounter.increment() == 2 {
                await MainActor.run {
                    visibility.set(active: false)
                }
            }
            return outcome
        }
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(elapsed, .seconds(1), "Background transition must cancel in-flight fetches promptly")
        XCTAssertFalse(result.completedSweep)
        XCTAssertTrue(result.anySucceeded)
        XCTAssertFalse(result.anySucceeded && result.completedSweep)
        XCTAssertGreaterThanOrEqual(result.updates.count, 2)
        XCTAssertLessThan(result.updates.count, targets.count)

        let stats = DelayedFeedURLProtocol.snapshot()
        XCTAssertGreaterThan(stats.cancelledCount, 0, "In-flight URL tasks must be cancelled on backgrounding")

        for update in result.updates {
            await store.release(update.claim)
        }
        let empty = await store.isEmpty
        XCTAssertTrue(empty)
    }

    @MainActor
    func testStartingSweepInBackgroundDispatchesNoFeedsAndDoesNotCompleteSweep() async {
        let visibility = AppVisibility()
        visibility.set(active: false)
        let invoked = AtomicCounter()
        let targets = (0..<4).map { index in
            FeedRefreshTarget(id: UUID(), feedURL: URL(string: "https://inactive.example.test/\(index).xml")!)
        }

        let result = await FeedRefreshSweep.run(
            targets: targets,
            maxConcurrency: FeedRefreshSweep.defaultMaxConcurrency,
            visibility: visibility
        ) { _ in
            _ = invoked.increment()
            return .unchanged
        }

        XCTAssertFalse(result.completedSweep)
        XCTAssertFalse(result.anySucceeded)
        XCTAssertTrue(result.updates.isEmpty)
        XCTAssertEqual(invoked.value, 0)
    }

    func testConcurrentFeedParsingParsesRFC822DatesSafely() async throws {
        let samples: [(String, TimeInterval)] = [
            ("Tue, 10 Jun 2025 12:00:00 +0000", 1_749_556_800),
            ("Wed, 11 Jun 2025 15:30:00 GMT", 1_749_655_800),
            ("12 Jun 2025 08:15:00 +0000", 1_749_716_100),
            ("Fri, 13 Jun 2025 09:45 +0000", 1_749_807_900),
        ]
        let payloads = (0..<32).map { index -> (Data, TimeInterval) in
            let sample = samples[index % samples.count]
            let data = rssData(showTitle: "Date Show \(index)", episodeIDs: ["ep-\(index)"], pubDate: sample.0)
            return (data, sample.1)
        }

        try await withThrowingTaskGroup(of: (Date?, TimeInterval).self) { group in
            for (data, expected) in payloads {
                group.addTask {
                    let parsed = try FeedParser.parse(data)
                    return (parsed.episodes.first?.pubDate, expected)
                }
            }
            for try await (actual, expected) in group {
                let date = try XCTUnwrap(actual)
                XCTAssertEqual(date.timeIntervalSince1970, expected, accuracy: 1.0)
            }
        }
    }
}

@MainActor
private final class ReservationBox {
    private var podcasts: [Podcast] = []
    private var reservations = EpisodeReservations()

    var isEmpty: Bool { reservations.isEmpty }

    func reserve(_ episodes: [Episode], for feed: URL) async throws -> (kept: [Episode], claim: EpisodeReservations.Claim) {
        try Task.checkCancellation()
        let snapshot = podcasts
        let available = try await Task.detached(priority: .utility) {
            try EpisodeOwnership.unclaimed(episodes, feedURL: feed, among: snapshot)
        }.value
        try Task.checkCancellation()
        return reservations.reserve(available.kept, for: feed)
    }

    func release(_ claim: EpisodeReservations.Claim) {
        reservations.release(claim)
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class CompletionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func record(_ url: URL) {
        lock.withLock { urls.append(url) }
    }

    func order() -> [URL] {
        lock.withLock { urls }
    }
}

private struct DelayedFeedRoute: Sendable {
    let statusCode: Int
    let delay: TimeInterval
    let etag: String?
    let data: Data
}

private struct DelayedFeedStats: Sendable {
    let maxInFlight: Int
    let startedCount: Int
    let cancelledCount: Int
}

private final class DelayedFeedURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var routes: [URL: DelayedFeedRoute] = [:]
    private static var inFlight = 0
    private static var maxInFlight = 0
    private static var startedCount = 0
    private static var cancelledCount = 0

    private let stateLock = NSLock()
    private var workItem: DispatchWorkItem?
    private var finished = false

    static func configure(routes: [URL: DelayedFeedRoute]) {
        lock.withLock {
            self.routes = routes
            inFlight = 0
            maxInFlight = 0
            startedCount = 0
            cancelledCount = 0
        }
    }

    static func reset() {
        configure(routes: [:])
    }

    static func snapshot() -> DelayedFeedStats {
        lock.withLock {
            DelayedFeedStats(
                maxInFlight: maxInFlight,
                startedCount: startedCount,
                cancelledCount: cancelledCount
            )
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let route: DelayedFeedRoute? = Self.lock.withLock {
            Self.startedCount += 1
            Self.inFlight += 1
            if Self.inFlight > Self.maxInFlight {
                Self.maxInFlight = Self.inFlight
            }
            return Self.routes[url]
        }
        guard let route else {
            Self.lock.withLock { Self.inFlight -= 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let shouldDeliver = self.stateLock.withLock { () -> Bool in
                guard !self.finished else { return false }
                self.finished = true
                return true
            }
            guard shouldDeliver else { return }
            Self.lock.withLock { Self.inFlight -= 1 }

            var headers: [String: String] = ["Content-Type": "application/rss+xml"]
            if let etag = route.etag { headers["ETag"] = etag }
            let response = HTTPURLResponse(
                url: url,
                statusCode: route.statusCode,
                httpVersion: nil,
                headerFields: headers
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: route.data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        stateLock.withLock { workItem = item }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + route.delay, execute: item)
    }

    override func stopLoading() {
        let pending = stateLock.withLock { () -> DispatchWorkItem? in
            guard !finished else { return nil }
            finished = true
            let item = workItem
            workItem = nil
            return item
        }
        if let pending {
            pending.cancel()
            Self.lock.withLock {
                Self.inFlight -= 1
                Self.cancelledCount += 1
            }
        }
    }
}
