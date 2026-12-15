#if !BANANA_PUBLIC
import Foundation
#if os(macOS)
import IOKit.ps
#elseif os(iOS)
import UIKit
#endif

final class MailPaceGauge: @unchecked Sendable {
    private let lock = NSLock()
    private var visible = false
    private var windows = 0
    private var mains: (@Sendable () -> Bool)?
    private var externalPower = false
    private var nextAllowedAt: ContinuousClock.Instant?
    private let clock: @Sendable () -> ContinuousClock.Instant
    private var monitoringPower = false
    private var powerObserver: NSObjectProtocol?

    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
    }

    deinit {
        let token = lock.withLock {
            let token = powerObserver
            powerObserver = nil
            return token
        }
        if let token { NotificationCenter.default.removeObserver(token) }
    }

    func setVisible(_ value: Bool) { lock.withLock { visible = value } }
    func enterWindow() { lock.withLock { windows += 1 } }
    func leaveWindow() { lock.withLock { windows = max(0, windows - 1) } }
    func setOnMains(_ reader: @escaping @Sendable () -> Bool) { lock.withLock { mains = reader } }

    #if os(iOS)
    @MainActor
    func startMonitoringPower() {
        let alreadyStarted = lock.withLock {
            if monitoringPower { return true }
            monitoringPower = true
            return false
        }
        guard !alreadyStarted else { return }
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let initial = Self.isCharging(device.batteryState)
        let observer = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                let charging = Self.isCharging(UIDevice.current.batteryState)
                self?.lock.withLock { self?.externalPower = charging }
            }
        }
        lock.withLock {
            externalPower = initial
            powerObserver = observer
        }
    }

    private static func isCharging(_ state: UIDevice.BatteryState) -> Bool {
        state == .charging || state == .full
    }
    #else
    @MainActor
    func startMonitoringPower() {}
    #endif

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
        let (inUse, customMains, cachedPower) = lock.withLock { (visible || windows > 0, mains, externalPower) }
        let onMains: Bool
        if let customMains {
            onMains = customMains()
        } else {
            #if os(macOS)
            onMains = Self.onExternalPower()
            #else
            onMains = cachedPower
            #endif
        }
        let info = ProcessInfo.processInfo
        let power = MailPower(onMains: onMains, lowPowerMode: info.isLowPowerModeEnabled,
                              thermalFairOrWorse: info.thermalState != .nominal)
        #if os(macOS)
        let role = MailDeviceRole.mac
        #else
        let role = MailDeviceRole.phone
        #endif
        return MailWorkPace.current(role: role, power: power, insideOvernightTask: false, mailVisible: inUse, appActive: inUse)
    }

    func pause(afterWorking work: TimeInterval) -> TimeInterval? {
        let mode = pace()
        guard let base = mode.pause(afterWorking: work) else { return nil }
        guard base > 0 else { return 0 }
        let clampedWork = max(0, work)
        let baseNS = Duration.nanoseconds(Int64((base * 1_000_000_000).rounded()))
        let intervalNS = Duration.nanoseconds(Int64(((clampedWork + base) * 1_000_000_000).rounded()))
        return lock.withLock {
            let now = clock()
            let target: ContinuousClock.Instant
            if let scheduled = nextAllowedAt, scheduled > now {
                target = scheduled + intervalNS
            } else {
                target = now + baseNS
            }
            nextAllowedAt = target
            let remaining = now.duration(to: target)
            return max(0, Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18)
        }
    }
}

#endif
