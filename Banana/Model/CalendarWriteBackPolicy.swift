import Foundation

enum TaskCalendarChoice {
    static func labels(_ calendars: [(id: String, title: String, sourceTitle: String)],
                       identity: (String) -> String) -> [String: String] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for calendar in calendars {
            let name = label(title: calendar.title, sourceTitle: calendar.sourceTitle)
            names[calendar.id] = name
            counts[name, default: 0] += 1
        }
        for (id, name) in names where counts[name, default: 0] > 1 || name.isEmpty {
            let identifier = "Calendar ID: \(identity(id))"
            names[id] = name.isEmpty ? identifier : "\(name)\n\(identifier)"
        }
        return names
    }

    static func groupedLabels(_ calendars: [(id: String, title: String, sourceTitle: String)],
                              identity: (String) -> String) -> [String: String] {
        let groups = Dictionary(grouping: calendars, by: { $0.sourceTitle })
        var result: [String: String] = [:]
        for group in groups.values {
            let distinct = labels(group.map { ($0.id, $0.title, "") }, identity: identity)
            result.merge(distinct, uniquingKeysWith: { existing, _ in existing })
        }
        return result
    }

    static func label(title: String, sourceTitle: String) -> String {
        if title.isEmpty { return sourceTitle }
        if sourceTitle.isEmpty || sourceTitle == title { return title }
        if sourceTitle.hasSuffix(" · " + title) { return sourceTitle }
        return "\(title)\n\(sourceTitle)"
    }

    static func wrappingLabel(_ label: String) -> String {
        label.reduce(into: "") { text, character in
            text.append(character)
            if "@./_-".contains(character) { text.append("\u{200B}") }
        }
    }
}

enum CalendarWriteBackVariant {
    case production
    case beta

    static var current: CalendarWriteBackVariant {
        #if BANANA_BETA
        .beta
        #else
        .production
        #endif
    }

    var markerScheme: String {
        switch self {
        case .production: "banana"
        case .beta: "banana-beta"
        }
    }

    func owns(markerScheme: String?, appItemID: String? = nil) -> Bool {
        switch self {
        case .production:
            return markerScheme == "banana" || markerScheme == "quarters"
        case .beta:
            if markerScheme == "banana-beta" { return true }
            return markerScheme == "banana"
                && appItemID?.hasPrefix("mirror-") == false
        }
    }

    func reusesCoverage(markerScheme: String?, appItemID: String? = nil) -> Bool {
        guard Self.isAppMarker(markerScheme) else { return true }
        if owns(markerScheme: markerScheme, appItemID: appItemID) { return false }
        switch self {
        case .production:
            return false
        case .beta:
            return markerScheme == CalendarWriteBackVariant.production.markerScheme
                || markerScheme == "quarters"
        }
    }

    func reusesExactProductionCoverage(markerScheme: String?, existingItemID: String?, wantedItemID: String) -> Bool {
        self == .beta && markerScheme == Self.production.markerScheme && existingItemID == wantedItemID
    }

    static func isAppMarker(_ markerScheme: String?) -> Bool {
        markerScheme == "banana" || markerScheme == "banana-beta" || markerScheme == "quarters"
    }
}

enum CalendarChangeEchoPolicy {
    static let ordinaryDebounce: TimeInterval = 5
    static let pushDebounce: TimeInterval = 1
    static let selfCommitWindow: TimeInterval = 10
    private static let boundaryAllowance: TimeInterval = 0.25

    static func debounceDelay(lastSelfCommit: Date?, now: Date = Date()) -> TimeInterval {
        guard let lastSelfCommit else { return ordinaryDebounce }
        let elapsed = now.timeIntervalSince(lastSelfCommit)
        guard elapsed >= 0, elapsed < selfCommitWindow else { return ordinaryDebounce }
        return selfCommitWindow - elapsed + boundaryAllowance
    }

    static func pushDebounceDelay(lastSelfCommit: Date?, now: Date = Date()) -> TimeInterval {
        guard let lastSelfCommit else { return pushDebounce }
        let elapsed = now.timeIntervalSince(lastSelfCommit)
        guard elapsed >= 0, elapsed < selfCommitWindow else { return pushDebounce }
        return max(pushDebounce, selfCommitWindow - elapsed + boundaryAllowance)
    }
}

enum GoogleCalendarRouting {
    static func sourceIsAccount(_ sourceTitle: String, account: String) -> Bool {
        let email = account.lowercased()
        guard !email.isEmpty else { return false }
        let source = sourceTitle.lowercased()
        return source == email || source.contains(email)
    }
}

struct BlockRemovalGate: Codable, Equatable {
    static let confirmationDelay: TimeInterval = 90

    private(set) var pendingSince: [String: Date] = [:]

    mutating func review(unwanted: Set<String>, sourcesHealthy: Bool, now: Date) -> Set<String> {
        guard sourcesHealthy else { return [] }
        pendingSince = pendingSince.filter { unwanted.contains($0.key) }
        var confirmed: Set<String> = []
        for key in unwanted {
            if let since = pendingSince[key] {
                if now.timeIntervalSince(since) >= Self.confirmationDelay { confirmed.insert(key) }
            } else {
                pendingSince[key] = now
            }
        }
        return confirmed
    }

    mutating func forget(_ keys: some Sequence<String>) {
        for key in keys { pendingSince[key] = nil }
    }
}

enum ChosenRemovals {
    static func split(_ keys: Set<String>, calendarOf: (String) -> String?, chosen: Set<String>,
                      choiceIsKnown: Bool) -> (asked: Set<String>, unexpected: Set<String>) {
        guard choiceIsKnown else { return ([], keys) }
        let asked = keys.filter { key in calendarOf(key).map { !chosen.contains($0) } ?? false }
        return (asked, keys.subtracting(asked))
    }
}

enum MassRemovalGuard {
    static let minimumCount = 20
    static let maximumShare = 1.0 / 3.0

    static func shouldHold(removing: Int, owned: Int) -> Bool {
        removing >= minimumCount && Double(removing) > Double(max(owned, 1)) * maximumShare
    }
}

enum WriteBackDestinations {
    struct Calendar: Equatable, Sendable {
        let infoID: String
        let titles: [String]
        let accountEmail: String
        let isOwner: Bool
        var isPrimary = false

        func startsOn(everyOwnCalendar: Bool) -> Bool { isOwner && (isPrimary || everyOwnCalendar) }
    }

    struct Identity: Hashable, Sendable {
        let sourceTitle: String
        let calendarTitle: String
    }

    static func matches(_ identity: Identity, _ calendar: Calendar) -> Bool {
        guard calendar.titles.contains(where: {
            $0.caseInsensitiveCompare(identity.calendarTitle) == .orderedSame
        }) else { return false }
        if GoogleCalendarRouting.sourceIsAccount(identity.sourceTitle, account: calendar.accountEmail) {
            return true
        }
        let source = identity.sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let email = calendar.accountEmail.lowercased()
        guard let at = email.firstIndex(of: "@"), !source.isEmpty else { return false }
        return source == String(email[..<at])
    }

    static func excluded(_ calendars: [Calendar], ids: Set<String>,
                         identities: Set<Identity>) -> Set<String> {
        Set(calendars.filter { calendar in
            ids.contains(calendar.infoID) || identities.contains { matches($0, calendar) }
        }.map(\.infoID))
    }

    static func vanishedCalendars(remembered: Set<String>, listed: Set<String>,
                                  listIsComplete: Bool) -> Set<String> {
        guard listIsComplete, !listed.isEmpty else { return [] }
        return remembered.subtracting(listed)
    }

    static func destinations(_ calendars: [Calendar], excludedIDs: Set<String>,
                             excludedIdentities: Set<Identity>,
                             includedShared: Set<String>, everyOwnCalendar: Bool = true) -> [String] {
        let excluded = excluded(calendars, ids: excludedIDs, identities: excludedIdentities)
        return calendars.filter { calendar in
            !excluded.contains(calendar.infoID)
                && (calendar.startsOn(everyOwnCalendar: everyOwnCalendar) || includedShared.contains(calendar.infoID))
        }
        .map(\.infoID)
        .sorted()
    }
}

enum WriteBackItemID {
    static func forOccurrence(id: String, reminderID: String?, reminderExternalID: String?) -> String {
        guard let reminderID, let external = reminderExternalID, !external.isEmpty,
              id.hasPrefix("task:\(reminderID)") else { return id }
        return "task:\(external)" + id.dropFirst("task:\(reminderID)".count)
    }
}

struct BusyCopyRemovals: Equatable {
    let remindersWereRead: Bool
    let reservesTaskTime: Bool
    let chosenCalendars: Set<String>
    let choiceIsKnown: Bool

    func clearsPast(on calendarID: String) -> Bool {
        choiceIsKnown && !chosenCalendars.contains(calendarID)
    }

    func keeps(_ itemID: String, on calendarID: String) -> Bool {
        !remindersWereRead && reservesTaskTime
            && itemID.hasPrefix("task:") && chosenCalendars.contains(calendarID)
    }
}

enum BusyCopyPass {
    static let longest: TimeInterval = 10 * 60

    enum Verdict: Equatable { case go, skipCalendar, startAgain }

    static func verdict(calendarID: String, chosen: [String], enabled: Bool, started: Date, now: Date) -> Verdict {
        if now.timeIntervalSince(started) > longest { return .startAgain }
        return enabled && chosen.contains(calendarID) ? .go : .skipCalendar
    }

    static func coalescedRestartDelay(streak: Int) -> TimeInterval {
        let step = max(0, min(streak - 1, 4))
        return min(60, 5 * pow(2, Double(step)))
    }
}

enum BusyBlockDuplicates {
    static func copyToKeep(_ eventIDs: [String]) -> String? {
        eventIDs.min()
    }
}

enum BusyVariantShadows {
    struct Copy: Hashable {
        let content: String
        let creator: String

        init?(content: String?, creator: String?, blocksTime: Bool) {
            guard blocksTime, let content, content.hasPrefix("Busy\u{1F}"),
                  let creator = creator?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !creator.isEmpty else { return nil }
            self.content = content
            self.creator = creator
        }
    }
}

enum BusyBlockCleanupPolicy {
    static func mayDelete(calendarIsOwner: Bool, recordedEventID: String?, eventID: String,
                          creatorEmail: String? = nil, accountEmails: Set<String> = []) -> Bool {
        isOurs(calendarIsOwner: calendarIsOwner, eventID: eventID,
               recordedEventIDs: recordedEventID.map { [$0] } ?? [],
               creatorEmail: creatorEmail, accountEmails: accountEmails)
    }

    static func isOurs(calendarIsOwner: Bool, eventID: String, recordedEventIDs: Set<String>,
                       creatorEmail: String?, accountEmails: Set<String>) -> Bool {
        if calendarIsOwner || recordedEventIDs.contains(eventID) { return true }
        guard let creator = creatorEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !creator.isEmpty else { return false }
        return accountEmails.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == creator }
    }
}

enum LegacyAdoptionDecision {
    static func isNothingToConfirm(_ preview: LegacyAdoptionReport) -> Bool {
        preview.errors.isEmpty && preview.adopted == 0
    }
}

struct LegacyAdoptionReport: Codable, Equatable {
    var dryRun = false
    var examined = 0
    var adopted = 0
    var alreadyAdopted = 0
    var goneFromAppleCalendar = 0
    var notOnGoogle = 0
    var notFoundInGoogle = 0
    var otherVariant = 0
    var failedChecks = 0
    var errors: [String] = []

    var skippedCount: Int {
        max(0, examined - adopted - alreadyAdopted)
    }

    var confirmationSummary: String {
        let ready = "\(adopted) ready to take over"
        guard skippedCount > 0 else { return "\(ready). Nothing else changes." }
        return "\(ready), \(skippedCount) left alone. Nothing else changes."
    }

    var summary: String {
        "\(dryRun ? "DRY RUN — " : "")examined \(examined): adopted \(adopted), already adopted \(alreadyAdopted), gone \(goneFromAppleCalendar), not on Google \(notOnGoogle), not found in Google \(notFoundInGoogle), other build \(otherVariant), failed checks \(failedChecks), errors \(errors.count)"
    }
}

enum MirrorSources {
    static func qualifying(meetings: [MeetingInfo], allDay: [MeetingInfo], calendar: Calendar = .current) -> Set<String> {
        var ids = Set<String>()
        for meeting in meetings where meeting.shouldMirrorBusyTime {
            let end = meeting.end ?? meeting.start.addingTimeInterval(1800)
            guard end > meeting.start else { continue }
            ids.insert(GoogleBusyBlocks.mirrorID(title: meeting.title, start: meeting.start, end: end))
        }
        for event in allDay where !event.showsAsFree && event.calendarBlocksTime {
            let end = event.end ?? calendar.date(byAdding: .day, value: 1, to: event.start) ?? event.start
            for day in AllDayEvents.days(from: event.start, to: end, calendar: calendar) {
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                ids.insert(GoogleBusyBlocks.mirrorID(title: event.title, start: day, end: next))
            }
        }
        return ids
    }
}

enum BusyCopySweep {
    static func unwanted(copies: [String: [BusyCopyPlanner.Owned]], qualifying: Set<String>,
                         now: Date) -> [String: [BusyCopyPlanner.Owned]] {
        var result: [String: [BusyCopyPlanner.Owned]] = [:]
        for (itemID, blocks) in copies where itemID.hasPrefix("mirror-") && !qualifying.contains(itemID) {
            let over = blocks.filter { $0.end <= now }
            if !over.isEmpty { result[itemID] = over }
        }
        return result
    }

    static func earliestStart(copies: [String: [BusyCopyPlanner.Owned]], now: Date) -> Date? {
        copies.filter { $0.key.hasPrefix("mirror-") }.values.joined()
            .filter { $0.end <= now }.compactMap(\.start).min()
    }
}
