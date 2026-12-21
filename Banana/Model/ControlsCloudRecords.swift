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

