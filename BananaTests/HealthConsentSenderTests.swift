import XCTest

@MainActor
final class HealthConsentSenderTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites = []
    }

    private func defaults() -> UserDefaults {
        let name = "health-consent-\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    func testAConsentTappedOfflineIsSavedAndSentUntilTheServiceHasIt() async {
        let store = defaults()
        var reaches = [false, false, true]
        var sent: [Bool] = []
        var confirmed: [Bool] = []
        var lines: [String] = []
        let sender = HealthConsentSender(defaults: store, delay: { _ in 0 }, sleep: { _ in },
                                         send: { sent.append($0); return reaches.removeFirst() },
                                         confirmed: { confirmed.append($0) }, journal: { lines.append($0) })
        sender.use(account: "account-1")
        sender.answer(true, account: "account-1")
        XCTAssertEqual(store.object(forKey: HealthConsentSender.pendingKey("account-1")) as? Bool, true, "saved before any send")
        await sender.settled()
        XCTAssertEqual(sent, [true, true, true])
        XCTAssertEqual(confirmed, [true])
        XCTAssertNil(sender.pending(for: "account-1"))
        XCTAssertEqual(lines.filter { $0.contains("didn't reach the service") }.count, 2)
        XCTAssertTrue(lines.contains("Health consent given: the service has it"))
    }

    func testAnAnswerKeptAcrossARelaunchIsSentWhenTheAccountIsBack() async {
        let store = defaults()
        let first = HealthConsentSender(defaults: store, delay: { _ in 3600 }, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) },
                                        send: { _ in false }, confirmed: { _ in })
        first.answer(true, account: "account-1")
        first.use(account: nil)
        var sent: [Bool] = []
        var confirmed: [Bool] = []
        let relaunched = HealthConsentSender(defaults: store, delay: { _ in 0 }, sleep: { _ in },
                                             send: { sent.append($0); return true }, confirmed: { confirmed.append($0) })
        relaunched.use(account: "account-1")
        await relaunched.settled()
        XCTAssertEqual(sent, [true])
        XCTAssertEqual(confirmed, [true])
        XCTAssertNil(relaunched.pending(for: "account-1"))
    }

    func testTheNewestAnswerIsTheOneThatStays() async {
        let store = defaults()
        var sent: [Bool] = []
        var confirmed: [Bool] = []
        var sender: HealthConsentSender!
        sender = HealthConsentSender(defaults: store, delay: { _ in 0 }, sleep: { _ in },
                                     send: { on in
                                         sent.append(on)
                                         if sent.count == 1 { sender.answer(false, account: "account-1") }
                                         return true
                                     },
                                     confirmed: { confirmed.append($0) })
        sender.answer(true, account: "account-1")
        await sender.settled()
        XCTAssertEqual(sent, [true, false])
        XCTAssertEqual(confirmed, [false], "a superseded answer is never applied")
        XCTAssertNil(sender.pending(for: "account-1"))
    }

    func testAnotherAccountsAnswerWaitsForThatAccount() async {
        let store = defaults()
        var sent: [Bool] = []
        let sender = HealthConsentSender(defaults: store, delay: { _ in 0 }, sleep: { _ in },
                                         send: { sent.append($0); return true }, confirmed: { _ in })
        store.set(false, forKey: HealthConsentSender.pendingKey("account-2"))
        sender.use(account: "account-1")
        await sender.settled()
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(sender.pending(for: "account-2"), false)
        sender.use(account: "account-2")
        await sender.settled()
        XCTAssertEqual(sent, [false])
    }
}
