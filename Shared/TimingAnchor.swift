import Foundation

struct TimingAnchor: Codable, Hashable, Sendable {
    enum Moment: Codable, Hashable, Sendable {
        case workout
        case wake
        case meal(String?)
        case reminder(id: String, title: String)
        case dose(id: UUID, name: String)
        case event([String])
    }

    enum Relation: String, Codable, Hashable, Sendable { case before, after }

    enum Fallback: String, Codable, Hashable, Sendable {
        case usualTime
        case skip
    }

    var moment: Moment
    var relation: Relation = .after
    var minutes: Int = 0
    var fallback: Fallback = .usualTime

    init(moment: Moment, relation: Relation = .after, minutes: Int = 0, fallback: Fallback = .usualTime) {
        self.moment = moment
        self.relation = relation
        self.minutes = max(0, minutes)
        self.fallback = fallback
    }
}
