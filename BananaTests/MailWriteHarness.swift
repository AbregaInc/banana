#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailWriteHarness {
    let manual: ManualMailClock
    var source: MailFixtureSource!
    var session: MailSession!
    var toasts: [MailToast] = []
    var toastUndo: (@MainActor () -> Void)?
    var timers: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []

    static let account = MailFixtureConversations.account

    init(manual: ManualMailClock = ManualMailClock(), defaults: UserDefaults? = nil, device: String = "Mac") {
        self.manual = manual
        source = MailFixtureSource(clock: { manual.now }, wakeClock: manual, defaults: defaults)
        session = MailSession(
            source: source, now: source.now, deviceName: device,
            timers: MailTimers { [unowned self] delay, work in
                self.timers.append((delay, work, false))
                let index = self.timers.count - 1
                return { self.timers[index].cancelled = true }
            },
            clock: { manual.now },
            present: { [unowned self] toast, undo in
                self.toasts.append(toast)
                self.toastUndo = undo
            })
        session.enter()
    }

    var now: Date { manual.now }
    var composer: MailComposerModel? { session.composer }

    func id(_ key: String) -> MailConversationID {
        MailConversationID(account: Self.account, thread: key)
    }

    func conversation(_ key: String) async -> MailConversation? {
        await source.conversation(id(key))
    }

    func thread(_ key: String) async throws -> MailConversation {
        let found = await source.conversation(id(key))
        return try XCTUnwrap(found, "no conversation \(key)")
    }

    func lastMessage(_ key: String = "q3") async throws -> MailMessage {
        let conversation = try await thread(key)
        return try XCTUnwrap(conversation.messages.last)
    }

    func reply(to key: String, _ start: (MailConversationID) -> MailComposeStart = { .reply($0) }) async -> MailComposerModel {
        session.begin(start(id(key)), requestFocus: false)
        let composer = self.composer!
        await composer.waitForDraft()
        return composer
    }

    func newMessage() async -> MailComposerModel {
        session.begin(.new, requestFocus: false)
        let composer = self.composer!
        await composer.waitForDraft()
        return composer
    }

    @discardableResult
    func press(_ key: Character, shift: Bool = false) -> Bool {
        session.handle(.character(Character(key.lowercased())), shift: shift,
                       typed: shift ? key.uppercased() : String(key))
    }

    func rows(_ mailbox: MailMailbox) -> [MailRow] {
        var rows: [MailRow] = []
        let watching = source.observeList(MailScope(place: .mailbox(mailbox)), limit: 100) { rows = $0.rows }
        watching.cancel()
        return rows
    }

    func count(_ mailbox: MailMailbox) -> Int? {
        var counts: [MailMailbox: MailPlaceCount] = [:]
        let watching = source.observePlaces { counts = $0.mailboxCounts }
        watching.cancel()
        return counts[mailbox]?.total.value
    }

    func later(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    static func ephemeralDefaults() -> UserDefaults {
        let name = "mail-write-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
#endif
