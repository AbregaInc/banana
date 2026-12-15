import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class WhatsAppPortraitTests: XCTestCase {
    private typealias Portrait = WhatsAppPortrait

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var now = Date(timeIntervalSince1970: 1_800_000_000)
        func read() -> Date { lock.withLock { now } }
        func advance(_ seconds: TimeInterval) { lock.withLock { now.addTimeInterval(seconds) } }
    }

    private final class Mac: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Portrait.Request] = []
        private var gate: CheckedContinuation<Void, Never>?
        private var holds = false
        private var answer: @Sendable (Portrait.Request) throws -> Portrait.Reply

        init(_ answer: @escaping @Sendable (Portrait.Request) throws -> Portrait.Reply) { self.answer = answer }

        var requests: [Portrait.Request] { lock.withLock { seen } }

        func answers(_ next: @escaping @Sendable (Portrait.Request) throws -> Portrait.Reply) { lock.withLock { answer = next } }

        func hold() { lock.withLock { holds = true } }

        func release() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                holds = false
                defer { gate = nil }
                return gate
            }
            waiting?.resume()
        }

        func fetch(_ request: Portrait.Request) async throws -> Portrait.Reply {
            let (held, answer) = lock.withLock { () -> (Bool, @Sendable (Portrait.Request) throws -> Portrait.Reply) in
                seen.append(request)
                return (holds, self.answer)
            }
            if held {
                await withCheckedContinuation { continuation in
                    let open = lock.withLock { () -> Bool in
                        if holds { gate = continuation }
                        return !holds
                    }
                    if open { continuation.resume() }
                }
            }
            return try answer(request)
        }
    }

    private let owner = "15550001111@s.whatsapp.net"
    private let phone = "15550002222@s.whatsapp.net"
    private let alias = "202@lid"
    private var root: URL!
    private var clock: Clock!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "whatsapp-portraits-" + UUID().uuidString)
        clock = Clock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func picture(side: Int = 96, noise: Bool = false) -> Data {
        var pixels = [UInt8](repeating: 180, count: side * side * 4)
        if noise { for index in pixels.indices { pixels[index] = UInt8.random(in: 0...255) } }
        let image = pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func found(_ bytes: Data, as identity: String, by owner: String? = nil) -> @Sendable (Portrait.Request) throws -> Portrait.Reply {
        let owner = owner ?? self.owner
        return { request in
            Portrait.reply(saved: bytes, identity: identity, modified: Date(timeIntervalSince1970: 1_700_000_000),
                           full: request.full, owner: owner, known: request.known)
        }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String] = []
        var all: [String] { lock.withLock { held } }
        func add(_ line: String) { lock.withLock { held.append(line) } }
    }

    private func store(_ mac: Mac, policy: WhatsAppPortraitStore.Policy = .init(), lines: Lines? = nil) -> WhatsAppPortraitStore {
        let clock = clock!
        return WhatsAppPortraitStore(directory: root, policy: policy, clock: { clock.read() }, report: lines.map { lines in { lines.add($0) } }) {
            try await mac.fetch($0)
        }
    }

    func testEachRequestIsJournaledWithItsOutcomeAndTheRunningTotal() async throws {
        let mac = Mac(found(picture(), as: phone))
        let lines = Lines()
        let portraits = store(mac, lines: lines)
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        mac.answers { [owner] request in Portrait.Reply(status: .none, ownerJID: owner, full: request.full) }
        _ = await portraits.image(owner: owner, identities: ["303@lid"], full: false)
        mac.answers(found(picture(), as: alias))
        _ = await portraits.image(owner: owner, identities: [alias], full: false)
        let journal = lines.all
        XCTAssertEqual(journal.count, 3)
        XCTAssertTrue(journal[0].hasPrefix("portrait request: image in ") && journal[0].hasSuffix(" ms, 1 saved"), journal[0])
        XCTAssertTrue(journal[1].hasPrefix("portrait request: none in ") && journal[1].hasSuffix(" ms, 1 saved"), journal[1])
        XCTAssertTrue(journal[2].hasSuffix(" ms, 2 saved"), journal[2])
        let total = await portraits.savedCount
        XCTAssertEqual(total, 2)
        for line in journal { XCTAssertFalse(line.contains("@"), line) }
    }

    func testRequestAndReplyKeepTheirWireShape() throws {
        XCTAssertEqual(Portrait.operation, "whatsapp.hub.portrait.v1")
        let request = Portrait.Request(jid: phone, full: true, known: "abc")
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        XCTAssertEqual(sent?["jid"] as? String, phone)
        XCTAssertEqual(sent?["full"] as? Bool, true)
        XCTAssertEqual(sent?["known"] as? String, "abc")
        XCTAssertEqual(try JSONDecoder().decode(Portrait.Request.self, from: Data(#"{"jid":"202@lid","full":false}"#.utf8)),
                       Portrait.Request(jid: alias, full: false, known: nil))

        let bytes = picture()
        let reply = Portrait.reply(saved: bytes, identity: alias, modified: Date(timeIntervalSince1970: 1_700_000_000.5),
                                   full: false, owner: owner, known: nil)
        XCTAssertEqual(reply.status, .image)
        XCTAssertEqual(reply.identity, alias)
        XCTAssertEqual(reply.ownerJID, owner)
        XCTAssertEqual(reply.modifiedMS, 1_700_000_000_500)
        XCTAssertEqual(reply.mimeType, "image/png")
        XCTAssertEqual(reply.version, Portrait.version(of: bytes))
        XCTAssertEqual(reply.dataBase64.flatMap { Data(base64Encoded: $0) }, bytes)
        XCTAssertEqual(try JSONDecoder().decode(Portrait.Reply.self, from: JSONEncoder().encode(reply)), reply)
        let bare = try JSONDecoder().decode(Portrait.Reply.self, from: Data(#"{"status":"none","ownerJID":"1@s.whatsapp.net","full":true}"#.utf8))
        XCTAssertEqual(bare, Portrait.Reply(status: .none, ownerJID: "1@s.whatsapp.net", full: true))
    }

    func testAKnownVersionIsAnsweredWithoutBytes() {
        let bytes = picture()
        let reply = Portrait.reply(saved: bytes, identity: phone, modified: Date(), full: false, owner: owner, known: Portrait.version(of: bytes))
        XCTAssertEqual(reply.status, .unchanged)
        XCTAssertNil(reply.dataBase64)
        XCTAssertEqual(Portrait.reply(saved: bytes, identity: phone, modified: Date(), full: false, owner: owner, known: "older").status, .image)
    }

    func testAReplyStaysWithinTheLinkFrame() throws {
        let large = picture(side: 600, noise: true)
        let limit = 150_000
        XCTAssertGreaterThan(large.count, limit)
        let reply = Portrait.reply(saved: large, identity: phone, modified: Date(), full: true, owner: owner, known: nil, maxBytes: limit)
        XCTAssertEqual(reply.status, .image)
        XCTAssertEqual(reply.mimeType, "image/jpeg")
        XCTAssertEqual(reply.version, Portrait.version(of: large))
        let sent = try XCTUnwrap(reply.dataBase64.flatMap { Data(base64Encoded: $0) })
        XCTAssertLessThanOrEqual(sent.count, limit)
        XCTAssertNotNil(Portrait.decode(sent, full: true))

        XCTAssertEqual(Portrait.reply(saved: large, identity: phone, modified: Date(), full: true, owner: owner, known: nil, maxBytes: 200).status, .unavailable)
        XCTAssertEqual(Portrait.reply(saved: Data("not a picture".utf8), identity: phone, modified: Date(), full: false, owner: owner, known: nil).status, .unavailable)

        let fullest = Portrait.Reply(status: .image, ownerJID: owner, full: true, identity: phone, version: String(repeating: "f", count: 32),
                                     modifiedMS: .max, mimeType: "image/jpeg",
                                     dataBase64: Data(count: Portrait.maxReplyBytes).base64EncodedString())
        XCTAssertLessThan(try JSONEncoder().encode(fullest).count + 4_096, DesktopCloudRelay.maximumFrame)
    }

    func testAPictureIsFoundUnderEitherIdentityOfOnePerson() async throws {
        let mac = Mac(found(picture(), as: alias))
        let first = store(mac)
        let fetched = await first.image(owner: owner, identities: [phone, alias], full: false)
        XCTAssertNotNil(fetched)
        XCTAssertEqual(mac.requests, [Portrait.Request(jid: phone, full: false, known: nil)])
        XCTAssertNotNil(first.cached(owner: owner, identities: [phone, alias], full: false))

        let relaunched = store(mac)
        let byAlias = await relaunched.image(owner: owner, identities: [alias], full: false)
        let byBoth = await relaunched.image(owner: owner, identities: [phone, alias], full: false)
        XCTAssertNotNil(byAlias)
        XCTAssertNotNil(byBoth)
        XCTAssertEqual(mac.requests.count, 1)

        _ = await relaunched.image(owner: owner, identities: [phone, alias], full: true)
        XCTAssertEqual(mac.requests.last, Portrait.Request(jid: phone, full: true, known: nil))
        mac.answers(found(picture(), as: phone, by: "15550009999@s.whatsapp.net"))
        let other = await relaunched.image(owner: "15550009999@s.whatsapp.net", identities: [phone, alias], full: false)
        XCTAssertNotNil(other)
        XCTAssertEqual(mac.requests.count, 3)
    }

    func testAPictureForAnotherAccountIsNotKept() async {
        let mac = Mac(found(picture(), as: phone, by: "15550009999@s.whatsapp.net"))
        let portraits = store(mac)
        let image = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNil(image)
        let relaunched = await store(mac).image(owner: owner, identities: [phone], full: false, savedOnly: true)
        XCTAssertNil(relaunched)
    }

    func testAMissingPictureIsRememberedThenAskedAgain() async {
        let owner = owner
        let mac = Mac { Portrait.Reply(status: .none, ownerJID: owner, full: $0.full) }
        let portraits = store(mac)
        for _ in 0..<3 {
            let image = await portraits.image(owner: owner, identities: [phone], full: false)
            XCTAssertNil(image)
        }
        XCTAssertEqual(mac.requests.count, 1)
        clock.advance(600)
        let relaunched = store(mac)
        let again = await relaunched.image(owner: owner, identities: [phone], full: false)
        XCTAssertNil(again)
        XCTAssertEqual(mac.requests.count, 1)
        clock.advance(301)
        mac.answers(found(picture(), as: phone))
        let appeared = await relaunched.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(appeared)
        XCTAssertEqual(mac.requests.count, 2)
    }

    func testASavedPictureShowsWhileItIsRefreshedOnceADay() async throws {
        let bytes = picture()
        let mac = Mac(found(bytes, as: phone))
        let portraits = store(mac)
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        clock.advance(86_399)
        let fresh = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(fresh)
        XCTAssertEqual(mac.requests.count, 1)

        clock.advance(2)
        mac.hold()
        let stale = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(stale)
        try await settled { mac.requests.count == 2 }
        XCTAssertEqual(mac.requests.last, Portrait.Request(jid: phone, full: false, known: Portrait.version(of: bytes)))
        mac.release()
        let root = root!
        try await settled {
            let index = (try? Data(contentsOf: root.appending(path: "index.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] } ?? [:]
            return index.values.compactMap { $0["checked"] as? Double } == [1_800_086_401]
        }

        clock.advance(86_399)
        let confirmed = await store(mac).image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(confirmed)
        XCTAssertEqual(mac.requests.count, 2)
    }

    func testAFailedRefreshWaitsBeforeTryingAgain() async throws {
        let mac = Mac(found(picture(), as: phone))
        let portraits = store(mac)
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        clock.advance(86_401)
        mac.answers { _ in throw URLError(.timedOut) }
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        try await settled { mac.requests.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        mac.answers(found(picture(), as: phone))
        clock.advance(899)
        let waiting = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(waiting)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(mac.requests.count, 2)
        clock.advance(2)
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        try await settled { mac.requests.count == 3 }
    }

    func testRowsAskingForOnePictureShareOneRequest() async throws {
        let mac = Mac(found(picture(), as: phone))
        mac.hold()
        let portraits = store(mac)
        let owner = owner, phone = phone
        let rows = (0..<5).map { _ in Task { await portraits.image(owner: owner, identities: [phone], full: false) != nil } }
        try await settled { mac.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        mac.release()
        for row in rows {
            let shown = await row.value
            XCTAssertTrue(shown)
        }
        XCTAssertEqual(mac.requests.count, 1)
    }

    func testARowThatLeftTheScreenIsNotFetched() async throws {
        let mac = Mac(found(picture(), as: phone))
        mac.hold()
        var policy = WhatsAppPortraitStore.Policy()
        policy.lanes = 1
        let portraits = store(mac, policy: policy)
        let owner = owner, phone = phone
        let visible = Task { await portraits.image(owner: owner, identities: [phone], full: false) != nil }
        try await settled { mac.requests.count == 1 }
        let scrolledAway = Task { await portraits.image(owner: owner, identities: ["303@lid"], full: false) != nil }
        try await Task.sleep(for: .milliseconds(50))
        scrolledAway.cancel()
        let abandoned = await scrolledAway.value
        XCTAssertFalse(abandoned)
        mac.release()
        let shown = await visible.value
        XCTAssertTrue(shown)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(mac.requests.map(\.jid), [phone])
    }

    func testAnOlderMacIsAskedOnceThenLeftAlone() async {
        let incompatible = DesktopPeerLink.Failure.incompatible.localizedDescription
        XCTAssertTrue(Portrait.declined(DesktopPeerLink.Failure.rejected(incompatible), incompatible: incompatible))
        XCTAssertFalse(Portrait.declined(DesktopPeerLink.Failure.timeout, incompatible: incompatible))

        let mac = Mac { _ in throw Portrait.Failure.declined }
        let portraits = store(mac)
        for row in 0..<20 {
            let image = await portraits.image(owner: owner, identities: ["\(row)@lid"], full: false)
            XCTAssertNil(image)
        }
        XCTAssertEqual(mac.requests.count, 1)
        clock.advance(3_599)
        _ = await portraits.image(owner: owner, identities: ["30@lid"], full: false)
        XCTAssertEqual(mac.requests.count, 1)
        clock.advance(2)
        mac.answers(found(picture(), as: "31@lid"))
        let updated = await portraits.image(owner: owner, identities: ["31@lid"], full: false)
        XCTAssertNotNil(updated)
        XCTAssertEqual(mac.requests.count, 2)
    }

    func testOneFailedPictureLeavesTheOthersAlone() async {
        let mac = Mac { [owner] request in
            if request.jid == "1@lid" { throw URLError(.timedOut) }
            return Portrait.Reply(status: .none, ownerJID: owner, full: request.full)
        }
        let portraits = store(mac)
        for row in 0..<10 {
            _ = await portraits.image(owner: owner, identities: ["\(row)@lid"], full: false)
        }
        XCTAssertEqual(mac.requests.count, 10)
        _ = await portraits.image(owner: owner, identities: ["1@lid"], full: false)
        XCTAssertEqual(mac.requests.count, 10)
        clock.advance(61)
        _ = await portraits.image(owner: owner, identities: ["1@lid"], full: false)
        XCTAssertEqual(mac.requests.count, 11)
    }

    func testACancelledRequestIsNotAFailureAndIsAskedAgain() async {
        let mac = Mac { _ in throw CancellationError() }
        let portraits = store(mac)
        for row in 0..<4 {
            _ = await portraits.image(owner: owner, identities: ["\(row)@lid"], full: false)
        }
        XCTAssertEqual(mac.requests.count, 4)
        mac.answers(found(picture(), as: "0@lid"))
        let image = await portraits.image(owner: owner, identities: ["0@lid"], full: false)
        XCTAssertNotNil(image)
    }

    private final class Batches: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [WhatsAppPortraitBatch.Request] = []
        private var answer: @Sendable (WhatsAppPortraitBatch.Request) throws -> WhatsAppPortraitBatch.Reply
        init(_ answer: @escaping @Sendable (WhatsAppPortraitBatch.Request) throws -> WhatsAppPortraitBatch.Reply) { self.answer = answer }
        var requests: [WhatsAppPortraitBatch.Request] { lock.withLock { seen } }
        func answers(_ next: @escaping @Sendable (WhatsAppPortraitBatch.Request) throws -> WhatsAppPortraitBatch.Reply) { lock.withLock { answer = next } }
        func fetch(_ request: WhatsAppPortraitBatch.Request) throws -> WhatsAppPortraitBatch.Reply {
            let answer = lock.withLock { () -> @Sendable (WhatsAppPortraitBatch.Request) throws -> WhatsAppPortraitBatch.Reply in
                seen.append(request)
                return self.answer
            }
            return try answer(request)
        }
    }

    private func store(_ mac: Mac, batches: Batches, lines: Lines? = nil) -> WhatsAppPortraitStore {
        let clock = clock!
        return WhatsAppPortraitStore(directory: root, clock: { clock.read() }, report: lines.map { lines in { lines.add($0) } },
                                     fetchMany: { try batches.fetch($0) }) { try await mac.fetch($0) }
    }

    func testABatchReplyCarriesManyPicturesWithinTheReplyCapAndLeavesTheRestUnanswered() throws {
        XCTAssertEqual(WhatsAppPortraitBatch.operation, "whatsapp.hub.portraits.v1")
        let bytes = picture()
        let asks = (0..<70).map { WhatsAppPortraitBatch.Ask(jid: "\($0)@lid", known: $0 == 1 ? Portrait.version(of: bytes) : nil) }
        let reply = WhatsAppPortraitBatch.reply(owner: owner, asks: asks + [asks[0]]) { jid in
            jid == "2@lid" ? nil : .init(identity: jid, bytes: bytes, modified: Date(timeIntervalSince1970: 1_700_000_000))
        }
        XCTAssertEqual(reply.answers.map(\.jid), (0..<WhatsAppPortraitBatch.maxPeople).map { "\($0)@lid" })
        XCTAssertEqual(reply.answers[0].portrait.status, .image)
        XCTAssertEqual(reply.answers[1].portrait.status, .unchanged)
        XCTAssertEqual(reply.answers[2].portrait.status, .unavailable)
        XCTAssertEqual(try JSONDecoder().decode(WhatsAppPortraitBatch.Reply.self, from: JSONEncoder().encode(reply)), reply)

        let one = bytes.base64EncodedString().utf8.count
        let tight = WhatsAppPortraitBatch.reply(owner: owner, asks: asks, maxBytes: one * 3 + 1) { jid in
            .init(identity: jid, bytes: bytes, modified: Date())
        }
        XCTAssertEqual(tight.answers.filter { $0.portrait.status == .image }.count, 3)
        XCTAssertEqual(tight.answers.count, 4)
        let wire = try JSONDecoder().decode(WhatsAppPortraitBatch.Request.self, from: Data(#"{"people":[{"jid":"202@lid"}],"later":1}"#.utf8))
        XCTAssertEqual(wire, .init(people: [.init(jid: alias, known: nil)]))
    }

    func testListedChatsAreFetchedTogetherBeforeAnyRowAsks() async throws {
        let bytes = picture()
        let mac = Mac(found(bytes, as: phone))
        let owner = owner
        let batches = Batches { request in
            WhatsAppPortraitBatch.reply(owner: owner, asks: request.people) { jid in
                jid == "3@lid" ? nil : .init(identity: jid, bytes: bytes, modified: Date(timeIntervalSince1970: 1_700_000_000))
            }
        }
        let lines = Lines()
        let portraits = store(mac, batches: batches, lines: lines)
        let people = (0..<100).map { ["\($0)@lid"] }
        let first = await portraits.prefetch(owner: owner, people: people)
        XCTAssertEqual(first, .init(asked: 100, saved: 99, pending: 1, requests: 2))
        XCTAssertEqual(batches.requests.map(\.people.count), [64, 36])
        XCTAssertEqual(lines.all.count, 2)
        XCTAssertTrue(lines.all[1].hasSuffix("99 saved in all"), lines.all[1])
        XCTAssertNotNil(portraits.cached(owner: owner, identities: ["7@lid"], full: false))
        let row = await portraits.image(owner: owner, identities: ["7@lid"], full: false)
        XCTAssertNotNil(row)
        XCTAssertTrue(mac.requests.isEmpty)

        let again = await portraits.prefetch(owner: owner, people: people)
        XCTAssertEqual(again, .init())
        clock.advance(61)
        let later = await portraits.prefetch(owner: owner, people: people)
        XCTAssertEqual(later, .init(asked: 1, saved: 0, pending: 1, requests: 1))
        XCTAssertEqual(batches.requests.last?.people, [.init(jid: "3@lid", known: nil)])
    }

    func testAMacWithoutBatchesDeclinesOnceAndRowsStillAskOneByOne() async {
        let mac = Mac(found(picture(), as: phone))
        let batches = Batches { _ in throw Portrait.Failure.declined }
        let portraits = store(mac, batches: batches)
        let none = await portraits.prefetch(owner: owner, people: [[phone], [alias]])
        XCTAssertEqual(none, .init())
        _ = await portraits.prefetch(owner: owner, people: [[phone], [alias]])
        XCTAssertEqual(batches.requests.count, 1)
        let row = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(row)
        XCTAssertEqual(mac.requests.count, 1)
    }

    func testAFailedOrCancelledBatchDoesNotPauseTheRows() async {
        let mac = Mac(found(picture(), as: phone))
        let batches = Batches { _ in throw URLError(.timedOut) }
        let portraits = store(mac, batches: batches)
        _ = await portraits.prefetch(owner: owner, people: [[alias]])
        batches.answers { _ in throw CancellationError() }
        _ = await portraits.prefetch(owner: owner, people: [[alias]])
        _ = await portraits.prefetch(owner: owner, people: [[alias]])
        XCTAssertEqual(batches.requests.count, 3)
        let row = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertNotNil(row)
    }

    func testAnUnreachableMacPausesEveryRow() async {
        let mac = Mac { _ in throw URLError(.cannotConnectToHost) }
        let portraits = store(mac)
        for row in 0..<10 {
            let image = await portraits.image(owner: owner, identities: ["\(row)@lid"], full: false)
            XCTAssertNil(image)
        }
        XCTAssertEqual(mac.requests.count, 2)
        clock.advance(RetryPause.first + 1)
        _ = await portraits.image(owner: owner, identities: ["11@lid"], full: false)
        XCTAssertEqual(mac.requests.count, 3)
        mac.answers(found(picture(), as: "12@lid"))
        await portraits.resume()
        let back = await portraits.image(owner: owner, identities: ["12@lid"], full: false)
        XCTAssertNotNil(back)
    }

    func testSavedOnlyNeverAsksTheMac() async {
        let mac = Mac(found(picture(), as: phone))
        let portraits = store(mac)
        let image = await portraits.image(owner: owner, identities: [phone], full: false, savedOnly: true)
        XCTAssertNil(image)
        XCTAssertTrue(mac.requests.isEmpty)
    }

    func testPicturesStayOutOfBackupsAndClearWithTheAccount() async throws {
        let mac = Mac(found(picture(), as: phone))
        let portraits = store(mac)
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: Portrait.fileName(identity: owner + "\n" + phone, full: false)).path))
        await portraits.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertNil(portraits.cached(owner: owner, identities: [phone], full: false))
        _ = await portraits.image(owner: owner, identities: [phone], full: false)
        XCTAssertEqual(mac.requests.count, 2)
    }

    private func settled(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The expected request never happened")
    }
}
