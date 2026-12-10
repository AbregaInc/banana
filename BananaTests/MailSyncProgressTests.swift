import XCTest

final class MailSyncProgressTests: XCTestCase {
    private let inbox = MailScope(place: .mailbox(.inbox))

    private func account(_ id: String = "noor@plan.example", health: MailSyncHealth = .live,
                         state: MailAccountState = .connected, checking: Bool = false,
                         older: Bool = false) -> MailAccount {
        MailAccount(id: id, shortName: id, state: state, health: health, lastSyncAt: nil,
                    identities: [], keptAfterRemoval: 0, checkingForNewMail: checking, downloadingOlderMail: older)
    }

    func testFirstOrOverdueCheckShowsStatusUntilItFinishes() {
        XCTAssertEqual(MailHeaderStatus(accounts: [account(checking: true)], scope: inbox, isOnline: true), .checking)
        XCTAssertNil(MailHeaderStatus(accounts: [account()], scope: inbox, isOnline: true))
    }

    func testArchiveAndProviderPausesStayInAccountDetails() {
        let accounts = [account(health: .catchingUp, older: true), account("work@plan.example", health: .limited(until: Date()))]
        XCTAssertNil(MailHeaderStatus(accounts: accounts, scope: inbox, isOnline: true))
    }

    func testOfflineTakesPrecedenceOverCheckingAndRequiresConnectedMail() {
        XCTAssertEqual(MailHeaderStatus(accounts: [account(checking: true)], scope: inbox, isOnline: false), .offline)
        XCTAssertNil(MailHeaderStatus(accounts: [account(state: .notConnected)], scope: inbox, isOnline: false))
        XCTAssertNil(MailHeaderStatus(accounts: [], scope: inbox, isOnline: false))
    }

    func testProviderFailureDoesNotMakeOtherAccountsLookOffline() {
        let failed = account(health: .offline)
        let healthy = account("work@plan.example")
        XCTAssertEqual(MailHeaderStatus(accounts: [failed], scope: inbox, isOnline: true), .unavailable)
        XCTAssertNil(MailHeaderStatus(accounts: [failed, healthy], scope: inbox, isOnline: true))
        let accountInbox = MailScope(place: .mailbox(.inbox), account: failed.id.uppercased())
        XCTAssertEqual(MailHeaderStatus(accounts: [failed, healthy], scope: accountInbox, isOnline: true), .unavailable)
        let workLabel = MailScope(place: .label(account: healthy.id, id: "label"))
        XCTAssertNil(MailHeaderStatus(accounts: [failed, healthy], scope: workLabel, isOnline: true))
    }

    func testSearchKeepsItsOwnStatus() {
        let search = MailScope(place: .search("Dentist"))
        XCTAssertNil(MailHeaderStatus(accounts: [account(checking: true)], scope: search, isOnline: true))
        XCTAssertNil(MailHeaderStatus(accounts: [account()], scope: search, isOnline: false))
    }
}
