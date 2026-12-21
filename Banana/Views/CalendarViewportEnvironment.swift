import Foundation
import SwiftUI

private struct CalendarNativeCellKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SectionInFrontKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var sectionInFront: Bool {
        get { self[SectionInFrontKey.self] }
        set { self[SectionInFrontKey.self] = newValue }
    }
    var calendarNativeCell: Bool {
        get { self[CalendarNativeCellKey.self] }
        set { self[CalendarNativeCellKey.self] = newValue }
    }
}

enum CalendarViewportAttributes {
    static func visible<Item, Attribute>(_ attributes: [Attribute], items: [Item], rect: CGRect,
                                        active: Int?, frame: (Item) -> CGRect) -> [Attribute] {
        var hits: [Attribute] = []
        for index in items.indices where index == active || frame(items[index]).intersects(rect) {
            hits.append(attributes[index])
        }
        return hits
    }

    static func update<Item, Attribute>(_ attributes: inout [Attribute], from previous: [Item],
                                       to next: [Item], sameGeometry: (Item, Item) -> Bool,
                                       make: (Int, Item) -> Attribute) -> Bool {
        let common = min(previous.count, next.count)
        var changed = previous.count != next.count
        for index in 0..<common where !sameGeometry(previous[index], next[index]) {
            attributes[index] = make(index, next[index])
            changed = true
        }
        if next.count > common {
            attributes.reserveCapacity(next.count)
            for index in common..<next.count { attributes.append(make(index, next[index])) }
        } else if next.count < previous.count {
            attributes.removeLast(previous.count - next.count)
            if next.isEmpty { attributes = [] }
        }
        return changed
    }
}

struct CalendarViewportMembershipEdits: Equatable {
    struct Move: Equatable {
        let from: IndexPath
        let to: IndexPath
    }

    var removed: [IndexPath]
    var inserted: [IndexPath]
    var moved: [Move] = []

    static func diff(from oldIDs: [String], to newIDs: [String]) -> CalendarViewportMembershipEdits? {
        let oldSet = Set(oldIDs), newSet = Set(newIDs)
        guard oldSet.count == oldIDs.count, newSet.count == newIDs.count, !oldSet.isDisjoint(with: newSet)
        else { return nil }
        let removed = oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) }.map { IndexPath(indexes: [0, $0]) }
        let inserted = newIDs.indices.filter { !oldSet.contains(newIDs[$0]) }.map { IndexPath(indexes: [0, $0]) }
        var edits = CalendarViewportMembershipEdits(removed: removed, inserted: inserted)
        if !oldIDs.lazy.filter(newSet.contains).elementsEqual(newIDs.lazy.filter(oldSet.contains)) {
            let destination = Dictionary(uniqueKeysWithValues: zip(newIDs, newIDs.indices))
            for (source, id) in oldIDs.enumerated() {
                guard let target = destination[id], target != source else { continue }
                edits.moved.append(Move(from: IndexPath(indexes: [0, source]), to: IndexPath(indexes: [0, target])))
            }
        }
        return edits
    }
}
