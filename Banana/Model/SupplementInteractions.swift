#if BANANA_MODULE_FOOD
import Foundation

enum SupplementInteractions {

    enum Substance: String, CaseIterable, Codable, Sendable {
        case iron, calcium, zinc, magnesium, copper
        case vitaminC, vitaminD, vitaminE, vitaminK, vitaminA
        case caffeine, fibre
        case levothyroxine, tetracycline, fluoroquinolone, bisphosphonate

        var isMedication: Bool {
            switch self {
            case .levothyroxine, .tetracycline, .fluoroquinolone, .bisphosphonate: return true
            default: return false
            }
        }

        var label: String {
            switch self {
            case .iron: return "Iron"
            case .calcium: return "Calcium"
            case .zinc: return "Zinc"
            case .magnesium: return "Magnesium"
            case .copper: return "Copper"
            case .vitaminC: return "Vitamin C"
            case .vitaminD: return "Vitamin D"
            case .vitaminE: return "Vitamin E"
            case .vitaminK: return "Vitamin K"
            case .vitaminA: return "Vitamin A"
            case .caffeine: return "Caffeine"
            case .fibre: return "Fibre"
            case .levothyroxine: return "Levothyroxine"
            case .tetracycline: return "Tetracycline antibiotic"
            case .fluoroquinolone: return "Fluoroquinolone antibiotic"
            case .bisphosphonate: return "Bisphosphonate"
            }
        }

        var aliases: [String] {
            switch self {
            case .iron:
                return ["iron", "ferrous", "ferric", "bisglycinate", "fumarate", "ferritin"]
            case .calcium:
                return ["calcium", "citrate malate", "coral calcium"]
            case .zinc:
                return ["zinc", "picolinate"]
            case .magnesium:
                return ["magnesium", "glycinate", "threonate"]
            case .copper:
                return ["copper", "cupric"]
            case .vitaminC:
                return ["vitamin c", "ascorbic", "ascorbate"]
            case .vitaminD:
                return ["vitamin d", "cholecalciferol", "ergocalciferol", "d3"]
            case .vitaminE:
                return ["vitamin e", "tocopherol"]
            case .vitaminK:
                return ["vitamin k", "menaquinone", "phylloquinone", "k2"]
            case .vitaminA:
                return ["vitamin a", "retinol", "retinyl"]
            case .caffeine:
                return ["coffee", "espresso", "americano", "latte", "cappuccino", "caffeine",
                        "black tea", "green tea", "matcha", "energy drink"]
            case .levothyroxine:
                return ["levothyroxine", "levothyroxin", "thyroxine", "synthroid", "euthyrox",
                        "eltroxin", "levoxyl", "tirosint", "unithroid", "letrox"]
            case .tetracycline:
                return ["tetracycline", "doxycycline", "minocycline", "lymecycline",
                        "oxytetracycline", "vibramycin", "doryx", "minocin"]
            case .fluoroquinolone:
                return ["ciprofloxacin", "cipro", "levofloxacin", "levaquin", "moxifloxacin",
                        "ofloxacin", "norfloxacin", "avelox"]
            case .bisphosphonate:
                return ["alendronate", "fosamax", "risedronate", "actonel", "ibandronate",
                        "boniva", "etidronate", "zoledronic", "binosto"]
            case .fibre:
                return ["psyllium", "fiber supplement", "fibre supplement", "metamucil"]
            }
        }
    }

    enum Severity: String, Codable, Sendable {
        case notable
        case minor

        var label: String { self == .notable ? "Worth separating" : "Minor" }
    }

    struct Rule: Sendable {
        var a: Substance
        var b: Substance
        var separation: TimeInterval
        var severity: Severity
        var because: String
        var involvesMedication: Bool { a.isMedication || b.isMedication }

        func involves(_ substance: Substance) -> Bool { a == substance || b == substance }
        func other(than substance: Substance) -> Substance { a == substance ? b : a }
    }

    static let rules: [Rule] = nutrientRules + chelationRules

    static let nutrientRules: [Rule] = [
        Rule(a: .iron, b: .calcium, separation: 2 * 3600, severity: .notable,
             because: "Calcium competes with iron for the same absorption pathway, and can cut how much iron you take up substantially."),
        Rule(a: .iron, b: .caffeine, separation: 3600, severity: .notable,
             because: "Polyphenols in coffee and tea bind iron in the gut. This is the interaction the “nothing with coffee” rule is really about — it is about iron, not supplements in general."),
        Rule(a: .iron, b: .zinc, separation: 2 * 3600, severity: .minor,
             because: "Iron and zinc compete for the same transporter at supplemental doses. Taken with food the effect is small."),
        Rule(a: .zinc, b: .copper, separation: 2 * 3600, severity: .minor,
             because: "Sustained high-dose zinc lowers copper absorption. This matters over weeks rather than in one sitting — separating them helps, but dose matters more."),
        Rule(a: .calcium, b: .zinc, separation: 2 * 3600, severity: .minor,
             because: "Calcium modestly reduces zinc absorption at supplemental doses."),
        Rule(a: .iron, b: .fibre, separation: 2 * 3600, severity: .minor,
             because: "Bulk fibre supplements bind minerals in transit, iron included."),
        Rule(a: .calcium, b: .fibre, separation: 2 * 3600, severity: .minor,
             because: "Bulk fibre supplements bind calcium in transit."),
    ]

    private static let chelationFamily: [(drug: Substance, minerals: [Substance], separation: TimeInterval, because: String)] = [
        (.levothyroxine, [.calcium, .iron, .magnesium], 4 * 3600,
         "Calcium, iron and magnesium bind levothyroxine in the gut, and the bound fraction never gets absorbed. Levothyroxine is dosed against a blood level, so this shows up as the dose quietly no longer working — the leaflet asks for four hours."),
        (.tetracycline, [.calcium, .iron, .magnesium, .zinc], 2 * 3600,
         "Doxycycline and the other tetracyclines form a complex with calcium, iron, magnesium and zinc, and a large part of the dose is lost. Dairy counts as calcium here."),
        (.fluoroquinolone, [.calcium, .iron, .magnesium, .zinc], 2 * 3600,
         "Ciprofloxacin and the other fluoroquinolones form a complex with calcium, iron, magnesium and zinc. Taken together, enough of the dose is lost to matter for whether the course works."),
        (.bisphosphonate, [.calcium, .iron, .magnesium], 2 * 3600,
         "Alendronate and the other bisphosphonates are barely absorbed at the best of times, and calcium, iron or magnesium taken near them stops almost all of what little would be."),
    ]

    static let chelationRules: [Rule] = chelationFamily.flatMap { entry in
        entry.minerals.map { mineral in
            Rule(a: entry.drug, b: mineral, separation: entry.separation,
                 severity: .notable, because: entry.because)
        }
    } + [
        Rule(a: .levothyroxine, b: .caffeine, separation: 3600, severity: .notable,
             because: "Coffee within an hour of levothyroxine measurably lowers how much of the dose is absorbed. Taking the tablet first and the coffee an hour later is the whole fix."),
        Rule(a: .levothyroxine, b: .fibre, separation: 4 * 3600, severity: .minor,
             because: "Bulk fibre supplements bind levothyroxine in transit, the same way they bind minerals."),
    ]

    struct Synergy: Sendable {
        var a: Substance
        var b: Substance
        var because: String
    }

    static let synergies: [Synergy] = [
        Synergy(a: .iron, b: .vitaminC,
                because: "Vitamin C markedly improves absorption of non-heme iron. Taking them together is worth doing on purpose."),
        Synergy(a: .vitaminD, b: .calcium,
                because: "Vitamin D is what lets you absorb calcium — these belong together."),
    ]

    static func substances(in name: String) -> Set<Substance> {
        let haystack = " " + name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ") + " "
        var found: Set<Substance> = []
        for substance in Substance.allCases {
            for alias in substance.aliases where haystack.contains(" \(alias) ") {
                found.insert(substance)
                break
            }
        }
        return found
    }

    struct TimedIntake: Sendable {
        enum Origin: Sendable { case supplement, medication, food }

        var name: String
        var minuteOfDay: Int
        var substances: Set<Substance>
        var origin: Origin = .supplement

        var isMovable: Bool { origin == .supplement }
    }

    struct Conflict: Sendable, Identifiable {
        var id: String { "\(earlier.name)|\(later.name)|\(rule.a.rawValue)-\(rule.b.rawValue)" }
        var earlier: TimedIntake
        var later: TimedIntake
        var rule: Rule
        var actualSeparation: TimeInterval
        var shortfall: TimeInterval { max(0, rule.separation - actualSeparation) }
    }

    static func conflicts(among intakes: [TimedIntake]) -> [Conflict] {
        var found: [Conflict] = []
        for (index, first) in intakes.enumerated() {
            for second in intakes.dropFirst(index + 1) {
                let gap = abs(TimeInterval((first.minuteOfDay - second.minuteOfDay) * 60))
                for rule in rules {
                    let forward = first.substances.contains(rule.a) && second.substances.contains(rule.b)
                    let backward = first.substances.contains(rule.b) && second.substances.contains(rule.a)
                    guard forward || backward, gap < rule.separation else { continue }
                    guard !(first.name == second.name) else { continue }
                    let (earlier, later) = first.minuteOfDay <= second.minuteOfDay
                        ? (first, second) : (second, first)
                    found.append(Conflict(earlier: earlier, later: later,
                                          rule: rule, actualSeparation: gap))
                }
            }
        }
        return found.sorted {
            $0.rule.severity == $1.rule.severity
                ? $0.earlier.minuteOfDay < $1.earlier.minuteOfDay
                : $0.rule.severity == .notable
        }
    }
}

extension SupplementInteractions {

    struct Suggestion: Sendable {
        var supplementName: String
        var fromMinuteOfDay: Int
        var toMinuteOfDay: Int
        var resolves: [Conflict]

        var movedBy: TimeInterval { TimeInterval(abs(toMinuteOfDay - fromMinuteOfDay) * 60) }
    }

    static let earliestMinute = 6 * 60
    static let latestMinute = 22 * 60

    static let proposalStep = 30

    static func suggestion(movingSupplementNamed name: String,
                           among intakes: [TimedIntake]) -> Suggestion? {
        guard !intakes.contains(where: {
            $0.origin == .medication || $0.substances.contains(where: \.isMedication)
        }) else { return nil }
        guard let subject = intakes.first(where: { $0.name == name && $0.isMovable }) else { return nil }
        let others = intakes.filter { $0.name != name }
        let current = conflicts(among: intakes).filter {
            $0.earlier.name == name || $0.later.name == name
        }
        guard !current.isEmpty else { return nil }

        var best: Suggestion?
        var candidate = earliestMinute
        while candidate <= latestMinute {
            defer { candidate += proposalStep }
            guard candidate != subject.minuteOfDay else { continue }
            var moved = subject
            moved.minuteOfDay = candidate
            let remaining = conflicts(among: others + [moved]).filter {
                $0.earlier.name == name || $0.later.name == name
            }
            guard remaining.isEmpty else { continue }
            let proposal = Suggestion(supplementName: name,
                                      fromMinuteOfDay: subject.minuteOfDay,
                                      toMinuteOfDay: candidate,
                                      resolves: current)
            guard let incumbent = best else { best = proposal; continue }
            if proposal.movedBy < incumbent.movedBy
                || (proposal.movedBy == incumbent.movedBy
                    && proposal.toMinuteOfDay > incumbent.toMinuteOfDay) {
                best = proposal
            }
        }
        return best
    }

    static func suggestions(among intakes: [TimedIntake]) -> [Suggestion] {
        let names = Set(conflicts(among: intakes).flatMap { [$0.earlier, $0.later] }
            .filter(\.isMovable).map(\.name))
        return names.compactMap { suggestion(movingSupplementNamed: $0, among: intakes) }
            .sorted { $0.resolves.count > $1.resolves.count }
    }
}
#endif
