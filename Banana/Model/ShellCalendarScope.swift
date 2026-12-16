import Combine
import Observation

@MainActor @Observable
final class ShellCalendarScope {
    struct Account: Equatable, Identifiable {
        let id: String
        let calendarIDs: Set<String>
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
            Account(id: account, calendarIDs: Set(groups[account, default: []].map { GoogleCalendarIDs.calendarInfoID($0.id) }))
        }
    }
}
