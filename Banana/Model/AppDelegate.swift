#if os(iOS)
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if STRESS_DEVICE_AUDIT
        PhysicalStressReview.requireValidLaunch()
        return true
        #else
        MainActor.assumeIsolated {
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
            MainActor.assumeIsolated { SpaceSyncLaunch.handlePush { done.value($0) } }
            return
        }
        if let id = BananaService.alertClearID(userInfo) {
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
                EventAlerts.cleared(id, tellService: false)
                done.value(.newData)
            }
            return
        }
        if let target = BananaService.mailClearTarget(userInfo) {
            #if !BANANA_PUBLIC
            let done = UncheckedSendableBox(completionHandler)
            Task { @MainActor in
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
