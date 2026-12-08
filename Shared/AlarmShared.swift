#if os(iOS)
import AlarmKit
import Foundation

struct BananaMetadata: AlarmMetadata {
    init() {}
}

typealias BananaAlarmAttributes = AlarmAttributes<BananaMetadata>
#endif
