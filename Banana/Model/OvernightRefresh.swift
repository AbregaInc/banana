#if BANANA_MODULE_PODCASTS
import Foundation
#if os(iOS)
import BackgroundTasks
#endif

@MainActor
enum OvernightRefresh {
    static let taskID = "com.boris.banana.feeds.overnight"

    #if os(iOS)
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in await run(task) }
        }
    }

    static func schedule() {
        let request = BGProcessingTaskRequest(identifier: taskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        do {
            try BGTaskScheduler.shared.submit(request)
            Log.sync.notice("overnight feeds: scheduled")
        } catch {
            Log.sync.error("overnight feeds: submit FAILED — \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func run(_ task: BGProcessingTask) async {
        let library = WakeCoordinator.shared.library
        let downloads = WakeCoordinator.shared.downloads
        var expired = false
        task.expirationHandler = { expired = true }

        await library.whenLoaded()
        await downloads.refreshFeedsAndReconcile(staleAfter: 3600, allowBackgroundExecution: true)
        guard !expired else {
            task.setTaskCompleted(success: false)
            schedule()
            return
        }
        downloads.backfillWatch()
        downloads.pushWatchManifest()
        Log.sync.notice("overnight feeds: refreshed \(library.podcasts.count) feeds, downloads handed to daemon")
        task.setTaskCompleted(success: true)
        schedule()
    }
    #else
    static func register() {}
    static func schedule() {}
    #endif
}
#endif
