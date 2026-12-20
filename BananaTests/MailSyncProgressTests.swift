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
        XCTAssertEqual(MailAccountStatus.detail(account(state: .notConnected), isOnline: true), "Not connected · reconnect required")
        XCTAssertEqual(MailAccountStatus.detail(account(state: .waitingForFirstOpen), isOnline: true), "Not connected · connect to check mail")
    }

    func testRecoveryActionMapsAccountFailuresToDirectControls() {
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(state: .notConnected), isOnline: true), .reconnect)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(state: .waitingForFirstOpen), isOnline: true), .reconnect)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .wrongAccount), isOnline: true), .reconnect)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .notAllowedByAdmin), isOnline: true), .settings)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .apiDisabled), isOnline: true), .settings)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .limited(until: Date())), isOnline: true), .retry)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .bytesSpent(until: Date())), isOnline: true), .retry)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(health: .offline), isOnline: true), .retry)
        XCTAssertEqual(MailAccountStatus.recoveryAction(for: account(), isOnline: false), .retry)
    }

    func testFirstOrOverdueCheckShowsStatusUntilItFinishes() {
        XCTAssertEqual(MailHeaderStatus(accounts: [account(checking: true)], scope: inbox, isOnline: true), .checking)
        XCTAssertFalse(MailHeaderStatus.checking.isInteractive)
        XCTAssertNil(MailHeaderStatus(accounts: [account()], scope: inbox, isOnline: true))
        XCTAssertNil(MailHeaderStatus(accounts: [account(health: .catchingUp, older: true)], scope: inbox, isOnline: true))
    }

    func testSingleAccountActionRequiredAndPausedErrorsSurfaceInHeader() {
        for health in [MailSyncHealth.wrongAccount, .notAllowedByAdmin, .apiDisabled] {
            let status = MailHeaderStatus(accounts: [account(health: health)], scope: inbox, isOnline: true)
            XCTAssertEqual(status, .actionRequired(affected: 1, total: 1))
            XCTAssertEqual(status?.title, "Action needed")
            XCTAssertEqual(status?.severity, .error)
            XCTAssertEqual(status?.isInteractive, true)
        }
        for state in [MailAccountState.notConnected, .waitingForFirstOpen] {
            let status = MailHeaderStatus(accounts: [account(state: state)], scope: inbox, isOnline: true)
            XCTAssertEqual(status, .actionRequired(affected: 1, total: 1))
            XCTAssertEqual(status?.isInteractive, true)
        }
        for health in [MailSyncHealth.limited(until: Date()), .bytesSpent(until: Date())] {
            let status = MailHeaderStatus(accounts: [account(health: health)], scope: inbox, isOnline: true)
            XCTAssertEqual(status, .paused(affected: 1, total: 1))
            XCTAssertEqual(status?.title, "Sync paused")
            XCTAssertEqual(status?.severity, .warning)
            XCTAssertEqual(status?.isInteractive, true)
        }
    }

    func testPriorityOrdersOfflineThenActionRequiredThenPausedThenUnavailableThenChecking() {
        let actionAccount = account("noor@plan.example", health: .wrongAccount)
        let pausedAccount = account("work@plan.example", health: .limited(until: Date()))
        let offlineAccount = account("studio@plan.example", health: .offline)
        let checkingAccount = account("extra@plan.example", checking: true)

        XCTAssertEqual(
            MailHeaderStatus(accounts: [actionAccount, pausedAccount, offlineAccount, checkingAccount], scope: inbox, isOnline: false),
            .offline
        )
        XCTAssertEqual(
            MailHeaderStatus(accounts: [actionAccount, pausedAccount, offlineAccount, checkingAccount], scope: inbox, isOnline: true),
            .actionRequired(affected: 1, total: 4)
        )
        XCTAssertEqual(
            MailHeaderStatus(accounts: [pausedAccount, offlineAccount, checkingAccount], scope: inbox, isOnline: true),
            .paused(affected: 1, total: 3)
        )
        XCTAssertEqual(
            MailHeaderStatus(accounts: [offlineAccount, checkingAccount], scope: inbox, isOnline: true),
            .partiallyUnavailable(affected: 1, total: 2)
        )
        XCTAssertEqual(
            MailHeaderStatus(accounts: [checkingAccount], scope: inbox, isOnline: true),
            .checking
        )
    }

    func testOfflineTakesPrecedenceAndRequiresScopedAccount() {
        XCTAssertEqual(MailHeaderStatus(accounts: [account(checking: true)], scope: inbox, isOnline: false), .offline)
        XCTAssertEqual(MailHeaderStatus(accounts: [account(state: .notConnected)], scope: inbox, isOnline: false), .offline)
        XCTAssertNil(MailHeaderStatus(accounts: [], scope: inbox, isOnline: false))
    }

    func testPartialMultiAccountOutagesSurfaceCountsWithoutMarkingHealthyAccountsOffline() {
        let failed = account("noor@plan.example", health: .offline)
        let healthy = account("work@plan.example")
        let paused = account("studio@plan.example", health: .limited(until: Date()))

        XCTAssertEqual(MailHeaderStatus(accounts: [failed], scope: inbox, isOnline: true), .unavailable)
        let partialUnavailable = MailHeaderStatus(accounts: [failed, healthy], scope: inbox, isOnline: true)
        XCTAssertEqual(partialUnavailable, .partiallyUnavailable(affected: 1, total: 2))
        XCTAssertEqual(partialUnavailable?.title, "1 account couldn’t sync")

        let partialPaused = MailHeaderStatus(accounts: [healthy, paused], scope: inbox, isOnline: true)
        XCTAssertEqual(partialPaused, .paused(affected: 1, total: 2))
        XCTAssertEqual(partialPaused?.title, "1 account paused")

        let disconnected = account("noor@plan.example", state: .notConnected)
        let partialAction = MailHeaderStatus(accounts: [disconnected, healthy], scope: inbox, isOnline: true)
        XCTAssertEqual(partialAction, .actionRequired(affected: 1, total: 2))
        XCTAssertEqual(partialAction?.title, "1 account needs attention")

        let accountInbox = MailScope(place: .mailbox(.inbox), account: failed.id.uppercased())
        XCTAssertEqual(MailHeaderStatus(accounts: [failed, healthy], scope: accountInbox, isOnline: true), .unavailable)
        let workLabel = MailScope(place: .label(account: healthy.id, id: "label"))
        XCTAssertNil(MailHeaderStatus(accounts: [failed, healthy], scope: workLabel, isOnline: true))
    }

    func testAffectedAccountsFiltersHealthyAccountsAndSortsBySeverity() {
        let healthy = account("work@plan.example")
        let offline = account("studio@plan.example", health: .offline)
        let paused = account("billing@plan.example", health: .bytesSpent(until: Date()))
        let action = account("noor@plan.example", health: .wrongAccount)

        let affected = MailHeaderStatus.affectedAccounts(
            from: [healthy, offline, paused, action],
            scope: inbox,
            isOnline: true
        )
        XCTAssertEqual(affected.map(\.id), [action.id, paused.id, offline.id])

        let offlineAffected = MailHeaderStatus.affectedAccounts(
            from: [healthy, action],
            scope: inbox,
            isOnline: false
        )
        XCTAssertEqual(offlineAffected.map(\.id), [action.id, healthy.id])
    }

    func testSearchKeepsItsOwnStatus() {
        let search = MailScope(place: .search("Dentist"))
        XCTAssertNil(MailHeaderStatus(accounts: [account(checking: true)], scope: search, isOnline: true))
        XCTAssertNil(MailHeaderStatus(accounts: [account()], scope: search, isOnline: false))
        XCTAssertNil(MailHeaderStatus(accounts: [account(health: .wrongAccount)], scope: search, isOnline: true))
        XCTAssertTrue(MailHeaderStatus.affectedAccounts(from: [account(health: .wrongAccount)], scope: search, isOnline: true).isEmpty)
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
