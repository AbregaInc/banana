import Foundation

struct AccountRecord: Equatable, Sendable {
    var id: String
    var fields: [String: JSONValue]
    var isDeleted: Bool
}

enum FirstJoinMerge {
    static func settings(account: [String: JSONValue], device: [String: JSONValue],
                         untouched: [String: JSONValue]) -> [String: JSONValue] {
        var merged = account
        for (field, value) in device where value != untouched[field] {
            merged[field] = combine(account[field], value, untouched: untouched[field])
        }
        return merged
    }

    private static func combine(_ account: JSONValue?, _ device: JSONValue, untouched: JSONValue?) -> JSONValue {
        switch (account, device) {
        case (.object(let theirs)?, .object(let ours)):
            return .object(settings(account: theirs, device: ours, untouched: untouched?.objectValue ?? [:]))
        case (.array(let theirs)?, .array(let ours)):
            let replaced = Set(ours.compactMap(identity))
            let kept = theirs.filter { item in !ours.contains(item) && identity(item).map { !replaced.contains($0) } ?? true }
            return .array(kept + ours)
        default:
            return device
        }
    }

    private static func identity(_ item: JSONValue) -> JSONValue? { item.objectValue?["id"] }
}

extension SmartScheduleSettings {
    func joining(_ account: SmartScheduleSettings) -> SmartScheduleSettings? {
        guard let theirs = try? CanonicalJSON.fields(of: account), let ours = try? CanonicalJSON.fields(of: self),
              let untouched = try? CanonicalJSON.fields(of: SmartScheduleSettings()) else { return nil }
        return try? CanonicalJSON.decode(SmartScheduleSettings.self,
                                         from: FirstJoinMerge.settings(account: theirs, device: ours, untouched: untouched))
    }
}
