import Foundation
#if os(iOS)
import BackgroundTasks
#endif

@MainActor
enum CalendarWriteBackRefresh {
    static let taskID = "com.boris.banana.calendar.refresh"

    private static var minimumInterval: TimeInterval {
        CalendarRefreshPace.interval(inFront: false, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    #if os(iOS)
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in SpaceSyncLaunch.sync(reason: "background refresh") }
            Task { @MainActor in await run(task) }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date().addingTimeInterval(minimumInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
            Log.sync.notice("calendar write-back: scheduled")
        } catch {
            Log.sync.error("calendar write-back: submit FAILED — \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func run(_ task: BGAppRefreshTask) async {
        schedule()
        let mailTask: Task<Bool, Never>?
        #if !BANANA_PUBLIC
        MailBackgroundRefresh.schedule()
        if ModuleStore.shared.includes(.email), MailPushWake.mailWasOpened {
            DatabaseSuspensionGuard.shared.beginBackgroundWork()
            mailTask = Task { @MainActor in
                defer { DatabaseSuspensionGuard.shared.endBackgroundWork() }
                return await MailPushWake.catchUp(budget: .seconds(12))
            }
        } else {
            mailTask = nil
        }
        #else
        mailTask = nil
        #endif

        var expired = false
        task.expirationHandler = {
            expired = true
            mailTask?.cancel()
        }

        let finished = await look(reason: "background task") { expired }
        _ = await mailTask?.value
        task.setTaskCompleted(success: finished && !expired)
    }

    private static var looking = false

    @discardableResult
    static func look(reason: String, expired: () -> Bool = { false }) async -> Bool {
        guard !looking else { return true }
        looking = true
        defer { looking = false }

        let changed = await SmartScheduleStore.shared.askWhetherCalendarsChanged()
        guard !expired() else { return false }
        let lastFullPass = UserDefaults.standard.object(forKey: CalendarRefreshPace.lastFullPassKey) as? Date
        guard CalendarRefreshPace.afterLook(changed: changed, lastFullPass: lastFullPass, now: Date()) == .fullPass else {
            PlaybackDiagnostics.shared.log(
                "writeback: look", "\(reason): \(changed == nil ? "calendars not read" : "nothing changed")")
            return changed != nil
        }

        await SmartScheduleStore.shared.refreshWakePlanInBackground()
        guard !expired() else { return false }
        let writtenCount = await OccurrenceStore.shared.performBackgroundWriteBack()
        guard !expired() else { return false }
        PlaybackDiagnostics.shared.log(
            "writeback: background refresh",
            "\(reason): \(changed == true ? "calendar changed" : "two-hourly pass"), wrote \(writtenCount) blocks")
        return true
    }
    #else
    static func register() {}
    static func schedule() {}
    #endif
}
