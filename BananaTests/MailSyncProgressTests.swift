import XCTest

final class MailSyncProgressTests: XCTestCase {
    private let inbox = MailScope(place: .mailbox(.inbox))

    private func account(_ id: String = "noor@plan.example", health: MailSyncHealth = .live,
                         state: MailAccountState = .connected, checking: Bool = false,
                         older: Bool = false) -> MailAccount {
        MailAccount(id: id, shortName: id, state: state, health: health, lastSyncAt: nil,
                    identities: [], keptAfterRemoval: 0, checkingForNewMail: checking, downloadingOlderMail: older)
    }

    func testSettingsAccountRowSaysWhenMailWasLastChecked() {
        var noor = account()
        XCTAssertEqual(MailAccountStatus.checked(noor), "Connected")
        let today = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date())!
        noor.lastSyncAt = today
        XCTAssertEqual(MailAccountStatus.checked(noor), "Last checked " + today.formatted(date: .omitted, time: .shortened))
        let earlier = Calendar.current.date(byAdding: .day, value: -3, to: today)!
        noor.lastSyncAt = earlier
        XCTAssertEqual(MailAccountStatus.checked(noor), "Last checked " + earlier.formatted(date: .abbreviated, time: .shortened))
    }

    func testSettingsAccountRowExplainsWhyMailIsNotArriving() {
        XCTAssertNil(MailAccountStatus.detail(account(), isOnline: true))
        XCTAssertEqual(MailAccountStatus.detail(account(), isOnline: false), "Offline")
        XCTAssertEqual(MailAccountStatus.detail(account(older: true), isOnline: false), "Older mail downloads when you’re online")
        XCTAssertEqual(MailAccountStatus.detail(account(older: true), isOnline: true), "Downloading older mail…")
        XCTAssertEqual(MailAccountStatus.detail(account(checking: true), isOnline: true), MailHeaderStatus.checking.title)
        XCTAssertEqual(MailAccountStatus.detail(account(health: .apiDisabled), isOnline: true), "Gmail API is disabled for this Google project")
        XCTAssertEqual(MailAccountStatus.detail(account(health: .notAllowedByAdmin), isOnline: true), "Gmail access is blocked by your organization")
        XCTAssertEqual(MailAccountStatus.detail(account(health: .wrongAccount), isOnline: true), "Google returned a different account · reconnect required")
        XCTAssertEqual(MailAccountStatus.detail(account(health: .offline), isOnline: true), "Couldn’t check mail · retrying automatically")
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

    func testEmptyMailboxResolvesConnectedDownloadingAndFailedStates() {
        let connected = [account()]
        XCTAssertEqual(MailMailboxEmptyState(accounts: connected, scope: inbox, remote: nil, isSample: false), .empty)
        XCTAssertEqual(MailMailboxEmptyState(accounts: connected, scope: inbox, remote: .pending, isSample: false), .downloading)
        XCTAssertEqual(MailMailboxEmptyState(accounts: connected, scope: inbox, remote: .failed, isSample: false), .failed)
        XCTAssertEqual(MailMailboxEmptyState(accounts: connected, scope: MailScope(place: .mailbox(.starred)), remote: nil, isSample: false), .empty)
    }

    func testEmptyMailboxShowsDownloadingDuringInitialSyncAndFirstOpen() {
        let syncing = [account(health: .firstSync)]
        let waiting = [account(state: .waitingForFirstOpen)]
        XCTAssertEqual(MailMailboxEmptyState(accounts: syncing, scope: inbox, remote: nil, isSample: false), .downloading)
        XCTAssertEqual(MailMailboxEmptyState(accounts: waiting, scope: inbox, remote: nil, isSample: false), .downloading)
        XCTAssertEqual(MailMailboxEmptyState(accounts: syncing, scope: inbox, remote: .failed, isSample: false), .failed)
    }

    func testEmptyMailboxDistinguishesMissingAndUngrantedAccounts() {
        let ungranted = account(state: .notConnected)
        XCTAssertEqual(MailMailboxEmptyState(accounts: [], scope: inbox, remote: nil, isSample: false), .disconnected(account: nil))
        XCTAssertEqual(MailMailboxEmptyState(accounts: [ungranted], scope: inbox, remote: nil, isSample: false), .disconnected(account: ungranted.id))
    }

    func testSampleEmptyMailboxStaysEmptyRegardlessOfAccounts() {
        XCTAssertEqual(MailMailboxEmptyState(accounts: [], scope: inbox, remote: nil, isSample: true), .empty)
        XCTAssertEqual(MailMailboxEmptyState(accounts: [account(state: .notConnected)], scope: inbox, remote: .failed, isSample: true), .empty)
        XCTAssertEqual(MailMailboxEmptyState(accounts: [account(health: .firstSync)], scope: inbox, remote: .pending, isSample: true), .empty)
    }

    func testScopedMailboxesAndLabelsIsolateAccountConnectionState() {
        let connected = account("noor@plan.example")
        let disconnected = account("work@plan.example", state: .notConnected)
        let syncing = account("sync@plan.example", health: .firstSync)
        let accounts = [connected, disconnected]

        XCTAssertEqual(MailMailboxEmptyState(accounts: accounts, scope: inbox, remote: nil, isSample: false), .empty)

        let disconnectedInbox = MailScope(place: .mailbox(.inbox), account: disconnected.id.uppercased())
        XCTAssertEqual(MailMailboxEmptyState(accounts: accounts, scope: disconnectedInbox, remote: nil, isSample: false), .disconnected(account: disconnected.id))

        let connectedInbox = MailScope(place: .mailbox(.inbox), account: connected.id)
        XCTAssertEqual(MailMailboxEmptyState(accounts: accounts, scope: connectedInbox, remote: nil, isSample: false), .empty)

        let disconnectedLabel = MailScope(place: .label(account: disconnected.id, id: "label"))
        XCTAssertEqual(MailMailboxEmptyState(accounts: accounts, scope: disconnectedLabel, remote: nil, isSample: false), .disconnected(account: disconnected.id))

        let connectedLabel = MailScope(place: .label(account: connected.id, id: "label"))
        XCTAssertEqual(MailMailboxEmptyState(accounts: accounts, scope: connectedLabel, remote: nil, isSample: false), .empty)

        let connectedWithSyncing = [connected, syncing]
        XCTAssertEqual(MailMailboxEmptyState(accounts: connectedWithSyncing, scope: inbox, remote: nil, isSample: false), .downloading)
        XCTAssertEqual(MailMailboxEmptyState(accounts: connectedWithSyncing, scope: connectedInbox, remote: nil, isSample: false), .empty)
        let syncingLabel = MailScope(place: .label(account: syncing.id, id: "label"))
        XCTAssertEqual(MailMailboxEmptyState(accounts: connectedWithSyncing, scope: syncingLabel, remote: nil, isSample: false), .downloading)
    }
}
