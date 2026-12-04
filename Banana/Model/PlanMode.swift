import Foundation

enum PlanMode: String, CaseIterable, Identifiable {
    case day, week
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        }
    }

    func retiringAgendaLayout(_ weekShowedAgenda: Bool) -> PlanMode {
        weekShowedAgenda && self == .week ? .day : self
    }
}
