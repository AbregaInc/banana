import Combine
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
enum SpaceSyncLaunch {
    private(set) static var engine: SpaceSync?
    private static var engineAccount: String?
    private static var starting: Task<Void, Never>?
    private static var watching: AnyCancellable?
    private static var ticking: Task<Void, Never>?
    private static var observers: [NSObjectProtocol] = []
    private static var networkBack: AnyCancellable?
    static let quitLimit: Duration = .seconds(5)
    static let tick: Duration = .seconds(60)
    private static let binding = SyncAccountBinding.current
    private static var stores: SyncStores?
    private static var adapters: [any RecordAdapter]?
    private static var moveOver: MoveOver?
    private static var accountReadAt: Date?
    private static var startingToken: UUID?

    static var boundAccount: String? { binding.account }

    static func startIfAsked() {
        guard SpaceSyncFlag.isOn, BananaService.isAvailable, watching == nil else { return }
        LocalEditJournal.report = { PlaybackDiagnostics.shared.log("☁️ space", $0) }
        if let bound = boundAccount {
            DispatchQueue.global(qos: .userInitiated).async { _ = LocalEditJournal.shared(account: bound) }
        }
        watching = BananaAccount.shared.$account.map { $0?.id }.removeDuplicates()
            .sink { accountSeen($0) }
        Task { _ = await engineStarted() }
        networkBack = SyncTriggers.whenNetworkReturns(NetworkMonitor.shared.$isOnline) { sync(reason: "network back") }
        #if os(iOS)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                sync(reason: "foreground")
                startTicking()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { stopTicking() }
        })
        #elseif os(macOS)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sync(reason: "foreground") }
        })
        #endif
    }

    private static func accountSeen(_ id: String?) {
        guard let id else {
            stopEngine(reason: "signed out")
            return
        }
        if let change = binding.change(signingInAs: id) {
            accountChanged(change)
            return
        }
        start(account: id)
    }

    static func accountChanged(_ change: SyncAccountChange) {
        stopEngine(reason: "another account signed in")
        PlaybackDiagnostics.shared.log("☁️ space", "another account signed in: nothing syncs until the person says what to do with this device\u{2019}s data")
        SpaceSyncQuestions.shared.accountChanged(change)
    }

    static func keepDataThenStart(as account: String) {
        guard BananaAccount.shared.account?.id == account else { return }
        PlaybackDiagnostics.shared.log("☁️ space", "the person kept the data this device already had")
        start(account: account)
    }

    static func clearDeviceThenStart(from old: String, to new: String) {
        guard BananaAccount.shared.account?.id == new else { return }
        guard let stores else {
            pendingClear = (old, new)
            return
        }
        pendingClear = nil
        for tier in LegacyTier.allCases where LegacyCloud.mayWrite(tier) { LegacyCloud.set(.readOnly, for: tier) }
        Task { @MainActor in
            guard let cleared = await SyncAdapters.clearLocalData(stores, previousAccount: old) else {
                PlaybackDiagnostics.shared.log("☁️ space", "another account: local clear did not finish; sync is held")
                return
            }
            PlaybackDiagnostics.shared.log("☁️ space", "cleared \(cleared) item(s) of the other account from this device")
            guard BananaAccount.shared.account?.id == new else { return }
            forget(account: old)
            binding.bindAfterClearing(new)
            start(account: new)
        }
    }

    private static var pendingClear: (from: String, to: String)?

    private static func askForConsentIfWaiting(_ move: MoveOver?) {
        guard let move, move.state.health.phase == .held else { return }
        SpaceSyncQuestions.shared.healthWaiting()
    }

    static func forget(account: String) {
        let running = engineAccount == account ? engine : nil
        let opening = starting
        if engineAccount == account || boundAccount == account { stopEngine(reason: "account deleted") }
        if boundAccount == account {
            binding.forget(account)
            LegacyCloud.modes.bind(account: nil)
        }
        UserDefaults.standard.removeObject(forKey: MoveOver.stateKey(account: account))
        Task { @MainActor in
            await opening?.value
            if let running {
                await running.stop()
                try? running.mirror.close()
            }
            let url = RecordMirror.url(account: account)
            var removed = false
            for path in [url.path(percentEncoded: false), url.path(percentEncoded: false) + "-wal", url.path(percentEncoded: false) + "-shm", url.path(percentEncoded: false) + "-journal"] {
                if (try? FileManager.default.removeItem(atPath: path)) != nil { removed = true }
            }
            LocalEditJournal.discard(account: account)
            if removed { PlaybackDiagnostics.shared.log("☁️ space", "the deleted account's mirror is gone") }
        }
    }

    @discardableResult
    private static func start(account: String) -> Task<Void, Never>? {
        guard engine == nil, let host = BananaService.host else { return starting }
        if let starting { return starting }
        binding.bind(account)
        LegacyCloud.modes.bind(account: account)
        let device = BananaAccount.shared.deviceIdentifier
        let token = UUID()
        startingToken = token
        let task = Task { @MainActor in
            defer { if startingToken == token { starting = nil; startingToken = nil } }
            do {
                let built = try await Task.detached(priority: .utility) { () throws -> SpaceSync in
                    let catalog = try DataCatalog.bundled()
                    var config = SpaceSync.Configuration(device: device, isHub: DeviceRole.current.isHub, catalog: catalog)
                    config.bodyAccess = { FeatureAccessStore.fitnessAllowed }
                    config.historyStatusChanged = { source, blocked in
                        guard SpaceSyncLaunch.engine === source else { return }
                        SpaceSyncQuestions.shared.blockedTypes = blocked
                    }
                    config.log = { PlaybackDiagnostics.shared.log("☁️ space", $0) }
                    #if os(iOS)
                    config.holdWhilePassing = { reason in
                        let task = await MainActor.run { AppBackgroundTask(named: "space-sync \(reason)") }
                        return { await MainActor.run { task.end() } }
                    }
                    #endif
                    var transport = HTTPSyncTransport(host: host, account: account, credentials: {
                        await MainActor.run { (BananaAccount.shared.authorization, BananaAccount.shared.account?.id) }
                    })
                    transport.sessionRefused = { session, answer in
                        await MainActor.run { BananaAccount.shared.sessionRefused(session, answer: answer) }
                    }
                    return try SpaceSync(mirror: RecordMirror(url: RecordMirror.url(account: account)),
                                         transport: transport, config: config,
                                         journal: LocalEditJournal.shared(account: account))
                }.value
                guard !Task.isCancelled, boundAccount == account, startingToken == token else {
                    await built.stop()
                    try? built.mirror.close()
                    return
                }
                engine = built
                engineAccount = account
                PlaybackDiagnostics.shared.log("☁️ space", "engine started (\(DeviceRole.current.name))")
                sync(reason: "start")
                startTicking()
                await attachStores()
            } catch {
                PlaybackDiagnostics.shared.log("☁️ space", "engine didn't start: \(error.localizedDescription)")
            }
        }
        starting = task
        return task
    }

    static func storesReady(_ ready: SyncStores) {
        guard SpaceSyncFlag.isOn, stores == nil else { return }
        stores = ready
        LegacyCloud.registerChannels()
        if let pendingClear { return clearDeviceThenStart(from: pendingClear.from, to: pendingClear.to) }
        Task { await attachStores() }
    }

    private static func attachStores() async {
        guard let engine, let account = engineAccount, let stores, adapters == nil else { return }
        await SyncAdapters.prepareEverythingElse()
        guard self.engine === engine, adapters == nil else { return }
        let joining = SyncAdapters.all(stores)
        adapters = joining
        for adapter in joining { await engine.registerAdapter(adapter) }
        guard self.engine === engine else { return }
        await seedNewTypes(engine, adapters: joining)
        var deps = MoveOver.Dependencies(
            engine: engine, isHub: DeviceRole.current.isHub, channels: LegacyCloud.channels,
            localTypes: Set(joining.flatMap(\.types)).subtracting(
                Set(LegacyCloud.channels.flatMap(\.types)).union(LegacyInventory.withoutLegacy)),
            adapters: joining,
            modes: LegacyCloud.modes, account: { maxAge in await accountSummary(for: account, maxAge: maxAge) },
            stateKey: MoveOver.stateKey(account: account),
            log: { PlaybackDiagnostics.shared.log("☁️ move", $0) },
            purge: { [purge = ICloudPurge.live(account: account)] summary, state in
                await purge.runIfDue(ICloudPurge.Situation(asked: SpaceSyncFlag.isOn, icloud: summary.icloud, move: state))
            })
        #if os(iOS)
        deps.holdBackground = { name, expired in
            let task = AppBackgroundTask(named: name, expired: expired)
            return { task.end() }
        }
        #endif
        let move = MoveOver(deps)
        moveOver = move
        PlaybackDiagnostics.shared.log("☁️ space", "\(joining.count) adapter(s) joined; the move off iCloud starts")
        SpaceSyncQuestions.shared.engineStarted(account: account, consent: await engine.healthConsent)
        await move.start()
        askForConsentIfWaiting(move)
        if let kept = engine.journal?.count, kept > 0 {
            PlaybackDiagnostics.shared.log("☁️ space", "\(kept) edit(s) kept from before haven't reached the outbox: sending")
            sync(reason: "kept edits")
        }
    }

    private static func seedNewTypes(_ engine: SpaceSync, adapters: [any RecordAdapter]) async {
        let status = await engine.status()
        let registered = Set(adapters.flatMap(\.types))
        let fresh = LegacyInventory.withoutLegacy.filter {
            registered.contains($0) && !status.seeded.contains($0) && !status.awaitingPhoneSet.contains($0)
        }
        guard !fresh.isEmpty else { return }
        PlaybackDiagnostics.shared.log("☁️ space", "seeding \(fresh.sorted().joined(separator: ", ")), which never lived in iCloud")
        await engine.seed(types: fresh.sorted(), waitsForHub: false)
    }

    private static func accountSummary(for account: String, maxAge: TimeInterval) async -> MoveOver.Account? {
        if BananaAccount.shared.account == nil || accountReadAt.map({ Date().timeIntervalSince($0) >= maxAge }) ?? true {
            if await BananaAccount.shared.refresh() { accountReadAt = Date() }
        }
        guard let summary = BananaAccount.shared.account, summary.id == account else { return nil }
        return MoveOver.Account(summary)
    }

    private static func stopEngine(reason: String) {
        SpaceSyncQuestions.shared.engineStopped()
        moveOver?.stop()
        moveOver = nil
        adapters = nil
        stopTicking()
        starting?.cancel()
        starting = nil
        startingToken = nil
        if let engine {
            Task { await engine.stop() }
            PlaybackDiagnostics.shared.log("☁️ space", "engine stopped: \(reason)")
        }
        engine = nil
        engineAccount = nil
    }

    static func sync(reason: String) {
        Task { await syncAndWait(reason: reason) }
    }

    static func syncAndWait(reason: String) async {
        guard let engine = await engineStarted() else { return }
        let move = moveOver
        await engine.syncNow(reason: reason)
        await move?.advance()
        askForConsentIfWaiting(move)
    }

    static func flush(reason: String) {
        #if os(iOS)
        let background = AppBackgroundTask(named: "space-sync \(reason)")
        #endif
        Task { @MainActor in
            if let engine = await engineStarted() { await engine.syncNow(reason: reason) }
            #if os(iOS)
            background.end()
            #endif
        }
    }

    static var flushesBeforeQuit: Bool { engine != nil }

    static func flushBeforeQuit() async {
        guard let engine else { return }
        let kept = engine.journal?.count ?? 0
        let waiting = await engine.status().pendingRecords
        guard kept > 0 || waiting > 0 else { return }
        let sent = await SyncTriggers.finish(within: quitLimit) { await engine.syncNow(reason: "quit") }
        PlaybackDiagnostics.shared.logImmediately("☁️ space", sent
            ? "quit: \(kept) edit(s) and \(waiting) waiting record(s) had a pass before closing"
            : "quit: the pass didn't finish in \(quitLimit); what's left goes at the next launch")
    }

    private static var lastStepAway: Date?

    static func stepWhileAway(now: Date = Date()) {
        guard MovePace.stepDue(last: lastStepAway, now: now) else { return }
        lastStepAway = now
        sync(reason: "while playing")
    }

    private static func engineStarted() async -> SpaceSync? {
        if MovePace.startsWithoutAccountYet(flagOn: SpaceSyncFlag.isOn, serviceAvailable: BananaService.isAvailable,
                                            signedIn: BananaAccount.shared.isSignedIn, bound: boundAccount,
                                            engineRunning: engine != nil), let bound = boundAccount {
            if BananaAccount.shared.account == nil { await BananaAccount.shared.refresh() }
            if BananaAccount.shared.account?.id == bound { await start(account: bound)?.value }
        }
        await starting?.value
        return engine
    }

    static func accountOrder(type: String) async -> [String: Int64] {
        guard let engine else { return [:] }
        return await engine.accountOrder(type: type)
    }

    static func exchange(type: String, sent: [String], reason: String) async -> [String: Int64]? {
        guard let engine = await engineStarted(), adapters != nil else { return nil }
        return await engine.exchange(type: type, sent: sent, reason: reason)
    }

    static func adaptersJoined() async -> Bool {
        for _ in 0..<120 {
            if engine != nil, adapters != nil { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    static func replay(types: [String]) {
        guard let engine, adapters != nil else { return }
        Task { await engine.replay(types: types) }
    }

    static func ensureBlob(type: String, id: String, field: String) async -> Bool {
        guard let engine, adapters != nil else { return false }
        return await engine.ensureBlob(type: type, id: id, field: field)
    }

    static func handlePush() async -> Bool {
        guard let engine = await engineStarted() else { return false }
        await engine.syncNow(reason: "push")
        #if BANANA_MODULE_FOOD && os(iOS)
        await MealPhotoNotifications.askAboutNew()
        #endif
        await moveOver?.advance()
        return true
    }

    #if os(iOS)
    static func handlePush(completion: @escaping (UIBackgroundFetchResult) -> Void) {
        let finish = PushCompletion(completion)
        let background = AppBackgroundTask(named: "space-sync")
        Task { @MainActor in
            let ran = await handlePush()
            finish.call(ran ? .newData : .noData)
            background.end()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(25))
            finish.call(.newData)
        }
    }
    #endif

    private static func startTicking() {
        #if os(iOS)
        let active = UIApplication.shared.applicationState == .active
        #else
        let active = true
        #endif
        guard MovePace.shouldStartTicker(active: active, engineRunning: engine != nil, ticking: ticking != nil) else { return }
        ticking = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                guard !Task.isCancelled else { return }
                sync(reason: "tick")
            }
        }
    }

    private static func stopTicking() {
        ticking?.cancel()
        ticking = nil
    }
}

#if os(iOS)
@MainActor
private final class PushCompletion {
    private var completion: ((UIBackgroundFetchResult) -> Void)?
    init(_ completion: @escaping (UIBackgroundFetchResult) -> Void) { self.completion = completion }

    func call(_ result: UIBackgroundFetchResult) {
        completion?(result)
        completion = nil
    }
}

#endif
