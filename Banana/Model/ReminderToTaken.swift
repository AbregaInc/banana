#if BANANA_MODULE_FOOD
import Foundation

enum ReminderToTaken {
    static let historyDays = 60
    static let defaultHour = 20

    struct Offer: Hashable, Identifiable, Sendable {
        var reminderID: String
        var externalID: String?
        var title: String
        var due: Date?
        var hasTime: Bool
        var anchor: TimingAnchor?

        var id: String { AnchorSuggestions.key(.reminder(externalID: externalID, title: title)) }
        var name: String { ReminderToTaken.name(title) }
        var sentence: String { ReminderToTaken.sentence(name: name, anchor: anchor) }
    }

    static func isCandidate(title: String, recurrence: CalendarItemRecurrence, completed: Bool) -> Bool {
        (recurrence == .daily || recurrence == .weekly) && !completed && readsAsTaken(title)
    }

    static let takenWords: Set<String> = [
        "creatine", "vitamin", "vitamins", "multivitamin", "multivitamins", "mineral", "minerals",
        "magnesium", "zinc", "iron", "calcium", "potassium", "selenium", "iodine", "b12", "b6", "folate",
        "biotin", "omega", "probiotic", "probiotics", "prebiotic", "prebiotics", "protein",
        "electrolyte", "electrolytes", "melatonin", "collagen", "ashwagandha", "turmeric", "glucosamine",
        "pill", "pills", "tablet", "tablets", "capsule", "capsules", "meds", "medication", "medications",
        "medicine", "prescription", "supplement", "supplements", "inhaler",
    ]
    static let takenPhrases = ["fish oil", "cod liver oil", "krill oil", "omega 3", "folic acid", "vitamin d"]
    static let notTakenWords: Set<String> = [
        "buy", "order", "reorder", "refill", "restock", "shop", "shopping", "call", "book", "research",
        "pick", "collect", "shirt", "shirts", "clothes", "laundry", "sheets", "pump",
    ]

    static func readsAsTaken(_ title: String, vocabulary: TakenVocabulary.Lists = TakenVocabulary.bundled) -> Bool {
        let words = self.words(title)
        guard !words.isEmpty, words.allSatisfy({ !notTakenWords.contains($0) }) else { return false }
        if words.contains(where: takenWords.contains) { return true }
        let text = " " + words.joined(separator: " ") + " "
        if takenPhrases.contains(where: { text.contains(" \($0) ") }) { return true }
        if !SupplementInteractions.substances(in: title).subtracting([.caffeine]).isEmpty { return true }
        return TakenVocabulary.kind(of: title, in: vocabulary) != nil
    }

    static func kind(_ title: String, vocabulary: TakenVocabulary.Lists = TakenVocabulary.bundled) -> SupplementSchedule.Kind {
        let words = Set(self.words(title))
        let says = ["meds", "medication", "medications", "medicine", "prescription"].contains(where: words.contains)
        let drug = SupplementInteractions.substances(in: title).contains(where: \.isMedication)
            || TakenVocabulary.kind(of: title, in: vocabulary) == .medication
        return says || drug ? .medication : .supplement
    }

    static func name(_ title: String) -> String {
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["take my ", "take "] where name.lowercased().hasPrefix(prefix) && name.count > prefix.count {
            name = String(name.dropFirst(prefix.count))
            break
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func mentionsNotTaken(_ title: String) -> Bool {
        words(title).contains(where: notTakenWords.contains)
    }

    private static func words(_ title: String) -> [String] {
        title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]", with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init)
    }

    static func schedule(for offer: Offer, id: UUID = UUID(), calendar: Calendar = .current) -> SupplementSchedule {
        var hour = defaultHour, minute = 0
        if offer.hasTime, let due = offer.due {
            hour = calendar.component(.hour, from: due)
            minute = calendar.component(.minute, from: due)
        }
        return SupplementSchedule(id: id, name: offer.name, kind: kind(offer.title), hour: hour, minute: minute,
                                  anchor: offer.anchor)
    }

    static func logs(for supplementID: UUID, completions: [Date], now: Date = Date(),
                     calendar: Calendar = .current) -> [SupplementLog] {
        let since = calendar.date(byAdding: .day, value: -historyDays, to: calendar.startOfDay(for: now)) ?? now
        var first: [String: Date] = [:]
        for date in completions where date >= since && date <= now {
            let day = WellnessCloudRecord.dayKey(date, calendar: calendar)
            if first[day].map({ date < $0 }) ?? true { first[day] = date }
        }
        return first.map { SupplementLog(supplementID: supplementID, date: $0.value, status: .taken, day: $0.key) }
            .sorted { $0.date > $1.date }
    }

    static func sentence(name: String, anchor: TimingAnchor?) -> String {
        let due = anchor.map { "due " + lowercasedFirst(AnchoredTiming.label($0)) } ?? "can be due after your workout"
        return "\(name) is a reminder. Move it to Taken? It\u{2019}ll be logged taken or skipped, checked for clashes, and \(due)."
    }

    static func lowercasedFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }
}
#endif
