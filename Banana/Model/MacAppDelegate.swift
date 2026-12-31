#if os(macOS)
import AppKit
import CoreGraphics
import SwiftUI

enum MacMainWindow {
    static let id = "main"
    static let windowIdentifier = NSUserInterfaceItemIdentifier("BananaMainWindow")
}

@MainActor
final class MacWindowRestorationController {
    static let shared = MacWindowRestorationController()

    var reopenMainWindow: (() -> Void)?

    private weak var mainWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var saveWorkItem: DispatchWorkItem?
    private var lastNormalFrame: CGRect?
    private var hasCompletedInitialRestore = false
    private var userInteractedDuringRestore = false
    private var pendingFullScreenRestore = false

    private var persistsWindowState: Bool {
        MacWindowGeometry.capturesWindowState(arguments: ProcessInfo.processInfo.arguments)
    }

    func registerSystemDefaults() {
        let arguments = ProcessInfo.processInfo.arguments
        guard MacWindowGeometry.capturesWindowState(arguments: arguments),
              !arguments.contains("-NSQuitAlwaysKeepsWindows") else { return }
        if UserDefaults.standard.object(forKey: "NSQuitAlwaysKeepsWindows") == nil
            || !UserDefaults.standard.bool(forKey: "NSQuitAlwaysKeepsWindows") {
            UserDefaults.standard.set(true, forKey: "NSQuitAlwaysKeepsWindows")
        }
    }

    func attach(_ window: NSWindow) {
        guard window.sheetParent == nil, !(window is NSPanel) else { return }
        if mainWindow === window { return }
        detach()
        mainWindow = window
        hasCompletedInitialRestore = false
        userInteractedDuringRestore = false
        pendingFullScreenRestore = false

        guard persistsWindowState else {
            hasCompletedInitialRestore = true
            return
        }

        if window.identifier == nil {
            window.identifier = MacMainWindow.windowIdentifier
        }
        window.isRestorable = true
        installObservers(for: window)

        let initialFrame = window.frame
        let savedSnapshot = loadSnapshot()
        guard let snapshot = savedSnapshot,
              let plan = MacWindowGeometry.resolvedPlan(
                  for: snapshot,
                  displays: Self.currentDisplays(),
                  fallbackDisplayIndex: Self.mainDisplayIndex()
              ) else {
            hasCompletedInitialRestore = true
            if !window.styleMask.contains(.fullScreen) {
                lastNormalFrame = window.frame
            }
            recordWindowEvent("window.restore", name: "no_saved_snapshot", window: window, extra: [
                "initial_frame": Self.formatRect(initialFrame),
                "quit_keeps_windows": String(UserDefaults.standard.bool(forKey: "NSQuitAlwaysKeepsWindows")),
            ])
            return
        }

        let appKitMatched = !plan.shouldEnterFullScreen
            ? MacWindowGeometry.frameMatches(initialFrame, plan.frame)
            : window.styleMask.contains(.fullScreen)
        lastNormalFrame = plan.normalFrame ?? (plan.shouldZoom || plan.shouldEnterFullScreen ? nil : plan.frame)
        apply(plan, to: window, allowFullScreenToggle: true)
        recordWindowEvent("window.restore", name: appKitMatched ? "appkit_matched" : "applied_fallback", window: window, extra: [
            "initial_frame": Self.formatRect(initialFrame),
            "target_frame": Self.formatRect(plan.frame),
            "target_zoom": String(plan.shouldZoom),
            "target_fullscreen": String(plan.shouldEnterFullScreen),
            "quit_keeps_windows": String(UserDefaults.standard.bool(forKey: "NSQuitAlwaysKeepsWindows")),
        ])

        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.mainWindow === window else { return }
            if !self.userInteractedDuringRestore {
                self.apply(plan, to: window, allowFullScreenToggle: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(160)) { [weak self, weak window] in
                guard let self, let window, self.mainWindow === window else { return }
                if !self.userInteractedDuringRestore {
                    self.apply(plan, to: window, allowFullScreenToggle: false)
                }
                self.hasCompletedInitialRestore = true
                if !self.pendingFullScreenRestore {
                    self.captureNow()
                }
            }
        }
    }

    func activateOrReopenMainWindow() {
        NSApp.activate()
        if let window = mainWindow
            ?? NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        reopenMainWindow?()
    }

    func prepareForTermination() {
        guard persistsWindowState else { return }
        saveWorkItem?.cancel()
        saveWorkItem = nil
        captureNow()
        if let window = mainWindow {
            window.invalidateRestorableState()
            recordWindowEvent("window.save", name: "termination", window: window, extra: [
                "quit_keeps_windows": String(UserDefaults.standard.bool(forKey: "NSQuitAlwaysKeepsWindows")),
            ])
        }
        UserDefaults.standard.synchronize()
    }

    func captureNow() {
        guard persistsWindowState, hasCompletedInitialRestore, let window = mainWindow else { return }
        guard !window.isMiniaturized else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? window.frame
        let isZoomed = !isFullScreen && MacWindowGeometry.isEffectivelyZoomed(
            frame: window.frame,
            visibleFrame: visibleFrame,
            reportedZoomed: window.isZoomed
        )
        if !isFullScreen && !isZoomed {
            lastNormalFrame = window.frame
        }
        let snapshot = MacWindowSnapshot(
            frame: window.frame,
            normalFrame: lastNormalFrame,
            displayUUID: screen.flatMap(Self.displayUUID(for:)),
            displayName: screen?.localizedName,
            screenVisibleFrame: visibleFrame,
            isZoomed: isZoomed,
            isFullScreen: isFullScreen
        )
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(encoded, forKey: MacWindowGeometry.snapshotKey)
    }

    func captureSummary() -> String {
        guard let snapshot = loadSnapshot() else { return "no saved window state" }
        let r = snapshot.frame
        return "frame=\(Int(r.origin.x)),\(Int(r.origin.y)),\(Int(r.width))x\(Int(r.height)) display=\(snapshot.displayName ?? "unknown") zoomed=\(snapshot.isZoomed) fullScreen=\(snapshot.isFullScreen)"
    }

    private func apply(_ plan: MacWindowRestorePlan, to window: NSWindow, allowFullScreenToggle: Bool) {
        let alreadyFullScreen = window.styleMask.contains(.fullScreen)
        if plan.shouldEnterFullScreen {
            if alreadyFullScreen { return }
            if !MacWindowGeometry.frameMatches(window.frame, plan.frame) {
                window.setFrame(plan.frame, display: true, animate: false)
            }
            if allowFullScreenToggle, !pendingFullScreenRestore {
                pendingFullScreenRestore = true
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.mainWindow === window else { return }
                    if !window.styleMask.contains(.fullScreen) {
                        window.toggleFullScreen(nil)
                    }
                    self.pendingFullScreenRestore = false
                }
            }
            return
        }
        guard !alreadyFullScreen else { return }
        if plan.shouldZoom {
            if !MacWindowGeometry.frameMatches(window.frame, plan.frame) {
                if let normal = plan.normalFrame, !MacWindowGeometry.frameMatches(normal, plan.frame) {
                    window.setFrame(normal, display: false, animate: false)
                }
                if !window.isZoomed {
                    window.zoom(nil)
                }
                if !MacWindowGeometry.frameMatches(window.frame, plan.frame) {
                    window.setFrame(plan.frame, display: true, animate: false)
                }
            }
            return
        }
        if !MacWindowGeometry.frameMatches(window.frame, plan.frame) {
            window.setFrame(plan.frame, display: true, animate: false)
        }
    }

    private func installObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        let debouncedNames: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        for name in debouncedNames {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.hasCompletedInitialRestore {
                        self.scheduleCapture()
                    }
                }
            }
            observers.append(token)
        }
        let immediateNames: [Notification.Name] = [
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.willCloseNotification,
        ]
        for name in immediateNames {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWindow.didEndLiveResizeNotification {
                        self.userInteractedDuringRestore = true
                    }
                    if name == NSWindow.didEnterFullScreenNotification || name == NSWindow.didExitFullScreenNotification {
                        self.pendingFullScreenRestore = false
                    }
                    self.captureNow()
                }
            }
            observers.append(token)
        }
        let liveStart = center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.userInteractedDuringRestore = true }
        }
        observers.append(liveStart)
        let appWillTerminate = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForTermination() }
        }
        observers.append(appWillTerminate)
    }

    private func detach() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let center = NotificationCenter.default
        for token in observers { center.removeObserver(token) }
        observers.removeAll()
        mainWindow = nil
    }

    private func scheduleCapture() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.captureNow() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: item)
    }

    private func loadSnapshot() -> MacWindowSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: MacWindowGeometry.snapshotKey) else { return nil }
        return try? JSONDecoder().decode(MacWindowSnapshot.self, from: data)
    }

    private static func currentDisplays() -> [MacDisplayDescriptor] {
        NSScreen.screens.map { screen in
            MacDisplayDescriptor(
                uuid: displayUUID(for: screen),
                name: screen.localizedName,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame
            )
        }
    }

    private static func mainDisplayIndex() -> Int {
        guard let main = NSScreen.main,
              let index = NSScreen.screens.firstIndex(where: { $0 === main }) else {
            return 0
        }
        return index
    }

    private static func displayUUID(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        guard let unmanaged = CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        let uuid = unmanaged.takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func recordWindowEvent(_ operation: String, name: String, window: NSWindow, extra: [String: String] = [:]) {
        var attributes = extra
        attributes["window_id"] = window.identifier?.rawValue ?? "nil"
        attributes["restorable"] = String(window.isRestorable)
        attributes["frame"] = Self.formatRect(window.frame)
        attributes["zoomed"] = String(window.isZoomed)
        attributes["fullscreen"] = String(window.styleMask.contains(.fullScreen))
        attributes["display"] = window.screen?.localizedName ?? "nil"
        DiagnosticJournal.shared.record(operation: operation, name: name, attributes: attributes)
    }

    private static func formatRect(_ rect: CGRect) -> String {
        "\(Int(rect.origin.x.rounded())),\(Int(rect.origin.y.rounded())),\(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))"
    }
}

struct MacWindowRestorationAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.attachIfReady() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfReady()
        }

        func attachIfReady() {
            guard let window else { return }
            MainActor.assumeIsolated {
                MacWindowRestorationController.shared.attach(window)
            }
        }
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            MacWindowRestorationController.shared.registerSystemDefaults()
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--appearance"), arguments.indices.contains(flag + 1) else { return }
        NSApplication.shared.appearance = NSAppearance(named: arguments[flag + 1] == "light" ? .aqua : .darkAqua)
        #endif
    }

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
        MainActor.assumeIsolated {
            MacWindowRestorationController.shared.prepareForTermination()
            #if BANANA_AI
            MacSubscriptionInference.shared.stopAll()
            MacSandboxRunner.shared.stopIfRunning()
            #endif
        }
        DiagnosticJournal.shared.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            MacWindowRestorationController.shared.prepareForTermination()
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
