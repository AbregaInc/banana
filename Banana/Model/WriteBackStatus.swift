import Foundation

enum WriteBackStatus: Equatable, Sendable {
    enum AdoptionPhase: Equatable, Sendable {
        case notStarted
        case awaitingConfirmation
        case running
        case finished
        case skipped

        var permitsWriting: Bool {
            switch self {
            case .finished, .skipped:
                return true
            case .notStarted, .awaitingConfirmation, .running:
                return false
            }
        }
    }

    case off
    case cleanupPending
    case working
    case needsAttention
    case paused
    case active

    static func resolve(
        enabled: Bool,
        calendarAuthorized: Bool,
        lastError: String?,
        cleanupPending: Bool,
        cleanupRunning: Bool,
        adoption: AdoptionPhase,
        heldRemovalCount: Int,
        hasDegradedSources: Bool,
        destinationCount: Int
    ) -> WriteBackStatus {
        if !enabled {
            if cleanupRunning { return .working }
            if cleanupPending { return .cleanupPending }
            return .off
        }
        if lastError != nil || !calendarAuthorized {
            return .needsAttention
        }
        if cleanupRunning {
            return .working
        }
        if cleanupPending {
            return .cleanupPending
        }
        if hasDegradedSources || destinationCount <= 0 {
            return .needsAttention
        }
        if adoption == .running {
            return .working
        }
        if !adoption.permitsWriting || heldRemovalCount > 0 {
            return .paused
        }
        return .active
    }

    var connectionStatus: ConnectionStatus {
        switch self {
        case .off:
            return .off
        case .cleanupPending, .needsAttention, .paused:
            return .attention
        case .working:
            return .working
        case .active:
            return .ok
        }
    }

    var detailLabel: String {
        switch self {
        case .off:
            return "Off"
        case .cleanupPending:
            return "Cleanup pending"
        case .working:
            return "Updating"
        case .needsAttention:
            return "Needs attention"
        case .paused:
            return "Paused"
        case .active:
            return "Active"
        }
    }

    var featureSummary: String {
        switch self {
        case .off:
            return "Busy blocks off"
        case .cleanupPending:
            return "Cleanup pending"
        case .working:
            return "Updating"
        case .needsAttention:
            return "Needs attention"
        case .paused:
            return "Paused"
        case .active:
            return "Busy blocks on"
        }
    }
}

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
        includedShared: Set<String>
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
            includedShared: includedShared
        )
        return WriteBackSetupReadiness(
            pickerState: .ready,
            selectedDestinationIDs: selected
        )
    }
}
