#if BANANA_MODULE_FOOD
import Foundation

struct MealInboxItem: Codable, Hashable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case awaitingNote
        case ready
        case proposed
        case failed
    }

    enum Origin: String, Codable, Sendable {
        case picked
        case scanned
        case typed
    }

    var id = UUID()
    var eatenAt: Date
    var photos: [MealPhotoRef] = []
    var note = ""
    var state: State
    var origin: Origin
    var proposal: MealProposal?
    var failure: String?
    var createdAt = Date()
    var readiedBy: String?
    var readiedAt: Date?
    var notTheSame = false

    init(id: UUID = UUID(), eatenAt: Date, photos: [MealPhotoRef] = [], note: String = "", state: State,
         origin: Origin, proposal: MealProposal? = nil, failure: String? = nil, createdAt: Date = Date(),
         readiedBy: String? = nil, readiedAt: Date? = nil, notTheSame: Bool = false) {
        self.id = id
        self.eatenAt = eatenAt
        self.photos = photos
        self.note = note
        self.state = state
        self.origin = origin
        self.proposal = proposal
        self.failure = failure
        self.createdAt = createdAt
        self.readiedBy = readiedBy
        self.readiedAt = readiedAt
        self.notTheSame = notTheSame
    }

    private enum CodingKeys: String, CodingKey {
        case id, eatenAt, photos, note, state, origin, proposal, failure, createdAt, readiedBy, readiedAt, notTheSame
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        eatenAt = try c.decode(Date.self, forKey: .eatenAt)
        photos = (try? c.decodeIfPresent([MealPhotoRef].self, forKey: .photos)) ?? []
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .awaitingNote
        origin = (try? c.decodeIfPresent(Origin.self, forKey: .origin)) ?? .picked
        proposal = try? c.decodeIfPresent(MealProposal.self, forKey: .proposal)
        failure = try? c.decodeIfPresent(String.self, forKey: .failure)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? eatenAt
        readiedBy = try? c.decodeIfPresent(String.self, forKey: .readiedBy)
        readiedAt = try? c.decodeIfPresent(Date.self, forKey: .readiedAt)
        notTheSame = (try? c.decodeIfPresent(Bool.self, forKey: .notTheSame)) ?? false
    }

    var hasPhotos: Bool { !photos.isEmpty }
    var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    func withNote(_ note: String) -> MealInboxItem? {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note != trimmedNote, !note.isEmpty || hasPhotos else { return nil }
        var changed = self
        changed.note = note
        changed.state = .ready
        changed.failure = nil
        changed.proposal = nil
        return changed
    }
}

struct MealPhotoRef: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var takenAt: Date?
    var assetID: String?
    var cloudKey: String?
    var depth: PhotoDepth?
}

struct MealProposal: Codable, Hashable, Sendable {
    var name: String
    var items: [MealItem]
    var warnings: [String] = []
    var madeAt = Date()
    var estimator: Int?
    var estimate: MealEstimate?
    var repeatOf: UUID?

    var totals: NutritionMacros { items.reduce(.init()) { $0 + $1.macros.sanitized } }
}

enum MealPhotoGrouping {
    static let gap: TimeInterval = 45 * 60

    static func group<T>(_ photos: [T], takenAt: (T) -> Date?, gap: TimeInterval = gap) -> [[T]] {
        let dated = photos.compactMap { photo in takenAt(photo).map { (photo, $0) } }.sorted { $0.1 < $1.1 }
        var groups: [[T]] = []
        var last: Date?
        for (photo, date) in dated {
            if let last, date.timeIntervalSince(last) <= gap, !groups.isEmpty {
                groups[groups.count - 1].append(photo)
            } else {
                groups.append([photo])
            }
            last = date
        }
        for photo in photos where takenAt(photo) == nil { groups.append([photo]) }
        return groups
    }
}

enum MealLogTime {
    static func date(on day: Date, part: MealTextPart?, now: Date = Date(),
                     calendar: Calendar = .current) -> Date {
        let isToday = calendar.isDate(day, inSameDayAs: now)
        guard let part else {
            return isToday ? now : calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        }
        let at = calendar.date(bySettingHour: part.clock.hour, minute: part.clock.minute, second: 0, of: day) ?? day
        return isToday ? min(at, now) : at
    }
}

enum MealTextSplitter {
    struct Piece: Equatable, Sendable {
        var part: MealTextPart?
        var text: String
    }

    static func split(_ text: String) -> [Piece] {
        let clauses = text
            .components(separatedBy: CharacterSet(charactersIn: "\n;."))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var pieces: [Piece] = []
        var open: Int?
        var pending: [String] = []

        func flushPending() {
            guard !pending.isEmpty else { return }
            if let open { pieces[open].text = join(pieces[open].text, pending) }
            else { pieces.append(Piece(part: nil, text: join("", pending))) }
            pending = []
        }

        for clause in clauses {
            let subs = mentions(in: clause).count > 1 ? subClauses(clause) : [clause]
            for sub in subs {
                guard let found = mentions(in: sub).first else {
                    if let open { pieces[open].text = join(pieces[open].text, [sub]) }
                    else { pending.append(sub) }
                    continue
                }
                let rest = strip(found, from: sub)
                if found.leading {
                    flushPending()
                    pieces.append(Piece(part: found.part, text: rest))
                    open = pieces.count - 1
                } else {
                    let text = join("", pending + (rest.isEmpty ? [] : [rest]))
                    pending = []
                    pieces.append(Piece(part: found.part, text: text))
                    open = nil
                }
            }
            if open == nil { flushPending() }
        }
        flushPending()
        return pieces
            .map { Piece(part: $0.part, text: tidy($0.text)) }
            .filter { !$0.text.isEmpty }
    }

    private struct Mention {
        var part: MealTextPart
        var range: Range<String.Index>
        var leading: Bool
    }

    private static func mentions(in text: String) -> [Mention] {
        let lower = text.lowercased()
        var found: [Mention] = []
        for part in MealTextPart.allCases {
            for word in part.words {
                var search = lower.startIndex..<lower.endIndex
                while let range = lower.range(of: word, range: search) {
                    search = range.upperBound..<lower.endIndex
                    guard isWordBoundary(lower, range) else { continue }
                    guard !found.contains(where: { $0.range.overlaps(range) }) else { continue }
                    let before = lower[lower.startIndex..<range.lowerBound]
                        .trimmingCharacters(in: .whitespaces).lowercased()
                    let leading = before.isEmpty || ["for", "at", "and for", "then for", "then"].contains(before)
                    found.append(Mention(part: part, range: range, leading: leading))
                }
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func isWordBoundary(_ text: String, _ range: Range<String.Index>) -> Bool {
        let beforeOK = range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter
        let afterOK = range.upperBound == text.endIndex || !text[range.upperBound].isLetter
        return beforeOK && afterOK
    }

    private static func subClauses(_ clause: String) -> [String] {
        clause
            .replacingOccurrences(of: " and then ", with: ",")
            .replacingOccurrences(of: " then ", with: ",")
            .replacingOccurrences(of: " and ", with: ",")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func strip(_ mention: Mention, from text: String) -> String {
        let lower = text.lowercased()
        var result = text
        let range = mention.range
        var start = range.lowerBound
        for prep in ["for ", "at ", "with ", "during ", "after ", "before "] {
            let head = lower[lower.startIndex..<range.lowerBound]
            if head.hasSuffix(prep) {
                start = lower.index(range.lowerBound, offsetBy: -prep.count)
                break
            }
        }
        result.removeSubrange(start..<range.upperBound)
        return result
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-–—,")))
            .replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: #"^(was|were|is|had)\s*:?\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static func join(_ head: String, _ tail: [String]) -> String {
        ([head] + tail).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func tidy(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",:-–—")))
    }
}

enum MealBacklogRouting {
    static func outdatedProposals(_ items: [MealInboxItem], version: Int) -> [UUID] {
        items.filter { item in
            item.state == .proposed && (item.proposal?.estimator ?? 1) < version
                && (item.hasPhotos || !item.trimmedNote.isEmpty)
        }.map(\.id)
    }

    static let handoff: TimeInterval = 90
    static let lastResort: TimeInterval = 10 * 60
    static let macHandoff: TimeInterval = 2 * 60
    static let macHeartbeat: TimeInterval = 45 * 60

    static func repeatsStatus(on role: DeviceRole) -> Bool { role == .mac }

    struct Here: Equatable, Sendable {
        var installID: String
        var isHub: Bool
        var canReadPhotos: Bool
        var canReadText: Bool
        var isMac = false
        var onPower = false
    }

    static func canEstimate(_ item: MealInboxItem, here: Here) -> Bool {
        item.hasPhotos ? here.canReadPhotos : here.canReadText
    }

    static func waitsElsewhere(_ item: MealInboxItem, here: Here, working: Bool) -> Bool {
        item.state == .ready && !working && !canEstimate(item, here: here)
    }

    static func macTakes(_ item: MealInboxItem, estimators: [String: MealEstimatorStatus],
                         except installID: String, now: Date = Date()) -> Bool {
        estimators.contains { id, status in
            id != installID && status.device == "Mac" && status.onPower
                && now.timeIntervalSince(status.at) <= macHeartbeat
                && (item.hasPhotos ? status.canReadPhotos : status.canReadText)
        }
    }

    static func shouldEstimate(_ item: MealInboxItem, here: Here, macTakes: Bool = false,
                               now: Date = Date()) -> Bool {
        guard item.state == .ready, canEstimate(item, here: here) else { return false }
        if here.isMac, here.onPower { return true }
        let waited = item.readiedAt.map { now.timeIntervalSince($0) }
        if macTakes, let waited, waited < macHandoff { return false }
        guard let by = item.readiedBy, let waited else { return here.isHub }
        if by == here.installID { return true }
        if here.isHub, waited >= handoff { return true }
        return waited >= lastResort
    }
}

struct MealEstimatorStatus: Codable, Equatable, Sendable {
    var device: String
    var canReadPhotos: Bool
    var canReadText: Bool
    var onPower: Bool
    var at: Date
}

enum MealEstimateProgress {
    static let unitsPerMeal: Int64 = 100

    static func completed(done: Int, total: Int, secondsIntoCurrent: Double) -> Int64 {
        let finished = Int64(max(0, min(done, total))) * unitsPerMeal
        guard done < total else { return finished }
        let creep = Int64(90 * (1 - exp(-max(0, secondsIntoCurrent) / 20)))
        return finished + max(1, creep)
    }

    static func subtitle(done: Int, total: Int) -> String {
        total <= 1 ? "1 meal" : "\(min(done + 1, total)) of \(total)"
    }
}

enum RepeatMeal {
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func match(_ note: String, in meals: [MealEntry]) -> MealEntry? {
        let key = normalized(note)
        guard key.count >= 3 else { return nil }
        return meals
            .filter { !$0.items.isEmpty && (normalized($0.note) == key || normalized($0.name) == key) }
            .max { $0.date < $1.date }
    }
}

enum NutritionSanity {
    static let maxDensity = 9.1
    static let maxItemGrams: Double = 1_500

    private static let alcoholWords = ["beer", "wine", "cocktail", "vodka", "whisky", "whiskey", "gin",
                                       "rum", "tequila", "sake", "cider", "spritz", "margarita", "negroni",
                                       "martini", "prosecco", "champagne", "ipa", "lager", "stout", "liqueur"]

    static func caloriesFromMacros(_ macros: NutritionMacros) -> Double {
        macros.proteinGrams * 4 + macros.carbohydrateGrams * 4 + macros.fatGrams * 9
    }

    static func warnings(for item: MealItem) -> [String] {
        var found: [String] = []
        let m = item.macros.sanitized
        let name = item.name.lowercased()
        let expected = caloriesFromMacros(m)
        let isAlcohol = alcoholWords.contains { name.contains($0) }
        if !isAlcohol, max(m.calories, expected) > 60,
           abs(m.calories - expected) > 60,
           abs(m.calories - expected) / max(m.calories, expected) > 0.3 {
            found.append("\(item.name): calories don\u{2019}t match the macros (they add up to about \(Int(expected.rounded())) kcal)")
        }
        if let grams = item.grams, grams > 0 {
            if grams > maxItemGrams {
                found.append("\(item.name): \(Int(grams)) g is a lot for one item \u{2014} check the portion")
            }
            if m.calories / grams > maxDensity {
                found.append("\(item.name): more calories than \(Int(grams)) g of anything can hold")
            }
        }
        if m.calories > PortionScaling.implausibleCalories {
            found.append("\(item.name): over \(Int(PortionScaling.implausibleCalories)) kcal in one item")
        }
        return found
    }

    static func warnings(for items: [MealItem]) -> [String] { items.flatMap(warnings(for:)) }
}

enum MealBacklogDays {
    static func items(_ items: [MealInboxItem], on day: Date, calendar: Calendar = .current) -> [MealInboxItem] {
        items.filter { calendar.isDate($0.eatenAt, inSameDayAs: day) }.sorted { $0.eatenAt < $1.eatenAt }
    }

    static func days(_ items: [MealInboxItem], calendar: Calendar = .current) -> [Date] {
        Array(Set(items.map { calendar.startOfDay(for: $0.eatenAt) })).sorted(by: >)
    }

    static func entry(for item: MealInboxItem, items: [MealItem], name: String) -> MealEntry {
        MealEntry(date: item.eatenAt, items: items, note: item.note,
                  source: item.hasPhotos ? .photo : .text, name: name,
                  photoIDs: item.photos.map(\.id), estimate: item.proposal?.estimate)
    }
}
#endif
