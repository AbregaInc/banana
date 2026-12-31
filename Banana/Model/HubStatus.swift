import Combine
import Foundation

struct HubStatus: Codable, Equatable, Sendable {
    enum TripLearning: String, Codable, Sendable {
        case running
        case needsAlwaysLocation
        case off

        init(from decoder: Decoder) throws {
            self = TripLearning(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off
        }
    }

    var updatedAt: Date = .distantPast
    var tripLearning: TripLearning?
    var healthConnected: Bool?
    var healthReadAt: Date?
    var alarmsAllowed: Bool?
    var nextAlarm: Date?
    var notificationsAllowed: Bool?
    var watchVersion: String?
    var watchEpisodesPending: Int?
    var armedAlarms: [UUID]?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? .distantPast
        tripLearning = try? c.decodeIfPresent(TripLearning.self, forKey: .tripLearning)
        healthConnected = try? c.decodeIfPresent(Bool.self, forKey: .healthConnected)
        healthReadAt = try? c.decodeIfPresent(Date.self, forKey: .healthReadAt)
        alarmsAllowed = try? c.decodeIfPresent(Bool.self, forKey: .alarmsAllowed)
        nextAlarm = try? c.decodeIfPresent(Date.self, forKey: .nextAlarm)
        notificationsAllowed = try? c.decodeIfPresent(Bool.self, forKey: .notificationsAllowed)
        watchVersion = try? c.decodeIfPresent(String.self, forKey: .watchVersion)
        watchEpisodesPending = try? c.decodeIfPresent(Int.self, forKey: .watchEpisodesPending)
        armedAlarms = try? c.decodeIfPresent([UUID].self, forKey: .armedAlarms)
    }
}

struct HubRequests: Codable, Equatable, Sendable {
    var watchResync: Date?

    enum Kind: CaseIterable, Sendable { case watchResync }

    subscript(kind: Kind) -> Date? {
        get {
            switch kind {
            case .watchResync: watchResync
            }
        }
        set {
            switch kind {
            case .watchResync: watchResync = newValue
            }
        }
    }

    func pending(after handled: HubRequests) -> [Kind] {
        Kind.allCases.filter { kind in
            guard let asked = self[kind] else { return false }
            return asked > (handled[kind] ?? .distantPast)
        }
    }
}

@MainActor
final class HubStatusStore: ObservableObject {
    static let shared = HubStatusStore()

    @Published private(set) var status = HubStatus()

    private let cloud = LegacyKVS.shared
    private static let key = "hubStatus.v1"
    private static let requestsKey = "hubRequests.v1"
    private static let handledKey = "hubRequestsHandled.v1"
    private var observer: NSObjectProtocol?

    var onRequest: ((HubRequests.Kind) -> Void)? {
        didSet { handleRequests() }
    }

    private init() {
        read()
        observer = LegacyKVS.observeExternalChanges(tier: .personal) { [weak self] in
            guard let self else { return }
            let requests = self.storedRequests
            if self.read() { SyncReport.changed(Self.syncStatusType, [Self.syncStatusID]) }
            if self.storedRequests != requests { SyncReport.changed(Self.syncRequestType, [Self.syncRequestID]) }
            self.handleRequests()
        }
    }

    static let syncStatusType = "core.hubStatus"
    static let syncStatusID = "hubStatus"
    static let syncRequestType = "core.hubRequest"
    static let syncRequestID = "requests"

    func resetForAccountChange() {
        status = HubStatus()
    }

    var syncRequests: HubRequests { storedRequests }

    func adoptSynced(_ remote: HubStatus) {
        guard remote.updatedAt > status.updatedAt, let data = try? JSONEncoder().encode(remote) else { return }
        status = remote
        cloud.set(data, forKey: Self.key)
    }

    func adoptSynced(_ remote: HubRequests) {
        guard remote != storedRequests, let data = try? JSONEncoder().encode(remote) else { return }
        cloud.set(data, forKey: Self.requestsKey)
        handleRequests()
    }

    func request(_ kind: HubRequests.Kind) {
        if DeviceRole.current.isHub {
            onRequest?(kind)
            return
        }
        var requests = storedRequests
        requests[kind] = Date()
        guard let data = try? JSONEncoder().encode(requests) else { return }
        cloud.set(data, forKey: Self.requestsKey)
        cloud.synchronize()
        SyncReport.changed(Self.syncRequestType, [Self.syncRequestID])
    }

    func handleRequests() {
        guard DeviceRole.current.isHub, let onRequest else { return }
        let handled = (UserDefaults.standard.data(forKey: Self.handledKey))
            .flatMap { try? JSONDecoder().decode(HubRequests.self, from: $0) } ?? HubRequests()
        let requests = storedRequests
        let pending = requests.pending(after: handled)
        guard !pending.isEmpty else { return }
        if let data = try? JSONEncoder().encode(requests) {
            UserDefaults.standard.set(data, forKey: Self.handledKey)
        }
        for kind in pending { onRequest(kind) }
    }

    private var storedRequests: HubRequests {
        cloud.data(forKey: Self.requestsKey).flatMap { try? JSONDecoder().decode(HubRequests.self, from: $0) }
            ?? HubRequests()
    }

    func update(_ change: (inout HubStatus) -> Void) {
        guard DeviceRole.current.isHub else { return }
        var next = status
        change(&next)
        guard next != status else { return }
        var heartbeat = next
        heartbeat.healthReadAt = status.healthReadAt
        let onlyHeartbeat = heartbeat == status
        next.updatedAt = Date()
        status = next
        guard let data = try? JSONEncoder().encode(next) else { return }
        cloud.set(data, forKey: Self.key)
        cloud.synchronize()
        if !onlyHeartbeat || next.updatedAt.timeIntervalSince(reportedAt ?? .distantPast) >= Self.heartbeatReport {
            reportedAt = next.updatedAt
            SyncReport.changed(Self.syncStatusType, [Self.syncStatusID])
        }
    }

    private var reportedAt: Date?
    private static let heartbeatReport: TimeInterval = 10 * 60

    @discardableResult
    private func read() -> Bool {
        guard let data = cloud.data(forKey: Self.key),
              let remote = try? JSONDecoder().decode(HubStatus.self, from: data),
              remote.updatedAt > status.updatedAt else { return false }
        status = remote
        return true
    }
}

extension HubStatus.TripLearning? {
    func caption(wanted: Bool, onHub: Bool) -> String? {
        guard wanted else { return nil }
        switch self {
        case .running?:
            return onHub ? nil : "Learning on your iPhone."
        case .needsAlwaysLocation?:
            return onHub
                ? "Needs \u{201C}Always\u{201D} location \u{2014} iOS Settings \u{203A} Banana \u{203A} Location."
                : "Needs \u{201C}Always\u{201D} location on your iPhone."
        case .off?, nil:
            return onHub ? nil : "Starts on your iPhone next time it\u{2019}s open."
        }
    }
}

struct PhoneStatusText {
    let status: HubStatus
    var now = Date()

    private func ago(_ date: Date?) -> String? {
        date.map { $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }
    }

    var healthLine: String {
        switch status.healthConnected {
        case true?: ["Connected", ago(status.healthReadAt).map { "read \($0)" }].compactMap { $0 }.joined(separator: " \u{00B7} ")
        case false?: "Not connected"
        case nil: "Not reported yet"
        }
    }

    var alarmsLine: String {
        switch status.alarmsAllowed {
        case true?:
            if let next = status.nextAlarm, next > now {
                return "Next \(next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
            }
            return "Allowed \u{00B7} none armed"
        case false?: return "Not allowed"
        case nil: return "Not reported yet"
        }
    }

    var notificationsLine: String {
        switch status.notificationsAllowed {
        case true?: "Allowed"
        case false?: "Off"
        case nil: "Not reported yet"
        }
    }

    var isWatchConnected: Bool {
        status.watchVersion != nil
    }

    var watchLine: String {
        guard let version = status.watchVersion else { return "Not reported yet" }
        let pending = status.watchEpisodesPending ?? 0
        return pending > 0 ? "\(version) \u{00B7} \(pending) to send" : "Banana \(version)"
    }

    func alarmLine(_ id: UUID) -> String {
        if status.armedAlarms?.contains(id) == true { return "Rings on your iPhone" }
        if status.alarmsAllowed == false { return "Alarms aren\u{2019}t allowed on your iPhone" }
        return "Armed next time Banana opens on your iPhone"
    }
}
