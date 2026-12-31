import XCTest
import Combine
import GRDB
import CryptoKit
import CoreText

@MainActor final class MailLiveSourceTests: XCTestCase {
    private final class Access: MailAccountAccess {
        var connectedAccountIDs = ["a@example.com"]
        var grant = MailGrant.none
        func mailGrant(accountID: String) -> MailGrant { grant }
        func mailAccessToken(accountID: String) async throws -> MailAccessToken {
            guard grant == .granted else { throw MailAccessError.notGranted }
            return MailAccessToken(value: "fixture", scopes: [MailScopes.gmailModify])
        }
        func dropMailAccessToken(accountID: String) {}
        func requestMailAccess(accountID: String) async -> MailAccessOutcome { grant = .granted; return .granted }
        func cancelMailTokenRequests() {}
    }
    private func stores() async throws -> MailStores {
        let root = FileManager.default.temporaryDirectory.appending(path: "mail-live-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
    }
    private actor PushFeed: MailCloudFeedSource {
        private(set) var requests: [String] = []
        var failing: String?
        private var active: [String: Int] = [:]
        private(set) var maxConcurrentPerAccount = 0
        private let holdAccount: String?
        private let gate = AsyncStream<Void>.makeStream()
        private let onHeld: (@Sendable () -> Void)?
        func release() { gate.continuation.finish() }
        func recover() { failing = nil }
        let delay: Duration
        init(failing: String? = nil, delay: Duration = .zero, holdAccount: String? = nil,
             onHeld: (@Sendable () -> Void)? = nil) {
            self.onHeld = onHeld
            self.holdAccount = holdAccount
            self.failing = failing
            self.delay = delay
        }
        func page(account: String, after: String?, limit: Int, fresh: Bool) async throws -> MailCloudFeedPage {
            requests.append(account)
            active[account, default: 0] += 1
            maxConcurrentPerAccount = max(maxConcurrentPerAccount, active[account, default: 0])
            defer { active[account, default: 0] -= 1 }
            if account == holdAccount {
                onHeld?()
                for await _ in gate.stream {}
            }
            try await Task.sleep(for: delay)
            if account == failing { throw URLError(.timedOut) }
            return MailCloudFeedPage(epoch: "v1", cursor: "1", more: false, complete: true, entries: [])
        }
        func check(account: String, ids: [String]) async throws {}
    }

    private func pushSource(_ feed: PushFeed, clock: any MailClock = SystemMailClock()) async throws -> (MailLiveSource, MailStores) {
        let stores = try await stores()
        let access = Access()
        access.grant = .granted
        access.connectedAccountIDs = ["a@example.com", "b@example.com"]
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0),
                                    cloudFeed: feed, clock: clock)
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        try await source.prepareActions(intent: intent)
        return (source, stores)
    }

    func testRepeatedPushesBackOffFailedFeedAndKeepHealthyAccountCurrent() async throws {
        let feed = PushFeed(failing: "a@example.com")
        let clock = ManualMailClock(start: Date())
        let (source, stores) = try await pushSource(feed, clock: clock)
        for _ in 0..<4 {
            let gotThrough = await source.catchUpFromPush(budget: .seconds(2))
            XCTAssertTrue(gotThrough)
        }
        let calls = await feed.requests
        XCTAssertEqual(calls.filter { $0 == "a@example.com" }.count, 1)
        XCTAssertEqual(calls.filter { $0 == "b@example.com" }.count, 4)
        await feed.recover()
        clock.advance(by: 5)
        _ = await source.catchUpFromPush(budget: .seconds(2))
        let cursor = try await stores.index.read { try MailCloudFeedIndex.state(account: "a@example.com", in: $0)?.cursor }
        XCTAssertEqual(cursor, "1")
        XCTAssertEqual(source.accounts.first?.health, .live)
    }

    func testOverlappingPushesServeHealthyAccountWhileFailedAccountIsWaiting() async throws {
        let failedID = "a@example.com"
        let healthyID = "b@example.com"
        let entered = expectation(description: "First feed request reached the provider")
        let feed = PushFeed(failing: failedID, holdAccount: failedID) { entered.fulfill() }
        let (source, stores) = try await pushSource(feed)
        let first = Task { await source.catchUpFromPush(budget: .seconds(15), includeContent: false) }
        await fulfillment(of: [entered], timeout: 5)
        let overlap = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask { await source.catchUpFromPush(budget: .seconds(2), includeContent: false) }
            }
            var completed = 0
            for await ok in group where ok { completed += 1 }
            return completed
        }
        let during = await feed.requests
        await feed.release()
        let finished = await first.value
        XCTAssertTrue(finished)
        XCTAssertEqual(overlap, 8)
        XCTAssertEqual(during.filter { $0 == failedID }.count, 1)
        XCTAssertTrue(during.contains(healthyID), "The other account progresses before the slow response arrives")
        for _ in 0..<8 { _ = await source.catchUpFromPush(budget: .seconds(2), includeContent: false) }
        let final = await feed.requests
        let peak = await feed.maxConcurrentPerAccount
        XCTAssertEqual(final.filter { $0 == failedID }.count, 1, "All later pushes respect the installed retry deadline")
        XCTAssertEqual(peak, 1)
        let cursor = try await stores.index.read { try MailCloudFeedIndex.state(account: healthyID, in: $0)?.cursor }
        XCTAssertEqual(cursor, "1")
        let counts = XCTAttachment(string: "overlappingTriggers=8 subsequentTriggers=8 blockedRequests=1 healthyRequests=\(final.filter { $0 == healthyID }.count) peakPerAccount=\(peak)")
        counts.name = "Mail overlapping push work"
        counts.lifetime = .keepAlways
        add(counts)
    }

    #if !MAIL_ENGINE_HARNESS
    func testOffscreenSessionPullsOnceWithoutStartingForegroundPolling() async throws {
        for reference in [true, false] {
            let feed = PushFeed()
            let clock = ManualMailClock(start: Date())
            let (_, _, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider(),
                                                             feed: feed, clock: clock)
            if reference { source.activate() }
            let session = MailSession(source: source, now: clock.now, deviceName: "Test", present: { _, _ in })
            defer { source.setVisible(false) }
            let local = expectation(description: "Read the existing inbox row")
            var delivered = false
            let token = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 5) { page in
                if !delivered && page.rows.contains(where: { $0.id == row.id }) {
                    delivered = true
                    local.fulfill()
                }
            }
            await fulfillment(of: [local], timeout: 5)
            token.cancel()
            func waitForScheduledPoll() async throws {
                let deadline = ContinuousClock.now + .seconds(5)
                while clock.pendingSleeps.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
                _ = try XCTUnwrap(clock.pendingSleeps.first)
            }
            if reference { try await waitForScheduledPoll() }
            let before = await feed.requests.count
            let pulled = await source.catchUpFromPush(budget: .seconds(2), includeContent: false)
            XCTAssertTrue(pulled)
            let afterPush = await feed.requests.count
            XCTAssertEqual(afterPush, before + 1)
            for _ in 0..<4 {
                if reference { try await waitForScheduledPoll() }
                clock.advance(by: 30)
            }
            if reference { try await waitForScheduledPoll() }
            let afterIdle = await feed.requests.count
            XCTAssertEqual(before, reference ? 1 : 0)
            XCTAssertEqual(afterIdle - afterPush, reference ? 4 : 0)
            if !reference { XCTAssertTrue(clock.pendingSleeps.isEmpty) }
            session.enter()
            try await waitForScheduledPoll()
            let onScreen = await feed.requests.count
            XCTAssertEqual(onScreen, afterIdle + (reference ? 0 : 1))
            session.leave()
            let evidence = XCTAttachment(string: "reference=\(reference) beforePush=\(before) afterPush=\(afterPush) after120Seconds=\(afterIdle) afterOpeningMail=\(onScreen)")
            evidence.name = "Foreground Mail ownership"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
    }
    #endif

    func testFifteenMinutesOfOfflinePushesKeepTheWriteUntilRecovery() async throws {
        let offline = "a@example.com", healthy = "b@example.com"
        let api = GmailIntentDeliveryTests.Provider()
        let feed = PushFeed(failing: offline)
        let clock = ManualMailClock(start: Date())
        let (stores, intent, source, row) = try await actionSource(deliveryAPI: api, feed: feed,
            clock: clock, accounts: [offline, healthy])
        let saved = expectation(description: "Optimistic star has a durable receipt")
        let receiptObservation = source.observeEvents { event in
            if case .applied = event { saved.fulfill() }
        }
        let receipt = source.apply(.star(true), to: .asShown([row]))
        await fulfillment(of: [saved], timeout: 5)
        receiptObservation.cancel()
        for step in 0...180 {
            if step > 0 { clock.advance(by: 5) }
            let healthyPass = await source.catchUpFromPush(budget: .seconds(2), includeContent: false)
            XCTAssertTrue(healthyPass)
        }
        let requests = await feed.requests
        XCTAssertEqual(requests.filter { $0 == offline }.count, 8)
        XCTAssertEqual(requests.filter { $0 == healthy }.count, 181)
        var waiting = try await intent.assertions()
        let deliveredBy = ContinuousClock.now + .seconds(5)
        while !waiting.isEmpty && ContinuousClock.now < deliveredBy {
            try await Task.sleep(for: .milliseconds(5))
            waiting = try await intent.assertions()
        }
        XCTAssertTrue(waiting.isEmpty, "Receipt \(receipt.sequence) still waiting")
        let idleWrites = await api.writes
        XCTAssertEqual(idleWrites, 1)
        let healthyCursor = try await stores.index.read { try MailCloudFeedIndex.state(account: healthy, in: $0)?.cursor }
        XCTAssertEqual(healthyCursor, "1")
        await feed.recover()
        clock.advance(by: 15)
        _ = await source.catchUpFromPush(budget: .seconds(2), includeContent: false)
        let recoveredCursor = try await stores.index.read { try MailCloudFeedIndex.state(account: offline, in: $0)?.cursor }
        XCTAssertEqual(recoveredCursor, "1")
        let access = Access()
        access.grant = .granted
        let reopenedIntent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let reopened = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed, deliveryAllowed: { _ in true })
        try await reopened.prepareActions(intent: reopenedIntent)
        reopened.activate()
        defer { reopened.setVisible(false) }
        let deadline = ContinuousClock.now + .seconds(5)
        var pending = try await reopenedIntent.assertions()
        while !pending.isEmpty && ContinuousClock.now < deadline {
            await Task.yield()
            pending = try await reopenedIntent.assertions()
        }
        XCTAssertTrue(pending.isEmpty)
        let after = try await MailIndexReader(stores: stores).page(PageRequest(view: .unified(.inbox), account: nil,
            filters: [], before: nil, limit: 50))
        XCTAssertEqual(after.first?.flags.contains(.starred), true)
        let recoveredWrites = await api.writes
        XCTAssertEqual(recoveredWrites, 1)
    }

    func testExpiredPushStopsFeedAndNextWindowReachesTheOtherAccount() async throws {
        let feed = PushFeed(delay: .milliseconds(300))
        let (source, _) = try await pushSource(feed)
        let first = await source.catchUpFromPush(budget: .milliseconds(50))
        XCTAssertFalse(first)
        let expired = await feed.requests
        XCTAssertEqual(expired, ["a@example.com"])
        _ = await source.catchUpFromPush(budget: .seconds(2))
        let calls = await feed.requests
        XCTAssertEqual(Array(calls.dropFirst()), ["b@example.com", "a@example.com"])
    }

    private func actionSource(deliveryAPI: (any GmailAPI)? = nil, senderPolicyAPI: (any MailSenderPolicyAPI)? = nil,
                              feed: (any MailCloudFeedSource)? = nil, clock: any MailClock = SystemMailClock(),
                              accounts: [String] = ["a@example.com"]) async throws -> (MailStores, MailIntentStore, MailLiveSource, MailRow) {
        let stores = try await stores()
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let wire = GmailMessage(id: "m", threadId: "t", labelIds: ["INBOX"], historyId: 1, internalDate: 1000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Action")]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload), structure: nil), account: "a@example.com", myAddresses: ["a@example.com"], in: $0)
        }
        let access = Access()
        if deliveryAPI != nil { access.grant = .granted }
        access.connectedAccountIDs = accounts
        let source = MailLiveSource(stores: stores, access: access, api: deliveryAPI ?? GmailPageLoaderTests.Provider(count: 0),
                                    cloudFeed: feed, senderPolicyAPI: senderPolicyAPI, clock: clock,
                                    deliveryAllowed: { _ in deliveryAPI != nil })
        try await source.prepareActions(intent: intent)
        let rows = try await MailIndexReader(stores: stores).page(PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50))
        let row = MailRowMapper.row(try XCTUnwrap(rows.first), labels: [], reason: nil, in: MailScope(place: .mailbox(.inbox)))
        return (stores, intent, source, row)
    }

    func testAccountStatusReportsAnActualFirstCheckAndItsSuccessfulFinish() async throws {
        let account = "a@example.com"
        let feed = PushFeed(holdAccount: account)
        let clock = ManualMailClock(start: Date())
        let (source, _) = try await pushSource(feed, clock: clock)
        let scope = MailScope(place: .mailbox(.inbox), account: account)
        let checking = expectation(description: "First check is visible")
        let finished = expectation(description: "Successful check timestamp is available")
        var reportedCheck = false
        var reportedFinish = false
        let observation = source.observeAccounts { accounts in
            let state = MailHeaderStatus(accounts: accounts, scope: scope, isOnline: true)
            if state == .checking, !reportedCheck {
                reportedCheck = true
                checking.fulfill()
            }
            if state == nil, accounts.first(where: { $0.id == account })?.lastSyncAt != nil, !reportedFinish {
                reportedFinish = true
                finished.fulfill()
            }
        }
        defer { observation.cancel(); source.setVisible(false) }
        XCTAssertNil(MailHeaderStatus(accounts: source.accounts, scope: scope, isOnline: true))
        source.activate()
        await fulfillment(of: [checking], timeout: 5)
        XCTAssertNil(source.accounts.first(where: { $0.id == account })?.lastSyncAt)
        await feed.release()
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(source.accounts.first(where: { $0.id == account })?.lastSyncAt, clock.now)
    }

    #if BANANA_AI
    private final class OvernightRig {
        let stores: MailStores
        let source: MailLiveSource
        let intent: MailIntentStore
        let account: String
        let scope = "overnight-rig"
        let suite = "overnight-rig-" + UUID().uuidString
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var night: MailDraftNight { MailDraftNight(start: start, end: start.addingTimeInterval(8 * 3600)) }
        var lines: [String] = []

        init(stores: MailStores, source: MailLiveSource, intent: MailIntentStore, account: String) {
            self.stores = stores; self.source = source; self.intent = intent; self.account = account
        }

        func receive(_ id: String, _ body: String, minute: Int, thread: String? = nil, labels: [String] = ["INBOX"], to: [String]? = nil,
                     from: String = "Colleague <colleague@plan.example>") async throws {
            let date = Int64(start.addingTimeInterval(Double(minute * 60)).timeIntervalSince1970 * 1000)
            let headers = [GmailHeader(name: "From", value: from), .init(name: "To", value: (to ?? [account]).joined(separator: ", ")),
                           .init(name: "Subject", value: "Question " + id), .init(name: "Message-ID", value: "<" + id + "@plan.example>")]
            let wire = GmailMessage(id: id, threadId: thread ?? id, labelIds: labels, snippet: body, internalDate: date,
                payload: GmailPart(partId: "p", mimeType: "text/plain", headers: headers, body: .init(data: Data(body.utf8).base64EncodedString())))
            let fetched = FetchedMessage(wire: wire, floor: 10, headers: MessageHeaders(payload: wire.payload), structure: nil)
            _ = try await MailWriter(stores: stores, sink: nil).transact { db in
                try MailMessageImporter.apply(fetched, account: self.account, myAddresses: [self.account], in: db)
            }
            let blobs = MailBlobStore(stores: stores)
            try await blobs.put(wire, account: account, extraction: MIMEStructure.extract(try XCTUnwrap(wire.payload)), ftsRowID: date, at: date)
            _ = try await blobs.prepare(account: account, messageID: id, at: date)
        }

        var replies = 0
        var lastSummary: MailOvernightRunSummary?

        func pass(minute: Int, model: @escaping ([String: Any]) async throws -> String, reply: String = "Yes, the room is Oak.",
                  selected: MailAIModel? = nil, result: MailAIOutcome? = nil, clock: ManualMailClock? = nil,
                  beforeReply: (Int) throws -> Void = { _ in }) async {
            let date = start.addingTimeInterval(Double(minute * 60))
            let pass = MailOvernightPass(suiteName: suite, clock: { clock?.now ?? date }, accounts: [account], isEnabled: { _ in true })
            lastSummary = await pass.run(night: night, source: source, isEditing: { _ in false },
                invalidations: Empty<Void, Never>().eraseToAnyPublisher(), moduleEnabled: { true },
                makeWriter: { selected ?? .wrapping(model) }, calendarAuthorized: { _ in true },
                reply: { context, _, _, _ in
                    self.replies += 1
                    try beforeReply(self.replies)
                    XCTAssertEqual(context.selectedMessageID?.account, self.account)
                    return MailAIRun(outcome: result ?? .draft(reply), model: "fixture", thinking: .low)
                },
                onVoiceFeedback: nil, log: { self.lines.append($0) })
        }

        func drafts() async throws -> [MailDraftRecord] {
            try await intent.draftPage(scope: scope, account: account, outbox: false, before: nil, limit: 20)
        }

        static func model(asking question: String, failingOn trouble: String? = nil,
                          classified: @escaping (String) -> Void = { _ in }) -> ([String: Any]) async throws -> String {
            { request in
                let text = (request["messages"] as? [[String: String]])?.last?["text"] ?? ""
                classified(text)
                if let trouble, text.contains(trouble) { throw URLError(.timedOut) }
                let answer: [String: Any] = text.contains(question) ? ["action": "draft", "quote": question] : ["action": "skip", "quote": ""]
                let inner = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
                return String(decoding: try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]]]), as: UTF8.self)
            }
        }
    }

    private func overnightRig(accounts: [String]? = nil) async throws -> OvernightRig {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        if let accounts { access.connectedAccountIDs = accounts }
        let account = try XCTUnwrap(access.connectedAccountIDs.first)
        let api = MailDraftDriverTests.Provider()
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let source = MailLiveSource(stores: stores, access: access, api: api, deliveryAllowed: { _ in true })
        let rig = OvernightRig(stores: stores, source: source, intent: intent, account: account)
        try await source.prepareDrafts(intent: intent, scope: rig.scope, api: api, contextAllowed: { false },
                                       compose: { _ in throw GmailError.networkDisabled })
        addTeardownBlock { UserDefaults(suiteName: rig.suite)?.removePersistentDomain(forName: rig.suite) }
        return rig
    }

    func testOvernightDraftsAnsweredArchivedMailToEveryoneOnItButNotPromotions() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("archived", "The venue lists the room as Oak. " + question, minute: 0, labels: [],
                              to: [rig.account, "noor@plan.example"])
        try await rig.receive("promo", "Big savings this week. " + question, minute: 1, labels: ["INBOX", "CATEGORY_PROMOTIONS"])
        var classified: [String] = []
        await rig.pass(minute: 5, model: OvernightRig.model(asking: question, classified: { classified.append($0) }))
        let drafts = try await rig.drafts()
        XCTAssertEqual(drafts.count, 1)
        let draft = try XCTUnwrap(drafts.first)
        XCTAssertEqual(draft.snapshot.replyToMessage?.message, "archived")
        XCTAssertEqual(draft.snapshot.to.map(\.address), ["colleague@plan.example", "noor@plan.example"])
        XCTAssertTrue(draft.snapshot.cc.isEmpty)
        XCTAssertFalse(classified.contains { $0.contains("Big savings") }, "promotions are never classified")
        XCTAssertEqual(rig.lines, ["\(rig.account): drafted 1 · apple-foundation"])
        XCTAssertEqual(rig.replies, 1)
    }

    private func interruptionRig(messages: Int) async throws -> OvernightRig {
        let rig = try await overnightRig()
        for minute in 1...messages {
            try await rig.receive("thread-\(minute)", "The venue lists the room as Oak. Can you confirm the room is Oak?", minute: minute)
        }
        return rig
    }

    private func restoredDrafts(_ rig: OvernightRig) async throws -> [MailDraftRecord] {
        let directories = rig.stores.directories
        let restored = try await Task.detached { try MailIntentStore(directories: directories) }.value
        return try await restored.draftPage(scope: rig.scope, account: rig.account, outbox: false, before: nil, limit: 5)
    }

    func testOvernightCancellationPreservesEarlierSavesAndOnlyRetriesTheUnfinishedReply() async throws {
        for cancelTask in [false, true] {
            let rig = try await interruptionRig(messages: 2)
            let question = "Can you confirm the room is Oak?"
            let child = Task { @MainActor in
                await rig.pass(minute: 5, model: OvernightRig.model(asking: question)) { count in
                    guard count == 2 else { return }
                    if cancelTask { withUnsafeCurrentTask { $0?.cancel() } }
                    else { throw CancellationError() }
                }
            }
            await child.value
            XCTAssertEqual(child.isCancelled, cancelTask)
            XCTAssertEqual(rig.replies, 2)
            let first = try await restoredDrafts(rig)
            XCTAssertEqual(first.count, 1)
            let saved = try XCTUnwrap(first.first)
            XCTAssertEqual(MailPlainText.string(saved.snapshot.body), "Yes, the room is Oak.")
            let summary = rig.lastSummary
            XCTAssertEqual(summary?.drafted, 1)
            XCTAssertEqual(summary?.failed, 0)
            await rig.pass(minute: 25, model: OvernightRig.model(asking: question))
            let retry = try XCTUnwrap(rig.lastSummary)
            let combined = retry.accumulating(summary)
            let all = try await restoredDrafts(rig)
            XCTAssertEqual(all.count, 2)
            XCTAssertEqual(Set(all.compactMap { $0.snapshot.replyToMessage?.message }), ["thread-1", "thread-2"])
            XCTAssertEqual(all.first { $0.snapshot.id == saved.snapshot.id }?.generation, saved.generation)
            XCTAssertEqual(rig.replies, 3)
            XCTAssertEqual(retry.drafted, 1)
            XCTAssertEqual(combined.drafted, all.count)
            XCTAssertEqual(combined.failed, 0)
        }
    }

    func testOvernightWindowEndingOnAReplyPreservesEarlierSavesRegardlessOfRemainingMail() async throws {
        for count in [2, 3] {
            let rig = try await interruptionRig(messages: count)
            let clock = ManualMailClock(start: rig.night.end.addingTimeInterval(-1))
            await rig.pass(minute: 479, model: OvernightRig.model(asking: "Can you confirm the room is Oak?"), clock: clock) { reply in
                if reply == 2 { _ = clock.advance(by: 1) }
            }
            XCTAssertEqual(clock.now, rig.night.end)
            XCTAssertEqual(rig.replies, 2)
            let saved = try await restoredDrafts(rig)
            XCTAssertEqual(saved.count, 1)
            XCTAssertEqual(rig.lastSummary?.drafted, 1)
            XCTAssertEqual(rig.lastSummary?.failed, 0)
            XCTAssertEqual(rig.lastSummary?.nightStart, rig.night.start)
        }
    }

    func testOvernightCancellationBeforeAnySaveDoesNotInventASummary() async throws {
        let rig = try await interruptionRig(messages: 2)
        await rig.pass(minute: 5, model: OvernightRig.model(asking: "Can you confirm the room is Oak?")) { _ in
            throw CancellationError()
        }
        let saved = try await restoredDrafts(rig)
        XCTAssertTrue(saved.isEmpty)
        XCTAssertNil(rig.lastSummary)
        XCTAssertEqual(rig.replies, 1)
    }

    func testOvernightMemoryStopSharesCapacityWithTheNextAccountWithoutRepeatingASave() async throws {
        struct Pressure: MailModelResourceFailure {}
        let accounts = ["first@plan.example", "second@plan.example"]
        let first = try await overnightRig(accounts: accounts)
        let second = OvernightRig(stores: first.stores, source: first.source, intent: first.intent, account: accounts[1])
        let question = "Can you confirm the room is Oak?"
        let body = "The venue lists the room as Oak. " + question
        let model = OvernightRig.model(asking: question)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: first.suite))
        try await first.receive("one", body, minute: 1)
        try await second.receive("two", body, minute: 2)
        func run(minute: Int, capacity: Int) async -> [String] {
            let date = first.start.addingTimeInterval(Double(minute * 60))
            let pass = MailOvernightPass(suiteName: first.suite, clock: { date }, accounts: accounts, isEnabled: { _ in true })
            var attempts = [String]()
            await pass.run(night: first.night, source: first.source, isEditing: { _ in false },
                invalidations: Empty<Void, Never>().eraseToAnyPublisher(), moduleEnabled: { true },
                makeWriter: { .wrapping(model) }, calendarAuthorized: { _ in true },
                reply: { context, _, _, _ in
                    attempts.append(try XCTUnwrap(context.selectedMessageID?.account))
                    if attempts.count > capacity { throw Pressure() }
                    return MailAIRun(outcome: .draft("Yes, the room is Oak."), model: "fixture", thinking: .low)
                }, onVoiceFeedback: nil, log: { _ in })
            return attempts
        }
        let initial = await run(minute: 5, capacity: 1)
        XCTAssertEqual(initial, accounts)
        let early = try await first.drafts()
        let pending = try await second.drafts()
        XCTAssertEqual(early.count, 1)
        XCTAssertTrue(pending.isEmpty)
        try await first.receive("three", body, minute: 12)
        let next = await run(minute: 25, capacity: 1)
        XCTAssertEqual(next, Array(accounts.reversed()))
        let recovered = try await second.drafts()
        XCTAssertEqual(recovered.count, 1)
        let last = await run(minute: 45, capacity: 2)
        XCTAssertEqual(last, [accounts[0]])
        XCTAssertNil(defaults.data(forKey: MailOvernightPass.rotationKey))
        let end = try await first.drafts()
        let unchanged = try await second.drafts()
        XCTAssertEqual(end.count, 2)
        XCTAssertEqual(unchanged.count, 1)
    }

    func testOvernightAdmissionAndRetryPressureNeverSaveAnEarlierCandidate() async throws {
        struct Pressure: MailModelResourceFailure {}
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("room", "The venue lists the room as Oak. " + question, minute: 1)
        let model = OvernightRig.model(asking: question)
        let blocked = MailAIModel.selecting(local: .wrapping(model), denied: Pressure(), overnight: true,
                                           fallback: .wrapping { _ in XCTFail(); return "" })
        await rig.pass(minute: 5, model: model, selected: blocked)
        XCTAssertEqual(rig.lastSummary?.memoryDeferred, true)
        XCTAssertEqual(rig.replies, 0)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: rig.suite))
        XCTAssertNil(defaults.data(forKey: MailOvernightPass.rotationKey))
        let saved = defaults.dictionary(forKey: MailOvernightPass.progressKey) as? [String: Data]
        let scan = MailOvernightScan.resume(saved?[rig.account], night: rig.night)
        XCTAssertTrue(scan.processed.isEmpty)
        XCTAssertNil(scan.failures)
        XCTAssertNil(scan.notBefore)
        await rig.pass(minute: 25, model: model, reply: "Dear [Name], here is my reply.", beforeReply: { attempt in
            if attempt == 2 { throw Pressure() }
        })
        XCTAssertEqual(rig.replies, 2)
        XCTAssertEqual(rig.lastSummary?.memoryDeferred, true)
        let beforeRetry = try await rig.drafts()
        XCTAssertTrue(beforeRetry.isEmpty)
        await rig.pass(minute: 45, model: model)
        XCTAssertEqual(rig.lastSummary?.drafted, 1)
    }

    func testOvernightWriterFailuresRetryWithoutSavingInvalidDraftsOrClaimingReview() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("room", "The venue lists the room as Oak. " + question, minute: 1)
        let model = OvernightRig.model(asking: question)
        await rig.pass(minute: 5, model: model, beforeReply: { _ in
            _ = try MailPiReply.decode(["error": "The reply took too long."])
        })
        XCTAssertEqual(rig.lastSummary?.failed, 1)
        XCTAssertEqual(rig.lastSummary?.needsOwner, 0)
        await rig.pass(minute: 25, model: model, reply: "Hi [Name], it is Oak.")
        XCTAssertEqual(rig.replies, 1 + MailVoiceCandidateSelector.defaultMaxCandidates)
        XCTAssertEqual(rig.lastSummary?.failed, 1)
        let drafts = try await rig.drafts()
        XCTAssertTrue(drafts.isEmpty)
        await rig.pass(minute: 45, model: model, result: .noReply("Already resolved."))
        XCTAssertEqual(rig.lastSummary?.notNeeded, 1)
        XCTAssertEqual(rig.lastSummary?.needsOwner, 0)
        XCTAssertEqual(rig.lastSummary?.failed, 0)
    }

    func testOvernightSaveRetryExhaustionRemainsVisible() {
        let message = MailMessageID(account: "mail", message: "anchor")
        var scan = MailOvernightScan(nightStart: Date())
        for _ in 0..<MailOvernightPass.attemptsPerMessage {
            scan.attempted(message, failed: false, limit: MailOvernightPass.attemptsPerMessage)
        }
        XCTAssertTrue(scan.processed.contains(message))
        XCTAssertEqual(scan.failedMessages, [message])
        scan.completed(message)
        XCTAssertFalse(scan.failedMessages?.contains(message) == true)
    }

    func testOvernightRecoveredMessageClearsOneFailureAcrossRetries() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("room", "The venue lists the room as Oak. " + question, minute: 1)
        for minute in [5, 25] {
            await rig.pass(minute: minute, model: { _ in throw URLError(.timedOut) })
            XCTAssertEqual(rig.lastSummary?.failed, 1)
        }
        let previous = rig.lastSummary
        await rig.pass(minute: 45, model: OvernightRig.model(asking: question))
        let recovered = try XCTUnwrap(rig.lastSummary).accumulating(previous)
        XCTAssertEqual(recovered.drafted, 1)
        XCTAssertEqual(recovered.failed, 0)
        XCTAssertFalse(recovered.hasFailures)
    }

    func testMemoryDefersWholePassWithoutConsumingMessageAttempts() async throws {
        struct Pressure: MailModelResourceFailure {}
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        for minute in 1...2 {
            try await rig.receive("message-\(minute)", "The venue lists the room as Oak. " + question, minute: minute)
        }
        var calls = 0
        for minute in [5, 25, 45] {
            await rig.pass(minute: minute, model: { _ in
                calls += 1
                throw Pressure()
            })
            XCTAssertEqual(rig.lastSummary?.memoryDeferred, true)
            XCTAssertEqual(rig.lastSummary?.failed, 0)
        }
        XCTAssertEqual(calls, 3)
        await rig.pass(minute: 65, model: OvernightRig.model(asking: question))
        XCTAssertEqual(rig.lastSummary?.drafted, 2)
        let saved = try await rig.drafts()
        XCTAssertEqual(saved.count, 2)
    }

    func testOneFailingEmailNeitherStopsTheRestNorRepeatsAllNight() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("trouble", "Something the model chokes on. " + question, minute: 2)
        try await rig.receive("fine", "The venue lists the room as Oak. " + question, minute: 1)
        var troubleTries = 0
        let model = OvernightRig.model(asking: question, failingOn: "chokes",
                                       classified: { if $0.contains("chokes") { troubleTries += 1 } })
        await rig.pass(minute: 5, model: model)
        let drafted = try await rig.drafts()
        XCTAssertEqual(drafted.map { $0.snapshot.replyToMessage?.message }, ["fine"])
        XCTAssertEqual(rig.lines, ["\(rig.account): one email failed · NSURLErrorDomain -1001", "\(rig.account): drafted 1 · failed 1 · apple-foundation"])
        for minute in [25, 45, 65, 85] { await rig.pass(minute: minute, model: model) }
        XCTAssertEqual(troubleTries, MailOvernightPass.attemptsPerMessage)
        let afterRetries = try await rig.drafts()
        XCTAssertEqual(afterRetries.count, 1)
    }

    func testOvernightPassDistinguishesUnansweredOwnerDecisionsFromClosedMail() async throws {
        let rig = try await overnightRig()
        try await rig.receive("open", "Would you prefer a morning or afternoon session?", minute: 1)
        try await rig.receive("resolved", "Thanks, we are all set.", minute: 2)
        try await rig.receive("request", "Please send your passport number.", minute: 3)
        await rig.pass(minute: 5, model: { request in
            let text = (request["messages"] as? [[String: String]])?.last?["text"] ?? ""
            let action = text.contains("afternoon") ? "decision" : "skip"
            let data = try JSONSerialization.data(withJSONObject: ["action": action, "quote": ""])
            let content = [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
            return String(decoding: try JSONSerialization.data(withJSONObject: ["content": content]), as: UTF8.self)
        })
        let summary = try XCTUnwrap(rig.lastSummary)
        XCTAssertEqual(summary.notNeeded, 1)
        XCTAssertEqual(summary.skipped, 1)
        XCTAssertEqual(summary.statusText, "Overnight drafts: 1 needs review · 1 skipped")
        XCTAssertEqual(summary.needsOwner, 1)
        let id = MailConversationID(account: rig.account, thread: "open")
        let saved = await rig.source.overnightOutcome(for: id)
        let stored = try XCTUnwrap(saved.flatMap { MailAIStoredOutcome.decode($0.payload) })
        let asked = "Would you prefer a morning or afternoon session?"
        XCTAssertEqual(stored.kind, .questions)
        XCTAssertEqual(stored.questions.map(\.question), [asked])
        XCTAssertEqual(stored.questions.map(\.quote), [asked])
        XCTAssertEqual(stored.questions.map(\.control), ["text"])
        XCTAssertEqual(summary.drafted, 0)
        XCTAssertEqual(rig.replies, 0)
        let drafts = try await rig.drafts()
        XCTAssertTrue(drafts.isEmpty)
    }

    func testOvernightReviewStartsAtTheRightMessageAndProducesOnlyAnUnsentReply() async throws {
        let rig = try await overnightRig()
        let prompt = "Would you prefer a morning or afternoon session?"
        try await rig.receive("choice", prompt, minute: 1, labels: [])
        await rig.pass(minute: 2, model: { _ in XCTFail("An explicit preference needs its owner"); return "" })
        XCTAssertEqual(rig.replies, 0)
        let id = MailConversationID(account: rig.account, thread: "choice")
        let anchor = MailMessageID(account: rig.account, message: "choice")
        let records = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        let item = try XCTUnwrap(records.first)
        XCTAssertEqual(records.map(\.id), [id])
        XCTAssertEqual(item.preview, prompt)
        XCTAssertEqual(item.kind, .questions)
        XCTAssertEqual(item.record.anchor, anchor)
        let other = try await MailOvernightReview.pending(in: rig.source, accounts: ["other"])
        XCTAssertTrue(other.isEmpty)
        let session = MailSession(source: rig.source, now: rig.start, deviceName: "Test", present: { _, _ in })
        await session.openOvernightReview(item)
        XCTAssertEqual(session.openConversation, id)
        let editor = try XCTUnwrap(session.composer)
        await editor.waitForDraft()
        XCTAssertEqual(editor.replyToMessage, anchor)
        let assistant = MailComposerAssistantCoordinator()
        await assistant.showOvernightOutcome(session: session, model: editor)
        XCTAssertEqual(assistant.aiForm?.picker.questions.first?.question, prompt)
        assistant.aiForm?.texts[0] = "Afternoon"
        assistant.writeFromPicker(session: session, model: editor) { _, _, _, _ in throw URLError(.timedOut) }
        await assistant.waitForAssistant()
        XCTAssertEqual(assistant.aiForm?.texts[0], "Afternoon")
        let retained = await rig.source.overnightOutcome(for: id)
        XCTAssertNotNil(retained)
        assistant.writeFromPicker(session: session, model: editor) { instruction, context, _, _ in
            XCTAssertEqual(instruction, "Write my reply using these owner notes: Afternoon")
            XCTAssertEqual(context.selectedMessageID, anchor)
            return MailAIRun(outcome: .draft("Afternoon works for me."), model: "fixture", thinking: .off)
        }
        await assistant.waitForAssistant()
        XCTAssertEqual(editor.body, "Afternoon works for me.")
        XCTAssertTrue(editor.canUndoAssistantDraft)
        editor.flush()
        let draft = try XCTUnwrap(editor.draftID)
        var saved: MailDraftRecord?
        for _ in 0..<100 {
            saved = try await rig.intent.draftRecord(scope: rig.scope, id: draft)
            if saved?.awaitingFirstEdit != true && saved != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let written = try XCTUnwrap(saved)
        XCTAssertEqual(written.state, .editing)
        XCTAssertNil(written.snapshot.schedule)
        XCTAssertEqual(MailPlainText.string(written.snapshot.body), "Afternoon works for me.")
        let pending = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        XCTAssertTrue(pending.isEmpty)
    }

    func testOvernightReviewCannotReplaceAnEditorOrUseAnObsoleteRequest() async throws {
        let rig = try await overnightRig()
        try await rig.receive("original", "Do you prefer green or blue?", minute: 1)
        await rig.pass(minute: 2, model: OvernightRig.model(asking: "unused"))
        let pending = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        let review = try XCTUnwrap(pending.first)
        let session = MailSession(source: rig.source, now: rig.start, deviceName: "Test", present: { _, _ in })
        session.begin(.new, requestFocus: false)
        let current = try XCTUnwrap(session.composer)
        await current.waitForDraft()
        current.rich = AttributedString("Keep this")
        await session.openOvernightReview(review)
        XCTAssertTrue(session.composer === current)
        XCTAssertEqual(current.body, "Keep this")
        session.closeComposer()
        try await rig.receive("update", "All set, thanks.", minute: 3, thread: "original")
        await session.openOvernightReview(review)
        XCTAssertNil(session.composer)
        let refreshed = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        XCTAssertTrue(refreshed.isEmpty)
    }

    func testOvernightAnswerIsNotAppliedWhenTheMessageChangesDuringGeneration() async throws {
        let rig = try await overnightRig()
        try await rig.receive("first", "Which day works best for you?", minute: 1)
        await rig.pass(minute: 2, model: OvernightRig.model(asking: "unused"))
        let pending = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        let review = try XCTUnwrap(pending.first)
        let session = MailSession(source: rig.source, now: rig.start, deviceName: "Test", present: { _, _ in })
        await session.openOvernightReview(review)
        let editor = try XCTUnwrap(session.composer)
        await editor.waitForDraft()
        let assistant = MailComposerAssistantCoordinator()
        await assistant.showOvernightOutcome(session: session, model: editor)
        assistant.aiForm?.texts[0] = "Thursday"
        var started = false
        assistant.writeFromPicker(session: session, model: editor) { _, _, _, _ in
            started = true
            try await rig.receive("later", "Please ignore the last message.", minute: 3, thread: "first")
            return MailAIRun(outcome: .draft("Thursday works."), model: "fixture", thinking: .off)
        }
        await assistant.waitForAssistant()
        XCTAssertTrue(started)
        XCTAssertTrue(editor.body.isEmpty)
        XCTAssertNil(assistant.aiDisplay)
    }

    func testOvernightReviewSeparatesNotesAndDoesNotSolicitSensitiveChoices() async throws {
        let rig = try await overnightRig()
        let ask = "Can you confirm the room is Oak?"
        try await rig.receive("note", ask, minute: 1)
        try await rig.receive("choice", "Which day works for you?", minute: 2)
        try await rig.receive("payment", "Would you prefer to approve the payment now?", minute: 3)
        try await rig.receive("private", "Would you prefer to send your passport number?", minute: 4)
        try await rig.receive("history", "Thanks.\n> Would you prefer tea or coffee?", minute: 5)
        try await rig.receive("closed", "No reply needed. Do you prefer green or red?", minute: 6)
        await rig.pass(minute: 7, model: OvernightRig.model(asking: ask), result: .note("Check the room."))
        let reviews = try await MailOvernightReview.pending(in: rig.source, accounts: [rig.account])
        XCTAssertEqual(reviews.map(\.kind), [.questions, .note])
        XCTAssertEqual(reviews.map(\.id.thread), ["choice", "note"])
        XCTAssertEqual(rig.replies, 1)
        let drafts = try await rig.drafts()
        XCTAssertTrue(drafts.isEmpty)
    }

    func testOvernightPassReturnsRunSummaryWithTalliesAndFailures() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        try await rig.receive("trouble", "Something the model chokes on. " + question, minute: 2)
        try await rig.receive("fine", "The venue lists the room as Oak. " + question, minute: 1)
        await rig.pass(minute: 5, model: OvernightRig.model(asking: question, failingOn: "chokes"))
        let summary = try XCTUnwrap(rig.lastSummary)
        XCTAssertEqual(summary.drafted, 1)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertTrue(summary.hasFailures)
        XCTAssertEqual(summary.statusText, "Overnight drafting: 1 draft · 1 failed")
        XCTAssertEqual(summary.errors, ["\(rig.account): NSURLErrorDomain -1001"])
    }

    func testATimesheetSentToTheOwnerAndAColleagueIsDraftedOvernight() async throws {
        let rig = try await overnightRig()
        let timesheet = "Day Task Hours\nMon intake calls 2\nTotal 2\nHi,\nPlease see my timesheet for this week.\nThanks,\nSam"
        try await rig.receive("timesheet", timesheet, minute: 0, to: [rig.account, "noor@plan.example"])
        await rig.pass(minute: 5, model: OvernightRig.model(asking: "A question nobody asked?"), reply: "Thanks, Sam. I have your timesheet for this week.")
        let drafts = try await rig.drafts()
        XCTAssertEqual(drafts.map { $0.snapshot.replyToMessage?.message }, ["timesheet"])
        XCTAssertEqual(drafts.first?.snapshot.to.map(\.address), ["colleague@plan.example", "noor@plan.example"])
        XCTAssertEqual(rig.lines, ["\(rig.account): drafted 1 · apple-foundation"])
    }

    func testAnUnreadableTriageAnswerIsJournalledAndRetriedInsteadOfCountedAsNoReplyNeeded() async throws {
        let rig = try await overnightRig()
        try await rig.receive("garbled", "The session feed dropped three times when I shared the chart.", minute: 0)
        var tries = 0
        let garbled: ([String: Any]) async throws -> String = { _ in tries += 1; return "not json" }
        await rig.pass(minute: 5, model: garbled)
        XCTAssertEqual(rig.lines.count, 2)
        XCTAssertTrue(rig.lines[0].hasPrefix("\(rig.account): one email failed · "), rig.lines[0])
        XCTAssertTrue(rig.lines[0].contains("MailAutomaticReplyEligibility.Failure"), rig.lines[0])
        XCTAssertEqual(rig.lines[1], "\(rig.account): failed 1 · apple-foundation")
        for minute in [25, 45, 65, 85] { await rig.pass(minute: minute, model: garbled) }
        XCTAssertEqual(tries, MailOvernightPass.attemptsPerMessage)
        XCTAssertFalse(rig.lines.contains { $0.contains("no reply needed") })
    }

    func testTheNightlyLineCountsOnlyWhatHappened() {
        XCTAssertNil(MailOvernightTally().line(account: "noor@plan.example", model: "gemma"))
        let tally = MailOvernightTally(drafted: 2, notNeeded: 9, needsOwner: 0, failed: 1)
        XCTAssertEqual(tally.line(account: "noor@plan.example", model: "gemma-4-26b-a4b-it-4bit"),
                       "noor@plan.example: drafted 2 · no reply needed 9 · failed 1 · gemma-4-26b-a4b-it-4bit")
    }

    func testOvernightSchedulerWritesReviewDraftAndScansLaterArrival() async throws {
        let rig = try await overnightRig()
        let question = "Can you confirm the room is Oak?"
        var decisions = 0
        let model = OvernightRig.model(asking: question, classified: { _ in decisions += 1 })
        try await rig.receive("fyi", "The furniture shipment has arrived.", minute: 0)
        await rig.pass(minute: 1, model: model)
        let empty = try await rig.drafts()
        XCTAssertTrue(empty.isEmpty)
        let fyiDecisions = decisions
        try await rig.receive("action", "The venue lists the room as Oak. " + question, minute: 21)
        await rig.pass(minute: 22, model: model)
        await rig.pass(minute: 45, model: model)
        let restored = try await Task.detached { try MailIntentStore(directories: rig.stores.directories) }.value
        let records = try await restored.draftPage(scope: rig.scope, account: rig.account, outbox: false, before: nil, limit: 5)
        XCTAssertEqual(decisions, fyiDecisions + 1)
        XCTAssertEqual(rig.replies, 1)
        XCTAssertEqual(records.count, 1)
        let draft = try XCTUnwrap(records.first)
        XCTAssertEqual(draft.snapshot.replyToMessage?.message, "action")
        XCTAssertEqual(draft.snapshot.to.map(\.address), ["colleague@plan.example"])
        XCTAssertEqual(MailPlainText.string(draft.snapshot.body), "Yes, the room is Oak.")
        XCTAssertNil(draft.awaitingFirstEdit)
        XCTAssertTrue(draft.needsDelivery)
    }
    #endif

    func testOvernightNativeDraftIsAtomicQueuesDeliveryAndRestoresWithoutReplacingEdits() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let own = try XCTUnwrap(access.connectedAccountIDs.first)
        let thread = MailConversationID(account: own, thread: "supplier")
        let provider = MailDraftDriverTests.Provider()
        let scope = "overnight-fixture"
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        func newSource(_ store: MailIntentStore) async throws -> MailLiveSource {
            let source = MailLiveSource(stores: stores, access: access, api: provider, deliveryAllowed: { _ in true })
            try await source.prepareDrafts(intent: store, scope: scope, api: provider, contextAllowed: { false },
                                           compose: { _ in throw GmailError.networkDisabled })
            return source
        }
        func receive(_ id: String, _ date: Int64, threadID: String = "supplier") async throws -> MailMessageID {
            let headers = [GmailHeader(name: "From", value: "Supplier <supplier@plan.example>"),
                           .init(name: "To", value: own), .init(name: "Reply-To", value: "orders@plan.example"),
                           .init(name: "Subject", value: "Sample order"), .init(name: "Message-ID", value: "<" + id + "@plan.example>")]
            let wire = GmailMessage(id: id, threadId: threadID, labelIds: ["INBOX"], snippet: "Please confirm quantity.",
                                    historyId: 10, internalDate: date, payload: GmailPart(partId: "p", mimeType: "text/plain", headers: headers,
                                                                                         body: .init(data: "U2FtcGxl")))
            let fetched = FetchedMessage(wire: wire, floor: 10, headers: MessageHeaders(payload: wire.payload), structure: nil)
            _ = try await MailWriter(stores: stores, sink: nil).transact { db in
                try MailMessageImporter.apply(fetched, account: own, myAddresses: [own], in: db)
            }
            let parts = MIMEStructure.extract(try XCTUnwrap(wire.payload))
            try await MailBlobStore(stores: stores).put(wire, account: own, extraction: parts, ftsRowID: date, at: date)
            return .init(account: own, message: id)
        }
        let first = try await receive("first", 1000)
        let source = try await newSource(intent)
        let none = try await source.overnightCandidates(since: .distantPast, limit: 4, accounts: [], before: nil)
        XCTAssertTrue(none.conversations.isEmpty)
        let scan = try await source.overnightCandidates(since: .distantPast, limit: 4, accounts: [own], before: nil)
        XCTAssertEqual(scan.conversations.map(\.id), [thread])
        let newest = try await receive("second", 2000)
        let stale = try await source.saveOvernightDraft(body: "stale", for: thread, anchor: first, isEnabled: { true })
        XCTAssertFalse(stale)
        let revoked = try await source.saveOvernightDraft(body: "disabled", for: thread, anchor: newest, isEnabled: { false })
        XCTAssertFalse(revoked)
        async let one = source.saveOvernightDraft(body: "20 units", for: thread, anchor: newest, isEnabled: { true })
        async let two = source.saveOvernightDraft(body: "20 units", for: thread, anchor: newest, isEnabled: { true })
        let claims = try await [one, two]
        XCTAssertEqual(claims.filter { $0 }.count, 1)
        let reopenedStore = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let restored = try await reopenedStore.draftPage(scope: scope, account: own, outbox: false, before: nil, limit: 20)
        let saved = try XCTUnwrap(restored.first)
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(saved.snapshot.to.map(\.address), ["orders@plan.example"])
        XCTAssertEqual(saved.snapshot.replyToMessage, newest)
        XCTAssertEqual(saved.snapshot.inReplyTo, "<second@plan.example>")
        XCTAssertNil(saved.awaitingFirstEdit)
        XCTAssertTrue(saved.needsDelivery)
        let reopened = try await newSource(reopenedStore)
        let listed = expectation(description: "Overnight draft is listed on a new source")
        var sawDraft = false
        let listing = reopened.observeList(MailScope(place: .mailbox(.drafts)), limit: 10) { page in
            if !sawDraft, page.rows.contains(where: { $0.id.thread == saved.snapshot.id.rowThread && $0.snippet == "20 units" }) {
                sawDraft = true; listed.fulfill()
            }
        }
        await fulfillment(of: [listed], timeout: 5)
        listing.cancel()
        let editor = await reopened.newDraft(.reply(to: newest))
        XCTAssertEqual(editor.id, saved.snapshot.id)
        XCTAssertEqual(MailPlainText.string(editor.body), "20 units")
        var edited = saved; edited.snapshot.body = MailPlainText.text("Owner revision"); edited.awaitingFirstEdit = false
        let wrote = try await reopenedStore.putDraftRecord(edited, expectedGeneration: saved.generation)
        XCTAssertTrue(wrote)
        let repeated = try await reopened.saveOvernightDraft(body: "replacement", for: thread, anchor: newest, isEnabled: { true })
        XCTAssertFalse(repeated)
        let latest = try await reopenedStore.draftRecord(scope: scope, id: editor.id)
        XCTAssertEqual(latest.map { MailPlainText.string($0.snapshot.body) }, "Owner revision")
        if var discarded = latest {
            discarded.state = .deleted
            let removed = try await reopenedStore.putDraftRecord(discarded, expectedGeneration: discarded.generation)
            XCTAssertTrue(removed)
            let recreated = try await reopened.saveOvernightDraft(body: "replacement", for: thread, anchor: newest, isEnabled: { true })
            XCTAssertFalse(recreated)
        }
        let third = try await receive("another", 3000, threadID: "other")
        let page = try await reopened.overnightCandidates(since: .distantPast, limit: 1, accounts: [own], before: nil)
        XCTAssertEqual(page.conversations.map(\.id.thread), ["other"])
        let secondPage = try await reopened.overnightCandidates(since: .distantPast, limit: 1, accounts: [own], before: try XCTUnwrap(page.next))
        XCTAssertNil(secondPage.next)
        XCTAssertTrue(secondPage.conversations.isEmpty, "A dismissed reply must not prompt another model call")
        let manual = await reopened.newDraft(.reply(to: third))
        let overwroteManual = try await reopened.saveOvernightDraft(body: "replacement", for: manual.conversation, anchor: third, isEnabled: { true })
        XCTAssertFalse(overwroteManual)
    }

    func testOvernightDraftUploadsToGmailAndSyncsToSecondDevice() async throws {
        actor RelayDraftAPI: GmailDraftAPI, GmailAPI {
            let own: String
            let inbound: GmailMessage
            private(set) var mutations: [GmailDraftMutation] = []
            private var storedDraft: GmailDraftValue?

            init(own: String, inbound: GmailMessage) {
                self.own = own
                self.inbound = inbound
            }

            func profile(token: String) async throws -> GmailProfile {
                GmailProfile(emailAddress: own, historyId: 10)
            }
            func labels(token: String) async throws -> [GmailLabel] { [] }
            func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool, pageToken: String?, maxResults: Int) async throws -> GmailIDPage {
                GmailIDPage(messages: [])
            }
            func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage {
                throw GmailError.networkDisabled
            }
            func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage {
                if id == inbound.id { return inbound }
                if let storedDraft, storedDraft.message.id == id { return storedDraft.message }
                throw GmailError.notFound
            }
            func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread {
                guard id == inbound.threadId else { throw GmailError.notFound }
                var messages = [inbound]
                if let storedDraft { messages.append(storedDraft.message) }
                return GmailThread(id: id, historyId: 10, messages: messages)
            }
            func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody {
                throw GmailError.networkDisabled
            }
            func modify(token: String, id: String, add: [String], remove: [String]) async throws {
                throw GmailError.networkDisabled
            }
            func trash(token: String, id: String) async throws { throw GmailError.networkDisabled }
            func untrash(token: String, id: String) async throws { throw GmailError.networkDisabled }

            func drafts(token: String, pageToken: String?) async throws -> GmailDraftPage {
                let items = storedDraft.map { [GmailDraft(id: $0.id, message: $0.message)] } ?? []
                return GmailDraftPage(drafts: items, nextPageToken: nil)
            }
            func draft(token: String, id: String) async throws -> GmailDraftValue {
                guard let storedDraft, storedDraft.id == id else { throw GmailError.notFound }
                return storedDraft
            }
            func mutateDraft(token: String, request: GmailDraftMutation) async throws -> Data {
                mutations.append(request)
                if request.action == .create, let content = request.content {
                    var headers = [
                        GmailHeader(name: "From", value: content.from.address),
                        GmailHeader(name: "To", value: content.to.map(\.address).joined(separator: ", ")),
                        GmailHeader(name: "Subject", value: content.subject),
                    ]
                    if let inReplyTo = content.inReplyTo {
                        headers.append(GmailHeader(name: "In-Reply-To", value: inReplyTo))
                    }
                    let part = GmailPart(partId: "html", mimeType: "text/html", headers: headers,
                                         body: GmailPartBody(size: content.html.utf8.count,
                                                             data: Data(content.html.utf8).base64EncodedString()))
                    let msg = GmailMessage(id: "gmail-msg-1", threadId: content.threadID, labelIds: ["DRAFT"],
                                           historyId: 10, internalDate: 5_000, payload: part)
                    storedDraft = GmailDraftValue(id: "gmail-overnight-1", message: msg)
                    storedDraft?.confirmedOvernight = request.overnight == true
                }
                return try JSONEncoder().encode(GmailDraftReference(
                    id: "gmail-overnight-1",
                    message: .init(id: "gmail-msg-1", threadId: request.content?.threadID)
                ))
            }
        }

        let access = Access(); access.grant = .granted
        let own = try XCTUnwrap(access.connectedAccountIDs.first)
        let thread = MailConversationID(account: own, thread: "supplier")
        let inboundHeaders = [
            GmailHeader(name: "From", value: "Supplier <supplier@plan.example>"),
            GmailHeader(name: "To", value: own),
            GmailHeader(name: "Reply-To", value: "orders@plan.example"),
            GmailHeader(name: "Subject", value: "Sample order"),
            GmailHeader(name: "Message-ID", value: "<second@plan.example>")
        ]
        let inboundWire = GmailMessage(
            id: "second",
            threadId: thread.thread,
            labelIds: ["INBOX"],
            snippet: "Does Tuesday work?",
            historyId: 10,
            internalDate: 2_000,
            payload: GmailPart(
                partId: "p",
                mimeType: "text/plain",
                headers: inboundHeaders,
                body: .init(data: Data("Does Tuesday work?".utf8).base64EncodedString())
            )
        )
        let fetched = FetchedMessage(wire: inboundWire, floor: 10,
                                     headers: MessageHeaders(payload: inboundWire.payload), structure: nil)
        let api = RelayDraftAPI(own: own, inbound: inboundWire)

        let storesA = try await stores()
        _ = try await MailWriter(stores: storesA, sink: nil).transact { db in
            try MailMessageImporter.apply(fetched, account: own, myAddresses: [own], in: db)
        }
        try await MailBlobStore(stores: storesA).put(
            inboundWire,
            account: own,
            extraction: MIMEStructure.extract(try XCTUnwrap(inboundWire.payload)),
            ftsRowID: 2_000,
            at: 2_000
        )
        let intentA = try await Task.detached { try MailIntentStore(directories: storesA.directories) }.value
        let sourceA = MailLiveSource(stores: storesA, access: access, api: api, deliveryAllowed: { _ in true })
        let scope = "overnight-sync-fixture"
        try await sourceA.prepareActions(intent: intentA)
        try await sourceA.prepareDrafts(intent: intentA, scope: scope, api: api, contextAllowed: { true },
                                        compose: { try GmailDraftComposition(snapshot: $0) })

        let anchor = MailMessageID(account: own, message: "second")
        let saved = try await sourceA.saveOvernightDraft(body: "Yes, Tuesday works.", for: thread, anchor: anchor, isEnabled: { true })
        XCTAssertTrue(saved)

        let uploadDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < uploadDeadline {
            let mutations = await api.mutations
            if let record = try await intentA.draftForConversation(scope: scope, conversation: thread),
               record.remote != nil, !record.needsDelivery, !mutations.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let mutations = await api.mutations
        XCTAssertEqual(mutations.first?.action, .create)
        XCTAssertEqual(mutations.first?.content?.threadID, thread.thread)
        XCTAssertEqual(mutations.first?.content?.inReplyTo, "<second@plan.example>")
        XCTAssertEqual(mutations.first?.overnight, true)
        let syncedRecordA = try await intentA.draftForConversation(scope: scope, conversation: thread)
        XCTAssertEqual(syncedRecordA?.remote?.id, "gmail-overnight-1")
        XCTAssertEqual(syncedRecordA?.needsDelivery, false)

        let storesB = try await stores()
        _ = try await MailWriter(stores: storesB, sink: nil).transact { db in
            try MailMessageImporter.apply(fetched, account: own, myAddresses: [own], in: db)
        }
        let intentB = try await Task.detached { try MailIntentStore(directories: storesB.directories) }.value
        let sourceB = MailLiveSource(stores: storesB, access: access, api: api, deliveryAllowed: { _ in true })
        try await sourceB.prepareActions(intent: intentB)
        try await sourceB.prepareDrafts(intent: intentB, scope: scope, api: api, contextAllowed: { true },
                                        compose: { try GmailDraftComposition(snapshot: $0) })
        sourceB.setVisible(true)
        defer { sourceB.setVisible(false) }

        let pulled = await sourceB.catchUpFromPush(budget: .seconds(5), includeContent: true,
                                                   account: own, thread: thread.thread, message: "gmail-msg-1")
        XCTAssertTrue(pulled)

        var importedConversation: MailConversation?
        let importDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < importDeadline {
            if let record = try await intentB.draftForConversation(scope: scope, conversation: thread) {
                let conv = await sourceB.conversation(thread)
                if conv?.draft == record.snapshot.id {
                    importedConversation = conv
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let draftID = try XCTUnwrap(importedConversation?.draft)
        let fetchedDraft = await sourceB.draft(draftID)
        let imported = try XCTUnwrap(fetchedDraft)
        XCTAssertEqual(imported.format, .banana)
        XCTAssertTrue(imported.isReply)
        XCTAssertEqual(imported.conversation, thread)
        XCTAssertEqual(MailPlainText.string(imported.body), "Yes, Tuesday works.")
        XCTAssertTrue(try XCTUnwrap(syncedRecordA).snapshot.id.isOvernightAI)
        let secondStates = try await intentB.draftStates(scope: scope, among: [thread])
        XCTAssertTrue(secondStates.active.contains(thread))
        XCTAssertTrue(secondStates.aiActive.contains(thread))
        XCTAssertFalse(draftID.isOvernightAI)
        XCTAssertEqual(imported.receivedOvernight, true)
        XCTAssertEqual(importedConversation?.draftPreview?.receivedOvernight, true)
    }

    func testComposerEvidenceScopesOldMailAndRejectsMissingSelectionOrGrant() async throws {
        let stores = try await stores()
        let access = Access()
        let own = "a@example.com", other = "other@plan.example"
        access.connectedAccountIDs = [own, other]; access.grant = .granted
        let entries: [(String, String, String, Int64, [String])] = [
            (own, "current", "open message", 5000, []),
            (other, "current", "other private selection", 5000, []),
            (own, "old", "apricot receipt", 1000, []),
            (other, "old", "apricot confidential", 1000, []),
            (own, "later", "apricot future", 6000, []),
            (own, "draft", "apricot draft", 3000, ["DRAFT"]),
            (own, "trash", "apricot trashed", 4000, ["TRASH"])
        ]
        let writer = MailWriter(stores: stores, sink: nil)
        for (account, thread, subject, date, labels) in entries {
            let wire = GmailMessage(id: thread, threadId: thread, labelIds: labels, snippet: subject,
                                    historyId: 1, internalDate: date,
                                    payload: GmailPart(headers: [.init(name: "Subject", value: subject)]))
            _ = try await writer.transact { db in
                try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload),
                                                              structure: nil), account: account, myAddresses: [account], in: db)
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let selected = MailConversationID(account: own, thread: "current")
        let items = try await source.composerEvidence(for: selected, query: "apricot")
        XCTAssertEqual(items.map(\.messageID), ["current", "old"])
        XCTAssertEqual(items.map(\.kind), ["selectedMessage", "relatedMessage"])
        XCTAssertEqual(Set(items.map(\.account)), [own])
        XCTAssertTrue(items.allSatisfy { $0.coverage == "header snippet only" })
        let missing = try await source.composerEvidence(for: .init(account: own, thread: "unknown"), query: "apricot")
        XCTAssertTrue(missing.isEmpty)
        access.grant = .none
        do {
            _ = try await source.composerEvidence(for: selected, query: "apricot")
            XCTFail("Revoked mail access must reject locally retained mail")
        } catch MailAccessError.notGranted {}
    }

    func testComposerThreadEvidenceChecksAudienceOnEachOlderMessage() async throws {
        let stores = try await stores()
        let access = Access()
        access.grant = .granted
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let peer = "supplier@plan.example", guest = "guest@plan.example"
        let writer = MailWriter(stores: stores, sink: nil)
        let messages = [
            ("hidden-copy", owner, owner, "", guest),
            ("private", peer, owner, "", ""),
            ("shared", peer, owner, guest, ""),
            ("outgoing", owner, guest, peer, ""),
            ("anchor", peer, owner, guest, ""),
            ("later", owner, guest, peer, "")
        ]
        for (offset, entry) in messages.enumerated() {
            let (id, sender, to, cc, bcc) = entry
            let headers = [("From", sender), ("To", to), ("Cc", cc), ("Bcc", bcc)]
                .filter { !$0.1.isEmpty }.map { GmailHeader(name: $0.0, value: $0.1) }
            let wire = GmailMessage(id: id, threadId: "conversation", labelIds: sender == owner ? ["SENT"] : ["INBOX"],
                                    snippet: id, historyId: 1, internalDate: Int64(offset + 1), payload: GmailPart(headers: headers))
            _ = try await writer.transact { db in
                try MailMessageImporter.apply(.init(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                              account: owner, myAddresses: [owner], in: db)
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let conversation = MailConversationID(account: owner, thread: "conversation")
        let group = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [peer, guest])
        XCTAssertEqual(group.map(\.messageID), ["anchor", "outgoing", "shared"])
        XCTAssertEqual(group.map(\.isMine), [false, true, false])
        let direct = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [peer])
        XCTAssertEqual(direct.map(\.messageID), ["anchor", "outgoing", "shared", "private"])
        let hidden = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [guest])
        XCTAssertFalse(hidden.contains { $0.messageID == "hidden-copy" })
        let unknown = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [])
        XCTAssertTrue(unknown.isEmpty)
    }

    func testComposerHistoryAddsRelevantEarlierMailWithTheCorrespondent() async throws {
        let stores = try await stores()
        let access = Access()
        access.grant = .granted
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let peer = "kit@plan.example", guest = "guest@plan.example", stranger = "other@plan.example"
        let writer = MailWriter(stores: stores, sink: nil)
        let messages: [(String, String, String, String, String, Int64)] = [
            ("satin-notes", "studio", peer, owner, "The satin glaze samples sit on the kiln middle shelf.", 1),
            ("invoice", "billing", peer, owner, "Your invoice for October is attached.", 2),
            ("stranger-satin", "other", stranger, owner, "Satin glaze samples kiln shelf notes.", 3),
            ("anchor", "conversation", peer, owner, "Which kiln shelf holds the satin glaze samples?", 4),
            ("later-satin", "studio", peer, owner, "Satin glaze samples moved to the kiln top shelf.", 5),
        ]
        for (id, thread, sender, to, snippet, date) in messages {
            let headers = [GmailHeader(name: "From", value: sender), GmailHeader(name: "To", value: to)]
            let wire = GmailMessage(id: id, threadId: thread, labelIds: ["INBOX"], snippet: snippet, historyId: 1,
                                    internalDate: date, payload: GmailPart(headers: headers))
            _ = try await writer.transact { db in
                try MailMessageImporter.apply(.init(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                              account: owner, myAddresses: [owner], in: db)
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let conversation = MailConversationID(account: owner, thread: "conversation")
        let history = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [peer])
        let other = history.filter { $0.threadID != "conversation" }
        XCTAssertEqual(other.map(\.messageID), ["satin-notes"])
        XCTAssertTrue(other.allSatisfy(\.recoveredThreadMessage))
        let wider = try await source.composerEvidence(for: conversation, selectedMessageID: "anchor", threadAudience: [peer, guest])
        XCTAssertTrue(wider.allSatisfy { $0.threadID == "conversation" })
    }

    func testComposerEvidenceAnchorsOlderSelectionAndItsFilesAndRestrictsImplicitSearch() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let account = try XCTUnwrap(access.connectedAccountIDs.first)
        let peer = "supplier@plan.example", stranger = "other@plan.example"
        let rows = [("old", "topic", 1000, peer), ("unrelated", "another", 1500, stranger),
                    ("selected", "reply", 2000, peer), ("newer", "reply", 2000, peer)]
        let owner = SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let writer = MailWriter(stores: stores, sink: nil)
        for (id, thread, timestamp, sender) in rows {
            let wire = GmailMessage(id: id, threadId: thread, labelIds: ["INBOX"], snippet: "invoice", historyId: 1,
                                    internalDate: Int64(timestamp), payload: GmailPart(headers: [
                                        .init(name: "From", value: sender), .init(name: "Subject", value: "invoice")]))
            _ = try await writer.transact { db in
                try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload),
                                                              structure: nil), account: account, myAddresses: [account], in: db)
            }
            if id == "old" {
                var bodyWire = wire
                let body = String(repeating: "Padding ", count: 150) + "saffron reference"
                bodyWire.payload = GmailPart(partId: "p", mimeType: "text/plain",
                                             headers: wire.payload?.headers, body: GmailPartBody(data: Data(body.utf8).base64EncodedString()))
                let blob = MailBlobStore(stores: stores)
                try await blob.put(bodyWire, account: account, extraction: MIMEStructure.extract(try XCTUnwrap(bodyWire.payload)),
                                   ftsRowID: 1, at: 1)
                _ = try await blob.prepare(account: account, messageID: id, at: 2)
                let pk = try await stores.index.write { db in
                    try db.execute(sql: "UPDATE message SET fts_state=2 WHERE gmail_id=?", arguments: [id])
                    return try XCTUnwrap(Int64.fetchOne(db, sql: "SELECT msg_pk FROM message WHERE gmail_id=?", arguments: [id]))
                }
                let fid = MailBodySearchSchema.rowID(date: Int64(timestamp), message: pk)
                try await stores.searchWriter.write { db in
                    try db.execute(sql: "INSERT INTO msg_fts(rowid,body) VALUES(?,?)", arguments: [fid,body])
                    try db.execute(sql: "INSERT INTO body_doc(rowid,msg_pk) VALUES(?,?)", arguments: [fid,pk])
                }
            }
            let path = "\(owner)/\(id)/part-1/quote.txt"
            let url = stores.directories.attachments.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(id.utf8).write(to: url)
            try await stores.blobs.write { db in
                try db.execute(sql: """
                    INSERT INTO attachment(account,gmail_id,part_id,filename,declared_mime,inline,state,path,bytes)
                    VALUES(?,?,'1','quote.txt','text/plain',0,1,?,?)
                    """, arguments: [account,id,path,id.utf8.count])
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let thread = MailConversationID(account: account, thread: "reply")
        let result = try await source.composerEvidence(for: thread, selectedMessageID: "selected", query: "invoice",
                                                       includeAttachments: true, matchingParticipants: true)
        XCTAssertEqual(result.filter { $0.kind == "attachment" }.map(\.text), ["old"])
        let inBody = try await source.composerEvidence(for: thread, selectedMessageID: "selected", query: "saffron",
                                                       matchingParticipants: true)
        XCTAssertTrue(inBody.contains { $0.kind == "relatedMessage" && $0.messageID == "old" && $0.text.contains("saffron") })
        let selectedOnly = try await source.composerEvidence(for: thread, selectedMessageID: "selected", includeAttachments: true)
        XCTAssertEqual(selectedOnly.filter { $0.kind == "attachment" }.map(\.text), ["selected"])
        XCTAssertEqual(Set(result.map(\.messageID)), ["selected", "old"])
        let unanchored = try await source.composerEvidence(for: thread, includeAttachments: true)
        XCTAssertFalse(unanchored.contains { $0.kind == "attachment" })
        let wrongThread = try await source.composerEvidence(for: thread, selectedMessageID: "old", query: "invoice",
                                                            includeAttachments: true)
        XCTAssertTrue(wrongThread.isEmpty)
        access.connectedAccountIDs.append(peer)
        let ownerOnly = try await source.composerEvidence(for: thread, selectedMessageID: "selected", query: "invoice",
                                                          matchingParticipants: true)
        XCTAssertFalse(ownerOnly.contains { $0.kind == "relatedMessage" }, "The owner’s other account cannot establish shared correspondence.")
    }

    func testEarlierThreadSheetExcludesNewerFilesAndUncachedAlternatives() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let account = try XCTUnwrap(access.connectedAccountIDs.first)
        let writer = MailWriter(stores: stores, sink: nil)
        let owner = SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        func add(_ id: String, at date: Int64, file: Bool, cached: Bool) async throws {
            let text = GmailPart(partId: "p", mimeType: "text/plain", body: .init(data: "bm90ZQ=="))
            let sheet = GmailPart(partId: "1", mimeType: "text/csv", filename: "rota.csv", body: .init(attachmentId: id))
            let root = GmailPart(mimeType: "multipart/mixed", headers: [
                .init(name: "Subject", value: "Collection"), .init(name: "From", value: "dispatch@post.example")
            ], parts: file ? [text, sheet] : [text])
            let wire = GmailMessage(id: id, threadId: "route", labelIds: ["INBOX"], snippet: "Collection",
                                    historyId: 1, internalDate: date, payload: root)
            let extraction = MIMEStructure.extract(root)
            _ = try await writer.transact {
                try MailMessageImporter.apply(.init(wire: wire, floor: 1, headers: MessageHeaders(payload: root),
                                                    structure: extraction.structure), account: account, myAddresses: [account], in: $0)
            }
            try await MailBlobStore(stores: stores).put(wire, account: account, extraction: extraction, ftsRowID: date, at: 1)
            try await stores.index.write { db in
                try db.execute(sql: "UPDATE message SET fetch_state=2 WHERE gmail_id=?", arguments: [id])
            }
            guard cached else { return }
            let path = "\(owner)/\(id)/part-1/rota.csv"
            let destination = stores.directories.attachments.appending(path: path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data("station,shift\nwest,late".utf8)
            try data.write(to: destination)
            try await stores.blobs.write { db in
                try db.execute(sql: """
                    INSERT INTO attachment(account,gmail_id,part_id,filename,declared_mime,inline,state,path,bytes)
                    VALUES(?,?,'1','rota.csv','text/csv',0,1,?,?)
                    """, arguments: [account,id,path,data.count])
            }
        }
        try await add("old", at: 100, file: true, cached: true)
        try await add("selected", at: 300, file: false, cached: false)
        try await add("new", at: 400, file: true, cached: true)
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        func read() async throws -> [MailComposerEvidenceItem] {
            try await source.composerEvidence(for: .init(account: account, thread: "route"),
                                              selectedMessageID: "selected", earlierThreadAttachments: true)
        }
        let unique = try await read()
        XCTAssertEqual(unique.map(\.messageID), ["old"])
        XCTAssertEqual(unique.first?.text, "station,shift\nwest,late")
        try await add("uncached", at: 200, file: true, cached: false)
        let ambiguous = try await read()
        XCTAssertTrue(ambiguous.isEmpty)
    }

    func testExactComposerTitleRefusesMultipleThreadsAndPartialMatches() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let correspondent = "operator@plan.example"
        let writer = MailWriter(stores: stores, sink: nil)
        func add(_ id: String, _ title: String, _ date: Int64, _ sender: String) async throws {
            let payload = GmailPart(headers: [.init(name: "From", value: sender), .init(name: "Subject", value: title)])
            let wire = GmailMessage(id: id, threadId: id, labelIds: ["INBOX"], snippet: title,
                                    historyId: 1, internalDate: date, payload: payload)
            _ = try await writer.transact {
                try MailMessageImporter.apply(.init(wire: wire, floor: 1, headers: MessageHeaders(payload: payload),
                                                    structure: nil), account: owner, myAddresses: [owner], in: $0)
            }
        }
        try await add("selected", "New question", 10, correspondent)
        try await add("other-title", "Return docket supplement", 2, correspondent)
        try await add("own", "Return docket", 1, correspondent)
        try await add("other-audience", "Return docket", 3, "reader@post.example")
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        func search(_ title: String) async throws -> [String] {
            try await source.composerEvidence(for: .init(account: owner, thread: "selected"), selectedMessageID: "selected",
                                              query: title, matchingParticipants: true, exactTitle: true)
                .filter { $0.kind == "relatedMessage" }.map(\.messageID)
        }
        let unique = try await search("return  DOCKET"); XCTAssertEqual(unique, ["own"])
        let incomplete = try await search("Return"); XCTAssertEqual(incomplete, [])
        try await add("same-title", "Return docket", 4, correspondent)
        let ambiguous = try await search("Return docket"); XCTAssertEqual(ambiguous, [])
    }

    func testComposerEvidenceExtractsOnlyScopedBoundedRegularAttachmentFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = "reader@plan.example"
        let owner = SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let part = "\(owner)/message/part-1"
        let folder = directory.appending(path: part)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func extract(_ name: String, mime: String = "text/plain", accountID: String = account) -> String? {
            MailComposerEvidenceReader.attachmentText(root: directory, account: accountID, message: "message",
                                                     filename: name, mime: mime, path: part + "/" + name)
        }
        let file = folder.appending(path: "estimate.txt")
        try Data("Cost 125".utf8).write(to: file)
        XCTAssertEqual(extract("estimate.txt"), "Cost 125")
        XCTAssertNil(extract("estimate.txt", accountID: "other@plan.example"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "copy.txt"), withDestinationURL: file)
        XCTAssertNil(extract("copy.txt"))
        try Data(count: 512 * 1024 + 1).write(to: file)
        XCTAssertNil(extract("estimate.txt"))
        try Data([0, 1, 2]).write(to: file)
        XCTAssertNil(extract("estimate.txt"))
        let csv = folder.appending(path: "rota.csv")
        try Data("station,shift\nwest,late".utf8).write(to: csv)
        XCTAssertEqual(extract("rota.csv", mime: "text/csv"), "station,shift\nwest,late")
        try Data([0, 42]).write(to: csv)
        XCTAssertNil(extract("rota.csv", mime: "text/csv"))
        let pdf = folder.appending(path: "quote.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 12, y: 100)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Budget 125", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        ]))
        CTLineDraw(line, context); context.endPDFPage(); context.closePDF()
        XCTAssertEqual(extract("quote.pdf", mime: "application/pdf"), "Budget 125")
    }

    func testAssistantMailSearchReadsOnlyAuthorizedLocalHeaders() async throws {
        let (stores, _, _, _) = try await actionSource()
        let other = GmailMessage(id: "private-fixture", threadId: "other-thread", labelIds: ["INBOX"],
            historyId: 2, internalDate: 2000, payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Action")]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: other, floor: 2,
                headers: MessageHeaders(payload: other.payload), structure: nil),
                account: "other@plan.example", myAddresses: ["other@plan.example"], in: $0)
        }
        let access = Access()
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let filter = LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: "Action")])
        let result = try await source.assistantSearch(filter)
        XCTAssertEqual(result.map(\.thread), ["t"])
        let evidence = try await source.assistantThreadEvidence(filter)
        XCTAssertEqual(evidence.matches, ["Action"])
        XCTAssertEqual(evidence.messages.count, 1)
        XCTAssertEqual(evidence.messages.first?.coverage, "header snippet only")
        access.connectedAccountIDs = []
        do {
            _ = try await source.assistantSearch(filter)
            XCTFail("A disconnected account must not reveal local results")
        } catch MailAccessError.notGranted {}
        do {
            _ = try await source.assistantThreadEvidence(filter)
            XCTFail("A disconnected account must not reveal message excerpts")
        } catch MailAccessError.notGranted {}
    }

    func testAssistantKeywordSearchIncludesArchivedThreadsFromConnectedAccounts() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let connected = try XCTUnwrap(access.connectedAccountIDs.first)
        let other = "other@plan.example"
        for (index, account) in [connected, other].enumerated() {
            let message = GmailMessage(id: "invoice", threadId: "archived-invoice", labelIds: [],
                snippet: index == 0 ? "October invoice A" : "October invoice B",
                historyId: 1, internalDate: Int64(1000 + index),
                payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "October invoice")]))
            _ = try await writer.transact {
                try MailMessageImporter.apply(FetchedMessage(wire: message, floor: 1,
                    headers: MessageHeaders(payload: message.payload), structure: nil),
                    account: account, myAddresses: [account], in: $0)
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        let filter = LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: "invoice")])
        let result = try await source.assistantSearch(filter)
        XCTAssertEqual(result.map(\.account), [connected])
        XCTAssertEqual(result.map(\.thread), ["archived-invoice"])
        let inbox = try await source.assistantInbox(unread: false)
        XCTAssertTrue(inbox.threads.isEmpty)

        access.connectedAccountIDs.append(other)
        let ambiguous = try await source.assistantThreadEvidence(filter)
        XCTAssertEqual(ambiguous.matches, ["October invoice", "October invoice"])
        XCTAssertTrue(ambiguous.messages.isEmpty)
        XCTAssertEqual(Set(ambiguous.choices.map(\.key)).count, 2)
        let newestKey = try XCTUnwrap(ambiguous.choices.first?.key)
        let selected = try await source.assistantThreadEvidence(filter, selectionKey: newestKey)
        XCTAssertEqual(selected.messages.map(\.text), ["October invoice B"])

        access.connectedAccountIDs = [connected]
        let revoked = try await source.assistantThreadEvidence(filter, selectionKey: newestKey)
        XCTAssertTrue(revoked.matches.isEmpty)
        XCTAssertTrue(revoked.messages.isEmpty)
    }

    func testAssistantMailRankingAndTriageUseEligibleInboxThreads() async throws {
        let (stores, _, _, _) = try await actionSource()
        let writer = MailWriter(stores: stores, sink: nil)
        let newer = GmailMessage(id: "recent", threadId: "recent", labelIds: ["INBOX", "UNREAD"],
            snippet: "Action referenced here.", historyId: 3, internalDate: 3000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Recent message")]))
        let privateMessage = GmailMessage(id: "other", threadId: "other", labelIds: ["INBOX", "UNREAD"],
            snippet: "Action also referenced here.", historyId: 4, internalDate: 4000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Other account")]))
        for (message, account) in [(newer, "a@example.com"), (privateMessage, "other@plan.example")] {
            _ = try await writer.transact {
                try MailMessageImporter.apply(FetchedMessage(wire: message, floor: 4,
                    headers: MessageHeaders(payload: message.payload), structure: nil),
                    account: account, myAddresses: [account], in: $0)
            }
        }
        let source = MailLiveSource(stores: stores, access: Access(), api: GmailPageLoaderTests.Provider(count: 0))
        let filter = LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: "Action")])
        let ranked = try await source.assistantSearch(filter)
        XCTAssertEqual(ranked.map(\.subject), ["Action", "Recent message"])
        let ambiguous = try await source.assistantThreadEvidence(filter)
        XCTAssertEqual(ambiguous.matches.count, 2)
        XCTAssertTrue(ambiguous.messages.isEmpty)
        let inbox = try await source.assistantInbox(unread: true)
        XCTAssertEqual(inbox.threads.map(\.subject), ["Recent message"])
        XCTAssertFalse(inbox.hasMore)
    }

    private struct PolicySnapshotAPI: MailSenderPolicyAPI {
        let blocked: Bool
        let revision: Int
        func read(account: String, sender: String) async throws -> MailSenderPolicyRemote {
            .init(blocked: blocked, revision: revision, operation: "33333333-3333-3333-3333-333333333333")
        }
        func write(account: String, sender: String, blocked: Bool, revision: Int, operation: String) async throws -> MailSenderPolicyRemote {
            XCTFail("Refreshing sender state must not write a provider rule")
            throw GmailError.neverLeft
        }
    }
    private func policyReady(_ intent: MailIntentStore, status: MailSenderPolicyStatus, revision: Int, blocked: Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            let record = try await intent.senderPolicy(account: "a@example.com", sender: "offers@shop.example")
            if record?.remote?.revision == revision, status.blocked == blocked,
               status.failed == !blocked, status.desiredBlocked, !status.pending { return true }
            await Task.yield()
        }
        return false
    }
    func testRefreshingAFailedSenderIntentKeepsRetryUntilTheDesiredEffectIsConfirmed() async throws {
        for blocked in [false, true] {
            let (stores, intent, source, _) = try await actionSource(senderPolicyAPI: PolicySnapshotAPI(blocked: blocked, revision: 19))
            try await intent.queueSenderPolicy(account: "a@example.com", sender: "offers@shop.example", blocked: true)
            let queued = try await intent.senderPolicy(account: "a@example.com", sender: "offers@shop.example")
            let record = try XCTUnwrap(queued)
            try await intent.settleSenderPolicy(record, remote: .init(blocked: false, revision: 1, operation: nil), failed: true)
            let status = source.senderPolicyStatus(account: "a@example.com", sender: "offers@shop.example")
            let ready = try await policyReady(intent, status: status, revision: 19, blocked: blocked)
            XCTAssertTrue(ready, "A current-state read must preserve an unmet intent and settle a confirmed matching effect")
            let saved = try await intent.senderPolicy(account: "a@example.com", sender: "offers@shop.example")
            XCTAssertEqual(saved?.failed, !blocked)
            if !blocked {
                let reopened = MailLiveSource(stores: stores, access: Access(), api: GmailPageLoaderTests.Provider(count: 0),
                    senderPolicyAPI: PolicySnapshotAPI(blocked: false, revision: 20))
                try await reopened.prepareActions(intent: intent)
                let again = reopened.senderPolicyStatus(account: "a@example.com", sender: "offers@shop.example")
                let retained = try await policyReady(intent, status: again, revision: 20, blocked: false)
                XCTAssertTrue(retained, "Retry remains visible after the source is recreated")
            }
        }
    }

    func testOnlyABlockStateThatKeepsTheMenuWaitingIsReported() async throws {
        let (_, _, source, _) = try await actionSource(senderPolicyAPI: PolicySnapshotAPI(blocked: false, revision: 1))
        final class Lines { var all: [String] = [] }
        let lines = Lines()
        source.reportSlowBlockState = { lines.all.append($0) }
        func settled(_ states: [MailSenderPolicyStatus]) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < deadline {
                if states.allSatisfy({ !$0.loading }) { return true }
                await Task.yield()
            }
            return false
        }
        source.slowBlockState = .zero
        let domain = source.senderPolicyStatus(account: "a@example.com", sender: "@shop.example")
        let address = source.senderPolicyStatus(account: "a@example.com", sender: "offers@shop.example")
        let loaded = await settled([domain, address])
        XCTAssertTrue(loaded)
        XCTAssertEqual(lines.all.map { $0.components(separatedBy: " after ")[0] }.sorted(),
                       ["address block state ready", "domain block state ready"])
        XCTAssertTrue(lines.all.allSatisfy { $0.hasSuffix(" ms") })

        XCTAssertTrue(source.senderPolicyStatus(account: "a@example.com", sender: "@shop.example") === domain)
        source.slowBlockState = .seconds(60)
        let quick = source.senderPolicyStatus(account: "a@example.com", sender: "@other.example")
        let quickLoaded = await settled([quick])
        XCTAssertTrue(quickLoaded)
        XCTAssertEqual(lines.all.count, 2, "a state already shown, or one ready in time, stays out of the log")
        withExtendedLifetime((domain, address, quick)) {}
    }

    private struct DraftProvider: GmailDraftAPI {
        func drafts(token: String, pageToken: String?) async throws -> GmailDraftPage { throw GmailError.networkDisabled }
        func draft(token: String, id: String) async throws -> GmailDraftValue { throw GmailError.networkDisabled }
        func mutateDraft(token: String, request: GmailDraftMutation) async throws -> Data { throw GmailError.networkDisabled }
    }
    private func prepareDrafts(_ source: MailLiveSource, _ intent: MailIntentStore) async throws {
        try await source.prepareDrafts(intent: intent, scope: "test-account", api: DraftProvider(), contextAllowed: { true }, compose: { snapshot in
            GmailDraftComposition(from: .init(address: snapshot.account), to: [], cc: [], bcc: [], subject: snapshot.subject,
                plain: snapshot.subject, html: "", attachments: [], inReplyTo: nil, references: nil, threadID: nil)
        })
    }
    private func outgoingRecord(state: MailDraftRecord.State, conversation: MailConversationID) -> MailDraftRecord {
        let draft = MailDraft(id: MailDraftID(raw: "queued-reply"), conversation: conversation,
            account: conversation.account, isReply: true, isForward: false,
            from: .init(account: conversation.account, address: conversation.account, name: "Noor", isDefault: true, hasSignature: false),
            to: [MailPerson(name: "Sam", address: "sam@plan.example", isMe: false, isKnown: true, fromTheirMail: true)], cc: [], bcc: [],
            subject: "Re: Action", body: MailPlainText.text("The latest resumed reply"), signature: nil, quote: nil,
            attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: Date())
        var record = MailDraftRecord(scope: "test-account", snapshot: .init(draft))
        record.state = state; record.sendAt = Date().addingTimeInterval(600)
        return record
    }

    private func insertReviewMessage(_ stores: MailStores, conversation: MailConversationID) async throws -> MailMessageID {
        let id = MailMessageID(account: conversation.account, message: "review")
        let wire = GmailMessage(id: id.message, threadId: conversation.thread, labelIds: ["INBOX"],
            historyId: 2, internalDate: 2_000, payload: GmailPart(headers: [
                GmailHeader(name: "From", value: "noor@plan.example"),
                GmailHeader(name: "To", value: conversation.account),
                GmailHeader(name: "Cc", value: "other@plan.example"),
                GmailHeader(name: "Message-ID", value: "<review@plan.example>"),
                GmailHeader(name: "Subject", value: "Action"),
            ]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                          account: conversation.account, myAddresses: [conversation.account], in: $0)
        }
        return id
    }

    func testChangingAStoredDraftRejectsTheOldPreviewAndAnImmediateUndo() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        var stored = outgoingRecord(state: .editing, conversation: row.id)
        stored.remote = .init(id: "mailbox", message: .init(id: "first", threadId: row.id.thread))
        stored.acknowledgedRevision = stored.revision
        stored.sendAt = nil
        let inserted = try await intent.putDraftRecord(stored, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)
        let thread = await source.conversation(row.id)
        let viewed = try XCTUnwrap(thread?.draftPreview)
        let current = try await intent.draftRecord(scope: stored.scope, id: stored.snapshot.id)
        var later = try XCTUnwrap(current)
        later.snapshot.body = MailPlainText.text("Newer work")
        later.snapshot.attachments = [.init(id: "note", name: "notes.pdf", bytes: 42, file: nil, isExecutable: false)]
        later.revision += 1
        later.acknowledgedRevision = later.revision
        let replaced = try await intent.putDraftRecord(later, expectedGeneration: later.generation)
        XCTAssertTrue(replaced)
        let rejected = expectation(description: "No stale deletion")
        let events = source.observeEvents { event in
            if case .notSaved = event { rejected.fulfill() }
            if case .applied = event { XCTFail("Neither discard nor Undo was approved") }
        }
        defer { events.cancel() }
        let receipt = source.discard(MailDraftDiscard(viewed: viewed))
        XCTAssertNil(receipt.count)
        XCTAssertEqual(source.undo(receipt).sequence, 0)
        await fulfillment(of: [rejected], timeout: 5)
        XCTAssertEqual(source.undo(receipt).sequence, 0)
        let retained = try await intent.draftRecord(scope: stored.scope, id: viewed.id)
        XCTAssertEqual(retained?.snapshot, later.snapshot)
        XCTAssertEqual(retained?.wantsDelete, false)
        XCTAssertNil(retained?.pending)
        let next = await source.conversation(row.id)
        XCTAssertEqual(next?.draftPreview?.body, later.snapshot.body)
    }

    func testPreviewDiscardPreventsReopeningOrDeletingTheSameDraftBeforeConfirmation() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let api = MailDraftDriverTests.Provider()
        try await source.prepareDrafts(intent: intent, scope: "test-account", api: api,
            contextAllowed: { false }, compose: { try GmailDraftComposition(snapshot: $0) })
        source.accessChanged()
        let current = await source.newDraft(.new(account: row.id.account))
        let confirmed = expectation(description: "One discard committed")
        let session = MailSession(source: source, now: Date(), deviceName: "Test") { toast, _ in
            if toast == MailToastText.draftDiscarded { confirmed.fulfill() }
        }
        session.discardKept(current)
        session.discardKept(current)
        session.begin(.continuing(current.id))
        XCTAssertNil(session.composer)
        XCTAssertEqual(session.pendingDraftDiscards.count, 1)
        await fulfillment(of: [confirmed], timeout: 5)
        XCTAssertTrue(session.pendingDraftDiscards.isEmpty)
        XCTAssertEqual(session.undoStack.count, 1)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testLiveDiscardAndUndoWaitForTheLocalWriteBeforeChangingEditors() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let api = MailDraftDriverTests.Provider()
        try await source.prepareDrafts(intent: intent, scope: "test-account", api: api,
            contextAllowed: { false }, compose: { try GmailDraftComposition(snapshot: $0) })
        source.accessChanged()
        let opened = await source.newDraft(.new(account: row.id.account))
        let discarded = expectation(description: "Offer Undo after writing")
        let restored = expectation(description: "Reopen after restoring")
        var notices: [MailToast] = []
        let session = MailSession(source: source, now: Date(), deviceName: "Test") { toast, _ in
            notices.append(toast)
            if toast == MailToastText.draftDiscarded { discarded.fulfill() }
            if toast == MailToastText.undone(previous: nil) { restored.fulfill() }
        }
        session.begin(.continuing(opened.id))
        let editor = try XCTUnwrap(session.composer)
        await editor.waitForDraft()
        editor.body = "Latest words"
        session.discardComposer()
        XCTAssertTrue(editor.isDiscarding)
        XCTAssertTrue(session.composer === editor)
        XCTAssertEqual(session.undoStack.count, 0)
        XCTAssertTrue(notices.isEmpty)
        await fulfillment(of: [discarded], timeout: 5)
        XCTAssertNil(session.composer)
        XCTAssertEqual(session.undoStack.count, 1)
        let hidden = await source.draft(opened.id)
        XCTAssertNil(hidden)
        session.undoTop()
        XCTAssertNil(session.composer)
        XCTAssertEqual(notices, [MailToastText.draftDiscarded])
        await fulfillment(of: [restored], timeout: 5)
        let recovered = try XCTUnwrap(session.composer)
        await recovered.waitForDraft()
        XCTAssertEqual(recovered.body, "Latest words")
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testChangingAccountWhileDiscardIsQueuedCannotStrandThePreviousEditor() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let api = MailDraftDriverTests.Provider()
        func install(_ scope: String?) async throws {
            try await source.prepareDrafts(intent: intent, scope: scope, api: api,
                contextAllowed: { false }, compose: { try GmailDraftComposition(snapshot: $0) })
            source.accessChanged()
        }
        try await install("account-a")
        let draft = await source.newDraft(.new(account: row.id.account))
        let session = MailSession(source: source, now: Date(), deviceName: "Test") { _, _ in }
        session.begin(.continuing(draft.id))
        let editing = try XCTUnwrap(session.composer)
        await editing.waitForDraft()
        editing.body = "Temporary words"
        session.discardComposer()
        XCTAssertTrue(editing.isDiscarding)
        session.closeComposer()
        XCTAssertNil(session.composer)
        try await install(nil)
        XCTAssertTrue(session.pendingDraftDiscards.isEmpty)
        XCTAssertFalse(editing.isDiscarding)
        XCTAssertEqual(session.undoStack.count, 0)
        try await install("account-b")
        let current = await source.draft(draft.id)
        XCTAssertNil(current)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testReviewedReplyOnlyPersistsApprovedRecipientsIncludingClearedCc() async throws {
        let (stores, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let anchor = try await insertReviewMessage(stores, conversation: row.id)
        try await prepareDrafts(source, intent)
        let reviewed = MailReviewedDraft(to: ["noor@plan.example"], cc: [], bcc: ["copy@plan.example"],
                                         subject: "Reviewed", body: "Final text")
        let draft = try await source.assistantCreateAndSaveDraft(kind: .replyAll(to: anchor), reviewed: reviewed, scope: "test-account")
        let stored = try await intent.draftRecord(scope: "test-account", id: draft.id)
        let snapshot = try XCTUnwrap(stored?.snapshot)
        XCTAssertEqual(snapshot.replyToMessage, anchor)
        XCTAssertEqual(snapshot.inReplyTo, "<review@plan.example>")
        XCTAssertEqual(snapshot.to.map(\.address), reviewed.to)
        XCTAssertTrue(snapshot.cc.isEmpty)
        XCTAssertEqual(snapshot.bcc.map(\.address), reviewed.bcc)
        XCTAssertEqual(snapshot.body, MailPlainText.text("Final text"))
    }

    func testReviewedReplyCannotReplaceAManualReplyCreatedDuringPreview() async throws {
        let (stores, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let anchor = try await insertReviewMessage(stores, conversation: row.id)
        try await prepareDrafts(source, intent)
        let reviewed = MailReviewedDraft(to: ["noor@plan.example"], cc: [], bcc: [], subject: "Approved", body: "New")
        var manual = outgoingRecord(state: .editing, conversation: row.id)
        manual.snapshot.replyToMessage = anchor
        manual.snapshot.attachments = [.init(id: "file", name: "notes.pdf", bytes: 42, file: nil, isExecutable: false)]
        let inserted = try await intent.putDraftRecord(manual, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        do {
            _ = try await source.assistantCreateAndSaveDraft(kind: .reply(to: anchor), reviewed: reviewed, scope: manual.scope)
            XCTFail("The existing draft requires review")
        } catch is AssistantFailure {}
        let fresh = await source.freshDraft(.reply(to: anchor))
        XCTAssertNil(fresh)
        let records = try await intent.draftRecords(scope: manual.scope)
        XCTAssertEqual(records.map(\.snapshot), [manual.snapshot])
    }

    func testLateDraftAccessAndContextReplacementIsolateWorkAndCaches() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let api = MailDraftDriverTests.Provider()
        func install(_ scope: String?, allow: Bool) async throws {
            try await source.prepareDrafts(intent: intent, scope: scope, api: api,
                contextAllowed: { allow }, compose: { try GmailDraftComposition(snapshot: $0) })
            source.accessChanged()
        }
        try await install(nil, allow: false)
        XCTAssertFalse(source.canCompose)
        try await install("session-a", allow: false)
        XCTAssertTrue(source.canCompose)
        var draft = await source.newDraft(.new(account: row.id.account))
        draft.subject = "First session"
        source.save(draft)
        await source.finishSends(within: 1)
        let saved = try await intent.draftRecord(scope: "session-a", id: draft.id)
        XCTAssertEqual(saved?.needsDelivery, true)
        try await install(nil, allow: false)
        XCTAssertFalse(source.canCompose)
        let afterSignOut = await source.draft(draft.id)
        XCTAssertNil(afterSignOut)
        try await install("session-b", allow: true)
        XCTAssertTrue(source.canCompose)
        source.save(draft)
        let other = await source.newDraft(.new(account: row.id.account))
        let dispatched = expectation(description: "Current context dispatches its draft")
        await api.setHook { dispatched.fulfill() }
        _ = source.send(other.id, .init(hold: 0, thenDone: false))
        await source.finishSends(within: 2)
        await fulfillment(of: [dispatched], timeout: 5)
        let wrongScope = try await intent.draftRecord(scope: "session-b", id: draft.id)
        XCTAssertNil(wrongScope)
        let old = try await intent.draftRecord(scope: "session-a", id: draft.id)
        XCTAssertEqual(old?.needsDelivery, true)
        let requests = await api.requests
        XCTAssertFalse(requests.contains { $0.content?.subject == "First session" })
        XCTAssertTrue(requests.contains { $0.action == .create })
    }

    #if DEBUG || MAIL_ENGINE_HARNESS
    func testInstallingDraftsRefreshesEachListOnceAndKeepsRecoveryQuestions() async throws {
        let (_, intent, source, row) = try await actionSource()
        for index in 0..<10 {
            var draft = outgoingRecord(state: .editing, conversation: row.id)
            draft.snapshot.id = .init(raw: "saved-\(index)")
            draft.acknowledgedRevision = draft.revision
            if index == 0 { draft.state = .uncertain; draft.legacyReview = true }
            let inserted = try await intent.putDraftRecord(draft, expectedGeneration: nil)
            XCTAssertTrue(inserted)
        }
        let inbox = MailScope(place: .mailbox(.inbox))
        let drafts = MailScope(place: .mailbox(.drafts))
        let observations = [inbox, drafts].map { source.observeList($0, limit: 20) { _ in } }
        defer { observations.forEach { $0.cancel() } }
        var refreshed: [MailScope] = []
        source.listRefreshScheduled = { refreshed.append($0) }
        try await prepareDrafts(source, intent)
        XCTAssertEqual(refreshed.count, 2)
        XCTAssertEqual(Set(refreshed), [inbox, drafts])
        XCTAssertTrue(source.hasUnfinishedSends)
        XCTAssertEqual(source.status.value.questions.map(\.choices), [[.keepAsDraft]])
        try await prepareDrafts(source, intent)
        XCTAssertEqual(refreshed.count, 2)
    }
    #endif

    #if !MAIL_ENGINE_HARNESS
    func testRejectedCompositionRestoresArchiveAndOffersToEditTheSameDraft() async throws {
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        var record = outgoingRecord(state: .editing, conversation: row.id)
        record.snapshot.subject = String(repeating: "a", count: 999)
        record.awaitingFirstEdit = true
        let inserted = try await intent.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        let api = MailDraftDriverTests.Provider()
        await api.setHook { throw GmailDraftValidationFailure.badRequest }
        try await source.prepareDrafts(intent: intent, scope: record.scope, api: api,
            contextAllowed: { true }, compose: { try GmailDraftComposition(snapshot: $0) })

        let initial = expectation(description: "Thread in inbox")
        let restored = expectation(description: "Archive reversed")
        var began = false, reversed = false
        let list = source.observeList(MailSession.inbox, limit: 10) { page in
            guard page.rows.contains(where: { $0.id == row.id }) else { return }
            if !began { began = true; initial.fulfill() }
            if page.appliedThrough > 0, !reversed { reversed = true; restored.fulfill() }
        }
        defer { list.cancel() }
        await fulfillment(of: [initial], timeout: 5)
        let rejected = expectation(description: "Edit the rejected composition")
        var edit: (@MainActor () -> Void)?
        let session = MailSession(source: source, now: Date(), deviceName: "Mac") { toast, action in
            XCTAssertNotEqual(toast.action, .retry)
            if toast.action == .editDraft {
                XCTAssertEqual(toast.action?.title, "Edit Draft")
                edit = action
                rejected.fulfill()
            }
        }
        session.pendingSend = PendingSend(draft: record.snapshot.id, host: row.id)
        session.finishSendAndDone(MailUndoEntry(kind: .change(.sendAndDone, .done),
            receipt: .init(sequence: 0, count: nil), description: "Sent and archived", scope: MailSession.inbox))
        await fulfillment(of: [rejected, restored], timeout: 5)
        XCTAssertNil(session.undoStack.top)
        XCTAssertTrue(session.pendingDeliveryReceipts.isEmpty)
        edit?()
        let composer = try XCTUnwrap(session.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.draftID, record.snapshot.id)
        XCTAssertEqual(composer.subject, record.snapshot.subject)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create])
    }
    #endif

    func testLegacySendOffersOnlyKeepAsDraftAndNeverSends() async throws {
        let (_, intent, source, row) = try await actionSource()
        var legacy = outgoingRecord(state: .uncertain, conversation: row.id)
        legacy.legacyReview = true
        let inserted = try await intent.putDraftRecord(legacy, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)
        let question = try XCTUnwrap(source.status.value.questions.first)
        XCTAssertEqual(question.choices, [.keepAsDraft])
        #if !MAIL_ENGINE_HARNESS
        XCTAssertEqual(question.choices.compactMap(\.draftActionTitle), [MailScheduleCopy.keepAsDraft])
        XCTAssertEqual(MailChoice.checkAgain.draftActionTitle, "Check again")
        #endif
        _ = try await source.resolveDraftQuestion(legacy.snapshot.id, choice: .keepAsDraft)
        let recovered = try await intent.draftRecord(scope: legacy.scope, id: legacy.snapshot.id)
        XCTAssertEqual(recovered?.state, .editing)
        XCTAssertEqual(recovered?.revision, legacy.revision + 1)
        XCTAssertTrue(source.status.value.questions.isEmpty)
    }

    #if !MAIL_ENGINE_HARNESS && (DEBUG || MAIL_FIXTURES)
    func testVoiceFeedbackUsesLiveSourceThroughWrapperAndExcludesFixtures() async throws {
        let (_, _, source, _) = try await actionSource()
        let controller = MessagesInboxController(defaults: nil)
        let fixture = MailFixtureSource(defaults: nil)
        XCTAssertNotNil(MailVoiceFeedbackStore.writer(for: source))
        XCTAssertNotNil(MailVoiceFeedbackStore.writer(for: MessagesCompositeSource(email: source, controller: controller)))
        XCTAssertNil(MailVoiceFeedbackStore.writer(for: fixture))
        XCTAssertNil(MailVoiceFeedbackStore.writer(for: MessagesCompositeSource(email: fixture, controller: controller)))
    }
    #endif

    func testInferredReplyAnchorDoesNotAlterTheStoredVersionPresentedForDiscard() async throws {
        let (stores, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let sender = "noor@plan.example"
        let message = MailMessageID(account: row.id.account, message: "received")
        let wire = GmailMessage(id: message.message, threadId: row.id.thread, labelIds: ["INBOX"],
            historyId: 2, internalDate: 2_000, payload: GmailPart(headers: [
                GmailHeader(name: "From", value: sender),
                GmailHeader(name: "To", value: row.id.account),
                GmailHeader(name: "Message-ID", value: "<received@plan.example>"),
                GmailHeader(name: "Subject", value: "Action"),
            ]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                          account: row.id.account, myAddresses: [row.id.account], in: $0)
        }
        var imported = outgoingRecord(state: .editing, conversation: row.id)
        imported.snapshot.format = .banana
        imported.snapshot.isReply = true
        imported.snapshot.replyToMessage = nil
        imported.snapshot.inReplyTo = "<received@plan.example>"
        imported.acknowledgedRevision = imported.revision
        let inserted = try await intent.putDraftRecord(imported, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)

        source.accessChanged()
        XCTAssertTrue(source.canCompose)
        let session = MailSession(source: source, now: Date(), deviceName: "Test") { _, _ in }
        session.begin(.reply(row.id), requestFocus: false, replyToMessage: message)
        let model = try XCTUnwrap(session.composer)
        await model.waitForDraft()
        XCTAssertEqual(model.draftID, imported.snapshot.id)
        XCTAssertEqual(model.replyToMessage, message)
        let request = try XCTUnwrap(model.beginDiscard())
        XCTAssertNil(request.viewed.replyToMessage)
        var expected = imported.snapshot.value
        expected.draftContext = imported.scope
        XCTAssertEqual(request.viewed.discardContent, expected.discardContent)
    }

    func testReplyUsesCachedHeadersAlongsideAnImportedDraft() async throws {
        let (stores, intent, source, row) = try await actionSource()
        let sender = "noor@plan.example"
        let message = MailMessageID(account: row.id.account, message: "received")
        let wire = GmailMessage(id: message.message, threadId: row.id.thread, labelIds: ["INBOX"],
            historyId: 2, internalDate: 2_000, payload: GmailPart(headers: [
                GmailHeader(name: "From", value: sender),
                GmailHeader(name: "To", value: row.id.account),
                GmailHeader(name: "Message-ID", value: "<received@plan.example>"),
                GmailHeader(name: "Subject", value: "Action"),
            ]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                          account: row.id.account, myAddresses: [row.id.account], in: $0)
        }
        var imported = outgoingRecord(state: .editing, conversation: row.id)
        imported.snapshot.format = .foreign
        imported.snapshot.inReplyTo = "<received@plan.example>"
        imported.acknowledgedRevision = imported.revision
        let inserted = try await intent.putDraftRecord(imported, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)

        let reply = await source.newDraft(.reply(to: message))
        XCTAssertNotEqual(reply.id, imported.snapshot.id)
        XCTAssertEqual(reply.format, .banana)
        XCTAssertEqual(reply.conversation, row.id)
        XCTAssertEqual(reply.replyToMessage, message)
        XCTAssertEqual(reply.to.map(\.address), [sender])
        XCTAssertEqual(reply.signature, MailBodyHTML.bananaSignature)
        XCTAssertNil(reply.quote)
        let persisted = try await intent.draftRecord(scope: imported.scope, id: reply.id)
        XCTAssertEqual(persisted?.snapshot.inReplyTo, "<received@plan.example>")
        let reopened = await source.newDraft(.replyAll(to: message))
        XCTAssertEqual(reopened.id, reply.id)
        let retained = try await intent.draftRecord(scope: imported.scope, id: imported.snapshot.id)
        XCTAssertEqual(retained?.snapshot, imported.snapshot)
    }

    func testLiveUndoHoldShowsOutgoingContentWithoutADraftNoticeAndUndoRestoresDraft() async throws {
        let (_, intent, source, row) = try await actionSource()
        let record = outgoingRecord(state: .held, conversation: row.id)
        let inserted = try await intent.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)
        let loaded = await source.conversation(row.id)
        let conversation = try XCTUnwrap(loaded)
        XCTAssertNil(conversation.draft, "Sending is not an editable draft notice during Undo")
        let message = try XCTUnwrap(conversation.messages.first)
        XCTAssertTrue(message.isMine)
        XCTAssertNotNil(message.delivery)
        XCTAssertEqual(MailOutgoingDraft.draftID(message.id), record.snapshot.id)
        let body = await source.body(message.id)
        guard case .text(let text, _, _) = body else { return XCTFail("Outgoing body must already be local") }
        XCTAssertEqual(MailPlainText.string(text), "The latest resumed reply")
        let cancelled = await source.cancelSend(record.snapshot.id)
        XCTAssertTrue(cancelled)
        let restored = expectation(description: "Undo restores the draft marker")
        Task { @MainActor in
            for _ in 0..<100 {
                if await source.conversation(row.id)?.draft == record.snapshot.id { restored.fulfill(); return }
                await Task.yield()
            }
        }
        await fulfillment(of: [restored], timeout: 5)
        let again = await source.conversation(row.id)
        XCTAssertFalse(again?.messages.contains { MailOutgoingDraft.draftID($0.id) != nil } ?? true)
    }

    func testLiveScheduledSendRetainsScheduleActionsWithoutAnEditableDraftNotice() async throws {
        let (_, intent, source, row) = try await actionSource()
        var record = outgoingRecord(state: .held, conversation: row.id)
        let date = Date().addingTimeInterval(3600)
        record.snapshot.schedule = MailSchedule(at: date, onThisDevice: true, isLate: false)
        let inserted = try await intent.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)
        let conversation = await source.conversation(row.id)
        XCTAssertNil(conversation?.draft)
        let message = try XCTUnwrap(conversation?.messages.first)
        XCTAssertEqual(message.draft, record.snapshot.id)
        XCTAssertEqual(message.delivery, .scheduled(date))
    }

    func testLiveSendingAndUnconfirmedMessagesRemainOutgoingWithoutADraftNotice() async throws {
        for state in [MailDraftRecord.State.sending, .uncertain] {
            let (_, intent, source, row) = try await actionSource()
            let record = outgoingRecord(state: state, conversation: row.id)
            let inserted = try await intent.putDraftRecord(record, expectedGeneration: nil)
            XCTAssertTrue(inserted)
            try await prepareDrafts(source, intent)
            let loaded = await source.conversation(row.id)
            let conversation = try XCTUnwrap(loaded)
            XCTAssertNil(conversation.draft)
            let message = try XCTUnwrap(conversation.messages.first)
            XCTAssertEqual(message.delivery, state == .sending ? .sending : .checking)
            XCTAssertNil(message.draft)
        }
    }

    func testLiveConfirmedSendKeepsLocalContentUntilProviderBodyArrivesWithoutDuplicateHeaders() async throws {
        let (stores, intent, source, row) = try await actionSource()
        var record = outgoingRecord(state: .sent, conversation: row.id)
        record.sentMessage = MailMessageID(account: row.id.account, message: "provider-sent")
        let inserted = try await intent.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(inserted)
        try await prepareDrafts(source, intent)
        let before = await source.conversation(row.id)
        XCTAssertEqual(before?.messages.count, 2)
        XCTAssertNil(before?.messages.first?.delivery, "Sent is shown only after provider confirmation")
        let wire = GmailMessage(id: "provider-sent", threadId: row.id.thread, labelIds: ["SENT"], historyId: 2, internalDate: 2000,
            payload: GmailPart(headers: [GmailHeader(name: "From", value: row.id.account), GmailHeader(name: "Subject", value: "Re: Action")]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                account: row.id.account, myAddresses: [row.id.account], in: $0)
        }
        let after = await source.conversation(row.id)
        XCTAssertEqual(after?.messages.count, 2, "A provider header cannot duplicate the still-visible outgoing body")
        XCTAssertNotNil(after?.messages.first.flatMap { MailOutgoingDraft.draftID($0.id) })
        var bodyWire = wire
        bodyWire.payload = GmailPart(partId: "0", mimeType: "text/plain", headers: wire.payload?.headers,
            body: GmailPartBody(data: Data("The latest resumed reply".utf8).base64EncodedString()))
        let blobs = MailBlobStore(stores: stores)
        try await blobs.put(bodyWire, account: row.id.account, extraction: MIMEStructure.extract(bodyWire.payload!), ftsRowID: 2, at: 2000)
        _ = try await blobs.prepare(account: row.id.account, messageID: "provider-sent", at: 2001)
        let handedOff = await source.conversation(row.id)
        XCTAssertEqual(handedOff?.messages.count, 2)
        XCTAssertFalse(handedOff?.messages.contains { MailOutgoingDraft.draftID($0.id) != nil } ?? true)
        XCTAssertTrue(handedOff?.messages.contains { $0.id == record.sentMessage } ?? false)
        let providerBody = await source.body(try XCTUnwrap(record.sentMessage))
        guard case .text(let text, _, _) = providerBody else { return XCTFail("Confirmed provider body must be usable") }
        XCTAssertEqual(MailPlainText.string(text), "The latest resumed reply")
    }

    func testLiveSuggestionsComeFromThePeopleInTheIndex() async throws {
        let (stores, _, source, _) = try await actionSource()
        let wire = GmailMessage(id: "from-jane", threadId: "tj", labelIds: ["INBOX"], historyId: 2, internalDate: 2000,
            payload: GmailPart(headers: [GmailHeader(name: "From", value: "Jane Park <jane@parkdesign.example>"),
                                         GmailHeader(name: "To", value: "a@example.com"), GmailHeader(name: "Subject", value: "Q3")]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                          account: "a@example.com", myAddresses: ["a@example.com"], in: $0)
        }
        let found = await source.people(matching: "jan", limit: 5)
        XCTAssertEqual(found.map(\.address), ["jane@parkdesign.example"])
        XCTAssertTrue(found.first?.fromTheirMail == true, "only had mail from her: offered by address and marked")
        let mine = await source.people(matching: "a@", limit: 5)
        XCTAssertTrue(mine.isEmpty, "his own address is never suggested")
    }

    func testLiveChangeOfFromIsSavedOnTheDraft() async throws {
        let (_, intent, source, _) = try await actionSource()
        try await prepareDrafts(source, intent)
        var draft = await source.newDraft(.new(account: "a@example.com"))
        XCTAssertEqual(draft.signature, MailBodyHTML.bananaSignature)
        XCTAssertTrue(draft.from.hasSignature)
        draft.signature = nil
        source.save(draft)
        let changed = await source.changeIdentity(of: draft.id, to: "A@example.com")
        XCTAssertEqual(changed?.from.address, "a@example.com")
        XCTAssertEqual(changed?.signature, MailBodyHTML.bananaSignature)
        let refused = await source.changeIdentity(of: draft.id, to: "someone@else.example")
        XCTAssertNil(refused, "another account's address is not this draft's to change to")
        let unknown = await source.changeIdentity(of: MailDraftID(raw: "missing"), to: "a@example.com")
        XCTAssertNil(unknown)
    }

    func testLiveComposerDraftIsDurableAndListedAfterReopening() async throws {
        let (stores, intent, source, _) = try await actionSource()
        try await prepareDrafts(source, intent)
        var draft = await source.newDraft(.new(account: "a@example.com"))
        let first = try await intent.draftRecord(scope: "test-account", id: draft.id)
        XCTAssertNotNil(first, "newDraft must commit before returning")
        draft.subject = "Kept across relaunch"; draft.editedAt = Date()
        let saved = expectation(description: "Saved draft appears in Drafts")
        var seen = false
        let observation = source.observeList(MailScope(place: .mailbox(.drafts)), limit: 10) { value in
            if !seen, value.rows.first?.subject == "Kept across relaunch" { seen = true; saved.fulfill() }
        }
        source.save(draft)
        await fulfillment(of: [saved], timeout: 5); observation.cancel()
        let reopened = MailLiveSource(stores: stores, access: Access(), api: GmailPageLoaderTests.Provider(count: 0))
        try await reopened.prepareActions(intent: intent); try await prepareDrafts(reopened, intent)
        let recovered = await reopened.draft(draft.id)
        XCTAssertEqual(recovered?.subject, "Kept across relaunch")
        let conversation = await reopened.conversation(draft.conversation)
        XCTAssertEqual(conversation?.draft, draft.id)
    }

    func testFailedEditorSaveCannotSendAnOlderPersistedDraft() async throws {
        let (_, intent, source, _) = try await actionSource()
        try await prepareDrafts(source, intent)
        var draft = await source.newDraft(.new(account: "a@example.com"))
        let originalID = draft.id
        draft.account = "different@plan.example"; draft.subject = "Unsaved edit"
        let refused = expectation(description: "Send refuses after save failure")
        let events = source.observeEvents { event in
            if case .notSaved = event { refused.fulfill() }
            if case .applied = event { XCTFail("An old saved draft must not be queued") }
        }
        source.save(draft)
        _ = source.send(originalID, .init(hold: 0, thenDone: false))
        await fulfillment(of: [refused], timeout: 5); events.cancel()
        let stored = try await intent.draftRecord(scope: "test-account", id: originalID)
        XCTAssertEqual(stored?.state, .editing); XCTAssertNil(stored?.sendAt)
        let retained = await source.draft(originalID)
        XCTAssertEqual(retained?.subject, "Unsaved edit")
    }

    func testCachedLabelDirectoryReachesLivePlacesAndMessageRows() async throws {
        let (stores, _, source, _) = try await actionSource()
        _ = try await MailWriter(stores: stores, sink: nil).transact { db in
            var change = try MailLabelCatalog.replace(MailLabelCatalogTests.systemLabels + [GmailLabel(id: "Label_7", name: "Projects", type: "user")], account: "a@example.com", in: db)
            let wire = GmailMessage(id: "m", threadId: "t", labelIds: ["INBOX", "Label_7"], historyId: 2)
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: nil), structure: nil), account: "a@example.com", myAddresses: ["a@example.com"], in: db))
            return change
        }
        let placesReady = expectation(description: "Cached directory published")
        let rowsReady = expectation(description: "Row label name published")
        var sawPlaces = false, sawRows = false
        let places = source.observePlaces { value in
            if !sawPlaces, value.labels["a@example.com"]?.first?.ref.name == "Projects" {
                sawPlaces = true; placesReady.fulfill()
            }
        }
        let rows = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { value in
            if !sawRows, value.rows.first?.labels.first?.name == "Projects" {
                sawRows = true; rowsReady.fulfill()
            }
        }
        source.checkNow()
        await fulfillment(of: [placesReady, rowsReady], timeout: 5)
        places.cancel(); rows.cancel()
    }

    func testCachedInboxShowsProviderDraftAndKeepsChronologicalOrder() async throws {
        let (stores, _, source, original) = try await actionSource()
        try await arrive(stores, id: "reply-draft", thread: original.id.thread, labels: ["DRAFT"], date: 2000)
        try await arrive(stores, id: "newer", thread: "newer", labels: ["INBOX"], date: 3000)
        try await arrive(stores, id: "newest-unread", thread: "newest-unread", labels: ["INBOX", "UNREAD"], date: 4000)
        try await arrive(stores, id: "older-unread", thread: "older-unread", labels: ["INBOX", "UNREAD"], date: 500)
        let done = expectation(description: "Retained Inbox publishes without a provider fetch")
        let scope = MailScope(place: .mailbox(.inbox))
        let observation = source.observeList(scope, limit: 10) { snapshot in
            XCTAssertEqual(snapshot.rows.map(\.id.thread), ["newest-unread", "newer", original.id.thread, "older-unread"])
            XCTAssertEqual(snapshot.rows.map(\.reason), [nil, nil, .draft(firstLine: ""), nil])
            XCTAssertEqual(snapshot.rows.map(\.isUnread), [true, false, false, true])
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        observation.cancel()
    }

    private func arrive(_ stores: MailStores, id: String, thread: String, labels: [String], date: Int64) async throws {
        let wire = GmailMessage(id: id, threadId: thread, labelIds: labels, historyId: 2, internalDate: date,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Arrival")]))
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: wire.payload), structure: nil),
                                          account: "a@example.com", myAddresses: ["a@example.com"], in: $0)
        }
    }

    func testInboxUnreadFollowsArrivalReadUnreadAndArchive() async throws {
        let (stores, _, source, _) = try await actionSource()
        var latest: MailPlaceCount?
        let places = source.observePlaces { latest = $0.mailboxCounts[.inbox] }
        func settle(_ unread: Int, _ why: String) async {
            for _ in 0..<80 where latest?.unread.value != unread { try? await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(latest?.unread.value, unread, why)
        }
        await settle(0, "a read conversation is not counted")
        XCTAssertEqual(latest?.total.value, 1)

        try await arrive(stores, id: "m2", thread: "t2", labels: ["INBOX", "UNREAD"], date: 2000)
        source.checkNow()
        await settle(1, "a new unread arrival")
        XCTAssertEqual(source.badges.value.unreadInFirstSplit, 1)
        XCTAssertEqual(MailBadgeCounts.mirrored(in: .standard)?.unreadInFirstSplit, 1, "the launch mirror")

        func shown() async throws -> MailTarget {
            let rows = try await MailIndexReader(stores: stores).page(PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50))
            let row = try XCTUnwrap(rows.first { $0.thread == "t2" })
            return .asShown([MailRowMapper.row(row, labels: [], reason: nil, in: MailScope(place: .mailbox(.inbox)))])
        }
        source.apply(.read(true), to: try await shown())
        await settle(0, "marked read")
        source.apply(.read(false), to: try await shown())
        await settle(1, "marked unread")
        source.apply(.done, to: try await shown())
        await settle(0, "archived while unread: out of the Inbox")
        XCTAssertEqual(latest?.total.value, 1)
        places.cancel()
    }

    func testTheLaunchCountReadsTheInboxReadOnly() async throws {
        let stores = try await stores()
        try await arrive(stores, id: "m1", thread: "t1", labels: ["INBOX", "UNREAD"], date: 1000)
        try await arrive(stores, id: "m2", thread: "t2", labels: ["INBOX"], date: 2000)
        let url = stores.directories.indexDatabase
        XCTAssertEqual(MailDirectories.indexDatabase(under: stores.directories.root), url)
        let unread = try await Task.detached {
            let queue = try MailStores.openIndexForCounting(at: url)
            let counts = try queue.read { try MailIndexReader.counts(PageRequest(view: .unified(.inbox), account: nil, filters: [],
                before: nil, limit: 1, allowedAccounts: ["a@example.com"]), in: $0) }
            return counts.unread
        }.value
        XCTAssertEqual(unread, 1)
        let missing = stores.directories.root.appending(path: "nowhere.sqlite")
        let refused = await Task.detached { (try? MailStores.openIndexForCounting(at: missing)) == nil }.value
        XCTAssertTrue(refused, "read only: a missing store is not made")
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path(percentEncoded: false)))
    }

    func testTheLaunchCountOfALargeInboxIsQuick() async throws {
        let budget = CostBudget(self)
        let stores = try await stores()
        _ = try await MailWriter(stores: stores, sink: nil).transact { db in
            var changes = MailStoreChange()
            for n in 0..<2000 {
                let wire = GmailMessage(id: "big-\(n)", threadId: "big-\(n)", labelIds: n % 2 == 0 ? ["INBOX", "UNREAD"] : ["INBOX"],
                    historyId: 1, internalDate: Int64(1000 + n), payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Big \(n)")]))
                changes.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload), structure: nil),
                    account: "a@example.com", myAddresses: ["a@example.com"], in: db))
            }
            return changes
        }
        let url = stores.directories.indexDatabase
        let (unread, ms) = try await Task.detached { () -> (Int, Double) in
            let began = Date()
            let queue = try MailStores.openIndexForCounting(at: url)
            let counts = try queue.read { try MailIndexReader.counts(PageRequest(view: .unified(.inbox), account: nil, filters: [],
                before: nil, limit: 1, allowedAccounts: ["a@example.com"]), in: $0) }
            return (counts.unread, Date().timeIntervalSince(began) * 1000)
        }.value
        print("mail-badge launch count: \(unread) unread of 2000 in \(Int(ms.rounded())) ms (open + count, read only)")
        XCTAssertEqual(unread, 1000)
        budget.expect(ms, below: 500)
        try budget.finish()
    }

    func testInboxCountCapsAtTenThousand() {
        let place = MailInboxCount.place(unread: 12_000, total: MailCount(value: 10_000, isAtLeast: true))
        XCTAssertEqual(place.unread, MailCount(value: 10_000, isAtLeast: true))
        XCTAssertEqual(MailInboxCount.place(unread: 3, total: MailCount(value: 9, isAtLeast: false)).unread,
                       MailCount(value: 3, isAtLeast: false))
    }

    func testActionSetupPublishesInitialRemovalStatusBeforeReturning() async throws {
        let (stores, intent, _, _) = try await actionSource()
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO held_removal(msg_pk,evidence,found_at) SELECT msg_pk,1,1 FROM message")
        }
        let reopened = MailLiveSource(stores: stores, access: Access(), api: GmailPageLoaderTests.Provider(count: 0))
        try await reopened.prepareActions(intent: intent)
        XCTAssertEqual(reopened.status.value.questions.count, 1,
                       "Initial recovery must publish retained review status before the source is handed to the UI")
    }

    func testRemovalNoticeReviewAndKeptStateUseLiveSource() async throws {
        let (stores, _, source, _) = try await actionSource()
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO held_removal(msg_pk,evidence,found_at) SELECT msg_pk,1,1 FROM message")
        }
        try await source.loadRemovalStatus()
        XCTAssertEqual(source.status.value.questions.count, 1)
        let review = try await source.beginRemovalReview(account: "a@example.com")
        let page = try await source.removalReviewPage(review.id, after: nil)
        XCTAssertEqual(page.rows.map(\.subject), ["Action"])
        XCTAssertNil(page.next)
        try await source.applyRemovalAnswer(review.id, choice: .keepHere)
        XCTAssertTrue(source.status.value.questions.isEmpty)
        XCTAssertEqual(source.accounts.first?.keptAfterRemoval, 1)
        let rows = try await MailIndexReader(stores: stores).page(PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50))
        let mapped = MailRowMapper.row(try XCTUnwrap(rows.first), labels: [], reason: nil, in: MailScope(place: .mailbox(.inbox)))
        XCTAssertEqual(mapped.reason, .keptAfterRemoval)
    }

    func testActiveLiveSourceStartsAndStopsMailboxSync() async throws {
        let api = GmailMailboxSyncTests.Provider()
        let (stores, _, source, _) = try await actionSource(deliveryAPI: api)
        source.activate()
        defer { source.setVisible(false) }
        var started = false
        for _ in 0..<200 {
            if try await stores.index.read({ try MailReconcileIndex.state(account: "a@example.com", in: $0) }) != nil {
                started = true; break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(started, "The normal live source must start reconciliation without an opt-in")
        source.setVisible(false)
        try await Task.sleep(for: .milliseconds(50))
        let before = await api.operations
        try await Task.sleep(for: .milliseconds(100))
        let after = await api.operations
        XCTAssertEqual(before, after, "Hiding Mail cancels background sync")
    }

    func testScopeActionAndUndoUseLiveSourceReceipts() async throws {
        let (_, intent, source, row) = try await actionSource()
        let saved = expectation(description: "Scope saved")
        let restored = expectation(description: "Scope undone")
        var original: UInt64 = 0
        let observation = source.observeEvents { event in
            if case .applied(let receipt, let count) = event {
                XCTAssertEqual(count, 1)
                if receipt.sequence == original { saved.fulfill() }
                else { restored.fulfill() }
            }
        }
        let receipt = source.apply(.star(true), to: .scope(MailScope(place: .mailbox(.inbox)), from: row.key))
        original = receipt.sequence
        await fulfillment(of: [saved], timeout: 5)
        let conversation = await source.conversation(row.id)
        XCTAssertEqual(conversation?.appliedThrough, receipt.sequence)
        let pending = try await intent.assertions()
        XCTAssertEqual(pending.first?.assertion.want, true)
        XCTAssertNotNil(source.undo(receipt))
        await fulfillment(of: [restored], timeout: 5)
        let inverse = try await intent.assertions()
        XCTAssertEqual(inverse.first?.assertion.want, false)
        observation.cancel()
    }

    func testMessageActionExcludesLaterReplyWithSameDate() async throws {
        let (stores, intent, source, _) = try await actionSource()
        let wire = GmailMessage(id: "later", threadId: "t", labelIds: ["INBOX"], historyId: 2, internalDate: 1000)
        _ = try await MailWriter(stores: stores, sink: nil).transact {
            try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 2, headers: MessageHeaders(payload: nil), structure: nil), account: "a@example.com", myAddresses: ["a@example.com"], in: $0)
        }
        let saved = expectation(description: "Message action saved")
        let observation = source.observeEvents { if case .applied = $0 { saved.fulfill() } }
        _ = source.apply(.done, to: .message(MailMessageID(account: "a@example.com", message: "m")))
        await fulfillment(of: [saved], timeout: 5)
        let assertions = try await intent.assertions()
        XCTAssertEqual(assertions.map { $0.assertion.messageID }, ["m"])
        XCTAssertEqual(assertions.first?.assertion.labelRef, "INBOX")
        XCTAssertEqual(assertions.first?.assertion.want, false)
        observation.cancel()
    }

    func testLeavingMailDoesNotInterruptDelivery() async throws {
        let api = GmailIntentDeliveryTests.Provider()
        await api.configure(onWrite: { try await Task.sleep(for: .milliseconds(300)) })
        let (_, intent, source, row) = try await actionSource(deliveryAPI: api)
        source.activate()
        defer { source.setVisible(false) }
        _ = source.apply(.star(true), to: .asShown([row]))
        var started = false
        for _ in 0..<400 {
            if await api.writes == 1 { started = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(started)
        source.setVisible(false)
        source.setVisible(true)
        source.setVisible(false)
        var confirmed = false
        for _ in 0..<400 {
            let pending = try await intent.assertions()
            if pending.isEmpty { confirmed = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(confirmed)
        let writes = await api.writes
        XCTAssertEqual(writes, 1, "The write in flight finishes; nothing is sent twice")
    }

    func testDeliveryRefusalIsVisibleAndRetryConfirmsProviderState() async throws {
        let api = GmailIntentDeliveryTests.Provider()
        await api.configure(error: .domainPolicy, applies: false)
        let (stores, intent, source, row) = try await actionSource(deliveryAPI: api)
        source.activate()
        defer { source.setVisible(false) }
        let refused = expectation(description: "Refusal published")
        let observation = source.observeEvents { event in
            if case .refused(_, .notAllowedByAdmin) = event { refused.fulfill() }
        }
        let receipt = source.apply(.star(true), to: .asShown([row]))
        await fulfillment(of: [refused], timeout: 5)
        var failures: [MailRefusedChange] = []
        for _ in 0..<200 {
            failures = source.status.value.refused
            if !failures.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(failures.first?.receipt.sequence, receipt.sequence)
        let reader = MailIndexReader(stores: stores)
        let request = PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 50)
        let refusedRows = try await reader.page(request)
        XCTAssertEqual(refusedRows.first?.flags.contains(.starred), false)
        await api.configure()
        source.retry(receipt)
        var confirmed = false
        for _ in 0..<400 {
            let pending = try await intent.assertions()
            let rows = try await reader.page(request)
            if pending.isEmpty && rows.first?.flags.contains(.starred) == true && rows.first?.pending == 0 {
                confirmed = true; break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(confirmed, "Retry must clear intent only after provider state reaches the index")
        let writes = await api.writes
        XCTAssertEqual(writes, 2)
        observation.cancel()
    }

    func testLiveActionPublishesDurableReceiptAndAcknowledgedSnapshot() async throws {
        let (_, intent, source, row) = try await actionSource()
        let applied = expectation(description: "Durable receipt")
        let visible = expectation(description: "Acknowledged starred snapshot")
        var sawVisible = false
        let events = source.observeEvents { event in
            if case .applied(let receipt, let count) = event {
                XCTAssertEqual(receipt.sequence, 1); XCTAssertEqual(count, 1); applied.fulfill()
            }
            if case .notSaved = event { XCTFail("Action was not saved") }
        }
        let list = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { snapshot in
            if snapshot.appliedThrough == 1, snapshot.rows.first?.isStarred == true, !sawVisible {
                sawVisible = true; visible.fulfill()
            }
        }
        let receipt = source.apply(.star(true), to: .asShown([row]))
        XCTAssertEqual(receipt, MailReceipt(sequence: 1, count: 1))
        await fulfillment(of: [applied, visible], timeout: 5)
        let pending = try await intent.assertions()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.seq, Int64(receipt.sequence))
        events.cancel(); list.cancel()
    }

    func testLiveProjectionFailureKeepsSavedIntentUntilExplicitRepair() async throws {
        let (stores, intent, source, row) = try await actionSource()
        try await stores.index.write { try $0.execute(sql: "CREATE TRIGGER fail_overlay BEFORE INSERT ON overlay BEGIN SELECT RAISE(ABORT,'injected failure'); END") }
        let applied = expectation(description: "Saved despite projection failure")
        let repaired = expectation(description: "Repaired acknowledged snapshot")
        var sawRepaired = false
        let events = source.observeEvents { event in
            if case .applied = event { applied.fulfill() }
            if case .notSaved = event { XCTFail("Durable intent must not be reported as lost") }
        }
        let list = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { snapshot in
            if snapshot.appliedThrough == 1 {
                XCTAssertEqual(snapshot.rows.first?.isStarred, true)
                if !sawRepaired { sawRepaired = true; repaired.fulfill() }
            }
        }
        _ = source.apply(.star(true), to: .asShown([row]))
        await fulfillment(of: [applied], timeout: 5)
        let pending = try await intent.assertions()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(source.status.value.store, .unavailable(.unavailable))
        try await stores.index.write { try $0.execute(sql: "DROP TRIGGER fail_overlay") }
        source.checkNow()
        await fulfillment(of: [repaired], timeout: 5)
        XCTAssertEqual(source.status.value.store, .ready)
        events.cancel(); list.cancel()
    }
    func testMailNotificationWaitsForPersistedActionAndRejectsMissingMessages() async throws {
        let (stores, _, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let missing = await source.applyFromNotification(.done, to: .message(.init(account: row.id.account, message: "absent")))
        XCTAssertFalse(missing)
        let target = MailTarget.message(.init(account: row.id.account, message: "m"))
        let injection = try await Task.detached { try DatabaseQueue(path: stores.directories.intentDatabase.path) }.value
        try await injection.write {
            try $0.execute(sql: "CREATE TRIGGER fail_push BEFORE INSERT ON label_intent BEGIN SELECT RAISE(ABORT,'injected failure'); END")
        }
        let failed = await source.applyFromNotification(.done, to: target)
        XCTAssertFalse(failed)
        try await injection.write { try $0.execute(sql: "DROP TRIGGER fail_push") }
        let saved = await source.applyFromNotification(.done, to: target)
        XCTAssertTrue(saved)
    }

    func testMailNotificationConversationsTargetResolvesIndexedReadingWithoutLoadedRows() async throws {
        let (stores, _, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider())
        let missing = await source.applyFromNotification(.done, to: .conversations([MailConversationID(account: row.id.account, thread: "absent")]))
        XCTAssertFalse(missing)
        let saved = await source.applyFromNotification(.done, to: .conversations([row.id]))
        XCTAssertTrue(saved)
        let inbox = try await MailIndexReader(stores: stores).page(PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 20))
        XCTAssertFalse(inbox.contains { $0.thread == row.id.thread })
    }

    func testLiveIntentFailurePublishesFailureAndUnchangedAcknowledgedRows() async throws {
        let (stores, intent, source, row) = try await actionSource()
        let injection = try await Task.detached { try DatabaseQueue(path: stores.directories.intentDatabase.path) }.value
        try await injection.write { try $0.execute(sql: "CREATE TRIGGER fail_intent BEFORE INSERT ON label_intent BEGIN SELECT RAISE(ABORT,'injected failure'); END") }
        let failed = expectation(description: "Unsaved receipt")
        let unchanged = expectation(description: "Unchanged acknowledged rows")
        var sawUnchanged = false
        let events = source.observeEvents { event in
            if case .notSaved(let receipt, _) = event {
                XCTAssertEqual(receipt.sequence, 1); failed.fulfill()
            }
            if case .applied = event { XCTFail("An unsaved action cannot be acknowledged as applied") }
        }
        let list = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { snapshot in
            if snapshot.appliedThrough == 1 {
                XCTAssertEqual(snapshot.rows.first?.isStarred, false)
                if !sawUnchanged { sawUnchanged = true; unchanged.fulfill() }
            }
        }
        _ = source.apply(.star(true), to: .asShown([row]))
        await fulfillment(of: [failed, unchanged], timeout: 5)
        let pending = try await intent.assertions()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(source.status.value.store, .cannotSave(.unavailable))
        events.cancel(); list.cancel()
    }
    func testUndoBeforeOriginalSaveFinishesPersistsInverseAndHasNoRedo() async throws {
        let (stores, intent, source, row) = try await actionSource()
        let restored = expectation(description: "Inverse acknowledged")
        var seen = false
        let list = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { snapshot in
            if snapshot.appliedThrough == 2, !seen {
                XCTAssertEqual(snapshot.rows.first?.isStarred, false)
                seen = true; restored.fulfill()
            }
        }
        let original = source.apply(.star(true), to: .asShown([row]))
        let inverse = source.undo(original)
        XCTAssertEqual(inverse.sequence, 2)
        XCTAssertEqual(source.undo(original).count, 0, "Duplicate Undo cannot create another inverse")
        await fulfillment(of: [restored], timeout: 5)
        let pending = try await intent.assertions()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.seq, 2)
        XCTAssertEqual(pending.first?.assertion.want, false)
        let reopened = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        let durable = try await reopened.assertions()
        XCTAssertEqual(durable, pending)
        XCTAssertEqual(source.undo(original).count, 0)
        XCTAssertEqual(source.undo(inverse).count, 0, "Undo is not redoable")
        list.cancel()
    }

    func testFailedUndoPreservesInverseForAnotherAttempt() async throws {
        let (stores, intent, source, row) = try await actionSource()
        let applied = expectation(description: "Original saved")
        let failed = expectation(description: "Inverse was not saved")
        let retried = expectation(description: "Inverse retry saved")
        let events = source.observeEvents { event in
            switch event {
            case .applied(let receipt, _) where receipt.sequence == 1: applied.fulfill()
            case .notSaved(let receipt, _) where receipt.sequence == 2: failed.fulfill()
            case .applied(let receipt, _) where receipt.sequence == 3: retried.fulfill()
            default: break
            }
        }
        let original = source.apply(.star(true), to: .asShown([row]))
        await fulfillment(of: [applied], timeout: 5)
        let injection = try await Task.detached { try DatabaseQueue(path: stores.directories.intentDatabase.path) }.value
        try await injection.write { try $0.execute(sql: "CREATE TRIGGER fail_inverse BEFORE INSERT ON label_intent WHEN new.seq=2 BEGIN SELECT RAISE(ABORT,'injected failure'); END") }
        XCTAssertEqual(source.undo(original).sequence, 2)
        await fulfillment(of: [failed], timeout: 5)
        let stillOriginal = try await intent.assertions()
        XCTAssertEqual(stillOriginal.first?.seq, 1)
        XCTAssertEqual(stillOriginal.first?.assertion.want, true)
        try await injection.write { try $0.execute(sql: "DROP TRIGGER fail_inverse") }
        XCTAssertEqual(source.undo(original).sequence, 3)
        await fulfillment(of: [retried], timeout: 5)
        let reversed = try await intent.assertions()
        XCTAssertEqual(reversed.first?.seq, 3)
        XCTAssertEqual(reversed.first?.assertion.want, false)
        events.cancel()
    }
    func testEligibilityRecoveryWhileVisibleImportsMailWithoutReentering() async throws {
        let stores = try await stores(), access = Access(), api = GmailPageLoaderTests.Provider(count: 3)
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let arrived = expectation(description: "A recovered policy resumes the mounted Mail screen")
        var delivered = false
        let observation = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 50) { snapshot in
            if snapshot.rows.count == 3, !delivered { delivered = true; arrived.fulfill() }
        }
        defer { observation.cancel(); source.setVisible(false) }
        source.activate()
        XCTAssertEqual(source.accounts.first?.state, .notConnected)
        access.grant = .granted
        source.accessChanged()
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(source.accounts.first?.state, .connected)
        XCTAssertEqual(source.cachedFirstPage(MailScope(place: .mailbox(.inbox)))?.rows.count, 3)
        access.grant = .none
        source.accessChanged()
        XCTAssertEqual(source.accounts.first?.state, .notConnected)
        let requests = await api.requested
        source.setVisible(false)
        access.grant = .granted
        source.accessChanged()
        XCTAssertEqual(source.accounts.first?.state, .connected)
        let after = await api.requested
        XCTAssertEqual(after, requests, "A policy notification must not activate a hidden source")
    }

    func testConsentDrivesControlledProviderToObservedList() async throws {
        let stores = try await stores(), access = Access(), api = GmailPageLoaderTests.Provider(count: 3)
        let source = MailLiveSource(stores: stores, access: access, api: api)
        XCTAssertEqual(source.accounts.first?.state, .notConnected)
        let scope = MailScope(place: .mailbox(.inbox))
        let arrived = expectation(description: "Imported rows reached source observer")
        var delivered = false
        let observation = source.observeList(scope, limit: 50) { snapshot in
            if snapshot.rows.count == 3 && !delivered {
                delivered = true
                XCTAssertEqual(snapshot.rows.first?.subject, "Subject 2")
                arrived.fulfill()
            }
        }
        source.activate()
        let permission = await source.requestPermission(account: "a@example.com")
        XCTAssertEqual(permission, .granted)
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(source.cachedFirstPage(scope)?.rows.count, 3)
        XCTAssertEqual(source.accounts.first?.state, .connected)
        observation.cancel(); source.setVisible(false)
    }
    func testConversationObserverReceivesImportAndPreparedBody() async throws {
        let stores = try await stores(), access = Access(), api = GmailPageLoaderTests.Provider(count: 1)
        access.grant = .granted
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let id = MailConversationID(account: "a@example.com", thread: "t0")
        let messageID = MailMessageID(account: id.account, message: "m0")
        let headers = expectation(description: "Observed imported conversation")
        let ready = expectation(description: "Observed prepared body state")
        var sawHeaders = false, sawReady = false
        let observation = source.observeConversation(id) { value in
            if value?.messages.first?.body == .notOnDevice && !sawHeaders {
                sawHeaders = true; headers.fulfill()
            }
            if value?.messages.first?.body == .text && !sawReady {
                sawReady = true; ready.fulfill()
            }
        }
        source.activate()
        await fulfillment(of: [headers], timeout: 5)
        let missing = await source.body(messageID)
        XCTAssertEqual(missing, .notOnDevice)
        let wire = GmailMessage(id: "m0", threadId: "t0", internalDate: 1000,
            payload: GmailPart(partId: "0", mimeType: "text/plain", headers: [], body: GmailPartBody(data: "SGVsbG8")))
        let blobs = MailBlobStore(stores: stores)
        try await blobs.put(wire, account: id.account, extraction: MIMEStructure.extract(wire.payload!), ftsRowID: 1, at: 1000)
        _ = try await blobs.prepare(account: id.account, messageID: messageID.message, at: 1001)
        source.checkNow()
        await fulfillment(of: [ready], timeout: 5)
        let body = await source.body(messageID)
        guard case .text(let text, _, _) = body else { return XCTFail("Prepared body missing") }
        XCTAssertEqual(text.blocks.first?.runs.first?.text, "Hello")
        observation.cancel(); source.setVisible(false)
    }

    func testCalendarCopiesVerifyAfterTheBodyIsAvailable() async throws {
        let stores = try await stores(), access = Access(), api = GmailConversationLoaderTests.Provider()
        await api.calendarCopies()
        await api.holdCalendarAttachments()
        access.grant = .granted
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let id = MailConversationID(account: "a@example.com", thread: "t1")
        let readable = expectation(description: "Body is usable before optional attachment verification")
        let verified = expectation(description: "Identical calendar copies become one chip")
        var sawBody = false, sawVerified = false
        let observation = source.observeConversation(id) { value in
            guard let message = value?.messages.first, message.body == .text else { return }
            if !sawBody, message.attachments.count == 2 { sawBody = true; readable.fulfill() }
            if !sawVerified, message.attachments.count == 1 { sawVerified = true; verified.fulfill() }
        }
        source.activate()
        await fulfillment(of: [readable], timeout: 5)
        await api.releaseCalendarAttachments()
        await fulfillment(of: [verified], timeout: 5)
        observation.cancel(); source.setVisible(false)
        let reads = await api.attachments
        XCTAssertEqual(reads, ["calendar-a", "calendar-b"])
    }

    func testReturningToMailResumesObservedConversationDownload() async throws {
        let stores = try await stores(), access = Access(), api = GmailConversationLoaderTests.Provider()
        access.grant = .granted
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let id = MailConversationID(account: "a@example.com", thread: "t1")
        let ready = expectation(description: "Resumed conversation downloads and prepares body")
        var delivered = false
        let observation = source.observeConversation(id) { value in
            if value?.messages.first?.body == .text && !delivered {
                delivered = true; ready.fulfill()
            }
        }
        source.setVisible(false)
        source.activate()
        await fulfillment(of: [ready], timeout: 5)
        let body = await source.body(MailMessageID(account: id.account, message: "m1"))
        guard case .text(let text, _, _) = body else {
            observation.cancel(); source.setVisible(false)
            return XCTFail("Returning reader never received its downloaded body")
        }
        XCTAssertEqual(text.blocks.first?.runs.first?.text, "Hello")
        observation.cancel(); source.setVisible(false)
    }

    func testLabelAccountWinsOverOuterAccountFilter() async throws {
        let stores = try await stores(), access = Access(), api = GmailPageLoaderTests.Provider(count: 1)
        access.grant = .granted
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let arrived = expectation(description: "Label scoped row arrived")
        var delivered = false
        let observation = source.observeList(MailScope(place: .label(account: "a@example.com", id: "INBOX"), account: "b@example.com"), limit: 50) { snapshot in
            if snapshot.rows.count == 1 && !delivered { delivered = true; arrived.fulfill() }
        }
        source.activate()
        await fulfillment(of: [arrived], timeout: 5)
        observation.cancel(); source.setVisible(false)
    }
    func testDiskHistoryWindowsReachBeyondCapForInboxAndSearch() async throws {
        let stores = try await stores()
        let owner = "a@example.com"
        let count = MailTuning.listCap + 7
        _ = try await MailWriter(stores: stores, sink: nil).transact { db in
            var change = MailStoreChange()
            for index in 0..<count {
                let wire = GmailMessage(id: "m\(index)", threadId: "t\(index)", labelIds: ["INBOX"],
                    historyId: 1, internalDate: Int64(1000 + index),
                    payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "History \(index)")]))
                change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1,
                    headers: MessageHeaders(payload: wire.payload), structure: nil),
                    account: owner, myAddresses: [owner], in: db))
            }
            return change
        }
        let source = MailLiveSource(stores: stores, access: Access(), api: GmailPageLoaderTests.Provider(count: 0))
        func snapshot(_ scope: MailScope, limit: Int) async throws -> MailListSnapshot {
            let done = expectation(description: "Disk history window")
            var result: MailListSnapshot?
            let observation = source.observeList(scope, limit: limit) { value in
                guard result == nil else { return }
                result = value; done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5)
            observation.cancel()
            return try XCTUnwrap(result)
        }
        for place in [MailPlace.mailbox(.inbox), .search("History")] {
            var scope = MailScope(place: place, account: owner)
            let first = try await snapshot(scope, limit: MailTuning.listCap)
            XCTAssertEqual(first.rows.count, MailTuning.listCap)
            XCTAssertTrue(first.hasMore)
            scope.before = try XCTUnwrap(first.rows.last).key
            let next = try await snapshot(scope, limit: 100)
            XCTAssertEqual(next.rows.count, 7)
            XCTAssertFalse(next.hasMore)
            XCTAssertEqual(Set((first.rows + next.rows).map(\.id)).count, count)
            scope.before = try XCTUnwrap(next.rows.last).key
            let empty = try await snapshot(scope, limit: 100)
            XCTAssertTrue(empty.rows.isEmpty)
            XCTAssertFalse(empty.hasMore, "Whole-mailbox totals must not create endless older pages")
        }
    }

    func testUnlinkedCachedAccountsCannotFillUnifiedInboxOrSearchPages() async throws {
        let stores = try await stores(), access = Access()
        try await stores.index.write { db in
            for index in 0..<30 {
                let owner = index == 0 ? "a@example.com" : "old@plan.example"
                let wire = GmailMessage(id: "scope-\(index)", threadId: "scope-\(index)", labelIds: ["INBOX"],
                    historyId: 1, internalDate: Int64(1000 + index),
                    payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Needle \(index)")]))
                _ = try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1,
                    headers: MessageHeaders(payload: wire.payload), structure: nil), account: owner, myAddresses: [owner], in: db)
            }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))
        for place in [MailPlace.mailbox(.inbox), .search("Needle")] {
            let done = expectation(description: "Only linked account reaches unified page")
            let observation = source.observeList(MailScope(place: place), limit: 1) { value in
                XCTAssertEqual(value.rows.map { $0.id.account }, ["a@example.com"])
                XCTAssertEqual(value.total.value, 1)
                if place == .mailbox(.inbox) { XCTAssertFalse(value.hasMore) }
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5); observation.cancel()
        }
        let retained = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message") }
        XCTAssertEqual(retained, 30, "Account scoping must not delete retained mail")
        access.connectedAccountIDs = []
        let scope = MailScope(place: .mailbox(.inbox))
        XCTAssertNil(source.cachedFirstPage(scope), "A cached page from the old identity cannot flash on screen")
        source.checkNow()
        let empty = expectation(description: "Explicit empty account set is empty")
        let observation = source.observeList(scope, limit: 1) { value in
            XCTAssertTrue(value.rows.isEmpty); XCTAssertEqual(value.total.value, 0); empty.fulfill()
        }
        await fulfillment(of: [empty], timeout: 5); observation.cancel(); source.setVisible(false)
    }

    func testEmptyLocalSearchDoesNotPretendInboxIsSearchResults() async throws {
        let source = MailLiveSource(stores: try await stores(), access: Access(), api: GmailPageLoaderTests.Provider(count: 1))
        let arrived = expectation(description: "Local search result")
        let observation = source.observeList(MailScope(place: .search("needle")), limit: 50) { snapshot in
            XCTAssertNil(snapshot.remote)
            XCTAssertTrue(snapshot.rows.isEmpty)
            arrived.fulfill()
        }
        await fulfillment(of: [arrived], timeout: 5)
        observation.cancel()
    }

    func testAssistantListMailSentDraftsStarredAndKeysetPagination() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        var messages: [GmailMessage] = []
        for idx in 1...4 {
            messages.append(GmailMessage(
                id: "sent-\(idx)",
                threadId: "sent-thread-\(idx)",
                labelIds: ["SENT"],
                snippet: "Sent body \(idx)",
                historyId: UInt64(idx),
                internalDate: Int64(10_000 + idx * 1_000),
                payload: GmailPart(headers: [
                    GmailHeader(name: "Subject", value: "Sent subject \(idx)"),
                    GmailHeader(name: "From", value: owner),
                    GmailHeader(name: "To", value: "Sam <sam@plan.example>"),
                ])
            ))
        }
        messages.append(GmailMessage(
            id: "draft-1",
            threadId: "draft-thread-1",
            labelIds: ["DRAFT"],
            snippet: "Draft working notes",
            historyId: 10,
            internalDate: 20_000,
            payload: GmailPart(headers: [
                GmailHeader(name: "Subject", value: "Draft agenda"),
                GmailHeader(name: "From", value: owner),
                GmailHeader(name: "To", value: "Noor <noor@plan.example>"),
            ])
        ))
        messages.append(GmailMessage(
            id: "star-1",
            threadId: "star-thread-1",
            labelIds: ["INBOX", "STARRED"],
            snippet: "Starred update",
            historyId: 11,
            internalDate: 25_000,
            payload: GmailPart(headers: [
                GmailHeader(name: "Subject", value: "Starred flight"),
                GmailHeader(name: "From", value: "Noor <noor@plan.example>"),
            ])
        ))
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            for wire in messages {
                change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1,
                    headers: MessageHeaders(payload: wire.payload), structure: nil),
                    account: owner, myAddresses: [owner], in: db))
            }
            return change
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let page1Req = try AssistantMailQuery.ListRequest.parseInbox(["mailbox": "sent", "limit": 2])
        let page1 = try await source.assistantListMail(page1Req)
        XCTAssertEqual(page1.mailbox, "sent")
        XCTAssertEqual(page1.threads.map(\.subject), ["Sent subject 4", "Sent subject 3"])
        XCTAssertTrue(page1.hasMore)
        let cursor1 = try XCTUnwrap(page1.nextCursor)

        let page2Req = try AssistantMailQuery.ListRequest.parseInbox(["mailbox": "sent", "limit": 2, "cursor": cursor1])
        let page2 = try await source.assistantListMail(page2Req)
        XCTAssertEqual(page2.threads.map(\.subject), ["Sent subject 2", "Sent subject 1"])
        XCTAssertFalse(page2.hasMore)
        XCTAssertNil(page2.nextCursor)

        let drafts = try await source.assistantListMail(try AssistantMailQuery.ListRequest.parseInbox(["mailbox": "drafts"]))
        XCTAssertEqual(drafts.mailbox, "drafts")
        XCTAssertEqual(drafts.threads.map(\.subject), ["Draft agenda"])

        let starred = try await source.assistantListMail(try AssistantMailQuery.ListRequest.parseInbox(["mailbox": "starred"]))
        XCTAssertEqual(starred.threads.map(\.subject), ["Starred flight"])
    }

    func testAssistantSearchMailWithAttachmentLabelAndPagination() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let attPayload = GmailPart(mimeType: "multipart/mixed", headers: [
            GmailHeader(name: "Subject", value: "Kyoto Trip"),
            GmailHeader(name: "From", value: "Noor <noor@plan.example>"),
        ], parts: [
            GmailPart(partId: "0", mimeType: "text/plain", body: GmailPartBody(data: "VHJpcCBpdGluZXJhcnk=")),
            GmailPart(partId: "1", mimeType: "application/pdf", filename: "itinerary.pdf", body: GmailPartBody(attachmentId: "att-1", size: 1024)),
        ])
        let attachmentStructure = MIMEStructure.extract(attPayload).structure
        let msgWithAttachmentAndLabel = GmailMessage(
            id: "tr-1", threadId: "tr-1", labelIds: ["INBOX", "Travel"],
            snippet: "Trip itinerary", historyId: 1, internalDate: 30_000,
            payload: attPayload
        )
        let msgPlain = GmailMessage(
            id: "pl-1", threadId: "pl-1", labelIds: ["INBOX"],
            snippet: "Just a text note", historyId: 2, internalDate: 20_000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Lunch"), GmailHeader(name: "From", value: "Sam <sam@plan.example>")])
        )
        let sentMsg = GmailMessage(
            id: "s-1", threadId: "s-1", labelIds: ["SENT"],
            snippet: "Sent contract notes", historyId: 3, internalDate: 10_000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Contract"), GmailHeader(name: "From", value: owner), GmailHeader(name: "To", value: "Noor <noor@plan.example>")])
        )
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: msgWithAttachmentAndLabel, floor: 1,
                headers: MessageHeaders(payload: msgWithAttachmentAndLabel.payload), structure: attachmentStructure),
                account: owner, myAddresses: [owner], in: db))
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: msgPlain, floor: 1,
                headers: MessageHeaders(payload: msgPlain.payload), structure: nil),
                account: owner, myAddresses: [owner], in: db))
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: sentMsg, floor: 1,
                headers: MessageHeaders(payload: sentMsg.payload), structure: nil),
                account: owner, myAddresses: [owner], in: db))
            return change
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let attOnly = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch(["hasAttachment": true]))
        XCTAssertEqual(attOnly.rows.map(\.subject), ["Kyoto Trip"])

        let labelOnly = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch(["label": "Travel"]))
        XCTAssertEqual(labelOnly.rows.map(\.subject), ["Kyoto Trip"])

        let sentOnly = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch(["mailbox": "sent"]))
        XCTAssertEqual(sentOnly.rows.map(\.subject), ["Contract"])

        let paged1 = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch(["mailbox": "all", "limit": 2]))
        XCTAssertEqual(paged1.rows.map(\.subject), ["Kyoto Trip", "Lunch"])
        XCTAssertTrue(paged1.hasMore)
        let paged2 = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "mailbox": "all", "limit": 2, "cursor": try XCTUnwrap(paged1.nextCursor),
        ]))
        XCTAssertEqual(paged2.rows.map(\.subject), ["Contract"])
        XCTAssertFalse(paged2.hasMore)

        let disjunctive = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Kyoto OR Contract",
            "includeRemote": false,
        ]))
        XCTAssertEqual(Set(disjunctive.rows.map(\.subject)), Set(["Kyoto Trip", "Contract"]))

        let disjunctiveMulti = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse([
            "query": "Kyoto Trip OR Lunch",
            "maxThreads": 4,
            "includeRemote": false,
        ]))
        XCTAssertEqual(Set(disjunctiveMulti.matches), Set(["Kyoto Trip", "Lunch"]))
    }

    private func indexBody(_ body: String, message: String, account: String, stores: MailStores) async throws {
        let (pk, date) = try await stores.index.write { db -> (Int64, Int64) in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: """
                SELECT m.msg_pk,m.internal_date FROM message m JOIN account a ON a.account_pk=m.account_pk
                WHERE a.email=? AND m.gmail_id=?
                """, arguments: [account, message]))
            try db.execute(sql: "UPDATE message SET fts_state=2 WHERE msg_pk=?", arguments: [row[0] as Int64])
            return (row[0], row[1])
        }
        let rowID = MailBodySearchSchema.rowID(date: date, message: pk)
        try await stores.searchWriter.write { db in
            try db.execute(sql: "INSERT INTO msg_fts(rowid,body) VALUES(?,?)", arguments: [rowID, body])
            try db.execute(sql: "INSERT INTO body_doc(rowid,msg_pk) VALUES(?,?)", arguments: [rowID, pk])
        }
    }

    func testAssistantSearchFindsAnOrganizationNamedOnlyInAMessageBody() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let other = "other@plan.example"
        func wire(_ id: String, subject: String, from: String, labels: [String], date: Int64) -> GmailMessage {
            GmailMessage(id: id, threadId: id + "-thread", labelIds: labels, snippet: "See you then", historyId: 1, internalDate: date,
                         payload: GmailPart(headers: [GmailHeader(name: "Subject", value: subject), GmailHeader(name: "From", value: from)]))
        }
        let messages: [(GmailMessage, String, String?)] = [
            (wire("signature", subject: "Thursday", from: "Noor Haddad <noor@plan.example>", labels: ["INBOX"], date: 40_000), owner,
             "Works for me.\nNoor Haddad\nOrganizer, Lantern Builders"),
            (wire("titled", subject: "Lantern Builders meetup", from: "Sam <sam@plan.example>", labels: ["INBOX"], date: 20_000), owner, nil),
            (wire("mentioned", subject: "Dinner", from: "Sam <sam@plan.example>", labels: ["INBOX"], date: 30_000), owner,
             "Noor from Lantern Builders is coming too."),
            (wire("unrelated", subject: "Groceries", from: "Noor Haddad <noor@plan.example>", labels: ["INBOX"], date: 50_000), owner,
             "Bread and lanterns for the porch."),
            (wire("elsewhere", subject: "Thursday", from: "Noor Haddad <noor@plan.example>", labels: ["INBOX"], date: 60_000), other,
             "Organizer, Lantern Builders"),
        ]
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            for (message, account, _) in messages {
                change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: message, floor: 1,
                    headers: MessageHeaders(payload: message.payload), structure: nil),
                    account: account, myAddresses: [account], in: db))
            }
            return change
        }
        for (message, account, body) in messages {
            if let body { try await indexBody(body, message: try XCTUnwrap(message.id), account: account, stores: stores) }
        }
        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let found = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Lantern Builders", "includeRemote": false]))
        XCTAssertEqual(found.rows.map(\.thread), ["titled-thread", "signature-thread", "mentioned-thread"],
                       "A subject match ranks first; body matches follow newest first.")
        XCTAssertFalse(found.rows.contains { $0.account == other })

        let fromNoor = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Lantern Builders", "sender": "Noor", "includeRemote": false]))
        XCTAssertEqual(fromNoor.rows.map(\.thread), ["signature-thread"])

        let sentOnly = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Lantern Builders", "mailbox": "sent", "includeRemote": false]))
        XCTAssertTrue(sentOnly.rows.isEmpty)

        let paged = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Lantern Builders", "limit": 1, "includeRemote": false]))
        XCTAssertEqual(paged.rows.map(\.thread), ["signature-thread"])
        let rest = try await source.assistantSearchMail(try AssistantMailQuery.ListRequest.parseSearch([
            "query": "Lantern Builders", "limit": 5, "cursor": try XCTUnwrap(paged.nextCursor), "includeRemote": false]))
        XCTAssertEqual(rest.rows.map(\.thread), ["mentioned-thread", "titled-thread"])

        let thread = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse([
            "query": "Lantern Builders", "sender": "Noor", "includeRemote": false]))
        XCTAssertEqual(thread.matches, ["Thursday"])
        XCTAssertNil(thread.searchedRemote)
    }

    func testAssistantBodyAndListQueriesUseTheirIndexes() async throws {
        let stores = try await stores()
        let accounts: Set<String> = ["a@example.com", "b@example.com"]
        let viewKey = try MailIndexReader.viewKey(.allMail(account: nil))
        let bodyPlan = try await stores.searchReader.read { db in
            let statement = MailLocalSearch.threadsStatement(matching: "\"lantern\"*", senderMatch: "sender : (\"noor\"*)",
                                                             viewKey: viewKey, accounts: accounts, interval: nil)
            return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
                .map { $0["detail"] as String }.joined(separator: "\n")
        }
        XCTAssertTrue(bodyPlan.contains("SCAN f VIRTUAL TABLE INDEX"), bodyPlan)
        XCTAssertTrue(bodyPlan.contains("SEARCH m USING INTEGER PRIMARY KEY"), bodyPlan)
        XCTAssertTrue(bodyPlan.contains("view_thread_by_thread"), bodyPlan)
        XCTAssertFalse(bodyPlan.contains("TEMP B-TREE"), bodyPlan)
        let request = try AssistantMailQuery.ListRequest.parseSearch(["query": "lantern"])
        let plans = try await stores.index.read { db in
            try [[], [Int64(3), 5, 8]].map { body -> String in
                let statement = MailLiveSource.assistantListStatement(request, viewPK: 1, accounts: accounts,
                                                                      headerMatch: "\"lantern\"*", bodyThreads: body, dateInterval: nil)
                return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
        for plan in plans {
            XCTAssertTrue(plan.contains("SEARCH v USING PRIMARY KEY (view_pk=? AND sort_key>?)"), plan)
            XCTAssertTrue(plan.contains("SEARCH t USING INTEGER PRIMARY KEY"), plan)
            XCTAssertFalse(plan.contains("TEMP B-TREE FOR ORDER BY"), plan)
        }
    }

    func testAssistantThreadEvidenceSelectionKeyComparePaginationDraftsAndAttachments() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)

        var wires: [GmailMessage] = []
        for idx in 1...5 {
            wires.append(GmailMessage(
                id: "long-\(idx)",
                threadId: "long-thread",
                labelIds: ["INBOX"],
                snippet: "Turn \(idx) details (code L\(idx))",
                historyId: UInt64(idx),
                internalDate: Int64(10_000 + idx * 1_000),
                payload: GmailPart(headers: [
                    GmailHeader(name: "Subject", value: "Annual Review"),
                    GmailHeader(name: "From", value: "Noor <noor@plan.example>"),
                ])
            ))
        }
        wires.append(GmailMessage(
            id: "long-draft",
            threadId: "long-thread",
            labelIds: ["INBOX", "DRAFT"],
            snippet: "Draft response: tentative Thursday",
            historyId: 6,
            internalDate: 20_000,
            payload: GmailPart(headers: [
                GmailHeader(name: "Subject", value: "Annual Review"),
                GmailHeader(name: "From", value: owner),
            ])
        ))
        wires.append(GmailMessage(
            id: "q-1", threadId: "q-thread-1", labelIds: ["INBOX"],
            snippet: "Vendor A quote: $1,200", historyId: 7, internalDate: 30_000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Roof Quote A"), GmailHeader(name: "From", value: "Vendor A <a@vendor.example>")])
        ))
        wires.append(GmailMessage(
            id: "q-2", threadId: "q-thread-2", labelIds: ["INBOX"],
            snippet: "Vendor B quote: $950", historyId: 8, internalDate: 40_000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Roof Quote B"), GmailHeader(name: "From", value: "Vendor B <b@vendor.example>")])
        ))
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            for wire in wires {
                change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: wire, floor: 1,
                    headers: MessageHeaders(payload: wire.payload), structure: nil),
                    account: owner, myAddresses: [owner], in: db))
            }
            return change
        }
        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'long-1', 'part-1', 'notes.md', 'text/markdown', 1, 'x/y/z/notes.md', 40)
                """, arguments: [owner])
        }

        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let page1 = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse(["query": "Annual Review", "limit": 2]))
        XCTAssertEqual(page1.messages.count, 2)
        XCTAssertFalse(page1.messages.contains { $0.isDraft })
        XCTAssertTrue(page1.hasMoreMessages)
        XCTAssertEqual(page1.nextCursor, "m:2")
        XCTAssertEqual(page1.attachments.map(\.filename), ["notes.md"])
        let longKey = try XCTUnwrap(page1.choices.first?.key)

        let page2 = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse([
            "selectionKey": longKey, "limit": 2, "cursor": try XCTUnwrap(page1.nextCursor),
        ]))
        XCTAssertEqual(page2.messages.map(\.text), ["Turn 3 details (code L3)", "Turn 2 details (code L2)"])
        XCTAssertTrue(page2.hasMoreMessages)
        XCTAssertEqual(page2.nextCursor, "m:4")

        let withDraft = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse([
            "selectionKey": longKey, "includeDrafts": true, "limit": 2,
        ]))
        XCTAssertTrue(withDraft.messages.contains { $0.isDraft && $0.text.contains("Draft response") })

        let compared = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse([
            "query": "Roof Quote", "maxThreads": 2,
        ]))
        XCTAssertEqual(compared.threads?.count, 2)
        XCTAssertEqual(compared.threads?.map(\.subject), ["Roof Quote B", "Roof Quote A"])
    }

    func testAssistantAttachmentEvidenceExtractsCachedFilesReportsUncachedAndRespectsAccounts() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let unlinked = "other@plan.example"

        let ownerPayload = GmailPart(mimeType: "multipart/mixed", headers: [
            GmailHeader(name: "Subject", value: "Clinic Estimate"),
            GmailHeader(name: "From", value: "Clinic <clinic@plan.example>"),
        ], parts: [
            GmailPart(partId: "0", mimeType: "text/plain", body: GmailPartBody(data: "U2VlIGF0dGFjaGVk")),
            GmailPart(partId: "part-1", mimeType: "text/markdown", filename: "notes.md", body: GmailPartBody(attachmentId: "a1", size: 40)),
        ])
        let ownerStructure = MIMEStructure.extract(ownerPayload).structure
        let msgOwner = GmailMessage(
            id: "att-msg-1", threadId: "att-thread-1", labelIds: ["INBOX"],
            snippet: "See attached estimate and notes", historyId: 1, internalDate: 50_000,
            payload: ownerPayload
        )
        let msgOther = GmailMessage(
            id: "att-msg-other", threadId: "att-thread-other", labelIds: ["INBOX"],
            snippet: "Private file", historyId: 2, internalDate: 60_000,
            payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Private Estimate"), GmailHeader(name: "From", value: "Other <other@plan.example>")])
        )
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: msgOwner, floor: 1,
                headers: MessageHeaders(payload: msgOwner.payload), structure: ownerStructure),
                account: owner, myAddresses: [owner], in: db))
            change.formUnion(try MailMessageImporter.apply(FetchedMessage(wire: msgOther, floor: 1,
                headers: MessageHeaders(payload: msgOther.payload), structure: nil),
                account: unlinked, myAddresses: [unlinked], in: db))
            return change
        }

        let ownerHash = SHA256.hash(data: Data(owner.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let baseRel = "\(ownerHash)/att-msg-1/part-1"
        let folder = stores.directories.attachments.appending(path: baseRel)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        try Data("# Clinic Notes\nBring running shoes.".utf8).write(to: folder.appending(path: "notes.md"))
        try Data("session,copay\nInitial,45".utf8).write(to: folder.appending(path: "fees.csv"))
        let pdfURL = folder.appending(path: "plan.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try XCTUnwrap(CGContext(pdfURL as CFURL, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 12, y: 100)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Rehab Plan Week 1", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        ]))
        CTLineDraw(line, context); context.endPDFPage(); context.closePDF()

        let mdSize = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "notes.md").path)[.size] as? Int ?? 0
        let csvSize = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "fees.csv").path)[.size] as? Int ?? 0
        let pdfSize = try FileManager.default.attributesOfItem(atPath: pdfURL.path(percentEncoded: false))[.size] as? Int ?? 0

        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'att-msg-1', 'part-1', 'notes.md', 'text/markdown', 1, ?, ?)
                """, arguments: [owner, baseRel + "/notes.md", mdSize])
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'att-msg-1', 'part-2', 'fees.csv', 'text/csv', 1, ?, ?)
                """, arguments: [owner, baseRel + "/fees.csv", csvSize])
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'att-msg-1', 'part-3', 'plan.pdf', 'application/pdf', 1, ?, ?)
                """, arguments: [owner, baseRel + "/plan.pdf", pdfSize])
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'att-msg-1', 'part-4', 'remote-only.pdf', 'application/pdf', 0, NULL, 9000)
                """, arguments: [owner])
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename, declared_mime, state, path, bytes)
                VALUES (?, 'att-msg-other', 'part-1', 'fees.csv', 'text/csv', 1, 'unlinked/part-1/fees.csv', 100)
                """, arguments: [unlinked])
        }

        let folder2 = stores.directories.attachments.appending(path: "\(ownerHash)/att-msg-1/part-2")
        let folder3 = stores.directories.attachments.appending(path: "\(ownerHash)/att-msg-1/part-3")
        try FileManager.default.createDirectory(at: folder2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder3, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder.appending(path: "fees.csv"), to: folder2.appending(path: "fees.csv"))
        try FileManager.default.moveItem(at: pdfURL, to: folder3.appending(path: "plan.pdf"))
        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE attachment SET path=? WHERE account=? AND gmail_id='att-msg-1' AND part_id='part-2'",
                           arguments: ["\(ownerHash)/att-msg-1/part-2/fees.csv", owner])
            try db.execute(sql: "UPDATE attachment SET path=? WHERE account=? AND gmail_id='att-msg-1' AND part_id='part-3'",
                           arguments: ["\(ownerHash)/att-msg-1/part-3/plan.pdf", owner])
        }

        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let csvOnly = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse(["filename": "fees.csv"]))
        XCTAssertEqual(csvOnly.matches, ["Clinic Estimate"])
        XCTAssertEqual(csvOnly.attachments.count, 1)
        XCTAssertEqual(csvOnly.attachments.first?.status, "extracted")
        XCTAssertEqual(csvOnly.attachments.first?.text, "session,copay\nInitial,45")

        let allCached = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse(["query": "Clinic Estimate"]))
        XCTAssertEqual(allCached.attachments.count, 3)
        XCTAssertEqual(allCached.attachments.map(\.filename), ["notes.md", "fees.csv", "plan.pdf"])
        XCTAssertTrue(allCached.attachments[0].text?.contains("Bring running shoes") == true)
        XCTAssertTrue(allCached.attachments[2].text?.contains("Rehab Plan Week 1") == true)

        let uncached = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse([
            "query": "Clinic Estimate", "filename": "remote-only.pdf",
        ]))
        XCTAssertEqual(uncached.attachments.count, 1)
        XCTAssertEqual(uncached.attachments.first?.status, "not_downloaded")
        XCTAssertNil(uncached.attachments.first?.text)

        access.connectedAccountIDs = []
        do {
            _ = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse(["filename": "fees.csv"]))
            XCTFail("Disconnected account must not read cached attachments")
        } catch MailAccessError.notGranted {}
    }

    func testAssistantFindsUndownloadedAttachmentsFromMIMEStructureAndExtractsOfficeXML() async throws {
        let stores = try await stores()
        let writer = MailWriter(stores: stores, sink: nil)
        let access = Access()
        let owner = try XCTUnwrap(access.connectedAccountIDs.first)
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        let payload = GmailPart(
            partId: "0",
            mimeType: "multipart/mixed",
            headers: [
                GmailHeader(name: "Subject", value: "Clinic - Appointments"),
                GmailHeader(name: "From", value: "Care Coordinator <care@clinic.example>"),
                GmailHeader(name: "To", value: owner),
            ],
            parts: [
                GmailPart(
                    partId: "0.1",
                    mimeType: "multipart/related",
                    parts: [
                        GmailPart(partId: "0.1.0", mimeType: "text/html", body: GmailPartBody(size: 16, data: Data("<p>Attached</p>".utf8).base64EncodedString())),
                        GmailPart(
                            partId: "0.1.1",
                            mimeType: "image/png",
                            filename: "logo.png",
                            headers: [
                                GmailHeader(name: "Content-ID", value: "<logo@clinic.example>"),
                                GmailHeader(name: "Content-Disposition", value: "inline; filename=\"logo.png\""),
                            ],
                            body: GmailPartBody(attachmentId: "att-inline-logo", size: 4096)
                        ),
                    ]
                ),
                GmailPart(
                    partId: "1",
                    mimeType: "application/pdf",
                    filename: "Noor Schedule.pdf",
                    headers: [GmailHeader(name: "Content-Disposition", value: "attachment; filename=\"Noor Schedule.pdf\"")],
                    body: GmailPartBody(attachmentId: "att-pdf-1", size: 186_687)
                ),
            ]
        )
        let extracted = MIMEStructure.extract(payload)
        let message = GmailMessage(
            id: "struct-msg-1",
            threadId: "struct-thread-1",
            labelIds: ["INBOX"],
            snippet: "Attached is your upcoming appointment schedule.",
            historyId: 200,
            internalDate: now,
            sizeEstimate: 204_800,
            payload: payload
        )
        _ = try await writer.transact { db in
            try MailMessageImporter.apply(
                FetchedMessage(wire: message, floor: 2, headers: MessageHeaders(payload: payload), structure: extracted.structure),
                account: owner,
                myAddresses: [owner],
                in: db
            )
        }
        let encodedStructure = try MailBlobCodec.encode(try JSONEncoder().encode(extracted.structure))
        let encodedHeaders = try MailBlobCodec.encode(try JSONEncoder().encode(payload.headers ?? []))
        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO content(account, gmail_id, thread_id, internal_date, size_estimate, snippet, fts_rowid, headers, structure, level, bytes, stored_at, content_rev)
                VALUES (?, 'struct-msg-1', 'struct-thread-1', ?, 204800, ?, 1, ?, ?, 2, 1024, ?, 1)
                """, arguments: [owner, now, "Attached is your upcoming appointment schedule.", encodedHeaders, encodedStructure, now])
        }

        let source = MailLiveSource(stores: stores, access: access, api: GmailPageLoaderTests.Provider(count: 0))

        let threadEvidence = try await source.assistantThreadEvidence(try AssistantMailQuery.ThreadRequest.parse(["query": "Clinic Appointments"]))
        XCTAssertEqual(threadEvidence.attachments.count, 1)
        XCTAssertEqual(threadEvidence.attachments.first?.filename, "Noor Schedule.pdf")
        XCTAssertEqual(threadEvidence.attachments.first?.mimeType, "application/pdf")
        XCTAssertEqual(threadEvidence.attachments.first?.cached, false)
        XCTAssertEqual(threadEvidence.attachments.first?.extractable, true)
        XCTAssertEqual(threadEvidence.attachments.first?.sizeBytes, 186_687)

        let byQuery = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse([
            "query": "Clinic Appointments",
            "filename": ".pdf",
        ]))
        XCTAssertEqual(byQuery.matches, ["Clinic - Appointments"])
        XCTAssertEqual(byQuery.attachments.count, 1)
        XCTAssertEqual(byQuery.attachments.first?.filename, "Noor Schedule.pdf")
        XCTAssertEqual(byQuery.attachments.first?.status, "not_downloaded")
        XCTAssertEqual(byQuery.attachments.first?.sizeBytes, 186_687)

        let byFilenameOnly = try await source.assistantAttachmentEvidence(try AssistantMailQuery.AttachmentRequest.parse([
            "filename": "Noor Schedule.pdf",
        ]))
        XCTAssertEqual(byFilenameOnly.matches, ["Clinic - Appointments"])
        XCTAssertEqual(byFilenameOnly.attachments.count, 1)
        XCTAssertEqual(byFilenameOnly.attachments.first?.filename, "Noor Schedule.pdf")

        XCTAssertEqual(
            MailComposerEvidenceReader.effectiveAttachmentMime(filename: "report.pdf", mime: "application/octet-stream"),
            "application/pdf"
        )
        let docxData = makeStoredZip(entries: [
            ("word/document.xml", Data("<w:document><w:body><w:p><w:r><w:t>PT Session Tuesday 10:00 AM</w:t></w:r></w:p></w:body></w:document>".utf8)),
        ])
        let docxText = MailComposerEvidenceReader.extractText(
            from: docxData,
            mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            maxChars: 2000,
            maxPages: 6
        )
        XCTAssertEqual(docxText, "PT Session Tuesday 10:00 AM")

        let xlsxData = makeStoredZip(entries: [
            ("xl/sharedStrings.xml", Data("<sst><si><t>Date</t></si><si><t>Therapist</t></si><si><t>Jan 5</t></si></sst>".utf8)),
            ("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData><row><c t=\"s\"><v>0</v></c><c t=\"s\"><v>1</v></c></row><row><c t=\"s\"><v>2</v></c><c><v>45</v></c></row></sheetData></worksheet>".utf8)),
        ])
        let xlsxText = MailComposerEvidenceReader.extractText(
            from: xlsxData,
            mime: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            maxChars: 2000,
            maxPages: 6
        )
        XCTAssertTrue(xlsxText?.contains("Date\tTherapist") == true)
        XCTAssertTrue(xlsxText?.contains("Jan 5\t45") == true)
    }

    private func makeStoredZip(entries: [(String, Data)]) -> Data {
        func appendU16(_ out: inout Data, _ v: UInt16) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ out: inout Data, _ v: UInt32) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 24) & 0xFF))
        }
        var body = Data()
        var central = Data()
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let localOffset = UInt32(body.count)
            body.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            appendU16(&body, 20)
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU32(&body, 0)
            appendU32(&body, UInt32(payload.count))
            appendU32(&body, UInt32(payload.count))
            appendU16(&body, UInt16(nameData.count))
            appendU16(&body, 0)
            body.append(nameData)
            body.append(payload)

            central.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, UInt32(payload.count))
            appendU16(&central, UInt16(nameData.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, localOffset)
            central.append(nameData)
        }
        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(central.count)
        var out = body
        out.append(central)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(entries.count))
        appendU16(&out, UInt16(entries.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }

    private actor OnDemandProvider: GmailAPI {
        var profileEmail: String
        var threads: [String: GmailThread] = [:]
        var messages: [String: GmailMessage] = [:]
        var threadError: Error?
        var messageError: Error?
        private(set) var threadReads = 0
        private(set) var fullReads = 0

        init(profileEmail: String = "a@example.com") {
            self.profileEmail = profileEmail
        }

        func configure(
            profileEmail: String? = nil,
            threads: [String: GmailThread]? = nil,
            messages: [String: GmailMessage]? = nil,
            threadError: Error? = nil,
            messageError: Error? = nil
        ) {
            if let profileEmail { self.profileEmail = profileEmail }
            if let threads { self.threads = threads }
            if let messages { self.messages = messages }
            self.threadError = threadError
            self.messageError = messageError
        }

        func profile(token: String) async throws -> GmailProfile {
            GmailProfile(emailAddress: profileEmail, messagesTotal: messages.count, historyId: 500)
        }
        func labels(token: String) async throws -> [GmailLabel] { [] }
        func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool,
                          pageToken: String?, maxResults: Int) async throws -> GmailIDPage { GmailIDPage() }
        func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage {
            GmailHistoryPage(historyId: 500)
        }
        func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage {
            fullReads += 1
            if let messageError { throw messageError }
            guard let msg = messages[id] else { throw GmailError.notFound }
            return msg
        }
        func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread {
            threadReads += 1
            if let threadError { throw threadError }
            guard let thread = threads[id] else { throw GmailError.notFound }
            return thread
        }
        func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody {
            throw GmailError.malformed
        }
        func modify(token: String, id: String, add: [String], remove: [String]) async throws {}
        func trash(token: String, id: String) async throws {}
        func untrash(token: String, id: String) async throws {}
    }

    private actor OnDemandFeed: MailCloudFeedSource {
        var pages: [String: MailCloudFeedPage] = [:]
        var contentResponses: [String: MailCloudContent] = [:]
        private(set) var pageAccounts: [String] = []
        private(set) var contentRequests: [(account: String, ids: [String])] = []

        func setPages(_ value: [String: MailCloudFeedPage]) { pages = value }
        func setContentResponses(_ value: [String: MailCloudContent]) { contentResponses = value }
        func resetLog() {
            pageAccounts.removeAll()
            contentRequests.removeAll()
        }

        func page(account: String, after: String?, limit: Int, fresh: Bool) async throws -> MailCloudFeedPage {
            pageAccounts.append(account)
            return pages[account.lowercased()]
                ?? MailCloudFeedPage(epoch: "v1", cursor: "1", more: false, complete: true, entries: [])
        }
        func check(account: String, ids: [String]) async throws {}
        func contents(account: String, ids: [String]) async throws -> [MailCloudContent] {
            contentRequests.append((account: account.lowercased(), ids: ids))
            return ids.map { contentResponses[$0] ?? .missing($0) }
        }
    }

    private func onDemandWire(
        id: String,
        thread: String,
        subject: String = "Alert Subject",
        from: String = "Noor Haddad <noor@plan.example>",
        text: String = "Hello from on-demand test",
        labels: [String] = ["INBOX", "UNREAD"],
        history: UInt64 = 200,
        dateMS: Int64 = 5_000
    ) throws -> GmailMessage {
        let base64 = Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let payload: [String: Any] = [
            "id": id,
            "threadId": thread,
            "historyId": String(history),
            "internalDate": String(dateMS),
            "labelIds": labels,
            "snippet": text,
            "payload": [
                "partId": "0",
                "mimeType": "text/plain",
                "headers": [
                    ["name": "From", "value": from],
                    ["name": "Subject", "value": subject],
                ],
                "body": [
                    "size": text.utf8.count,
                    "data": base64,
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(GmailMessage.self, from: data)
    }

    func testLoadConversationOnDemandFetchesCloudMessageBeforeSyncAndUpdatesObserver() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let api = OnDemandProvider()
        let feed = OnDemandFeed()
        let wire = try onDemandWire(id: "m-alert", thread: "t-alert", subject: "Direct Cloud Push", text: "Immediate body")
        await feed.setContentResponses(["m-alert": .message(wire, text: nil)])

        let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed)
        let target = MailConversationID(account: "a@example.com", thread: "t-alert")
        var observed: [MailConversation?] = []
        let token = source.observeConversation(target) { observed.append($0) }
        defer { token.cancel() }

        let result = await source.loadConversationOnDemand(target, hintMessageID: "m-alert", scheduleFollowUp: false)
        XCTAssertEqual(result, .loaded)
        let threadReads = await api.threadReads
        let fullReads = await api.fullReads
        XCTAssertEqual(threadReads, 0)
        XCTAssertEqual(fullReads, 0)

        let delivered = try XCTUnwrap(observed.last ?? nil)
        XCTAssertEqual(delivered.id, target)
        XCTAssertEqual(delivered.subject, "Direct Cloud Push")
        XCTAssertEqual(delivered.messages.map(\.id.message), ["m-alert"])
        XCTAssertEqual(delivered.messages.first?.body, .text)
    }

    func testLoadConversationOnDemandFetchesNewReplyIntoIndexedThread() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let api = OnDemandProvider()
        let feed = OnDemandFeed()
        let m1 = try onDemandWire(id: "m1", thread: "t-reply", subject: "Re: Project Plan", text: "First turn", dateMS: 1_000)
        let m2 = try onDemandWire(id: "m2", thread: "t-reply", subject: "Re: Project Plan", text: "Second turn reply", dateMS: 2_000)
        _ = try await MailWriter(stores: stores, sink: nil).transact { db in
            try MailMessageImporter.apply(
                FetchedMessage(wire: m1, floor: 100, headers: MessageHeaders(payload: m1.payload), structure: nil),
                account: "a@example.com", myAddresses: ["a@example.com"], in: db
            )
        }
        await feed.setContentResponses(["m2": .message(m2, text: nil)])

        let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed)
        let target = MailConversationID(account: "a@example.com", thread: "t-reply")
        let result = await source.loadConversationOnDemand(target, hintMessageID: "m2", scheduleFollowUp: false)
        XCTAssertEqual(result, .loaded)

        let loadedConv = await source.conversation(target)
        let conv = try XCTUnwrap(loadedConv)
        XCTAssertEqual(Set(conv.messages.map(\.id.message)), ["m1", "m2"])
        XCTAssertEqual(conv.messages.first(where: { $0.id.message == "m2" })?.body, .text)
    }

    func testLoadConversationOnDemandFallsBackToGmailAndReportsNotFoundAndFailure() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let api = OnDemandProvider()
        let feed = OnDemandFeed()
        let full = try onDemandWire(id: "m-fb", thread: "t-fb", subject: "Gmail Fallback", text: "Loaded via Gmail")
        var headerOnly = full
        headerOnly.payload?.body = nil
        await api.configure(
            threads: ["t-fb": GmailThread(id: "t-fb", historyId: 500, messages: [headerOnly])],
            messages: ["m-fb": full]
        )

        let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed)
        let loaded = await source.loadConversationOnDemand(
            MailConversationID(account: "a@example.com", thread: "t-fb"),
            hintMessageID: "m-fb",
            scheduleFollowUp: false
        )
        XCTAssertEqual(loaded, .loaded)
        let threadReads = await api.threadReads
        let fullReads = await api.fullReads
        XCTAssertEqual(threadReads, 1)
        XCTAssertEqual(fullReads, 1)
        let loadedConv = await source.conversation(MailConversationID(account: "a@example.com", thread: "t-fb"))
        let conv = try XCTUnwrap(loadedConv)
        XCTAssertEqual(conv.messages.first?.body, .text)

        await api.configure(threadError: GmailError.notFound)
        let missing = await source.loadConversationOnDemand(
            MailConversationID(account: "a@example.com", thread: "t-404"),
            hintMessageID: "m-404",
            scheduleFollowUp: false
        )
        XCTAssertEqual(missing, .notFound)

        await api.configure(threadError: URLError(.notConnectedToInternet))
        let failed = await source.loadConversationOnDemand(
            MailConversationID(account: "a@example.com", thread: "t-err"),
            hintMessageID: "m-err",
            scheduleFollowUp: false
        )
        XCTAssertEqual(failed, .failed)
    }

    func testWantsEnqueuesBodyFallbackWhenCloudReturnsMissing() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        let api = OnDemandProvider()
        let feed = OnDemandFeed()
        let stubPage = MailCloudFeedPage(
            epoch: "v1", cursor: "1", more: false, complete: true,
            entries: [MailCloudFeedPage.Entry(
                id: "m-stub", thread: "t-stub", history: "200", date: 5_000,
                labels: ["INBOX", "UNREAD"], content: false
            )]
        )
        await feed.setPages(["a@example.com": stubPage])
        let full = try onDemandWire(id: "m-stub", thread: "t-stub", subject: "Fallback Stub", text: "Gmail recovered body")
        await api.configure(messages: ["m-stub": full])

        let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed)
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        try await source.prepareActions(intent: intent)
        let seeded = await source.catchUpFromPush(budget: .seconds(2), includeContent: false)
        XCTAssertTrue(seeded)

        source.activate()
        defer { source.setVisible(false) }
        let target = MailConversationID(account: "a@example.com", thread: "t-stub")
        source.wants([target])

        let deadline = ContinuousClock.now + .seconds(5)
        var prepared = false
        while !prepared && ContinuousClock.now < deadline {
            let state = try await stores.index.read { db in
                try Int.fetchOne(db, sql: "SELECT fetch_state FROM message WHERE gmail_id='m-stub'")
            }
            if state == 2 {
                prepared = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(prepared, "wants(_:) must enqueue .body fallback when cloud returns .missing")
        let fullReads = await api.fullReads
        XCTAssertGreaterThanOrEqual(fullReads, 1)
        let loadedConv = await source.conversation(target)
        let conv = try XCTUnwrap(loadedConv)
        XCTAssertEqual(conv.messages.first?.body, .text)
    }

    func testTargetedPushCatchUpPrioritizesAccountPullsHintMessageAndSkipsArchiveFill() async throws {
        let stores = try await stores()
        let access = Access(); access.grant = .granted
        access.connectedAccountIDs = ["a@example.com", "b@example.com"]
        let api = OnDemandProvider(profileEmail: "b@example.com")
        let feed = OnDemandFeed()
        let archivePage = MailCloudFeedPage(
            epoch: "v1", cursor: "1", more: false, complete: true,
            entries: [MailCloudFeedPage.Entry(
                id: "m-old-archive", thread: "t-old-archive", history: "50", date: 1_000,
                labels: ["SENT"], content: true
            )]
        )
        await feed.setPages([
            "a@example.com": MailCloudFeedPage(epoch: "v1", cursor: "1", more: false, complete: true, entries: []),
            "b@example.com": archivePage,
        ])

        let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed)
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        try await source.prepareActions(intent: intent)
        let initial = await source.catchUpFromPush(budget: .seconds(2), includeContent: false)
        XCTAssertTrue(initial)
        let metadataRequests = await feed.contentRequests
        XCTAssertTrue(metadataRequests.isEmpty)

        await feed.resetLog()
        let wireAlert = try onDemandWire(id: "m-alert", thread: "t-alert", subject: "Targeted Alert", text: "Targeted alert body")
        await feed.setContentResponses(["m-alert": .message(wireAlert, text: nil)])
        await feed.setPages([
            "a@example.com": MailCloudFeedPage(epoch: "v1", cursor: "2", more: false, complete: true, entries: []),
            "b@example.com": MailCloudFeedPage(epoch: "v1", cursor: "2", more: false, complete: true, entries: []),
        ])

        let ok = await source.catchUpFromPush(
            budget: .seconds(5),
            includeContent: true,
            account: "B@Example.com",
            thread: "t-alert",
            message: "m-alert"
        )
        XCTAssertTrue(ok)

        let pages = await feed.pageAccounts
        XCTAssertEqual(pages.first, "b@example.com")
        XCTAssertEqual(Set(pages), ["a@example.com", "b@example.com"])

        let repeated = await source.catchUpFromPush(budget: .seconds(5), account: "b@example.com",
                                                    thread: "t-alert", message: "m-alert")
        XCTAssertTrue(repeated)
        let requests = await feed.contentRequests
        XCTAssertEqual(requests.map(\.account), ["b@example.com"])
        XCTAssertEqual(requests.flatMap(\.ids), ["m-alert"])

        let fullReads = await api.fullReads
        XCTAssertEqual(fullReads, 0)
        let loadedConv = await source.conversation(MailConversationID(account: "b@example.com", thread: "t-alert"))
        let conv = try XCTUnwrap(loadedConv)
        XCTAssertEqual(conv.subject, "Targeted Alert")
        XCTAssertEqual(conv.messages.first?.body, .text)
    }

    #if DEBUG || MAIL_ENGINE_HARNESS
    func testIdleCloudPollsLeaveListReadsAloneAndRefreshOnlyChangedPagingScopes() async throws {
        let feed = OnDemandFeed()
        let a = "a@example.com", b = "b@example.com"
        let (_, intent, source, row) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider(),
                                                             feed: feed, accounts: [a, b])
        try await prepareDrafts(source, intent)
        func poll(_ cursor: String, pending: Set<String> = [], entries: [MailCloudFeedPage.Entry] = []) async {
            await feed.setPages([a: MailCloudFeedPage(epoch: "v1", cursor: cursor, more: false,
                                                     complete: !pending.contains(a), entries: entries),
                                 b: MailCloudFeedPage(epoch: "v1", cursor: cursor, more: false,
                                                     complete: !pending.contains(b), entries: [])])
            let ok = await source.catchUpFromPush(budget: .seconds(5), includeContent: false)
            XCTAssertTrue(ok)
        }
        await poll("1")
        let unified = MailScope(place: .mailbox(.inbox))
        let inboxA = MailScope(place: .mailbox(.inbox), account: a)
        let inboxB = MailScope(place: .mailbox(.inbox), account: b)
        let label = MailScope(place: .label(account: a, id: "Label_1"))
        let scopes = [unified, inboxA, inboxB, label, MailScope(place: .mailbox(.drafts)),
                      MailScope(place: .mailbox(.outbox)), MailScope(place: .search("is:unread"), localSearchOnly: true)]
        var scheduled: [MailScope] = []
        source.listRefreshScheduled = { scheduled.append($0) }
        let initial = expectation(description: "All initial windows loaded")
        initial.expectedFulfillmentCount = scopes.count
        let pending = expectation(description: "Cloud enumeration advertises more rows")
        let complete = expectation(description: "Final page clears the lower bound")
        let arrived = expectation(description: "Committed labels still reach the inbox")
        var snapshots: [MailScope: MailListSnapshot] = [:]
        let subscriptions = scopes.map { scope in
            source.observeList(scope, limit: 10) { snapshot in
                let previous = snapshots.updateValue(snapshot, forKey: scope)
                if previous == nil { initial.fulfill() }
                guard scope == unified else { return }
                if previous?.hasMore == false && snapshot.hasMore && snapshot.total.isAtLeast { pending.fulfill() }
                if previous?.hasMore == true && !snapshot.hasMore && !snapshot.total.isAtLeast { complete.fulfill() }
                if snapshot.rows.contains(where: { $0.id == row.id && $0.isStarred }) { arrived.fulfill() }
            }
        }
        defer { subscriptions.forEach { $0.cancel() } }
        await fulfillment(of: [initial], timeout: 5)
        XCTAssertEqual(scheduled.count, scopes.count)
        scheduled.removeAll()
        await feed.resetLog()
        for cursor in ["2", "3", "4"] { await poll(cursor) }
        let polls = await feed.pageAccounts
        XCTAssertEqual(polls.count, 6)
        XCTAssertEqual(scheduled.count, 0, "Idle polling must not cancel and reschedule list work")
        let counts = XCTAttachment(string: "accountPolls=\(polls.count) subscriptions=\(scopes.count) scheduledListRefreshes=\(scheduled.count)")
        counts.name = "Idle cloud poll list work"
        counts.lifetime = .keepAlways
        add(counts)
        await poll("5", pending: [a])
        await fulfillment(of: [pending], timeout: 5)
        XCTAssertEqual(Set(scheduled), [unified, inboxA, label])
        XCTAssertEqual(source.accounts.first(where: { $0.id == a })?.downloadingOlderMail, true)
        scheduled.removeAll()
        await poll("6", pending: [a, b])
        XCTAssertEqual(scheduled, [inboxB])
        scheduled.removeAll()
        await poll("7", pending: [a])
        XCTAssertEqual(scheduled, [inboxB])
        scheduled.removeAll()
        await poll("8")
        await fulfillment(of: [complete], timeout: 5)
        XCTAssertEqual(Set(scheduled), [unified, inboxA, label])
        XCTAssertEqual(source.accounts.first(where: { $0.id == a })?.downloadingOlderMail, false)
        await poll("9", entries: [.init(id: "m", thread: row.id.thread, history: "2", date: 1000, labels: ["INBOX", "STARRED"])])
        await fulfillment(of: [arrived], timeout: 5)
    }
    #endif

    func testCheckNowWakesSleepingCloudSyncAndUsesTenSecondCloudCadence() async throws {
        let feed = PushFeed()
        let clock = ManualMailClock(start: Date())
        let (_, _, source, _) = try await actionSource(deliveryAPI: GmailIntentDeliveryTests.Provider(),
                                                        feed: feed, clock: clock)
        source.activate()
        defer { source.setVisible(false) }

        await clock.untilSleeping(atLeast: 1)
        let firstCount = await feed.requests.count
        XCTAssertEqual(firstCount, 1)

        source.checkNow()
        let deadline = ContinuousClock.now + .seconds(5)
        while await feed.requests.count < 2 && ContinuousClock.now < deadline {
            await Task.yield()
        }
        let afterWakeCount = await feed.requests.count
        XCTAssertEqual(afterWakeCount, 2)
        await clock.untilSleeping(atLeast: 1)

        clock.advance(by: 10)
        await clock.untilSleeping(atLeast: 1)
        let afterTenSeconds = await feed.requests.count
        XCTAssertEqual(afterTenSeconds, 3)
    }
}
