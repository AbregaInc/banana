#if !BANANA_PUBLIC
import Foundation

enum MailKnobs {

    static let syncBatchMessages = 20

    static let groupCommitChanges = 50

    static let checkpointOverBytes: Int64 = 8 * 1_048_576

    static let backgroundReadRows = 500

    static let indexerBatchMessages = 50

    static let deliveryDebounce: TimeInterval = 1.5
    static let deliveryDebounceCeiling: TimeInterval = 5

    static let pollInterval: TimeInterval = 60

    static let verifyBatchMessages = 50

    static let maxInFlight = 4

    static let pacedShare = 0.2

    static let pacedPiece: TimeInterval = 0.050
}

#endif
