#if !BANANA_PUBLIC
import Foundation
import Combine

struct MailConversationID: Hashable, Codable, Sendable {
    let account: String
    let thread: String

    var text: String { account + "|" + thread }

    var gmailURL: URL? {
        guard !thread.hasPrefix("local:"),
              let who = account.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return URL(string: "https://mail.google.com/mail/u/\(who)/#all/\(thread)")
    }
}

extension MailConversationID {
    init?(text: String) {
        guard let bar = text.lastIndex(of: "|") else { return nil }
        let account = String(text[..<bar])
        let thread = String(text[text.index(after: bar)...])
        guard !account.isEmpty, !thread.isEmpty else { return nil }
        self.init(account: account, thread: thread)
    }

    static let whatsAppAccountPrefix = "whatsapp:"

    static func whatsApp(account: String, chat: String) -> MailConversationID {
        MailConversationID(account: whatsAppAccountPrefix + account, thread: chat)
    }

    var isWhatsApp: Bool {
        account.hasPrefix(Self.whatsAppAccountPrefix)
    }

    var whatsAppOwner: String? {
        guard isWhatsApp else { return nil }
        return String(account.dropFirst(Self.whatsAppAccountPrefix.count))
    }

    var whatsAppChatJID: String? {
        isWhatsApp ? thread : nil
    }
}

struct MailMessageID: Hashable, Codable, Sendable {
    let account: String
    let message: String
}

struct MailDraftID: Hashable, Codable, Sendable {
    let raw: String

    private static let rowPrefix = "draft-row:"

    var rowThread: String { Self.rowPrefix + raw }
    static func fromRowThread(_ thread: String) -> Self? {
        guard thread.hasPrefix(rowPrefix), thread.count > rowPrefix.count else { return nil }
        return Self(raw: String(thread.dropFirst(rowPrefix.count)))
    }
}

struct MailAttachmentID: Hashable, Codable, Sendable {
    let message: MailMessageID
    let part: String
}

struct MailOrderKey: Hashable, Comparable, Codable, Sendable {
    let group: Int
    let sortKey: Int64
    let tie: Int64

    static func < (a: MailOrderKey, b: MailOrderKey) -> Bool {
        (-a.group, a.sortKey, a.tie) < (-b.group, b.sortKey, b.tie)
    }
}

enum MailSyncLimit: String, Codable, CaseIterable, Sendable {
    case oneMonth, threeMonths, sixMonths, oneYear, everything
    static let standard = MailSyncLimit.sixMonths
}

enum MailMailbox: String, Codable, CaseIterable, Sendable {
    case inbox, starred, important, drafts, snoozed, sent, outbox, done, all, spam, trash, muted
}

enum MailPlace: Hashable, Codable, Sendable {
    case split(String)
    case mailbox(MailMailbox)
    case label(account: String, id: String)
    case search(String)
    case heldRemoval(account: String)
}

enum MailFilter: String, Codable, Sendable {
    case unread, starred, important, noReply, files, invites

    var supportsChats: Bool { self == .unread }
}

struct MailScope: Hashable, Codable, Sendable {
    var place: MailPlace
    var filters: Set<MailFilter> = []
    var account: String? = nil
    var before: MailOrderKey? = nil
    var localSearchOnly: Bool? = nil
    var includesChatHistory: Bool? = nil

    var isSearching: Bool {
        if case .search = place { return true }
        return false
    }

    var requiresDownloadedDetails: Bool {
        isSearching && (filters.contains(.files) || filters.contains(.invites))
    }

    var searchesProvider: Bool { isSearching && localSearchOnly != true && !requiresDownloadedDetails }

    func acceptsRowFlags(_ row: MailRow) -> Bool {
        if filters.contains(.unread), !row.isUnread { return false }
        if filters.contains(.starred), !row.isStarred { return false }
        if filters.contains(.important), !row.isImportant { return false }
        if filters.contains(.files), !row.hasAttachment { return false }
        if filters.contains(.invites), !row.isInvitation { return false }
        return true
    }

    func editingSearch(_ expression: String) -> Self {
        var next = self
        next.place = .search(expression)
        next.before = nil
        return next
    }
}

struct MailCount: Equatable, Codable, Sendable {
    var value: Int
    var isAtLeast: Bool
}

struct MailText: Equatable, Codable, Sendable {
    var blocks: [MailTextBlock]
}

struct MailTextBlock: Equatable, Codable, Sendable {
    enum Kind: Equatable, Codable, Sendable {
        case paragraph
        case quote(depth: Int)
        case item(ordered: Bool, depth: Int, number: Int?)
        case heading(level: Int)
        case preformatted
        case rule
        case fineprint
        indirect case picture(MailPicture)
        case table(MailTable)
    }
    var kind: Kind
    var runs: [MailTextRun]
}

struct MailTable: Equatable, Codable, Sendable {
    struct Cell: Equatable, Codable, Sendable {
        var runs: [MailTextRun]
        var header: Bool = false
    }
    var rows: [[Cell]]
}

struct MailPicture: Equatable, Codable, Hashable, Sendable {
    enum Source: Equatable, Codable, Hashable, Sendable {
        case remote(URL)
        case cid(String)
    }
    var source: Source
    var width: Int? = nil
    var height: Int? = nil
    var alt: String = ""
    var link: URL? = nil
}

struct MailTextRun: Equatable, Codable, Sendable {
    var text: String
    var style: MailTextStyle = []
    var link: URL?
}

struct MailTextStyle: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int
    static let bold = MailTextStyle(rawValue: 1)
    static let italic = MailTextStyle(rawValue: 2)
    static let underline = MailTextStyle(rawValue: 4)
    static let strikethrough = MailTextStyle(rawValue: 8)
    static let code = MailTextStyle(rawValue: 16)
}

struct MailFragment: Equatable, Codable, Sendable {
    let html: String
}

struct MailPerson: Hashable, Codable, Sendable {
    var name: String?
    var address: String
    var isMe: Bool
    var isKnown: Bool
    var fromTheirMail: Bool
}

struct MailLabelRef: Hashable, Codable, Sendable {
    var id: String
    var name: String
    var colorHex: String?
}

enum MailFailure: String, Codable, Sendable {
    case tooLarge, addressRejected, signedOut, accessMissing, notAllowedByAdmin
    case labelMissing, limitReached, internalError, other
}

enum MailRowReason: Equatable, Codable, Sendable {
    case asking(MailQuestion.ID, MailQuestion.Kind)
    case failedToSend(MailFailure)
    case changeRefused(MailFailure)
    case held(until: Date)
    case waitingToSend, sending, checkingSent
    case scheduled(Date, onThisDevice: Bool, isLate: Bool)
    case draft(firstLine: String, isAI: Bool = false)
    case backFromSnooze(due: Date, wasIfNoReply: Bool)
    case snoozed(until: Date, ifNoReply: Bool)
    case keptAfterRemoval
}

struct MailRow: Identifiable, Equatable, Codable, Sendable {
    let id: MailConversationID
    var key: MailOrderKey
    var date: Date
    var people: [MailPerson]
    var peopleTotal: Int
    var messageCount: Int
    var subject: String
    var snippet: String
    var isUnread, isStarred, isImportant, hasAttachment, isInvitation, inInbox, isMuted: Bool
    var hasPendingChange: Bool
    var fromGmailSearch: Bool
    var labels: [MailLabelRef]
    var reason: MailRowReason?
    var isOnDevice: Bool = true
    var actionBoundary: Int64? = nil
    var chatUnreadCount: Int? = nil
}

struct MailListSnapshot: Equatable, Codable, Sendable {
    var scope: MailScope
    var rows: [MailRow]
    var total: MailCount
    var hasMore: Bool
    var stillLoading: Int
    var isRebuilding: Bool
    var remote: MailRemoteSearch?
    var coverage: MailCoverage?
    var appliedThrough: UInt64
    var heldSince: Date? = nil
    var viewKey: String? = nil
    var forcesStructureMerge: Bool? = nil
    var selectLoadedRowsOnly: Bool? = nil
    var chatSearch: MailChatSearch? = nil
}

enum MailChatSearch: String, Codable, Sendable {
    case checking, more, limited
}

enum MailRemoteSearch: Equatable, Codable, Sendable {
    case pending, failed, offline, done(added: Int, more: Bool)
}

struct MailCoverage: Equatable, Codable, Sendable {
    var searched: Int
    var of: Int
}

enum MailBodyState: String, Codable, Sendable {
    case notOnDevice, preparing, text, designed, tooLarge
}

enum MailBodyNotice: String, Codable, Sendable {
    case tooLarge, truncated, shownAsText, designedLayout
}

struct MailPictureBox: Equatable, Sendable {
    var key: String
    var width: Int?
    var height: Int?
}

enum MailPictureGrant: String, Codable, Sendable {
    case sender, domain, everyone
}

enum MailPictureRule: Hashable, Codable, Sendable {
    case sender(String), domain(String), everyone
}

struct MailPictures: Equatable, Sendable {
    var boxes: [MailPictureBox]
    var waiting: Int
    var trackersRemoved: Int
    var offers: [MailPictureGrant] = []
    var sender: String? = nil
    var domain: String? = nil
    var shownBy: MailPictureRule? = nil
}

enum MailBody: Equatable, Sendable {
    case notOnDevice
    case text(MailText, quoteStartsAt: Int?, notices: [MailBodyNotice])
    indirect case designed(document: String, pictures: MailPictures, hasQuote: Bool,
                  plain: MailText, notices: [MailBodyNotice])
}

enum MailPresentation: Sendable {
    case onScreen, warming
}

struct MailSenderPolicyRemote: Codable, Equatable, Sendable {
    var blocked: Bool
    var revision: Int
    var operation: String?
}
enum MailSenderPolicyError: Error { case unavailable, conflict(MailSenderPolicyRemote) }
@MainActor final class MailSenderPolicyStatus: ObservableObject {
    @Published var blocked = false
    @Published var pending = false
    @Published var desiredBlocked = false
    @Published var failed = false
    @Published var loading = true
}

struct MailResource: Equatable, Sendable {
    var data: Data
    var mimeType: String
}

enum MailDelivery: Equatable, Sendable {
    case held(until: Date), waitingForNetwork, scheduled(Date), sending, checking
    case failed(MailFailure), asking(MailQuestion.ID, MailQuestion.Kind), sentLate(due: Date)
}

struct MailAttachment: Identifiable, Equatable, Sendable {
    let id: MailAttachmentID
    var name: String
    var mimeType: String
    var typeMismatch: Bool
    var bytes: Int
    var localFile: URL?
    var isBodyImage: Bool
    var isExecutable: Bool

    var isDocument: Bool { !isBodyImage || typeMismatch || isExecutable }
}

struct MailMessage: Identifiable, Equatable, Sendable {
    let id: MailMessageID
    var from: MailPerson
    var to, cc, bcc, replyTo: [MailPerson]
    var deliveredTo: String?
    var listName: String?
    var date: Date
    var isUnread, isMine: Bool
    var firstLine: String
    var body: MailBodyState
    var attachments: [MailAttachment]
    var delivery: MailDelivery?
    var draft: MailDraftID?
    var isUnsentDraft: Bool = false
    var isAutoSubmitted: Bool? = nil
    var isSenderUnverified: Bool = false

    var canReply: Bool {
        guard draft == nil, !isUnsentDraft else { return false }
        switch delivery {
        case nil, .sentLate?: return true
        default: return false
        }
    }
}

struct MailInvite: Equatable, Sendable {
    enum Method: String, Sendable {
        case request, cancel, reply, counter, other
    }
    var method: Method
    var uid: String
    var proposedStart: Date? = nil
    var proposedEnd: Date? = nil
    var start: Date? = nil
    var end: Date? = nil
    var isAllDay: Bool = false
    var summary: String? = nil
    var comment: String? = nil
    var organizer: MailInviteParty? = nil
    var attendees: [MailInviteParty] = []
    var sequence: Int = 0
    var recurrenceID: String? = nil
    var recurrence: [String] = []
    var location: String? = nil
    var notes: String? = nil
    var timeZone: String? = nil
    var startDay: String? = nil
    var endDay: String? = nil
    var timesUncertain: Bool = false
    var event: String? = nil
    var detailsRead: Bool = false

    func attendee(among addresses: Set<String>) -> MailInviteParty? {
        let mine = Set(addresses.map { $0.lowercased() })
        guard let organizer, !mine.contains(organizer.address.lowercased()) else { return nil }
        return attendees.first { mine.contains($0.address.lowercased()) }
    }
}

struct MailInviteParty: Codable, Equatable, Sendable {
    var address: String
    var name: String? = nil
    var status: String? = nil
    var role: String? = nil
}

enum MailUnsubscribe: Equatable, Sendable {
    case oneClick(URL), openPage(URL), compose(to: String, subject: String?)
}

struct MailConversation: Equatable, Sendable {
    let id: MailConversationID
    var subject: String
    var labels: [MailLabelRef]
    var inInbox, isStarred, isImportant, isMuted: Bool
    var snoozedUntil: Date?
    var system: MailMailbox?
    var messages: [MailMessage]
    var invite: MailInvite?
    var unsubscribe: MailUnsubscribe?
    var draft: MailDraftID?
    var draftPreview: MailDraft? = nil
    var newestIsMine: Bool
    var appliedThrough: UInt64
}

struct MailIdentity: Hashable, Codable, Sendable {
    var account: String
    var address: String
    var name: String?
    var isDefault: Bool
    var hasSignature: Bool
}

struct MailDraftPart: Equatable, Sendable {
    let fragment: MailFragment
    var body: MailBody

    var text: MailText? {
        switch body {
        case .text(let text, _, _): return text
        case .designed(_, _, _, let plain, _): return plain
        case .notOnDevice: return nil
        }
    }
}

struct MailDraftAttachment: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var name: String
    var bytes: Int
    var file: URL?
    var isExecutable: Bool
    var mimeType: String? = nil
    var contentID: String? = nil
}

enum MailDraftKind: Equatable, Sendable {
    case new(account: String?)
    case reply(to: MailMessageID), replyAll(to: MailMessageID), forward(MailMessageID)
    case toAddress([String], subject: String?)
}

struct MailSchedule: Equatable, Codable, Sendable {
    var at: Date
    var onThisDevice: Bool
    var isLate: Bool
}

struct MailDraftDiscard: Sendable {
    let viewed: MailDraft
    var unsaved: MailDraft? = nil
    var onlyIfUnsubmitted = false
}

struct MailDraft: Identifiable, Equatable, Sendable {
    enum SyncState: Equatable, Sendable { case local, gmail }
    var discardContent: MailDraft {
        var copy = self
        copy.editedAt = .distantPast
        copy.syncState = nil
        copy.receivedOvernight = nil
        copy.delivery = nil
        copy.encodedBytes = 0
        for index in copy.attachments.indices { copy.attachments[index].file = nil }
        return copy
    }

    var syncState: SyncState? = nil
    var editToken: String = "local"
    var draftContext: String?
    var attachmentMessageID: String?
    var receivedOvernight: Bool? = nil
    enum Format: String, Codable, Sendable {
        case banana, foreign
    }
    let id: MailDraftID
    var conversation: MailConversationID
    var account: String
    var isReply: Bool
    var isForward: Bool
    var from: MailIdentity
    var to, cc, bcc: [MailPerson]
    var subject: String
    var body: MailText
    var signature: MailDraftPart?
    var quote: MailDraftPart?
    var attachments: [MailDraftAttachment]
    var format: Format
    var schedule: MailSchedule?
    var remindIfNoReply: Date?
    var delivery: MailDelivery?
    var encodedBytes: Int
    var editedAt: Date
    var replyToMessage: MailMessageID? = nil
}

enum MailAccountState: Equatable, Sendable {
    case notConnected
    case waitingForFirstOpen
    case connected
}

enum MailSyncHealth: Equatable, Codable, Sendable {
    case live, offline, firstSync, catchingUp
    case limited(until: Date), bytesSpent(until: Date)
    case checking
    case apiDisabled, notAllowedByAdmin, wrongAccount
}

struct MailAccount: Identifiable, Equatable, Sendable {
    var id: String
    var shortName: String
    var state: MailAccountState
    var health: MailSyncHealth
    var lastSyncAt: Date?
    var identities: [MailIdentity]
    var keptAfterRemoval: Int
    var checkingForNewMail = false
    var downloadingOlderMail = false
}

enum MailAccountRecoveryAction: Equatable, Sendable {
    case reconnect, retry, settings
}

enum MailAccountStatus {
    static func checked(_ account: MailAccount) -> String {
        guard let lastSync = account.lastSyncAt else { return "Connected" }
        return "Last checked " + lastSync.formatted(
            date: Calendar.current.isDateInToday(lastSync) ? .omitted : .abbreviated,
            time: .shortened)
    }

    static func detail(_ account: MailAccount, isOnline: Bool) -> String? {
        switch account.state {
        case .notConnected: return "Not connected · reconnect required"
        case .waitingForFirstOpen: return "Not connected · connect to check mail"
        case .connected: break
        }
        if !isOnline { return account.downloadingOlderMail ? "Older mail downloads when you’re online" : "Offline" }
        switch account.health {
        case .offline: return "Couldn’t check mail · retrying automatically"
        case .limited(let date): return "Google limit · retry after " + date.formatted(date: .omitted, time: .shortened)
        case .bytesSpent(let date): return "Download budget reached · resumes " + date.formatted(date: .abbreviated, time: .shortened)
        case .apiDisabled: return "Gmail API is disabled for this Google project"
        case .notAllowedByAdmin: return "Gmail access is blocked by your organization"
        case .wrongAccount: return "Google returned a different account · reconnect required"
        case .live, .firstSync, .catchingUp, .checking:
            if account.checkingForNewMail { return MailHeaderStatus.checking.title }
            if account.downloadingOlderMail { return "Downloading older mail…" }
            return nil
        }
    }

    static func recoveryAction(for account: MailAccount, isOnline: Bool) -> MailAccountRecoveryAction {
        if account.state != .connected {
            return .reconnect
        }
        switch account.health {
        case .wrongAccount: return .reconnect
        case .notAllowedByAdmin, .apiDisabled:
            return .settings
        case .limited, .bytesSpent, .offline:
            return .retry
        case .live, .firstSync, .catchingUp, .checking:
            return isOnline ? .settings : .retry
        }
    }
}

enum MailHeaderStatus: Equatable, Sendable {
    enum Severity: Equatable, Sendable {
        case activity, warning, error
    }

    case offline
    case actionRequired(affected: Int, total: Int)
    case paused(affected: Int, total: Int)
    case unavailable
    case partiallyUnavailable(affected: Int, total: Int)
    case checking

    init?(accounts: [MailAccount], scope: MailScope, isOnline: Bool) {
        let scoped = Self.scopedAccounts(from: accounts, scope: scope)
        guard !scoped.isEmpty else { return nil }
        if !isOnline {
            self = .offline
            return
        }
        let total = scoped.count
        let actionNeeded = scoped.filter(Self.needsUserAction)
        if !actionNeeded.isEmpty {
            self = .actionRequired(affected: actionNeeded.count, total: total)
            return
        }
        let pausedAccounts = scoped.filter(Self.isPaused)
        if !pausedAccounts.isEmpty {
            self = .paused(affected: pausedAccounts.count, total: total)
            return
        }
        let unavailableAccounts = scoped.filter(Self.isUnavailable)
        if !unavailableAccounts.isEmpty {
            self = unavailableAccounts.count == total
                ? .unavailable
                : .partiallyUnavailable(affected: unavailableAccounts.count, total: total)
            return
        }
        if scoped.contains(where: { $0.state == .connected && $0.checkingForNewMail }) {
            self = .checking
            return
        }
        return nil
    }

    static func scopedAccounts(from accounts: [MailAccount], scope: MailScope) -> [MailAccount] {
        let accountID: String?
        switch scope.place {
        case .search: return []
        case .label(let account, _): accountID = account
        case .heldRemoval(let account): accountID = account
        default: accountID = scope.account
        }
        return accounts.filter {
            (accountID.map($0.id.caseInsensitiveCompare) ?? .orderedSame) == .orderedSame
        }
    }

    static func affectedAccounts(from accounts: [MailAccount], scope: MailScope, isOnline: Bool) -> [MailAccount] {
        let scoped = scopedAccounts(from: accounts, scope: scope)
        guard !scoped.isEmpty else { return [] }
        let candidates = isOnline ? scoped.filter { issuePriority(for: $0) != nil } : scoped
        return candidates.sorted { lhs, rhs in
            (issuePriority(for: lhs) ?? Int.max) < (issuePriority(for: rhs) ?? Int.max)
        }
    }

    var title: String {
        switch self {
        case .offline: "Offline"
        case .actionRequired(let affected, let total):
            if total == 1 {
                "Action needed"
            } else if affected == 1 {
                "1 account needs attention"
            } else {
                "\(affected) accounts need attention"
            }
        case .paused(let affected, let total):
            if total == 1 || affected == total {
                "Sync paused"
            } else if affected == 1 {
                "1 account paused"
            } else {
                "\(affected) accounts paused"
            }
        case .unavailable: "Couldn’t check mail"
        case .partiallyUnavailable(let affected, _):
            affected == 1 ? "1 account couldn’t sync" : "\(affected) accounts couldn’t sync"
        case .checking: "Checking for new mail…"
        }
    }

    var symbolName: String {
        switch self {
        case .offline: "wifi.slash"
        case .actionRequired: "exclamationmark.triangle.fill"
        case .paused: "pause.circle.fill"
        case .unavailable, .partiallyUnavailable: "exclamationmark.circle.fill"
        case .checking: "arrow.clockwise"
        }
    }

    var severity: Severity {
        switch self {
        case .actionRequired: .error
        case .offline, .paused, .unavailable, .partiallyUnavailable: .warning
        case .checking: .activity
        }
    }

    var isInteractive: Bool {
        self != .checking
    }

    private static func needsUserAction(_ account: MailAccount) -> Bool {
        if account.state != .connected { return true }
        switch account.health {
        case .wrongAccount, .notAllowedByAdmin, .apiDisabled: return true
        default: return false
        }
    }

    private static func isPaused(_ account: MailAccount) -> Bool {
        guard account.state == .connected else { return false }
        switch account.health {
        case .limited, .bytesSpent: return true
        default: return false
        }
    }

    private static func isUnavailable(_ account: MailAccount) -> Bool {
        account.state == .connected && account.health == .offline
    }

    private static func issuePriority(for account: MailAccount) -> Int? {
        if needsUserAction(account) { return 0 }
        if isPaused(account) { return 1 }
        if isUnavailable(account) { return 2 }
        return nil
    }
}

enum MailMailboxEmptyState: Equatable, Sendable {
    case empty
    case downloading
    case failed
    case disconnected(account: String?)

    init(accounts: [MailAccount], scope: MailScope, remote: MailRemoteSearch?, isSample: Bool) {
        if isSample {
            self = .empty
            return
        }
        let accountID: String?
        switch scope.place {
        case .label(let account, _), .heldRemoval(let account):
            accountID = account
        default:
            accountID = scope.account
        }
        let scoped = accounts.filter {
            (accountID.map($0.id.caseInsensitiveCompare) ?? .orderedSame) == .orderedSame
        }
        let connected = scoped.filter { $0.state == .connected }
        let waiting = scoped.filter { $0.state == .waitingForFirstOpen }
        if connected.isEmpty && waiting.isEmpty {
            self = .disconnected(account: scoped.first { $0.state == .notConnected }?.id)
        } else if remote == .failed {
            self = .failed
        } else if remote == .pending || !waiting.isEmpty || connected.contains(where: { $0.health == .firstSync }) {
            self = .downloading
        } else {
            self = .empty
        }
    }
}

struct MailSplit: Identifiable, Equatable, Codable, Sendable {
    static let importantID = "important"
    static let calendarID = "calendar"
    static let otherID = "other"

    var id: String
    var name: String
    var query: String?
}

struct MailLabelNode: Identifiable, Equatable, Sendable {
    var id: String
    var ref: MailLabelRef
    var children: [MailLabelNode]
}

struct MailPlaceCount: Equatable, Sendable {
    var unread: MailCount
    var total: MailCount
}

struct MailPlaces: Equatable, Sendable {
    var splits: [MailSplit]
    var splitCounts: [String: MailPlaceCount]
    var mailboxCounts: [MailMailbox: MailPlaceCount]
    var outboxNeedsAnswer: Bool
    var labels: [String: [MailLabelNode]]
    var labelCounts: [String: MailPlaceCount] = [:]
}

enum MailHold: String, Codable, Sendable {
    case limitedByGoogle, bytesSpentToday, onBattery, deviceWarm, lowPowerMode
    case diskNearlyFull, waitingForWiFi, mailNotOnScreen
}

struct MailDownload: Equatable, Sendable {
    var account: String
    var backTo: Date?
    var messagesHere, messagesAbout: Int
    var notYetSearchable: Int
    var secondsLeft: TimeInterval?
    var heldBy: MailHold?
    var limitEdge: Date? = nil
}

enum MailCheck: Equatable, Sendable {
    case running, finished(new: Int, at: Date)
}

enum MailStoreProblem: String, Codable, Sendable {
    case diskFull, damaged, newerVersion, unavailable
}

enum MailStoreState: Equatable, Sendable {
    case notOpened, ready, rebuilding
    case cannotSave(MailStoreProblem)
    case unavailable(MailStoreProblem)
}

struct MailRefusedChange: Identifiable, Equatable, Sendable {
    let receipt: MailReceipt
    var change: MailChange
    var count: Int
    var failure: MailFailure
    var account: String
    var isUndo: Bool = false

    var id: UInt64 { receipt.sequence }
}

struct MailStatusValue: Equatable, Sendable {
    var isOnline: Bool
    var lastChecked: Date?
    var unreachableSince: Date?
    var slowedSince: Date?
    var asked: MailCheck?
    var waitingChanges: Int
    var waitingSince: Date?
    var waitingMessages: Int
    var refused: [MailRefusedChange]
    var downloads: [MailDownload]
    var store: MailStoreState
    var questions: [MailQuestion]
    var refusedHasMore: Bool = false
}

struct MailBadgeCounts: Equatable, Codable, Sendable {
    var unreadInFirstSplit: Int
    var needsAnswer: Int

    static let mirrorKey = "mailBadge"

    static func mirrored(in defaults: UserDefaults) -> MailBadgeCounts? {
        guard let pair = defaults.array(forKey: mirrorKey) as? [Int], pair.count == 2 else {
            return nil
        }
        return MailBadgeCounts(unreadInFirstSplit: pair[0], needsAnswer: pair[1])
    }

    func mirror(to defaults: UserDefaults) {
        defaults.set([unreadInFirstSplit, needsAnswer], forKey: MailBadgeCounts.mirrorKey)
    }
}

struct MailStorage: Equatable, Sendable {
    var bodies, attachments, search, index: Int64
}

final class MailObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancel: (() -> Void)?

    init(_ onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        lock.lock()
        let stop = onCancel
        onCancel = nil
        lock.unlock()
        stop?()
    }

    deinit { onCancel?() }
}

@MainActor final class MailStatus: ObservableObject {
    @Published var value: MailStatusValue
    init(_ value: MailStatusValue) { self.value = value }
}

@MainActor final class MailBadges: ObservableObject {
    @Published var value: MailBadgeCounts
    init(_ value: MailBadgeCounts) { self.value = value }
}

@MainActor final class MailProgress: ObservableObject {
    enum State: Equatable, Sendable {
        case idle, queued, downloading, done
        case failed(MailAttachmentFailure)
    }
    @Published var fraction: Double = 0
    @Published var state: State = .idle
    @Published var bytes: Int = 0
    init() {}
}

enum MailAttachmentFailure: Equatable, Sendable {
    case unavailable, timedOut
    case tooLarge, notAllowed
    case missing
}

enum MailSuggestion: Equatable, Sendable {
    case from(MailPerson), to(MailPerson), label(MailLabelRef, account: String), split(MailSplit)
}

enum MailPermissionResult: Equatable, Sendable {
    case granted, notGranted, cancelled, differentAccount, noWindow, failed
}

enum MailUnsubscribeResult: Equatable, Sendable {
    case asked(host: String)
    case failed, unavailable
}

enum MailChange: Equatable, Codable, Sendable {
    case done, notDone, trash, restore, spam, notSpam
    case read(Bool), star(Bool), important(Bool), mute(Bool)
    case label(account: String, add: [String], remove: [String])
    case move(account: String, to: String, from: String?)
    case snooze(until: Date, ifNoReply: Bool), unsnooze
}

struct MailActionReading: Equatable, Sendable {
    let id: MailConversationID
    let asOf: Int64
    let arrivalSequence: Int64
}

enum MailTarget: Equatable, Sendable {
    case reading([MailActionReading])
    case conversations([MailConversationID])
    case message(MailMessageID)
    case scope(MailScope, from: MailOrderKey?)
}

extension MailTarget {
    static func asShown(_ rows: [MailRow]) -> MailTarget {
        guard !rows.isEmpty, rows.allSatisfy({ $0.actionBoundary != nil }) else {
            return .conversations(rows.map(\.id))
        }
        return .reading(rows.map {
            MailActionReading(id: $0.id, asOf: Int64(($0.date.timeIntervalSince1970 * 1000).rounded()),
                              arrivalSequence: $0.actionBoundary!)
        })
    }
}

struct MailReceipt: Hashable, Sendable {
    let sequence: UInt64
    let count: Int?
    var restoresMailOnly = false

    static func == (a: MailReceipt, b: MailReceipt) -> Bool {
        a.sequence == b.sequence
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(sequence)
    }
}

struct MailSendOptions: Equatable, Sendable {
    var hold: TimeInterval?
    var thenDone: Bool
    var at: Date? = nil
}

struct MailQuestion: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Codable, Sendable {
        let raw: String
    }
    enum Kind: Equatable, Codable, Sendable {
        case removalHeld(account: String, count: Int)
        case sendUnconfirmed(MailDraftID, draftStillInGmail: Bool?)
        case sendLate(MailDraftID, since: Date)
        case draftChangedElsewhere(MailDraftID)
        case scheduleChangedElsewhere(MailDraftID)
        case scheduleOwnedElsewhere(MailDraftID)
        case changesLost(recovered: Int)
    }
    let id: ID
    var kind: Kind
    var choices: [MailChoice]
}

enum MailDraftResolutionFailure: Error, Sendable { case unavailable }

enum MailChoice: String, Codable, Sendable {
    case remove, keepHere
    case checkAgain, sendAgain, keepAsDraft
    case sendNow
    case keepMine, useOther
    case sendFromHere, cancelSchedule
    case acknowledge
}

enum MailEvent: Equatable, Sendable {
    case applied(MailReceipt, count: Int)
    case batchFailure(MailReceipt, failedMail: Bool, remaining: Int)
    case notSaved(MailReceipt, MailStoreProblem)
    case draftNotSaved(MailDraftID, MailStoreProblem)
    case draftRejected(MailDraftID)
    case draftSaved(MailDraftID, Date, MailDraft.SyncState)
    case draftRefreshed(MailDraft)
    case refused(MailReceipt, MailFailure)
    case sendGone(MailReceipt)
    case sent(MailDraftID, MailConversationID)
    case sentLate(MailDraftID, due: Date, sent: Date)
    case sendFailed(MailDraftID, MailFailure)
    case asked(MailQuestion)
    case settled(MailQuestion.ID)
}

struct MailQueryToken: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case word, phrase, operatorName(String), value, negation, unknownOperator
    }
    var range: Range<Int>
    var kind: Kind
}

enum MailRowRules {
    enum Outcome: Equatable, Sendable {
        case stays(MailRow)
        case leaves(MailRow)
        case unknown(MailRow)
    }
}

enum MailLinkWarning: String, Codable, Sendable {
    case goesElsewhere, lookalikeHost, pictureLink
}

enum MailLinkDecision: Equatable, Sendable {
    case refuse
    case open(URL)
    case openAfterWarning(URL, MailLinkWarning)
    case compose(to: [String], subject: String?)
}

typealias MailBodyOpening = @MainActor @Sendable (MailBody) async -> Void

@MainActor protocol MailSource: AnyObject {
    var liveMailSource: MailLiveSource? { get }

    func activate()
    func setVisible(_ visible: Bool)

    var accounts: [MailAccount] { get }
    var canCompose: Bool { get }
    var supportsScheduledSend: Bool { get }
    var supportsAccountSwitching: Bool { get }
    var supportsSenderBlocking: Bool { get }
    func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus
    func setSenderBlocked(_ blocked: Bool, account: String, sender: String) async throws
    var syncLimit: MailSyncLimit { get }
    func setSyncLimit(_ limit: MailSyncLimit)
    func conversationsBeyond(_ limit: MailSyncLimit) async -> Int
    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation
    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation
    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot?
    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation
    func observeConversation(
        _ id: MailConversationID,
        _ onChange: @escaping @MainActor (MailConversation?) -> Void
    ) -> MailObservation
    func conversation(_ id: MailConversationID) async -> MailConversation?
    func cachedConversation(_ id: MailConversationID) async -> MailConversation?
    func body(_ id: MailMessageID) async -> MailBody
    func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody
    func originalHTML(_ id: MailMessageID) async throws -> String?
    func reportHTML(_ id: MailMessageID) async throws -> String?
    func resource(_ url: URL, for message: MailMessageID,
                  presentation: MailPresentation) async -> MailResource?
    func suggestions(for text: String) async -> [MailSuggestion]
    func people(matching text: String, limit: Int) async -> [MailPerson]
    func queryTokens(_ text: String) -> [MailQueryToken]
    func decideLink(_ url: URL, in message: MailMessageID) async -> MailLinkDecision
    func draft(_ id: MailDraftID) async -> MailDraft?
    var status: MailStatus { get }
    var badges: MailBadges { get }
    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress
    func storageUsed() async -> MailStorage

    @discardableResult func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt
    @discardableResult func undo(_ receipt: MailReceipt) -> MailReceipt
    func retry(_ receipt: MailReceipt)
    func discard(_ receipt: MailReceipt)

    func newDraft(_ kind: MailDraftKind) async -> MailDraft
    func freshDraft(_ kind: MailDraftKind) async -> MailDraft?
    func save(_ draft: MailDraft)
    func addAttachment(_ file: URL, to draft: MailDraftID) async -> MailDraftAttachment?
    func removeAttachment(_ id: String, from draft: MailDraftID)
    func addAttachment(_ file: URL, to draft: MailDraftID, basedOn editToken: String?) async -> MailDraftAttachment?
    func removeAttachment(_ id: String, from draft: MailDraftID, basedOn editToken: String?)
    func makeEditable(_ draft: MailDraftID) async -> MailDraft?
    func quoteAsText(in draft: MailDraftID) async -> MailDraft?
    func changeIdentity(of draft: MailDraftID, to address: String) async -> MailDraft?
    func resource(_ url: URL, forDraft draft: MailDraftID,
                  presentation: MailPresentation) async -> MailResource?
    @discardableResult func discard(_ request: MailDraftDiscard) -> MailReceipt
    @discardableResult func send(_ draft: MailDraftID, _ options: MailSendOptions) -> MailReceipt
    func cancelSend(_ draft: MailDraftID) async -> Bool
    func retrySend(_ draft: MailDraftID)
    func resolveDraftQuestion(_ draft: MailDraftID, choice: MailChoice) async throws -> MailDraft?
    var hasUnfinishedSends: Bool { get }
    func finishSends(within limit: TimeInterval) async

    func answer(_ question: MailQuestion.ID, _ choice: MailChoice)

    func checkNow()
    func refreshNow() async -> Bool
    func askGmail(_ scope: MailScope)
    func wants(_ ids: [MailConversationID])
    func onScreen(_ ids: [MailConversationID])
    func fetchBody(_ id: MailMessageID)
    func fetchAttachment(_ id: MailAttachmentID)
    func showPictures(in id: MailMessageID, always grant: MailPictureGrant?)
    func pictureRules() async -> [MailPictureRule]
    func removePictureRule(_ rule: MailPictureRule)

    func requestPermission(account: String) async -> MailPermissionResult
    @discardableResult func saveSplits(_ splits: [MailSplit]) -> [String]
    func createLabel(named name: String, account: String) -> MailLabelRef
    func unsubscribe(_ id: MailConversationID, expected: URL) async -> MailUnsubscribeResult
    func removeDownloadedMail(account: String?) async
    func reconsiderKeptMail(account: String)

    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation
}

extension MailSource {
    var liveMailSource: MailLiveSource? { self as? MailLiveSource }
    func refreshNow() async -> Bool { false }
}

enum MailTuning {
    static let refreshCap = Duration.seconds(10)
    static let readerOpeningBlocks = 256
    static let firstPageRows = 50
    static let listStep = 100
    static let listCap = 2_000
    static let searchMinimumCharacters = 2
    static let searchNewestFirstMatches = 20_000
    static let maxOpenDesignedBodies = 6
    static let maxEncodedBytes = 35 * 1_048_576
}

#endif
