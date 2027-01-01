import XCTest
import GRDB

final class MailCloudPullTests: XCTestCase {
    static let account = "a@example.com"
    typealias Entry = MailCloudFeedPage.Entry

    static func full(_ id: String, thread: String? = nil, date: Int64, history: UInt64 = 100) -> GmailMessage {
        let json = """
        {"id":"\(id)","threadId":"\(thread ?? "t-" + id)","historyId":"\(history)","internalDate":"\(date)","labelIds":["INBOX"],
         "payload":{"partId":"0","mimeType":"text/plain","headers":[{"name":"From","value":"sender@example.com"},{"name":"Subject","value":"S \(id)"}],
         "body":{"size":5,"data":"SGVsbG8"}}}
        """
        return try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }

    actor Cloud: MailCloudFeedSource {
        var entries: [Entry] = []
        var enumerationComplete = true
        var feedUnavailable = false
        var pageCalls = 0
        func configureFeed(complete: Bool = true, unavailable: Bool = false) { enumerationComplete = complete; feedUnavailable = unavailable }
        var accountEntries: [String: [Entry]] = [:]
        var held: [String: GmailMessage] = [:]
        var goneIDs = Set<String>()
        var texts: [String: [MailCloudText.Part]] = [:]
        func holdText(_ id: String, _ parts: [MailCloudText.Part]) { texts[id] = parts }
        func markGone(_ ids: [String]) { goneIDs.formUnion(ids) }
        func append(_ more: [Entry]) { entries += more }
        var asked: [[String]] = []
        var askedAccounts: [String] = []
        var nextAnswer: [MailCloudContent]?
        func answerOnce(_ values: [MailCloudContent]) { nextAnswer = values }
        var attempts = 0
        var failure: Error?
        var failuresLeft = Int.max
        var latency: Duration = .zero
        func set(_ entries: [Entry]) { self.entries = entries }
        func set(_ entries: [Entry], for account: String) { accountEntries[account] = entries }
        func hold(_ messages: [GmailMessage]) { for m in messages { held[m.id!] = m } }
        func fail(_ error: Error?, times: Int = Int.max) { failure = error; failuresLeft = times }
        func slow(_ value: Duration) { latency = value }
        var contentLatency: Duration = .zero
        var cancelledAs: Error?
        var contentStarts = 0
        func slowContents(_ value: Duration, cancelledAs error: Error? = nil) { contentLatency = value; cancelledAs = error }
        func page(account: String, after: String?, limit: Int, fresh: Bool) async throws -> MailCloudFeedPage {
            if latency > .zero { try await Task.sleep(for: latency) }
            pageCalls += 1
            if feedUnavailable { throw MailCloudFeedError.unavailable }
            let entries = accountEntries[account] ?? entries
            let start = after.flatMap(Int.init) ?? 0
            let slice = Array(entries[min(start, entries.count)..<min(start + limit, entries.count)])
            return MailCloudFeedPage(epoch: "e1", cursor: String(start + slice.count), more: start + slice.count < entries.count,
                                     complete: enumerationComplete, entries: slice)
        }
        func check(account: String, ids: [String]) async throws {}
        func contents(account: String, ids: [String]) async throws -> [MailCloudContent] {
            contentStarts += 1
            if latency > .zero { try await Task.sleep(for: latency) }
            if contentLatency > .zero {
                do { try await Task.sleep(for: contentLatency) }
                catch { throw cancelledAs ?? error }
            }
            attempts += 1
            if let failure, failuresLeft > 0 { failuresLeft -= 1; throw failure }
            asked.append(ids); askedAccounts.append(account)
            if let nextAnswer { self.nextAnswer = nil; return nextAnswer }
            return ids.map { id in
                if goneIDs.contains(id) { return .gone(id) }
                return held[id].map { MailCloudContent.message($0, text: texts[id]) } ?? .missing(id)
            }
        }
    }

    actor Gmail: GmailAPI {
        var messages: [String: GmailMessage] = [:]
        var calls: [String] = []
        var listCalls = 0
        var latency: Duration = .zero
        func hold(_ list: [GmailMessage]) { for m in list { messages[m.id!] = m } }
        func slow(_ value: Duration) { latency = value }
        private func wait() async throws { if latency > .zero { try await Task.sleep(for: latency) } }
        func profile(token: String) async throws -> GmailProfile {
            calls.append("profile"); try await wait()
            return GmailProfile(emailAddress: MailCloudPullTests.account, messagesTotal: messages.count, historyId: 100)
        }
        func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage {
            calls.append("message:\(id)"); try await wait()
            guard let m = messages[id] else { throw GmailError.notFound }
            return m
        }
        func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread {
            calls.append("thread:\(id)"); try await wait()
            let list = messages.values.filter { $0.threadId == id }.sorted { ($0.internalDate ?? 0) < ($1.internalDate ?? 0) }
                .map { m -> GmailMessage in var h = m; h.payload?.body = nil; return h }
            return GmailThread(id: id, historyId: 100, messages: list)
        }
        var attachmentWait: Duration = .zero
        func slowAttachments(_ value: Duration) { attachmentWait = value }
        func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody {
            calls.append("attachment:\(messageID)")
            if attachmentWait > .zero { try await Task.sleep(for: attachmentWait) }
            throw GmailError.malformed
        }
        func labels(token: String) async throws -> [GmailLabel] {
            ["INBOX", "SENT", "DRAFT", "TRASH", "SPAM", "UNREAD", "STARRED"].map { GmailLabel(id: $0, name: $0, type: "system") }
        }
        func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool, pageToken: String?, maxResults: Int) async throws -> GmailIDPage { listCalls += 1; return GmailIDPage() }
        func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage { GmailHistoryPage(historyId: 100) }
        func modify(token: String, id: String, add: [String], remove: [String]) async throws { XCTFail("no writes") }
        func trash(token: String, id: String) async throws { XCTFail("no writes") }
        func untrash(token: String, id: String) async throws { XCTFail("no writes") }
    }

    final class Clock: @unchecked Sendable { var now: Int64 = 30 * 86_400_000 }

    private func stores() async throws -> MailStores {
        let root = FileManager.default.temporaryDirectory.appending(path: "cloud-pull-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
    }
    private func entry(_ id: String, date: Int64, content: Bool = true, thread: String? = nil,
                       labels: [String] = ["INBOX"], text: Bool? = nil) -> Entry {
        Entry(id: id, thread: thread ?? "t-" + id, history: "100", date: date, labels: labels, deleted: nil, content: content, text: text)
    }

    private final class ProgressCounts: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add(_ value: Int) { lock.lock(); defer { lock.unlock() }; count += value }
        var total: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    private func setup(_ cloud: Cloud, gmail: Gmail = Gmail(), clock: Clock = Clock(), accounts: [String] = [account],
                       pace: @escaping @Sendable () -> MailWorkPace = { .full },
                       sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in },
                       stored: @escaping @Sendable (String, Int) -> Void = { _, _ in }) async throws -> (MailStores, MailCloudPull) {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let feed = MailCloudFeedSync(stores: stores, writer: writer, source: cloud, recover: { _ in })
        for account in accounts {
            var progress = try await feed.pass(account: account, nowMS: 1)
            while progress?.hasMore == true { progress = try await feed.pass(account: account, nowMS: 1) }
        }
        let loader = GmailConversationLoader(stores: stores, writer: writer, api: gmail, token: { _ in "fixture" })
        return (stores, MailCloudPull(stores: stores, loader: loader, source: cloud, clock: { clock.now }, pace: pace, sleep: sleep, stored: stored))
    }

    static func tooComplex(_ id: String, date: Int64, labels: [String] = ["INBOX"]) -> GmailMessage {
        let html = "<html><body>" + String(repeating: "<br>", count: MailHTMLPreparer.maximumNodes) + "deep</body></html>"
        let data = Data(html.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let json = """
        {"id":"\(id)","threadId":"t-\(id)","historyId":"100","internalDate":"\(date)","labelIds":\(String(decoding: try! JSONEncoder().encode(labels), as: UTF8.self)),
         "payload":{"partId":"0","mimeType":"text/html","headers":[{"name":"From","value":"news@example.com"},{"name":"Subject","value":"Deep \(id)"}],
         "body":{"size":\(html.utf8.count),"data":"\(data)"}}}
        """
        return try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }
    static func unstorable(_ id: String, date: Int64, labels: [String] = ["INBOX"]) -> GmailMessage {
        var m = full(id, date: date); m.labelIds = labels; m.payload?.mimeType = ""; return m
    }
    static func bodyInParts(_ id: String, date: Int64, labels: [String] = ["INBOX"]) -> GmailMessage {
        let json = """
        {"id":"\(id)","threadId":"t-\(id)","historyId":"100","internalDate":"\(date)","labelIds":\(String(decoding: try! JSONEncoder().encode(labels), as: UTF8.self)),
         "payload":{"partId":"0","mimeType":"text/plain","headers":[{"name":"From","value":"sender@example.com"},{"name":"Subject","value":"Parts \(id)"}],
         "body":{"size":5,"attachmentId":"a-\(id)"}}}
        """
        return try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }
    static func full(_ id: String, date: Int64, labels: [String]) -> GmailMessage {
        var m = full(id, date: date); m.labelIds = labels; return m
    }
    private func id(_ m: String) -> MailMessageID { MailMessageID(account: Self.account, message: m) }
    private func conversation(_ m: String) -> MailConversationID { MailConversationID(account: Self.account, thread: "t-" + m) }
    private func here(_ stores: MailStores, _ m: String) async throws -> Bool {
        try await MailBlobStore(stores: stores).prepared(account: Self.account, messageID: m) != nil
    }

    func testPlanTakesOpenedThenScreenThenFillOneAccountAtATime() {
        let a = (1...3).map { id("o\($0)") }, b = MailMessageID(account: "b@example.com", message: "x")
        XCTAssertEqual(MailCloudPull.plan(opened: [id("o1")], screen: [id("s1")], fill: [id("f1")], inFlight: [], blocked: [])?.tier, .opened)
        XCTAssertEqual(MailCloudPull.plan(opened: [id("o1")], screen: [id("s1")], fill: [], inFlight: [id("o1")], blocked: [])?.ids, [id("s1")])
        XCTAssertEqual(MailCloudPull.plan(opened: [b] + a, screen: [], fill: [], inFlight: [], blocked: [])?.ids, [b], "one account a request")
        XCTAssertEqual(MailCloudPull.plan(opened: [b] + a, screen: [], fill: [], inFlight: [], blocked: ["b@example.com"])?.ids, a)
        XCTAssertNil(MailCloudPull.plan(opened: [], screen: [], fill: [], inFlight: [], blocked: []))
        let many = (1...60).map { id("f\($0)") }
        XCTAssertEqual(MailCloudPull.plan(opened: [], screen: [], fill: many, inFlight: [], blocked: [])?.ids.count, MailCloudPull.batch)
    }

    func testAStepWhoseWindowClosesWhileItPacesKeepsAndReportsWhatItStored() async throws {
        let cloud = Cloud()
        await cloud.set([entry("m1", date: 1000, text: true), entry("m2", date: 2000)])
        await cloud.hold([Self.full("m1", date: 1000), Self.full("m2", date: 2000)])
        await cloud.holdText("m1", [.init(partId: "1", name: "lease.pdf", text: "monthly rent 2400")])
        final class Pausing: @unchecked Sendable { let lock = NSLock(); var started = false }
        let pausing = Pausing()
        let (stores, pull) = try await setup(cloud, pace: { .paced(share: 0.2) }, sleep: { _ in
            pausing.lock.withLock { pausing.started = true }
            try await Task.sleep(for: .seconds(60))
        })
        let running = Task { try await pull.step(fill: true) }
        while !pausing.lock.withLock({ pausing.started }) { try await Task.sleep(for: .milliseconds(5)) }
        running.cancel()
        let step = try await running.value
        XCTAssertEqual(Set(step.stored.map(\.message)), ["m1", "m2"], "closing the window cuts the pause, not the stored step")
        let text = try await stores.blobs.read { try MailCloudText.text(account: Self.account, gmailID: "m1", in: $0) }
        XCTAssertTrue(text.contains("monthly rent 2400"))
        let held = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM message WHERE fetch_state=2") }
        XCTAssertEqual(held, step.stored.count)
        let next = try await pull.step(fill: true)
        XCTAssertFalse(next.worked, "nothing stored is asked for again")
    }

    func testAttachmentTextComesWithTheMessageOrAloneWithoutPreparingTheBodyAgain() async throws {
        let cloud = Cloud()
        await cloud.set([entry("m1", date: 1000), entry("m2", date: 2000, text: true)])
        await cloud.hold([Self.full("m1", date: 1000), Self.full("m2", date: 2000)])
        await cloud.holdText("m2", [.init(partId: "1", name: "lease.pdf", text: "monthly rent 2400")])
        let (stores, pull) = try await setup(cloud)
        while try await pull.step(fill: true).worked {}
        let m2 = try await stores.blobs.read { try MailCloudText.text(account: Self.account, gmailID: "m2", in: $0) }
        XCTAssertTrue(m2.contains("monthly rent 2400") && m2.contains("lease.pdf"), "with the message")
        let prepared = { try await stores.blobs.read { try Row.fetchOne($0, sql: "SELECT made_at, bytes FROM prepared WHERE gmail_id='m1'") } }
        let before = try await prepared()
        await cloud.holdText("m1", [.init(partId: "2", name: "invoice.docx", text: "hetzner invoice")])
        await cloud.append([entry("m1", date: 1000, text: true)])
        let feed = MailCloudFeedSync(stores: stores, writer: MailWriter(stores: stores, sink: nil), source: cloud, recover: { _ in })
        _ = try await feed.pass(account: Self.account, nowMS: 2)
        let owed = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE cloud_text=1") }
        XCTAssertEqual(owed, 1)
        while try await pull.step(fill: true).worked {}
        let m1 = try await stores.blobs.read { try MailCloudText.text(account: Self.account, gmailID: "m1", in: $0) }
        XCTAssertTrue(m1.contains("hetzner invoice"), "alone, for a message already here")
        let after = try await prepared()
        XCTAssertEqual(before, after, "the body is not prepared again")
        let asked = await cloud.asked
        XCTAssertEqual(asked.last, ["m1"])
        let left = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE cloud_text=1") }
        XCTAssertEqual(left, 0)
    }

    func testVisibleRowsArePulledBeforeTheFillAndTheFillGoesNewestFirst() async throws {
        let cloud = Cloud()
        let dates = (1...60).map { Int64($0) * 1000 }
        await cloud.set(dates.enumerated().map { entry("m\($0.offset + 1)", date: $0.element) })
        await cloud.hold(dates.enumerated().map { Self.full("m\($0.offset + 1)", date: $0.element) })
        let counts = ProgressCounts()
        let (stores, pull) = try await setup(cloud, stored: { _, count in counts.add(count) })
        _ = try await pull.onScreen((10...14).map { conversation("m\($0)") })
        let first = try await pull.step(fill: true)
        XCTAssertEqual(first.tier, .screen)
        XCTAssertEqual(Set(first.stored), Set((10...14).map { id("m\($0)") }))
        var steps = [first]
        while true { let s = try await pull.step(fill: true); if !s.worked { break }; steps.append(s) }
        let asked = await cloud.asked
        XCTAssertEqual(counts.total, 60, "progress reports the content actually stored across batches")
        XCTAssertEqual(asked.count, 4, "5 on screen, then 55 in batches of 25")
        XCTAssertEqual(asked[1], (36...60).reversed().map { "m\($0)" }, "then the rest, newest first, a batch at a time")
        XCTAssertEqual(asked[2].first, "m35")
        XCTAssertEqual(asked[3], (1...5).reversed().map { "m\($0)" })
        XCTAssertFalse(asked.dropFirst().joined().contains("m12"), "nothing is asked twice")
        for n in 1...60 { let ok = try await here(stores, "m\(n)"); XCTAssertTrue(ok, "m\(n)") }
        let pending = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE fetch_state<2") }
        XCTAssertEqual(pending, 0)
    }

    func testAnOpenedConversationGoesAheadOfTheScreenAndTheFill() async throws {
        let cloud = Cloud()
        await cloud.set((1...40).map { entry("m\($0)", date: Int64($0) * 1000) } + [entry("r1", date: 1, thread: "t-old"), entry("r2", date: 2, thread: "t-old")])
        await cloud.hold((1...40).map { Self.full("m\($0)", date: Int64($0) * 1000) }
                         + [Self.full("r1", thread: "t-old", date: 1), Self.full("r2", thread: "t-old", date: 2)])
        let (stores, pull) = try await setup(cloud)
        _ = try await pull.onScreen((1...20).map { conversation("m\($0)") })
        let fallback = try await pull.open(MailConversationID(account: Self.account, thread: "t-old"))
        XCTAssertEqual(fallback, [])
        let step = try await pull.step(fill: true)
        XCTAssertEqual(step.tier, .opened)
        XCTAssertEqual(step.stored, [id("r2"), id("r1")], "the whole conversation, newest first")
        let opened = try await here(stores, "r1")
        XCTAssertTrue(opened)
        let next = try await pull.step(fill: true)
        XCTAssertEqual(next.tier, .screen)
        _ = try await pull.onScreen([conversation("m30")])
        let pending = await pull.pending
        XCTAssertEqual(pending.screen, [id("m30")])
    }

    func testWhatTheCloudLacksFallsBackForOpenedRowsAndClearsTheFlagForTheFill() async throws {
        let cloud = Cloud()
        await cloud.set([entry("a", date: 3000), entry("b", date: 2000), entry("c", date: 1000)])
        await cloud.hold([Self.full("a", date: 3000)])
        let (stores, pull) = try await setup(cloud)
        _ = try await pull.open(conversation("b"))
        let opened = try await pull.step(fill: false)
        XCTAssertEqual(opened.fallback, [MailCloudPull.Fallback(id: id("b"), urgent: true)], "opened mail is read the per-message way at once")
        let fill = try await pull.step(fill: true)
        XCTAssertEqual(fill.tier, .fill)
        XCTAssertEqual(fill.stored, [id("a")])
        XCTAssertEqual(fill.fallback, [], "the fill waits for the feed instead")
        let flagged = try await stores.index.read { try String.fetchAll($0, sql: "SELECT gmail_id FROM message WHERE cloud_content=1 ORDER BY gmail_id") }
        XCTAssertEqual(flagged, ["a"], "cleared until the feed says the cloud has them")
        let idle = try await pull.step(fill: true)
        XCTAssertFalse(idle.worked)
    }

    func testAServiceWithoutBulkContentSendsOpenedAndVisibleMailThePerMessageWay() async throws {
        let cloud = Cloud()
        await cloud.set([entry("a", date: 1000)])
        await cloud.fail(MailCloudFeedError.unavailable)
        let (_, pull) = try await setup(cloud)
        _ = try await pull.open(conversation("a"))
        let step = try await pull.step(fill: true)
        XCTAssertEqual(step.fallback, [MailCloudPull.Fallback(id: id("a"), urgent: true)])
        let cloudNow = try await pull.isCloud(Self.account)
        XCTAssertFalse(cloudNow, "ten minutes on the per-message path")
        let visible = try await pull.onScreen([conversation("a")])
        XCTAssertEqual(visible, [MailCloudPull.Fallback(id: id("a"), urgent: false)])
    }

    func testEmptyAndDeferredPagesKeepOpenedWorkWithoutSpinning() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("a", date: 1000)])
        await cloud.hold([Self.full("a", date: 1000)])
        let (_, pull) = try await setup(cloud, clock: clock)
        _ = try await pull.open(conversation("a"))
        let responses: [[MailCloudContent]] = [[], [.later("a")], [.gone("other")]]
        for answer in responses {
            await cloud.answerOnce(answer)
            let first = try await pull.step(fill: true)
            XCTAssertEqual(first.tier, .opened)
            XCTAssertTrue(first.fallback.isEmpty)
            let retry = await pull.nextRetry()
            XCTAssertEqual(retry, clock.now + MailCloudPull.transientRetryMS)
            let queued = await pull.pending.opened
            XCTAssertEqual(queued, [id("a")])
            for _ in 0..<6 {
                let idle = try await pull.step(fill: true)
                XCTAssertFalse(idle.worked)
            }
            clock.now += MailCloudPull.transientRetryMS
        }
        let success = try await pull.step(fill: true)
        XCTAssertEqual(success.stored, [id("a")])
        let attempts = await cloud.attempts
        XCTAssertEqual(attempts, 4)
    }

    func testPartialPageContinuesImmediatelyWithOnlyDeferredMessages() async throws {
        let cloud = Cloud()
        await cloud.set([entry("a", date: 2000), entry("b", date: 1000)])
        await cloud.answerOnce([.message(Self.full("a", date: 2000)), .later("b")])
        await cloud.hold([Self.full("b", date: 1000)])
        let (_, pull) = try await setup(cloud)
        let first = try await pull.step(fill: true)
        let second = try await pull.step(fill: true)
        XCTAssertEqual(first.stored, [id("a")])
        XCTAssertEqual(second.stored, [id("b")])
        let asked = await cloud.asked
        XCTAssertEqual(asked, [["a", "b"], ["b"]])
    }

    func testArrivalRetryRespectsBothTheProviderAndMinimumWait() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("a", date: clock.now)])
        await cloud.hold([Self.full("a", date: clock.now)])
        let (_, pull) = try await setup(cloud, clock: clock)
        for seconds in [0.0, 30.0] {
            await cloud.fail(GmailError.limited(.user, retryAfter: seconds), times: 1)
            let limited = try await pull.step(fill: true)
            XCTAssertEqual(limited.tier, .arrivals)
            let delay = max(MailCloudPull.transientRetryMS, Int64(seconds * 1_000))
            let retry = await pull.nextRetry()
            XCTAssertEqual(retry, clock.now + delay)
            clock.now += delay - 1
            let waiting = try await pull.step(fill: true)
            XCTAssertFalse(waiting.worked)
            clock.now += 1
        }
        let success = try await pull.step(fill: true)
        XCTAssertEqual(success.stored, [id("a")])
        let attempts = await cloud.attempts
        XCTAssertEqual(attempts, 3)
    }

    func testARateLimitBacksOffUntilItsRetryTime() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("a", date: 1000)])
        await cloud.hold([Self.full("a", date: 1000)])
        await cloud.fail(GmailError.limited(.user, retryAfter: 30))
        let (stores, pull) = try await setup(cloud, clock: clock)
        let limited = try await pull.step(fill: true)
        XCTAssertTrue(limited.worked)
        XCTAssertTrue(limited.stored.isEmpty)
        await cloud.fail(nil)
        clock.now += 29_000
        let waiting = try await pull.step(fill: true)
        XCTAssertFalse(waiting.worked, "nothing is asked before Google's retry time")
        let asked = await cloud.asked
        XCTAssertEqual(asked, [])
        clock.now += 2_000
        let after = try await pull.step(fill: true)
        XCTAssertEqual(after.stored, [id("a")])
        let ok = try await here(stores, "a")
        XCTAssertTrue(ok)
    }

    func testARestartResumesWhereThePullStoppedWithoutAskingAgain() async throws {
        let cloud = Cloud()
        await cloud.set((1...60).map { entry("m\($0)", date: Int64($0) * 1000) })
        await cloud.hold((1...60).map { Self.full("m\($0)", date: Int64($0) * 1000) })
        let (stores, pull) = try await setup(cloud)
        _ = try await pull.step(fill: true)
        let gmail = Gmail()
        let again = MailCloudPull(stores: stores, loader: GmailConversationLoader(stores: stores, writer: MailWriter(stores: stores, sink: nil), api: gmail,
            token: { _ in "fixture" }), source: cloud)
        while true { let s = try await again.step(fill: true); if !s.worked { break } }
        let asked = await cloud.asked
        XCTAssertEqual(asked.flatMap { $0 }.count, 60, "each message asked for once across the restart")
        XCTAssertEqual(asked[1].first, "m35", "it goes on below what is here")
        let calls = await gmail.calls
        XCTAssertEqual(calls, [], "no Gmail request")
    }

    func testStoredCloudMailKeepsNewerLabelsFromTheFeed() async throws {
        let cloud = Cloud()
        await cloud.set([Entry(id: "a", thread: "t-a", history: "200", date: 1000, labels: ["INBOX", "STARRED"], deleted: nil, content: true)])
        await cloud.hold([Self.full("a", date: 1000, history: 150)])
        let (stores, pull) = try await setup(cloud)
        _ = try await pull.step(fill: true)
        let labels = try await stores.index.read { db in
            try String.fetchAll(db, sql: "SELECT l.gmail_id FROM message_label ml JOIN label l ON l.label_pk=ml.label_pk JOIN message m ON m.msg_pk=ml.msg_pk WHERE m.gmail_id='a' ORDER BY 1")
        }
        XCTAssertEqual(labels, ["INBOX", "STARRED"])
        let ok = try await here(stores, "a")
        XCTAssertTrue(ok)
    }

    private func fetchState(_ stores: MailStores, _ m: String) async throws -> Int? {
        try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id=?", arguments: [m]) }
    }

    func testOneMessageThatCannotBeStoredDoesNotHoldBackItsBatch() async throws {
        let cloud = Cloud()
        await cloud.set((1...5).map { entry("m\($0)", date: Int64($0) * 1000) })
        await cloud.hold([1, 2, 4, 5].map { Self.full("m\($0)", date: Int64($0) * 1000) } + [Self.unstorable("m3", date: 3000)])
        let (stores, pull) = try await setup(cloud)
        let step = try await pull.step(fill: true)
        XCTAssertEqual(step.tier, .fill)
        XCTAssertEqual(Set(step.stored), Set([5, 4, 2, 1].map { id("m\($0)") }))
        XCTAssertTrue(step.problems.contains { $0.contains("malformed") }, "\(step.problems)")
        for n in [1, 2, 4, 5] { let ok = try await here(stores, "m\(n)"); XCTAssertTrue(ok, "m\(n)") }
        let bad = try await stores.index.read { try Row.fetchOne($0, sql: "SELECT fetch_state, subject, cloud_content FROM message WHERE gmail_id='m3'") }
        XCTAssertEqual(bad?[0] as Int?, 1, "its headers are in: the row is listed")
        XCTAssertEqual(bad?[1] as String?, "S m3")
        XCTAssertEqual(bad?[2] as Int?, 0, "the fill does not ask for it again")
        let idle = try await pull.step(fill: true)
        XCTAssertFalse(idle.worked, "no batch is asked again and again")
    }

    func testAMessageTooComplexToMakeNativeIsStoredOnceWithItsWords() async throws {
        let cloud = Cloud()
        await cloud.set([entry("d", date: 2000), entry("p", date: 1000)])
        await cloud.hold([Self.tooComplex("d", date: 2000), Self.full("p", date: 1000)])
        let (stores, pull) = try await setup(cloud)
        _ = try await pull.onScreen([conversation("d"), conversation("p")])
        let step = try await pull.step(fill: true)
        XCTAssertEqual(Set(step.stored), [id("d"), id("p")])
        XCTAssertEqual(step.problems, [])
        let body = try await MailBlobStore(stores: stores).prepared(account: Self.account, messageID: "d")
        XCTAssertEqual(body?.text.blocks.map { $0.runs.map(\.text).joined() }.joined(), "deep")
        _ = try await pull.onScreen([conversation("p"), conversation("d")])
        let again = try await pull.step(fill: true)
        XCTAssertFalse(again.worked, "nothing left to pull")
        let asked = await cloud.asked
        XCTAssertEqual(asked.count, 1)
    }

    func testArrivalsAreListedBeforeTheirBodiesAreMade() async throws {
        let cloud = Cloud(), clock = Clock(), gmail = Gmail()
        let entries = [entry("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"]),
                       entry("n2", date: clock.now - 30_000, labels: ["INBOX", "UNREAD"])]
        await cloud.set(entries)
        await cloud.hold([Self.full("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"]),
                          Self.bodyInParts("n2", date: clock.now - 30_000, labels: ["INBOX", "UNREAD"])])
        await gmail.slowAttachments(.seconds(60))
        let (stores, pull) = try await setup(cloud, gmail: gmail, clock: clock)
        let reader = MailIndexReader(stores: stores)
        let inbox = PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50)
        let step = Task { try await pull.step(fill: true) }
        for _ in 0..<500 where !(await gmail.calls.contains("attachment:n2")) { try await Task.sleep(for: .milliseconds(10)) }
        let calls = await gmail.calls
        XCTAssertTrue(calls.contains("attachment:n2"))
        let rows = try await reader.page(inbox)
        XCTAssertEqual(rows.map(\.thread), ["t-n2", "t-n1"], "both listed, newest first, while a body is still being read")
        XCTAssertEqual(rows.first?.subject, "Parts n2")
        let counts = try await reader.counts(inbox)
        XCTAssertEqual(counts.unread, 2)
        step.cancel()
        _ = try? await step.value
    }

    func testNewInboxArrivalsComeFirstWhateverThePace() async throws {
        let cloud = Cloud(), clock = Clock()
        let old = (1...30).map { entry("o\($0)", date: Int64($0) * 1000) }
        let fresh = [entry("n1", date: clock.now - 120_000, labels: ["INBOX", "UNREAD"]),
                     entry("n2", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"]),
                     entry("arch", date: clock.now - 30_000, labels: ["UNREAD"])]
        await cloud.set(old + fresh)
        await cloud.hold((1...30).map { Self.full("o\($0)", date: Int64($0) * 1000) }
                         + [Self.full("n1", date: clock.now - 120_000, labels: ["INBOX", "UNREAD"]),
                            Self.full("n2", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"]),
                            Self.full("arch", date: clock.now - 30_000, labels: ["UNREAD"])])
        let (stores, pull) = try await setup(cloud, clock: clock, pace: { .stopped })
        let reader = MailIndexReader(stores: stores)
        let inbox = PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50)
        let before = try await reader.counts(inbox)
        XCTAssertEqual(before.unread, 0, "nothing listed, nothing counted")
        _ = try await pull.onScreen((1...5).map { conversation("o\($0)") })
        let step = try await pull.step(fill: true)
        XCTAssertEqual(step.tier, .arrivals)
        XCTAssertEqual(step.stored, [id("n2"), id("n1")], "newest first")
        let asked = await cloud.asked
        XCTAssertEqual(asked, [["n2", "n1"]])
        let next = try await pull.step(fill: true)
        XCTAssertFalse(next.worked, "paced to a stop: the screen and the fill wait")
        let rows = try await reader.page(inbox)
        XCTAssertEqual(rows.prefix(2).map(\.thread), ["t-n2", "t-n1"], "listed at the top of the Inbox")
        let after = try await reader.counts(inbox)
        XCTAssertEqual(after.unread, rows.filter(\.unread).count, "the count is what the list shows")
        XCTAssertEqual(after.unread, 2)
        let archived = try await fetchState(stores, "arch")
        XCTAssertEqual(archived, 0, "not in the Inbox: left to the fill")
    }

    func testAnArrivalTheNetworkDroppedIsAskedAgainAfterItsRetryTime() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"])])
        await cloud.hold([Self.full("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"])])
        await cloud.fail(URLError(.networkConnectionLost), times: 1)
        let (stores, pull) = try await setup(cloud, clock: clock)
        let dropped = try await pull.step(fill: true)
        XCTAssertEqual(dropped.tier, .arrivals)
        XCTAssertEqual(dropped.fallback, [MailCloudPull.Fallback(id: id("n1"), urgent: true)], "Gmail directly, at once")
        XCTAssertFalse(dropped.problems.isEmpty, "the failure is reported")
        let retry = await pull.nextRetry()
        XCTAssertEqual(retry, clock.now + MailCloudPull.transientRetryMS)
        let waiting = try await pull.step(fill: true)
        XCTAssertFalse(waiting.worked)
        let attempts = await cloud.attempts
        XCTAssertEqual(attempts, 1, "nothing asked before the retry time")
        clock.now += MailCloudPull.transientRetryMS
        let again = try await pull.step(fill: true)
        XCTAssertEqual(again.stored, [id("n1")])
        let state = try await fetchState(stores, "n1")
        XCTAssertEqual(state, 2)
        let none = await pull.nextRetry()
        XCTAssertNil(none, "nothing left waiting")
    }

    func testACancelledRequestIsNotHeldAgainstTheArrivalOrItsAccount() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"])])
        await cloud.hold([Self.full("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"])])
        let (stores, pull) = try await setup(cloud, clock: clock)
        await cloud.slowContents(.seconds(30), cancelledAs: GmailError.unknownOutcome)
        let asking = Task { try await pull.step(fill: true) }
        let limit = ContinuousClock.now + .seconds(10)
        while await cloud.contentStarts == 0, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        asking.cancel()
        do {
            let step = try await asking.value
            XCTFail("a cancelled request is not a step: \(step.problems)")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let retry = await pull.nextRetry()
        XCTAssertNil(retry, "nothing waits because of a request that was stopped")
        await cloud.slowContents(.zero)
        let again = try await pull.step(fill: true)
        XCTAssertEqual(again.stored, [id("n1")], "asked again at once, with no clock advance")
        let state = try await fetchState(stores, "n1")
        XCTAssertEqual(state, 2)
    }

    func testAnArrivalTheCloudLacksIsAskedAgainLaterNotInALoop() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("n1", date: clock.now - 60_000, content: false, labels: ["INBOX", "UNREAD"])])
        let (stores, pull) = try await setup(cloud, clock: clock)
        let first = try await pull.step(fill: true)
        XCTAssertEqual(first.fallback, [MailCloudPull.Fallback(id: id("n1"), urgent: true)])
        let idle = try await pull.step(fill: true)
        XCTAssertFalse(idle.worked, "not asked again at once")
        clock.now += MailCloudPull.transientRetryMS
        let second = try await pull.step(fill: true)
        XCTAssertEqual(second.tier, .arrivals)
        let retry = await pull.nextRetry()
        XCTAssertEqual(retry, clock.now + 2 * MailCloudPull.transientRetryMS, "the wait doubles")
        await cloud.hold([Self.full("n1", date: clock.now - 60_000, labels: ["INBOX", "UNREAD"])])
        clock.now += 2 * MailCloudPull.transientRetryMS
        let third = try await pull.step(fill: true)
        XCTAssertEqual(third.stored, [id("n1")])
        let state = try await fetchState(stores, "n1")
        XCTAssertEqual(state, 2)
        let asked = await cloud.asked
        XCTAssertEqual(asked.count, 3)
    }

    func testTheFillGoesNewestFirstAcrossAccounts() async throws {
        let cloud = Cloud(), other = "b@example.com"
        await cloud.set((1...40).map { entry("a\($0)", date: Int64($0) * 1000) }, for: Self.account)
        await cloud.set([entry("b1", date: 90_000)], for: other)
        await cloud.hold((1...40).map { Self.full("a\($0)", date: Int64($0) * 1000) } + [Self.full("b1", date: 90_000)])
        let (stores, pull) = try await setup(cloud, accounts: [Self.account, other])
        let first = try await pull.step(fill: true)
        XCTAssertEqual(first.stored, [MailMessageID(account: other, message: "b1")])
        let accounts = await cloud.askedAccounts
        XCTAssertEqual(accounts, [other])
        while try await pull.step(fill: true).worked {}
        let owed = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE fetch_state<2") }
        XCTAssertEqual(owed, 0)
    }

    func testFillClearsMissingAndGoneCloudTextFlagsAndStopsLoop() async throws {
        let cloud = Cloud()
        await cloud.set([entry("m-missing", date: 2_000, content: true, text: true),
                         entry("m-gone", date: 1_000, content: true, text: true)])
        await cloud.markGone(["m-gone"])
        let (stores, pull) = try await setup(cloud)
        let queued = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE cloud_text=1") }
        XCTAssertEqual(queued, 2)

        let first = try await pull.step(fill: true)
        XCTAssertEqual(first.tier, .fill)
        let remainingContent = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE cloud_content=1") }
        let remainingText = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message WHERE cloud_text=1") }
        XCTAssertEqual(remainingContent, 0)
        XCTAssertEqual(remainingText, 0)

        let second = try await pull.step(fill: true)
        XCTAssertFalse(second.worked)
        let attempts = await cloud.attempts
        XCTAssertEqual(attempts, 1)
    }

    func testLaterResponsesBackOffPerIDInsteadOfTightSpinning() async throws {
        let cloud = Cloud(), clock = Clock()
        await cloud.set([entry("m-later", date: 2_000, content: true)])
        await cloud.answerOnce([.later("m-later")])
        let (_, pull) = try await setup(cloud, clock: clock)

        let first = try await pull.step(fill: true)
        XCTAssertEqual(first.tier, .fill)
        XCTAssertTrue(first.stored.isEmpty)
        let rawRetry = await pull.nextRetry()
        let retryAt = try XCTUnwrap(rawRetry)
        XCTAssertGreaterThan(retryAt, clock.now)

        let immediatelyAgain = try await pull.step(fill: true)
        XCTAssertFalse(immediatelyAgain.worked)
        let attemptsWhileBackedOff = await cloud.attempts
        XCTAssertEqual(attemptsWhileBackedOff, 1)

        await cloud.hold([Self.full("m-later", date: 2_000)])
        clock.now = retryAt + 1
        let retried = try await pull.step(fill: true)
        XCTAssertTrue(retried.worked)
        XCTAssertEqual(retried.stored, [id("m-later")])
    }
}

@MainActor final class MailCloudPullLiveTests: XCTestCase {
    private final class Access: MailAccountAccess {
        var connectedAccountIDs = [MailCloudPullTests.account]
        func mailGrant(accountID: String) -> MailGrant { .granted }
        func mailAccessToken(accountID: String) async throws -> MailAccessToken { MailAccessToken(value: "fixture", scopes: [MailScopes.gmailModify]) }
        func dropMailAccessToken(accountID: String) {}
        func requestMailAccess(accountID: String) async -> MailAccessOutcome { .granted }
        func cancelMailTokenRequests() {}
    }
    private func source(cloud: MailCloudPullTests.Cloud?, gmail: MailCloudPullTests.Gmail) async throws -> (MailStores, MailLiveSource) {
        let root = FileManager.default.temporaryDirectory.appending(path: "cloud-live-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let (stores, intent) = try await Task.detached {
            let directories = try MailDirectories(root: root)
            return (try MailStores.open(directories, migrations: MailSlices.migrations()), try MailIntentStore(directories: directories))
        }.value
        let source = MailLiveSource(stores: stores, access: Access(), api: gmail, cloudFeed: cloud)
        try await source.prepareActions(intent: intent)
        return (stores, source)
    }
    private func id(_ m: String) -> MailMessageID { MailMessageID(account: MailCloudPullTests.account, message: m) }

    func testCloudEnumerationOwnsListPagingWithoutStartingAnotherGmailScan() async throws {
        for complete in [true, false] {
            let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
            await cloud.configureFeed(complete: complete)
            let (_, source) = try await source(cloud: cloud, gmail: gmail)
            let scope = MailScope(place: .mailbox(.inbox))
            var latest: MailListSnapshot?
            let observation = source.observeList(scope, limit: 50) { latest = $0 }
            source.activate()
            source.askGmail(scope)
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if await cloud.pageCalls > 0, latest?.hasMore == !complete, latest?.remote == nil { break }
                await Task.yield()
            }
            source.askGmail(scope)
            source.checkNow()
            for _ in 0..<100 { await Task.yield() }
            let calls = await gmail.listCalls
            XCTAssertEqual(calls, 0, "Cloud sync must not run a parallel Gmail mailbox scan")
            XCTAssertEqual(latest?.hasMore, !complete)
            XCTAssertNil(latest?.remote, "Cloud work belongs to header progress, not list-page loading")
            source.setVisible(false)
            observation.cancel()
        }
    }

    func testUnavailableCloudPreservesDirectMailboxPaging() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        await cloud.configureFeed(unavailable: true)
        let (_, source) = try await source(cloud: cloud, gmail: gmail)
        let scope = MailScope(place: .mailbox(.inbox))
        var latest: MailListSnapshot?
        let observation = source.observeList(scope, limit: 50) { latest = $0 }
        source.activate()
        defer { source.setVisible(false); observation.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await gmail.listCalls > 0, latest?.hasMore == false, latest?.remote == nil { break }
            await Task.yield()
        }
        let calls = await gmail.listCalls
        XCTAssertGreaterThan(calls, 0)
        XCTAssertEqual(latest?.hasMore, false)
        XCTAssertNil(latest?.remote)
    }

    func testBananaServiceRecognisesTheMailPush() {
        XCTAssertTrue(BananaService.isMailPush(["aps": ["content-available": 1], "b": ["k": "mail"]]))
        XCTAssertFalse(BananaService.isMailPush(["aps": ["content-available": 1], "b": ["k": "calendar"]]))
        XCTAssertFalse(BananaService.isMailPush(["aps": ["content-available": 1]]))
        XCTAssertFalse(BananaService.isCalendarPush(["b": ["k": "mail"]]))
    }

    func testPullToRefreshRunsThePushCatchUpForEveryAccount() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        await cloud.set([Entry(id: "n1", thread: "t-n1", history: "100", date: 5000, labels: ["INBOX", "UNREAD"], deleted: nil, content: true)])
        await cloud.hold([MailCloudPullTests.full("n1", date: 5000)])
        let (_, source) = try await source(cloud: cloud, gmail: gmail)
        XCTAssertNil(source.lastPushPull)
        let reached = await source.refreshNow()
        XCTAssertTrue(reached)
        XCTAssertEqual(source.lastPushPull?.reached, true)
        XCTAssertGreaterThan(source.lastPushPull?.feeds ?? 0, 0)
        let body = await source.body(id("n1"))
        XCTAssertNotEqual(body, .notOnDevice)
    }

    func testAPushPullsTheFeedAndTheNewMessagesTextWithMailClosed() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        await cloud.set([Entry(id: "n1", thread: "t-n1", history: "100", date: 5000, labels: ["INBOX", "UNREAD"], deleted: nil, content: true)])
        await cloud.hold([MailCloudPullTests.full("n1", date: 5000)])
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        let ok = await source.catchUpFromPush(budget: .seconds(5))
        XCTAssertTrue(ok)
        let body = await source.body(id("n1"))
        XCTAssertNotEqual(body, .notOnDevice)
        let calls = await gmail.calls
        XCTAssertEqual(calls, [], "the text came from the cloud, not Gmail")
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='n1'") }
        XCTAssertEqual(state, 2)
    }
    typealias Entry = MailCloudFeedPage.Entry

    func testANewArrivalTheNetworkDroppedLoadsWhileMailIsOpenWithoutAnotherPush() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        let date = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
        await cloud.set([Entry(id: "n1", thread: "t-n1", history: "100", date: date, labels: ["INBOX", "UNREAD"], deleted: nil, content: true)])
        await cloud.hold([MailCloudPullTests.full("n1", date: date, labels: ["INBOX", "UNREAD"])])
        await cloud.fail(URLError(.networkConnectionLost), times: 1)
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        _ = await source.catchUpFromPush(includeContent: false)
        var unread: [Int] = []
        let places = source.observePlaces { unread.append($0.mailboxCounts[.inbox]?.unread.value ?? 0) }
        defer { places.cancel() }
        let start = ContinuousClock.now
        source.setVisible(true)
        defer { source.setVisible(false) }
        var state: Int?
        while ContinuousClock.now - start < .seconds(15) {
            state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='n1'") }
            if state == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(state, 2, "loaded after the retry time")
        XCTAssertLessThan(elapsed, .seconds(10))
        let attempts = await cloud.attempts
        XCTAssertGreaterThanOrEqual(attempts, 2, "asked again after the drop")
        while ContinuousClock.now - start < .seconds(15), unread.last != 1 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(unread.first, 0, "not counted while not listed")
        XCTAssertEqual(unread.last, 1, "counted once listed")
    }

    func testAPushThatFillsUntilItsTimeIsUpKeepsWhatItPulledAndIsNotAFailure() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        let count = 2000
        let ids = (0..<count).map { "f\($0)" }
        await cloud.set(ids.enumerated().map { index, id in
            Entry(id: id, thread: "t-" + id, history: "100", date: Int64(5000 + index), labels: ["INBOX"], deleted: nil, content: true)
        })
        await cloud.hold(ids.enumerated().map { index, id in MailCloudPullTests.full(id, date: Int64(5000 + index)) })
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        var failures: [String] = [], journal: [String] = []
        source.reportReadFailure = { failures.append($0) }
        source.reportPushPull = { journal.append($0) }
        await cloud.slowContents(.milliseconds(300))
        let first = await source.catchUpFromPush(budget: .seconds(5))
        let pull = try XCTUnwrap(source.lastPushPull)
        XCTAssertTrue(first, "the feed was read, so the push reached the mailbox")
        XCTAssertEqual(pull.stop, .budget)
        XCTAssertGreaterThan(pull.stored, 0)
        XCTAssertLessThan(pull.stored, count)
        XCTAssertEqual(failures, [], "running out of time is not a read failure")
        XCTAssertEqual(journal, [pull.journal])
        func held() async throws -> Int {
            try await stores.index.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM message WHERE fetch_state=2") ?? 0 }
        }
        let afterFirst = try await held()
        XCTAssertEqual(afterFirst, pull.stored, "everything fetched in the window is kept")
        _ = await source.catchUpFromPush(budget: .seconds(5))
        let afterSecond = try await held()
        XCTAssertGreaterThan(afterSecond, afterFirst, "the next push continues")
        let asked = await cloud.asked.flatMap { $0 }
        XCTAssertEqual(asked.count, Set(asked).count, "nothing already held is asked for again")
        XCTAssertEqual(failures, [])
    }

    func testAPushCutOffInsideARequestIsNotAFailureAndTheMessageComesWithTheNextPush() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        let date = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
        await cloud.set([Entry(id: "n1", thread: "t-n1", history: "100", date: date, labels: ["INBOX", "UNREAD"], deleted: nil, content: true)])
        await cloud.hold([MailCloudPullTests.full("n1", date: date, labels: ["INBOX", "UNREAD"])])
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        var failures: [String] = []
        source.reportReadFailure = { failures.append($0) }
        await cloud.slowContents(.seconds(30), cancelledAs: GmailError.unknownOutcome)
        let start = ContinuousClock.now
        let cut = await source.catchUpFromPush(budget: .seconds(1))
        XCTAssertLessThan(start.duration(to: .now), .seconds(5), "the window ends on time")
        XCTAssertTrue(cut, "the feed was read before the time ran out")
        XCTAssertEqual(source.lastPushPull?.stop, .budget)
        XCTAssertEqual(source.lastPushPull?.stored, 0)
        XCTAssertEqual(failures, [])
        let calls = await gmail.calls
        XCTAssertEqual(calls, [], "a request that was stopped does not fall back to Gmail")
        await cloud.slowContents(.zero)
        let next = await source.catchUpFromPush(budget: .seconds(3))
        XCTAssertTrue(next)
        XCTAssertEqual(source.lastPushPull?.stop, .finished)
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='n1'") }
        XCTAssertEqual(state, 2, "pulled at once, with no wait left over from the stopped request")
        XCTAssertEqual(failures, [])
    }

    func testAPushRetriesAPullTheNetworkDroppedInsideItsWindow() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        let date = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
        await cloud.set([Entry(id: "n1", thread: "t-n1", history: "100", date: date, labels: ["INBOX", "UNREAD"], deleted: nil, content: true)])
        await cloud.hold([MailCloudPullTests.full("n1", date: date, labels: ["INBOX", "UNREAD"])])
        await cloud.fail(URLError(.networkConnectionLost), times: 1)
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        let ok = await source.catchUpFromPush(budget: .seconds(12))
        XCTAssertTrue(ok)
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='n1'") }
        XCTAssertEqual(state, 2)
        let attempts = await cloud.attempts
        XCTAssertEqual(attempts, 2)
    }

    func testOpeningARowThatWasOnScreenFindsItsTextAlreadyHere() async throws {
        let latency = Duration.milliseconds(150)
        let messages = (1...12).map { MailCloudPullTests.full("m\($0)", date: Int64($0) * 1000) }
        let entries = messages.map { Entry(id: $0.id!, thread: $0.threadId, history: "100", date: $0.internalDate, labels: ["INBOX"], deleted: nil, content: true) }

        func openToText(_ source: MailLiveSource, _ m: String) async -> Double {
            let start = ContinuousClock.now
            let observation = source.observeConversation(MailConversationID(account: MailCloudPullTests.account, thread: "t-" + m)) { _ in }
            defer { observation.cancel() }
            while await source.body(id(m)) == .notOnDevice, ContinuousClock.now - start < .seconds(10) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let d = (ContinuousClock.now - start).components
            return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
        }

        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let opened = ["m5", "m6", "m7", "m8", "m9"]

        let gmail = MailCloudPullTests.Gmail()
        await gmail.hold(messages); await gmail.slow(latency)
        let (beforeStores, _) = try await source(cloud: nil, gmail: gmail)
        let loader = GmailConversationLoader(stores: beforeStores, writer: MailWriter(stores: beforeStores, sink: nil), api: gmail, token: { _ in "fixture" })
        var beforeMS: [Double] = []
        for m in opened {
            let start = ContinuousClock.now
            let ids = try await loader.thread(MailConversationID(account: MailCloudPullTests.account, thread: "t-" + m))
            for message in ids { try await loader.body(message) }
            let readable = try await MailBlobStore(stores: beforeStores).prepared(account: MailCloudPullTests.account, messageID: m)
            XCTAssertNotNil(readable)
            let d = start.duration(to: .now).components
            beforeMS.append(Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15)
        }

        let cloud = MailCloudPullTests.Cloud(), quiet = MailCloudPullTests.Gmail()
        await cloud.set(entries); await cloud.hold(messages); await cloud.slow(latency)
        let (_, after) = try await source(cloud: cloud, gmail: quiet)
        _ = await after.catchUpFromPush(includeContent: false)
        let early = await after.body(id("m7"))
        XCTAssertEqual(early, .notOnDevice, "nothing pulled before the row is shown")
        after.setVisible(true)
        after.onScreen(opened.map { MailConversationID(account: MailCloudPullTests.account, thread: "t-" + $0) })
        let shown = ContinuousClock.now
        var ready = false
        while !ready, ContinuousClock.now - shown < .seconds(10) {
            ready = true
            for m in opened { if await after.body(id(m)) == .notOnDevice { ready = false } }
            if !ready { try await Task.sleep(for: .milliseconds(10)) }
        }
        let shownToReady = shown.duration(to: .now).components
        let readyMS = Double(shownToReady.seconds) * 1000 + Double(shownToReady.attoseconds) / 1e15
        XCTAssertTrue(ready, "the visible rows' text arrived while they were on screen")
        var afterMS: [Double] = []
        for m in opened { afterMS.append(await openToText(after, m)) }
        after.setVisible(false)
        let report = "MAIL_OPEN_TO_TEXT_MS latency=150 shown_to_ready=\(String(format: "%.0f", readyMS)) before=\(beforeMS.map { String(format: "%.1f", $0) }) median=\(String(format: "%.1f", median(beforeMS))) after=\(afterMS.map { String(format: "%.1f", $0) }) median=\(String(format: "%.1f", median(afterMS)))"
        print(report)
        let attachment = XCTAttachment(string: report); attachment.name = "open-to-text"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertLessThan(median(afterMS) * 3, median(beforeMS), report)
        XCTAssertGreaterThan(median(beforeMS), 300, "a thread read and a body read, each a round trip")
        let gmailCalls = await quiet.calls
        XCTAssertEqual(gmailCalls.filter { $0.hasPrefix("message:") || $0.hasPrefix("thread:") }, [], "no Gmail read of a message or thread on the cloud path")
    }

    func testArrivalOnlyPushPullsRecentInboxAndSkipsOldArchiveBackfill() async throws {
        let cloud = MailCloudPullTests.Cloud(), gmail = MailCloudPullTests.Gmail()
        let recentDate = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
        let oldDate: Int64 = 5_000
        await cloud.set([
            Entry(id: "recent-1", thread: "t-recent-1", history: "200", date: recentDate, labels: ["INBOX", "UNREAD"], deleted: nil, content: true),
            Entry(id: "old-archive-1", thread: "t-old-1", history: "100", date: oldDate, labels: ["INBOX"], deleted: nil, content: true),
        ])
        await cloud.hold([
            MailCloudPullTests.full("recent-1", date: recentDate, labels: ["INBOX", "UNREAD"]),
            MailCloudPullTests.full("old-archive-1", date: oldDate, labels: ["INBOX"]),
        ])
        let (stores, source) = try await source(cloud: cloud, gmail: gmail)
        let ok = await source.catchUpFromPush(budget: .seconds(5), includeContent: true, includeArchiveFill: false)
        XCTAssertTrue(ok)
        XCTAssertEqual(source.lastPushPull?.stop, .finished)
        let recentState = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='recent-1'") }
        let oldState = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE gmail_id='old-archive-1'") }
        XCTAssertEqual(recentState, 2)
        XCTAssertEqual(oldState, 0)
    }
}

@MainActor final class MailPrepareAheadTests: XCTestCase {
    typealias Entry = MailCloudFeedPage.Entry
    static let account = MailCloudPullTests.account

    static func html(_ id: String, date: Int64) -> GmailMessage {
        var html = "<html><body><table><tr><td><h1>Issue \(id)</h1></td></tr></table>"
        for n in 0..<220 {
            html += "<p>Paragraph \(n) with <b>bold</b>, <i>italic</i> and <a href=\"https://example.com/\(id)/\(n)\">a link</a>. "
            html += String(repeating: "Some ordinary words in a sentence. ", count: 6) + "</p>"
        }
        html += "</body></html>"
        let data = Data(html.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let json = """
        {"id":"\(id)","threadId":"t-\(id)","historyId":"100","internalDate":"\(date)","labelIds":["INBOX"],
         "payload":{"partId":"0","mimeType":"text/html","headers":[{"name":"From","value":"news@example.com"},{"name":"Subject","value":"Issue \(id)"}],
         "body":{"size":\(html.utf8.count),"data":"\(data)"}}}
        """
        return try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }

    private final class Access: MailAccountAccess {
        var connectedAccountIDs = [MailPrepareAheadTests.account]
        func mailGrant(accountID: String) -> MailGrant { .granted }
        func mailAccessToken(accountID: String) async throws -> MailAccessToken { MailAccessToken(value: "fixture", scopes: [MailScopes.gmailModify]) }
        func dropMailAccessToken(accountID: String) {}
        func requestMailAccess(accountID: String) async -> MailAccessOutcome { .granted }
        func cancelMailTokenRequests() {}
    }
    private func id(_ m: String) -> MailMessageID { MailMessageID(account: Self.account, message: m) }
    private func conversation(_ m: String) -> MailConversationID { MailConversationID(account: Self.account, thread: "t-" + m) }

    private func stored(_ messages: [GmailMessage]) async throws -> (MailStores, GmailConversationLoader, MailCloudPull) {
        let root = FileManager.default.temporaryDirectory.appending(path: "prepare-ahead-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
        let cloud = MailCloudPullTests.Cloud()
        await cloud.set(messages.map { Entry(id: $0.id!, thread: $0.threadId, history: "100", date: $0.internalDate, labels: ["INBOX"], deleted: nil, content: true) })
        await cloud.hold(messages)
        let writer = MailWriter(stores: stores, sink: nil)
        let feed = MailCloudFeedSync(stores: stores, writer: writer, source: cloud, recover: { _ in })
        var progress = try await feed.pass(account: Self.account, nowMS: 1)
        while progress?.hasMore == true { progress = try await feed.pass(account: Self.account, nowMS: 1) }
        let loader = GmailConversationLoader(stores: stores, writer: writer, api: MailCloudPullTests.Gmail(), token: { _ in "fixture" })
        let pull = MailCloudPull(stores: stores, loader: loader, source: cloud)
        while try await pull.step(fill: true).worked {}
        return (stores, loader, pull)
    }
    private func bumpVersion(_ stores: MailStores) async throws {
        try await stores.blobs.write { try $0.execute(sql: "UPDATE prepared SET prep_version=?", arguments: [MailHTMLPreparer.version - 1]) }
    }
    private func current(_ stores: MailStores, _ m: String) async throws -> Bool {
        try await MailBlobStore(stores: stores).prepared(account: Self.account, messageID: m) != nil
    }

    func testCloudContentIsPreparedAsItArrives() async throws {
        let (stores, loader, _) = try await stored((1...6).map { Self.html("m\($0)", date: Int64($0) * 1000) })
        for n in 1...6 { let ok = try await current(stores, "m\(n)"); XCTAssertTrue(ok, "m\(n)") }
        let ahead = await loader.preparedAhead, onRequest = await loader.preparedOnRequest
        XCTAssertEqual(ahead, 6)
        XCTAssertEqual(onRequest, 0)
        let states = try await stores.index.read { try Int.fetchAll($0, sql: "SELECT prep_state FROM message ORDER BY gmail_id") }
        XCTAssertEqual(states, Array(repeating: 2, count: 6))
    }

    func testAPreparerChangeIsMadeGoodNewestFirstAPieceAtATime() async throws {
        let count = MailReprepare.piece + 6
        let (stores, loader, _) = try await stored((1...count).map { MailCloudPullTests.full("m\($0)", date: Int64($0) * 1000) })
        try await bumpVersion(stores)
        let stale = try await current(stores, "m\(count)")
        XCTAssertFalse(stale, "a new preparer makes every stored body stale")
        final class Pauses: @unchecked Sendable { let lock = NSLock(); var values: [TimeInterval] = [] }
        let recorded = Pauses()
        let pass = MailReprepare(stores: stores, loader: loader, pace: { .paced(share: 0.2) },
                                 sleep: { value in recorded.lock.withLock { recorded.values.append(value) } })
        let first = try await pass.step()
        XCTAssertEqual(first.prepared, MailReprepare.piece)
        XCTAssertTrue(first.more)
        let newest = try await current(stores, "m\(count)"), oldest = try await current(stores, "m1")
        XCTAssertTrue(newest, "the newest first")
        XCTAssertFalse(oldest, "the oldest waits for the next piece")
        XCTAssertEqual(recorded.lock.withLock { recorded.values.count }, MailReprepare.piece, "paced: a pause after each")
        let second = try await pass.step()
        XCTAssertEqual(second.prepared, 6)
        XCTAssertFalse(second.more)
        for n in 1...count { let ok = try await current(stores, "m\(n)"); XCTAssertTrue(ok, "m\(n)") }
        let idle = try await pass.step()
        XCTAssertEqual(idle, MailReprepare.Step())
        try await bumpVersion(stores)
        let stopped = MailReprepare(stores: stores, loader: loader, pace: { .stopped })
        let none = try await stopped.step()
        XCTAssertEqual(none.prepared, 0)
    }

    func testAnOpenedConversationWithAStaleBodyIsNamedFirst() async throws {
        let (stores, loader, _) = try await stored((1...3).map { MailCloudPullTests.full("m\($0)", date: Int64($0) * 1000) })
        try await bumpVersion(stores)
        let pass = MailReprepare(stores: stores, loader: loader, pace: { .full })
        let named = try await pass.stale(in: conversation("m2"))
        XCTAssertEqual(named, [id("m2")])
        let fresh = try await loader.prepareStored(id("m2"))
        XCTAssertTrue(fresh)
        let none = try await pass.stale(in: conversation("m2"))
        XCTAssertEqual(none, [])
    }

    func testOpeningRebuildsAnObsoletePreparedBodyFromTheOriginal() async throws {
        let (stores, _, _) = try await stored([Self.html("m1", date: 1000)])
        let source = MailLiveSource(stores: stores, access: Access(), api: MailCloudPullTests.Gmail())
        let message = id("m1")
        let blob = MailBlobStore(stores: stores)
        let current = try await blob.prepared(account: Self.account, messageID: message.message)
        let expected = try XCTUnwrap(current).body
        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE prepared SET prep_version=?, body=X'00' WHERE account=? AND gmail_id=?",
                           arguments: [MailHTMLPreparer.version - 1, message.account, message.message])
            XCTAssertEqual(db.changesCount, 1)
        }
        let rebuilt = await source.body(message)
        XCTAssertEqual(rebuilt, expected)
    }

    func testOpeningReadsPreparedOutputAndMeasuresTheOpen() async throws {
        let messages = (1...24).map { Self.html("m\($0)", date: Int64($0) * 1000) }
        let (stores, _, _) = try await stored(messages)
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let source = MailLiveSource(stores: stores, access: Access(), api: MailCloudPullTests.Gmail())
        try await source.prepareActions(intent: intent)

        func percentile(_ values: [Double], _ p: Double) -> Double { let s = values.sorted(); return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))] }
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        func open(_ m: String) async -> (total: Double, styling: Double) {
            let start = ContinuousClock.now
            let reader = MailReaderModel(id: conversation(m), source: source)
            while ContinuousClock.now - start < .seconds(10) {
                if let body = reader.bodies[id(m)], body != .notOnDevice, reader.styled[id(m)] != nil { break }
                if reader.conversation != nil { reader.revealBody(id(m)) }
                try? await Task.sleep(for: .milliseconds(1))
            }
            let total = ms(start.duration(to: .now))
            var styling = 0.0
            if let body = reader.bodies[id(m)] {
                let s0 = ContinuousClock.now
                _ = MailAttributedText.blocks(body)
                styling = ms(s0.duration(to: .now))
            }
            return (total, styling)
        }

        func openStyledOnMain(_ m: String) async -> (total: Double, main: Double) {
            let start = ContinuousClock.now
            let observation = source.observeConversation(conversation(m)) { _ in }
            defer { observation.cancel() }
            var body = await source.body(id(m))
            while body == .notOnDevice, ContinuousClock.now - start < .seconds(10) {
                try? await Task.sleep(for: .milliseconds(1)); body = await source.body(id(m))
            }
            let s0 = ContinuousClock.now
            _ = MailAttributedText.blocks(body)
            return (ms(start.duration(to: .now)), ms(s0.duration(to: .now)))
        }

        source.setVisible(true)
        var oldTotal: [Double] = [], oldMain: [Double] = []
        for n in 1...12 { let r = await openStyledOnMain("m\(n)"); oldTotal.append(r.total); oldMain.append(r.main) }
        var prepared: [Double] = [], styling: [Double] = []
        for n in 1...12 { let r = await open("m\(n)"); prepared.append(r.total); styling.append(r.styling) }
        var counts = await source.preparationCounts()
        XCTAssertEqual(counts.onRequest, 0, "an open with a prepared body never calls the preparer")

        source.setVisible(false)
        try await bumpVersion(stores)
        let staleNow = try await current(stores, "m1")
        XCTAssertFalse(staleNow, "the change made m1 stale")
        let unwalked = GmailConversationLoader(stores: stores, writer: MailWriter(stores: stores, sink: nil), api: MailCloudPullTests.Gmail(), token: { _ in "fixture" })
        var stale: [Double] = []
        for n in 1...12 {
            let start = ContinuousClock.now
            try await unwalked.body(id("m\(n)"))
            let body = await source.body(id("m\(n)"))
            _ = MailAttributedText.blocks(body)
            stale.append(ms(start.duration(to: .now)))
        }
        let onOpen = await unwalked.preparedOnRequest
        XCTAssertEqual(onOpen, 12, "without the walk, every stale open prepared on request")

        try await bumpVersion(stores)
        let aheadBefore = await source.preparationCounts().ahead
        source.setVisible(true)
        let walkStart = ContinuousClock.now
        while ContinuousClock.now - walkStart < .seconds(60) {
            var all = true
            for n in 13...24 { if try await !current(stores, "m\(n)") { all = false } }
            if all { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let walkEnd = ContinuousClock.now
        let walkedDuring = await source.preparationCounts().ahead - aheadBefore
        let before = await source.preparationCounts().onRequest
        var rewalked: [Double] = []
        for n in 13...24 { rewalked.append(await open("m\(n)").total) }
        let after = await source.preparationCounts().onRequest
        source.setVisible(false)
        XCTAssertEqual(after, before, "after the walk, opens prepare nothing")

        let fmt = { (v: Double) in String(format: "%.1f", v) }
        let report = "STYLED_ON_MAIN_BEFORE_MS p50=\(fmt(percentile(oldTotal, 0.5))) p95=\(fmt(percentile(oldTotal, 0.95))) main_thread_styling_p50=\(fmt(percentile(oldMain, 0.5))) p95=\(fmt(percentile(oldMain, 0.95))) | MAIL_OPEN_PREPARED_MS p50=\(fmt(percentile(prepared, 0.5))) p95=\(fmt(percentile(prepared, 0.95))) styling_off_main_p50=\(fmt(percentile(styling, 0.5))) styling_off_main_p95=\(fmt(percentile(styling, 0.95))) | STALE_PREPARE_ON_OPEN_MS p50=\(fmt(percentile(stale, 0.5))) p95=\(fmt(percentile(stale, 0.95))) prepared_on_request=\(onOpen)/12 | WALK prepared=\(walkedDuring) walk_ms=\(fmt(ms(walkStart.duration(to: walkEnd)))) | AFTER_WALK_MS p50=\(fmt(percentile(rewalked, 0.5))) p95=\(fmt(percentile(rewalked, 0.95)))"
        print(report)
        let attachment = XCTAttachment(string: report); attachment.name = "open-prepared"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertGreaterThanOrEqual(walkedDuring, 12, "the walk re-prepared the newest twelve first (and goes on to the rest)")
        XCTAssertLessThan(percentile(prepared, 0.5), percentile(stale, 0.5), report)
    }

    func testReprepareSinceStopsAtCutoffPacesCleanPagesAndUsesContentByDateIndex() async throws {
        let (stores, loader, _) = try await stored((1...10).map { MailCloudPullTests.full("m\($0)", date: Int64($0) * 1_000) })
        let plan = try await stores.blobs.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT c.internal_date, c.account, c.gmail_id,
                       (p.gmail_id IS NULL OR p.prep_version != ? OR p.source_rev != c.content_rev) AS stale
                FROM content c INDEXED BY content_by_date
                LEFT JOIN prepared p ON p.account=c.account AND p.gmail_id=c.gmail_id
                WHERE c.level=2 AND c.internal_date >= ?
                ORDER BY c.internal_date DESC, c.account DESC, c.gmail_id DESC LIMIT ?
                """, arguments: [MailHTMLPreparer.version, 6_000, 64]).map { $0["detail"] as String }.joined(separator: "\n")
        }
        XCTAssertFalse(plan.contains("TEMP B-TREE"), plan)
        XCTAssertTrue(plan.contains("content_by_date"), plan)

        try await bumpVersion(stores)
        final class Recorded: @unchecked Sendable {
            let lock = NSLock()
            var delays: [TimeInterval] = []
        }
        let cleanRecorded = Recorded()
        try await stores.blobs.write { try $0.execute(sql: "UPDATE prepared SET prep_version=?", arguments: [MailHTMLPreparer.version]) }
        let cleanPass = MailReprepare(
            stores: stores,
            loader: loader,
            pace: { .paced(share: 0.2) },
            since: { 6_000 },
            sleep: { delay in cleanRecorded.lock.withLock { cleanRecorded.delays.append(delay) } }
        )
        let cleanStep = try await cleanPass.step()
        XCTAssertEqual(cleanStep.prepared, 0)
        XCTAssertFalse(cleanStep.more)
        XCTAssertEqual(cleanRecorded.lock.withLock { cleanRecorded.delays.count }, 1)

        try await bumpVersion(stores)
        let boundedPass = MailReprepare(
            stores: stores,
            loader: loader,
            pace: { .full },
            since: { 7_000 }
        )
        let bounded = try await boundedPass.step()
        XCTAssertEqual(bounded.prepared, 4)
        XCTAssertFalse(bounded.more)
        let m7Fresh = try await current(stores, "m7")
        let m6Fresh = try await current(stores, "m6")
        XCTAssertTrue(m7Fresh)
        XCTAssertFalse(m6Fresh)

        let newestPlan = try await stores.blobs.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT internal_date FROM content INDEXED BY content_by_date
                WHERE level=2 ORDER BY internal_date DESC LIMIT 1
                """).map { $0["detail"] as String }.joined(separator: "\n")
        }
        XCTAssertFalse(newestPlan.contains("TEMP B-TREE"), newestPlan)
        XCTAssertTrue(newestPlan.contains("COVERING INDEX content_by_date"), newestPlan)

        try await bumpVersion(stores)
        let anchoredPass = MailReprepare(
            stores: stores,
            loader: loader,
            pace: { .full },
            windowMS: 2_000,
            now: { 500_000 }
        )
        let anchored = try await anchoredPass.step()
        XCTAssertEqual(anchored.prepared, 3)
        XCTAssertFalse(anchored.more)
        let m8Anchored = try await current(stores, "m8")
        let m7Anchored = try await current(stores, "m7")
        XCTAssertTrue(m8Anchored)
        XCTAssertFalse(m7Anchored)

        try await bumpVersion(stores)
        let skewedPass = MailReprepare(
            stores: stores,
            loader: loader,
            pace: { .full },
            windowMS: 2_000,
            now: { 5_000 }
        )
        let skewed = try await skewedPass.step()
        XCTAssertEqual(skewed.prepared, 8)
        XCTAssertFalse(skewed.more)
    }

    func testReprepareResumeOrRecheckPreservesMidWalkAndDetectsStale() async throws {
        let count = MailReprepare.piece + 2
        let (stores, loader, _) = try await stored((1...count).map { MailCloudPullTests.full("m\($0)", date: Int64($0) * 1_000) })
        try await bumpVersion(stores)
        final class Recorded: @unchecked Sendable {
            let lock = NSLock()
            var delays: [TimeInterval] = []
        }
        let recorded = Recorded()
        let pass = MailReprepare(
            stores: stores,
            loader: loader,
            pace: { .paced(share: 0.2) },
            since: { 1_000 },
            sleep: { delay in recorded.lock.withLock { recorded.delays.append(delay) } }
        )

        let first = try await pass.step()
        XCTAssertEqual(first.prepared, MailReprepare.piece)
        XCTAssertTrue(first.more)

        try await pass.resumeOrRecheck()
        let second = try await pass.step()
        XCTAssertEqual(second.prepared, 2)
        XCTAssertFalse(second.more)
        XCTAssertEqual(recorded.lock.withLock { recorded.delays.count }, count)

        let delaysBeforeCleanRecheck = recorded.lock.withLock { recorded.delays.count }
        try await pass.resumeOrRecheck()
        let cleanAfterRecheck = try await pass.step()
        XCTAssertEqual(cleanAfterRecheck, MailReprepare.Step())
        XCTAssertEqual(recorded.lock.withLock { recorded.delays.count }, delaysBeforeCleanRecheck)

        try await bumpVersion(stores)
        try await pass.resumeOrRecheck()
        let afterBump = try await pass.step()
        XCTAssertEqual(afterBump.prepared, MailReprepare.piece)
        XCTAssertTrue(afterBump.more)
    }
}
