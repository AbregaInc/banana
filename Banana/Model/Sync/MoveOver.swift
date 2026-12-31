import Foundation

@MainActor
final class MoveOver {
    struct Account: Equatable, Sendable {
        var hasIPhone: Bool?
        var seeded: Set<String> = []
        var allFlipped = false
        var icloud: String?

        init(hasIPhone: Bool?, seeded: Set<String> = [], allFlipped: Bool = false, icloud: String? = nil) {
            self.hasIPhone = hasIPhone
            self.seeded = seeded
            self.allFlipped = allFlipped
            self.icloud = icloud
        }

        init(_ summary: BananaService.Account) {
            hasIPhone = summary.hasIPhone
            seeded = Set(summary.seeded ?? [])
            allFlipped = summary.flipped == true || summary.icloud == "purge"
            icloud = summary.icloud
        }

        var presence: SpaceSync.HubPresence {
            switch hasIPhone {
            case nil: .unknown
            case false?: .none
            case true?: .seeded(seeded)
            }
        }
    }

    enum Phase: String, Codable, Sendable {
        case waiting
        case held
        case seeding
        case flipped
        case off
    }

    struct TierState: Codable, Equatable, Sendable {
        var phase: Phase = .waiting
        var flippedAt: Date?
        var seededAt: Date?
        var pendingDeletes: [String: Set<String>] = [:]
        var absent: [String: Set<String>] = [:]
        var readersOff = false
        var drained: Set<String>?

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = try c.decodeIfPresent(Phase.self, forKey: .phase) ?? .waiting
            flippedAt = try c.decodeIfPresent(Date.self, forKey: .flippedAt)
            seededAt = try c.decodeIfPresent(Date.self, forKey: .seededAt)
            pendingDeletes = try c.decodeIfPresent([String: Set<String>].self, forKey: .pendingDeletes) ?? [:]
            absent = try c.decodeIfPresent([String: Set<String>].self, forKey: .absent) ?? [:]
            readersOff = try c.decodeIfPresent(Bool.self, forKey: .readersOff) ?? false
            drained = try c.decodeIfPresent(Set<String>.self, forKey: .drained)
        }
    }

    struct Report: Codable, Equatable, Sendable {
        var seededAt: Date?
        var flippedAt: Date?
        var seeded: [String]
    }

    struct State: Codable, Equatable, Sendable {
        var personal = TierState()
        var health = TierState()
        var returningChecked = false
        var reported: Report?
        var seedTotal: Int?

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            personal = try c.decodeIfPresent(TierState.self, forKey: .personal) ?? TierState()
            health = try c.decodeIfPresent(TierState.self, forKey: .health) ?? TierState()
            returningChecked = try c.decodeIfPresent(Bool.self, forKey: .returningChecked) ?? false
            reported = try c.decodeIfPresent(Report.self, forKey: .reported)
            seedTotal = try c.decodeIfPresent(Int.self, forKey: .seedTotal)
        }

        subscript(tier: LegacyTier) -> TierState {
            get { tier == .personal ? personal : health }
            set { if tier == .personal { personal = newValue } else { health = newValue } }
        }
    }

    struct Dependencies {
        var engine: SpaceSync
        var isHub: Bool
        var channels: [any LegacyChannel]
        var localTypes: Set<String> = []
        var adapters: [any RecordAdapter]
        var modes: LegacyCloudModeStore
        var account: (_ maxAge: TimeInterval) async -> Account?
        var defaults: UserDefaults = .standard
        var stateKey: String
        var now: () -> Date = { Date() }
        var log: (String) -> Void = { _ in }
        var returningPerson: @MainActor () -> Void = { MoveOver.onReturningPerson?() }
        var holdBackground: (@MainActor (_ name: String, _ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void)? = nil
        var drainTimeout: TimeInterval = 5 * 60
        var purge: (@MainActor (Account, State) async -> Void)? = nil
    }

    static var onReturningPerson: (() -> Void)?

    static var onHealthConsentChanged: ((Bool) -> Void)?

    static var journal: @MainActor () -> LocalEditJournal? = { LocalEditJournal.forBoundAccount() }

    static func grantHealthConsent() async {
        guard let current else { return }
        await current.deps.engine.setHealthConsent(true)
        await current.advance()
    }

    static func withdrawHealthConsent() async {
        guard let current else { return }
        let engine = current.deps.engine
        await engine.setHealthConsent(false)
        await engine.consentWithdrawalConfirmed()
        await current.advance()
    }

    static let drainWindow: TimeInterval = 30 * 86_400

    private(set) static var current: MoveOver?

    let deps: Dependencies
    private(set) var state: State
    private var running = false
    private var again = false

    init(_ deps: Dependencies) {
        self.deps = deps
        state = deps.defaults.data(forKey: deps.stateKey).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    static func stateKey(account: String) -> String { "moveOver.\(account)" }

    func start(listening: Bool = true) async {
        if Self.current !== self { Self.progress.setActivity(nil) }
        Self.current = self
        holdKeptDeletes()
        if listening {
            await deps.engine.setSeedAcknowledgedHandler { [weak self] in await self?.kick() }
            await deps.engine.setHealthConsentHandler { [weak self] granted in await self?.consentChanged(granted) }
        }
        await advance()
    }

    func stop() {
        if Self.current === self {
            Self.current = nil
            Self.progress.setActivity(nil)
            Self.progress.publish(nil)
        }
    }

    private func setActivity(_ activity: ProgressModel.Activity?) {
        if Self.current === self { Self.progress.setActivity(activity) }
    }

    func kick() { Task { await advance() } }

    private func consentChanged(_ granted: Bool) {
        Self.onHealthConsentChanged?(granted)
        kick()
    }

    func advance() async {
        guard !running else { again = true; return }
        running = true
        LegacyCloud.drainExpired = false
        let letGo = deps.holdBackground?("move over") { [weak self] in
            LegacyCloud.drainExpired = true
            self?.log("background time ran out: a drain under way stops, and goes again at the next step")
        }
        defer {
            letGo?()
            LegacyCloud.drainExpired = false
            running = false
        }
        var rounds = 0
        repeat {
            again = false
            await step()
            rounds += 1
        } while again && rounds < 3
        refreshProgress()
    }

    struct DrainTimedOut: Error {}

    private func drain(_ channel: any LegacyChannel, _ tier: LegacyTier) async throws -> DrainResult {
        let began = Date()
        log("\(tier.rawValue): \(channel.name) drain started")
        let zone = Progress.zone(forChannel: channel.name)
        drainStage[tier] = .reading(zone)
        refreshProgress()
        setActivity(.reading)
        defer { setActivity(nil) }
        do {
            let result = try await withTimeLimit(deps.drainTimeout) { try await channel.drainToEnd() }
            let count = { (part: [String: Set<String>]) in part.values.reduce(0) { $0 + $1.count } }
            drainStage[tier] = nil
            log("\(tier.rawValue): \(channel.name) drained in \(String(format: "%.1f", Date().timeIntervalSince(began))) s: "
                + "\(count(result.dirty)) edited, \(count(result.pendingDeletes)) deleted here, \(count(result.absent)) gone elsewhere")
            return result
        } catch {
            drainStage[tier] = .willRetry(zone)
            log("\(tier.rawValue): \(channel.name) didn't drain after \(String(format: "%.1f", Date().timeIntervalSince(began))) s, "
                + "trying again at the next step: \(error)")
            throw error
        }
    }

    private func withTimeLimit<T>(_ seconds: TimeInterval, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let once = ResumeOnce(continuation)
            let timer = Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { once.resume(.failure(DrainTimedOut())) }
            }
            Task { @MainActor in
                do { once.resume(.success(try await work())) } catch { once.resume(.failure(error)) }
                timer.cancel()
            }
        }
    }

    private var accountAge: TimeInterval {
        if LegacyTier.allCases.contains(where: { state[$0].phase == .seeding }) { return 60 }
        if !waitingForHub.isEmpty { return 10 * 60 }
        return 6 * 3_600
    }
    private var waitingForHub: Set<LegacyTier> = []

    private func step() async {
        guard let account = await deps.account(accountAge) else {
            logOnce("waiting for /v1/account")
            return
        }
        await deps.engine.setHubPresence(account.presence)
        if !state.returningChecked {
            guard await checkReturning() else { return }
        }
        let consent = await deps.engine.healthConsent
        for tier in LegacyTier.allCases {
            await step(tier, account: account, consent: consent)
            refreshProgress()
        }
        await report()
        await purgeIfAsked(account)
    }

    private func step(_ tier: LegacyTier, account: Account, consent: Bool) async {
        let types = tierTypes(tier)
        let seeds = tier != .health || consent
        if state[tier].phase == .waiting {
            guard covered(types) else {
                let left = channelTypes(tier).subtracting(registeredTypes)
                if !left.isEmpty { logOnce("\(tier.rawValue): this build carries none of \(left.count) type(s)") }
                return
            }
            guard await hasTheWholeAccount() else {
                logOnce("\(tier.rawValue): waiting for everything the account holds")
                return
            }
            if seeds { guard mayStartBeforeHub(tier, types: types, account: account) else { return } }
            var drained = DrainResult()
            for channel in channels(tier) {
                do {
                    drained.merge(try await drain(channel, tier))
                } catch {
                    return
                }
            }
            drained = drained.only(types)
            state[tier].phase = seeds ? .seeding : .held
            if !seeds { state[tier].flippedAt = deps.now() }
            for (type, ids) in drained.pendingDeletes { state[tier].pendingDeletes[type, default: []].formUnion(ids) }
            state[tier].absent = drained.absent
            state[tier].drained = types
            save()
            for channel in channels(tier) { channel.drainKept() }
            log(seeds ? "\(tier.rawValue): drained, read-only; seeding \(types.count) type(s)"
                      : "\(tier.rawValue): drained, read-only; no Health consent, so it stays on this device")
        }
        if [.flipped, .off].contains(state[tier].phase), seeds, let drained = state[tier].drained, !types.isSubset(of: drained),
           !types.isSubset(of: await deps.engine.status().seeded) {
            guard await hasTheWholeAccount() else { return }
            state[tier].phase = .seeding
            save()
            log("\(tier.rawValue): this build carries \(types.subtracting(drained).count) more type(s); seeding them")
        }
        if state[tier].phase != .waiting {
            if deps.modes.mode(tier) == .readWrite { setMode(.readOnly, tier) }
            if (state[tier].phase == .off || state[tier].readersOff), deps.modes.mode(tier) != .off { setMode(.off, tier) }
            if !state[tier].absent.isEmpty {
                dropBeforeSeed(state[tier].absent)
                state[tier].absent = [:]
                save()
            }
        }
        if state[tier].phase == .held {
            if consent {
                state[tier].phase = .seeding
                save()
                log("\(tier.rawValue): the Health consent is given; seeding \(types.count) type(s)")
            } else {
                if !state[tier].readersOff, readersMayStop(tier, account: account) {
                    setMode(.off, tier)
                    state[tier].readersOff = true
                    save()
                    log("\(tier.rawValue): legacy readers off")
                }
                return
            }
        }
        if state[tier].phase == .seeding, !seeds {
            state[tier].phase = .held
            state[tier].flippedAt = deps.now()
            save()
            log("\(tier.rawValue): the Health consent was withdrawn while seeding; it stays on this device")
            return
        }
        if state[tier].phase == .seeding {
            setActivity(.seeding)
            defer { setActivity(nil) }
            refreshProgress()
            let status = await deps.engine.status()
            let asked = status.seeded.union(status.waitingToSeed).union(status.awaitingPhoneSet)
            if !types.isSubset(of: asked) { await deps.engine.seed(types: types.subtracting(asked).sorted()) }
            await sendPendingDeletes(tier)
            if !(await acknowledged(types)) {
                await deps.engine.syncNow(reason: "move over")
                guard await acknowledged(types) else { return }
            }
            let now = deps.now()
            state[tier].phase = state[tier].readersOff ? .off : .flipped
            state[tier].seededAt = now
            state[tier].flippedAt = state[tier].flippedAt ?? now
            state[tier].pendingDeletes = [:]
            save()
            log("\(tier.rawValue): seed acknowledged; this device no longer writes it to iCloud")
        }
        if state[tier].phase == .flipped, readersMayStop(tier, account: account) {
            setMode(.off, tier)
            state[tier].phase = .off
            save()
            log("\(tier.rawValue): legacy readers off (\(account.allFlipped ? "every device flipped" : "30 days since the flip"))")
        }
    }

    private func readersMayStop(_ tier: LegacyTier, account: Account) -> Bool {
        guard let flippedAt = state[tier].flippedAt else { return false }
        return account.allFlipped || deps.now().timeIntervalSince(flippedAt) >= Self.drainWindow
    }

    private func covered(_ types: Set<String>) -> Bool { !types.isEmpty }

    private func hasTheWholeAccount() async -> Bool {
        if await deps.engine.hasPulledEverything { return true }
        await deps.engine.syncNow(reason: "everything the account holds")
        return await deps.engine.hasPulledEverything
    }

    private func leftInICloud(_ tier: LegacyTier) -> Set<String> {
        channelTypes(tier).subtracting(state[tier].drained ?? registeredTypes)
    }

    private func mayStartBeforeHub(_ tier: LegacyTier, types: Set<String>, account: Account) -> Bool {
        let may: Bool
        if deps.isHub {
            may = true
        } else {
            switch account.presence {
            case .unknown:
                may = false
            case .none:
                may = true
            case .seeded(let seeded):
                may = !seeded.isDisjoint(with: types)
                if !may { logOnce("\(tier.rawValue): waiting for the iPhone's seed") }
            }
        }
        if may { waitingForHub.remove(tier) } else { waitingForHub.insert(tier) }
        return may
    }

    private func acknowledged(_ types: Set<String>) async -> Bool {
        let status = await deps.engine.status()
        guard types.isSubset(of: status.seeded), status.waitingToSeed.isDisjoint(with: types) else { return false }
        guard let counts = try? deps.engine.mirror.read({ try $0.seedCounts() }) else { return false }
        return counts.waiting == 0
    }

    private func refusedTypes() -> Set<String> {
        (try? deps.engine.mirror.read { try $0.refusedSeedTypes() }) ?? []
    }

    private func dropBeforeSeed(_ absent: [String: Set<String>]) {
        for (type, ids) in absent.sorted(by: { $0.key < $1.key }) {
            guard let adapter = adapter(for: type) else { continue }
            let here = Set(adapter.snapshot(type).keys).intersection(ids)
            guard !here.isEmpty else { continue }
            adapter.remove(type, ids: here.sorted())
            log("\(type): dropped \(here.count) item(s) deleted elsewhere before the seed")
        }
    }

    private func sendPendingDeletes(_ tier: LegacyTier) async {
        let pending = state[tier].pendingDeletes
        guard !pending.isEmpty else { return }
        for (type, ids) in pending.sorted(by: { $0.key < $1.key }) {
            guard let adapter = adapter(for: type) else { continue }
            let back = Set(adapter.snapshot(type).keys).intersection(ids)
            if !back.isEmpty { adapter.remove(type, ids: back.sorted()) }
            deps.engine.deleted(type: type, ids: ids.sorted())
        }
        await deps.engine.syncNow(reason: "deletes from before the move")
    }

    private func checkReturning() async -> Bool {
        var status = await deps.engine.status()
        if status.epoch == nil {
            await deps.engine.syncNow(reason: "first pull")
            status = await deps.engine.status()
        }
        guard status.epoch != nil else { return false }
        state.returningChecked = true
        save()
        if await deps.engine.holdsRecordsFromAnotherDevice, state.personal.phase == .waiting, state.health.phase == .waiting {
            log("the space already has data: someone coming back")
            deps.returningPerson()
        }
        return true
    }

    private func report() async {
        let seededTiers = LegacyTier.allCases.filter { state[$0].seededAt != nil }
        let whole = LegacyTier.allCases.allSatisfy { leftInICloud($0).isEmpty || state[$0].phase == .held }
        let noneWrites = whole && LegacyTier.allCases.allSatisfy { tier in
            tierTypes(tier).isEmpty || [.flipped, .held, .off].contains(state[tier].phase)
        }
        guard !seededTiers.isEmpty || noneWrites else { return }
        let refused = refusedTypes()
        if !refused.isEmpty {
            logOnce("⚠️ the service refused records of \(refused.sorted().joined(separator: ", ")) for good: they stay on this device, and the purge waits")
        }
        let status = await deps.engine.status()
        let seeded = seededTiers.flatMap { tierTypes($0) }.filter { status.seeded.contains($0) && !refused.contains($0) }
        let first = seededTiers.compactMap { state[$0].seededAt }.min()
        let next = Report(seededAt: refused.isEmpty && whole ? first : nil,
                          flippedAt: noneWrites ? LegacyTier.allCases.compactMap { state[$0].flippedAt }.max() : nil,
                          seeded: Array(Set(seeded)).sorted())
        guard next != state.reported else { return }
        do {
            try await deps.engine.transport.reportSyncState(device: deps.engine.config.device, seededAt: next.seededAt,
                                                            flippedAt: next.flippedAt, seeded: next.seeded)
            state.reported = next
            save()
            log("reported: \(next.seeded.count) type(s) seeded\(next.seededAt == nil ? " (not whole)" : "")\(next.flippedAt != nil ? ", flipped" : "")")
        } catch {
            log("couldn't report the move, trying again later: \(error)")
        }
    }

    func purgeIfAsked(_ account: Account) async {
        guard account.icloud == "purge", let purge = deps.purge else { return }
        await purge(account, state)
    }

    static func arrived(type: String, ids: [String]) {
        guard let current, !ids.isEmpty else { return }
        switch current.state[LegacyTier(type: type)].phase {
        case .seeding, .flipped:
            let engine = current.deps.engine
            Task { await engine.seedArrived(type: type, ids: ids) }
        case .waiting, .held, .off:
            break
        }
    }

    static func changed(type: String, ids: [String]) {
        let (arriving, own) = split(type, ids)
        arrived(type: type, ids: arriving)
        guard !own.isEmpty else { return }
        guard let current else { return keepForLater(type, own, .changed) }
        current.unhold(type, own)
        current.deps.engine.changed(type: type, ids: own)
    }

    static func offered(type: String, ids: [String]) {
        let (arriving, own) = split(type, ids)
        arrived(type: type, ids: arriving)
        guard !own.isEmpty else { return }
        guard let current else { return keepForLater(type, own, .offered) }
        current.unhold(type, own)
        current.deps.engine.offered(type: type, ids: own)
    }

    private static func keepForLater(_ type: String, _ ids: [String], _ intent: LocalIntents.Intent) {
        journal()?.note(type, ids, intent)
    }

    private func holdKeptDeletes() {
        guard let kept = deps.engine.journal?.entries() else { return }
        for (type, byID) in kept.sorted(by: { $0.key < $1.key }) {
            let deletes = byID.filter { $0.value.intent == .deleted }.keys.sorted()
            if !deletes.isEmpty { hold(type, deletes) }
        }
    }

    private static func split(_ type: String, _ ids: [String]) -> (arriving: [String], own: [String]) {
        guard LegacyCloud.isApplyingFromCloud else { return ([], ids) }
        var arriving: [String] = [], own: [String] = []
        for id in ids {
            if LegacyCloud.isApplyingFromCloud(type: type, id: id) { arriving.append(id) } else { own.append(id) }
        }
        return (arriving, own)
    }

    static func deleted(type: String, ids: [String]) {
        let (legacy, own) = split(type, ids)
        if !legacy.isEmpty { current?.log("\(type): \(legacy.count) delete(s) from an old build not carried to the space") }
        guard !own.isEmpty else { return }
        guard let current else { return keepForLater(type, own, .deleted) }
        current.hold(type, own)
        current.deps.engine.deleted(type: type, ids: own)
    }

    private func hold(_ type: String, _ ids: [String]) {
        let tier = LegacyTier(type: type)
        guard [.waiting, .held, .seeding].contains(state[tier].phase), tierTypes(tier).contains(type) else { return }
        state[tier].pendingDeletes[type, default: []].formUnion(ids)
        save()
    }

    private func unhold(_ type: String, _ ids: [String]) {
        let tier = LegacyTier(type: type)
        let engine = deps.engine
        let ids = ids.filter { !engine.isApplying(type: type, id: $0) }
        guard var held = state[tier].pendingDeletes[type], !held.isDisjoint(with: ids) else { return }
        held.subtract(ids)
        state[tier].pendingDeletes[type] = held.isEmpty ? nil : held
        save()
    }

    struct Progress: Equatable, Sendable {
        enum Stage: Equatable, Sendable {
            case waitingForIPhone
            case reading(String)
            case willRetry(String)
            case uploading(done: Int, of: Int)
            case moving
        }

        var stage: Stage

        func text(locale: Locale = .current) -> String {
            let lead = "Moving to Banana"
            switch stage {
            case .waitingForIPhone: return "\(lead) · waiting for your iPhone"
            case .reading(let zone): return "\(lead) · reading \(zone)"
            case .willRetry(let zone): return "\(lead) · will retry \(zone)"
            case .uploading(let done, let total):
                let number = { (n: Int) in n.formatted(.number.locale(locale)) }
                return "\(lead) · uploading \(number(done)) of \(number(total))"
            case .moving: return lead
            }
        }

        static func zone(forChannel name: String) -> String {
            switch name {
            case "controls zone", "controls zone (health)": "plans"
            case "meals zone": "meals"
            case "wellness zone": "wellness"
            case "progress zone": "progress"
            case "fitness zone": "workouts"
            case "fitness zone (voice notes)", "iCloud Drive": "voice notes"
            case "settings zone", "key-value store", "key-value store (health)": "settings"
            default: "your data"
            }
        }
    }

    @MainActor
    final class ProgressModel: ObservableObject {
        enum Activity { case reading, seeding }

        @Published private(set) var activity: Activity?
        @Published private(set) var value: Progress?
        var interval: TimeInterval = 1
        private var lastPublished = Date.distantPast
        private var pending: Progress?
        private var scheduled: Task<Void, Never>?

        var line: String? { value?.text() }

        func setActivity(_ next: Activity?) {
            guard next != activity else { return }
            #if os(iOS)
            if activity == nil, next != nil { KeepAwake.acquire() }
            if activity != nil, next == nil { KeepAwake.release() }
            #endif
            activity = next
        }

        func publish(_ next: Progress?) {
            pending = next
            guard scheduled == nil else { return }
            let wait = interval - Date().timeIntervalSince(lastPublished)
            guard wait > 0 else { apply(); return }
            scheduled = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.apply()
            }
        }

        private func apply() {
            scheduled = nil
            lastPublished = Date()
            guard value != pending else { return }
            value = pending
        }

        func shouldWatch(active: Bool) -> Bool {
            active && activity == .seeding
        }

        func watch() async {
            while !Task.isCancelled && activity == .seeding {
                MoveOver.current?.refreshProgress()
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
    }

    static let progress = ProgressModel()

    private(set) var progressNow: Progress?
    private var drainStage: [LegacyTier: Progress.Stage] = [:]

    func refreshProgress() {
        progressNow = computeProgress()
        if Self.current === self { Self.progress.publish(progressNow) }
    }

    private func computeProgress() -> Progress? {
        let seeding = LegacyTier.allCases.contains { state[$0].phase == .seeding }
        if seeding {
            let waiting = (try? deps.engine.mirror.read { try $0.seedCounts() })?.waiting ?? 0
            if waiting > (state.seedTotal ?? 0) {
                state.seedTotal = waiting
                save()
            }
            let total = state.seedTotal ?? 0
            if waiting > 0, total > 0 { return Progress(stage: .uploading(done: total - waiting, of: total)) }
        } else if state.seedTotal != nil {
            state.seedTotal = nil
            save()
        }
        for tier in LegacyTier.allCases where state[tier].phase == .waiting {
            if let stage = drainStage[tier] { return Progress(stage: stage) }
        }
        if seeding { return Progress(stage: .moving) }
        if !waitingForHub.isEmpty { return Progress(stage: .waitingForIPhone) }
        return nil
    }

    private var registeredTypes: Set<String> { Set(deps.adapters.flatMap(\.types)) }

    private func adapter(for type: String) -> (any RecordAdapter)? {
        deps.adapters.first { $0.types.contains(type) }
    }

    private func channels(_ tier: LegacyTier) -> [any LegacyChannel] {
        deps.channels.filter { $0.tier == tier }
    }

    private func channelTypes(_ tier: LegacyTier) -> Set<String> { Set(channels(tier).flatMap(\.types)) }

    func tierTypes(_ tier: LegacyTier) -> Set<String> {
        channelTypes(tier).intersection(registeredTypes).union(deps.localTypes.filter { LegacyTier(type: $0) == tier })
    }

    private func setMode(_ mode: LegacyCloudMode, _ tier: LegacyTier) {
        deps.modes.set(mode, for: tier)
        for channel in channels(tier) { channel.setMode(mode) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { deps.defaults.set(data, forKey: deps.stateKey) }
    }

    private func log(_ line: String) { deps.log(line) }

    private var said: Set<String> = []
    private func logOnce(_ line: String) {
        guard said.insert(line).inserted else { return }
        log(line)
    }
}

@MainActor
private final class ResumeOnce<T> {
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

enum MovePace {
    static let whileAway: TimeInterval = 5 * 60

    static func shouldStartTicker(active: Bool, engineRunning: Bool, ticking: Bool) -> Bool {
        active && engineRunning && !ticking
    }

    static func stepDue(last: Date?, now: Date) -> Bool {
        last.map { now.timeIntervalSince($0) >= whileAway } ?? true
    }

    static func startsWithoutAccountYet(flagOn: Bool, serviceAvailable: Bool, signedIn: Bool, bound: String?,
                                       engineRunning: Bool) -> Bool {
        flagOn && serviceAvailable && signedIn && bound != nil && !engineRunning
    }
}
