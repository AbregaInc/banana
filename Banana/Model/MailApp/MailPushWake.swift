import Foundation
import Combine
#if os(iOS)
import BackgroundTasks
import GRDB
import UIKit
#endif

@MainActor enum MailPushWake {
    private static var activeGenericCatchUp: Task<Bool, Never>?
    private static var lastForegroundWarmUp: ContinuousClock.Instant?
    private static let foregroundWarmUpCooldown: Duration = .seconds(10)

    static var mailWasOpened: Bool {
        FileManager.default.fileExists(atPath: AppSupport.directory.appending(path: "BananaMail", directoryHint: .isDirectory).path(percentEncoded: false))
    }

    static func warmUpOnForeground() {
        #if !BANANA_PUBLIC
        guard ModuleStore.shared.includes(.email), mailWasOpened else { return }
        if let last = lastForegroundWarmUp, last.duration(to: .now) < foregroundWarmUpCooldown {
            return
        }
        lastForegroundWarmUp = .now
        MailApplication.shared.start()
        Task { @MainActor in
            _ = await catchUp(budget: .seconds(10))
        }
        #endif
    }

    static func catchUp(budget: Duration = .seconds(15), target: BananaService.MailPushTarget? = nil) async -> Bool {
        #if BANANA_PUBLIC
        return false
        #else
        guard mailWasOpened else { return false }
        if target == nil, let existing = activeGenericCatchUp {
            return await existing.value
        }
        let task = Task<Bool, Never> { @MainActor in
            await performCatchUp(budget: budget, target: target)
        }
        if target == nil {
            activeGenericCatchUp = task
        }
        let outcome = await task.value
        if target == nil {
            activeGenericCatchUp = nil
        }
        return outcome
        #endif
    }

    #if !BANANA_PUBLIC
    private static func performCatchUp(budget: Duration, target: BananaService.MailPushTarget?) async -> Bool {
        let app = MailApplication.shared
        let deadline = ContinuousClock.now + budget
        app.start()
        let hasCachedAccounts = !(FeatureAccessStore.shared.cachedMailAccounts ?? []).isEmpty
        if BananaAccount.shared.account == nil {
            Task { await app.refreshAccount() }
        }
        let readyBy = min(deadline, ContinuousClock.now + .seconds(5))
        let source = await withTaskGroup(of: MailLiveSource?.self) { group in
            group.addTask { @MainActor in
                for await (session, failed, account) in app.$session.combineLatest(app.$failed, BananaAccount.shared.$account).values {
                    if failed || Task.isCancelled { return nil }
                    if let session, account != nil || hasCachedAccounts {
                        return session.source.liveMailSource
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(until: readyBy, clock: .continuous)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        guard let source, !Task.isCancelled else {
            PlaybackDiagnostics.shared.log("☁️ push", "mail not pulled: \(source == nil ? "mail not ready" : "window closed before the pull")")
            return false
        }
        let ok = await source.catchUpFromPush(
            budget: ContinuousClock.now.duration(to: deadline),
            includeContent: true,
            includeArchiveFill: false,
            account: target?.account,
            thread: target?.thread,
            message: target?.message
        )
        PlaybackDiagnostics.shared.log("☁️ push", "mail \(ok ? "pulled" : "not pulled")")
        return ok
    }
    #endif

    #if os(iOS)
    static func handle(target: BananaService.MailPushTarget? = nil,
                       completion: @escaping (UIBackgroundFetchResult) -> Void) {
        Window(target: target, completion).start()
    }

    @MainActor private final class Window {
        private let target: BananaService.MailPushTarget?
        private var completion: ((UIBackgroundFetchResult) -> Void)?
        private var assertion: AppBackgroundTask?
        private var worker: Task<Void, Never>?
        private var timeout: Task<Void, Never>?

        init(target: BananaService.MailPushTarget? = nil, _ completion: @escaping (UIBackgroundFetchResult) -> Void) {
            self.target = target
            self.completion = completion
        }

        private var released = false

        func start() {
            DatabaseSuspensionGuard.shared.beginBackgroundWork()
            assertion = AppBackgroundTask(named: "mail-push") { [weak self] in
                PlaybackDiagnostics.shared.log("☁️ push", "mail window expired by the system")
                DatabaseSuspensionGuard.shared.suspendImmediately()
                self?.finish(.failed)
                self?.release()
            }
            worker = Task {
                let ok = await MailPushWake.catchUp(budget: .seconds(15), target: target)
                finish(ok ? .newData : .noData)
                release()
            }
            timeout = Task {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                PlaybackDiagnostics.shared.log("☁️ push", "mail window reached soft budget")
                finish(.noData)
                release()
            }
        }

        private func finish(_ result: UIBackgroundFetchResult) {
            guard let callback = completion else { return }
            completion = nil
            worker?.cancel()
            timeout?.cancel()
            timeout = nil
            callback(result)
        }

        private func release() {
            guard !released else { return }
            released = true
            worker = nil
            assertion?.end()
            assertion = nil
            DatabaseSuspensionGuard.shared.endBackgroundWork()
        }
    }
    #endif
}

@MainActor
enum MailBackgroundRefresh {
    static let taskID = "com.boris.banana.mail.refresh"
    static let normalInterval: TimeInterval = 15 * 60
    static let lowPowerInterval: TimeInterval = 30 * 60

    static func interval(lowPower: Bool) -> TimeInterval {
        lowPower ? lowPowerInterval : normalInterval
    }

    #if os(iOS) && !BANANA_PUBLIC
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in await run(task) }
        }
    }

    static func schedule() {
        guard ModuleStore.shared.includes(.email), MailPushWake.mailWasOpened else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date().addingTimeInterval(
            interval(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        )
        do {
            try BGTaskScheduler.shared.submit(request)
            PlaybackDiagnostics.shared.log("☁️ push", "mail refresh scheduled")
        } catch {
            PlaybackDiagnostics.shared.log("☁️ push", "mail refresh schedule failed: \(error.localizedDescription)")
        }
    }

    private static func run(_ task: BGAppRefreshTask) async {
        schedule()
        DatabaseSuspensionGuard.shared.beginBackgroundWork()
        var expired = false
        let work = Task { @MainActor in
            async let mailDone: Bool = MailPushWake.catchUp(budget: .seconds(15))
            SpaceSyncLaunch.sync(reason: "mail background refresh")
            return await mailDone
        }
        task.expirationHandler = {
            Task { @MainActor in
                expired = true
                work.cancel()
                DatabaseSuspensionGuard.shared.suspendImmediately()
            }
        }
        let pulled = await work.value
        DatabaseSuspensionGuard.shared.endBackgroundWork()
        task.setTaskCompleted(success: !expired && pulled)
    }
    #else
    static func register() {}
    static func schedule() {}
    #endif
}
