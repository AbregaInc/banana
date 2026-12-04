#if !BANANA_PUBLIC
import Foundation

enum MailWorkPace: Equatable, Sendable {
    case full
    case paced(share: Double)
    case stopped

    static func current(role: MailDeviceRole,
                        power: MailPower,
                        insideOvernightTask: Bool,
                        mailVisible: Bool,
                        appActive: Bool) -> MailWorkPace {
        if power.thermalFairOrWorse || power.lowPowerMode { return .stopped }
        if insideOvernightTask { return .full }

        switch role {
        case .mac:
            return power.onMains ? .full : .paced(share: MailKnobs.pacedShare)
        case .phone, .pad:
            return (appActive && mailVisible) ? .paced(share: MailKnobs.pacedShare) : .stopped
        }
    }

    func pause(afterWorking work: TimeInterval) -> TimeInterval? {
        switch self {
        case .full:
            return 0
        case .stopped:
            return nil
        case .paced(let share):
            guard share > 0 else { return nil }
            guard share < 1 else { return 0 }
            return max(0, work) * (1 - share) / share
        }
    }
}

#endif
