#if !BANANA_PUBLIC && (DEBUG || MAIL_FIXTURES)
import Combine
import XCTest

@MainActor
private final class MockWhatsAppFeed: MessagesChatFeed {
    var isLinked: Bool
    var ownerAccount: String?
    var supportsUnarchive: Bool
    var chatSummaries: [MessagesChatSummary] {
        didSet { subject.send() }
    }
    var unreadChatSummaries: [MessagesChatSummary]?
    var draftChatSummaries: [MessagesChatSummary]
    var searchResults: [MessagesChatSummary] = []
    var hasMoreChats = false
    var requestedLimits: [Int] = []
    func requestMoreChats(limit: Int, unreadOnly: Bool) { requestedLimits.append(limit) }
    var failArchive = false
    var delayArchive = false
    var failRead = false
    var archivedCalls: [(Bool, String)] = []
    var readCalls: [(Bool, String)] = []
    var searchCalls: [(String, Int)] = []
    var onSetArchived: (@MainActor (Bool, String) async throws -> Void)?
    var onSetRead: (@MainActor (Bool, String) async throws -> Void)?

    private let subject = PassthroughSubject<Void, Never>()

    init(isLinked: Bool = true,
         ownerAccount: String? = "1@s.whatsapp.net",
         supportsUnarchive: Bool = true,
         chats: [MessagesChatSummary] = [],
         drafts: [MessagesChatSummary] = []) {
        self.isLinked = isLinked
        self.ownerAccount = ownerAccount
        self.supportsUnarchive = supportsUnarchive
        self.chatSummaries = chats
        self.draftChatSummaries = drafts
    }

    var chatsChanged: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

    func publishChange() { subject.send() }

    func setArchived(_ archived: Bool, chatJID: String) async throws {
        archivedCalls.append((archived, chatJID))
        if archived && delayArchive { try await Task.sleep(for: .milliseconds(20)) }
        if let onSetArchived { try await onSetArchived(archived, chatJID) }
        if failArchive { throw MockFeedError.unavailable }
        if let index = chatSummaries.firstIndex(where: { $0.jid == chatJID }) {
            let existing = chatSummaries[index]
            chatSummaries[index] = MessagesChatSummary(
                jid: existing.jid, title: existing.title, preview: existing.preview,
                lastDate: existing.lastDate, isUnread: existing.isUnread, isArchived: archived,
                isGroup: existing.isGroup, isDraft: existing.isDraft)
        }
    }

    func setRead(_ isRead: Bool, chatJID: String) async throws {
        readCalls.append((isRead, chatJID))
        if let onSetRead { try await onSetRead(isRead, chatJID) }
        if failRead { throw MockFeedError.unavailable }
        if let index = chatSummaries.firstIndex(where: { $0.jid == chatJID }) {
            let existing = chatSummaries[index]
            chatSummaries[index] = MessagesChatSummary(
                jid: existing.jid, title: existing.title, preview: existing.preview,
                lastDate: existing.lastDate, isUnread: !isRead, isArchived: existing.isArchived,
                isGroup: existing.isGroup, isDraft: existing.isDraft)
        }
    }

    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary] {
        searchCalls.append((query, limit))
        return Array(searchResults.prefix(limit))
    }
}

private enum MockFeedError: Error {
    case unavailable
}

@MainActor
final class MessagesCompositeSourceTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "messages-composite-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func chat(_ number: Int, draft: Bool = false, unread: Bool = true) -> MessagesChatSummary {
        MessagesChatSummary(jid: "\(number)@g.us", title: "Notes", preview: "Review",
                            lastDate: MailFixtureConversations.now.addingTimeInterval(-Double(number)),
                            isUnread: unread, isArchived: false, isGroup: true, isDraft: draft)
    }

    func testRefreshNowReachesTheEmailSource() async {
        let email = MailFixtureSource()
        var refreshes = 0
        email.onRefreshNow = { refreshes += 1; return true }
        let source = MessagesCompositeSource(email: email, controller: MessagesInboxController(defaults: nil))
        let reached = await source.refreshNow()
        XCTAssertTrue(reached)
        XCTAssertEqual(refreshes, 1)
    }

    func testSelectionPublishesOneCompleteValueAndLoadsAnOlderSecondaryRow() async throws {
        let email = MailFixtureSource()
        let controller = MessagesInboxController(defaults: nil)
        let source = MessagesCompositeSource(email: email, controller: controller)
        let first = try XCTUnwrap(email.cachedFirstPage(MailSession.inbox)?.rows.first)
        let older = try XCTUnwrap(email.cachedFirstPage(MailSession.inbox)?.rows.last)
        XCTAssertNotEqual(older.id, first.id)
        var selections: [MessagesAccountSelection] = []
        let changes = controller.changes.sink { selections.append(controller.selection) }
        defer { changes.cancel() }
        let selection = MessagesAccountSelection(.email, account: older.id.account)
        controller.selection = selection
        XCTAssertEqual(selections, [selection])
        controller.move(older.id, to: .secondary)
        controller.lane = .secondary
        var page: MailListSnapshot?
        let loaded = expectation(description: "Secondary finds the older thread")
        let obs = source.observeList(MailSession.inbox, limit: 1) { snapshot in
            page = snapshot
            if snapshot.rows.first?.id == older.id { loaded.fulfill() }
        }
        defer { obs.cancel() }
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertEqual(page?.rows.map(\.id), [older.id])
        controller.lane = .main
        XCTAssertEqual(page?.rows.first?.id, first.id)
    }

    func testInboxDraftsSnoozedAndSearchKeepTheSecondRowAndRespectTheWindow() throws {
        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let chats = [chat(1), chat(2)]
        let feed = MockWhatsAppFeed(chats: chats, drafts: [chat(1, draft: true), chat(2, draft: true)])
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        for place in [MailPlace.mailbox(.inbox), .mailbox(.drafts), .search("Notes"), .mailbox(.snoozed)] {
            if place == .mailbox(.snoozed) {
                for chat in chats {
                    controller.snooze(.whatsApp(account: "1@s.whatsapp.net", chat: chat.jid),
                                      until: Date().addingTimeInterval(3_600))
                }
            }
            var scope = MailScope(place: place)
            var page: MailListSnapshot?
            let first = source.observeList(scope, limit: 1) { page = $0 }
            first.cancel()
            XCTAssertEqual(page?.rows.map(\.id.thread), [chats[0].jid])
            XCTAssertEqual(page?.total.value, 2)
            XCTAssertEqual(page?.hasMore, true)
            scope.before = try XCTUnwrap(page?.rows.first?.key)
            let next = source.observeList(scope, limit: 1) { page = $0 }
            next.cancel()
            XCTAssertEqual(page?.rows.map(\.id.thread), [chats[1].jid])
            XCTAssertEqual(page?.hasMore, false)
        }
    }

    func testAccountSearchFindsReadSecondaryChatsAndRespectsMailOnlyTerms() async throws {
        let controller = MessagesInboxController(defaults: nil)
        let feed = MockWhatsAppFeed(chats: [chat(1)])
        let id = MailConversationID.whatsApp(account: try XCTUnwrap(feed.ownerAccount), chat: "1@g.us")
        controller.move(id, to: .secondary)
        try await feed.setRead(true, chatJID: id.thread)
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let query = LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: "Notes")])
        var page: MailListSnapshot?
        let token = source.observeList(MailScope(place: .search(query.searchExpression)), limit: 10) { page = $0 }
        defer { token.cancel() }
        await Task.yield()
        XCTAssertEqual(feed.searchCalls.first?.0, "Notes")
        XCTAssertTrue(try XCTUnwrap(page).rows.contains { $0.id == id })
        controller.accountScope = .email
        XCTAssertFalse(try XCTUnwrap(page).rows.contains { $0.id == id })
        controller.accountScope = .whatsApp
        XCTAssertEqual(page?.rows.map(\.id), [id])
        var mailOnly = query
        mailOnly.terms.append(.init(field: "from", op: "contains", value: "noor@plan.example"))
        var filtered: MailListSnapshot?
        let scoped = source.observeList(MailScope(place: .search(mailOnly.searchExpression)), limit: 10) { filtered = $0 }
        defer { scoped.cancel() }
        XCTAssertTrue(try XCTUnwrap(filtered).rows.isEmpty)
    }

    func testUnreadChatSearchKeepsTheNextPageAvailableWhenEveryFirstPageHitIsRead() async throws {
        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let feed = MockWhatsAppFeed()
        let size = MailTuning.listStep
        feed.searchResults = (0...size).map { chat($0, unread: false) } + [chat(size + 1)]
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let scope = MailScope(place: .search("Notes"), filters: [.unread])
        XCTAssertEqual(source.cachedFirstPage(scope)?.chatSearch, .checking)
        let loaded = expectation(description: "First page contains only read chats")
        var page: MailListSnapshot?
        let first = source.observeList(scope, limit: size) { snapshot in
            page = snapshot
            if snapshot.chatSearch == .more { loaded.fulfill() }
        }
        XCTAssertEqual(try XCTUnwrap(page).chatSearch, .checking)
        XCTAssertTrue(try XCTUnwrap(page).total.isAtLeast)
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertTrue(try XCTUnwrap(page).rows.isEmpty)
        XCTAssertTrue(try XCTUnwrap(page).hasMore)
        first.cancel()
        let matched = expectation(description: "First unread match is on the next page")
        let next = source.observeList(scope, limit: size * 2) { snapshot in
            page = snapshot
            if snapshot.chatSearch == nil, !snapshot.rows.isEmpty { matched.fulfill() }
        }
        defer { next.cancel() }
        await fulfillment(of: [matched], timeout: 2)
        XCTAssertEqual(try XCTUnwrap(page).rows.map(\.id.thread), [chat(size + 1).jid])
        XCTAssertEqual(page?.total, MailCount(value: 1, isAtLeast: false))
        XCTAssertEqual(page?.hasMore, false)
        XCTAssertEqual(feed.searchCalls.map { $0.1 }, [size + 1, size * 2 + 1])
    }

    func testSearchFiltersRespectTheSourceChoiceAndLocalAndFetchedUnreadState() async throws {
        let controller = MessagesInboxController(defaults: nil)
        let feed = MockWhatsAppFeed(chats: [chat(1), chat(2)])
        try await feed.setRead(true, chatJID: chat(1).jid)
        feed.searchResults = [chat(3)]
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let search = MailScope(place: .search("Notes"))
        for filter: MailFilter in [.files, .invites, .starred, .important, .noReply] {
            var page: MailListSnapshot?
            let scope = MailListModel.scope(toggling: filter, in: search)
            let token = source.observeList(scope, limit: 50) { page = $0 }
            await Task.yield()
            XCTAssertFalse(try XCTUnwrap(page).rows.contains { $0.id.isWhatsApp })
            XCTAssertTrue(feed.searchCalls.isEmpty)
            token.cancel()
        }
        let unread = MailListModel.scope(toggling: .unread, in: search)
        var hits: [MailRow] = []
        let token = source.observeList(unread, limit: 50) { hits = $0.rows.filter { $0.id.isWhatsApp } }
        defer { token.cancel() }
        for _ in 0..<100 where hits.count != 2 { await Task.yield() }
        XCTAssertEqual(Set(hits.map(\.id.thread)), [chat(2).jid, chat(3).jid])
        XCTAssertTrue(hits.allSatisfy(\.isUnread))
        XCTAssertEqual(controller.accountScope, .all)
        controller.accountScope = .email
        XCTAssertTrue(hits.isEmpty)
        controller.accountScope = .whatsApp
        XCTAssertEqual(hits.first?.id.thread, chat(2).jid)
        XCTAssertTrue(hits.allSatisfy(\.isUnread))
    }

    func testLocalMailSearchIgnoresInboxSelectionAndNeverQueriesChats() async throws {
        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let feed = MockWhatsAppFeed(chats: [chat(1)])
        let email = MailFixtureSource()
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed)
        let scope = MailScope(place: .search("q3"), localSearchOnly: true)
        var page: MailListSnapshot?
        let obs = source.observeList(scope, limit: 10) { page = $0 }
        defer { obs.cancel() }
        await Task.yield()
        let rows = try XCTUnwrap(page?.rows)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertEqual(rows, email.cachedFirstPage(scope)?.rows)
        XCTAssertTrue(feed.searchCalls.isEmpty)
    }

    func testArchivedSearchResultCanBeUnarchivedAndUndone() async throws {
        let feed = MockWhatsAppFeed()
        feed.searchResults = [MessagesChatSummary(jid: "1@g.us", title: "Notes", preview: "",
                                                 lastDate: Date(), isUnread: false, isArchived: true,
                                                 isGroup: true, isDraft: false)]
        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let found = expectation(description: "Archived result")
        var row: MailRow?
        let list = source.observeList(MailScope(place: .search("Notes")), limit: 25) { snapshot in
            if row == nil && !snapshot.rows.isEmpty { found.fulfill() }
            row = snapshot.rows.first
        }
        defer { list.cancel() }
        await fulfillment(of: [found], timeout: 2)
        let id = try XCTUnwrap(row?.id)
        XCTAssertEqual(MailArchiveCommand(row).action, .notDone)
        let settled = expectation(description: "Unarchived and archived again")
        settled.expectedFulfillmentCount = 2
        let events = source.observeEvents { if case .applied = $0 { settled.fulfill() } }
        defer { events.cancel() }
        let receipt = source.apply(.notDone, to: .conversations([id]))
        XCTAssertEqual(MailArchiveCommand(row).action, .done)
        XCTAssertEqual(source.undo(receipt).count, 1)
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertEqual(feed.archivedCalls.map(\.0), [false, true])
        XCTAssertEqual(MailArchiveCommand(row).action, .notDone)
    }

    func testRapidArchiveAndUndoReachTheChatInOrder() async throws {
        let feed = MockWhatsAppFeed(chats: [chat(1)])
        feed.delayArchive = true
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: MessagesInboxController(defaults: nil), whatsApp: feed)
        let id = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        let completed = expectation(description: "Both changes confirmed")
        completed.expectedFulfillmentCount = 2
        let observation = source.observeEvents { if case .applied = $0 { completed.fulfill() } }
        defer { observation.cancel() }
        let receipt = source.apply(.done, to: .conversations([id]))
        XCTAssertEqual(source.undo(receipt).count, 1)
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(feed.archivedCalls.map(\.0), [true, false])
        XCTAssertEqual(feed.chatSummaries.first?.isArchived, false)
    }

    func testMixedUndoLeavesAnIrreversibleChatArchived() async throws {
        let email = MailFixtureSource()
        let feed = MockWhatsAppFeed(supportsUnarchive: false, chats: [chat(1)])
        let source = MessagesCompositeSource(email: email, controller: MessagesInboxController(defaults: nil), whatsApp: feed)
        let mail = try XCTUnwrap(email.cachedFirstPage(MailSession.inbox)?.rows.first?.id)
        let wa = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        let settled = expectation(description: "Archive confirmed")
        let obs = source.observeEvents { event in
            if case .applied = event { settled.fulfill() }
        }
        let receipt = source.apply(.done, to: .conversations([wa, mail]))
        await fulfillment(of: [settled], timeout: 2)
        obs.cancel()
        let undone = source.undo(receipt)
        XCTAssertTrue(undone.restoresMailOnly)
        XCTAssertEqual(undone.count, 1)
        XCTAssertEqual(feed.archivedCalls.map(\.0), [true])
        XCTAssertTrue(email.cachedFirstPage(MailSession.inbox)?.rows.contains { $0.id == mail } == true)
    }

    func testLeavingAnEmailOnlySearchRestoresTheAccountChoiceLaneAndPlaceItStartedFrom() {
        let email = MailFixtureSource()
        let controller = MessagesInboxController(defaults: nil, lane: .secondary)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: MockWhatsAppFeed(chats: [chat(1)]))
        let session = MailSession(source: source, now: email.now, deviceName: "Test", present: { _, _ in })
        session.enter()
        defer { session.leave() }
        session.show(.all)
        let all = session.model
        session.step(.older)
        session.step(.older)
        let cursor = session.model.cursor
        XCTAssertNotNil(cursor)
        session.search(MailScope(place: .search("review")), emailOnly: true)
        XCTAssertEqual(controller.accountScope, .email)
        XCTAssertTrue(session.isSearching)
        controller.lane = .main
        session.leaveSearch()
        XCTAssertEqual(session.scope, MailScope(place: .mailbox(.all)))
        XCTAssertEqual(controller.selection, MessagesAccountSelection(.all))
        XCTAssertEqual(controller.lane, .secondary)
        XCTAssertTrue(session.model === all)
        XCTAssertEqual(session.model.cursor, cursor, "the account choice is back before the list reads again")

        controller.selection = MessagesAccountSelection(.email, account: MailFixtureConversations.account)
        session.search(MailScope(place: .search("review")), emailOnly: true)
        XCTAssertEqual(controller.selection, MessagesAccountSelection(.email, account: MailFixtureConversations.account),
                       "an account already chosen stays chosen")
        controller.accountScope = .all
        session.leaveSearch()
        XCTAssertEqual(controller.selection, MessagesAccountSelection(.email, account: MailFixtureConversations.account))
    }

    func testSelectAllTargetsOnlyTheChosenAccountOrTheShownConversations() throws {
        let email = MailFixtureSource()
        let feed = MockWhatsAppFeed(chats: [chat(1)])
        let controller = MessagesInboxController(defaults: nil)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed)
        let session = MailSession(source: source, now: email.now, deviceName: "Test", present: { _, _ in })
        session.enter()
        defer { session.leave() }
        session.send(.selectAll)
        guard case .rows(let selected) = session.model.selection else { return XCTFail("Mixed selection escaped its inbox") }
        XCTAssertEqual(selected, Set(session.model.rows.map(\.id)))
        XCTAssertTrue(selected.contains(where: \.isWhatsApp))

        let account = MailFixtureConversations.account
        controller.selection = MessagesAccountSelection(.email, account: account)
        var written: MailTarget?
        email.onApply = { _, target in written = target }
        source.apply(.read(true), to: .scope(MailSession.inbox, from: nil))
        guard case .scope(let scoped, _) = written else { return XCTFail("Missing mail target") }
        XCTAssertEqual(scoped.account, account)
        written = nil
        controller.accountScope = .whatsApp
        source.apply(.read(true), to: .scope(MailSession.inbox, from: nil))
        XCTAssertNil(written)
    }

    func testChatPagingGrowsBeyondFiftyAndIgnoresAnEmptySecondaryLane() {
        let controller = MessagesInboxController(defaults: nil)
        controller.setFilterEnabled(false)
        controller.accountScope = .whatsApp
        let feed = MockWhatsAppFeed(chats: (1...50).map { chat($0) })
        feed.hasMoreChats = true
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        var page: MailListSnapshot?
        let obs = source.observeList(MailSession.inbox, limit: 51) { page = $0 }
        defer { obs.cancel() }
        XCTAssertGreaterThanOrEqual(feed.requestedLimits.first ?? 0, 51)
        XCTAssertEqual(page?.total.isAtLeast, true)
        feed.chatSummaries.append(chat(51))
        XCTAssertEqual(page?.rows.last?.id.thread, "51@g.us")
        feed.requestedLimits.removeAll()
        controller.lane = .secondary
        XCTAssertEqual(page?.hasMore, false)
        XCTAssertTrue(feed.requestedLimits.isEmpty)
        var historyPage: MailListSnapshot?
        let history = source.observeList(MessagesFolder.history.destination, limit: 52) { historyPage = $0 }
        defer { history.cancel() }
        XCTAssertGreaterThanOrEqual(feed.requestedLimits.first ?? 0, 52)
        XCTAssertEqual(historyPage?.hasMore, true)
        feed.hasMoreChats = false
        feed.chatSummaries.append(chat(52))
        XCTAssertEqual(historyPage?.rows.last?.id.thread, "52@g.us")
        XCTAssertEqual(historyPage?.hasMore, false)
        XCTAssertEqual(page?.rows.count, 0)
    }

    func testRemoteSearchResetsAcrossOwnersAndGrowsForTheSameQuery() async {
        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let feed = MockWhatsAppFeed()
        feed.searchResults = [chat(1)]
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let scope = MailScope(place: .search("query"))
        let loaded = expectation(description: "First owner's remote match")
        var page: MailListSnapshot?
        let first = source.observeList(scope, limit: 1) { snapshot in
            page = snapshot
            if snapshot.rows.first?.id.thread == "1@g.us" { loaded.fulfill() }
        }
        await fulfillment(of: [loaded], timeout: 2)
        feed.searchResults = [chat(2), chat(3)]
        feed.ownerAccount = "2@s.whatsapp.net"
        feed.publishChange()
        XCTAssertTrue(page?.rows.isEmpty == true)
        first.cancel()
        let grown = expectation(description: "Larger results from new owner")
        let next = source.observeList(scope, limit: 2) { snapshot in
            page = snapshot
            if snapshot.rows.count == 2 { grown.fulfill() }
        }
        defer { next.cancel() }
        await fulfillment(of: [grown], timeout: 2)
        XCTAssertEqual(page?.rows.map(\.id.thread), ["2@g.us", "3@g.us"])
        XCTAssertEqual(page?.rows.first?.id.whatsAppOwner, feed.ownerAccount)
        XCTAssertGreaterThan(feed.searchCalls.last?.1 ?? 0, feed.searchCalls.first?.1 ?? 0)
    }

    func testPartialFailureKeepsOneSequenceAndOnlyUndoesSuccessfulActions() async throws {
        for failEmail in [true, false] {
            let email = MailFixtureSource()
            let feed = MockWhatsAppFeed(chats: [chat(1)])
            feed.failArchive = !failEmail
            if failEmail { email.nextApplyFailure = .unavailable }
            let source = MessagesCompositeSource(email: email, controller: MessagesInboxController(defaults: nil), whatsApp: feed)
            let mail = try XCTUnwrap(email.cachedFirstPage(MailSession.inbox)?.rows.first?.id)
            let wa = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
            let settled = expectation(description: "WhatsApp settled")
            var failures: [UInt64] = []
            let obs = source.observeEvents { event in
                switch event {
                case .batchFailure(let receipt, let failedMail, let remaining):
                    failures.append(receipt.sequence)
                    XCTAssertEqual(failedMail, failEmail)
                    XCTAssertEqual(remaining, 1)
                    if !failedMail { settled.fulfill() }
                case .applied where failEmail:
                    settled.fulfill()
                default: break
                }
            }
            let receipt = source.apply(.done, to: .conversations([wa, mail]))
            await fulfillment(of: [settled], timeout: 2)
            obs.cancel()
            XCTAssertEqual(failures, [receipt.sequence])
            XCTAssertEqual(source.undo(receipt).count, 1)
            await Task.yield()
            XCTAssertEqual(feed.archivedCalls.map(\.0), failEmail ? [true, false] : [true])
            XCTAssertTrue(email.cachedFirstPage(MailSession.inbox)?.rows.contains { $0.id == mail } == true)
        }
    }

    func testChronologicalMergeAtBothScalesAndAccountFiltering() throws {
        for scale in [Int64(1), Int64(1_000)] {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let baseNow = MailFixtureConversations.now
            let email = MailFixtureSource(clock: { baseNow })
            let workID = MailConversationID(account: MailFixtureConversations.secondAccount, thread: "work-item")
            let templateID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")
            if let template = email.threads[templateID] {
                let workMessageID = MailMessageID(account: MailFixtureConversations.secondAccount, message: "work-item~1")
                let sender = MailPerson(name: "Noor Haddad", address: "noor@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
                let workMessage = MailMessage(
                    id: workMessageID, from: sender, to: [], cc: [], bcc: [],
                    replyTo: [], deliveredTo: MailFixtureConversations.secondAccount, listName: nil,
                    date: baseNow.addingTimeInterval(-900_000), isUnread: true, isMine: false,
                    firstLine: "Second account update", body: .text, attachments: [], delivery: nil, draft: nil)
                let workRow = MailRow(
                    id: workID,
                    key: MailOrderKey(group: 0, sortKey: Int64(workMessage.date.timeIntervalSince1970), tie: 7),
                    date: workMessage.date, people: [sender], peopleTotal: 1, messageCount: 1,
                    subject: "Work update", snippet: "Second account update",
                    isUnread: true, isStarred: false, isImportant: true, hasAttachment: false,
                    isInvitation: false, inInbox: true, isMuted: false, hasPendingChange: false,
                    fromGmailSearch: false, labels: [], reason: nil)
                let workConv = MailConversation(
                    id: workID, subject: "Work update", labels: [],
                    inInbox: true, isStarred: false, isImportant: true, isMuted: false,
                    snoozedUntil: nil, system: nil, messages: [workMessage],
                    invite: nil, unsubscribe: nil, draft: nil, newestIsMine: false, appliedThrough: 0)
                email.threads[workID] = MailFixtureSource.Stored(row: workRow, conversation: workConv)
                email.bodies[workMessageID] = template.conversation.messages.first.flatMap { email.bodies[$0.id] } ?? .notOnDevice
            }
            let waNew = MessagesChatSummary(
                jid: "1@g.us", title: "Study group", preview: "Updated notes",
                lastDate: email.now.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: true, isDraft: false)
            let waOld = MessagesChatSummary(
                jid: "2@s.whatsapp.net", title: "Noor Haddad", preview: "Earlier message",
                lastDate: email.now.addingTimeInterval(-900), isUnread: false, isArchived: false, isGroup: false, isDraft: false)

            let feed = MockWhatsAppFeed(chats: [waOld, waNew])
            let controller = MessagesInboxController(defaults: defaults)
            controller.setFilterEnabled(false)
            let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: scale, now: { email.now })

            var delivered: MailListSnapshot?
            let obs = source.observeList(MailSession.inbox, limit: 50) { delivered = $0 }
            defer { obs.cancel() }

            let snapshot = try XCTUnwrap(delivered)
            let keys = snapshot.rows.map(\.key)
            XCTAssertEqual(keys, keys.sorted(by: >), "Merged rows at scale \(scale) must sort descending by MailOrderKey")
            let expectedKeys = snapshot.rows.filter(\.id.isWhatsApp).map(\.key)
            XCTAssertEqual(expectedKeys.map(\.sortKey), [
                Int64((waNew.lastDate.timeIntervalSince1970 * Double(scale)).rounded()),
                Int64((waOld.lastDate.timeIntervalSince1970 * Double(scale)).rounded()),
            ])
            XCTAssertEqual(snapshot.rows.first?.id, MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us"))
            XCTAssertTrue(snapshot.rows.contains { $0.id == MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "2@s.whatsapp.net") })

            controller.accountScope = .email
            let emailOnlyCount = try XCTUnwrap(delivered).rows.count
            XCTAssertGreaterThan(emailOnlyCount, 1)
            controller.emailAccount = MailFixtureConversations.secondAccount
            let altSnapshot = try XCTUnwrap(delivered)
            XCTAssertEqual(altSnapshot.rows.map(\.id), [workID])
            let narrow = source.observeList(MailSession.inbox, limit: 1) { snapshot in
                XCTAssertEqual(snapshot.rows.map(\.id), [workID])
            }
            narrow.cancel()

            controller.accountScope = .whatsApp
            let waSnapshot = try XCTUnwrap(delivered)
            XCTAssertTrue(waSnapshot.rows.allSatisfy(\.id.isWhatsApp))
            XCTAssertEqual(waSnapshot.rows.map(\.id.thread), ["1@g.us", "2@s.whatsapp.net"])
        }
    }

    func testLaneRoutingPersistenceAndLegacyMigration() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        let mailID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")
        var legacy = MessagesInboxRouting()
        legacy.move(waID.messagesConversationKey, to: .secondary)
        let data = try JSONEncoder().encode(legacy)
        defaults.set(data, forKey: "messagesMobileRouting")

        let controller = MessagesInboxController(defaults: defaults)
        XCTAssertFalse(controller.includes(waID, in: .main))
        XCTAssertTrue(controller.includes(waID, in: .secondary))
        XCTAssertTrue(controller.includes(mailID, in: .main))

        controller.move(mailID, to: .secondary)
        controller.lane = .secondary
        XCTAssertTrue(controller.includes(mailID, in: .secondary))

        let reloaded = MessagesInboxController(defaults: defaults)
        XCTAssertEqual(reloaded.lane, .secondary)
        XCTAssertTrue(reloaded.includes(waID, in: .secondary))
        XCTAssertTrue(reloaded.includes(mailID, in: .secondary))
    }

    func testSnoozedDraftsSearchMergingAndWake() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var now = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { now })
        let waChat = MessagesChatSummary(
            jid: "3@s.whatsapp.net", title: "Noor Haddad", preview: "Bring the notes",
            lastDate: now.addingTimeInterval(-300), isUnread: true, isArchived: false, isGroup: false, isDraft: false,
            unreadCount: 4, draftPreview: "I can bring them")
        let waDraft = MessagesChatSummary(
            jid: "4@g.us", title: "Planning", preview: "Latest message",
            lastDate: now.addingTimeInterval(-100), isUnread: false, isArchived: false, isGroup: true, isDraft: true,
            draftPreview: "Draft agenda")
        let feed = MockWhatsAppFeed(chats: [waChat], drafts: [waDraft])
        feed.searchResults = [MessagesChatSummary(
            jid: "5@g.us", title: "Reading group", preview: "Remote hit",
            lastDate: now.addingTimeInterval(-50), isUnread: false, isArchived: false, isGroup: true, isDraft: false)]

        let controller = MessagesInboxController(defaults: defaults)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { now })
        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "3@s.whatsapp.net")

        let wakeAt = now.addingTimeInterval(3_600)
        _ = source.apply(.snooze(until: wakeAt, ifNoReply: false), to: .conversations([waID]))

        var snoozedSnap: MailListSnapshot?
        let snoozeObs = source.observeList(MailScope(place: .mailbox(.snoozed)), limit: 20) { snoozedSnap = $0 }
        XCTAssertTrue(snoozedSnap?.rows.contains(where: { $0.id == waID }) == true)
        snoozeObs.cancel()

        now = wakeAt.addingTimeInterval(60)
        controller.wakeExpiredSnoozes(now: now)
        var inboxSnap: MailListSnapshot?
        let inboxObs = source.observeList(MailSession.inbox, limit: 20) { inboxSnap = $0 }
        let inboxRow = try XCTUnwrap(inboxSnap?.rows.first(where: { $0.id == waID }))
        XCTAssertEqual(inboxRow.chatUnreadCount, 4)
        XCTAssertEqual(inboxRow.reason, .draft(firstLine: "I can bring them"))
        inboxObs.cancel()

        var draftSnap: MailListSnapshot?
        let draftObs = source.observeList(MailScope(place: .mailbox(.drafts)), limit: 20) { draftSnap = $0 }
        let draftRow = try XCTUnwrap(draftSnap?.rows.first(where: { $0.id.thread == "4@g.us" }))
        XCTAssertEqual(draftRow.reason, .draft(firstLine: "Draft agenda"))
        draftObs.cancel()

        var searchSnap: MailListSnapshot?
        let searchObs = source.observeList(MailScope(place: .search("notes")), limit: 20) { searchSnap = $0 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(searchSnap?.rows.contains(where: { $0.id == waID }) == true)
        XCTAssertTrue(searchSnap?.rows.contains(where: { $0.id.thread == "5@g.us" }) == true)
        searchObs.cancel()
    }

    func testWhatsAppMutationsUndoRefusalsAndMixedBatchUndo() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { now })
        let waChat = MessagesChatSummary(
            jid: "1@g.us", title: "Study group", preview: "Latest notes",
            lastDate: now.addingTimeInterval(-60), isUnread: true, isArchived: false, isGroup: true, isDraft: false)
        let feed = MockWhatsAppFeed(supportsUnarchive: true, chats: [waChat])
        let controller = MessagesInboxController(defaults: defaults)
        controller.setFilterEnabled(false)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { now })
        XCTAssertNil(source.liveMailSource)

        var events: [MailEvent] = []
        let evObs = source.observeEvents { events.append($0) }
        defer { evObs.cancel() }

        var snapshot: MailListSnapshot?
        let listObs = source.observeList(MailSession.inbox, limit: 50) { snapshot = $0 }
        defer { listObs.cancel() }

        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        let doneReceipt = source.apply(.done, to: .conversations([waID]))
        XCTAssertFalse(try XCTUnwrap(snapshot).rows.contains { $0.id == waID })
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(feed.archivedCalls.last?.0, true)
        XCTAssertEqual(feed.archivedCalls.last?.1, "1@g.us")

        let undoReceipt = source.undo(doneReceipt)
        XCTAssertGreaterThan(undoReceipt.sequence, 0)
        XCTAssertTrue(try XCTUnwrap(snapshot).rows.contains { $0.id == waID })
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(feed.archivedCalls.last?.0, false)

        let readReceipt = source.apply(.read(true), to: .conversations([waID]))
        XCTAssertEqual(snapshot?.rows.first(where: { $0.id == waID })?.isUnread, false)
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(feed.readCalls.last?.0, true)
        _ = source.undo(readReceipt)
        XCTAssertEqual(snapshot?.rows.first(where: { $0.id == waID })?.isUnread, true)

        _ = source.apply(.spam, to: .conversations([waID]))
        _ = source.apply(.trash, to: .conversations([waID]))
        _ = source.apply(.star(true), to: .conversations([waID]))
        let refusals = events.filter { if case .refused = $0 { return true }; return false }
        XCTAssertEqual(refusals.count, 3)

        let emailID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")
        let batchReceipt = source.apply(.done, to: .conversations([emailID, waID]))
        XCTAssertFalse(try XCTUnwrap(snapshot).rows.contains { $0.id == emailID })
        XCTAssertFalse(try XCTUnwrap(snapshot).rows.contains { $0.id == waID })
        try await Task.sleep(for: .milliseconds(25))
        _ = source.undo(batchReceipt)
        XCTAssertTrue(try XCTUnwrap(snapshot).rows.contains { $0.id == emailID })
        XCTAssertTrue(try XCTUnwrap(snapshot).rows.contains { $0.id == waID })

        feed.supportsUnarchive = false
        let archiveNoUndo = source.apply(.done, to: .conversations([waID]))
        try await Task.sleep(for: .milliseconds(25))
        let blockedUndo = source.undo(archiveNoUndo)
        XCTAssertEqual(blockedUndo, MailReceipt(sequence: 0, count: 0))

        _ = source.apply(.notDone, to: .conversations([waID]))
        XCTAssertEqual(events.last.map { if case .refused = $0 { return true }; return false }, true)

        feed.supportsUnarchive = true
        _ = source.apply(.notDone, to: .conversations([waID]))
        try await Task.sleep(for: .milliseconds(25))
        feed.failArchive = true
        _ = source.apply(.done, to: .conversations([waID]))
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(try XCTUnwrap(snapshot).rows.contains { $0.id == waID }, "Failed archive must roll back optimistic archive")
        feed.failArchive = false

        feed.failRead = true
        let priorUnread = try XCTUnwrap(snapshot?.rows.first(where: { $0.id == waID })?.isUnread)
        _ = source.apply(.read(!priorUnread), to: .conversations([waID]))
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(snapshot?.rows.first(where: { $0.id == waID })?.isUnread, priorUnread, "Failed read mutation must roll back")
    }

    func testPaneSessionNavigationAndActionsForWhatsApp() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { now })
        let waChat = MessagesChatSummary(
            jid: "9@g.us", title: "Study group", preview: "Reading list",
            lastDate: now.addingTimeInterval(120), isUnread: true, isArchived: false, isGroup: true, isDraft: false)
        let feed = MockWhatsAppFeed(chats: [waChat])
        let controller = MessagesInboxController(defaults: defaults)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { now })

        var timers: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []
        let session = MailSession(
            source: source, now: now, deviceName: "Test", defaults: defaults,
            timers: MailTimers { delay, work in
                timers.append((delay, work, false))
                let index = timers.count - 1
                return { timers[index].cancelled = true }
            },
            clock: { now },
            supportsAction: { $0.isIntegratedGmailAction },
            allowsTarget: { [weak feed] target in
                target.containsWhatsApp ? (feed?.isLinked == true) : true
            },
            present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "9@g.us")
        let q3ID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")

        session.select(q3ID)
        session.setPaneVisible(true)
        session.reply(.reply)
        await session.composer?.waitForDraft()
        XCTAssertNotNil(session.composer)

        session.select(waID)
        for index in timers.indices where timers[index].delay == MailPaneModel.rest && !timers[index].cancelled {
            timers[index].cancelled = true
            timers[index].work()
        }
        XCTAssertEqual(session.pane.whatsAppID, waID)
        XCTAssertNil(session.pane.reader)
        XCTAssertNil(session.composer, "Moving pane cursor to WhatsApp must dismiss email reply composer")
        XCTAssertFalse(timers.contains { $0.delay == MailListModel.readDelay && !$0.cancelled })

        XCTAssertTrue(session.canPerform(.done, on: waID))
        XCTAssertTrue(session.canPerform(.toggleRead, on: waID))
        XCTAssertFalse(session.canPerform(.toggleStar, on: waID))
        XCTAssertFalse(session.canPerform(.spam, on: waID))
        XCTAssertFalse(session.canPerform(.trash, on: waID))
        XCTAssertFalse(session.canPerform(.sendAndDone, on: waID))

        var sessionEvents: [MailEvent] = []
        let sessObs = source.observeEvents { sessionEvents.append($0) }
        defer { sessObs.cancel() }

        var paneFocus = 0
        let paneRequests = session.whatsAppReplyRequests(for: waID, inPane: true).sink { paneFocus += 1 }
        defer { paneRequests.cancel() }
        XCTAssertTrue(session.handle(.character("r")))
        XCTAssertEqual(paneFocus, 1)
        session.open(waID)
        XCTAssertEqual(session.navigation.openWhatsApp, waID)
        XCTAssertNil(session.navigation.reader)
        XCTAssertEqual(session.openConversation, waID)
        XCTAssertTrue(session.handle(.character("s"), shift: false, typed: "s"))
        var focusCount = 0
        let focus = session.whatsAppReplyRequests(for: waID).sink { focusCount += 1 }
        defer { focus.cancel() }
        XCTAssertTrue(session.handle(.character("f")))
        XCTAssertEqual(focusCount, 0)
        XCTAssertTrue(session.handle(.character("r"), shift: false, typed: "r"))
        XCTAssertEqual(focusCount, 1)
        XCTAssertEqual(paneFocus, 1)
        XCTAssertNil(session.whatsAppReplyTarget.value)
        XCTAssertNil(session.composer)
        XCTAssertTrue(sessionEvents.isEmpty)
        XCTAssertEqual(session.openConversation, waID)

        session.close()
        XCTAssertNil(session.navigation.openWhatsApp)
        XCTAssertNil(session.openConversation)
    }

    func testLaneAndAccountSwitchingReplacesListImmediatelyWhileNotIdleAndScrolled() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseNow = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { baseNow })
        let waMain = MessagesChatSummary(
            jid: "14155550101@s.whatsapp.net", title: "Noor Haddad", preview: "Checking in",
            lastDate: baseNow.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: false, isDraft: false)
        let waOther = MessagesChatSummary(
            jid: "14155550102@s.whatsapp.net", title: "Sam Lee", preview: "Tomorrow at noon",
            lastDate: baseNow.addingTimeInterval(-300), isUnread: false, isArchived: false, isGroup: false, isDraft: false)
        let feed = MockWhatsAppFeed(chats: [waMain, waOther])
        let controller = MessagesInboxController(defaults: defaults)
        controller.setFilterEnabled(false)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { baseNow })

        var scheduledTimers: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []
        let session = MailSession(
            source: source, now: baseNow, deviceName: "Mac", defaults: defaults,
            timers: MailTimers { delay, work in
                scheduledTimers.append((delay, work, false))
                let index = scheduledTimers.count - 1
                return { scheduledTimers[index].cancelled = true }
            },
            clock: { baseNow },
            present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let allMainIDs = session.feed.shown.rows.map(\.id)
        XCTAssertFalse(allMainIDs.isEmpty)
        let q3ID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")
        let waMainID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: waMain.jid)
        XCTAssertTrue(allMainIDs.contains(q3ID))
        XCTAssertTrue(allMainIDs.contains(waMainID))

        if let secondRow = session.feed.shown.rows.dropFirst().first {
            session.select(secondRow.id)
            session.send(.scrolled(MailViewport(firstRow: secondRow.id, key: secondRow.key, offset: 0, rowsOnScreen: 5)))
            session.send(.firstRowOnScreen(false))
        }
        XCTAssertFalse(session.model.isIdle)
        XCTAssertFalse(session.model.firstRowIsOnScreen)

        controller.lane = .secondary
        XCTAssertEqual(session.feed.shown.rows, [])
        XCTAssertEqual(session.feed.shown.viewKey, "secondary|all")
        XCTAssertNil(session.model.cursor)
        XCTAssertEqual(session.feed.shown.arrivals, 0)
        XCTAssertFalse(session.model.hasWaitingReading)

        controller.lane = .main
        XCTAssertEqual(session.feed.shown.rows.map(\.id), allMainIDs)
        XCTAssertEqual(session.feed.shown.viewKey, "main|all")
        XCTAssertEqual(session.model.cursor, allMainIDs.first)
        XCTAssertEqual(session.feed.shown.arrivals, 0)
        XCTAssertFalse(session.model.hasWaitingReading)

        if let thirdRow = session.feed.shown.rows.dropFirst(2).first {
            session.select(thirdRow.id)
            session.send(.firstRowOnScreen(false))
        }
        controller.move(q3ID, to: .secondary)
        XCTAssertFalse(session.feed.shown.rows.contains { $0.id == q3ID })
        XCTAssertEqual(session.feed.shown.arrivals, 0)

        controller.move(waMainID, to: .secondary)
        XCTAssertFalse(session.feed.shown.rows.contains { $0.id == waMainID })

        controller.lane = .secondary
        XCTAssertEqual(Set(session.feed.shown.rows.map(\.id)), Set([q3ID, waMainID]))
        XCTAssertEqual(session.feed.shown.viewKey, "secondary|all")
        XCTAssertFalse(session.model.hasWaitingReading)

        controller.accountScope = .whatsApp
        XCTAssertEqual(session.feed.shown.rows.map(\.id), [waMainID])
        XCTAssertEqual(session.feed.shown.viewKey, "secondary|wa")

        controller.lane = .main
        XCTAssertEqual(session.feed.shown.rows.map(\.id).allSatisfy(\.isWhatsApp), true)
        XCTAssertFalse(session.feed.shown.rows.contains { $0.id == waMainID })
        XCTAssertEqual(session.feed.shown.viewKey, "main|wa")

        controller.accountScope = .email
        controller.emailAccount = MailFixtureConversations.account
        XCTAssertTrue(session.feed.shown.rows.allSatisfy { !$0.id.isWhatsApp })
        XCTAssertEqual(session.feed.shown.viewKey, "main|email:" + MailFixtureConversations.account.lowercased())

        controller.accountScope = .all
        controller.lane = .secondary
        XCTAssertEqual(Set(session.feed.shown.rows.map(\.id)), Set([q3ID, waMainID]))

        for index in scheduledTimers.indices where scheduledTimers[index].delay == MailSession.idleAfter && !scheduledTimers[index].cancelled {
            scheduledTimers[index].cancelled = true
            scheduledTimers[index].work()
        }
        XCTAssertEqual(Set(session.feed.shown.rows.map(\.id)), Set([q3ID, waMainID]))
    }

    func testWhatsAppNewMessagePhoneParsingAndRecipientMerging() {
        XCTAssertEqual(WhatsAppNewMessage.jid(fromPhoneInput: "+1 (415) 555-0199"), "14155550199@s.whatsapp.net")
        XCTAssertEqual(WhatsAppNewMessage.jid(fromPhoneInput: " 415.555.0199 "), "4155550199@s.whatsapp.net")
        XCTAssertEqual(WhatsAppNewMessage.jid(fromPhoneInput: "+44 20 7946 0958"), "442079460958@s.whatsapp.net")
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: ""))
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: "01234567"))
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: "123456"))
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: "+1234567890123456"))
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: "1415+5550199"))
        XCTAssertNil(WhatsAppNewMessage.jid(fromPhoneInput: "noor@plan.example"))

        XCTAssertEqual(WhatsAppNewMessage.displayPhone(for: "14155550199@s.whatsapp.net"), "+14155550199")
        XCTAssertNil(WhatsAppNewMessage.displayPhone(for: "123@lid"))
        XCTAssertNil(WhatsAppNewMessage.displayPhone(for: "123@g.us"))

        let chatA = WhatsAppRecipient(jid: "14155550101@s.whatsapp.net", title: "Noor Haddad", detail: "+14155550101", isGroup: false)
        let chatGroup = WhatsAppRecipient(jid: "99@g.us", title: "Planning", detail: "Group", isGroup: true)
        let dirDupChat = WhatsAppRecipient(jid: "14155550101:2@s.whatsapp.net", title: "Noor Directory", detail: "+14155550101", isGroup: false)
        let dirOwner = WhatsAppRecipient(jid: "14155550000:4@s.whatsapp.net", title: "Owner", detail: "+14155550000", isGroup: false)
        let dirZ = WhatsAppRecipient(jid: "14155550103@s.whatsapp.net", title: "Zed", detail: "+14155550103", isGroup: false)
        let contactA = WhatsAppRecipient(jid: "14155550104@s.whatsapp.net", title: "Ari", detail: "+14155550104", isGroup: false)
        let contactDupDir = WhatsAppRecipient(jid: "14155550103@s.whatsapp.net", title: "Zed Contact", detail: "+14155550103", isGroup: false)

        let merged = WhatsAppNewMessage.mergeRecipients(
            chats: [chatA, chatGroup],
            directory: [dirDupChat, dirOwner, dirZ],
            contacts: [contactA, contactDupDir],
            ownerJID: "14155550000@s.whatsapp.net"
        )
        XCTAssertEqual(merged.map(\.jid), [
            "14155550101@s.whatsapp.net",
            "99@g.us",
            "14155550104@s.whatsapp.net",
            "14155550103@s.whatsapp.net",
        ])

        XCTAssertEqual(WhatsAppNewMessage.filter(merged, query: "").count, 4)
        XCTAssertEqual(WhatsAppNewMessage.filter(merged, query: "ari").map(\.jid), ["14155550104@s.whatsapp.net"])
        XCTAssertEqual(WhatsAppNewMessage.filter(merged, query: "5550103").map(\.jid), ["14155550103@s.whatsapp.net"])
        XCTAssertEqual(WhatsAppNewMessage.directPhoneRecipient(for: "+14155550199", existing: merged)?.jid, "14155550199@s.whatsapp.net")
        XCTAssertNil(WhatsAppNewMessage.directPhoneRecipient(for: "+1 415 555 0101", existing: merged))
        XCTAssertNil(WhatsAppNewMessage.directPhoneRecipient(for: "ari", existing: merged))
    }

    func testInboxFilterSupportsIndependentEmailAndWhatsAppUnreadWithEnableToggleAndPersistence() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseNow = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { baseNow })
        let waRead = MessagesChatSummary(
            jid: "15550001111@s.whatsapp.net", title: "Noor Haddad", preview: "See you then",
            lastDate: baseNow.addingTimeInterval(-60), isUnread: false, isArchived: false, isGroup: false, isDraft: false)
        let waUnread = MessagesChatSummary(
            jid: "15550002222@s.whatsapp.net", title: "Sam Lee", preview: "Updated slides",
            lastDate: baseNow.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: false, isDraft: false)
        let waOlderUnread = MessagesChatSummary(
            jid: "15550003333@s.whatsapp.net", title: "Pat Quinn", preview: "Earlier question",
            lastDate: baseNow.addingTimeInterval(-3600), isUnread: true, isArchived: false, isGroup: false, isDraft: false)
        let waDraft = MessagesChatSummary(
            jid: "15550004444@s.whatsapp.net", title: "Draft thread", preview: "Pending text",
            lastDate: baseNow, isUnread: false, isArchived: false, isGroup: false, isDraft: true)

        let feed = MockWhatsAppFeed(chats: [waRead, waUnread], drafts: [waDraft])
        feed.unreadChatSummaries = [waUnread, waOlderUnread]

        let controller = MessagesInboxController(defaults: defaults)
        XCTAssertEqual(controller.inboxFilter, MessagesInboxFilter(isEnabled: true, unreadMail: false, unreadWhatsApp: true))
        controller.setFilterEnabled(false)

        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { baseNow })

        var delivered: MailListSnapshot?
        let obs = source.observeList(MailSession.inbox, limit: 200) { delivered = $0 }
        defer { obs.cancel() }

        let initial = try XCTUnwrap(delivered)
        let initialEmailRows = initial.rows.filter { !$0.id.isWhatsApp }
        let allEmailIDs = Set(initialEmailRows.map(\.id))
        let unreadEmailIDs = Set(initialEmailRows.filter(\.isUnread).map(\.id))
        XCTAssertFalse(unreadEmailIDs.isEmpty)
        XCTAssertLessThan(unreadEmailIDs.count, allEmailIDs.count)
        XCTAssertEqual(initial.viewKey, "main|all")
        XCTAssertEqual(initial.scope, MailSession.inbox)
        XCTAssertEqual(Set(initial.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waRead.jid, waUnread.jid])

        controller.setFilterEnabled(true)
        let whatsappUnreadOnlyAllEmail = try XCTUnwrap(delivered)
        XCTAssertEqual(whatsappUnreadOnlyAllEmail.scope, MailSession.inbox)
        XCTAssertEqual(whatsappUnreadOnlyAllEmail.viewKey, "main|all|uw")
        XCTAssertEqual(Set(whatsappUnreadOnlyAllEmail.rows.filter { !$0.id.isWhatsApp }.map(\.id)), allEmailIDs)
        XCTAssertEqual(Set(whatsappUnreadOnlyAllEmail.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waUnread.jid, waOlderUnread.jid])

        controller.setFilterUnreadMail(true)
        let bothUnread = try XCTUnwrap(delivered)
        XCTAssertEqual(bothUnread.scope, MailSession.inbox)
        XCTAssertEqual(bothUnread.viewKey, "main|all|um+uw")
        XCTAssertEqual(Set(bothUnread.rows.filter { !$0.id.isWhatsApp }.map(\.id)), unreadEmailIDs)
        XCTAssertEqual(Set(bothUnread.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waUnread.jid, waOlderUnread.jid])

        controller.setFilterUnreadWhatsApp(false)
        let mailUnreadOnlyAllWA = try XCTUnwrap(delivered)
        XCTAssertEqual(mailUnreadOnlyAllWA.viewKey, "main|all|um")
        XCTAssertTrue(controller.inboxFilter.isEnabled)
        XCTAssertEqual(Set(mailUnreadOnlyAllWA.rows.filter { !$0.id.isWhatsApp }.map(\.id)), unreadEmailIDs)
        XCTAssertEqual(Set(mailUnreadOnlyAllWA.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waRead.jid, waUnread.jid])

        var draftsSnapshot: MailListSnapshot?
        let draftsObs = source.observeList(MailScope(place: .mailbox(.drafts)), limit: 50) { draftsSnapshot = $0 }
        defer { draftsObs.cancel() }
        let drafts = try XCTUnwrap(draftsSnapshot)
        XCTAssertEqual(drafts.viewKey, "all")
        XCTAssertTrue(drafts.rows.contains { $0.id.thread == waDraft.jid })

        XCTAssertTrue(controller.hasOverrides)
        XCTAssertEqual(MessagesInboxController(defaults: defaults).inboxFilter, controller.savedFilter)
        controller.saveFilter()
        XCTAssertFalse(controller.hasOverrides)
        controller.setFilterEnabled(false)
        let disabled = try XCTUnwrap(delivered)
        XCTAssertEqual(disabled.viewKey, "main|all")
        XCTAssertEqual(Set(disabled.rows.filter { !$0.id.isWhatsApp }.map(\.id)), allEmailIDs)
        XCTAssertEqual(Set(disabled.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waRead.jid, waUnread.jid])

        let reloaded = MessagesInboxController(defaults: defaults)
        XCTAssertEqual(reloaded.inboxFilter, MessagesInboxFilter(isEnabled: false, unreadMail: true, unreadWhatsApp: false))

        controller.setFilterEnabled(true)
        XCTAssertTrue(controller.inboxFilter.isEnabled)
        controller.setFilterUnreadMail(false)
        XCTAssertTrue(controller.inboxFilter.isEnabled)
        XCTAssertEqual(controller.inboxFilter.summary, "No rules")
        controller.setFilterEnabled(false)
        XCTAssertFalse(controller.hasOverrides)
        controller.setFilterEnabled(true)
        XCTAssertEqual(controller.inboxFilter.summary, "Unread email")
    }

    func testWhatsAppEnabledGateHidesWhatsAppIgnoresSecondaryAndRulesAndFlipsLive() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let email = MailFixtureSource(defaults: defaults)
        let baseNow = email.now
        let waRead = MessagesChatSummary(
            jid: "15550001111@s.whatsapp.net", title: "Alex Rivera", preview: "See you at 3",
            lastDate: baseNow.addingTimeInterval(-60), isUnread: false, isArchived: false, isGroup: false, isDraft: false)
        let waUnread = MessagesChatSummary(
            jid: "15550002222@s.whatsapp.net", title: "Sam Lee", preview: "Updated slides",
            lastDate: baseNow.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: false, isDraft: false)
        let waDraft = MessagesChatSummary(
            jid: "15550004444@s.whatsapp.net", title: "Draft thread", preview: "Pending text",
            lastDate: baseNow, isUnread: false, isArchived: false, isGroup: false, isDraft: true)

        let feed = MockWhatsAppFeed(chats: [waRead, waUnread], drafts: [waDraft])
        feed.unreadChatSummaries = [waUnread]

        let controller = MessagesInboxController(
            defaults: defaults,
            lane: .secondary,
            inboxFilter: MessagesInboxFilter(isEnabled: true, unreadMail: true, unreadWhatsApp: true)
        )
        controller.accountScope = .whatsApp

        var allowWhatsApp = false
        let source = MessagesCompositeSource(
            email: email,
            controller: controller,
            whatsApp: feed,
            whatsAppEnabled: { allowWhatsApp },
            sortKeyScale: 1,
            now: { baseNow }
        )

        let baselineAllEmail = email.cachedFirstPage(MailSession.inbox)?.rows ?? []
        let expectedEmailIDs = Set(baselineAllEmail.map(\.id))
        XCTAssertFalse(expectedEmailIDs.isEmpty)

        var delivered: MailListSnapshot?
        let obs = source.observeList(MailSession.inbox, limit: 200) { delivered = $0 }
        defer { obs.cancel() }

        let gated = try XCTUnwrap(delivered)
        XCTAssertEqual(gated.viewKey, "main|all")
        XCTAssertTrue(gated.rows.filter(\.id.isWhatsApp).isEmpty)
        XCTAssertEqual(Set(gated.rows.map(\.id)), expectedEmailIDs)

        var places: MailPlaces?
        let placesObs = source.observePlaces { places = $0 }
        defer { placesObs.cancel() }
        let emailPlacesCount = email.cachedFirstPage(MailSession.inbox) != nil ? places?.mailboxCounts[.inbox]?.total.value : nil

        var draftsSnapshot: MailListSnapshot?
        let draftsObs = source.observeList(MailScope(place: .mailbox(.drafts)), limit: 50) { draftsSnapshot = $0 }
        defer { draftsObs.cancel() }
        XCTAssertTrue(try XCTUnwrap(draftsSnapshot).rows.filter(\.id.isWhatsApp).isEmpty)

        allowWhatsApp = true
        source.noteAccessChanged()

        let enabledWAOnly = try XCTUnwrap(delivered)
        XCTAssertEqual(enabledWAOnly.viewKey, "secondary|wa")
        XCTAssertTrue(enabledWAOnly.rows.filter { !$0.id.isWhatsApp }.isEmpty)
        XCTAssertTrue(try XCTUnwrap(draftsSnapshot).rows.contains { $0.id.thread == waDraft.jid })

        controller.accountScope = .all
        controller.lane = .main
        let enabledMain = try XCTUnwrap(delivered)
        XCTAssertEqual(Set(enabledMain.rows.filter(\.id.isWhatsApp).map(\.id.thread)), [waUnread.jid])
        if let emailPlacesCount {
            XCTAssertGreaterThan(places?.mailboxCounts[.inbox]?.total.value ?? 0, emailPlacesCount)
        }

        allowWhatsApp = false
        controller.accountScope = .whatsApp
        source.noteAccessChanged()

        let reGated = try XCTUnwrap(delivered)
        XCTAssertTrue(reGated.rows.filter(\.id.isWhatsApp).isEmpty)
        XCTAssertEqual(Set(reGated.rows.map(\.id)), expectedEmailIDs)
    }

    func testFocusAndFolderAvailabilityFollowAccountAndLane() {
        let combined = MessagesAccountSelection(.all)
        let mail = MessagesAccountSelection(.email, account: "noor@plan.example")
        let chats = MessagesAccountSelection(.whatsApp)
        XCTAssertEqual(combined.folders.prefix(2), [.mailbox(.inbox), .secondary])
        XCTAssertTrue(combined.folders.contains(.history))
        XCTAssertTrue(combined.folders.contains(.mailbox(.all)))
        XCTAssertFalse(mail.folders.contains(.history))
        XCTAssertEqual(chats.folders, [.mailbox(.inbox), .secondary, .mailbox(.drafts), .mailbox(.snoozed), .history])
        XCTAssertEqual(chats.destination(from: MessagesFolder.history.destination), MessagesFolder.history.destination)
        XCTAssertEqual(mail.destination(from: MessagesFolder.history.destination), MailSession.inbox)
        XCTAssertEqual(chats.destination(from: .init(place: .mailbox(.all))), MailSession.inbox)
        XCTAssertEqual(mail.destination(from: .init(place: .mailbox(.done))).mailbox, .done)
        XCTAssertEqual(chats.destination(from: .init(place: .search("notes"))).place, .search("notes"))
        XCTAssertNil(chats.localMailSearch("notes"))
        XCTAssertEqual(mail.localMailSearch("notes")?.account, mail.account)
        XCTAssertNil(combined.localMailSearch("notes")?.account)
        XCTAssertEqual(combined.localMailSearch("notes")?.localSearchOnly, true)
        XCTAssertEqual(MessagesFolder.history.title(for: .whatsApp), "All chats")
        XCTAssertEqual(MessagesFolder.history.title(for: .all), "All messages")
        for folder in combined.folders {
            XCTAssertEqual(MessagesInboxLane.main.supportsFocus(in: folder.destination), folder.destination.mailbox == .inbox)
            XCTAssertFalse(MessagesInboxLane.secondary.supportsFocus(in: folder.destination))
        }
        for place in [MailPlace.search("notes"), .split(MailSplit.importantID), .label(account: "noor@plan.example", id: "L1")] {
            XCTAssertFalse(MessagesInboxLane.main.supportsFocus(in: MailScope(place: place)))
        }
        XCTAssertTrue(MessagesInboxLane.canMove(in: MessagesFolder.history.destination))
        XCTAssertFalse(MessagesInboxLane.canMove(in: .init(place: .mailbox(.trash))))
    }

    func testFocusOverridesSaveOnlyVisibleChannelsAndResetIndependently() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = MessagesInboxController(defaults: defaults)
        controller.setFilterUnreadMail(true)
        controller.setFilterUnreadWhatsApp(false)
        controller.emailAccount = "noor@plan.example"
        controller.saveFilter()
        XCTAssertFalse(controller.hasOverrides)
        let restored = MessagesInboxController(defaults: defaults)
        XCTAssertEqual(restored.inboxFilter, MessagesInboxFilter(isEnabled: true, unreadMail: true, unreadWhatsApp: true))
        controller.accountScope = .whatsApp
        XCTAssertTrue(controller.hasOverrides)
        controller.restoreFilter()
        XCTAssertEqual(controller.inboxFilter, restored.inboxFilter)
        controller.setFilterUnreadWhatsApp(false)
        controller.setFilterEnabled(false)
        controller.setFilterEnabled(true)
        XCTAssertEqual(controller.inboxFilter, restored.inboxFilter)
        controller.accountScope = .all
        controller.resetFilter()
        XCTAssertEqual(MessagesInboxController(defaults: defaults).inboxFilter, MessagesInboxFilter(isEnabled: true))
        controller.accountScope = .email
        controller.setFilterEnabled(true)
        XCTAssertFalse(controller.inboxFilter.unreadMail)
        XCTAssertFalse(controller.filter(for: MailSession.inbox).unreadWhatsApp)
        controller.accountScope = .all
        XCTAssertTrue(controller.filter(for: MailSession.inbox).unreadWhatsApp)
    }

    func testHistoryCombinesBothLanesWithoutApplyingFocusOrChangingMailHistory() throws {
        let controller = MessagesInboxController(defaults: nil)
        let read = MessagesChatSummary(jid: "2@g.us", title: "Notes", preview: "Read", lastDate: MailFixtureConversations.now,
                                      isUnread: false, isArchived: false, isGroup: true, isDraft: false)
        let feed = MockWhatsAppFeed(chats: [chat(1), read])
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed)
        let quiet = MailConversationID.whatsApp(account: try XCTUnwrap(feed.ownerAccount), chat: read.jid)
        controller.move(quiet, to: .secondary)
        var inbox: MailListSnapshot?
        var history: MailListSnapshot?
        var mail: MailListSnapshot?
        let tokens = [
            source.observeList(MailSession.inbox, limit: 200) { inbox = $0 },
            source.observeList(MessagesFolder.history.destination, limit: 200) { history = $0 },
            source.observeList(MailScope(place: .mailbox(.all)), limit: 200) { mail = $0 }
        ]
        defer { tokens.forEach { $0.cancel() } }
        XCTAssertEqual(inbox?.rows.filter(\.id.isWhatsApp).map(\.id.thread), ["1@g.us"])
        XCTAssertEqual(history?.rows.filter(\.id.isWhatsApp).count, 2)
        XCTAssertEqual(history?.rows.filter { !$0.id.isWhatsApp }.map(\.id), mail?.rows.map(\.id))
        XCTAssertFalse(try XCTUnwrap(mail).rows.isEmpty)
        controller.lane = .secondary
        XCTAssertEqual(inbox?.rows.map(\.id), [quiet])
        XCTAssertEqual(history?.rows.filter(\.id.isWhatsApp).count, 2)
        feed.chatSummaries = [chat(1), chat(2)]
        controller.lane = .main
        XCTAssertFalse(try XCTUnwrap(inbox).rows.contains { $0.id == quiet })
        controller.accountScope = .whatsApp
        XCTAssertEqual(history?.rows.count, 2)
        controller.accountScope = .email
        XCTAssertEqual(history?.rows.map(\.id), mail?.rows.map(\.id))
    }

    func testDirectLinkTransitionPreservesLinkingUntilMarkerExistsAndResumesOfflineSessions() {
        let raceBeforeMarker = WhatsAppDirectLinkTransition.evaluate(
            linked: true,
            online: false,
            phase: "connecting",
            hasSavedSession: false,
            wasDirectLinking: true,
            allowResume: false
        )
        XCTAssertEqual(
            raceBeforeMarker,
            WhatsAppDirectLinkTransition(
                keepDirectLinking: true,
                endBackgroundTask: false,
                shouldResume: false,
                shouldAdoptStatus: true
            )
        )

        let completedWithMarker = WhatsAppDirectLinkTransition.evaluate(
            linked: true,
            online: true,
            phase: "online",
            hasSavedSession: true,
            wasDirectLinking: true,
            allowResume: false
        )
        XCTAssertEqual(
            completedWithMarker,
            WhatsAppDirectLinkTransition(
                keepDirectLinking: false,
                endBackgroundTask: true,
                shouldResume: false,
                shouldAdoptStatus: true
            )
        )

        let droppedAfterLinkWithoutMarker = WhatsAppDirectLinkTransition.evaluate(
            linked: true,
            online: false,
            phase: "failed",
            hasSavedSession: false,
            wasDirectLinking: false,
            allowResume: true
        )
        XCTAssertEqual(
            droppedAfterLinkWithoutMarker,
            WhatsAppDirectLinkTransition(
                keepDirectLinking: false,
                endBackgroundTask: false,
                shouldResume: true,
                shouldAdoptStatus: true
            )
        )

        let failedUnlinked = WhatsAppDirectLinkTransition.evaluate(
            linked: false,
            online: false,
            phase: "failed",
            hasSavedSession: false,
            wasDirectLinking: true,
            allowResume: true
        )
        XCTAssertEqual(
            failedUnlinked,
            WhatsAppDirectLinkTransition(
                keepDirectLinking: false,
                endBackgroundTask: true,
                shouldResume: false,
                shouldAdoptStatus: false
            )
        )

        let unauthedStoreProbe = WhatsAppDirectLinkTransition.evaluate(
            linked: false,
            online: false,
            phase: "",
            hasSavedSession: false,
            wasDirectLinking: false,
            allowResume: true
        )
        XCTAssertEqual(
            unauthedStoreProbe,
            WhatsAppDirectLinkTransition(
                keepDirectLinking: false,
                endBackgroundTask: false,
                shouldResume: false,
                shouldAdoptStatus: false
            )
        )
    }

    func testSlowDraftDiscardKeepsItsReceiptAndUndoAcrossUnrelatedListActions() async throws {
        let email = DelayedEmailArchiveSource(appliedThrough: 210)
        let source = MessagesCompositeSource(email: email, controller: MessagesInboxController(defaults: nil),
                                             whatsApp: MockWhatsAppFeed(chats: []), sortKeyScale: 1)
        let draft = await email.newDraft(.new(account: nil))
        var received: [MailReceipt] = []
        let observation = source.observeEvents { event in
            if case .applied(let receipt, _) = event { received.append(receipt) }
        }
        defer { withExtendedLifetime(observation) {} }
        let receipt = source.discard(MailDraftDiscard(viewed: draft))
        XCTAssertNil(receipt.count)
        let raw = try XCTUnwrap(email.appliedSequences.last)
        for _ in 0...MailUndoStack.depth * 2 {
            _ = source.apply(.read(true), to: .conversations([draft.conversation]))
        }
        email.emitApplied(sequence: raw)
        XCTAssertEqual(received, [receipt])
        XCTAssertNotEqual(source.undo(receipt).sequence, 0)
    }

    func testUndoRestoresTheRowBeforeRefreshWhenTheMailStoreHasPriorActions() throws {
        let email = DelayedEmailArchiveSource(appliedThrough: 210)
        let feed = MockWhatsAppFeed(chats: [])
        let controller = MessagesInboxController(defaults: nil)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1)
        let session = MailSession(source: source, now: MailFixtureConversations.now, deviceName: "Phone", present: { _, _ in })
        session.enter()
        defer { session.leave() }
        let row = try XCTUnwrap(session.model.rows.first)
        session.act(.done)
        let sequence = try XCTUnwrap(email.appliedSequences.last)
        email.emitApplied(sequence: sequence)
        email.deliverSnapshot(appliedThrough: sequence, archived: [row.id])
        XCTAssertFalse(session.feed.shown.rows.contains { $0.id == row.id })
        session.undoTop()
        XCTAssertEqual(session.feed.shown.rows.first?.id, row.id)
        feed.publishChange()
        XCTAssertEqual(session.feed.shown.rows.first?.id, row.id)
        email.deliverSnapshot(appliedThrough: sequence, archived: [row.id])
        XCTAssertEqual(session.feed.shown.rows.first?.id, row.id)
        email.deliverSnapshot(appliedThrough: sequence + 1, archived: [])
        XCTAssertEqual(session.feed.shown.rows.filter { $0.id == row.id }.count, 1)
    }

    func testRapidEmailArchivesNeverResurrectArchivedRowsFromStaleSnapshots() throws {
        let email = DelayedEmailArchiveSource()
        let oldChat = MessagesChatSummary(
            jid: "99@g.us",
            title: "Notes",
            preview: "Review",
            lastDate: MailFixtureConversations.now.addingTimeInterval(-86_400 * 30),
            isUnread: true,
            isArchived: false,
            isGroup: true,
            isDraft: false
        )
        let feed = MockWhatsAppFeed(chats: [oldChat])
        let controller = MessagesInboxController(defaults: nil)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1)
        let session = MailSession(source: source, now: MailFixtureConversations.now, deviceName: "Phone", present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let ids = session.model.rows.prefix(4).map(\.id)
        XCTAssertEqual(ids.count, 4)
        XCTAssertFalse(ids[0].isWhatsApp)
        XCTAssertFalse(ids[1].isWhatsApp)
        XCTAssertFalse(ids[2].isWhatsApp)
        let rowA = ids[0], rowB = ids[1], rowC = ids[2]

        session.open(rowA)
        XCTAssertEqual(session.navigation.reader?.id, rowA)

        session.act(.done)
        XCTAssertEqual(session.navigation.reader?.id, rowB)
        XCTAssertFalse(session.model.rows.contains { $0.id == rowA })

        session.act(.done)
        XCTAssertEqual(session.navigation.reader?.id, rowC)
        XCTAssertFalse(session.model.rows.contains { $0.id == rowA })
        XCTAssertFalse(session.model.rows.contains { $0.id == rowB })
        XCTAssertEqual(email.appliedSequences, [1, 2])

        email.emitApplied(sequence: 1)
        email.emitApplied(sequence: 2)

        feed.publishChange()
        XCTAssertFalse(session.model.rows.contains { $0.id == rowA }, "WhatsApp republish must not resurrect rowA from seq-0 email snapshot")
        XCTAssertFalse(session.model.rows.contains { $0.id == rowB }, "WhatsApp republish must not resurrect rowB from seq-0 email snapshot")
        XCTAssertEqual(session.navigation.reader?.id, rowC)

        email.deliverSnapshot(appliedThrough: 1, archived: [rowA])
        XCTAssertFalse(session.model.rows.contains { $0.id == rowB }, "Stale seq-1 email snapshot must not resurrect rowB before seq-2 settles")
        XCTAssertEqual(session.navigation.reader?.id, rowC)

        email.deliverSnapshot(appliedThrough: 2, archived: [rowA, rowB])
        XCTAssertFalse(session.model.rows.contains { $0.id == rowA })
        XCTAssertFalse(session.model.rows.contains { $0.id == rowB })
        XCTAssertEqual(session.model.rows.first(where: { !$0.id.isWhatsApp })?.id, rowC)
        XCTAssertEqual(session.navigation.reader?.id, rowC)
    }

    func testCommandStateUpdatesWhenSwitchingBetweenWhatsAppAndEmailInPane() async throws {
        let now = MailFixtureConversations.now
        let wa1Chat = MessagesChatSummary(
            jid: "11@g.us", title: "WA One", preview: "First",
            lastDate: now.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: true, isDraft: false
        )
        let wa2Chat = MessagesChatSummary(
            jid: "12@g.us", title: "WA Two", preview: "Second",
            lastDate: now.addingTimeInterval(500), isUnread: false, isArchived: false, isGroup: true, isDraft: false
        )
        let archivedSearchChat = MessagesChatSummary(
            jid: "13@g.us", title: "WA Archived", preview: "Findme",
            lastDate: now.addingTimeInterval(-100), isUnread: false, isArchived: true, isGroup: true, isDraft: false
        )
        let feed = MockWhatsAppFeed(chats: [wa1Chat, wa2Chat])
        feed.searchResults = [archivedSearchChat]
        let email = MailFixtureSource()
        let controller = MessagesInboxController(defaults: nil)
        controller.setFilterEnabled(false)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, now: { now })
        let session = MailSession(
            source: source, now: now, deviceName: "Mac",
            timers: MailTimers { _, _ in {} },
            supportsAction: { $0.isIntegratedGmailAction },
            allowsTarget: { [weak feed] target in target.containsWhatsApp ? (feed?.isLinked == true) : true },
            present: { _, _ in }
        )
        session.enter()
        defer { session.leave() }

        let wa1 = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "11@g.us")
        let wa2 = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "12@g.us")
        let emailID = MailConversationID(account: MailFixtureConversations.account, thread: "q3")
        session.setPaneVisible(true)
        XCTAssertEqual(session.commands.snapshot.paneWhatsAppID, wa1)
        XCTAssertTrue(session.commands.snapshot.targetIsWhatsApp)
        XCTAssertFalse(session.commands.snapshot.canToggleStar)
        XCTAssertFalse(session.commands.snapshot.paneArchiveArchived)
        XCTAssertTrue(session.commands.snapshot.canPaneArchive)

        session.select(wa2)
        XCTAssertEqual(session.commands.snapshot.paneWhatsAppID, wa2)
        XCTAssertTrue(session.commands.snapshot.targetIsWhatsApp)
        XCTAssertTrue(session.commands.snapshot.canPaneArchive)

        session.select(emailID)
        XCTAssertNil(session.commands.snapshot.paneWhatsAppID)
        XCTAssertTrue(session.commands.snapshot.paneHasReader)
        XCTAssertFalse(session.commands.snapshot.targetIsWhatsApp)
        XCTAssertTrue(session.commands.snapshot.canToggleStar)
        XCTAssertTrue(session.commands.snapshot.canArchive)

        session.select(wa1)
        XCTAssertEqual(session.commands.snapshot.paneWhatsAppID, wa1)
        XCTAssertFalse(session.commands.snapshot.canToggleStar)
        XCTAssertTrue(session.commands.snapshot.canPaneArchive)

        let waArchived = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "13@g.us")
        let searchLoaded = expectation(description: "Archived WhatsApp search row arrives")
        session.switchTo(MailScope(place: .search("WA Archived")))
        var searchFulfilled = false
        let searchObs = session.feed.$shown.sink { shown in
            if !searchFulfilled, shown.rows.contains(where: { $0.id == waArchived }) {
                searchFulfilled = true
                searchLoaded.fulfill()
            }
        }
        await fulfillment(of: [searchLoaded], timeout: 2)
        searchObs.cancel()
        session.select(waArchived)
        XCTAssertEqual(session.commands.snapshot.paneWhatsAppID, waArchived)
        XCTAssertTrue(session.commands.snapshot.paneArchiveArchived)
        XCTAssertTrue(session.commands.snapshot.archiveArchived)
        XCTAssertTrue(session.commands.snapshot.canPaneArchive)
    }

    func testUnreadWhatsAppFilterReadsOnlyTheChatChosenAndNeverCascades() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let now = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { now })
        let feed = MockWhatsAppFeed(chats: [chat(1), chat(2), chat(3)])
        let controller = MessagesInboxController(defaults: defaults)
        controller.accountScope = .whatsApp
        controller.setFilterUnreadWhatsApp(true)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { now })
        let session = MailSession(
            source: source, now: now, deviceName: "Test", defaults: defaults,
            timers: MailTimers { _, _ in {} }, clock: { now },
            supportsAction: { $0.isIntegratedGmailAction }, present: { _, _ in })
        session.enter()
        defer { session.leave() }
        session.setPaneVisible(true)
        func id(_ number: Int) -> MailConversationID { .whatsApp(account: "1@s.whatsapp.net", chat: "\(number)@g.us") }
        func markReadAtWhatsApp(_ number: Int) {
            feed.chatSummaries = feed.chatSummaries.map { existing in
                guard existing.jid == "\(number)@g.us" else { return existing }
                return MessagesChatSummary(jid: existing.jid, title: existing.title, preview: existing.preview,
                                           lastDate: existing.lastDate, isUnread: false, isArchived: false,
                                           isGroup: existing.isGroup, isDraft: existing.isDraft)
            }
        }
        XCTAssertEqual(session.model.rows.map(\.id), [id(1), id(2), id(3)])

        XCTAssertEqual(session.pane.whatsAppID, id(1))
        XCTAssertFalse(session.pane.readsWhatsApp, "The chat shown on arrival was not chosen")

        session.select(id(1))
        XCTAssertTrue(session.pane.readsWhatsApp)
        session.noteConversationBeingRead(id(1))
        markReadAtWhatsApp(1)
        session.send(.idle)
        XCTAssertEqual(session.model.cursor, id(1), "The chat being read stays although the poll saw it read first")
        XCTAssertTrue(session.model.isDimmed(id(1)))
        XCTAssertEqual(session.pane.whatsAppID, id(1))
        session.noteConversationRead(id(1))
        XCTAssertEqual(session.model.rows.map(\.id), [id(1), id(2), id(3)])
        XCTAssertEqual(session.model.rows.map(\.isUnread), [false, true, true])

        session.select(id(2))
        XCTAssertEqual(session.model.rows.map(\.id), [id(2), id(3)], "Leaving the row reapplies the filter")
        XCTAssertTrue(session.pane.readsWhatsApp)
        markReadAtWhatsApp(2)
        session.send(.idle)
        XCTAssertEqual(session.model.rows.map(\.id), [id(3)])
        XCTAssertEqual(session.pane.whatsAppID, id(3))
        XCTAssertFalse(session.pane.readsWhatsApp, "Landing on a chat because another left does not read it")
        XCTAssertEqual(session.model.rows.first?.isUnread, true)

        session.select(id(3))
        XCTAssertTrue(session.pane.readsWhatsApp, "Choosing the chat it landed on reads it")
        XCTAssertTrue(feed.readCalls.isEmpty)
    }

    func testAnAnswerReportedFromTheReaderKeepsTheChatOpenAndListedUntilThePersonMovesOn() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let now = MailFixtureConversations.now
        let email = MailFixtureSource(clock: { now })
        let feed = MockWhatsAppFeed(chats: [chat(1), chat(2), chat(3)])
        let controller = MessagesInboxController(defaults: defaults)
        controller.accountScope = .whatsApp
        controller.setFilterUnreadWhatsApp(true)
        let source = MessagesCompositeSource(email: email, controller: controller, whatsApp: feed, sortKeyScale: 1, now: { now })
        let session = MailSession(
            source: source, now: now, deviceName: "Test", defaults: defaults,
            timers: MailTimers { _, _ in {} }, clock: { now },
            supportsAction: { $0.isIntegratedGmailAction }, present: { _, _ in })
        session.enter()
        defer { session.leave() }
        session.setPaneVisible(true)
        func id(_ number: Int) -> MailConversationID { .whatsApp(account: "1@s.whatsapp.net", chat: "\(number)@g.us") }
        func answer(_ number: Int, at minute: Double) {
            session.noteConversationBeingRead(id(number))
            feed.chatSummaries = feed.chatSummaries.map { existing in
                guard existing.jid == "\(number)@g.us" else { return existing }
                return MessagesChatSummary(jid: existing.jid, title: existing.title, preview: "You: On my way",
                                           lastDate: now.addingTimeInterval(minute * 60), isUnread: false, isArchived: false,
                                           isGroup: existing.isGroup, isDraft: existing.isDraft)
            }
        }

        XCTAssertEqual(session.pane.whatsAppID, id(1))
        XCTAssertFalse(session.pane.readsWhatsApp, "The chat shown on arrival was not chosen")
        answer(1, at: 20)
        for _ in 0..<3 { session.send(.idle) }
        XCTAssertEqual(session.model.cursor, id(1), "Answering the chat shown on arrival holds it")
        XCTAssertEqual(session.pane.whatsAppID, id(1))
        XCTAssertEqual(session.model.rows.map(\.id), [id(1), id(2), id(3)])
        XCTAssertTrue(session.model.isDimmed(id(1)))

        session.select(id(2))
        XCTAssertEqual(session.model.rows.map(\.id), [id(2), id(3)], "Moving on reapplies the filter")
        answer(2, at: 30)
        for _ in 0..<3 { session.send(.idle) }
        XCTAssertEqual(session.model.cursor, id(2), "Answering a chosen chat holds it")
        XCTAssertEqual(session.pane.whatsAppID, id(2))
        XCTAssertEqual(session.model.rows.map(\.id), [id(2), id(3)])
        XCTAssertTrue(session.pane.readsWhatsApp)

        session.select(id(3))
        XCTAssertEqual(session.model.rows.map(\.id), [id(3)], "Moving on reapplies the filter")
        XCTAssertEqual(session.pane.whatsAppID, id(3))
        XCTAssertTrue(feed.readCalls.isEmpty)
    }

    func testWhatsAppArchiveThenUndoSurvivesStalePreArchivePoll() async throws {
        let now = MailFixtureConversations.now
        let feed = MockWhatsAppFeed(chats: [MessagesChatSummary(
            jid: "1@g.us", title: "Notes", preview: "Review",
            lastDate: now.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: true, isDraft: false
        )])
        var archiveStarted = false
        var archiveContinuation: CheckedContinuation<Void, Error>?
        var undoStarted = false
        var undoContinuation: CheckedContinuation<Void, Error>?
        let archiveEntered = expectation(description: "Archive entered")
        let undoEntered = expectation(description: "Undo entered")
        feed.onSetArchived = { archived, _ in
            if archived {
                archiveStarted = true
                archiveEntered.fulfill()
                try await withCheckedThrowingContinuation { archiveContinuation = $0 }
            } else {
                undoStarted = true
                undoEntered.fulfill()
                try await withCheckedThrowingContinuation { undoContinuation = $0 }
            }
        }

        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed, now: { now })
        let session = MailSession(source: source, now: now, deviceName: "Phone", present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        XCTAssertTrue(session.model.rows.contains { $0.id == waID })

        let archived = expectation(description: "Archive settled")
        let unarchived = expectation(description: "Undo settled")
        var settledCount = 0
        let events = source.observeEvents { event in
            if case .applied = event {
                settledCount += 1
                if settledCount == 1 { archived.fulfill() }
                if settledCount == 2 { unarchived.fulfill() }
            }
        }
        defer { events.cancel() }

        session.act(.done)
        XCTAssertFalse(session.model.rows.contains { $0.id == waID })

        session.undoTop()
        XCTAssertTrue(session.model.rows.contains { $0.id == waID })

        feed.publishChange()
        XCTAssertTrue(session.model.rows.contains { $0.id == waID }, "Pre-archive poll must not clear pending unarchive override")

        await fulfillment(of: [archiveEntered], timeout: 2)
        XCTAssertTrue(archiveStarted)
        archiveContinuation?.resume()
        archiveContinuation = nil
        await fulfillment(of: [archived], timeout: 2)

        XCTAssertEqual(feed.chatSummaries.first?.isArchived, true)
        XCTAssertTrue(session.model.rows.contains { $0.id == waID }, "Archive completion while undo is in flight must not vanish the restored chat")

        feed.publishChange()
        XCTAssertTrue(session.model.rows.contains { $0.id == waID })

        await fulfillment(of: [undoEntered], timeout: 2)
        XCTAssertTrue(undoStarted)
        undoContinuation?.resume()
        undoContinuation = nil
        await fulfillment(of: [unarchived], timeout: 2)

        XCTAssertEqual(feed.chatSummaries.first?.isArchived, false)
        XCTAssertTrue(session.model.rows.contains { $0.id == waID })
    }

    func testWhatsAppRapidReadToggleSurvivesStalePoll() async throws {
        let now = MailFixtureConversations.now
        let feed = MockWhatsAppFeed(chats: [MessagesChatSummary(
            jid: "1@g.us", title: "Notes", preview: "Review",
            lastDate: now.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: true, isDraft: false
        )])
        var readContinuation: CheckedContinuation<Void, Error>?
        var unreadContinuation: CheckedContinuation<Void, Error>?
        let readEntered = expectation(description: "Read entered")
        let unreadEntered = expectation(description: "Unread entered")
        feed.onSetRead = { isRead, _ in
            if isRead {
                readEntered.fulfill()
                try await withCheckedThrowingContinuation { readContinuation = $0 }
            } else {
                unreadEntered.fulfill()
                try await withCheckedThrowingContinuation { unreadContinuation = $0 }
            }
        }

        let controller = MessagesInboxController(defaults: nil)
        controller.setFilterEnabled(false)
        controller.accountScope = .whatsApp
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed, now: { now })
        let session = MailSession(source: source, now: now, deviceName: "Phone", present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let waID = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, true)

        let firstSettled = expectation(description: "First read settled")
        let secondSettled = expectation(description: "Second read settled")
        var settledCount = 0
        let events = source.observeEvents { event in
            if case .applied = event {
                settledCount += 1
                if settledCount == 1 { firstSettled.fulfill() }
                if settledCount == 2 { secondSettled.fulfill() }
            }
        }
        defer { events.cancel() }

        let firstReceipt = source.apply(.read(true), to: .conversations([waID]))
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, false)

        _ = source.apply(.read(false), to: .conversations([waID]))
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, true)
        XCTAssertGreaterThan(firstReceipt.sequence, 0)

        feed.publishChange()
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, true)

        await fulfillment(of: [readEntered], timeout: 2)
        readContinuation?.resume()
        readContinuation = nil
        await fulfillment(of: [firstSettled], timeout: 2)

        XCTAssertEqual(feed.chatSummaries.first?.isUnread, false)
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, true)

        await fulfillment(of: [unreadEntered], timeout: 2)
        unreadContinuation?.resume()
        unreadContinuation = nil
        await fulfillment(of: [secondSettled], timeout: 2)

        XCTAssertEqual(feed.chatSummaries.first?.isUnread, true)
        XCTAssertEqual(session.model.rows.first(where: { $0.id == waID })?.isUnread, true)
    }

    func testWhatsAppPartialPollAndStaleFailureDoNotClobberActiveOverrides() async throws {
        let now = MailFixtureConversations.now
        let c1 = MessagesChatSummary(
            jid: "1@g.us", title: "One", preview: "First",
            lastDate: now.addingTimeInterval(600), isUnread: true, isArchived: false, isGroup: true, isDraft: false
        )
        let c2 = MessagesChatSummary(
            jid: "2@g.us", title: "Two", preview: "Second",
            lastDate: now.addingTimeInterval(500), isUnread: true, isArchived: false, isGroup: true, isDraft: false
        )
        let feed = MockWhatsAppFeed(chats: [c1, c2])
        var continuations: [(Bool, String, CheckedContinuation<Void, Error>)] = []
        feed.onSetArchived = { archived, jid in
            try await withCheckedThrowingContinuation { continuations.append((archived, jid, $0)) }
        }

        let controller = MessagesInboxController(defaults: nil)
        controller.accountScope = .whatsApp
        let source = MessagesCompositeSource(email: MailFixtureSource(), controller: controller, whatsApp: feed, now: { now })
        let session = MailSession(source: source, now: now, deviceName: "Phone", present: { _, _ in })
        session.enter()
        defer { session.leave() }

        let wa1 = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "1@g.us")
        let wa2 = MailConversationID.whatsApp(account: "1@s.whatsapp.net", chat: "2@g.us")

        _ = source.apply(.done, to: .conversations([wa1]))
        XCTAssertFalse(session.model.rows.contains { $0.id == wa1 })

        feed.chatSummaries = [c2]
        feed.chatSummaries = [c1, c2]
        XCTAssertFalse(session.model.rows.contains { $0.id == wa1 }, "Partial poll omitting chat 1 must not clear its unsettled archive override")

        let receipt2 = source.apply(.done, to: .conversations([wa2]))
        _ = source.undo(receipt2)

        for _ in 0..<20 where continuations.isEmpty { await Task.yield() }
        continuations.removeFirst().2.resume()
        for _ in 0..<20 where continuations.isEmpty { await Task.yield() }
        let failed = expectation(description: "Archive failed")
        let recovered = expectation(description: "Unarchive succeeded")
        let events = source.observeEvents { event in
            switch event {
            case .notSaved: failed.fulfill()
            case .applied: recovered.fulfill()
            default: break
            }
        }
        defer { events.cancel() }

        continuations.removeFirst().2.resume(throwing: MockFeedError.unavailable)
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertTrue(session.model.rows.contains { $0.id == wa2 }, "Older failing mutation must not clear newer override for the same chat")

        for _ in 0..<20 where continuations.isEmpty { await Task.yield() }
        continuations.removeFirst().2.resume()
        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertTrue(session.model.rows.contains { $0.id == wa2 })
    }
}

@MainActor
private final class DelayedEmailArchiveSource: MailSource {
    private let backing = MailFixtureSource(samples: Array(MailFixtureConversations.threads().prefix(5)), defaults: nil)
    private let baseSnapshot: MailListSnapshot
    private var listObservers: [UUID: (scope: MailScope, callback: @MainActor (MailListSnapshot) -> Void)] = [:]
    private var eventObservers: [UUID: @MainActor (MailEvent) -> Void] = [:]
    private var nextSequence: UInt64 = 0
    private(set) var appliedSequences: [UInt64] = []

    func newDraft(_ kind: MailDraftKind) async -> MailDraft { await backing.newDraft(kind) }
    func discard(_ request: MailDraftDiscard) -> MailReceipt {
        nextSequence += 1
        appliedSequences.append(nextSequence)
        return MailReceipt(sequence: nextSequence, count: nil)
    }

    init(appliedThrough: UInt64 = 0) {
        nextSequence = appliedThrough
        var initial = backing.cachedFirstPage(MailSession.inbox)!
        initial.appliedThrough = appliedThrough
        self.baseSnapshot = initial
    }

    var accounts: [MailAccount] { backing.accounts }
    var canCompose: Bool { backing.canCompose }
    var supportsScheduledSend: Bool { false }
    var supportsAccountSwitching: Bool { false }
    var supportsSenderBlocking: Bool { false }
    var status: MailStatus { backing.status }
    var badges: MailBadges { backing.badges }
    func activate() {}
    func setVisible(_ visible: Bool) {}
    func onScreen(_ ids: [MailConversationID]) {}
    func wants(_ ids: [MailConversationID]) {}
    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot? {
        scope == MailSession.inbox ? baseSnapshot : nil
    }
    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation {
        backing.observeAccounts(onChange)
    }
    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
        backing.observePlaces(onChange)
    }
    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        let token = UUID()
        listObservers[token] = (scope, onChange)
        if scope == MailSession.inbox { onChange(baseSnapshot) }
        return MailObservation { [weak self] in
            Task { @MainActor [weak self] in self?.listObservers[token] = nil }
        }
    }
    func observeConversation(_ id: MailConversationID,
                             _ onChange: @escaping @MainActor (MailConversation?) -> Void) -> MailObservation {
        backing.observeConversation(id, onChange)
    }
    func conversation(_ id: MailConversationID) async -> MailConversation? { await backing.conversation(id) }
    func cachedConversation(_ id: MailConversationID) async -> MailConversation? { await backing.cachedConversation(id) }
    func body(_ id: MailMessageID) async -> MailBody { await backing.body(id) }
    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation {
        let token = UUID()
        eventObservers[token] = onEvent
        return MailObservation { [weak self] in
            Task { @MainActor [weak self] in self?.eventObservers[token] = nil }
        }
    }
    @discardableResult
    func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt {
        nextSequence += 1
        appliedSequences.append(nextSequence)
        return MailReceipt(sequence: nextSequence, count: 1)
    }
    func undo(_ receipt: MailReceipt) -> MailReceipt {
        guard appliedSequences.contains(receipt.sequence) else { return MailReceipt(sequence: 0, count: 0) }
        nextSequence += 1
        return MailReceipt(sequence: nextSequence, count: receipt.count)
    }
    func emitApplied(sequence: UInt64) {
        let event = MailEvent.applied(MailReceipt(sequence: sequence, count: 1), count: 1)
        for observer in Array(eventObservers.values) { observer(event) }
    }
    func deliverSnapshot(appliedThrough: UInt64, archived: Set<MailConversationID>) {
        var snapshot = baseSnapshot
        snapshot.rows = baseSnapshot.rows.filter { !archived.contains($0.id) }
        snapshot.total = MailCount(value: snapshot.rows.count, isAtLeast: false)
        snapshot.appliedThrough = appliedThrough
        for entry in Array(listObservers.values) where entry.scope == MailSession.inbox {
            entry.callback(snapshot)
        }
    }
}
#endif
