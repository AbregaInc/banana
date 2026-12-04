import Contacts
import Foundation

@MainActor
enum GuestSources {
    static func people() async -> [GuestPerson] {
        #if DEBUG
        if let fixture { return fixture }
        #endif
        async let calendar = calendarPeople()
        async let contacts = contactsAllowed ? contactPeople() : []
        return GuestDirectory.merged(calendar: await calendar, contacts: await contacts)
    }

    #if DEBUG
    static var fixture: [GuestPerson]? {
        guard ProcessInfo.processInfo.arguments.contains("--guest-fixtures") else { return nil }
        return [
            GuestPerson(email: "sam.lee@example.com", name: "Sam Lee", met: 6, lastMet: Date(), inContacts: true),
            GuestPerson(email: "sam.ortiz@example.com", name: "Sam Ortiz", met: 1, inContacts: true),
            GuestPerson(email: "jess.park@example.com", name: "Jess Park", met: 2),
            GuestPerson(email: "ana.lee@example.com", name: "Ana Lee", inContacts: true),
        ]
    }
    #endif

    static func calendarPeople() async -> [GuestPerson] {
        let google = GoogleCalendarService.shared
        let calendarIDs = google.calendars.map(\.id)
        let own = Set(google.accounts.map(\.email))
        return await Task.detached(priority: .utility) {
            var events: [(attendees: [(email: String, name: String?, isSelf: Bool)], start: Date?)] = []
            var seen = Set<String>()
            for id in calendarIDs {
                guard let snapshot = GoogleEventDiskCache.load(calendarID: id) else { continue }
                for event in snapshot.events where event.status != "cancelled" {
                    let key = event.iCalUID ?? event.id ?? UUID().uuidString
                    let when = event.start?.dateTime ?? event.start?.date ?? ""
                    guard seen.insert(key + when).inserted else { continue }
                    let attendees = (event.attendees ?? []).compactMap { a -> (email: String, name: String?, isSelf: Bool)? in
                        guard let email = a.email else { return nil }
                        return (email, a.displayName, a.selfAttendee == true)
                    }
                    guard !attendees.isEmpty else { continue }
                    let start = (event.start?.dateTime).flatMap { ISO8601DateFormatter().date(from: $0) }
                    events.append((attendees, start))
                }
            }
            return GuestDirectory.fromEvents(events, own: own)
        }.value
    }

    static var contactsAllowed: Bool {
        #if DEBUG
        if fixture != nil { return true }
        #endif
        let status = CNContactStore.authorizationStatus(for: .contacts)
        #if os(iOS)
        if #available(iOS 18, *), status == .limited { return true }
        #endif
        return status == .authorized
    }

    static func requestContactsIfNeeded() async -> Bool {
        if contactsAllowed { return true }
        #if DEBUG
        if fixture != nil { return true }
        #endif
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else { return false }
        return (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    static func contactPeople() async -> [GuestPerson] {
        await Task.detached(priority: .utility) {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                        CNContactEmailAddressesKey, CNContactOrganizationNameKey] as [CNKeyDescriptor]
            var people: [GuestPerson] = []
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? CNContactStore().enumerateContacts(with: request) { contact, _ in
                let full = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let name = full.isEmpty ? (contact.nickname.isEmpty ? contact.organizationName : contact.nickname) : full
                for address in contact.emailAddresses {
                    let email = String(address.value)
                    guard GuestDirectory.isPerson(email) else { continue }
                    people.append(GuestPerson(email: email, name: name.isEmpty ? nil : name, inContacts: true))
                }
            }
            return people
        }.value
    }
}

@MainActor
enum GuestPicks {
    private static let key = "guestPicks.v1"
    private static var store: LegacyKVS { .shared }

    private static var all: [String: [String: Int]] {
        (store.dictionary(forKey: key) as? [String: [String: Int]])
            ?? (UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]]) ?? [:]
    }

    static func picks(for name: String) -> [String: Int] { all[GuestDirectory.key(name)] ?? [:] }

    static func record(name: String, email: String) {
        let nameKey = GuestDirectory.key(name)
        guard !nameKey.isEmpty, !name.contains("@") else { return }
        var picks = all
        picks[nameKey, default: [:]][email.lowercased(), default: 0] += 1
        store.set(picks, forKey: key)
        UserDefaults.standard.set(picks, forKey: key)
        SyncReport.changed(syncType, [nameKey])
    }

    static let syncType = "core.guestPick"

    static var syncEntries: [String: [String: Int]] { all }

    static func applySynced(_ changes: [String: [String: Int]?]) {
        var picks = all
        for (name, counts) in changes { picks[name] = counts }
        store.set(picks, forKey: key)
        UserDefaults.standard.set(picks, forKey: key)
    }
}
