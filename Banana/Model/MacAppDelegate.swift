#if os(macOS)
import AppKit

/// The Mac's pushes: the Banana service says a Google calendar changed (`BananaAccount`). macOS
/// delivers push registration and pushes only to an application delegate. Without push on the
/// Mac's App ID registration fails quietly, and the calendar poll carries on as before.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    /// `--appearance light|dark`: this launch in that appearance whatever the system's, before
    /// any window is up (the store captures are light, as the phone's are).
    func applicationWillFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--appearance"), arguments.indices.contains(flag + 1) else { return }
        NSApplication.shared.appearance = NSAppearance(named: arguments[flag + 1] == "light" ? .aqua : .darkAqua)
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Isolated fixtures must never update their own executable or start live services.
        // In a direct Debug build the project version may be below the public feed's version.
        let arguments = ProcessInfo.processInfo.arguments
        if MailKeyDriver.requested || arguments.contains("--ui-audit") || arguments.contains("--snapshot-app-store") { return }
        #endif
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        MainActor.assumeIsolated {
            if DesktopAssistantLink.hasSavedPairing { DesktopAssistantLink.shared.startHosting() }
        }
        #endif
        #if BANANA_DIRECT
        MainActor.assumeIsolated { DirectMacUpdater.shared.start() }
        #endif
        guard BananaService.isAvailable else { return }
        NSApplication.shared.registerForRemoteNotifications()
        // At launch too, not only when the Mac is switched to: a Mac opened in the background, or
        // left running for days without a click, still joins the account and keeps its watches.
        MainActor.assumeIsolated {
            BananaAccount.shared.start()
            // The data platform's engine, unless `--no-space-sync` (`SpaceSyncFlag`).
            SpaceSyncLaunch.startIfAsked()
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
        guard BananaService.isCalendarPush(userInfo) else { return }
        Task { @MainActor in
            PlaybackDiagnostics.shared.log("☁️ push", "calendar changed (\(NSApplication.shared.isActive ? "in front" : "behind"))")
            await SmartScheduleStore.shared.calendarChangedElsewhere()
        }
    }
}
#endif
