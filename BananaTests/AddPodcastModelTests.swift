import XCTest

final class AddPodcastModelTests: XCTestCase {
    private let sampleResult = PodcastSearchResult(
        id: 101,
        title: "Sleep Stories",
        author: "Calm Studio",
        feedURL: URL(string: "https://feed.example.test/sleep.xml")!,
        artworkURL: URL(string: "https://feed.example.test/art.jpg")
    )

    private func searchSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PodcastSearchStatusProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    func testPodcastSearchRejectsNon2xxStatusCodesWithDescriptiveError() async throws {
        let session = searchSession()
        defer { session.invalidateAndCancel() }
        let body = Data("<html>Error</html>".utf8)
        for status in [400, 403, 404, 429, 500, 503] {
            PodcastSearchStatusProtocol.response = (status, body)
            do {
                _ = try await PodcastSearch.search("sleep", session: session)
                XCTFail("HTTP \(status) must fail instead of succeeding")
            } catch let error as PodcastSearchError {
                XCTAssertEqual(error, .httpStatus(status))
                XCTAssertTrue(error.errorDescription?.contains(String(status)) == true)
            }
        }
    }

    func testPodcastSearchDecodesValid200Response() async throws {
        let session = searchSession()
        defer { session.invalidateAndCancel() }
        let json = Data("""
        {
          "results": [
            {
              "collectionId": 42,
              "collectionName": "Slow Radio",
              "artistName": "BBC",
              "feedUrl": "https://feed.example.test/slow.xml",
              "artworkUrl600": "https://feed.example.test/slow.jpg"
            },
            {
              "collectionId": 43,
              "collectionName": "Missing Feed"
            }
          ]
        }
        """.utf8)
        PodcastSearchStatusProtocol.response = (200, json)
        let results = try await PodcastSearch.search("slow", session: session)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].id, 42)
        XCTAssertEqual(results[0].title, "Slow Radio")
        XCTAssertEqual(results[0].author, "BBC")
        XCTAssertEqual(results[0].feedURL, URL(string: "https://feed.example.test/slow.xml"))
        XCTAssertEqual(results[0].artworkURL, URL(string: "https://feed.example.test/slow.jpg"))
    }

    @MainActor
    func testTypingSuppressesEmptyStateDuringDebounceThenLoadsResults() async {
        var searchedTerms: [String] = []
        let expected = sampleResult
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(80),
            search: { term in
                searchedTerms.append(term)
                return [expected]
            }
        )

        model.query = "sleep"
        model.handleQueryChange("sleep")

        XCTAssertEqual(model.searchState, .debouncing)
        XCTAssertTrue(searchedTerms.isEmpty)

        let loaded = await waitUntil { model.searchState == .loaded }
        XCTAssertTrue(loaded)
        XCTAssertEqual(searchedTerms, ["sleep"])
        XCTAssertEqual(model.results, [expected])
    }

    @MainActor
    func testEmptySearchResultsTransitionToEmptyOnlyAfterSearchFinishes() async {
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(30),
            search: { _ in [] }
        )

        model.query = "zzznomatch"
        model.handleQueryChange("zzznomatch")
        XCTAssertEqual(model.searchState, .debouncing)

        let becameEmpty = await waitUntil { model.searchState == .empty }
        XCTAssertTrue(becameEmpty)
        XCTAssertTrue(model.results.isEmpty)
    }

    @MainActor
    func testSupersededQueriesCancelEarlierSearches() async {
        var invoked: [String] = []
        let finalResult = sampleResult
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(40),
            search: { term in
                invoked.append(term)
                if term == "sle" {
                    try await Task.sleep(for: .milliseconds(200))
                    return []
                }
                return [finalResult]
            }
        )

        model.query = "sle"
        model.handleQueryChange("sle")
        try? await Task.sleep(for: .milliseconds(10))
        model.query = "sleep"
        model.handleQueryChange("sleep")

        let loaded = await waitUntil { model.searchState == .loaded }
        XCTAssertTrue(loaded)
        XCTAssertEqual(invoked, ["sleep"])
        XCTAssertEqual(model.results, [finalResult])
    }

    @MainActor
    func testSearchFailureShowsFailedStateAndRetryRecoversImmediately() async {
        var attempts = 0
        let expected = sampleResult
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(20),
            search: { _ in
                attempts += 1
                if attempts == 1 {
                    throw PodcastSearchError.httpStatus(503)
                }
                return [expected]
            }
        )

        model.query = "sleep"
        model.handleQueryChange("sleep")

        let failed = await waitUntil {
            if case .failed = model.searchState { return true }
            return false
        }
        XCTAssertTrue(failed)
        XCTAssertTrue(model.results.isEmpty)
        if case .failed(let message) = model.searchState {
            XCTAssertTrue(message.contains("503"))
        } else {
            XCTFail("Expected failed search state")
        }

        model.retrySearch()
        let recovered = await waitUntil { model.searchState == .loaded }
        XCTAssertTrue(recovered)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(model.results, [expected])
    }

    @MainActor
    func testURLQueryResetsSearchStateToIdleWithoutSearching() async {
        var searchCalled = false
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(20),
            search: { _ in
                searchCalled = true
                return []
            }
        )

        model.query = "https://feed.example.test/rss.xml"
        model.handleQueryChange(model.query)

        XCTAssertTrue(model.looksLikeURL)
        XCTAssertEqual(model.searchState, .idle)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(searchCalled)
    }

    @MainActor
    func testRetryableSubscriptionFailurePreservesQueryAndResultsThenRecoversOnRetry() async {
        let expected = sampleResult
        let createdID = UUID()
        var subscribeAttempts: [String] = []
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(20),
            search: { _ in [expected] },
            subscribe: { url in
                subscribeAttempts.append(url)
                if subscribeAttempts.count == 1 {
                    throw FeedError.network("offline")
                }
                return createdID
            }
        )

        model.query = "sleep"
        model.handleQueryChange("sleep")
        let loaded = await waitUntil { model.searchState == .loaded }
        XCTAssertTrue(loaded)

        let feedURL = expected.feedURL.absoluteString
        let firstOutcome = await model.subscribe(to: feedURL)
        XCTAssertNil(firstOutcome)
        XCTAssertFalse(model.isSubscribing)
        XCTAssertEqual(model.query, "sleep")
        XCTAssertEqual(model.results, [expected])
        XCTAssertEqual(model.searchState, .loaded)
        XCTAssertEqual(model.subscriptionError?.retryURL, feedURL)
        XCTAssertTrue(model.subscriptionError?.message.contains("offline") == true)

        let retryOutcome = await model.retrySubscription()
        XCTAssertEqual(retryOutcome, createdID)
        XCTAssertNil(model.subscriptionError)
        XCTAssertEqual(subscribeAttempts, [feedURL, feedURL])
    }

    @MainActor
    func testNonRetryableSubscriptionErrorsOmitRetryURL() async {
        let cases: [PodcastSubscriptionError] = [
            .invalidURL,
            .alreadySubscribed,
            .catalogUnavailable,
            .emptyURL,
        ]
        for expectedError in cases {
            let model = AddPodcastModel(subscribe: { _ in throw expectedError })
            let outcome = await model.subscribe(to: "https://feed.example.test/rss.xml")
            XCTAssertNil(outcome)
            XCTAssertEqual(model.subscriptionError?.message, expectedError.errorDescription)
            XCTAssertNil(model.subscriptionError?.retryURL)
        }
    }

    @MainActor
    func testEditingQueryAndDismissClearSubscriptionError() async {
        let model = AddPodcastModel(
            debounceDuration: .milliseconds(20),
            search: { _ in [] },
            subscribe: { _ in throw FeedError.network("timeout") }
        )

        _ = await model.subscribe(to: "https://feed.example.test/rss.xml")
        XCTAssertNotNil(model.subscriptionError)

        model.dismissSubscriptionError()
        XCTAssertNil(model.subscriptionError)

        _ = await model.subscribe(to: "https://feed.example.test/rss.xml")
        XCTAssertNotNil(model.subscriptionError)

        model.query = "calm"
        model.handleQueryChange("calm")
        XCTAssertNil(model.subscriptionError)
    }
}

private final class PodcastSearchStatusProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var storedResponse = (200, Data())
    static var response: (Int, Data) {
        get { lock.lock(); defer { lock.unlock() }; return storedResponse }
        set { lock.lock(); defer { lock.unlock() }; storedResponse = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.response
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
