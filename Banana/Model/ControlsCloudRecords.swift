import CryptoKit
import Foundation

enum ControlKind: String, CaseIterable, Sendable {
    case routine
    case alarm
    case wake
    case podcast
    case show
    case timelineOverride
    case timelineExtra
    case listen
    case listenRoute
    case skipPlan
    case adSlots
    case skipCorrection
    case narratorReading
    case narratorGender
    case narratorOverride
    case workoutPlan
    case workoutCompletion
    case foodCorrection
    case mealInbox
    case mealPhoto
    case mealPhotoFound
    case myFood
    var channel: ControlChannel {
        switch self {
        case .mealInbox, .mealPhoto, .mealPhotoFound: .meals
        default: .controls
        }
    }

    var adoptsPhoneSet: Bool {
        switch self {
        case .routine, .alarm, .wake: true
        default: false
        }
    }

    func recordName(_ id: String) -> String { "\(rawValue)-\(Self.safeID(id))" }

    static func safeID(_ id: String) -> String {
        let allowed = CharacterSet(charactersIn: "._:-").union(.alphanumerics)
        let plain = !id.isEmpty && id.count <= 180 && id.unicodeScalars.allSatisfy {
            $0.isASCII && allowed.contains($0)
        }
        guard !plain else { return id }
        return "~" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func parse(_ recordName: String) -> (kind: ControlKind, id: String)? {
        let match = allCases
            .filter { recordName.hasPrefix($0.rawValue + "-") }
            .max { $0.rawValue.count < $1.rawValue.count }
        guard let kind = match else { return nil }
        return (kind, String(recordName.dropFirst(kind.rawValue.count + 1)))
    }
}

enum ControlDrain {
    static func result(dirty: Set<String>, tombstones: Set<String>, keys: [String: String]) -> DrainResult {
        var result = DrainResult()
        for name in dirty {
            guard let parsed = ControlKind.parse(name), let type = LegacyInventory.controlKinds[parsed.kind.rawValue] else { continue }
            let id = keys[name] ?? parsed.id
            if tombstones.contains(name) {
                guard parsed.kind != .listenRoute else { continue }
                result.note(\.pendingDeletes, type: type, id: id)
            } else {
                result.note(\.dirty, type: type, id: id)
            }
        }
        return result
    }
}

enum ControlChannel: String, CaseIterable, Sendable {
    case controls, meals

    var zoneName: String {
        switch self {
        case .controls: "Controls"
        case .meals: "Meals"
        }
    }

    var kinds: [ControlKind] { ControlKind.allCases.filter { $0.channel == self } }
}

struct ControlEnvelope: Codable, Equatable, Sendable {
    var editedAt: Date
    var deleted: Bool
    var item: Data?
    var key: String?
    var packed: Bool?

    static let unedited = Date(timeIntervalSince1970: 0)
    static let packAbove = 16 * 1024
    static let largestPayload = 900 * 1024

    static func edit(_ item: Data, at: Date, key: String? = nil) -> ControlEnvelope {
        guard item.count > packAbove, let packed = try? (item as NSData).compressed(using: .lzfse) as Data,
              packed.count < item.count else {
            return ControlEnvelope(editedAt: at, deleted: false, item: item, key: key)
        }
        return ControlEnvelope(editedAt: at, deleted: false, item: packed, key: key, packed: true)
    }

    static func tombstone(at: Date, key: String? = nil) -> ControlEnvelope {
        ControlEnvelope(editedAt: at, deleted: true, item: nil, key: key)
    }

    var unpackedItem: Data? {
        guard let item else { return nil }
        guard packed == true else { return item }
        return try? (item as NSData).decompressed(using: .lzfse) as Data
    }
}

enum ControlMerge {
    static func remoteWins(remote: Date, local: Date?) -> Bool {
        guard let local else { return true }
        return remote > local
    }

    static func localOnly(local: Set<String>, server: Set<String>) -> Set<String> {
        guard !server.isEmpty else { return [] }
        return local.subtracting(server)
    }
}

@MainActor
protocol CloudControlSource: AnyObject {
    func cloudItems(_ kind: ControlKind) -> [String: Data]
    func cloudItemIDs(_ kind: ControlKind) -> [String]
    func cloudItem(_ kind: ControlKind, id: String) -> Data?
    @discardableResult
    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool
}

extension CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] { [:] }
    func cloudItemIDs(_ kind: ControlKind) -> [String] { Array(cloudItems(kind).keys) }
    func cloudItem(_ kind: ControlKind, id: String) -> Data? { cloudItems(kind)[id] }
}

@MainActor
enum ControlChangeReporter {
    static var changed: (ControlKind, String) -> Void = { _, _ in }
    static var deleted: (ControlKind, String) -> Void = { _, _ in }
    static var offered: (ControlKind, String) -> Void = { _, _ in }

    private(set) static var applyingFromSpace = 0
    static var isApplyingFromSpace: Bool { applyingFromSpace > 0 }

    static func fromSpace<T>(_ body: () throws -> T) rethrows -> T {
        applyingFromSpace += 1
        defer { applyingFromSpace -= 1 }
        return try body()
    }
}

