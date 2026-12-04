import Foundation

enum WhereaboutsAdapter {
    static let type = "plan.whereabouts"
    static let id = "whereabouts"

    @MainActor
    static func adapter(_ source: WhereaboutsSyncSource) -> BoundAdapter {
        BoundAdapter("whereabouts", [binding(source)])
    }

    @MainActor
    static func binding(_ source: WhereaboutsSyncSource) -> SyncBinding {
        weak var weakSource = source
        return .single(type, id: id, shape: .wrapped,
                       value: { weakSource?.syncWhereabouts },
                       apply: { (value: Whereabouts, _) in
                           weakSource?.adoptSyncedWhereabouts(value)
                           return .taken
                       },
                       seedClock: { weakSource?.syncWhereabouts?.updatedAt })
    }
}

@MainActor
protocol WhereaboutsSyncSource: AnyObject {
    var syncWhereabouts: Whereabouts? { get }
    func adoptSyncedWhereabouts(_ value: Whereabouts)
}
