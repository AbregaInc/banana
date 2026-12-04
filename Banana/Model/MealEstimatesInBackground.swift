#if BANANA_MODULE_FOOD
#if os(iOS)
import BackgroundTasks
import Foundation
import UIKit

@available(iOS 26, *)
@MainActor
enum ContinuedMealEstimates {
    private static let prefix = "com.boris.banana.meals.estimate"
    private static var running: String?

    static func startIfNeeded(meals: Int) {
        guard running == nil, meals > 0, UIApplication.shared.applicationState == .active else { return }
        let id = "\(prefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in await run(task) }
        }
        guard registered else {
            PlaybackDiagnostics.shared.log("🍽 estimate", "continued: registration refused")
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: id, title: "Estimating meals",
            subtitle: MealEstimateProgress.subtitle(done: 0, total: meals))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            running = id
            PlaybackDiagnostics.shared.log("🍽 estimate", "continued: started for \(meals) meal(s)")
        } catch {
            PlaybackDiagnostics.shared.log("🍽 estimate", "continued: not started — \(error.localizedDescription)")
        }
    }

    private static func run(_ task: BGContinuedProcessingTask) async {
        defer { running = nil }
        let processor = MealBacklogProcessor.shared
        var expired = false
        task.expirationHandler = {
            expired = true
            Task { @MainActor in
                processor.suspending()
                PlaybackDiagnostics.shared.log("🍽 estimate", "continued: stopped by the system")
            }
        }
        let progress = task.progress
        var meals = processor.pendingHere
        var done = 0
        var currentSince = Date()
        progress.totalUnitCount = Int64(max(meals.count, 1)) * MealEstimateProgress.unitsPerMeal
        progress.completedUnitCount = 0

        while !expired {
            let pending = processor.pendingHere
            meals.formUnion(pending)
            let finished = meals.count - pending.count
            if finished != done {
                done = finished
                currentSince = Date()
                task.updateTitle("Estimating meals", subtitle: MealEstimateProgress.subtitle(done: done, total: meals.count))
            }
            progress.totalUnitCount = Int64(max(meals.count, 1)) * MealEstimateProgress.unitsPerMeal
            progress.completedUnitCount = MealEstimateProgress.completed(
                done: done, total: meals.count, secondsIntoCurrent: Date().timeIntervalSince(currentSince))
            if pending.isEmpty { break }
            try? await Task.sleep(for: .seconds(1))
        }
        if !expired { progress.completedUnitCount = progress.totalUnitCount }
        PlaybackDiagnostics.shared.log("🍽 estimate", "continued: \(expired ? "cut short" : "done") — \(done) of \(meals.count)")
        task.setTaskCompleted(success: !expired)
    }
}

@MainActor
enum MealEstimateCatchUp {
    static let taskID = "com.boris.banana.meals.catchup"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in await run(task) }
        }
    }

    static func scheduleIfNeeded() {
        guard MealBacklogProcessor.shared.hasWorkHere else { return }
        let request = BGProcessingTaskRequest(identifier: taskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        do {
            try BGTaskScheduler.shared.submit(request)
            PlaybackDiagnostics.shared.log("🍽 estimate", "catch-up: scheduled for the next charge")
        } catch {
            PlaybackDiagnostics.shared.log("🍽 estimate", "catch-up: not scheduled — \(error.localizedDescription)")
        }
    }

    private static func run(_ task: BGProcessingTask) async {
        var expired = false
        task.expirationHandler = {
            expired = true
            Task { @MainActor in MealBacklogProcessor.shared.suspending() }
        }
        await SpaceSyncLaunch.syncAndWait(reason: "meal estimates while charging")
        await WellnessStore.shared.whenLoaded()
        let processor = MealBacklogProcessor.shared
        processor.startIfNeeded(wellness: .shared)
        let started = Date()
        var estimated = Set<UUID>()
        while !expired {
            processor.kick()
            let pending = processor.pendingHere
            estimated.formUnion(pending)
            if pending.isEmpty, !processor.hasWorkHere || Date().timeIntervalSince(started) > 11 * 60 { break }
            try? await Task.sleep(for: .seconds(2))
        }
        PlaybackDiagnostics.shared.log("🍽 estimate", "catch-up: \(expired ? "cut short" : "done") — \(estimated.count) meal(s)")
        if processor.hasWorkHere { scheduleIfNeeded() }
        task.setTaskCompleted(success: !expired)
    }
}
#endif
#endif
