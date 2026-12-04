import SwiftUI
import WidgetKit
import AppIntents
import WatchKit

@main
struct BananaWatchApp: App {
    @WKApplicationDelegateAdaptor(WorkoutRecoveryDelegate.self) private var appDelegate
    @StateObject private var recorder = WorkoutRecorder.shared
    @StateObject private var episodes = WatchEpisodeStore.shared
    @StateObject private var audio = WatchAudioPlayer.shared
    @StateObject private var downloader = WatchDownloadManager.shared
    @StateObject private var remote = WatchPhoneRemote.shared
    @StateObject private var workoutPlans = WatchWorkoutPlanStore.shared

    init() {
        HealthFileProtection.protectApplicationPreferences()
        let recovered = DiagnosticJournal.shared.startProcessSession(attributes: [
            "app": "BananaWatch",
            "version": Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "build": Bundle.main.object(
                forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
        ])
        WatchSyncManager.shared.activate()
        if !recovered.isEmpty {
            WatchSyncManager.shared.queueDiagnosticSnapshot(
                reason: "recovered_incomplete_operation")
        }
        let mtime = Bundle.main.executableURL
            .flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]) }?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let stamp = String(Int(mtime))
        if UserDefaults.standard.string(forKey: "launchReloadStamp") != stamp {
            BananaShortcuts.updateAppShortcutParameters()
            WidgetCenter.shared.reloadAllTimelines()
            UserDefaults.standard.set(stamp, forKey: "launchReloadStamp")
        }
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(recorder)
                .environmentObject(episodes)
                .environmentObject(audio)
                .environmentObject(downloader)
                .environmentObject(remote)
                .environmentObject(workoutPlans)
        }
        .backgroundTask(.urlSession(WatchDownloadManager.sessionIdentifier)) {
            await WatchDownloadManager.shared.awaitBackgroundEvents()
        }
    }
}
