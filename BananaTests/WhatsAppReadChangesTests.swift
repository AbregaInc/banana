import XCTest

@MainActor
final class WhatsAppReadChangesTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let owner = "15550001111@s.whatsapp.net"
    private let group = "120363000000000001@g.us"
    private var folder: URL!
    private let clock = Clock()
    private var delivered: [WhatsAppReadChange] = []
    private var answers: [WhatsAppReadDelivery?] = []
    private var journal: [String] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func changes(starting: Bool = true) -> WhatsAppReadChanges {
        let changes = WhatsAppReadChanges(file: folder.appendingPathComponent("pending-whatsapp-reads.json"),
                                          now: { [clock] in clock.now }, jitter: { 1 },
                                          journal: { [weak self] in self?.journal.append($0) })
        if starting {
            changes.start { [weak self] change in
                guard let self else { return }
                delivered.append(change)
                if !answers.isEmpty, let failure = answers.removeFirst() { throw failure }
            }
        }
        return changes
    }

    private func read(through: String? = "3EB0SHOWN", _ read: Bool = true) -> WhatsAppReadChange {
        WhatsAppReadChange(account: owner, chat: group, through: through, read: read)
    }

    private func summary(unread: Bool, last: Date) -> MessagesChatSummary {
        MessagesChatSummary(jid: group, title: "Plan group", preview: "Noor: see you there", lastDate: last,
                            isUnread: unread, isArchived: false, isGroup: true, isDraft: false)
    }

    func testAReadIsSavedAndShownBeforeWhatsAppHasItAndOutlivesARelaunch() throws {
        let first = changes(starting: false)
        try first.record(read())
        XCTAssertEqual(first.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)), true)

        let relaunched = changes(starting: false)
        XCTAssertEqual(relaunched.queue.changes.map(\.change), [read()])
        XCTAssertEqual(relaunched.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)), true)
    }

    func testAReadWaitsWhileWhatsAppIsOutOfReachAndGoesWhenItIsBack() async throws {
        answers = [.waiting("WhatsApp is offline."), nil]
        let changes = changes()
        let id = try changes.record(read())
        let first = await changes.settle(id)
        XCTAssertEqual(first, .waiting)
        XCTAssertEqual(changes.queue.entry(id)?.lastError, "WhatsApp is offline.")
        XCTAssertEqual(journal, ["waiting, try 1: WhatsApp is offline."])
        XCTAssertEqual(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)), true)

        changes.retryWaiting()
        await changes.queue.drain()
        XCTAssertEqual(delivered, [read(), read()])
        XCTAssertTrue(changes.queue.changes.isEmpty)
        XCTAssertEqual(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)), true)

        clock.now = clock.now.addingTimeInterval(WhatsAppReadChanges.confirmationWindow)
        XCTAssertNil(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-600)))
    }

    func testARefusedReadIsDroppedSaysWhyAndTheChatShowsUnreadAgain() async throws {
        answers = [.refused("not connected; chat state timeout")]
        var refused: [WhatsAppReadChange] = []
        let changes = changes()
        changes.onRefused = { refused.append($0) }
        let id = try changes.record(read(through: nil))
        let outcome = await changes.settle(id)
        XCTAssertEqual(outcome, .refused("not connected; chat state timeout"))
        XCTAssertTrue(changes.queue.changes.isEmpty)
        XCTAssertEqual(refused, [read(through: nil)])
        XCTAssertEqual(journal, ["given up: not connected; chat state timeout"])
        XCTAssertNil(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)))
    }

    func testAReadWhatsAppTookIsDone() async throws {
        let changes = changes()
        let id = try changes.record(read())
        let outcome = await changes.settle(id)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(delivered, [read()])
        XCTAssertTrue(journal.isEmpty)
    }

    func testTheLatestChoiceForAChatReplacesWhatHasNotGoneYet() throws {
        let changes = changes(starting: false)
        let shown = try changes.record(read(through: "3EB0FIRST"))
        XCTAssertEqual(try changes.record(read(through: "3EB0FIRST")), shown)
        try changes.record(read(through: "3EB0SECOND"))
        XCTAssertEqual(changes.queue.changes.map(\.change.through), ["3EB0SECOND"])

        try changes.record(read(through: nil, false))
        XCTAssertEqual(changes.queue.changes.map(\.change), [read(through: nil, false)])
        XCTAssertEqual(changes.shownRead(account: owner, chat: group, lastMessage: clock.now), false)

        try changes.record(read(through: "3EB0THIRD"))
        XCTAssertEqual(changes.queue.changes.map(\.change), [read(through: nil, false), read(through: "3EB0THIRD")])

        try changes.record(WhatsAppReadChange(account: owner, chat: "120363000000000002@g.us", through: nil, read: true))
        XCTAssertEqual(changes.queue.changes.count, 3)
    }

    func testReadingAgainWhileAnEarlierReadIsSendingEndsRead() async throws {
        let changes = changes(starting: false)
        var recorded: [UUID] = []
        changes.start { [weak self] change in
            guard let self else { return }
            delivered.append(change)
            guard recorded.count == 1 else { return }
            recorded.append(try changes.record(read(through: nil, false)))
            recorded.append(try changes.record(read()))
            throw WhatsAppReadDelivery.waiting("WhatsApp is offline.")
        }
        recorded.append(try changes.record(read()))
        await changes.queue.drain()
        XCTAssertEqual(recorded.count, 3)
        XCTAssertNotEqual(recorded[2], recorded[0])
        XCTAssertEqual(delivered, [read(), read(through: nil, false), read()])
        XCTAssertTrue(changes.queue.changes.isEmpty)
        XCTAssertEqual(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(-60)), true)
    }

    func testANewerMessageIsNotHiddenByAnEarlierRead() throws {
        let changes = changes(starting: false)
        try changes.record(read())
        XCTAssertNil(changes.shownRead(account: owner, chat: group, lastMessage: clock.now.addingTimeInterval(1)))
        XCTAssertNil(changes.shownRead(account: "15550002222@s.whatsapp.net", chat: group, lastMessage: nil))
    }

    func testTheInboxRowTakesTheReadAtOnce() throws {
        let changes = changes(starting: false)
        let unread = summary(unread: true, last: clock.now.addingTimeInterval(-60))
        XCTAssertEqual(changes.applying(to: unread, account: owner), unread)
        try changes.record(read())
        let shown = changes.applying(to: unread, account: owner)
        XCTAssertFalse(shown.isUnread)
        XCTAssertEqual(shown.preview, unread.preview)
        XCTAssertEqual(changes.applying(to: unread, account: nil), unread)

        try changes.record(read(through: nil, false))
        XCTAssertTrue(changes.applying(to: summary(unread: false, last: clock.now.addingTimeInterval(-60)), account: owner).isUnread)
    }
}
