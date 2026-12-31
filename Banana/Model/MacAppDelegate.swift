#if os(macOS)
import AppKit

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    func applicationWillFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--appearance"), arguments.indices.contains(flag + 1) else { return }
        NSApplication.shared.appearance = NSAppearance(named: arguments[flag + 1] == "light" ? .aqua : .darkAqua)
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchClock.mark("mac.didFinishLaunching.start")
        PlatformAppIcon.restoreDockIcon()
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if MailKeyDriver.requested || arguments.contains("--ui-audit") || arguments.contains("--snapshot-app-store") { return }
        #endif
        MainActor.assumeIsolated {
            AppNotificationDelegate.register()
        }
        if BananaService.isAvailable {
            NSApplication.shared.registerForRemoteNotifications()
        }
        LaunchClock.mark("mac.didFinishLaunching.done")
        Task { @MainActor in
            await Task.yield()
            LaunchClock.mark("mac.backgroundServices.start")
            CalendarChanges.shared.start()
            if BananaService.isAvailable {
                BananaAccount.shared.start()
                SpaceSyncLaunch.startIfAsked()
            }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            DesktopAssistantLink.shared.start()
            #endif
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            MacWhatsAppAccount.shared.resume()
            MacWhatsAppRelayHost.shared.start()
            #endif
            LaunchClock.mark("mac.backgroundServices.done")
            #if BANANA_DIRECT
            try? await Task.sleep(for: .seconds(2))
            DirectMacUpdater.shared.start()
            #endif
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if BANANA_AI
        MainActor.assumeIsolated {
            MacSubscriptionInference.shared.stopAll()
            MacSandboxRunner.shared.stopIfRunning()
        }
        #endif
        DiagnosticJournal.shared.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard SpaceSyncLaunch.flushesBeforeQuit else { return .terminateNow }
            Task { @MainActor in
                await SpaceSyncLaunch.flushBeforeQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { BananaAccount.shared.pushTokenArrived(deviceToken) }
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated { PlaybackDiagnostics.shared.log("☁️ push", "not available: \(error.localizedDescription)") }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        if BananaService.isSyncPush(userInfo) {
            Task { @MainActor in _ = await SpaceSyncLaunch.handlePush() }
            return
        }
        if let id = BananaService.alertClearID(userInfo) {
            Task { @MainActor in EventAlerts.cleared(id, tellService: false) }
            return
        }
        if let target = BananaService.mailClearTarget(userInfo) {
            #if !BANANA_PUBLIC
            Task { @MainActor in MailPushes.cleared(target, tellService: false) }
            #endif
            return
        }
        if let target = BananaService.mailAlertTarget(userInfo) {
            Task { @MainActor in _ = await MailPushWake.catchUp(target: target) }
            return
        }
        if BananaService.isMailPush(userInfo) || BananaService.isMailAlertPush(userInfo) {
            Task { @MainActor in _ = await MailPushWake.catchUp() }
            return
        }
        if BananaService.isBookingPush(userInfo) {
            Task { @MainActor in
                await BookingCenter.shared.refreshUpcoming(force: true)
                await SmartScheduleStore.shared.calendarChangedElsewhere()
            }
            return
        }
        guard BananaService.isCalendarPush(userInfo) else { return }
        Task { @MainActor in
            PlaybackDiagnostics.shared.log("☁️ push", "calendar changed (\(NSApplication.shared.isActive ? "in front" : "behind"))")
            await SmartScheduleStore.shared.calendarChangedElsewhere()
        }
    }
}
#endif
