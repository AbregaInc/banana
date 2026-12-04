#if BANANA_MODULE_FOOD
import Foundation

@MainActor
final class MealEstimators: ObservableObject {
    static let shared = MealEstimators()
    private static let key = "mealEstimators.v1"
    static let refresh: TimeInterval = 15 * 60

    @Published private(set) var all: [String: MealEstimatorStatus] = [:]
    private let cloud = LegacyKVS.shared
    private var observer: NSObjectProtocol?

    private init() {
        read()
        observer = LegacyKVS.observeExternalChanges(tier: .health) { MealEstimators.shared.read() }
    }

    func publish(_ status: MealEstimatorStatus) {
        let id = MealInboxStore.installID
        if let current = all[id], Self.same(current, status),
           status.at.timeIntervalSince(current.at) < Self.refresh {
            return
        }
        var next = all
        next[id] = status
        if all[id].map({ !Self.same($0, status) }) ?? true {
            PlaybackDiagnostics.shared.log("🍽 estimators", "this \(status.device): \(Self.describe(status))")
        }
        let changed = all[id].map { !Self.same($0, status) } ?? true
        all = next
        if let data = try? JSONEncoder().encode(next) { cloud.set(data, forKey: Self.key) }
        if changed || reportedAt.map({ status.at.timeIntervalSince($0) >= Self.spaceHeartbeat }) ?? true {
            reportedAt = status.at
            MoveOver.changed(type: Self.spaceType, ids: [id])
        }
    }

    private var reportedAt: Date?
    static let spaceHeartbeat: TimeInterval = 10 * 60

    static let spaceType = "food.estimatorStatus"

    func adoptFromSpace(_ changes: [String: MealEstimatorStatus?]) {
        var next = all
        for (id, status) in changes where id != MealInboxStore.installID { next[id] = status }
        guard next != all else { return }
        all = next
        if let data = try? JSONEncoder().encode(next) { cloud.set(data, forKey: Self.key) }
    }

    static func describe(_ status: MealEstimatorStatus) -> String {
        "text \(status.canReadText ? "yes" : "no"), photos \(status.canReadPhotos ? "yes" : "no"), \(status.onPower ? "on power" : "not on power")"
    }

    private static func same(_ a: MealEstimatorStatus, _ b: MealEstimatorStatus) -> Bool {
        a.device == b.device && a.canReadPhotos == b.canReadPhotos && a.canReadText == b.canReadText
            && a.onPower == b.onPower
    }

    private func read() {
        guard let data = cloud.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([String: MealEstimatorStatus].self, from: data) else { return }
        var merged = decoded
        merged[MealInboxStore.installID] = all[MealInboxStore.installID] ?? decoded[MealInboxStore.installID]
        for (id, status) in merged where id != MealInboxStore.installID {
            if all[id].map({ !Self.same($0, status) }) ?? true {
                PlaybackDiagnostics.shared.log("🍽 estimators", "\(status.device): \(Self.describe(status))")
            }
        }
        let arrived = merged.filter { $0.key != MealInboxStore.installID && all[$0.key] != $0.value }.map(\.key).sorted()
        if !arrived.isEmpty, LegacyCloud.isApplyingFromCloud { MoveOver.changed(type: Self.spaceType, ids: arrived) }
        if merged != all { all = merged }
    }
}
#endif
