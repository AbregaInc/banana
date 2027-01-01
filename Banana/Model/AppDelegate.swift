#if os(iOS)
import GRDB
import UIKit

@MainActor
final class DatabaseSuspensionGuard {
    static let shared = DatabaseSuspensionGuard()

    private var isInBackground = false
    private var activeBackgroundLeases = 0
    private var suspended = false
    private var suspendTask: Task<Void, Never>?
    private var backgroundAssertion: AppBackgroundTask?

    private init() {}

    func observeLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willEnterForeground() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willEnterForeground() }
        }
    }

    func didEnterBackground() {
        isInBackground = true
        CalendarWriteBackRefresh.schedule()
        MailBackgroundRefresh.schedule()
        scheduleSuspendIfIdle()
    }

    func willEnterForeground() {
        let wasBackground = isInBackground
        isInBackground = false
        suspendTask?.cancel()
        suspendTask = nil
        backgroundAssertion?.end()
        backgroundAssertion = nil
        resumeIfNeeded()
        if wasBackground {
            MailPushWake.warmUpOnForeground()
        }
    }

    func beginBackgroundWork() {
        activeBackgroundLeases += 1
        suspendTask?.cancel()
        suspendTask = nil
        resumeIfNeeded()
    }

    func endBackgroundWork() {
        activeBackgroundLeases = max(0, activeBackgroundLeases - 1)
        if isInBackground && activeBackgroundLeases == 0 {
            scheduleSuspendIfIdle()
        }
    }

    func suspendImmediately() {
        suspendTask?.cancel()
        suspendTask = nil
        postSuspendIfNeeded()
        backgroundAssertion?.end()
        backgroundAssertion = nil
    }

    private func scheduleSuspendIfIdle() {
        guard isInBackground, activeBackgroundLeases == 0, suspendTask == nil else { return }
        backgroundAssertion?.end()
        backgroundAssertion = AppBackgroundTask(named: "sqlite-suspend") { [weak self] in
            self?.suspendImmediately()
        }
        suspendTask = Task { @MainActor [weak self] in
            #if !BANANA_PUBLIC
            await MailApplication.shared.suspendForBackground()
            #endif
            guard let self, !Task.isCancelled else { return }
            if self.isInBackground && self.activeBackgroundLeases == 0 {
                self.postSuspendIfNeeded()
            }
            self.suspendTask = nil
            self.backgroundAssertion?.end()
            self.backgroundAssertion = nil
        }
    }

    private func postSuspendIfNeeded() {
        guard !suspended else { return }
        suspended = true
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    private func resumeIfNeeded() {
        guard suspended else { return }
        suspended = false
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if STRESS_DEVICE_AUDIT
        PhysicalStressReview.requireValidLaunch()
        return true
        #else
        MainActor.assumeIsolated {
            DatabaseSuspensionGuard.shared.observeLifecycle()
            AppVisibility.shared.noteLaunch(inBackground: { PlaybackDiagnostics.shared.log("launch", "in the background") })
            AppNotificationDelegate.register()
            CalendarChanges.shared.start()
            #if BANANA_FEATURE_TRIP_LEARNING
            TripLearningService.shared.startIfEnabled()
            #endif
            SpaceSyncLaunch.startIfAsked()
            UIApplication.shared.registerForRemoteNotifications()
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { UIApplication.shared.registerForRemoteNotifications() }
            }
        }
        return true
        #endif
    }

    func applicationWillTerminate(_ application: UIApplication) {
        DiagnosticJournal.shared.flush()
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        #if BANANA_MODULE_PODCASTS
        MainActor.assumeIsolated {
            WakeCoordinator.shared.downloads.handleBackgroundEvents(
                identifier: identifier,
                completion: completionHandler)
        }
        #else
        completionHandler()
        #endif
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated {
            BananaAccount.shared.pushTokenArrived(deviceToken)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated {
            PlaybackDiagnostics.shared.log("☁️ push", "not available: \(error.localizedDescription)")
        }
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        if BananaService.isSyncPush(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            MainActor.assumeIsolated {
                DatabaseSuspensionGuard.shared.beginBackgroundWork()
                SpaceSyncLaunch.handlePush { result in
                    DatabaseSuspensionGuard.shared.endBackgroundWork()
                    done.value(result)
                }
            }
            return
        }
        if let id = BananaService.alertClearID(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
                DatabaseSuspensionGuard.shared.beginBackgroundWork()
                defer { DatabaseSuspensionGuard.shared.endBackgroundWork() }
                EventAlerts.cleared(id, tellService: false)
                done.value(.newData)
            }
            return
        }
        if let target = BananaService.mailClearTarget(userInfo) {
            #if !BANANA_PUBLIC
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
                DatabaseSuspensionGuard.shared.beginBackgroundWork()
                defer { DatabaseSuspensionGuard.shared.endBackgroundWork() }
                MailPushes.cleared(target, tellService: false)
                done.value(.newData)
            }
            return
            #else
            completionHandler(.noData)
            return
            #endif
        }
        if let target = BananaService.mailAlertTarget(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            MainActor.assumeIsolated { MailPushWake.handle(target: target) { done.value($0) } }
            return
        }
        if BananaService.isMailPush(userInfo) || BananaService.isMailAlertPush(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            MainActor.assumeIsolated { MailPushWake.handle { done.value($0) } }
            return
        }
        if BananaService.isBookingPush(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
                DatabaseSuspensionGuard.shared.beginBackgroundWork()
                defer { DatabaseSuspensionGuard.shared.endBackgroundWork() }
                await BookingCenter.shared.refreshUpcoming(force: true)
                await SmartScheduleStore.shared.calendarChangedElsewhere()
                done.value(.newData)
            }
            return
        }
        if BananaService.isCalendarPush(userInfo) {
            let inFront = application.applicationState == .active
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
                DatabaseSuspensionGuard.shared.beginBackgroundWork()
                defer { DatabaseSuspensionGuard.shared.endBackgroundWork() }
                PlaybackDiagnostics.shared.log("☁️ push", "calendar changed (\(inFront ? "in front" : "in the background"))")
                await SmartScheduleStore.shared.calendarChangedElsewhere()
                done.value(.newData)
            }
            return
        }
        completionHandler(.noData)
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
#endif
