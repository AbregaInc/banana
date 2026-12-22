import XCTest

final class FeedParserTests: XCTestCase {
    private let url = URL(string: "https://feed.example.test/rss")!
    private let feed = Data("""
    <rss version="2.0"><channel><title>Test show</title><item><guid>one</guid>
    <title>One</title><enclosure url="https://feed.example.test/one.mp3" type="audio/mpeg" length="100"/>
    </item></channel></rss>
    """.utf8)

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FeedStatusProtocol.self]
        return URLSession(configuration: configuration)
    }

    func testErrorResponseCannotReplaceASavedFeedEvenWithValidRSS() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        for status in [401, 403, 404, 429, 500, 503] {
            FeedStatusProtocol.response = (status, feed)
            do {
                _ = try await FeedParser.load(url, session: session)
                XCTFail("HTTP \(status) must not publish a fresh feed")
            } catch let error as FeedError {
                guard case .network(let message) = error else { return XCTFail("Expected HTTP failure, got \(error)") }
                XCTAssertTrue(message.contains(String(status)))
            }
        }
    }

    func testNotModifiedDoesNotParseItsEmptyBody() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        FeedStatusProtocol.response = (304, Data())
        guard case .unchanged = try await FeedParser.load(url, etag: "test", session: session) else {
            return XCTFail("304 must keep the existing catalogue")
        }
    }

    func testSuccessParsesTheFeedAndKeepsItsValidators() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        FeedStatusProtocol.response = (200, feed)
        guard case let .fresh(parsed, etag, _) = try await FeedParser.load(url, session: session) else {
            return XCTFail("Expected a parsed feed")
        }
        XCTAssertEqual(parsed.title, "Test show")
        XCTAssertEqual(parsed.episodes.count, 1)
        XCTAssertEqual(etag, "test")
    }

    func testItemLimitKeepsTheCompleteFeedOrRejectsTheUpdate() throws {
        func archive(_ count: Int) -> Data {
            var xml = "<rss><channel>"
            for index in 0..<count {
                xml += "<item><title>Episode \(index)</title><enclosure url=\"https://feed.example.test/\(index).mp3\"/></item>"
            }
            return Data((xml + "</channel></rss>").utf8)
        }
        XCTAssertEqual(try FeedParser.parse(archive(FeedParser.maximumItems)).episodes.count, FeedParser.maximumItems)
        XCTAssertThrowsError(try FeedParser.parse(archive(FeedParser.maximumItems + 1))) { error in
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }
    }

    func testBoundedPublisherResponseAcceptsTheLimitAndRejectsAnExtraChunk() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        FeedStatusProtocol.response = (200, Data([1,2,3,4]))
        let result = try await PublisherDownload.read(URLRequest(url: url), session: session, limit: 4)
        XCTAssertEqual(result.0, Data([1,2,3,4]))
        do {
            _ = try await PublisherDownload.read(URLRequest(url: url), session: session, limit: 3)
            XCTFail("The oversized response was accepted")
        } catch let error as URLError { XCTAssertEqual(error.code, .dataLengthExceedsMaximum) }
    }

    func testArtworkDiskEnforcesBytesAndCountAcrossReopening() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ArtworkDisk(directory: dir, fileLimit: 6, capacity: 12, countLimit: 3)
        for index in 0..<8 {
            cache.write(Data(repeating: UInt8(index), count: 4), to: dir.appending(path: String(index)))
        }
        let last = dir.appending(path: "7")
        XCTAssertEqual(cache.read(last), Data(repeating: 7, count: 4))
        let tooLarge = dir.appending(path: "large")
        try Data(repeating: 1, count: 7).write(to: tooLarge)
        var expired = dir.appending(path: "expired")
        try Data([1]).write(to: expired)
        var dates = URLResourceValues()
        dates.contentAccessDate = Date().addingTimeInterval(-61 * 86_400)
        dates.contentModificationDate = dates.contentAccessDate
        try expired.setResourceValues(dates)
        let reopened = ArtworkDisk(directory: dir, fileLimit: 6, capacity: 12, countLimit: 3)
        XCTAssertNil(reopened.read(tooLarge))
        XCTAssertNil(reopened.read(expired))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expired.path(percentEncoded: false)))
        XCTAssertEqual(reopened.read(last)?.count, 4)
        XCTAssertLessThanOrEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).count, 3)
    }
}

private final class FeedStatusProtocol: URLProtocol {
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
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: ["ETag": "test"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
