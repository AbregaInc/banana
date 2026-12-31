import Foundation
import Combine
#if os(iOS)
import GRDB
import UIKit
#endif

@MainActor enum MailPushWake {
    static var mailWasOpened: Bool {
        FileManager.default.fileExists(atPath: AppSupport.directory.appending(path: "BananaMail", directoryHint: .isDirectory).path(percentEncoded: false))
    }

    static func catchUp(budget: Duration = .seconds(20), target: BananaService.MailPushTarget? = nil) async -> Bool {
        #if BANANA_PUBLIC
        return false
        #else
        guard mailWasOpened else { return false }
        let app = MailApplication.shared
        let deadline = ContinuousClock.now + budget
        app.start()
        if BananaAccount.shared.account == nil {
            Task { await app.refreshAccount() }
        }
        let readyBy = min(deadline, ContinuousClock.now + .seconds(8))
        let source = await withTaskGroup(of: MailLiveSource?.self) { group in
            group.addTask { @MainActor in
                for await (session, failed, account) in app.$session.combineLatest(app.$failed, BananaAccount.shared.$account).values {
                    if failed || Task.isCancelled { return nil }
                    if let session, account != nil { return session.source.liveMailSource }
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
            account: target?.account,
            thread: target?.thread,
            message: target?.message
        )
        PlaybackDiagnostics.shared.log("☁️ push", "mail \(ok ? "pulled" : "not pulled")")
        return ok
        #endif
    }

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
                let ok = await MailPushWake.catchUp(target: target)
                finish(ok ? .newData : .noData)
                release()
            }
            timeout = Task {
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                PlaybackDiagnostics.shared.log("☁️ push", "mail window timed out")
                finish(.failed)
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
