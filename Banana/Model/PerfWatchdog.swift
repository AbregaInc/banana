import Foundation
import Darwin
import Combine
import Observation
#if os(iOS)
import UIKit
#endif

enum PerfWatchdog {
    private static let alarmingCPU = 25.0
    private static let stormRate = 2.0

    nonisolated(unsafe) private static var timer: Timer?
    nonisolated(unsafe) private static var sinks: [AnyCancellable] = []
    nonisolated(unsafe) private static var lateSinksRegistered = false
    nonisolated(unsafe) private static var lastCPU: TimeInterval = 0
    nonisolated(unsafe) private static var lastMainCPU: TimeInterval?
    nonisolated(unsafe) private static var lastThreadTimes: [UInt64: TimeInterval] = [:]
    nonisolated(unsafe) private static var lastWall: Date = .distantPast
    nonisolated(unsafe) private static var latestCPUPercent = 0.0
    nonisolated(unsafe) private static var latestActivity = "none"
    nonisolated(unsafe) private static var powerWindow = PowerWindow()
    nonisolated(unsafe) private static var lastPowerRollupAt = Date()
    nonisolated(unsafe) private static var lastKernel = kernelCounters()
    private static let memoryPressureQueue = DispatchQueue(
        label: "com.boris.banana.memory-pressure", qos: .userInitiated)
    nonisolated(unsafe) private static var memoryPressureSource: DispatchSourceMemoryPressure?
    nonisolated(unsafe) private static var lastMemoryPressureLogAt: Date = .distantPast
    nonisolated(unsafe) private static var lastMemoryPressureWasCritical = false

    static func latestSample() -> (cpuPercent: Double, activity: String) {
        (latestCPUPercent, latestActivity)
    }

    @MainActor
    static func start() {
        guard timer == nil else { return }
        MainThreadSampler.remember()

        var s: [AnyCancellable] = [
            OccurrenceStore.shared.objectWillChange.sink { _ in RenderStats.note("occurrences↻") },
            WeatherStore.shared.objectWillChange.sink { _ in RenderStats.note("weather↻") },
            RoutineStore.shared.objectWillChange.sink { _ in RenderStats.note("routines↻") },
        ]
        #if BANANA_MODULE_WORKOUTS
        s.append(FitnessStore.shared.objectWillChange.sink { _ in RenderStats.note("fitness↻") })
        #endif
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        s.append(PhoneConnectivity.shared.objectWillChange.sink { _ in RenderStats.note("watch↻") })
        #endif
        #if BANANA_MODULE_PODCASTS
        s.append(WakeCoordinator.shared.library.objectWillChange.sink { _ in RenderStats.note("library↻") })
        s.append(WakeCoordinator.shared.music.objectWillChange.sink { _ in RenderStats.note("music↻") })
        s.append(WakeCoordinator.shared.downloads.objectWillChange.sink { _ in RenderStats.note("downloads↻") })
        #endif
        #endif
        #if BANANA_MODULE_PODCASTS
        let player = WakeCoordinator.shared.player
        observeChanges(label: "player↻") {
            _ = (player.currentPodcastID, player.currentEpisode, player.isPlaying,
                 player.speed, player.activeRoutineID, player.skipNotice, player.sleepTimerEnd)
        }
        #endif
        s.append(ActionBadges.shared.objectWillChange.sink { _ in RenderStats.note("badges↻") })
        #if BANANA_MODULE_FOOD
        s.append(WellnessStore.shared.objectWillChange.sink { _ in RenderStats.note("wellness↻") })
        s.append(MealInboxStore.shared.objectWillChange.sink { _ in RenderStats.note("mealInbox↻") })
        #endif
        s.append(ToastCenter.shared.objectWillChange.sink { _ in RenderStats.note("toasts↻") })
        s.append(ToastCenter.shared.current.objectWillChange.sink { _ in RenderStats.note("toast↻") })
        s.append(NotificationCenter.default.publisher(
            for: ProcessInfo.thermalStateDidChangeNotification
        ).sink { _ in
            Task { @MainActor in
                PlaybackDiagnostics.shared.log(
                    "🌡 THERMAL → \(thermalName(ProcessInfo.processInfo.thermalState))",
                    thermalContext())
            }
        })
        sinks = s
        lastCPU = processCPUSeconds()
        lastMainCPU = MainThreadSampler.cpuSeconds()
        lastThreadTimes = threadTable(MainThreadSampler.threadTimes())
        let now = Date()
        lastWall = now
        powerWindow = PowerWindow()
        lastPowerRollupAt = now
        lastKernel = kernelCounters()
        scheduleNextSample()
        installMemoryPressureMonitor()
    }

    @MainActor
    static func registerLateSinks(alarms: AlarmStore, smart: SmartScheduleStore,
                                   onboarding: OnboardingStore, settings: AppSettings) {
        guard !lateSinksRegistered else { return }
        lateSinksRegistered = true
        sinks.append(alarms.objectWillChange.sink { _ in RenderStats.note("alarms↻") })
        sinks.append(smart.objectWillChange.sink { _ in RenderStats.note("smart↻") })
        sinks.append(onboarding.objectWillChange.sink { _ in RenderStats.note("onboarding↻") })
        observeChanges(label: "settings↻") {
            _ = (settings.distanceUnit, settings.poolLength, settings.watchAudioQuality,
                 settings.recordListenLocation, settings.automaticAdSkip, settings.eventAlertLeads,
                 settings.mapsProvider, settings.sleepTimerMinutes, settings.autoSleepTimer,
                 settings.autoSleepAfterHour, settings.macMorningBriefing, settings.mealPhotoScanEnabled,
                 settings.mealPhotoScanSince, settings.mealPhotoAskEnabled,
                 settings.mailNotificationsEnabled, settings.whatsAppCloudSyncEnabled)
        }
        #if os(iOS)
        sinks.append(ShellNavigation.shared.objectWillChange.sink { _ in RenderStats.note("shell↻") })
        #endif
    }

    @MainActor
    private static func observeChanges(label: String, _ read: @escaping @MainActor () -> Void) {
        withObservationTracking {
            read()
        } onChange: {
            Task { @MainActor in
                RenderStats.note(label)
                observeChanges(label: label, read)
            }
        }
    }

    @MainActor
    private static func tick() {
        timer = nil
        defer { scheduleNextSample() }
        let cpu = processCPUSeconds()
        let now = Date()
        let elapsed = now.timeIntervalSince(lastWall)
        guard elapsed > 0.5 else { return }

        let percent = (cpu - lastCPU) / elapsed * 100
        powerWindow.add(cpuSeconds: cpu - lastCPU, over: elapsed)
        lastCPU = cpu
        lastWall = now
        let mainCPU = MainThreadSampler.cpuSeconds()
        let mainPercent = HighCPUReport.percent(from: lastMainCPU, to: mainCPU, over: elapsed)
        lastMainCPU = mainCPU
        let threads = MainThreadSampler.threadTimes()
        let earlierThreads = lastThreadTimes
        lastThreadTimes = threadTable(threads)

        let counts = RenderStats.drain()
        let work = PowerTrace.drainWindow()
        latestCPUPercent = percent
        latestActivity = counts.prefix(4)
            .map { "\($0.view)×\($0.count)" }
            .joined(separator: ",")
        if latestActivity.isEmpty { latestActivity = "none" }
        if now.timeIntervalSince(lastPowerRollupAt) >= 60 {
            MainActor.assumeIsolated { logPowerRollup(now: now) }
        }

        checkMemory()

        if ProcessInfo.processInfo.arguments.contains("--perf-trace") {
            let all = counts.prefix(6).map { "\($0.view)×\($0.count)" }.joined(separator: " ")
            PlaybackDiagnostics.shared.log("perf \(Int(percent))%",
                                           "over \(Int(elapsed))s — \(all.isEmpty ? "no bodies" : all)")
        }

        let perSecond = { (n: Int) in Double(n) / max(elapsed, 0.001) }
        let storming = counts.filter { perSecond($0.count) >= stormRate }
        if !storming.isEmpty {
            let isSource = { (name: String) in name.hasSuffix("↻") || name == "anchorWrite" }
            let storm = storming.first(where: { isSource($0.view) }) ?? storming[0]
            let rate = Int(perSecond(storm.count))
            let others = counts.prefix(6).map { "\($0.view)×\($0.count)" }.joined(separator: " ")
            PlaybackDiagnostics.shared.log("🌀 STORM: \(storm.view) at \(rate)/s",
                                           "cpu=\(Int(percent))% over \(Int(elapsed))s — \(others)")
            DiagnosticJournal.shared.record(
                operation: "process.resourceAnomaly",
                name: "publisher_storm",
                attributes: DiagnosticJournal.resourceAttributes().merging([
                    "source": storm.view,
                    "rate_per_second": String(rate),
                    "cpu_percent": String(format: "%.1f", percent),
                    "window_seconds": String(Int(elapsed)),
                ]) { _, new in new })
            ProblemReporter.shared.spike(.storm, signature: storm.view, numbers: [
                "rate": .number(Double(rate)), "cpu": .number(percent.rounded()), "window": .number(elapsed.rounded()),
                "activity": .text(others),
            ])
            return
        }

        guard percent >= alarmingCPU else { return }

        var stack: String?
        var busiest: String?
        if let top = MainThreadSampler.busiest(since: earlierThreads, now: threads) {
            let onMain = top.thread.id == MainThreadSampler.currentThreadID()
            stack = onMain ? nil : MainThreadSampler.sample(threadID: top.thread.id)
            busiest = HighCPUReport.busiestText(name: onMain ? "main" : top.thread.name,
                                                percent: top.used / elapsed * 100,
                                                signature: stack.flatMap(MainThreadSampler.signature(of:)))
        }
        let report = HighCPUReport(windowSeconds: elapsed, mainPercent: mainPercent, work: work,
                                   counters: counts, stormRate: stormRate, busiest: busiest)
        PlaybackDiagnostics.shared.log("🔥 HIGH CPU \(Int(percent))%", report.detail)
        var attributes = [
            "cpu_percent": String(format: "%.1f", percent),
            "window_seconds": String(Int(elapsed)),
            "work": report.workText,
            "activity": report.stormText,
        ]
        var numbers: [String: ProblemReport.Value] = [
            "cpu": .number(percent.rounded()), "window": .number(elapsed.rounded()),
            "work": .text(report.workText), "activity": .text(report.stormText),
            "foreground": .flag(isForeground),
        ]
        if let mainPercent {
            attributes["main_percent"] = String(format: "%.1f", mainPercent)
            numbers["mainCpu"] = .number(mainPercent.rounded())
        }
        if let busiest {
            attributes["busiest_thread"] = busiest
            numbers["busiest"] = .text(busiest)
        }
        DiagnosticJournal.shared.record(
            operation: "process.resourceAnomaly",
            name: "high_cpu",
            attributes: DiagnosticJournal.resourceAttributes().merging(attributes) { _, new in new })
        ProblemReporter.shared.spike(.cpu, signature: work.first?.name ?? "none", numbers: numbers, stack: stack)
    }

    private static func threadTable(_ threads: [ThreadCPU]) -> [UInt64: TimeInterval] {
        Dictionary(threads.map { ($0.id, $0.seconds) }, uniquingKeysWith: { first, _ in first })
    }

    @MainActor private static var isForeground: Bool {
        #if os(iOS)
        AppVisibility.shared.isActive
        #else
        true
        #endif
    }

    private static let memoryAlarmMB: Double = {
        #if os(iOS)
        max(1200, Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576 / 4)
        #else
        4096
        #endif
    }()
    nonisolated(unsafe) private static var memoryAlarmed = false

    @MainActor
    private static func checkMemory() {
        let footprint = MemoryLog.footprintMB()
        if memoryAlarmed {
            if footprint < memoryAlarmMB * 0.8 { memoryAlarmed = false }
            return
        }
        guard footprint >= memoryAlarmMB else { return }
        memoryAlarmed = true
        PlaybackDiagnostics.shared.log("🧠 HIGH MEMORY \(Int(footprint))MB", "activity=\(latestActivity)")
        ProblemReporter.shared.spike(.memory, signature: latestActivity, numbers: [
            "footprintMB": .number(footprint.rounded()), "alarmMB": .number(memoryAlarmMB.rounded()),
            "physicalMB": .number((Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576).rounded()),
            "foreground": .flag(isForeground),
        ])
    }

    private static func installMemoryPressureMonitor() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: memoryPressureQueue)
        source.setEventHandler { [weak source] in
            guard let source else { return }
            handleMemoryPressure(source.data)
        }
        memoryPressureSource = source
        source.resume()
    }

    private static func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        let critical = event.contains(.critical)
        let level = critical ? "critical" : "warning"
        let now = Date()
        let cooldown: TimeInterval = critical ? 5 : 10
        let escalating = critical && !lastMemoryPressureWasCritical
        guard escalating || now.timeIntervalSince(lastMemoryPressureLogAt) >= cooldown else {
            return
        }
        lastMemoryPressureLogAt = now
        lastMemoryPressureWasCritical = critical

        ImageCache.shared.clearMemory()

        let footprint = MemoryLog.footprintMB()
        let available = MemoryLog.availableMB()
        let stack = MainThreadSampler.sample(most: 32)
        let signature = stack.flatMap(MainThreadSampler.signature(of:))
        let topFrames = compactFrames(from: stack, limit: 6)
        let imageSlide = appImageSlide(from: stack)
        let availText = available.map { " avail=\(Int($0.rounded()))MB" } ?? ""
        let imageText = imageSlide.map { " image=\($0)" } ?? ""
        let framesText = topFrames.isEmpty ? "" : " frames=\(topFrames)"

        PlaybackDiagnostics.shared.logImmediately(
            "🧠 MEMORY PRESSURE \(level)",
            "footprint=\(Int(footprint.rounded()))MB\(availText) sig=\(signature ?? "unknown")\(imageText)\(framesText)")

        if critical || footprint >= memoryAlarmMB {
            Task { @MainActor in
                var numbers: [String: ProblemReport.Value] = [
                    "footprintMB": .number(footprint.rounded()),
                    "alarmMB": .number(memoryAlarmMB.rounded()),
                    "physicalMB": .number((Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576).rounded()),
                    "critical": .flag(critical),
                    "foreground": .flag(isForeground),
                ]
                if let available { numbers["availableMB"] = .number(available.rounded()) }
                ProblemReporter.shared.spike(
                    .memory,
                    signature: signature ?? latestActivity,
                    numbers: numbers,
                    stack: stack)
            }
        }
    }

    private static func compactFrames(from stack: String?, limit: Int) -> String {
        guard let stack else { return "" }
        let frames = stack
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(while: { !$0.isEmpty && !$0.hasPrefix("Binary images:") })
            .prefix(limit)
            .map { line -> String in
                let parts = line.split(separator: "\t")
                guard parts.count >= 3 else { return String(line) }
                return "\(parts[0]):\(parts[1]) \(parts[2])"
            }
        return frames.joined(separator: " | ")
    }

    private static func appImageSlide(from stack: String?) -> String? {
        guard let stack,
              let executable = Bundle.main.executableURL?.lastPathComponent,
              let marker = stack.range(of: "\nBinary images:\n") else { return nil }
        for line in stack[marker.upperBound...].split(separator: "\n") {
            let parts = line.split(separator: "\t")
            if parts.count >= 3, parts[0] == executable[...] {
                return "\(parts[0])@\(parts[2])(\(parts[1]))"
            }
        }
        return nil
    }

    @MainActor
    private static func scheduleNextSample() {
        #if os(iOS)
        let interval = PowerSampling.interval(perfTrace: ProcessInfo.processInfo.arguments.contains("--perf-trace"),
                                              visible: AppVisibility.shared.isActive, playing: Self.isPlaying, suspendable: true)
        #else
        let interval = PowerSampling.interval(perfTrace: ProcessInfo.processInfo.arguments.contains("--perf-trace"),
                                              visible: true, playing: false, suspendable: false)
        #endif
        let next = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { tick() }
        }
        next.tolerance = PowerSampling.tolerance(for: interval)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private struct KernelCounters {
        var interruptWakeups: UInt64 = 0
        var idleWakeups: UInt64 = 0
        var timerWakeups: UInt64 = 0
        var syscalls: UInt64 = 0
        var contextSwitches: UInt64 = 0
    }

    private static func kernelCounters() -> KernelCounters {
        var result = KernelCounters()

        var power = task_power_info_data_t()
        var powerCount = mach_msg_type_number_t(
            MemoryLayout<task_power_info_data_t>.size / MemoryLayout<natural_t>.size)
        let powerResult = withUnsafeMutablePointer(to: &power) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(powerCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &powerCount)
            }
        }
        if powerResult == KERN_SUCCESS {
            result.interruptWakeups = power.task_interrupt_wakeups
            result.idleWakeups = power.task_platform_idle_wakeups
            result.timerWakeups = power.task_timer_wakeups_bin_1 + power.task_timer_wakeups_bin_2
        }

        var events = task_events_info_data_t()
        var eventCount = mach_msg_type_number_t(
            MemoryLayout<task_events_info_data_t>.size / MemoryLayout<natural_t>.size)
        let eventResult = withUnsafeMutablePointer(to: &events) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(eventCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), $0, &eventCount)
            }
        }
        if eventResult == KERN_SUCCESS {
            result.syscalls = UInt64(max(0, events.syscalls_mach))
                + UInt64(max(0, events.syscalls_unix))
            result.contextSwitches = UInt64(max(0, events.csw))
        }
        return result
    }

    private static func delta(_ current: UInt64, _ previous: UInt64) -> UInt64 {
        current >= previous ? current - previous : 0
    }

    @MainActor private static var isPlaying: Bool {
        #if BANANA_MODULE_PODCASTS
        WakeCoordinator.shared.player.isPlaying
        #else
        false
        #endif
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    @MainActor
    private static func thermalContext() -> String {
        #if os(iOS)
        return "\(batterySummary()) net=\(networkSummary()) cpu=\(String(format: "%.1f", latestCPUPercent))%"
        #else
        return "platform=macOS cpu=\(String(format: "%.1f", latestCPUPercent))%"
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func batterySummary() -> String {
        let device = UIDevice.current
        let state: String
        switch device.batteryState {
        case .unknown: state = "unknown"
        case .unplugged: state = "unplugged"
        case .charging: state = "charging"
        case .full: state = "full"
        @unknown default: state = "unknown"
        }
        let percent = device.batteryLevel >= 0 ? "\(Int(device.batteryLevel * 100))%" : "unknown"
        return "battery=\(percent)/\(state)"
    }

    @MainActor
    private static func networkSummary() -> String {
        let network = NetworkMonitor.shared
        if !network.isOnline { return "offline" }
        if network.isConstrained { return "constrained" }
        return network.isExpensive ? "expensive" : "normal"
    }
    #endif

    @MainActor
    private static func logPowerRollup(now: Date) {
        let seconds = max(1, now.timeIntervalSince(lastPowerRollupAt))
        let average = powerWindow.averagePercent
        let kernel = kernelCounters()
        let wakeups = delta(kernel.interruptWakeups, lastKernel.interruptWakeups)
            + delta(kernel.idleWakeups, lastKernel.idleWakeups)
            + delta(kernel.timerWakeups, lastKernel.timerWakeups)
        let syscalls = delta(kernel.syscalls, lastKernel.syscalls)
        let switches = delta(kernel.contextSwitches, lastKernel.contextSwitches)
        let thermal = thermalName(ProcessInfo.processInfo.thermalState)

        #if os(iOS)
        #if BANANA_MODULE_PODCASTS
        let graph = WakeCoordinator.shared
        let play = graph.player.isPlaying
            ? "playing@\(String(format: "%.2f", graph.player.speed))x"
            : (graph.player.hasCurrent ? "paused" : "idle")
        let context = "scene=\(AppVisibility.shared.isActive ? "foreground" : "background") "
            + "audio=\(play) downloads=\(graph.downloads.powerSummary) "
            + "transcribe=\(TranscriptCoordinator.shared.powerSummary) "
            + "watchTx=\(PhoneConnectivity.shared.episodesInFlight) "
            + "\(batterySummary()) net=\(networkSummary())"
        #else
        let context = "scene=\(AppVisibility.shared.isActive ? "foreground" : "background") "
            + "\(batterySummary()) net=\(networkSummary())"
        #endif
        #else
        let context = "platform=macOS"
        #endif

        PlaybackDiagnostics.shared.log(
            "⚡ POWER \(Int(seconds))s",
            String(format: "cpu=%.1f%% avg/%.1f%% max mem=%.0fMB wakeups=%llu syscalls=%llu csw=%llu thermal=%@ lowPower=%@ %@ %@ activity=%@",
                   average, powerWindow.maxPercent, MemoryLog.footprintMB(), wakeups, syscalls, switches,
                   thermal, ProcessInfo.processInfo.isLowPowerModeEnabled ? "yes" : "no",
                   context, PowerTrace.drainSummary(), latestActivity))

        let foreground = isForeground
        let alarming = average >= (foreground ? 30 : 10)
            || [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        if alarming {
            ProblemReporter.shared.spike(.power, signature: average >= (foreground ? 30 : 10) ? "cpu \(foreground ? "front" : "back")" : "thermal \(thermal)", numbers: [
                "cpuAvg": .number((average * 10).rounded() / 10), "cpuMax": .number(powerWindow.maxPercent.rounded()),
                "seconds": .number(seconds.rounded()), "wakeups": .number(Double(wakeups)),
                "syscalls": .number(Double(syscalls)), "contextSwitches": .number(Double(switches)),
                "thermal": .text(thermal), "lowPower": .flag(ProcessInfo.processInfo.isLowPowerModeEnabled),
                "memMB": .number(MemoryLog.footprintMB().rounded()), "foreground": .flag(foreground),
                "work": .text(context), "activity": .text(latestActivity),
            ])
        }

        powerWindow = PowerWindow()
        lastPowerRollupAt = now
        lastKernel = kernel
    }

    private static func processCPUSeconds() -> TimeInterval {
        var info = task_thread_times_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_thread_times_info>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return lastCPU }
        let user = TimeInterval(info.user_time.seconds) + TimeInterval(info.user_time.microseconds) / 1_000_000
        let sys = TimeInterval(info.system_time.seconds) + TimeInterval(info.system_time.microseconds) / 1_000_000

        var basic = task_basic_info()
        var bcount = mach_msg_type_number_t(MemoryLayout<task_basic_info>.size / MemoryLayout<natural_t>.size)
        let berr = withUnsafeMutablePointer(to: &basic) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(bcount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO), $0, &bcount)
            }
        }
        guard berr == KERN_SUCCESS else { return user + sys }
        let deadUser = TimeInterval(basic.user_time.seconds) + TimeInterval(basic.user_time.microseconds) / 1_000_000
        let deadSys = TimeInterval(basic.system_time.seconds) + TimeInterval(basic.system_time.microseconds) / 1_000_000
        return user + sys + deadUser + deadSys
    }
}
