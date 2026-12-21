#if DEBUG || MAIL_FIXTURES
import XCTest
import Combine

@MainActor
final class MailSessionTests: XCTestCase {

    private let account = MailFixtureConversations.account

    private func id(_ key: String) -> MailConversationID {
        MailConversationID(account: account, thread: key)
    }

    @MainActor private final class RefreshLog {
        var events: [String] = []
        var mailCalls = 0
    }

    func testPullToRefreshFetchesMailAndWhatsAppAtTheSameTime() async throws {
        let h = Harness(), log = RefreshLog()
        h.source.onRefreshNow = {
            log.mailCalls += 1
            log.events.append("mail started")
            try? await Task.sleep(for: .milliseconds(150))
            log.events.append("mail finished")
            return true
        }
        h.session.refreshWhatsApp = {
            log.events.append("whatsApp started")
            try? await Task.sleep(for: .milliseconds(150))
            log.events.append("whatsApp finished")
            return .done
        }
        let pulled = await h.session.refreshNow()
        let report = try XCTUnwrap(pulled)
        XCTAssertEqual(report.mail, .done)
        XCTAssertEqual(report.whatsApp, .done)
        XCTAssertEqual(Set(log.events.prefix(2)), ["mail started", "whatsApp started"])
        XCTAssertEqual(Set(log.events.suffix(2)), ["mail finished", "whatsApp finished"])
        XCTAssertLessThan(report.milliseconds, 2_000)
        XCTAssertEqual(report.journal, "mail=done whatsapp=done ms=\(report.milliseconds)")
        XCTAssertFalse(h.session.isRefreshing)
    }

    func testPullToRefreshEndsAtTheCapWhenAFetchHangs() async throws {
        let h = Harness()
        h.source.onRefreshNow = { true }
        h.session.refreshWhatsApp = {
            try? await Task.sleep(for: .seconds(30))
            return .done
        }
        let started = ContinuousClock.now
        let pulled = await h.session.refreshNow(cap: .milliseconds(200))
        let report = try XCTUnwrap(pulled)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        XCTAssertEqual(report.mail, .done)
        XCTAssertEqual(report.whatsApp, .late)
        XCTAssertFalse(h.session.isRefreshing)
    }

    func testPullToRefreshEndsWhenOfflineAndWithoutWhatsApp() async throws {
        let h = Harness()
        h.source.onRefreshNow = { false }
        let pulled = await h.session.refreshNow()
        let report = try XCTUnwrap(pulled)
        XCTAssertEqual(report.mail, .failed)
        XCTAssertEqual(report.whatsApp, .off)
        h.session.refreshWhatsApp = { .failed }
        let pulledAgain = await h.session.refreshNow()
        let failed = try XCTUnwrap(pulledAgain)
        XCTAssertEqual(failed.whatsApp, .failed)
    }

    func testASecondPullDuringARefreshIsIgnored() async throws {
        let h = Harness(), log = RefreshLog()
        h.source.onRefreshNow = {
            log.mailCalls += 1
            try? await Task.sleep(for: .milliseconds(300))
            return true
        }
        let first = Task { await h.session.refreshNow() }
        while !h.session.isRefreshing { await Task.yield() }
        let second = await h.session.refreshNow()
        XCTAssertNil(second)
        let firstReport = await first.value
        XCTAssertEqual(firstReport?.mail, .done)
        XCTAssertEqual(log.mailCalls, 1)
        let third = await h.session.refreshNow()
        XCTAssertNotNil(third)
        XCTAssertEqual(log.mailCalls, 2)
    }

    func testBlockingSenderAdvancesTheOpenConversationThroughSpamTriage() async throws {
        let h = Harness()
        let first = h.model.rows[0].id, next = h.model.rows[1].id
        h.session.open(first)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        let saved = expectation(description: "Sender policy saved")
        var spamTarget: MailTarget?
        h.source.onApply = { change, target in if change == .spam { spamTarget = target } }
        let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(h.session.openConversation, next)
        XCTAssertEqual(h.model.cursor, next)
        XCTAssertNotNil(h.toastUndo, "The accompanying Spam action uses ordinary undo handling")
        XCTAssertEqual(spamTarget, .message(message.id), "Blocking must not widen to the entire thread")
        XCTAssertTrue(h.press("z"))
        XCTAssertEqual(h.session.openConversation, first)
        XCTAssertTrue(status.blocked, "Undoing this message's Spam action does not unblock future mail")
    }

    func testDomainBlockKeepsTheSenderRuleSeparate() async throws {
        let h = Harness()
        h.session.open(try XCTUnwrap(h.model.rows.first).id)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        let domain = try XCTUnwrap(MailSenderPolicyTarget.domainKey(for: message.senderAddress))
        let sender = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: domain)
        let saved = expectation(description: "Domain policy saved")
        let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message, sender: domain)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertTrue(status.blocked)
        XCTAssertFalse(sender.blocked)
    }

    func testBlockingSenderInTheReadingPaneAdvancesItsCursor() async throws {
        let h = Harness()
        let first = h.model.rows[0].id, next = h.model.rows[1].id
        h.session.send(.place(first))
        h.session.setPaneVisible(true)
        let message = try XCTUnwrap(h.session.pane.reader?.messages.first)
        let saved = expectation(description: "Pane sender policy saved")
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(h.model.cursor, next)
        XCTAssertNotNil(h.toastUndo)
        XCTAssertNil(h.session.navigation.reader, "Keep the side-by-side layout")
    }

    func testBlockingTheLastConversationReturnsToTheList() async throws {
        let h = Harness()
        h.session.open(try XCTUnwrap(h.model.rows.last).id)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        let saved = expectation(description: "Last sender policy saved")
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertNil(h.session.openConversation)
        XCTAssertNil(h.session.navigation.reader)
    }

    func testFailedSenderBlockKeepsTheReaderAndDoesNotMoveMail() async throws {
        let h = Harness()
        let first = h.model.rows[0].id
        h.session.open(first)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        h.source.beforeSenderBlock = { throw MailSenderPolicyError.unavailable }
        var applied = false
        h.source.onApply = { _, _ in applied = true }
        let failed = expectation(description: "Sender policy failure shown")
        let observation = h.session.navigation.$senderBlockFailed.filter { $0 }.prefix(1).sink { _ in failed.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message)
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(h.session.openConversation, first)
        XCTAssertFalse(applied)
    }

    func testBlockWithFailedSpamPersistenceKeepsTheMessageAndShowsFailure() async throws {
        let h = Harness()
        let first = h.model.rows[0].id, next = h.model.rows[1].id
        h.session.open(first)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        h.source.nextApplyFailure = .diskFull
        let saved = expectation(description: "Sender policy saved before failed message move")
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        h.session.changeSenderBlock(true, message: message)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(h.session.openConversation, next)
        XCTAssertTrue(h.model.rows.contains { $0.id == first })
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertEqual(h.toasts.last, MailToastText.notSaved(on: "Mac", problem: .diskFull))
        XCTAssertTrue(status.blocked)
    }

    func testDelayedBlockDoesNotAdvanceAChangedReaderOrMailbox() async throws {
        for changeMailbox in [false, true] {
            let h = Harness()
            let first = h.model.rows[0].id, next = h.model.rows[1].id
            h.session.open(first)
            let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
            let requested = expectation(description: "Waiting for sender policy")
            var resume: CheckedContinuation<Void, Error>?
            h.source.beforeSenderBlock = {
                try await withCheckedThrowingContinuation { resume = $0; requested.fulfill() }
            }
            let saved = expectation(description: "Delayed sender policy saved")
            let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
            let observation = status.$blocked.filter { $0 }.prefix(1).sink { _ in saved.fulfill() }
            h.session.changeSenderBlock(true, message: message)
            await fulfillment(of: [requested], timeout: 3)
            XCTAssertEqual(h.session.openConversation, first, "Do not navigate before the rule is saved")
            if changeMailbox { h.session.show(.all) }
            h.session.open(changeMailbox ? first : next)
            resume?.resume()
            await fulfillment(of: [saved], timeout: 3)
            observation.cancel()
            XCTAssertEqual(h.session.openConversation, changeMailbox ? first : next)
        }
    }

    func testUnblockingSenderLeavesTheOpenConversationInPlace() async throws {
        let h = Harness()
        let first = h.model.rows[0].id
        h.session.open(first)
        let message = try XCTUnwrap(h.session.navigation.reader?.messages.first)
        let status = h.source.senderPolicyStatus(account: message.id.account, sender: message.senderAddress)
        status.blocked = true; status.desiredBlocked = true
        let saved = expectation(description: "Sender unblocked")
        let observation = status.$blocked.filter { !$0 }.prefix(1).sink { _ in saved.fulfill() }
        defer { observation.cancel() }
        var applied = false
        h.source.onApply = { _, _ in applied = true }
        h.session.changeSenderBlock(false, message: message)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(h.session.openConversation, first)
        XCTAssertFalse(applied)
    }

    @MainActor
    private final class Harness {
        let source = MailFixtureSource()
        var toasts: [MailToast] = []
        var dismissals = 0
        var toastUndo: (@MainActor () -> Void)?
        var timers: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []
        var session: MailSession!

        init() {
            session = MailSession(
                source: source, now: source.now, deviceName: "Mac",
                timers: MailTimers { [unowned self] delay, work in
                    self.timers.append((delay, work, false))
                    let index = self.timers.count - 1
                    return { self.timers[index].cancelled = true }
                },
                clock: { MailFixtureConversations.now },
                dismissToast: { [unowned self] in self.dismissals += 1 },
                present: { [unowned self] toast, undo in
                    self.toasts.append(toast)
                    self.toastUndo = undo
                })
            session.enter()
        }

        var model: MailListModel { session.model }
        var shown: [String] { model.rows.map(\.id.thread) }
        var cursor: String? { model.cursor?.thread }
        var open: String? { session.openConversation?.thread }

        func press(_ key: Character, shift: Bool = false, repeating: Bool = false) -> Bool {
            session.handle(.character(key), shift: shift, isRepeat: repeating)
        }

        func fire(after delay: TimeInterval) {
            guard let index = timers.firstIndex(where: { $0.delay == delay && !$0.cancelled }) else { return }
            timers[index].cancelled = true
            timers[index].work()
        }
    }

    func testReadOnlyIntegrationNeverOptimisticallyChangesOrCreatesDraft() {
        let source = MailFixtureSource()
        var explanations = [MailToast]()
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
            timers: MailTimers { _, _ in {} }, allowsChanges: false,
            present: { toast, _ in explanations.append(toast) })
        session.enter()
        let rows = session.model.rows
        XCTAssertFalse(rows.isEmpty)
        session.send(.act(.done, on: rows.first!.id))
        XCTAssertEqual(session.model.rows, rows)
        session.compose(requestFocus: false)
        XCTAssertNil(session.composer)
        XCTAssertEqual(explanations.count, 2)
        session.leave()
    }

    func testLiveCapabilitiesAllowTriageAndSnoozeButNotMuteOrTheComposer() {
        let source = MailFixtureSource()
        var explanations: [MailToast] = []
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
            timers: MailTimers { _, _ in {} }, allowsChanges: true, allowsComposing: false,
            supportsAction: { $0.isIntegratedGmailAction },
            present: { toast, _ in explanations.append(toast) })
        session.enter()
        let first = session.model.rows[0]
        let before = first.isStarred
        session.act(.toggleStar, on: first.id)
        XCTAssertEqual(session.model.rows.first { $0.id == first.id }?.isStarred, !before)
        session.act(.snooze(until: source.now.addingTimeInterval(3600), ifNoReply: false), on: first.id)
        XCTAssertNil(session.model.rows.first { $0.id == first.id })
        let rows = session.model.rows
        session.act(.mute, on: rows[0].id)
        XCTAssertEqual(session.model.rows, rows, "mute is not built: nothing moves")
        session.compose(requestFocus: false)
        session.reply(.reply)
        XCTAssertNil(session.composer)
        XCTAssertFalse(session.allowsComposing)
        XCTAssertFalse(session.canPerform(.mute))
        XCTAssertTrue(session.canPerform(.snooze(until: source.now, ifNoReply: false), on: rows[0].id))
        XCTAssertTrue(session.canPerform(.toggleRead, on: rows[0].id))
        XCTAssertGreaterThanOrEqual(explanations.count, 3)
        session.leave()
    }

    func testAccountRestrictionPreventsOptimisticAndDelayedReadChanges() {
        let source = MailFixtureSource()
        var explanations: [MailToast] = []
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
            timers: MailTimers { _, _ in {} }, allowsChanges: true, allowsComposing: false,
            allowsTarget: { _ in false }, targetRestriction: "Read only test account",
            present: { toast, _ in explanations.append(toast) })
        session.enter()
        let rows = session.model.rows
        let first = rows[0]
        session.act(.done, on: first.id)
        session.send(.readDelayElapsed(first.id))
        XCTAssertEqual(session.model.rows, rows)
        XCTAssertFalse(session.canPerform(.done, on: first.id))
        XCTAssertEqual(explanations.last?.text, "Read only test account")
        session.leave()
    }

    func testScrollingToLoadedBoundaryRequestsAndReceivesMoreRows() throws {
        let source = MailFixtureSource(samples: MailFixtureConversations.stress(days: 1), defaults: nil)
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, clock: { MailFixtureConversations.now },
                                  present: { _, _ in })
        session.enter()
        defer { session.leave() }
        let before = session.model.rows.count
        XCTAssertEqual(before, MailTuning.listStep)
        let anchor = try XCTUnwrap(session.model.rows.last)
        let viewport = MailViewport(firstRow: anchor.id, key: anchor.key, offset: 7)
        session.send(.scrolled(viewport))
        XCTAssertGreaterThan(session.model.limit, before, "The model requested another page")
        session.send(.idle)
        XCTAssertGreaterThan(session.model.rows.count, before,
                             "The session must carry the request to the source and receive older rows")
        XCTAssertEqual(session.model.viewport?.firstRow, anchor.id,
                       "Loading older mail must preserve the visible row")
        XCTAssertEqual(session.model.viewport?.offset, 7)
    }

    private func scrollThrough(_ session: MailSession, window: Int,
                               file: StaticString = #filePath, line: UInt = #line) -> [MailConversationID] {
        var seen: [MailConversationID] = []
        var seenSet = Set<MailConversationID>()
        for _ in 0..<2_000 {
            for row in session.model.rows where seenSet.insert(row.id).inserted { seen.append(row.id) }
            let rows = session.model.rows
            let at = max(0, rows.count - 12)
            let shown = MailViewport(firstRow: rows[at].id, key: rows[at].key, offset: 0, rowsOnScreen: 12)
            session.send(.scrolled(shown))
            XCTAssertTrue(session.model.rows.contains { $0.id == shown.firstRow },
                          "the row on screen stays", file: file, line: line)
            XCTAssertLessThanOrEqual(session.model.rows.count, window, "the window is bounded", file: file, line: line)
            if !session.feed.shown.hasMore, session.model.rows.count - 1 - at <= MailPaging.minimumLead { break }
        }
        for row in session.model.rows where seenSet.insert(row.id).inserted { seen.append(row.id) }
        return seen
    }

    func testScrollingWalksAWholeMailboxInABoundedWindowWithoutButtons() throws {
        let source = MailFixtureSource(samples: MailFixtureConversations.stress(days: 2), defaults: nil)
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
            timers: MailTimers { _, _ in {} }, windowRows: 500, present: { _, _ in })
        session.enter(); session.show(.all)
        defer { session.leave() }
        let newest = try XCTUnwrap(session.model.rows.first)
        let seen = scrollThrough(session, window: 500)
        XCTAssertEqual(seen.count, 4_000, "every conversation is reached by scrolling alone")
        XCTAssertEqual(Set(seen).count, seen.count)
        XCTAssertNotNil(session.model.windowBefore, "the window slid")
        XCTAssertEqual(session.feed.shown.paging, .end)
        XCTAssertNil(session.scope.before, "the place is the same place; only its window moved")

        for _ in 0..<2_000 where session.model.windowBefore != nil {
            let rows = session.model.rows
            let at = min(10, rows.count - 1)
            session.send(.scrolled(MailViewport(firstRow: rows[at].id, key: rows[at].key, offset: 0, rowsOnScreen: 12)))
            XCTAssertLessThanOrEqual(session.model.rows.count, 500)
        }
        XCTAssertNil(session.model.windowBefore)
        XCTAssertEqual(session.model.rows.first?.id, newest.id)
        weak var model = session.model
        session.show(.inbox); session.show(.all)
        XCTAssertTrue(model === session.model)
    }

    func testScrollingThroughSearchResultsLoadsTheirPagesAndASearchChangeStartsAgain() throws {
        let source = MailFixtureSource(samples: MailFixtureConversations.stress(days: 2), defaults: nil)
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
            timers: MailTimers { _, _ in {} }, windowRows: 500, present: { _, _ in })
        session.enter()
        defer { session.leave() }
        session.switchTo(MailScope(place: .search("Stress")))
        let first = try XCTUnwrap(session.model.rows.first)
        let seen = scrollThrough(session, window: 500)
        XCTAssertEqual(seen.count, 4_000, "every match is reached by scrolling alone")
        XCTAssertNotNil(session.model.windowBefore)
        let filtered = MailListModel.scope(toggling: .unread, in: session.scope)
        session.switchTo(filtered)
        XCTAssertNil(session.model.windowBefore, "a new search or filter starts at the newest")
        XCTAssertTrue(session.model.rows.allSatisfy(\.isUnread))
        session.switchTo(MailScope(place: .search("Stress")))
        XCTAssertEqual(session.model.rows.first?.id, first.id)
    }

    @MainActor
    private final class EdgeSource: MailSource {
        let scope = MailScope(place: .mailbox(.inbox))
        var held = 60
        let total = 260
        var asks = 0
        var failNext = false
        var failed = false
        private var observers: [UUID: (limit: Int, MailScope, @MainActor (MailListSnapshot) -> Void)] = [:]
        var activations = 0
        var visibility: [Bool] = []
        func activate() { activations += 1 }
        func setVisible(_ visible: Bool) { visibility.append(visible) }
        func observeList(_ scope: MailScope, limit: Int,
                         _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
            let token = UUID()
            observers[token] = (limit, scope, onChange)
            onChange(snapshot(scope, limit: limit))
            return MailObservation { [weak self] in
                MainActor.assumeIsolated { self?.observers[token] = nil }
            }
        }
        func askGmail(_ scope: MailScope) {
            asks += 1
            if failNext { failNext = false; failed = true } else { failed = false; held = min(total, held + 50) }
            for (limit, scope, callback) in observers.values { callback(snapshot(scope, limit: limit)) }
        }
        func snapshot(_ scope: MailScope, limit: Int) -> MailListSnapshot {
            let rows = (0..<held).map { TriageHarness.row("E\($0)", rank: $0) }
                .filter { row in scope.before.map { row.key < $0 } ?? true }
            let shown = Array(rows.prefix(limit))
            return MailListSnapshot(scope: scope, rows: shown, total: MailCount(value: held, isAtLeast: held < total),
                                    hasMore: shown.count < rows.count || held < total, stillLoading: 0,
                                    isRebuilding: false, remote: failed ? .failed : nil, coverage: nil, appliedThrough: 0)
        }
    }

    @MainActor func testOnlyVisibleMailWindowsOwnForegroundWork() {
        let source = EdgeSource()
        let session = MailSession(source: source, now: TriageHarness.now, deviceName: "Test",
                                  defaults: nil, present: { _, _ in })
        let first = UUID(), second = UUID()
        XCTAssertEqual(source.activations, 0)
        XCTAssertTrue(source.visibility.isEmpty)
        session.enter(screen: first)
        session.enter(screen: first)
        session.enter(screen: second)
        session.leave(screen: first)
        session.leave(screen: first)
        XCTAssertEqual(source.activations, 1)
        XCTAssertEqual(source.visibility, [true])
        session.leave(screen: second)
        session.enter(screen: first)
        session.leave(screen: first)
        XCTAssertEqual(source.activations, 1)
        XCTAssertEqual(source.visibility, [true, false, true, false])
    }

    func testTheEdgeIsAskedAheadOfTheScreenUntilItHasNoMoreAndRetryFollowsAFailure() throws {
        let source = EdgeSource()
        let session = MailSession(source: source, now: TriageHarness.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, present: { _, _ in })
        session.enter()
        defer { session.leave() }
        XCTAssertEqual(session.model.rows.count, 60)
        func scrollToEnd() {
            let rows = session.model.rows
            let at = max(0, rows.count - 10)
            session.send(.scrolled(MailViewport(firstRow: rows[at].id, key: rows[at].key, offset: 0, rowsOnScreen: 10)))
        }
        scrollToEnd()
        XCTAssertEqual(source.asks, 1, "the device had no more: the edge was asked, without a button")
        XCTAssertEqual(session.model.rows.count, 100)
        source.failNext = true
        scrollToEnd()
        XCTAssertEqual(session.feed.shown.paging, .failed)
        let asked = source.asks
        scrollToEnd()
        XCTAssertEqual(source.asks, asked, "after a failure only Retry asks")
        session.retryPaging()
        XCTAssertEqual(source.asks, asked + 1)
        for _ in 0..<40 where session.feed.shown.hasMore { scrollToEnd() }
        XCTAssertEqual(session.model.rows.count, 260, "everything the edge had is in")
        XCTAssertEqual(session.feed.shown.paging, .end)
    }

    @MainActor
    private final class DelayedListSource: MailSource {
        let fixture = MailFixtureSource(samples: MailFixtureConversations.stress(days: 1), defaults: nil)
        var delayFirstPage = false
        var active: Set<Int> = []
        var pending: [() -> Void] = []
        func activate() {}
        func setVisible(_ visible: Bool) {}
        func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
            fixture.observePlaces(onChange)
        }
        func observeList(_ scope: MailScope, limit: Int,
                         _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
            active.insert(limit)
            let token = fixture.observeList(scope, limit: limit) { [weak self] snapshot in
                guard let self else { return }
                if limit == MailTuning.listStep && !self.delayFirstPage { onChange(snapshot) }
                else {
                    self.pending.append { [weak self] in
                        guard self?.active.contains(limit) == true else { return }
                        onChange(snapshot)
                    }
                }
            }
            return MailObservation { [weak self] in
                token.cancel()
                self?.active.remove(limit)
            }
        }
    }

    func testGrowthKeepsOldObservationUntilReplacementArrives() throws {
        let source = DelayedListSource()
        let session = MailSession(source: source, now: source.fixture.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, present: { _, _ in })
        session.enter()
        let anchor = try XCTUnwrap(session.model.rows.last)
        session.send(.scrolled(MailViewport(firstRow: anchor.id, key: anchor.key, offset: 7)))
        XCTAssertEqual(source.active, [100, 200])
        XCTAssertEqual(session.model.rows.count, 100)
        source.pending.removeFirst()()
        XCTAssertEqual(source.active, [200])
        XCTAssertEqual(session.model.rows.count, 200)
        XCTAssertEqual(session.model.viewport?.firstRow, anchor.id)
        session.leave()
        XCTAssertTrue(source.active.isEmpty)
    }

    func testLeavingWhileGrowthIsPendingCancelsBothObservations() throws {
        let source = DelayedListSource()
        let session = MailSession(source: source, now: source.fixture.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, present: { _, _ in })
        session.enter()
        let anchor = try XCTUnwrap(session.model.rows.last)
        session.send(.scrolled(MailViewport(firstRow: anchor.id, key: anchor.key, offset: 7)))
        session.leave()
        XCTAssertTrue(source.active.isEmpty)
        source.pending.removeFirst()()
        XCTAssertEqual(session.model.rows.count, 100)
    }

    func testEnteringShowsTheWholeInboxWithTheCursorOnTheFirstRow() {
        let h = Harness()
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.shown.first, "q3")
        XCTAssertEqual(h.cursor, "q3")
        XCTAssertNil(h.open)
        XCTAssertTrue(h.model.list.shown.hasDelivered)
        XCTAssertEqual(h.model.list.shown.total, MailCount(value: 40, isAtLeast: false))
    }

    func testTheSessionIsMadeRightAndAskedForNothingElse() {
        let h = Harness()
        XCTAssertTrue(h.toasts.isEmpty)
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertEqual(h.session.now, MailFixtureConversations.now)
    }

    func testJAndKMoveTheCursorAndStopAtTheEnds() {
        let h = Harness()
        XCTAssertTrue(h.press("j"))
        XCTAssertEqual(h.cursor, h.shown[1])
        XCTAssertTrue(h.press("j"))
        XCTAssertEqual(h.cursor, h.shown[2])
        XCTAssertTrue(h.press("k"))
        XCTAssertEqual(h.cursor, h.shown[1])
        XCTAssertTrue(h.press("k"))
        XCTAssertTrue(h.press("k"), "at the top the key is still taken, and nothing happens: no wrap, no beep")
        XCTAssertEqual(h.cursor, "q3")
    }

    func testTheArrowsMoveItToo() {
        let h = Harness()
        XCTAssertTrue(h.session.handle(.down))
        XCTAssertEqual(h.cursor, h.shown[1])
        XCTAssertTrue(h.session.handle(.up))
        XCTAssertEqual(h.cursor, "q3")
    }

    func testAHeldJMovesOnEveryRepeat() {
        let h = Harness()
        for _ in 0..<5 { XCTAssertTrue(h.press("j", repeating: true)) }
        XCTAssertEqual(h.cursor, h.shown[5])
    }

    func testAMoveTellsTheHostToShowTheRowAndRepublishesNothing() {
        let h = Harness()
        var commands: [MailHostCommand] = []
        let watching = h.session.hostCommands.sink { commands.append($0) }
        let generation = h.model.list.shown.generation
        _ = h.press("j")
        XCTAssertEqual(commands, [.reveal(h.model.rows[1].id, beyond: .older)])
        XCTAssertEqual(h.model.list.shown.generation, generation,
                       "a cursor move changes nothing the list reads (MAIL-UX G2)")
        withExtendedLifetime(watching) {}
    }

    func testFailedUndoCanBeRetriedWithoutLosingOriginalEntry() {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        h.source.nextUndoFailure = .diskFull
        h.session.undoTop()
        XCTAssertFalse(h.shown.contains("q3"))
        XCTAssertEqual(h.session.undoStack.count, 1)
        XCTAssertEqual(h.toasts.last, MailToastText.notSaved(on: "Mac", problem: .diskFull))
        h.session.undoTop()
        XCTAssertTrue(h.shown.contains("q3"))
        XCTAssertTrue(h.session.undoStack.isEmpty)
    }

    func testNoOpWithdrawsItsToastAndCannotUndoPreviousAction() throws {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        let original = try XCTUnwrap(h.session.undoStack.top?.receipt)
        XCTAssertTrue(h.press("e"))
        let noOp = try XCTUnwrap(h.session.undoStack.top?.receipt)
        let staleButton = h.toastUndo
        h.source.emit(.applied(noOp, count: 0))
        XCTAssertEqual(h.dismissals, 1)
        staleButton?()
        XCTAssertEqual(h.session.undoStack.top?.receipt, original)
    }

    func testSynchronousFailureWaitsForReceiptBeforeRestoring() {
        let h = Harness()
        h.source.nextApplyFailure = .diskFull
        XCTAssertTrue(h.press("e"))
        XCTAssertTrue(h.shown.contains("q3"))
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertEqual(h.toasts.last, MailToastText.notSaved(on: "Mac", problem: .diskFull))
    }

    func testRefusalRetryDoesNotUndoAnEarlierAction() throws {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        let earlier = try XCTUnwrap(h.session.undoStack.top?.receipt)
        XCTAssertTrue(h.press("e"))
        let failed = try XCTUnwrap(h.session.undoStack.top?.receipt)
        h.source.emit(.refused(failed, .accessMissing))
        XCTAssertEqual(h.toasts.last?.action, .retry)
        h.toastUndo?()
        XCTAssertEqual(h.session.undoStack.top?.receipt, earlier)
        XCTAssertEqual(h.session.undoStack.count, 1)
    }

    func testUnsavedActionRestoresItsRowAndRemovesUndo() throws {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        let receipt = try XCTUnwrap(h.session.undoStack.top?.receipt)
        h.source.emit(.notSaved(receipt, .diskFull))
        XCTAssertTrue(h.shown.contains("q3"))
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertEqual(h.toasts.last, MailToastText.notSaved(on: "Mac", problem: .diskFull))
    }

    func testRefusalAfterChangingPlaceDoesNotNavigateBack() throws {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        let receipt = try XCTUnwrap(h.session.undoStack.top?.receipt)
        h.session.show(.done)
        let scope = h.session.scope
        h.source.emit(.refused(receipt, .accessMissing))
        XCTAssertEqual(h.session.scope, scope)
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertTrue(h.toasts.last?.text.contains("this account has to be allowed again.") == true)
    }

    func testLateActionCountUpdatesUndoAndZeroRemovesIt() throws {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        let receipt = try XCTUnwrap(h.session.undoStack.top?.receipt)
        h.source.emit(.applied(receipt, count: 3))
        XCTAssertEqual(h.session.undoStack.top?.count, 3)
        h.source.emit(.applied(receipt, count: 0))
        XCTAssertTrue(h.session.undoStack.isEmpty)
    }

    func testDoneTakesTheRowOutAtOnceMovesTheCursorOnAndSaysSo() {
        let h = Harness()
        XCTAssertTrue(h.press("e"))

        XCTAssertEqual(h.shown.count, 39, "gone in the same turn as the key")
        XCTAssertFalse(h.shown.contains("q3"))
        XCTAssertEqual(h.cursor, "invite", "the successor of its place, in the direction of travel")
        XCTAssertEqual(h.session.undoStack.count, 1)
        XCTAssertEqual(h.toasts, [MailToast(text: "Archived \u{201C}Q3 numbers before Thursday\u{201D}",
                                            action: .undo)])
        XCTAssertEqual(h.model.list.shown.total.value, 39)
    }

    func testTenDonesAreTenConversationsInListOrder() {
        let h = Harness()
        let first = Array(h.shown.prefix(10))
        for _ in 0..<10 { XCTAssertTrue(h.press("e")) }
        XCTAssertEqual(h.shown.count, 30)
        XCTAssertEqual(Set(h.shown).intersection(first), [], "each press acted on the cursor the one before left")
        XCTAssertEqual(h.session.undoStack.count, 10)
    }

    func testAHeldEActsOnceAndTheRepeatsAreTakenAndDoNothing() {
        let h = Harness()
        XCTAssertTrue(h.press("e"))
        XCTAssertTrue(h.press("e", repeating: true), "taken, so no responder beeps at it")
        XCTAssertTrue(h.press("e", repeating: true))
        XCTAssertEqual(h.shown.count, 39, "K7: one Done")
        XCTAssertEqual(h.session.undoStack.count, 1)
    }

    func testDoneOnEveryRowEmptiesTheInboxAndASpareDoneDoesNothing() {
        let h = Harness()
        for _ in 0..<40 { _ = h.press("e") }
        XCTAssertTrue(h.shown.isEmpty)
        XCTAssertNil(h.cursor)
        XCTAssertEqual(h.model.list.shown.total.value, 0)
        XCTAssertTrue(h.press("e"), "Done in an empty inbox is taken and does nothing")
        XCTAssertEqual(h.session.undoStack.count, 40)
    }

    func testUndoPutsTheRowBackWithTheCursorWhereItWas() {
        let h = Harness()
        _ = h.press("j")
        _ = h.press("j")
        let third = h.cursor
        _ = h.press("e")
        XCTAssertNotEqual(h.cursor, third)

        XCTAssertTrue(h.press("z"))

        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.cursor, third, "the cursor is where it was")
        XCTAssertEqual(h.shown[2], third)
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertEqual(h.toasts.last, MailToast(text: "Undone", action: nil))
    }

    func testTheToastsUndoButtonDoesTheSameAsZ() {
        let h = Harness()
        _ = h.press("e")
        h.toastUndo?()
        XCTAssertEqual(h.shown.first, "q3")
        XCTAssertEqual(h.cursor, "q3")
        XCTAssertEqual(h.shown.count, 40)
    }

    func testUndoWithTwoEntriesOffersTheOneBeforeIt() {
        let h = Harness()
        _ = h.press("e")
        _ = h.press("e")
        _ = h.press("z")
        XCTAssertEqual(h.shown.count, 39)
        XCTAssertEqual(h.toasts.last?.action, .undoPrevious("Archived"))
        XCTAssertEqual(h.session.undoStack.count, 1)
        h.toastUndo?()
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.shown.first, "q3")
    }

    func testZWithNothingToUndoDoesNothing() {
        let h = Harness()
        XCTAssertTrue(h.press("z"))
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertTrue(h.toasts.isEmpty)
    }

    func testStarMarksTheRowInPlaceWithNoToastAndIsAnUndoStep() {
        let h = Harness()
        _ = h.press("j")
        let target = h.model.rows[1].id
        let wasStarred = h.model.rows[1].isStarred
        XCTAssertTrue(h.press("s"))
        XCTAssertEqual(h.model.rows[1].isStarred, !wasStarred)
        XCTAssertEqual(h.shown.count, 40, "nothing moves")
        XCTAssertEqual(h.model.cursor, target)
        XCTAssertTrue(h.toasts.isEmpty, "a star shows on the row")
        XCTAssertEqual(h.session.undoStack.count, 1)
        _ = h.press("z")
        XCTAssertEqual(h.model.rows[1].isStarred, wasStarred)
    }

    func testUMarksTheCursorRowUnreadAndReadByToggling() {
        let h = Harness()
        _ = h.press("j")
        _ = h.press("j")
        let reading = h.model.rows[2].isUnread
        _ = h.press("u")
        XCTAssertEqual(h.model.rows[2].isUnread, !reading)
        _ = h.press("u")
        XCTAssertEqual(h.model.rows[2].isUnread, reading)
    }

    func testEscapeLeavesASearchForThePlaceItStartedFromWithItsCursorAndScroll() throws {
        let h = Harness()
        h.session.show(.all)
        let all = h.model
        _ = h.press("j"); _ = h.press("j")
        let cursor = h.cursor
        let row = h.model.rows[1]
        h.session.send(.scrolled(MailViewport(firstRow: row.id, key: row.key, offset: -14, rowsOnScreen: 6)))
        let viewport = try XCTUnwrap(h.model.viewport)
        var commands: [MailHostCommand] = []
        let watching = h.session.hostCommands.sink { commands.append($0) }
        h.session.switchTo(MailScope(place: .search("review")))
        XCTAssertFalse(h.shown.isEmpty)
        XCTAssertEqual(h.session.searchOrigin?.scope, MailScope(place: .mailbox(.all)))
        commands.removeAll()
        _ = h.session.handle(.escape)
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.all)))
        XCTAssertTrue(h.model === all, "the list left behind is the list returned to")
        XCTAssertEqual(h.cursor, cursor)
        XCTAssertEqual(commands.first, .restore(viewport))
        XCTAssertFalse(commands.contains(.scrollToTop))
        XCTAssertEqual(h.model.restorableViewport, viewport, "a list view made after the switch scrolls to the same spot")
        XCTAssertNil(h.session.searchOrigin)
        withExtendedLifetime(watching) {}
    }

    func testEveryWayBackOutOfASearchReturnsToWhereTheFirstSearchStarted() {
        let h = Harness()
        h.session.show(.sent)
        h.session.switchTo(MailScope(place: .search("review")))
        h.session.switchTo(MailScope(place: .search("design")))
        XCTAssertTrue(h.session.canGoBack)
        h.session.goBack()
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.sent)), "a refined search still leaves to Sent")
        XCTAssertFalse(h.session.canGoBack)

        h.session.switchTo(MailScope(place: .search("review")))
        let first = h.model.rows[0].id
        h.session.open(first)
        XCTAssertEqual(h.open, first.thread)
        _ = h.session.handle(.escape)
        XCTAssertNil(h.open)
        XCTAssertTrue(h.session.isSearching, "the first Escape closes the message and keeps the results")
        _ = h.session.handle(.escape)
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.sent)))

        h.session.switchTo(MailScope(place: .search("review")))
        h.session.show(.all)
        XCTAssertNil(h.session.searchOrigin, "picking a place ends the search")
        h.session.switchTo(MailScope(place: .search("design")))
        h.session.open(h.model.rows[0].id)
        h.session.goBack()
        XCTAssertTrue(h.session.isSearching)
        h.session.leaveSearch()
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.all)))
        h.session.leaveSearch()
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.all)), "leaving when not searching changes nothing")

        h.session.switchTo(MailScope(place: .search("review")))
        h.session.compose()
        XCTAssertNotNil(h.session.composer)
        XCTAssertFalse(h.session.canGoBack, "⌘[ belongs to an open composer")
        h.session.goBack()
        XCTAssertTrue(h.session.isSearching)
    }

    func testASearchRemembersOnlyThePlaceItWasEnteredFrom() {
        let inbox = MailSearchOrigin(scope: MailSession.inbox)
        let sent = MailSearchOrigin(scope: MailScope(place: .mailbox(.sent)), selection: MessagesAccountSelection(.all), lane: .secondary)
        let search = MailScope(place: .search("plans"))
        let searching = MailSearchOrigin(scope: search)
        XCTAssertEqual(MailSearchOrigin.kept(entering: search, from: sent, keeping: nil), sent)
        XCTAssertEqual(MailSearchOrigin.kept(entering: search, from: sent, keeping: inbox), sent)
        XCTAssertEqual(MailSearchOrigin.kept(entering: MailScope(place: .search("more")), from: searching, keeping: sent), sent)
        XCTAssertNil(MailSearchOrigin.kept(entering: MailScope(place: .search("more")), from: searching, keeping: nil))
        XCTAssertNil(MailSearchOrigin.kept(entering: MailSession.inbox, from: searching, keeping: sent))
        XCTAssertNil(MailSearchOrigin.kept(entering: MailScope(place: .mailbox(.all)), from: sent, keeping: nil))
    }

    func testReturnOpensTheCursorsConversationAndEscapeClosesIt() {
        let h = Harness()
        _ = h.press("j")
        XCTAssertTrue(h.session.handle(.returnKey))
        XCTAssertEqual(h.open, h.shown[1])
        XCTAssertNotNil(h.session.navigation.reader)

        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertNil(h.open)
        XCTAssertNil(h.session.navigation.reader)
        XCTAssertEqual(h.cursor, h.shown[1], "the cursor is where he was")
    }

    func testATapOpensARowAndPlacesTheCursorOnIt() {
        let h = Harness()
        let target = h.model.rows[4].id
        h.session.open(target)
        XCTAssertEqual(h.session.openConversation, target)
        XCTAssertEqual(h.model.cursor, target)
        h.session.close()
        XCTAssertNil(h.session.openConversation)
    }

    func testTheArrowsAndTheLeftArrowOpenAndClose() {
        let h = Harness()
        XCTAssertTrue(h.session.handle(.right))
        XCTAssertNotNil(h.open)
        XCTAssertTrue(h.session.handle(.left))
        XCTAssertNil(h.open)
        XCTAssertFalse(h.session.handle(.left), "← in the list is not Mail's")
    }

    func testJAndKStepThroughConversationsWhileOneIsOpen() {
        let h = Harness()
        h.session.open(h.model.rows[0].id)
        XCTAssertTrue(h.press("j"))
        XCTAssertEqual(h.open, h.shown[1])
        XCTAssertEqual(h.cursor, h.shown[1])
        XCTAssertTrue(h.press("k"))
        XCTAssertEqual(h.open, h.shown[0])
        XCTAssertTrue(h.model.canStep(.older))
        XCTAssertFalse(h.model.canStep(.newer), "the newest has nothing newer")
    }

    func testOpeningAnUnreadConversationReadsItAfterFourHundredMillisecondsAndIsNotAnUndoStep() {
        let h = Harness()
        let target = h.model.rows[0].id
        XCTAssertTrue(h.model.rows[0].isUnread)
        h.session.open(target)
        XCTAssertTrue(h.model.rows[0].isUnread, "not yet: a conversation passed through is not read")
        XCTAssertTrue(h.timers.contains { $0.delay == MailListModel.readDelay })

        h.fire(after: MailListModel.readDelay)

        XCTAssertFalse(h.model.rows[0].isUnread)
        XCTAssertTrue(h.session.undoStack.isEmpty, "being marked read by opening is not an undo step")
        XCTAssertTrue(h.toasts.isEmpty)
    }

    func testDoneInsideAnOpenConversationOpensTheNextOneAndTheDoneOneIsGone() {
        let h = Harness()
        h.session.open(h.model.rows[0].id)
        XCTAssertTrue(h.press("e"))
        XCTAssertFalse(h.shown.contains("q3"))
        XCTAssertEqual(h.open, "invite", "the run goes on to the next, under a header that has not moved")
        XCTAssertEqual(h.toasts.last?.action, .undo)

        XCTAssertTrue(h.press("z"))
        XCTAssertEqual(h.open, "q3", "undo reopens what was open, at the place it was")
        XCTAssertEqual(h.shown.first, "q3")
    }

    func testTheReaderHasTheConversationAndItsBodies() async throws {
        let h = Harness()
        h.session.open(id("q3"))
        let reader = try XCTUnwrap(h.session.navigation.reader)
        XCTAssertEqual(reader.id, id("q3"))
        await reader.waitForBodies()
        XCTAssertEqual(reader.conversation?.messages.count, 3)
        XCTAssertEqual(reader.bodies.count, 3)
        XCTAssertFalse(reader.isLoading)
    }

    func testAConversationThatIsGoneIsReportedAsNotHere() {
        let h = Harness()
        let reader = MailReaderModel(id: id("nope"), source: h.source)
        XCTAssertNil(reader.conversation)
        XCTAssertFalse(reader.isLoading, "the source said it holds none")
    }

    func testASwipeActsOnItsRowAndTheCursorStaysWhereItIs() {
        let h = Harness()
        _ = h.press("j")
        let cursor = h.cursor
        let target = h.model.rows[5].id
        h.session.act(.done, on: target)
        XCTAssertFalse(h.shown.contains(target.thread))
        XCTAssertEqual(h.cursor, cursor, "a cursor that was not a target is its own successor")
        XCTAssertEqual(h.session.undoStack.count, 1)
        XCTAssertEqual(h.toasts.count, 1)
    }

    func testAnActionFromTheOpenConversationsHeaderActsOnTheOpenConversation() {
        let h = Harness()
        h.session.open(h.model.rows[2].id)
        let opened = h.open
        let wasStarred = h.model.rows[2].isStarred
        h.session.act(.toggleStar)
        XCTAssertEqual(h.model.rows[2].isStarred, !wasStarred)
        XCTAssertEqual(h.open, opened, "a star leaves it open")
    }

    func testTheListRestsThreeSecondsAfterTheLastInput() {
        let h = Harness()
        _ = h.press("j")
        XCTAssertFalse(h.model.isIdle)
        XCTAssertTrue(h.timers.contains { $0.delay == MailSession.idleAfter })
        h.fire(after: MailSession.idleAfter)
        XCTAssertTrue(h.model.isIdle)
    }

    func testEachInputStartsTheThreeSecondsAgain() {
        let h = Harness()
        _ = h.press("j")
        _ = h.press("j")
        let waiting = h.timers.filter { $0.delay == MailSession.idleAfter && !$0.cancelled }
        XCTAssertEqual(waiting.count, 1, "the first was cancelled by the second")
    }

    func testAKeyThatIsNotMailsIsNotTaken() {
        let h = Harness()
        for key in ["t", "d", "w", "n", "b", "1", "?"] {
            XCTAssertFalse(h.press(Character(key)), key)
        }
        XCTAssertFalse(h.press("j", shift: true))
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.cursor, "q3")
    }

    func testLeavingAndComingBackKeepsTheCursorAndTheOpenConversation() {
        let h = Harness()
        _ = h.press("j")
        _ = h.press("j")
        let cursor = h.cursor
        h.session.leave()
        h.session.enter()
        XCTAssertEqual(h.cursor, cursor)
        XCTAssertEqual(h.shown.count, 40)

        h.session.open(h.model.rows[3].id)
        let open = h.open
        h.session.leave()
        XCTAssertEqual(h.open, open, "it lives in the session, not in the view tree")
        h.session.enter()
        XCTAssertEqual(h.open, open)
        XCTAssertNotNil(h.session.navigation.reader)
    }

    func testAColdLaunchReopensTheConversationThatWasOpenIfTheListStillHasIt() {
        let h = Harness()
        h.session.restoreOpen(id("forty"))
        XCTAssertEqual(h.open, "forty")
        XCTAssertEqual(h.cursor, "forty")

        let gone = Harness()
        gone.session.restoreOpen(id("no-such-conversation"))
        XCTAssertNil(gone.open, "a restored conversation that no longer exists is dropped")
    }

    func testColdLaunchRestoresTheReaderWhenTheSavedPageArrives() throws {
        let source = DelayedListSource()
        source.delayFirstPage = true
        let session = MailSession(source: source, now: source.fixture.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, present: { _, _ in })
        var first: MailConversationID?
        let sample = source.fixture.observeList(MailScope(place: .mailbox(.inbox)), limit: 1) {
            first = $0.rows.first?.id
        }
        sample.cancel()
        let target = try XCTUnwrap(first)
        session.enter()
        defer { session.leave() }
        session.restoreOpen(target)
        XCTAssertNil(session.openConversation)
        try XCTUnwrap(source.pending.first)()
        XCTAssertEqual(session.openConversation, target)
    }

    func testThePaneShowsTheCursorsConversationAtOnceWhenItComesOnScreen() {
        let h = Harness()
        XCTAssertNil(h.session.pane.reader, "no pane on screen, no reader")
        h.session.setPaneVisible(true)
        XCTAssertEqual(h.session.pane.reader?.id, id("q3"))
        h.session.setPaneVisible(false)
        XCTAssertNil(h.session.pane.reader, "a hidden pane holds nothing")
    }

    func testAHeldJMakesOneReaderForTheConversationItStopsOn() {
        let h = Harness()
        h.session.setPaneVisible(true)
        let first = h.session.pane.reader
        for _ in 0..<30 { _ = h.press("j", repeating: true) }

        XCTAssertEqual(h.cursor, h.shown[30], "the cursor moved at once, thirty rows")
        XCTAssertTrue(h.session.pane.reader === first, "the pane has not been rebuilt for any of them")
        let waiting = h.timers.filter { $0.delay == MailPaneModel.rest && !$0.cancelled }
        XCTAssertEqual(waiting.count, 1, "each move cancelled the rest before it")

        h.fire(after: MailPaneModel.rest)
        XCTAssertEqual(h.session.pane.reader?.id, h.model.cursor)
        XCTAssertEqual(h.session.pane.reader?.id.thread, h.shown[30])
        XCTAssertFalse(h.session.pane.reader === first)
    }

    func testTheRestIsAboutOneHundredAndFiftyMilliseconds() {
        XCTAssertEqual(MailPaneModel.rest, 0.15, accuracy: 0.0001)
    }

    func testAMoveOffScreenForThePaneCostsItNothing() {
        let h = Harness()
        _ = h.press("j")
        XCTAssertFalse(h.timers.contains { $0.delay == MailPaneModel.rest }, "no pane: nothing is scheduled")
    }

    func testTheCursorsHighlightMovesAtOnceWhateverThePaneIsDoing() {
        let h = Harness()
        h.session.setPaneVisible(true)
        let marks = h.session.marks
        let second = h.model.rows[1].id
        _ = h.press("j")
        XCTAssertTrue(marks.mark(for: second).hasCursor, "the mark moved in the turn of the key")
        XCTAssertEqual(h.session.pane.reader?.id, id("q3"), "and the pane has not followed yet")
    }

    func testDoneMovesThePaneOnToTheConversationTheModelPicks() {
        let h = Harness()
        h.session.setPaneVisible(true)
        _ = h.press("e")
        h.fire(after: MailPaneModel.rest)
        XCTAssertEqual(h.session.pane.reader?.id, id("invite"))
        XCTAssertEqual(h.cursor, "invite")
    }

    func testAnEmptiedListLeavesThePaneWithNothing() {
        let h = Harness()
        h.session.setPaneVisible(true)
        for _ in 0..<40 { _ = h.press("e") }
        h.fire(after: MailPaneModel.rest)
        XCTAssertNil(h.session.pane.reader)
    }

    func testPaneDelayedReadCarriesTheDisplayedArrivalBoundary() throws {
        let h = Harness()
        var reading: MailListSnapshot?
        let observation = h.source.observeList(MailSession.inbox, limit: 50) { reading = $0 }
        var snapshot = try XCTUnwrap(reading)
        snapshot.rows[0].actionBoundary = 77
        _ = h.model.handle(.snapshot(snapshot, answersEntry: true))
        let row = try XCTUnwrap(h.model.rows.first)
        XCTAssertEqual(row.actionBoundary, 77)
        var targets: [MailTarget] = []
        var timers: [(TimeInterval, @MainActor () -> Void)] = []
        let pane = MailPaneModel(source: h.source, timers: MailTimers { delay, work in
            timers.append((delay, work)); return {}
        }, markRead: { targets.append($0) })
        pane.follow(h.model)
        pane.setActive(true)
        XCTAssertNil(timers.first { $0.0 == MailListModel.readDelay }, "A row the cursor only landed on is not read")
        _ = h.model.handle(.place(row.id))
        let dwell = try XCTUnwrap(timers.first { $0.0 == MailListModel.readDelay })
        dwell.1()
        XCTAssertEqual(targets, [.asShown([row])])
        pane.setActive(false)
        observation.cancel()
    }

    func testAConversationShownInThePaneIsReadAfterTheReadDelayAndIsNoUndoStep() {
        let h = Harness()
        XCTAssertTrue(h.model.rows[0].isUnread)
        h.session.setPaneVisible(true)
        h.fire(after: MailListModel.readDelay)
        XCTAssertTrue(h.model.rows[0].isUnread, "shown on arrival, not chosen, so not read")

        h.session.select(h.model.rows[0].id)
        XCTAssertTrue(h.model.rows[0].isUnread, "chosen, not yet read")
        h.fire(after: MailListModel.readDelay)

        XCTAssertFalse(h.model.rows[0].isUnread)
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertTrue(h.toasts.isEmpty)
    }

    func testAConversationPassedThroughIsNotRead() {
        let h = Harness()
        h.session.setPaneVisible(true)
        _ = h.press("j")
        h.fire(after: MailPaneModel.rest)
        let q3 = h.model.rows[0]
        XCTAssertTrue(q3.isUnread, "he did not stay on it")
    }

    func testChoosingAPlaceShowsItsList() {
        let h = Harness()
        h.session.show(.starred)
        XCTAssertEqual(h.session.scope, MailScope(place: .mailbox(.starred)))
        XCTAssertEqual(h.session.navigation.scope, h.session.scope)
        XCTAssertFalse(h.shown.isEmpty)
        XCTAssertTrue(h.model.rows.allSatisfy(\.isStarred), "only what is starred")
        XCTAssertEqual(h.cursor, h.shown.first, "a first visit has the cursor on the first row")

        h.session.show(.done)
        XCTAssertTrue(h.shown.isEmpty, "nothing is Done yet")
        XCTAssertNil(h.cursor)
    }

    func testEachPlaceKeepsItsOwnCursor() {
        let h = Harness()
        _ = h.press("j")
        _ = h.press("j")
        let inboxCursor = h.cursor
        h.session.show(.starred)
        _ = h.press("j")
        h.session.show(.inbox)
        XCTAssertEqual(h.cursor, inboxCursor, "where he left it")
        XCTAssertEqual(h.shown.count, 40)
    }

    func testDoneInTheInboxAppearsInDoneAndShiftEBringsItBack() {
        let h = Harness()
        _ = h.press("e")
        h.session.show(.done)
        XCTAssertEqual(h.shown, ["q3"])
        XCTAssertEqual(h.session.places.total(of: .done), 1)

        XCTAssertTrue(h.press("e", shift: true), "⇧E in Done is Back to the inbox")
        XCTAssertTrue(h.shown.isEmpty)
        XCTAssertEqual(h.toasts.last?.text, "\u{201C}Q3 numbers before Thursday\u{201D} is back in the inbox")
        h.session.show(.inbox)
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.shown.first, "q3")
    }

    func testUndoFromAnotherPlaceShowsThePlaceTheChangeWasMadeIn() {
        let h = Harness()
        _ = h.press("e")
        h.session.show(.starred)
        _ = h.press("z")
        XCTAssertEqual(h.session.scope, MailSession.inbox, "undo shows where it is putting things back")
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.cursor, "q3")
    }

    func testAConversationOpenFullWidthIsClosedWhenAnotherPlaceIsChosen() {
        let h = Harness()
        h.session.open(h.model.rows[0].id)
        h.session.show(.starred)
        XCTAssertNil(h.session.openConversation)
        XCTAssertNil(h.session.navigation.reader)
        h.session.show(.inbox)
        XCTAssertNil(h.open, "and it is closed in the place he left too")
    }

    func testThePlacesCountsAreTheMailboxsAndPlacingChangesNothingInThem() {
        let h = Harness()
        XCTAssertEqual(h.session.places.total(of: .inbox), 40)
        _ = h.press("e")
        XCTAssertEqual(h.session.places.total(of: .inbox), 39)
        h.session.show(.starred)
        XCTAssertEqual(h.session.places.total(of: .inbox), 39)
    }

    func testBackslashTogglesThePaneAndTheBracketTheDetails() {
        let h = Harness()
        XCTAssertTrue(h.session.navigation.showsPane)
        XCTAssertTrue(h.press("\\"))
        XCTAssertFalse(h.session.navigation.showsPane)
        XCTAssertTrue(h.press("\\"))
        XCTAssertTrue(h.session.navigation.showsPane)

        XCTAssertFalse(h.session.navigation.showsDetails, "the details start closed")
        XCTAssertTrue(h.press("]"))
        XCTAssertTrue(h.session.navigation.showsDetails)
        XCTAssertTrue(h.press("]", repeating: true), "held down it acts once")
        XCTAssertTrue(h.session.navigation.showsDetails)
    }

    func testTheTogglesWorkWithAConversationOpen() {
        let h = Harness()
        h.session.open(h.model.rows[0].id)
        XCTAssertTrue(h.press("\\"))
        XCTAssertFalse(h.session.navigation.showsPane)
        XCTAssertNotNil(h.open, "toggling a column does not close what is open")
    }

    func testTheOpenConversationIsAnIdThatCanBeKeptInShellState() {
        let h = Harness()
        h.session.open(id("q3"))
        let text = h.session.openConversation?.text
        XCTAssertEqual(text, "noor@plan.example|q3")
        XCTAssertEqual(text.flatMap(MailConversationID.init(text:)), id("q3"))
    }

    func testOpenFromPushOpensImmediatelyRequestsLoadAndSupportsBack() {
        let h = Harness()
        let external = id("unlisted-push-thread")
        var requested: [(MailConversationID, String?)] = []
        h.session.onRequestConversationLoad = { conv, hint, reader in
            XCTAssertEqual(reader.id, conv)
            requested.append((conv, hint))
        }

        h.session.openFromPush(external, hintMessageID: "msg-99")
        XCTAssertEqual(h.session.scope, MailSession.inbox)
        XCTAssertEqual(h.session.openConversation, external)
        XCTAssertEqual(h.session.navigation.reader?.id, external)
        XCTAssertEqual(requested.count, 1)
        XCTAssertEqual(requested.first?.0, external)
        XCTAssertEqual(requested.first?.1, "msg-99")

        h.session.close()
        XCTAssertNil(h.session.openConversation)
        XCTAssertNil(h.session.navigation.reader)
    }

    func testCompactCloseDropsKeptReadRowWhileActivePaneKeepsUntilNavigation() {
        let h = Harness()
        let unreadScope = MailScope(place: .mailbox(.inbox), filters: [.unread])
        h.session.switchTo(unreadScope)
        let first = try! XCTUnwrap(h.model.rows.first?.id)
        let second = try! XCTUnwrap(h.model.rows.dropFirst().first?.id)

        h.session.setPaneVisible(false)
        h.session.open(first)
        h.session.noteConversationRead(first)
        _ = h.source.apply(.read(true), to: .conversations([first]))
        XCTAssertTrue(h.model.isDimmed(first))
        h.session.close()
        XCTAssertFalse(h.model.rows.contains { $0.id == first })

        h.session.setPaneVisible(true)
        h.session.open(second)
        h.session.noteConversationRead(second)
        _ = h.source.apply(.read(true), to: .conversations([second]))
        XCTAssertTrue(h.model.isDimmed(second))
        XCTAssertTrue(h.model.rows.contains { $0.id == second })
        h.session.close()
        XCTAssertTrue(h.model.isDimmed(second))
        XCTAssertTrue(h.model.rows.contains { $0.id == second })
        h.session.send(.move(.older))
        XCTAssertFalse(h.model.rows.contains { $0.id == second })
    }

    func testUnreadFilterReadsOnlyTheConversationChosenInThePane() throws {
        let h = Harness()
        h.session.switchTo(MailScope(place: .mailbox(.inbox), filters: [.unread]))
        h.session.setPaneVisible(true)
        let ids = h.model.rows.prefix(3).map(\.id)
        XCTAssertEqual(ids.count, 3)
        XCTAssertTrue(h.model.rows.prefix(3).allSatisfy(\.isUnread))
        var read: [MailTarget] = []
        h.source.onApply = { change, target in if change == .read(true) { read.append(target) } }
        func waitingToRead() -> Bool { h.timers.contains { $0.delay == MailListModel.readDelay && !$0.cancelled } }
        func isUnread(_ id: MailConversationID) -> Bool? { h.model.rows.first { $0.id == id }?.isUnread }

        XCTAssertEqual(h.session.pane.reader?.id, ids[0])
        XCTAssertFalse(h.model.cursorWasChosen)
        XCTAssertFalse(waitingToRead(), "The row shown on arrival was not chosen")

        h.session.select(ids[0])
        XCTAssertTrue(h.model.cursorWasChosen)
        XCTAssertTrue(waitingToRead())
        h.fire(after: MailListModel.readDelay)
        h.session.send(.idle)
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(h.model.cursor, ids[0])
        XCTAssertTrue(h.model.isDimmed(ids[0]), "What is being read stays in the list")
        XCTAssertEqual(h.session.pane.reader?.id, ids[0])
        XCTAssertFalse(waitingToRead())
        XCTAssertEqual(isUnread(ids[1]), true)
        XCTAssertEqual(isUnread(ids[2]), true)

        h.session.select(ids[1])
        XCTAssertFalse(h.model.rows.contains { $0.id == ids[0] }, "Leaving the row reapplies the filter")
        XCTAssertTrue(waitingToRead())
        h.fire(after: MailListModel.readDelay)
        XCTAssertEqual(read.count, 2)
        XCTAssertEqual(isUnread(ids[2]), true)
    }

    func testARowReadElsewhereMovesTheCursorWithoutReadingWhereItLands() throws {
        let h = Harness()
        h.session.switchTo(MailScope(place: .mailbox(.inbox), filters: [.unread]))
        h.session.setPaneVisible(true)
        let ids = h.model.rows.prefix(3).map(\.id)
        var read: [MailTarget] = []
        func waitingToRead() -> Bool { h.timers.contains { $0.delay == MailListModel.readDelay && !$0.cancelled } }

        h.session.select(ids[1])
        XCTAssertTrue(waitingToRead())
        h.source.onApply = { change, target in if change == .read(true) { read.append(target) } }
        _ = h.source.apply(.read(true), to: .conversations([ids[1]]))
        read.removeAll()
        h.session.send(.idle)

        XCTAssertFalse(h.model.rows.contains { $0.id == ids[1] })
        XCTAssertEqual(h.model.cursor, ids[2])
        XCTAssertEqual(h.session.pane.reader?.id, ids[2])
        XCTAssertFalse(h.model.cursorWasChosen)
        XCTAssertFalse(waitingToRead(), "Landing on a row because another left does not read it")
        h.fire(after: MailListModel.readDelay)
        XCTAssertTrue(read.isEmpty)
        XCTAssertEqual(h.model.rows.first { $0.id == ids[2] }?.isUnread, true)
        XCTAssertEqual(h.model.rows.first { $0.id == ids[0] }?.isUnread, true)

        h.session.select(ids[2])
        XCTAssertTrue(h.model.cursorWasChosen)
        XCTAssertTrue(waitingToRead(), "Choosing the row it landed on reads it")
        h.fire(after: MailListModel.readDelay)
        XCTAssertEqual(read.count, 1)
    }

    func testProgrammaticReaderAdvancesBumpPagerEpochWhileSwipeSettlePreservesIt() throws {
        let h = Harness()
        let rows = h.model.rows
        XCTAssertGreaterThanOrEqual(rows.count, 7)

        let initialEpoch = h.session.navigation.pagerEpoch
        h.session.open(rows[0].id)
        XCTAssertEqual(h.session.navigation.reader?.id, rows[0].id)
        XCTAssertEqual(h.session.navigation.pagerEpoch, initialEpoch &+ 1)

        var epoch = h.session.navigation.pagerEpoch
        for step in 1...4 {
            h.session.act(.done)
            XCTAssertEqual(h.session.navigation.reader?.id, h.model.open?.id)
            XCTAssertEqual(h.session.navigation.reader?.id, rows[step].id)
            XCTAssertEqual(h.session.navigation.pagerEpoch, epoch &+ 1)
            epoch = h.session.navigation.pagerEpoch
        }

        XCTAssertTrue(h.session.settle(on: rows[5].id))
        XCTAssertEqual(h.session.navigation.reader?.id, rows[5].id)
        XCTAssertEqual(h.session.navigation.pagerEpoch, epoch)

        h.session.step(.older)
        XCTAssertEqual(h.session.navigation.reader?.id, rows[6].id)
        XCTAssertEqual(h.session.navigation.pagerEpoch, epoch &+ 1)
        epoch = h.session.navigation.pagerEpoch

        h.session.step(.newer)
        XCTAssertEqual(h.session.navigation.reader?.id, rows[5].id)
        XCTAssertEqual(h.session.navigation.pagerEpoch, epoch &+ 1)
        epoch = h.session.navigation.pagerEpoch

        h.session.undoTop()
        XCTAssertEqual(h.session.navigation.reader?.id, rows[3].id)
        XCTAssertEqual(h.session.navigation.pagerEpoch, epoch &+ 1)
    }

    func testRapidDoneInPaneAdvancesVisibleReaderImmediatelyWithoutWaitingForRest() {
        let h = Harness()
        let rows = h.model.rows
        XCTAssertGreaterThanOrEqual(rows.count, 8)
        h.session.setPaneVisible(true)
        XCTAssertEqual(h.session.pane.reader?.id, rows[0].id)

        for step in 1...3 {
            XCTAssertTrue(h.press("e"))
            XCTAssertEqual(h.session.pane.reader?.id, rows[step].id)
            XCTAssertEqual(h.cursor, rows[step].id.thread)
            XCTAssertFalse(h.timers.contains { $0.delay == MailPaneModel.rest && !$0.cancelled })
        }

        XCTAssertTrue(h.press("j"))
        XCTAssertEqual(h.cursor, rows[4].id.thread)
        XCTAssertEqual(h.session.pane.reader?.id, rows[3].id)
        XCTAssertTrue(h.timers.contains { $0.delay == MailPaneModel.rest && !$0.cancelled })

        XCTAssertTrue(h.press("e"))
        XCTAssertEqual(h.cursor, rows[5].id.thread)
        XCTAssertEqual(h.session.pane.reader?.id, rows[5].id)
        XCTAssertFalse(h.timers.contains { $0.delay == MailPaneModel.rest && !$0.cancelled })

        h.session.select(rows[6].id)
        XCTAssertEqual(h.session.pane.reader?.id, rows[6].id)

        XCTAssertTrue(h.press("j"))
        XCTAssertEqual(h.session.pane.reader?.id, rows[6].id)
        XCTAssertTrue(h.timers.contains { $0.delay == MailPaneModel.rest && !$0.cancelled })

        h.session.undoTop()
        XCTAssertEqual(h.cursor, rows[4].id.thread)
        XCTAssertEqual(h.session.pane.reader?.id, rows[4].id)
        XCTAssertFalse(h.timers.contains { $0.delay == MailPaneModel.rest && !$0.cancelled })

        while h.session.pane.reader != nil {
            XCTAssertTrue(h.press("e"))
            XCTAssertEqual(h.session.pane.reader?.id, h.model.cursor)
        }
        XCTAssertTrue(h.model.rows.isEmpty)
        XCTAssertNil(h.session.pane.reader)
    }

    func testCommandStateTracksDraftAndScopeAndSuppressesIdenticalMoves() async throws {
        let h = Harness()
        var publications = 0
        let watch = h.session.commands.$snapshot.dropFirst().sink { _ in publications += 1 }
        defer { watch.cancel() }

        h.session.setPaneVisible(true)
        XCTAssertEqual(publications, 1)
        XCTAssertTrue(h.session.commands.snapshot.paneHasReader)
        XCTAssertNil(h.session.commands.snapshot.draft)

        var identicalMoves = 0
        var changedMoves = 0
        for _ in 0..<5 {
            let previous = h.session.commands.snapshot
            let count = publications
            XCTAssertTrue(h.press("j"))
            h.fire(after: MailPaneModel.rest)
            let row = try XCTUnwrap(h.model.rows.first { $0.id == h.model.cursor })
            var expected = previous
            expected.star = MailStarCommand([row])
            XCTAssertEqual(h.session.commands.snapshot, expected)
            XCTAssertEqual(expected.star.title, row.isStarred ? "Unstar" : "Star")
            if previous == expected {
                identicalMoves += 1
                XCTAssertEqual(publications, count)
            } else {
                changedMoves += 1
                XCTAssertEqual(publications, count + 1)
            }
        }
        XCTAssertGreaterThan(identicalMoves, 0)
        XCTAssertGreaterThan(changedMoves, 0)

        let draftRow = try XCTUnwrap(h.session.pane.reader?.id)
        h.session.reply(.reply)
        let composer = try XCTUnwrap(h.session.composer)
        await composer.waitForDraft()
        let draft = try XCTUnwrap(composer.draftID)
        composer.body = "Saved in pane"
        h.session.closeComposer()
        for _ in 0..<10 where h.session.commands.snapshot.draft != draft { await Task.yield() }
        XCTAssertEqual(h.session.commands.snapshot.draft, draft)

        XCTAssertTrue(h.press("j"))
        h.fire(after: MailPaneModel.rest)
        XCTAssertNotEqual(h.session.pane.reader?.id, draftRow)
        XCTAssertNil(h.session.commands.snapshot.draft)

        h.session.select(draftRow)
        XCTAssertEqual(h.session.commands.snapshot.draft, draft)

        h.session.show(.spam)
        XCTAssertEqual(h.session.commands.snapshot.scope.place, .mailbox(.spam))
        h.session.show(.trash)
        XCTAssertEqual(h.session.commands.snapshot.scope.place, .mailbox(.trash))
        h.session.show(.inbox)
        XCTAssertEqual(h.session.commands.snapshot.scope, MailSession.inbox)
    }

    func testReanchorPagerBumpsEpochOnlyWhenOpen() {
        let h = Harness()
        let baseline = h.session.navigation.pagerEpoch
        h.session.reanchorPager()
        XCTAssertEqual(h.session.navigation.pagerEpoch, baseline)

        h.session.open(h.model.rows[0].id)
        let openEpoch = h.session.navigation.pagerEpoch
        XCTAssertEqual(openEpoch, baseline &+ 1)

        h.session.reanchorPager()
        XCTAssertEqual(h.session.navigation.pagerEpoch, openEpoch &+ 1)

        let closedEpoch = h.session.navigation.pagerEpoch
        h.session.close()
        h.session.reanchorPager()
        XCTAssertEqual(h.session.navigation.pagerEpoch, closedEpoch)
    }
}
#endif
