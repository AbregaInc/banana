import SwiftUI

struct ForegroundCascadeRules: Equatable {
    private(set) var cameFromBackground = true

    enum Plan: Equatable {
        case none
        case background
        case glance
        case fullReturn

        var rereadsPermissions: Bool { self == .glance || self == .fullReturn }
        var runsNetworkAndSync: Bool { self == .fullReturn }

        var stopsPolling: Bool { self == .background }
    }

    mutating func phaseChanged(from previous: ScenePhase, to phase: ScenePhase) -> Plan {
        switch phase {
        case .background:
            cameFromBackground = true
            return .background
        case .active:
            let returning = cameFromBackground || previous == .background
            cameFromBackground = false
            return returning ? .fullReturn : .glance
        case .inactive:
            return .none
        @unknown default:
            return .none
        }
    }
}
