import Combine
import Observation

@MainActor @Observable
final class ShellCalendarScope {
    struct Account: Equatable, Identifiable {
        let id: String
        let calendarIDs: Set<String>
        let colorHexes: [String]

        init(id: String, calendarIDs: Set<String>, colorHexes: [String] = []) {
            self.id = id
            self.calendarIDs = calendarIDs
            self.colorHexes = colorHexes
        }
    }

    private(set) var accounts: [Account]
    private(set) var selected: String?
    private(set) var calendarIDs: Set<String>?
    @ObservationIgnored private var observation: AnyCancellable?

    init(calendars: [GoogleCalendar], changes: some Publisher<[GoogleCalendar], Never>) {
        accounts = Self.accounts(in: calendars)
        observation = changes.sink { [weak self] in self?.adopt($0) }
    }

    func select(_ id: String?) {
        let account = accounts.first { $0.id == id }
        if selected != account?.id { selected = account?.id }
        if calendarIDs != account?.calendarIDs { calendarIDs = account?.calendarIDs }
    }

    private func adopt(_ calendars: [GoogleCalendar]) {
        let next = Self.accounts(in: calendars)
        if accounts != next { accounts = next }
        select(selected)
    }

    static func accounts(in calendars: [GoogleCalendar]) -> [Account] {
        let groups = Dictionary(grouping: calendars.filter { !$0.isDeleted && !$0.isHidden }) {
            $0.accountEmail.lowercased()
        }
        return groups.keys.filter { !$0.isEmpty }.sorted().map { account in
            let accountCalendars = groups[account, default: []]
                .sorted { ($0.isPrimary ? 0 : 1, $0.summary ?? "") < ($1.isPrimary ? 0 : 1, $1.summary ?? "") }
            var seenColors: [String] = []
            for cal in accountCalendars {
                if let hex = cal.backgroundColor?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !hex.isEmpty, !seenColors.contains(hex) {
                    seenColors.append(hex)
                    if seenColors.count >= 3 { break }
                }
            }
            return Account(
                id: account,
                calendarIDs: Set(accountCalendars.map { GoogleCalendarIDs.calendarInfoID($0.id) }),
                colorHexes: seenColors
            )
        }
    }
}
