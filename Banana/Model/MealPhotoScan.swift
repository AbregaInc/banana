#if BANANA_MODULE_FOOD
import CryptoKit
import Foundation

struct MealPhotoScanPrefs: Equatable, Sendable {
    var enabled = false
    var since: Date?
    var ask = true

    static let lookBack: TimeInterval = 14 * 86_400

    static func defaultSince(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: now.addingTimeInterval(-lookBack))
    }

    func effectiveSince(now: Date = Date(), calendar: Calendar = .current) -> Date {
        since ?? Self.defaultSince(now: now, calendar: calendar)
    }
}

enum MealPhotoClassifier {
    static let version = 2
    static let foodThreshold: Float = 0.3

    static func needsSecondLook(_ labels: [(String, Float)]) -> Bool {
        !isMeal(labels: labels)
            && labels.contains { $0.0 == "food" && $0.1 >= 0.10 }
            && labels.contains { $0.0 == "plate" && $0.1 >= 0.70 }
    }

    static func acceptsSecondLook(_ labels: [(String, Float)]) -> Bool {
        labels.contains { foodLabels.contains($0.0) && $0.1 >= 0.80 }
    }
    static let drinkThreshold: Float = 0.25

    static let foodLabels: Set<String> = [
        "food", "dessert", "baked_goods", "frozen_dessert", "fruit", "vegetable", "meat", "seafood",
        "shellfish_prepared",
        "antipasti", "bacon", "beef", "biryani", "bruschetta", "burrito", "caprese", "casserole",
        "cereal", "cheese", "coleslaw", "curry", "dumpling", "edamame", "egg", "falafel", "fondue",
        "fried_chicken", "fried_egg", "fries", "grilled_chicken", "guacamole", "gyoza", "ham",
        "hamburger", "hotdog", "hummus", "kebab", "meatball", "nachos", "oatmeal", "omelet", "paella",
        "pasta", "pepperoni", "pierogi", "pizza", "popcorn", "quesadilla", "quinoa", "ramen", "rice",
        "risotto", "roe", "salad", "salami", "samosa", "sandwich", "satay", "sauerkraut", "sausage",
        "scrambled_eggs", "shawarma", "soup", "souvlaki", "spaghetti", "spareribs", "springroll",
        "steak", "stir_fry", "sushi", "tabbouleh", "taco", "tapas", "tempura", "teriyaki", "wonton",
        "yogurt",
        "baklava", "birthday_cake", "brownie", "cake", "cake_regular", "candy", "cheesecake",
        "chocolate", "chocolate_chip", "cookie", "crepe", "cupcake", "donut", "flan", "fruitcake",
        "gingerbread", "ice_cream", "jello", "jelly", "pie", "popsicle", "pudding", "souffle",
        "strudel", "tiramisu", "waffle", "wedding_cake",
        "bagel", "biscotti", "biscuit", "bread", "croissant", "matzo", "muffin", "naan", "pancake",
        "pastry", "pita", "pretzel", "scone", "tortilla", "white_bread",
        "apple", "apricot", "avocado", "banana", "berry", "blackberry", "blueberry", "cantaloupe",
        "cherry", "coconut", "fig", "grape", "grapefruit", "guava", "honeydew", "kiwi", "lychee",
        "mandarine", "mango", "melon", "nectarine", "oranges", "papaya", "peach", "pear",
        "pineapple", "plum", "pomegranate", "raspberry", "strawberry", "watermelon",
        "artichoke", "asparagus", "broccoli", "carrot", "cauliflower", "corn", "cucumber",
        "eggplant", "green_beans", "lettuce", "potato", "spinach", "tomato", "zucchini",
    ]

    static let drinkLabels: Set<String> = [
        "coffee", "tea_drink", "juice", "smoothie", "milkshake", "bubble_tea", "soda",
        "beer", "wine", "red_wine", "white_wine", "sparkling_wine", "cocktail", "martini",
        "margarita", "mojito", "sangria", "liquor", "tequila",
    ]

    static func isMeal(labels: [(String, Float)]) -> Bool {
        labels.contains { label, confidence in
            (foodLabels.contains(label) && confidence >= foodThreshold)
                || (drinkLabels.contains(label) && confidence >= drinkThreshold)
        }
    }
}

struct MealPhotoAsset: Equatable, Sendable {
    var id: String
    var createdAt: Date?
    var isScreenshot: Bool
}

enum MealPhotoScanSelection {
    static let overlap: TimeInterval = 86_400

    struct Plan: Equatable, Sendable {
        var ids: [String]
        var remaining: Int
    }

    static func select(_ assets: [MealPhotoAsset], skipping: Set<String>, from start: Date, cap: Int) -> Plan {
        let candidates = assets
            .filter { asset in
                guard let created = asset.createdAt, created >= start else { return false }
                return !asset.isScreenshot && !skipping.contains(asset.id)
            }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        let ids = candidates.prefix(max(cap, 0)).map(\.id)
        return Plan(ids: ids, remaining: candidates.count - ids.count)
    }
}

struct MealPhotoScanState: Codable, Equatable, Sendable {
    var lastPass: Date?
    var coveredFrom: Date?
    var lastCheck: Date?
    var seen: [String: Date] = [:]
    var found: [String: Date] = [:]
    var mealsFound = 0
    var countingFrom: Date?
    var remaining = 0
    var classifierVersion: Int?
    var recoveryFrom: Date?

    mutating func prepareClassifier(since: Date, now: Date) {
        guard classifierVersion != MealPhotoClassifier.version else { return }
        let from = max(since, now.addingTimeInterval(-7 * 86_400))
        seen = seen.filter { $0.value < from || found[$0.key] != nil }
        recoveryFrom = from
        classifierVersion = MealPhotoClassifier.version
    }

    func windowStart(since: Date) -> Date {
        let normal: Date
        if let lastPass, let coveredFrom, coveredFrom <= since {
            normal = max(since, lastPass.addingTimeInterval(-MealPhotoScanSelection.overlap))
        } else { normal = since }
        return max(since, min(normal, recoveryFrom ?? normal))
    }

    var skipping: Set<String> { Set(seen.keys).union(found.keys) }

    func meals(countingFrom since: Date) -> Int { countingFrom == since ? mealsFound : 0 }

    struct Pass: Equatable, Sendable {
        var startedAt: Date
        var classified: [String: Date] = [:]
        var food: [String: Date] = [:]
        var newMeals = 0
        var remaining = 0
        var complete: Bool
    }

    mutating func record(_ pass: Pass, since: Date) {
        if countingFrom != since {
            countingFrom = since
            mealsFound = 0
        }
        seen.merge(pass.classified) { $1 }
        found.merge(pass.food) { $1 }
        mealsFound += pass.newMeals
        lastCheck = pass.startedAt
        remaining = pass.remaining
        if pass.complete {
            lastPass = pass.startedAt
            coveredFrom = since
            recoveryFrom = nil
        }
        seen = Self.pruned(seen, before: windowStart(since: since))
        found = Self.pruned(found, before: since)
    }

    static func pruned(_ ids: [String: Date], before cutoff: Date) -> [String: Date] {
        ids.filter { $0.value >= cutoff }
    }
}

enum MealPhotoScanMerge {
    enum Decision: Equatable, Sendable {
        case join(UUID, [MealPhotoRef])
        case new([MealPhotoRef])
    }

    static func plan(groups: [[MealPhotoRef]], existing: [MealInboxItem],
                     gap: TimeInterval = MealPhotoGrouping.gap) -> [Decision] {
        var spans: [(id: UUID, first: Date, last: Date)] = existing
            .filter { $0.state == .awaitingNote && $0.origin == .scanned }
            .map { item in
                let times = item.photos.compactMap(\.takenAt)
                return (item.id, times.min() ?? item.eatenAt, times.max() ?? item.eatenAt)
            }
        var decisions: [Decision] = []
        for group in groups where !group.isEmpty {
            let times = group.compactMap(\.takenAt)
            guard let first = times.min(), let last = times.max() else {
                decisions.append(.new(group))
                continue
            }
            let nearest = spans.indices
                .map { index in (index, distance(first, last, spans[index].first, spans[index].last)) }
                .filter { $0.1 <= gap }
                .min { $0.1 < $1.1 }
            if let (index, _) = nearest {
                spans[index].first = min(spans[index].first, first)
                spans[index].last = max(spans[index].last, last)
                decisions.append(.join(spans[index].id, group))
            } else {
                decisions.append(.new(group))
            }
        }
        return decisions
    }

    private static func distance(_ aFirst: Date, _ aLast: Date, _ bFirst: Date, _ bLast: Date) -> TimeInterval {
        if aLast < bFirst { return bFirst.timeIntervalSince(aLast) }
        if bLast < aFirst { return aFirst.timeIntervalSince(bLast) }
        return 0
    }
}

enum MealPhotoAccess: String, Codable, Sendable {
    case full, limited, denied, notAsked

    init(from decoder: Decoder) throws {
        self = MealPhotoAccess(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .notAsked
    }
}

struct MealPhotoScanReport: Codable, Equatable, Sendable {
    var access: MealPhotoAccess?
    var checkedAt: Date?
    var found: Int?
    var remaining: Int?
    var device: String?
    var completedAt: Date?
    var recentOnly: Bool?
    var onPower: Bool?
}

enum MealPhotoIdentity {
    static func key(cloudIdentifier: String) -> String {
        hex(SHA256.hash(data: Data(cloudIdentifier.utf8))).prefix(32).lowercased()
    }

    static func photoID(key: String) -> UUID { uuid("photo:" + key) }

    static func mealID(photos: [MealPhotoRef]) -> UUID? {
        let first = photos.min { ($0.takenAt ?? .distantFuture, $0.cloudKey ?? "") < ($1.takenAt ?? .distantFuture, $1.cloudKey ?? "") }
        return first?.cloudKey.map { uuid("meal:" + $0) }
    }

    private static func uuid(_ text: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum MealPhotoScanPace {
    enum Power: Equatable, Sendable { case mains, battery, lowPower, hot }

    static func timerLooks(_ power: Power) -> Bool { power == .mains }

    static func afterChange(_ power: Power) -> TimeInterval? {
        switch power {
        case .mains: 20
        case .battery: 120
        case .lowPower, .hot: nil
        }
    }
}

enum MealPhotoScanShare {
    static let heartbeat: TimeInterval = 45 * 60
    static let recent: TimeInterval = 36 * 3_600

    static func macKeepingUp(_ reports: [String: MealPhotoScanReport], except installID: String,
                             now: Date = Date()) -> Bool {
        reports.contains { id, report in
            id != installID && report.device == "Mac" && report.access == .full && report.onPower != false
                && report.checkedAt.map { now.timeIntervalSince($0) <= heartbeat } == true
        }
    }

    static func windowStart(own: Date, onBattery: Bool, macKeepingUp: Bool, now: Date = Date()) -> Date {
        guard onBattery, macKeepingUp else { return own }
        return max(own, now.addingTimeInterval(-recent))
    }
}

enum MealPhotoScanStatusText {
    static func line(enabled: Bool, report: MealPhotoScanReport?, isMac: Bool, checking: Bool = false,
                     now: Date = Date()) -> String? {
        guard enabled else { return nil }
        switch report?.access {
        case .denied?, .limited?:
            return isMac ? "Allow Banana in System Settings \u{203A} Privacy & Security \u{203A} Photos"
                         : "Allow full Photos access in Settings"
        case .notAsked?, nil:
            return "Waiting for access to your photos"
        case .full?:
            if checking { return "Checking your photos\u{2026}" }
            guard let checked = report?.checkedAt else { return "Not checked yet" }
            var parts = ["Checked \(ago(checked, now: now))"] + counts(report)
            if report?.recentOnly == true { parts.append("recent photos only \u{2014} your Mac does the rest") }
            return parts.joined(separator: " \u{00B7} ")
        }
    }

    static func others(_ reports: [String: MealPhotoScanReport], except installID: String,
                       now: Date = Date()) -> String? {
        let looking = reports
            .filter { $0.key != installID && $0.value.access == .full && $0.value.checkedAt != nil }
            .map(\.value)
            .filter { now.timeIntervalSince($0.checkedAt!) < 7 * 86_400 }
            .sorted { $0.checkedAt! > $1.checkedAt! }
        guard !looking.isEmpty else { return nil }
        return "Also looking: " + looking
            .map { "\($0.device ?? "another device"), \(ago($0.checkedAt!, now: now))" }
            .joined(separator: " \u{00B7} ")
    }

    private static func counts(_ report: MealPhotoScanReport?) -> [String] {
        let found = report?.found ?? 0
        var parts = [found == 0 ? "no meals yet" : found == 1 ? "1 meal found" : "\(found) meals found"]
        if let remaining = report?.remaining, remaining > 0 {
            parts.append("\(remaining) more photo\(remaining == 1 ? "" : "s") to check")
        }
        return parts
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) h ago" }
        let days = Int(seconds / 86_400)
        return days == 1 ? "yesterday" : "\(days) days ago"
    }
}

enum MealPhotoNotificationText {
    static func title(eatenAt: Date, now: Date = Date(), calendar: Calendar = .current,
                      locale: Locale = .current) -> String {
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = calendar.timeZone
        time.timeStyle = .short
        time.dateStyle = .none
        let clock = time.string(from: eatenAt)

        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: eatenAt),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        let day: String
        switch days {
        case ...0: day = ""
        case 1: day = "yesterday "
        case 2...6: day = "on \(formatted(eatenAt, template: "EEEE", calendar: calendar, locale: locale)) "
        default: day = "on \(formatted(eatenAt, template: "dMMM", calendar: calendar, locale: locale)) "
        }
        return "What did you eat \(day)at \(clock)?"
    }

    static func body(photoCount: Int) -> String {
        photoCount == 1 ? "1 photo" : "\(photoCount) photos"
    }

    private static func formatted(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}

enum MealPhotoNotificationPolicy {
    static let freshness: TimeInterval = 2 * 86_400
    static let perPass = 4

    static let rememberAsked: TimeInterval = 3 * 86_400

    static func toAsk(_ items: [MealInboxItem], asked: Set<UUID>, now: Date = Date()) -> [MealInboxItem] {
        worthAsking(items.filter { !asked.contains($0.id) }, now: now)
    }

    static func worthAsking(_ items: [MealInboxItem], now: Date = Date()) -> [MealInboxItem] {
        Array(items
            .filter { $0.state == .awaitingNote && now.timeIntervalSince($0.eatenAt) <= freshness }
            .sorted { $0.eatenAt > $1.eatenAt }
            .prefix(perPass))
    }
}
#endif
