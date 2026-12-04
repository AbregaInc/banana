#if !BANANA_PUBLIC
import Foundation

enum MailDeviceRole: Sendable {
    case phone, pad, mac
}

struct MailPower: Equatable, Sendable {
    var onMains: Bool
    var lowPowerMode: Bool
    var thermalFairOrWorse: Bool
}

#endif
