#if BANANA_MODULE_WORKOUTS
import Combine
import Foundation

@MainActor
final class HealthRemovalInbox {
    static let shared = HealthRemovalInbox()

    private let cloud = LegacyKVS.shared
    private static let key = "healthRemovalRequests.v1"
    private static let handledKey = "healthRemovalRequestsHandled.v1"
    private weak var fitness: FitnessStore?
    private weak var health: HealthKitStore?
    private var observer: NSObjectProtocol?
    private var summaries: AnyCancellable?
    private var settling = false
    private var askedAgain = false

    private init() {}

    func attach(fitness: FitnessStore, health: HealthKitStore) {
        guard DeviceRole.current.isHub else { return }
        self.fitness = fitness
        self.health = health
        observer = LegacyKVS.observeExternalChanges(tier: .health) { [weak self] in
            Task { @MainActor in
                await LegacyCloud.applyingFromCloud(LegacyCloud.ApplyScope(["health.removalRequest": nil])) { await self?.settle() }
            }
        }
        summaries = fitness.$summaries
            .map { $0.count }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in Task { @MainActor in await self?.settle() } }
        Task { await settle() }
    }

    func ask(_ target: HealthRemovalRequest.Target, now: Date = Date()) {
        guard !DeviceRole.current.isHub else { return }
        let request = HealthRemovalRequest(target: target, askedAt: now)
        let next = HealthRemovalRequests.adding(request, to: stored, now: now)
        guard let data = try? JSONEncoder().encode(next) else { return }
        cloud.set(data, forKey: Self.key)
        cloud.synchronize()
        MoveOver.changed(type: Self.spaceType, ids: [request.id.uuidString])
    }

    func settle() async {
        guard FeatureAccessStore.fitnessAllowed else { return }
        guard DeviceRole.current.isHub, let fitness, let health else { return }
        guard !settling else { askedAgain = true; return }
        settling = true
        defer { settling = false }
        repeat {
            askedAgain = false
            let requests = all
            var handled = handledIDs.intersection(requests.map(\.id))
            for request in requests where !handled.contains(request.id) {
                guard FeatureAccessStore.fitnessAllowed else { break }
                switch HealthRemovalRequests.step(for: request, health: health.workouts,
                                                  summaryStarts: fitness.summaries.map(\.start), now: Date()) {
                case .wait:
                    continue
                case .remove(let id):
                    let done = await health.remove(workoutID: id)
                    Log.sync.info("health removal asked by another device: \(String(describing: done), privacy: .public)")
                    if done.failure != nil { continue }
                case .expect(let start):
                    health.expectRemoval(near: start)
                case .drop:
                    break
                }
                handled.insert(request.id)
            }
            let done = handled.subtracting(handledIDs)
            handledIDs = handled
            if !done.isEmpty { MoveOver.changed(type: Self.spaceType, ids: done.map(\.uuidString).sorted()) }
        } while askedAgain
    }

    private var stored: [HealthRemovalRequest] {
        cloud.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([HealthRemovalRequest].self, from: $0) } ?? []
    }

    static let spaceType = "health.removalRequest"
    private static let spaceKey = "healthRemovalRequests.space"

    private var fromSpace: [HealthRemovalRequest] {
        get { UserDefaults.standard.data(forKey: Self.spaceKey).flatMap { try? JSONDecoder().decode([HealthRemovalRequest].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.spaceKey) }
    }

    var all: [HealthRemovalRequest] {
        var seen = Set<UUID>()
        return (stored + fromSpace).filter { seen.insert($0.id).inserted }
    }

    var outcomes: [UUID: String] {
        Dictionary(uniqueKeysWithValues: handledIDs.map { ($0, "handled") })
    }

    func adoptFromSpace(_ requests: [HealthRemovalRequest], done: Set<UUID> = []) {
        if DeviceRole.current.isHub, !done.isSubset(of: handledIDs) { handledIDs.formUnion(done) }
        let now = Date()
        var kept = fromSpace
        for request in requests where !kept.contains(where: { $0.id == request.id }) { kept.append(request) }
        kept = Array(kept.filter { $0.isLive(at: now) }.suffix(HealthRemovalRequests.limit))
        fromSpace = kept
        Task { await settle() }
    }

    func clearForAccountChange() {
        guard !LegacyCloud.mayWrite(.health) else { return }
        fromSpace = []
        handledIDs = []
        cloud.removeObject(forKey: Self.key)
    }

    func removeFromSpace(_ ids: [UUID]) {
        let gone = Set(ids)
        fromSpace = fromSpace.filter { !gone.contains($0.id) }
    }

    private var handledIDs: Set<UUID> {
        get {
            Set((UserDefaults.standard.stringArray(forKey: Self.handledKey) ?? []).compactMap(UUID.init(uuidString:)))
        }
        set {
            UserDefaults.standard.set(newValue.map(\.uuidString).sorted(), forKey: Self.handledKey)
        }
    }
}
#endif
