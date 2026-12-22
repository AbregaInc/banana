import XCTest
import Combine

@MainActor
final class MailListHostStateTests: XCTestCase {

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let us = Locale(identifier: "en_US")

    private func moment(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 12) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func row(
        _ letter: String,
        rank: Int = 0,
        subject: String? = nil,
        date: Date? = nil,
        reason: MailRowReason? = nil
    ) -> MailRow {
        var made = TriageHarness.row(letter, rank: rank, subject: subject)
        if let date { made.date = date }
        made.reason = reason
        return made
    }

    private func shown(
        rows: [MailRow] = [],
        windowBefore: MailOrderKey? = nil,
        viewKey: String? = nil
    ) -> MailListShown {
        MailListShown(
            rows: rows,
            dimmed: [],
            arrivals: 0,
            total: MailCount(value: rows.count, isAtLeast: false),
            hasMore: false,
            stillLoading: 0,
            isRebuilding: false,
            remote: nil,
            coverage: nil,
            hasDelivered: true,
            generation: 0,
            windowBefore: windowBefore,
            viewKey: viewKey
        )
    }

    func testUpdateDeduplicatesRowIDsKeepingFirstOccurrenceAndTracksChanges() {
        var state = MailListHostState()
        let now = moment(2026, 10, 5, 10, 0)
        let firstA = row("A", rank: 0, subject: "First A", date: moment(2026, 10, 5, 9, 0))
        let duplicateA = row("A", rank: 1, subject: "Duplicate A", date: moment(2026, 10, 5, 8, 0))
        let rowB = row("B", rank: 2, subject: "Row B", date: moment(2026, 10, 5, 8, 30))

        let initial = state.update([firstA, duplicateA, rowB], now: now, inDrafts: false, calendar: utc, locale: us)
        XCTAssertEqual(state.order, [firstA.id, rowB.id])
        XCTAssertEqual(state.rows[firstA.id]?.subject, "First A")
        XCTAssertEqual(state.displays[firstA.id]?.subject, "First A")
        XCTAssertEqual(initial.previousOrder, [])
        XCTAssertEqual(initial.changed, [])
        XCTAssertFalse(initial.removed)

        let updatedA = row("A", rank: 0, subject: "Updated A", date: moment(2026, 10, 5, 9, 0))
        let second = state.update([updatedA, rowB], now: now, inDrafts: false, calendar: utc, locale: us)
        XCTAssertEqual(second.previousOrder, [firstA.id, rowB.id])
        XCTAssertEqual(second.changed, [firstA.id])
        XCTAssertEqual(state.displays[firstA.id]?.subject, "Updated A")
        XCTAssertEqual(state.displays[rowB.id]?.subject, "Row B")

        let unchanged = state.update([updatedA, rowB], now: now, inDrafts: false, calendar: utc, locale: us)
        XCTAssertEqual(unchanged.changed, [])
    }

    func testDayBoundaryAndDraftMailboxInvalidationOnlyMarkAffectedRows() {
        var state = MailListHostState()
        let day1 = moment(2026, 10, 5, 10, 0)
        let day2 = moment(2026, 10, 6, 10, 0)
        let recent = row("A", rank: 0, date: moment(2026, 10, 5, 9, 0), reason: .draft(firstLine: "Reply soon"))
        let older = row("B", rank: 1, date: moment(2025, 12, 2, 9, 0))

        XCTAssertFalse(state.needsDateRefresh(now: day1, calendar: utc))
        state.update([recent, older], now: day1, inDrafts: false, calendar: utc, locale: us)
        XCTAssertFalse(state.needsDateRefresh(now: day1, calendar: utc))
        XCTAssertTrue(state.needsDateRefresh(now: day2, calendar: utc))
        XCTAssertEqual(state.displays[recent.id]?.showsDraftPrefix, true)

        let dayRollover = state.update([recent, older], now: day2, inDrafts: false, calendar: utc, locale: us)
        XCTAssertEqual(dayRollover.changed, [recent.id])
        XCTAssertEqual(state.displays[recent.id]?.date, "Yesterday")
        XCTAssertEqual(state.displays[older.id]?.date, "Dec 2, 2025")
        XCTAssertFalse(state.needsDateRefresh(now: day2, calendar: utc))

        let intoDrafts = state.update([recent, older], now: day2, inDrafts: true, calendar: utc, locale: us)
        XCTAssertEqual(intoDrafts.changed, [recent.id])
        XCTAssertEqual(state.displays[recent.id]?.showsDraftPrefix, false)
        XCTAssertEqual(state.showingDrafts, true)
    }

    func testImmediatePruningRemovesDroppedRowsAndDisplays() {
        var state = MailListHostState()
        let now = moment(2026, 10, 5, 10, 0)
        let rowA = row("A", rank: 0, date: now)
        let rowB = row("B", rank: 1, date: now)

        state.update([rowA, rowB], now: now, inDrafts: false, deferRetirement: false, calendar: utc, locale: us)
        let removed = state.update([rowA], now: now, inDrafts: false, deferRetirement: false, calendar: utc, locale: us)

        XCTAssertTrue(removed.removed)
        XCTAssertEqual(removed.retired, [])
        XCTAssertEqual(state.order, [rowA.id])
        XCTAssertNotNil(state.rows[rowA.id])
        XCTAssertNil(state.rows[rowB.id])
        XCTAssertNil(state.displays[rowB.id])
        XCTAssertTrue(state.retiredRows.isEmpty)
    }

    func testDeferredRetirementRetainsRowsUntilMatchingGenerationPrunesAndRestoresReappearingRows() {
        var state = MailListHostState()
        let now = moment(2026, 10, 5, 10, 0)
        let rowA = row("A", rank: 0, date: now)
        let rowB = row("B", rank: 1, date: now)
        let rowC = row("C", rank: 2, date: now)

        let gen1 = state.update([rowA, rowB, rowC], now: now, inDrafts: false, deferRetirement: true, calendar: utc, locale: us)
        XCTAssertEqual(gen1.generation, 1)
        XCTAssertEqual(state.snapshotGeneration, 1)

        let gen2 = state.update([rowA], now: now, inDrafts: false, deferRetirement: true, calendar: utc, locale: us)
        XCTAssertEqual(gen2.generation, 2)
        XCTAssertEqual(gen2.retired, [rowB.id, rowC.id])
        XCTAssertTrue(gen2.removed)
        XCTAssertEqual(state.retiredRows[rowB.id], 2)
        XCTAssertEqual(state.retiredRows[rowC.id], 2)
        XCTAssertNotNil(state.rows[rowB.id])
        XCTAssertNotNil(state.displays[rowB.id])

        let gen3 = state.update([rowA, rowB], now: now, inDrafts: false, deferRetirement: true, calendar: utc, locale: us)
        XCTAssertEqual(gen3.generation, 3)
        XCTAssertNil(state.retiredRows[rowB.id])
        XCTAssertEqual(state.retiredRows[rowC.id], 2)

        state.pruneRetired(gen2.retired, generation: gen2.generation)
        XCTAssertNotNil(state.rows[rowB.id])
        XCTAssertNotNil(state.displays[rowB.id])
        XCTAssertNil(state.rows[rowC.id])
        XCTAssertNil(state.displays[rowC.id])
        XCTAssertNil(state.retiredRows[rowC.id])

        let gen4 = state.update([rowA], now: now, inDrafts: false, deferRetirement: true, calendar: utc, locale: us)
        XCTAssertEqual(gen4.generation, 4)
        XCTAssertEqual(state.retiredRows[rowB.id], 4)

        state.pruneRetired([rowB.id], generation: gen2.generation)
        XCTAssertNotNil(state.rows[rowB.id])

        state.pruneRetired(gen4.retired, generation: gen4.generation)
        XCTAssertNil(state.rows[rowB.id])
        XCTAssertNil(state.displays[rowB.id])
        XCTAssertTrue(state.retiredRows.isEmpty)
    }

    func testClassifyDistinguishesViewResetWindowShiftAndIncrementalUpdates() {
        let key1 = MailOrderKey(group: 0, sortKey: 100, tie: 0)
        let key2 = MailOrderKey(group: 0, sortKey: 50, tie: 0)
        var state = MailListHostState(shown: shown(windowBefore: key1, viewKey: "inbox"))

        XCTAssertEqual(state.classify(shown(windowBefore: key1, viewKey: "inbox")), .incremental)
        XCTAssertEqual(state.classify(shown(windowBefore: key2, viewKey: "inbox")), .shiftWindow)
        XCTAssertEqual(state.shownWindow, key2)
        XCTAssertEqual(state.classify(shown(windowBefore: key2, viewKey: "inbox")), .incremental)

        XCTAssertEqual(state.classify(shown(windowBefore: key1, viewKey: "sent")), .resetView)
        XCTAssertEqual(state.shownViewKey, "sent")
        XCTAssertEqual(state.shownWindow, key1)
    }

    func testHostBridgeCoalescesViewportAndRespectsScopeAndDuplicateGuards() {
        var queued: [@MainActor () -> Void] = []
        let bridge = MailListHostBridge { work in
            queued.append(work)
        }
        let inbox = MailScope(place: .mailbox(.inbox))
        let sent = MailScope(place: .mailbox(.sent))
        var activeScope = inbox
        var activeViewport: MailViewport?
        var delivered: [MailViewport] = []

        let rowA = row("A", rank: 0)
        let rowB = row("B", rank: 1)
        let first = MailViewport(firstRow: rowA.id, key: rowA.key, offset: 4, rowsOnScreen: 10)
        let second = MailViewport(firstRow: rowB.id, key: rowB.key, offset: 12, rowsOnScreen: 10)

        bridge.enqueueViewport(
            first,
            scope: activeScope,
            currentScope: { activeScope },
            currentViewport: { activeViewport },
            deliver: { delivered.append($0) }
        )
        bridge.enqueueViewport(
            second,
            scope: activeScope,
            currentScope: { activeScope },
            currentViewport: { activeViewport },
            deliver: { delivered.append($0) }
        )
        XCTAssertEqual(queued.count, 1)

        queued.removeFirst()()
        XCTAssertEqual(delivered, [second])

        activeViewport = second
        bridge.enqueueViewport(
            second,
            scope: activeScope,
            currentScope: { activeScope },
            currentViewport: { activeViewport },
            deliver: { delivered.append($0) }
        )
        XCTAssertEqual(queued.count, 1)
        queued.removeFirst()()
        XCTAssertEqual(delivered, [second])

        activeViewport = nil
        bridge.enqueueViewport(
            first,
            scope: activeScope,
            currentScope: { activeScope },
            currentViewport: { activeViewport },
            deliver: { delivered.append($0) }
        )
        activeScope = sent
        queued.removeFirst()()
        XCTAssertEqual(delivered, [second])
    }

    func testHostBridgeBindsShownFeedAndHostCommands() {
        let session = MailSession(
            source: MailFixtureSource(),
            now: moment(2026, 10, 5, 9, 0),
            deviceName: "Test",
            isSample: true
        ) { _, _ in }
        let bridge = MailListHostBridge()
        var subscriptions: Set<AnyCancellable> = []
        var shownCount = 0
        var revealed: [(MailConversationID, MailDirection?)] = []
        var scrolledToTop = 0
        var restored: [MailViewport] = []

        bridge.bind(
            session: session,
            into: &subscriptions,
            onShown: { _ in shownCount += 1 },
            onReveal: { id, beyond in revealed.append((id, beyond)) },
            onScrollToTop: { scrolledToTop += 1 },
            onRestore: { viewport in restored.append(viewport) }
        )

        XCTAssertEqual(shownCount, 0)

        let rowA = row("A", rank: 0)
        session.send(.snapshot(MailListSnapshot(
            scope: session.scope,
            rows: [rowA],
            total: MailCount(value: 1, isAtLeast: false),
            hasMore: false,
            stillLoading: 0,
            isRebuilding: false,
            remote: nil,
            coverage: nil,
            appliedThrough: 1
        )))
        XCTAssertEqual(shownCount, 1)

        let viewport = MailViewport(firstRow: rowA.id, key: rowA.key, offset: 8, rowsOnScreen: 6)
        session.hostCommands.send(.reveal(rowA.id, beyond: .older))
        session.hostCommands.send(.scrollToTop)
        session.hostCommands.send(.restore(viewport))

        XCTAssertEqual(revealed.count, 1)
        XCTAssertEqual(revealed.first?.0, rowA.id)
        XCTAssertEqual(revealed.first?.1, .older)
        XCTAssertEqual(scrolledToTop, 1)
        XCTAssertEqual(restored, [viewport])
    }
}
