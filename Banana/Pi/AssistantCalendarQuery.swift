import Foundation
import CryptoKit

/// Pure calendar window resolution, keyword filtering, deduplication, and cursor pagination
/// shared by `list_calendar_events` and `list_notes`. No UI or provider store imports so the
/// rules run unchanged in unit tests and CLI checks.
enum AssistantCalendarQuery {
    enum Source: String, Equatable {
        case localHorizon = "local-horizon"
        case googleLive = "google-live"
        case localAndGoogle = "local+google"
    }

    struct AttendeeRecord: Equatable, Codable, Sendable {
        let name: String?
        let email: String
        let status: String?
        let isOrganizer: Bool
        let isCurrentUser: Bool

        init(
            name: String? = nil,
            email: String,
            status: String? = nil,
            isOrganizer: Bool = false,
            isCurrentUser: Bool = false
        ) {
            self.name = name
            self.email = email
            self.status = status
            self.isOrganizer = isOrganizer
            self.isCurrentUser = isCurrentUser
        }

        var dictionary: [String: Any] {
            var dict: [String: Any] = ["email": email]
            if let name, !name.isEmpty { dict["name"] = name }
            if let status, !status.isEmpty { dict["status"] = status }
            if isOrganizer { dict["organizer"] = true }
            if isCurrentUser { dict["self"] = true }
            return dict
        }
    }

    /// Deterministic opaque handle so assistant calls can target an event without exposing raw IDs.
    static func eventKey(for id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        return "ev_" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    struct EventRecord: Equatable {
        let id: String?
        let title: String
        let start: Date
        let end: Date?
        let isAllDay: Bool
        let calendarTitle: String?
        let location: String?
        let details: String?
        let skipped: Bool
        let syncState: String?
        let isRecurring: Bool
        let myResponse: String?
        let othersAllDeclined: Bool
        let showsAsFree: Bool
        let joinURL: String?
        let alsoOnCalendars: [String]
        let attendees: [AttendeeRecord]

        init(
            id: String? = nil,
            title: String,
            start: Date,
            end: Date? = nil,
            isAllDay: Bool = false,
            calendarTitle: String? = nil,
            location: String? = nil,
            details: String? = nil,
            skipped: Bool = false,
            syncState: String? = nil,
            isRecurring: Bool = false,
            myResponse: String? = nil,
            othersAllDeclined: Bool = false,
            showsAsFree: Bool = false,
            joinURL: String? = nil,
            alsoOnCalendars: [String] = [],
            attendees: [AttendeeRecord] = []
        ) {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.isAllDay = isAllDay
            self.calendarTitle = calendarTitle
            self.location = location
            self.details = details
            self.skipped = skipped
            self.syncState = syncState
            self.isRecurring = isRecurring
            self.myResponse = myResponse
            self.othersAllDeclined = othersAllDeclined
            self.showsAsFree = showsAsFree
            self.joinURL = joinURL
            self.alsoOnCalendars = alsoOnCalendars
            self.attendees = attendees
        }
    }

    struct ResolvedWindow: Equatable {
        let start: Date
        let endExclusive: Date
        let startKey: String
        let endKey: String
    }

    struct Request: Equatable {
        let window: ResolvedWindow
        let query: String?
        let calendar: String?
        let includeAllDay: Bool
        let limit: Int
        let offset: Int

        static func parse(
            _ args: [String: Any],
            now: Date = Date(),
            horizonDays: Int = 90,
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> Request {
            let limit = args["limit"] as? Int ?? 20
            guard (1...50).contains(limit) else {
                throw AssistantFailure(message: "Request between 1 and 50 calendar events per page.")
            }
            let offset = try AssistantCalendarQuery.parseCursor(args["cursor"])
            let includeAllDay = args["includeAllDay"] as? Bool ?? true

            let rawQuery = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let query = (rawQuery?.isEmpty == false) ? rawQuery : nil
            if let query, query.count > 120 {
                throw AssistantFailure(message: "Use a shorter calendar search phrase.")
            }

            let rawCalendar = (args["calendar"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let calendarFilter = (rawCalendar?.isEmpty == false) ? rawCalendar : nil
            if let calendarFilter, calendarFilter.count > 120 {
                throw AssistantFailure(message: "Use a shorter calendar name.")
            }

            let rawStart = (args["startDate"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let startText = (rawStart?.isEmpty == false) ? rawStart : nil
            let rawEnd = (args["endDate"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let endText = (rawEnd?.isEmpty == false) ? rawEnd : nil
            let rawPeriod = (args["period"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let periodText = (rawPeriod?.isEmpty == false) ? rawPeriod : nil

            let today = calendar.startOfDay(for: now)
            let start: Date
            let end: Date

            if startText != nil || endText != nil {
                if let startText {
                    let resolvedKey = AssistantLocalDay.key(startText, now: now, calendar: calendar)
                    start = try AssistantCalendarQuery.parseDay(resolvedKey, calendar: calendar)
                } else {
                    start = today
                }
                if let endText {
                    let resolvedKey = AssistantLocalDay.key(endText, now: now, calendar: calendar)
                    end = try AssistantCalendarQuery.parseDay(resolvedKey, calendar: calendar)
                } else {
                    end = start
                }
                guard end >= start else {
                    throw AssistantFailure(message: "End date must be on or after start date.")
                }
            } else {
                let period = periodText ?? (query != nil ? "upcoming" : "next7days")
                switch period {
                case "thisWeek":
                    guard let week = calendar.dateInterval(of: .weekOfYear, for: today),
                          let last = calendar.date(byAdding: .day, value: -1, to: week.end) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = week.start
                    end = last
                case "nextWeek":
                    guard let week = calendar.dateInterval(of: .weekOfYear, for: today),
                          let nextEnd = calendar.date(byAdding: .day, value: 6, to: week.end) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = week.end
                    end = nextEnd
                case "lastWeek":
                    guard let week = calendar.dateInterval(of: .weekOfYear, for: today),
                          let prevStart = calendar.date(byAdding: .day, value: -7, to: week.start),
                          let prevEnd = calendar.date(byAdding: .day, value: -1, to: week.start) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = prevStart
                    end = prevEnd
                case "next7days":
                    guard let last = calendar.date(byAdding: .day, value: 6, to: today) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = today
                    end = last
                case "next14days":
                    guard let last = calendar.date(byAdding: .day, value: 13, to: today) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = today
                    end = last
                case "next30days":
                    guard let last = calendar.date(byAdding: .day, value: 29, to: today) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = today
                    end = last
                case "thisMonth":
                    guard let month = calendar.dateInterval(of: .month, for: today),
                          let last = calendar.date(byAdding: .day, value: -1, to: month.end) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = month.start
                    end = last
                case "nextMonth":
                    guard let month = calendar.dateInterval(of: .month, for: today),
                          let nextMonth = calendar.dateInterval(of: .month, for: month.end),
                          let last = calendar.date(byAdding: .day, value: -1, to: nextMonth.end) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = nextMonth.start
                    end = last
                case "lastMonth":
                    guard let month = calendar.dateInterval(of: .month, for: today),
                          let prevDay = calendar.date(byAdding: .day, value: -1, to: month.start),
                          let prevMonth = calendar.dateInterval(of: .month, for: prevDay),
                          let last = calendar.date(byAdding: .day, value: -1, to: prevMonth.end) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = prevMonth.start
                    end = last
                case "upcoming":
                    let span = max(horizonDays - 1, 29)
                    guard let last = calendar.date(byAdding: .day, value: span, to: today) else {
                        throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
                    }
                    start = today
                    end = last
                default:
                    throw AssistantFailure(message: "Choose a supported calendar period or explicit start and end dates.")
                }
            }

            guard let endExclusive = calendar.date(byAdding: .day, value: 1, to: end) else {
                throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
            }
            let spanDays = calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 0
            guard (1...366).contains(spanDays) else {
                throw AssistantFailure(message: "Choose a calendar range of up to 366 days.")
            }

            let window = ResolvedWindow(
                start: start,
                endExclusive: endExclusive,
                startKey: AssistantCalendarQuery.dayKey(start, calendar: calendar),
                endKey: AssistantCalendarQuery.dayKey(end, calendar: calendar)
            )
            return Request(
                window: window,
                query: query,
                calendar: calendarFilter,
                includeAllDay: includeAllDay,
                limit: limit,
                offset: offset
            )
        }
    }

    struct Overlap: Equatable {
        let firstTitle: String
        let secondTitle: String
        let date: String
        let start: String
        let end: String
        let durationMinutes: Int

        var dictionary: [String: Any] {
            [
                "firstTitle": firstTitle,
                "secondTitle": secondTitle,
                "date": date,
                "start": start,
                "end": end,
                "durationMinutes": durationMinutes,
            ]
        }
    }

    struct FormattedItem: Equatable {
        let eventKey: String?
        let title: String
        let date: String
        let weekday: String
        let isAllDay: Bool
        let start: String?
        let end: String?
        let time: String?
        let endDate: String?
        let calendar: String?
        let location: String?
        let skipped: Bool
        let syncState: String?
        let isRecurring: Bool
        let myResponse: String?
        let othersAllDeclined: Bool
        let showsAsFree: Bool
        let joinURL: String?
        let alsoOnCalendars: [String]
        let attendees: [AttendeeRecord]

        init(
            eventKey: String? = nil,
            title: String,
            date: String,
            weekday: String,
            isAllDay: Bool,
            start: String?,
            end: String?,
            time: String?,
            endDate: String?,
            calendar: String?,
            location: String?,
            skipped: Bool,
            syncState: String?,
            isRecurring: Bool,
            myResponse: String?,
            othersAllDeclined: Bool,
            showsAsFree: Bool,
            joinURL: String?,
            alsoOnCalendars: [String],
            attendees: [AttendeeRecord] = []
        ) {
            self.eventKey = eventKey
            self.title = title
            self.date = date
            self.weekday = weekday
            self.isAllDay = isAllDay
            self.start = start
            self.end = end
            self.time = time
            self.endDate = endDate
            self.calendar = calendar
            self.location = location
            self.skipped = skipped
            self.syncState = syncState
            self.isRecurring = isRecurring
            self.myResponse = myResponse
            self.othersAllDeclined = othersAllDeclined
            self.showsAsFree = showsAsFree
            self.joinURL = joinURL
            self.alsoOnCalendars = alsoOnCalendars
            self.attendees = attendees
        }

        var dictionary: [String: Any] {
            var dict: [String: Any] = [
                "title": title,
                "date": date,
                "weekday": weekday,
                "isAllDay": isAllDay,
            ]
            if let eventKey, !eventKey.isEmpty { dict["eventKey"] = eventKey }
            if let start { dict["start"] = start }
            if let end { dict["end"] = end }
            if let time { dict["time"] = time }
            if let endDate { dict["endDate"] = endDate }
            if let calendar, !calendar.isEmpty { dict["calendar"] = calendar }
            if let location, !location.isEmpty { dict["location"] = location }
            if skipped { dict["skipped"] = true }
            if let syncState, !syncState.isEmpty { dict["syncState"] = syncState }
            if isRecurring { dict["isRecurring"] = true }
            if let myResponse, !myResponse.isEmpty { dict["myResponse"] = myResponse }
            if othersAllDeclined { dict["othersAllDeclined"] = true }
            if showsAsFree { dict["showsAsFree"] = true }
            if let joinURL, !joinURL.isEmpty { dict["joinURL"] = joinURL }
            if !alsoOnCalendars.isEmpty { dict["alsoOnCalendars"] = alsoOnCalendars }
            if !attendees.isEmpty { dict["attendees"] = attendees.map(\.dictionary) }
            return dict
        }
    }

    struct PageResult: Equatable {
        let window: ResolvedWindow
        let source: Source
        let isComplete: Bool
        let coverageNote: String?
        let query: String?
        let calendar: String?
        let items: [FormattedItem]
        let overlaps: [Overlap]
        let hasMoreOverlaps: Bool
        let totalCount: Int
        let returnedCount: Int
        let hasMore: Bool
        let nextCursor: String?
        let pagination: String?
        let hint: String?
    }

    static func dayKey(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func parseDay(_ text: String, calendar: Calendar = .autoupdatingCurrent) throws -> Date {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            throw AssistantFailure(message: "Use a valid date in YYYY-MM-DD format.")
        }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)),
              dayKey(date, calendar: calendar) == text else {
            throw AssistantFailure(message: "Use a valid date in YYYY-MM-DD format.")
        }
        return date
    }

    static func parseCursor(_ raw: Any?) throws -> Int {
        guard let raw else { return 0 }
        guard let string = raw as? String else {
            throw AssistantFailure(message: "The pagination cursor is invalid.")
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard let value = Int(trimmed), value >= 0, String(value) == trimmed else {
            throw AssistantFailure(message: "The pagination cursor is invalid.")
        }
        return value
    }

    private static let stopwords: Set<String> = [
        "with", "at", "on", "for", "the", "a", "an", "to", "in", "of", "by", "w",
    ]

    static func matchesQuery(_ event: EventRecord, query: String) -> Bool {
        let rawTokens = foldedTokens(query)
        guard !rawTokens.isEmpty else { return true }
        let contentTokens = rawTokens.filter { !stopwords.contains($0) }
        let wanted = contentTokens.isEmpty ? rawTokens : contentTokens

        let haystackTokens = ([event.title, event.location, event.details, event.calendarTitle].compactMap { $0 }
            + event.alsoOnCalendars
            + event.attendees.flatMap { [$0.name, $0.email].compactMap { $0 } })
            .flatMap { foldedTokens($0) }
        return wanted.allSatisfy { token in
            haystackTokens.contains { $0.hasPrefix(token) }
        }
    }

    enum TargetMatch: Equatable {
        case unique(EventRecord)
        case ambiguous([EventRecord])
        case notFound
    }

    /// Resolve a user-named writable calendar without exposing provider IDs to the model.
    static func resolveCalendar(
        named query: String,
        in calendars: [(id: String, title: String)]
    ) -> (id: String, title: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let foldedQuery = foldedTokens(trimmed)
        let exact = calendars.filter {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                == trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        if exact.count == 1 { return exact[0] }
        guard !foldedQuery.isEmpty else { return nil }
        let tokenMatches = calendars.filter { cal in
            let calTokens = foldedTokens(cal.title)
            return foldedQuery.allSatisfy { q in calTokens.contains { $0.hasPrefix(q) } }
        }
        return tokenMatches.count == 1 ? tokenMatches[0] : nil
    }

    /// Resolve an existing calendar event unambiguously from an opaque `eventKey` or title + day.
    static func resolveEventTarget(
        eventKey: String?,
        eventTitle: String?,
        eventDay: String?,
        in events: [EventRecord],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> TargetMatch {
        var seen = Set<DedupKey>()
        var deduped: [EventRecord] = []
        for event in events {
            let key: DedupKey
            if let id = event.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                key = .id(id)
            } else {
                key = .fallback(FallbackDedupKey(
                    title: event.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
                    startSeconds: Int(event.start.timeIntervalSince1970),
                    endSeconds: Int((event.end ?? event.start).timeIntervalSince1970),
                    isAllDay: event.isAllDay,
                    calendarTitle: (event.calendarTitle ?? "").lowercased()
                ))
            }
            if seen.insert(key).inserted { deduped.append(event) }
        }

        if let rawKey = eventKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty {
            let matches = deduped.filter { event in
                guard let id = event.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return false }
                return AssistantCalendarQuery.eventKey(for: id) == rawKey
            }.sorted(by: compareEvents)
            if matches.count == 1 { return .unique(matches[0]) }
            if matches.count > 1 { return .ambiguous(matches) }
            return .notFound
        }

        var candidates = deduped
        if let rawDay = eventDay?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDay.isEmpty {
            let key = AssistantLocalDay.key(rawDay, now: now, calendar: calendar)
            guard let dayStart = try? parseDay(key, calendar: calendar),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                return .notFound
            }
            candidates = candidates.filter { event in
                let effectiveEnd = (event.end.flatMap { $0 > event.start ? $0 : nil }) ?? event.start.addingTimeInterval(1)
                return event.start < dayEnd && effectiveEnd > dayStart
            }
        }

        guard let rawTitle = eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty else {
            return .notFound
        }
        let foldedTarget = rawTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let exact = candidates.filter {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == foldedTarget
        }.sorted(by: compareEvents)
        if exact.count == 1 { return .unique(exact[0]) }
        if exact.count > 1 { return .ambiguous(exact) }

        let tokenMatches = candidates.filter { matchesQuery($0, query: rawTitle) }.sorted(by: compareEvents)
        if tokenMatches.count == 1 { return .unique(tokenMatches[0]) }
        if tokenMatches.count > 1 { return .ambiguous(tokenMatches) }
        return .notFound
    }

    static func matchesCalendar(_ event: EventRecord, calendar calendarFilter: String) -> Bool {
        let wanted = foldedTokens(calendarFilter)
        guard !wanted.isEmpty else { return true }
        let names = [event.calendarTitle].compactMap { $0 } + event.alsoOnCalendars
        let nameTokens = names.flatMap { foldedTokens($0) }
        return wanted.allSatisfy { token in
            nameTokens.contains { $0.hasPrefix(token) }
        }
    }

    private static func foldedTokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private struct FallbackDedupKey: Hashable {
        let title: String
        let startSeconds: Int
        let endSeconds: Int
        let isAllDay: Bool
        let calendarTitle: String
    }

    private enum DedupKey: Hashable {
        case id(String)
        case fallback(FallbackDedupKey)
    }

    private static func compareEvents(_ lhs: EventRecord, _ rhs: EventRecord) -> Bool {
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay && !rhs.isAllDay }
        let lhsEnd = lhs.end ?? lhs.start
        let rhsEnd = rhs.end ?? rhs.start
        if lhsEnd != rhsEnd { return lhsEnd < rhsEnd }
        let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
        return (lhs.calendarTitle ?? "").localizedCaseInsensitiveCompare(rhs.calendarTitle ?? "") == .orderedAscending
    }

    static func buildPage(
        events: [EventRecord],
        request: Request,
        source: Source,
        isComplete: Bool,
        coverageNote: String? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> PageResult {
        var seen = Set<DedupKey>()
        var windowDeduped: [(key: DedupKey, event: EventRecord)] = []

        for event in events {
            let effectiveEnd: Date
            if let end = event.end, end > event.start {
                effectiveEnd = end
            } else {
                effectiveEnd = event.start.addingTimeInterval(1)
            }
            guard event.start < request.window.endExclusive && effectiveEnd > request.window.start else {
                continue
            }

            let key: DedupKey
            if let id = event.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                key = .id(id)
            } else {
                key = .fallback(FallbackDedupKey(
                    title: event.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
                    startSeconds: Int(event.start.timeIntervalSince1970),
                    endSeconds: Int((event.end ?? event.start).timeIntervalSince1970),
                    isAllDay: event.isAllDay,
                    calendarTitle: (event.calendarTitle ?? "").lowercased()
                ))
            }
            if seen.insert(key).inserted {
                windowDeduped.append((key: key, event: event))
            }
        }

        var filtered: [EventRecord] = []
        var matchedKeys = Set<DedupKey>()
        for entry in windowDeduped {
            let event = entry.event
            if !request.includeAllDay && event.isAllDay { continue }
            if let calendarFilter = request.calendar, !matchesCalendar(event, calendar: calendarFilter) { continue }
            if let query = request.query, !matchesQuery(event, query: query) { continue }
            filtered.append(event)
            matchedKeys.insert(entry.key)
        }

        let sorted = filtered.sorted(by: compareEvents)

        let totalCount = sorted.count
        let slice: [EventRecord] = request.offset < totalCount
            ? Array(sorted[request.offset..<min(request.offset + request.limit, totalCount)])
            : []

        let hasMore = request.offset + slice.count < totalCount
        let nextCursor = hasMore ? String(request.offset + slice.count) : nil
        let pagination: String?
        if let nextCursor {
            pagination = "Showing \(request.offset + 1)–\(request.offset + slice.count) of \(totalCount) events. Call list_calendar_events again with the same parameters and cursor \"\(nextCursor)\" to inspect the next page before concluding anything is missing."
        } else {
            pagination = nil
        }

        let hint: String? = (totalCount == 0 && (request.query != nil || request.calendar != nil))
            ? "No events matched that filter in this window. Retry list_calendar_events with a shorter keyword or omit query and calendar filters to inspect all events in the window."
            : nil

        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
        weekdayFormatter.calendar = Calendar(identifier: .gregorian)
        weekdayFormatter.timeZone = calendar.timeZone
        weekdayFormatter.dateFormat = "EEE"

        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.calendar = Calendar(identifier: .gregorian)
        timeFormatter.timeZone = calendar.timeZone
        timeFormatter.dateFormat = "HH:mm"

        let displayTimeFormatter = DateFormatter()
        displayTimeFormatter.locale = Locale(identifier: "en_US_POSIX")
        displayTimeFormatter.calendar = Calendar(identifier: .gregorian)
        displayTimeFormatter.timeZone = calendar.timeZone
        displayTimeFormatter.dateFormat = "h:mm a"

        // Evaluate overlaps across all busy timed events in the window so filtered views
        // (query/calendar) still surface conflicts between matched events and other events.
        let windowBusyTimed = windowDeduped.filter { entry in
            let event = entry.event
            guard !event.isAllDay, !event.showsAsFree, !event.skipped,
                  let end = event.end, end > event.start else {
                return false
            }
            return true
        }.sorted { compareEvents($0.event, $1.event) }
        var allOverlaps: [Overlap] = []
        for i in windowBusyTimed.indices {
            let a = windowBusyTimed[i]
            let aEnd = a.event.end!
            for j in (i + 1)..<windowBusyTimed.count {
                let b = windowBusyTimed[j]
                if b.event.start >= aEnd { break }
                guard matchedKeys.contains(a.key) || matchedKeys.contains(b.key) else { continue }
                let bEnd = b.event.end!
                let overlapStart = max(a.event.start, b.event.start)
                let overlapEnd = min(aEnd, bEnd)
                guard overlapEnd > overlapStart else { continue }
                let minutes = max(1, Int(round(overlapEnd.timeIntervalSince(overlapStart) / 60)))
                allOverlaps.append(Overlap(
                    firstTitle: a.event.title,
                    secondTitle: b.event.title,
                    date: dayKey(overlapStart, calendar: calendar),
                    start: timeFormatter.string(from: overlapStart),
                    end: timeFormatter.string(from: overlapEnd),
                    durationMinutes: minutes
                ))
            }
        }
        let overlaps = Array(allOverlaps.prefix(20))
        let hasMoreOverlaps = allOverlaps.count > 20

        let formattedItems = slice.map { event -> FormattedItem in
            let dateKey = dayKey(event.start, calendar: calendar)
            let weekday = weekdayFormatter.string(from: event.start)
            let opaqueKey: String? = event.id
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : AssistantCalendarQuery.eventKey(for: $0) }
            if event.isAllDay {
                var endDateKey: String?
                if let end = event.end,
                   let lastDay = calendar.date(byAdding: .day, value: -1, to: end) {
                    let candidate = dayKey(lastDay, calendar: calendar)
                    if candidate != dateKey && lastDay > event.start {
                        endDateKey = candidate
                    }
                }
                return FormattedItem(
                    eventKey: opaqueKey,
                    title: event.title,
                    date: dateKey,
                    weekday: weekday,
                    isAllDay: true,
                    start: nil,
                    end: nil,
                    time: nil,
                    endDate: endDateKey,
                    calendar: event.calendarTitle,
                    location: event.location,
                    skipped: event.skipped,
                    syncState: event.syncState,
                    isRecurring: event.isRecurring,
                    myResponse: event.myResponse,
                    othersAllDeclined: event.othersAllDeclined,
                    showsAsFree: event.showsAsFree,
                    joinURL: event.joinURL,
                    alsoOnCalendars: event.alsoOnCalendars,
                    attendees: event.attendees
                )
            } else {
                let startClock = timeFormatter.string(from: event.start)
                let endClock = event.end.map { timeFormatter.string(from: $0) }
                let displayStart = displayTimeFormatter.string(from: event.start)
                let displayTime = event.end.map { "\(displayStart)–\(displayTimeFormatter.string(from: $0))" } ?? displayStart
                let endDateKey: String?
                if let end = event.end {
                    let candidate = dayKey(end, calendar: calendar)
                    endDateKey = candidate != dateKey ? candidate : nil
                } else {
                    endDateKey = nil
                }
                return FormattedItem(
                    eventKey: opaqueKey,
                    title: event.title,
                    date: dateKey,
                    weekday: weekday,
                    isAllDay: false,
                    start: startClock,
                    end: endClock,
                    time: displayTime,
                    endDate: endDateKey,
                    calendar: event.calendarTitle,
                    location: event.location,
                    skipped: event.skipped,
                    syncState: event.syncState,
                    isRecurring: event.isRecurring,
                    myResponse: event.myResponse,
                    othersAllDeclined: event.othersAllDeclined,
                    showsAsFree: event.showsAsFree,
                    joinURL: event.joinURL,
                    alsoOnCalendars: event.alsoOnCalendars,
                    attendees: event.attendees
                )
            }
        }

        return PageResult(
            window: request.window,
            source: source,
            isComplete: isComplete,
            coverageNote: coverageNote,
            query: request.query,
            calendar: request.calendar,
            items: formattedItems,
            overlaps: overlaps,
            hasMoreOverlaps: hasMoreOverlaps,
            totalCount: totalCount,
            returnedCount: formattedItems.count,
            hasMore: hasMore,
            nextCursor: nextCursor,
            pagination: pagination,
            hint: hint
        )
    }

    static func buildJSON(
        events: [EventRecord],
        request: Request,
        source: Source,
        isComplete: Bool,
        coverageNote: String? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> String {
        let page = buildPage(
            events: events,
            request: request,
            source: source,
            isComplete: isComplete,
            coverageNote: coverageNote,
            calendar: calendar
        )
        var windowPayload: [String: Any] = [
            "start": page.window.startKey,
            "end": page.window.endKey,
            "timeZone": calendar.timeZone.identifier,
            "source": page.source.rawValue,
            "isComplete": page.isComplete,
        ]
        if let coverageNote = page.coverageNote, !coverageNote.isEmpty {
            windowPayload["coverageNote"] = coverageNote
        }

        var payload: [String: Any] = [
            "window": windowPayload,
            "items": page.items.map(\.dictionary),
            "overlaps": page.overlaps.map(\.dictionary),
            "totalCount": page.totalCount,
            "returnedCount": page.returnedCount,
            "hasMore": page.hasMore,
        ]
        if page.hasMoreOverlaps { payload["hasMoreOverlaps"] = true }
        if let query = page.query { payload["query"] = query }
        if let calendarFilter = page.calendar { payload["calendar"] = calendarFilter }
        if let nextCursor = page.nextCursor { payload["nextCursor"] = nextCursor }
        if let pagination = page.pagination { payload["pagination"] = pagination }
        if let hint = page.hint { payload["hint"] = hint }

        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func notesPagination(totalCount: Int, offset: Int, returnedCount: Int) -> (hasMore: Bool, nextCursor: String?, pagination: String?) {
        let hasMore = offset + returnedCount < totalCount
        guard hasMore else { return (false, nil, nil) }
        let nextCursor = String(offset + returnedCount)
        let pagination = "Showing \(offset + 1)–\(offset + returnedCount) of \(totalCount) notes. Call list_notes again with cursor \"\(nextCursor)\" to inspect the next page."
        return (true, nextCursor, pagination)
    }
}
