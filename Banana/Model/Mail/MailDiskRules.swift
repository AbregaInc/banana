#if !BANANA_PUBLIC
import Foundation

enum MailDiskState: Equatable, Sendable {
    case ok
    case belowFloor
}

enum MailDiskRules {

    private static let megabyte: Int64 = 1_048_576
    private static let gigabyte: Int64 = 1_073_741_824

    static func floor(for role: MailDeviceRole) -> Int64 {
        switch role {
        case .phone, .pad: return 3 * gigabyte
        case .mac: return 5 * gigabyte
        }
    }

    static func state(free: Int64, floor: Int64, was: MailDiskState) -> MailDiskState {
        switch was {
        case .ok:
            return free < floor ? .belowFloor : .ok
        case .belowFloor:
            return free >= evictionTarget(floor: floor) ? .ok : .belowFloor
        }
    }

    static let evictionHeadroom: Int64 = 500 * megabyte

    static func evictionTarget(floor: Int64) -> Int64 {
        floor + evictionHeadroom
    }

    static let readInterval: TimeInterval = 60
    static let readAfterBytesWritten: Int64 = 50 * megabyte

    static func shouldReadFreeSpace(secondsSinceLastRead: TimeInterval,
                                    bytesWrittenSinceLastRead: Int64) -> Bool {
        secondsSinceLastRead >= readInterval || bytesWrittenSinceLastRead >= readAfterBytesWritten
    }
}

#endif
