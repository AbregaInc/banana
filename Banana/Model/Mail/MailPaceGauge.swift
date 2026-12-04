#if !BANANA_PUBLIC
import Foundation
#if os(macOS)
import IOKit.ps
#endif

final class MailPaceGauge: @unchecked Sendable {
    private let lock = NSLock()
    private var visible = false
    private var windows = 0
    private var mains: @Sendable () -> Bool = MailPaceGauge.onExternalPower

    func setVisible(_ value: Bool) { lock.withLock { visible = value } }
    func enterWindow() { lock.withLock { windows += 1 } }
    func leaveWindow() { lock.withLock { windows = max(0, windows - 1) } }
    func setOnMains(_ reader: @escaping @Sendable () -> Bool) { lock.withLock { mains = reader } }

    @Sendable static func onExternalPower() -> Bool {
        #if os(macOS)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
        #else
        return false
        #endif
    }

    func pace() -> MailWorkPace {
        let (inUse, onMains) = lock.withLock { (visible || windows > 0, mains) }
        let info = ProcessInfo.processInfo
        let power = MailPower(onMains: onMains(), lowPowerMode: info.isLowPowerModeEnabled,
                              thermalFairOrWorse: info.thermalState != .nominal)
        #if os(macOS)
        let role = MailDeviceRole.mac
        #else
        let role = MailDeviceRole.phone
        #endif
        return MailWorkPace.current(role: role, power: power, insideOvernightTask: false, mailVisible: inUse, appActive: inUse)
    }
}

#endif
