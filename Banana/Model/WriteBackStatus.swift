import Foundation

enum BusyCopyNotice: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case signIn(String)
        case chooseCalendars
        case confirmRemoval
        case tryAgain
        case removeLeftovers
    }

    case signIn([String])
    case unreadable
    case chooseCalendars
    case confirmRemoval(Int)
    case failed(String)
    case rebuilding
    case removing(Int?)
    case leftovers

    struct Facts: Equatable, Sendable {
        var enabled = true
        var signInAgain: [String] = []
        var hasDegradedSources = false
        var destinationCount = 1
        var heldRemovalCount = 0
        var removingCount = 0
        var lastError: String?
        var unsettledError: String?
        var sinceSettled: TimeInterval = 0
        var rebuilding = false
        var cleanupRunning = false
        var cleanupPending = false
    }

    static let patience: TimeInterval = 24 * 3600

    static func resolve(_ facts: Facts) -> BusyCopyNotice? {
        if facts.cleanupRunning { return .removing(nil) }
        if facts.enabled || facts.cleanupPending {
            if !facts.signInAgain.isEmpty { return .signIn(facts.signInAgain.sorted()) }
        }
        if facts.cleanupPending { return facts.lastError.map(BusyCopyNotice.failed) ?? .leftovers }
        guard facts.enabled else { return facts.lastError.map(BusyCopyNotice.failed) }
        if facts.rebuilding { return .rebuilding }
        let overdue = facts.sinceSettled >= patience
        if facts.destinationCount <= 0, !facts.hasDegradedSources { return .chooseCalendars }
        if facts.hasDegradedSources, overdue { return .unreadable }
        if let error = facts.lastError ?? (overdue ? facts.unsettledError : nil) { return .failed(error) }
        if facts.heldRemovalCount > 0 { return .confirmRemoval(facts.heldRemovalCount) }
        return facts.removingCount > 0 ? .removing(facts.removingCount) : nil
    }

    private static func blocks(_ count: Int) -> String { "\(count) busy block\(count == 1 ? "" : "s")" }

    var text: String {
        switch self {
        case .signIn(let accounts):
            accounts.count == 1 ? "Sign in to \(accounts[0]) to keep busy blocks up to date."
                : "Sign in to \(accounts.count) accounts to keep busy blocks up to date."
        case .unreadable: "Some calendars couldn\u{2019}t be read, so old busy blocks are staying for now."
        case .chooseCalendars: "No calendars are chosen to receive busy blocks."
        case .confirmRemoval(let count): "\(Self.blocks(count)) no longer match\(count == 1 ? "es" : "") an event. Remove \(count == 1 ? "it" : "them")?"
        case .failed(let reason): reason
        case .rebuilding: "Rebuilding busy blocks\u{2026}"
        case .removing(let count): count.map { "Removing \(Self.blocks($0))\u{2026}" } ?? "Removing busy blocks\u{2026}"
        case .leftovers: "Some busy blocks are still on your calendars."
        }
    }

    var action: Action? {
        switch self {
        case .signIn(let accounts): accounts.first.map(Action.signIn)
        case .chooseCalendars: .chooseCalendars
        case .confirmRemoval: .confirmRemoval
        case .unreadable, .failed: .tryAgain
        case .leftovers: .removeLeftovers
        case .rebuilding, .removing: nil
        }
    }

    var actionTitle: String? {
        switch action {
        case .signIn: "Sign In"
        case .chooseCalendars: "Choose Calendars"
        case .confirmRemoval, .removeLeftovers: "Remove Busy Blocks"
        case .tryAgain: "Try Again"
        case nil: nil
        }
    }

    var summary: String? {
        switch self {
        case .signIn: "Sign in again"
        case .unreadable: "Calendars not read"
        case .chooseCalendars: "Choose calendars"
        case .confirmRemoval, .leftovers: "Old busy blocks"
        case .failed: "Busy blocks not saved"
        case .rebuilding, .removing: nil
        }
    }
}

#if DEBUG
extension BusyCopyNotice {
    static let sample: BusyCopyNotice? = {
        let prefix = "--busy-notice="
        guard let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) })?.dropFirst(prefix.count) else { return nil }
        switch name {
        case "signIn": return .signIn(["noor@plan.example"])
        case "unreadable": return .unreadable
        case "choose": return .chooseCalendars
        case "confirm": return .confirmRemoval(42)
        case "failed": return .failed("Couldn\u{2019}t write a busy block to a Google calendar: Google Calendar request failed (500).")
        case "removing": return .removing(42)
        default: return nil
        }
    }()
}
#endif

struct WriteBackSetupReadiness: Equatable, Sendable {
    enum PickerState: Equatable, Sendable {
        case loading
        case empty
        case ready
    }

    let pickerState: PickerState
    let selectedDestinationIDs: [String]

    var canEnable: Bool {
        pickerState == .ready && !selectedDestinationIDs.isEmpty
    }

    static func evaluate(
        calendars: [WriteBackDestinations.Calendar],
        isLoading: Bool,
        excludedIDs: Set<String>,
        excludedIdentities: Set<WriteBackDestinations.Identity> = [],
        includedShared: Set<String>,
        everyOwnCalendar: Bool = true
    ) -> WriteBackSetupReadiness {
        if calendars.isEmpty {
            return WriteBackSetupReadiness(
                pickerState: isLoading ? .loading : .empty,
                selectedDestinationIDs: []
            )
        }
        let selected = WriteBackDestinations.destinations(
            calendars,
            excludedIDs: excludedIDs,
            excludedIdentities: excludedIdentities,
            includedShared: includedShared,
            everyOwnCalendar: everyOwnCalendar
        )
        return WriteBackSetupReadiness(
            pickerState: .ready,
            selectedDestinationIDs: selected
        )
    }
}
