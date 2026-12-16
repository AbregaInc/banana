import Foundation
import CoreGraphics

enum TaskTicks {
    struct Tick: Equatable {
        var completed: Bool
        var onlyOccurrence: String?
        var at: Date?
    }

    static func covers(_ tick: Tick, itemID: String) -> Bool {
        tick.onlyOccurrence == nil || tick.onlyOccurrence == itemID
    }

    static func applied<Item>(to items: [Item], ticks: [String: Tick],
                              reminderID: (Item) -> String?, id: (Item) -> String,
                              completed: (Item) -> Bool,
                              setting: (Item, Bool, Date?) -> Item) -> [Item] {
        guard !ticks.isEmpty else { return items }
        var result: [Item] = []
        var unchangedStart = items.startIndex
        for index in items.indices {
            let item = items[index]
            guard let reminder = reminderID(item), let tick = ticks[reminder],
                  covers(tick, itemID: id(item)), completed(item) != tick.completed else { continue }
            if result.isEmpty { result.reserveCapacity(items.count) }
            if unchangedStart < index { result.append(contentsOf: items[unchangedStart..<index]) }
            result.append(setting(item, tick.completed, tick.at))
            unchangedStart = index + 1
        }
        guard !result.isEmpty else { return items }
        result.append(contentsOf: items[unchangedStart...])
        return result
    }

    static func disagreements<Item>(in read: [Item], ticks: [String: Tick],
                                    reminderID: (Item) -> String?, id: (Item) -> String,
                                    completed: (Item) -> Bool) -> [String: Item] {
        guard !ticks.isEmpty else { return [:] }
        var result: [String: Item] = [:]
        for item in read {
            guard let reminder = reminderID(item), let tick = ticks[reminder],
                  covers(tick, itemID: id(item)), completed(item) != tick.completed else { continue }
            result[id(item)] = item
        }
        return result
    }

    static func retiring(_ ticks: [String: Tick], waiting: Set<String>) -> (retire: [String: Tick], keep: [String: Tick]) {
        (ticks.filter { !waiting.contains($0.key) }, ticks.filter { waiting.contains($0.key) })
    }

    static func blockHasTickTarget(width: CGFloat) -> Bool { width >= tickTargetWidth + 50 }
    static let tickTargetWidth: CGFloat = 30

    static func missedMessage(title: String) -> String {
        "Missed \u{201C}\(shortened(title))\u{201D}"
    }

    static func message(title: String, completed: Bool) -> String {
        let shown = shortened(title)
        return completed ? "Completed \u{201C}\(shown)\u{201D}" : "\u{201C}\(shown)\u{201D} is not done"
    }

    static let notSaved = "Apple Reminders didn\u{2019}t take the change."

    static func completedDialog(title: String, failure: String?) -> String {
        failure.map { failureMessage(title: title, reason: $0) } ?? "Done \u{2014} \u{201C}\(title)\u{201D}."
    }

    static func failureMessage(title: String, reason: String) -> String {
        "Couldn\u{2019}t update \u{201C}\(shortened(title))\u{201D}: \(reason)"
    }

    private static func shortened(_ title: String) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.count > 40 ? String(name.prefix(39)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : name
    }
}
