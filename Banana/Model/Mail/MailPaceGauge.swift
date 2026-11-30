#if !BANANA_PUBLIC
import Foundation
#if os(macOS)
import IOKit.ps
#endif

/// What `MailWorkPace` needs to know right now, readable from any thread: whether Mail is on
/// screen (or a push's short background window is open), and the device's power and heat.
/// Thermal state and Low Power Mode are read from `ProcessInfo`; whether a Mac is on mains, from
/// IOKit (`onExternalPower`): on its adapter it works at full pace, on battery at a fifth of a core.
///
/// A push window counts as Mail being in use: it is bounded (about 25 s, a handful of new
/// messages), and preparing what it brought is what keeps the next open from waiting.
final class MailPaceGauge: @unchecked Sendable {
    private let lock = NSLock()
    private var visible = false
    private var windows = 0
    private var mains: @Sendable () -> Bool = MailPaceGauge.onExternalPower

    func setVisible(_ value: Bool) { lock.withLock { visible = value } }
    func enterWindow() { lock.withLock { windows += 1 } }
    func leaveWindow() { lock.withLock { windows = max(0, windows - 1) } }
    func setOnMains(_ reader: @escaping @Sendable () -> Bool) { lock.withLock { mains = reader } }

    /// A Mac on its adapter, from IOKit's providing power source (nothing ever set `mains`, so a
    /// plugged-in Mac worked at the battery pace). Phones and iPads ignore it.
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
