#if BANANA_AI
import Foundation

/// Pure query parsing and serialization helpers for Tasks, Routines, Weather, and Podcasts.
/// Keeps zero store singleton imports so unit tests run directly against pure data inputs.
enum AssistantDailyQuery {
    enum Tasks {
        struct Record: Equatable, Sendable {
            let id: String
            let title: String
            let due: Date?
            let hasTime: Bool
            let completed: Bool
            let overdue: Bool
            let priority: Int
            let recurring: Bool
        }

        enum StatusFilter: String, Equatable {
            case open, completed, overdue, all
        }

        enum PeriodFilter: String, Equatable {
            case today, tomorrow, thisWeek = "this_week", upcoming, all
        }

        struct Request: Equatable {
            let status: StatusFilter
            let period: PeriodFilter
            let query: String?
            let limit: Int
            let offset: Int

            static func parse(_ args: [String: Any]) throws -> Request {
                let rawStatus = (args["status"] as? String ?? "open")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard let status = StatusFilter(rawValue: rawStatus) else {
                    throw AssistantFailure(message: "Choose a task status: open, completed, overdue, or all.")
                }
                let rawPeriod = (args["period"] as? String ?? (status == .all || status == .completed || status == .overdue ? "all" : "upcoming"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let period: PeriodFilter
                switch rawPeriod {
                case "today": period = .today
                case "tomorrow": period = .tomorrow
                case "this_week", "thisWeek": period = .thisWeek
                case "upcoming": period = .upcoming
                case "all": period = .all
                default:
                    throw AssistantFailure(message: "Choose a task period: today, tomorrow, this_week, upcoming, or all.")
                }
                let rawQuery = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let query = (rawQuery?.isEmpty == false) ? rawQuery : nil
                if let query, query.count > 120 {
                    throw AssistantFailure(message: "Use a shorter task search phrase.")
                }
                let limit = args["limit"] as? Int ?? 15
                guard (1...25).contains(limit) else {
                    throw AssistantFailure(message: "Request between 1 and 25 tasks per page.")
                }
                let offset = try AssistantCalendarQuery.parseCursor(args["cursor"])
                return Request(status: status, period: period, query: query, limit: limit, offset: offset)
            }
        }

        static func buildJSON(
            records: [Record],
            request: Request,
            now: Date = Date(),
            coverageNote: String? = nil,
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> String {
            let todayStart = calendar.startOfDay(for: now)
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
            let dayAfterTomorrow = calendar.date(byAdding: .day, value: 2, to: todayStart) ?? tomorrowStart
            let weekInterval = calendar.dateInterval(of: .weekOfYear, for: todayStart)

            let queryMatched = records.filter { record in
                guard let query = request.query else { return true }
                return record.title.localizedStandardContains(query)
            }

            let filtered = queryMatched.filter { record in
                switch request.status {
                case .open:
                    if record.completed { return false }
                case .completed:
                    if !record.completed { return false }
                case .overdue:
                    if !(record.overdue && !record.completed) { return false }
                case .all:
                    break
                }
                if request.status == .overdue || request.period == .all {
                    return true
                }
                if record.overdue && !record.completed && request.period != .tomorrow {
                    return true
                }
                guard let due = record.due else {
                    return request.period == .upcoming
                }
                switch request.period {
                case .today:
                    return due >= todayStart && due < tomorrowStart
                case .tomorrow:
                    return due >= tomorrowStart && due < dayAfterTomorrow
                case .thisWeek:
                    guard let weekInterval else { return true }
                    return due >= weekInterval.start && due < weekInterval.end
                case .upcoming:
                    return due >= todayStart
                case .all:
                    return true
                }
            }

            func priorityRank(_ p: Int) -> Int {
                switch p {
                case 1...4: return 0
                case 5: return 1
                case 6...9: return 2
                default: return 3
                }
            }

            func priorityLabel(_ p: Int) -> String? {
                switch p {
                case 1...4: return "high"
                case 5: return "medium"
                case 6...9: return "low"
                default: return nil
                }
            }

            let sorted = filtered.sorted { lhs, rhs in
                if lhs.completed != rhs.completed { return !lhs.completed }
                if (lhs.overdue && !lhs.completed) != (rhs.overdue && !rhs.completed) {
                    return lhs.overdue && !lhs.completed
                }
                switch (lhs.due, rhs.due) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                let lp = priorityRank(lhs.priority), rp = priorityRank(rhs.priority)
                if lp != rp { return lp < rp }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }

            let slice = Array(sorted.dropFirst(request.offset).prefix(request.limit))
            let hasMore = request.offset + slice.count < sorted.count
            let nextCursor = hasMore ? String(request.offset + slice.count) : nil

            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
            weekdayFormatter.calendar = Calendar(identifier: .gregorian)
            weekdayFormatter.timeZone = calendar.timeZone
            weekdayFormatter.dateFormat = "EEEE"

            let timeFormatter = DateFormatter()
            timeFormatter.locale = Locale(identifier: "en_US_POSIX")
            timeFormatter.timeZone = calendar.timeZone
            timeFormatter.dateFormat = "h:mm a"

            let items: [[String: Any]] = slice.map { record in
                var item: [String: Any] = [
                    "title": record.title,
                    "completed": record.completed,
                    "overdue": record.overdue && !record.completed,
                    "hasTime": record.hasTime,
                ]
                if let due = record.due {
                    item["date"] = AssistantCalendarQuery.dayKey(due, calendar: calendar)
                    item["weekday"] = weekdayFormatter.string(from: due)
                    if record.hasTime {
                        item["time"] = timeFormatter.string(from: due)
                    }
                }
                if let label = priorityLabel(record.priority) {
                    item["priority"] = label
                }
                if record.recurring {
                    item["recurring"] = true
                }
                return item
            }

            let openCount = queryMatched.filter { !$0.completed }.count
            let overdueCount = queryMatched.filter { $0.overdue && !$0.completed }.count
            let completedCount = queryMatched.filter(\.completed).count

            var payload: [String: Any] = [
                "status": request.status.rawValue,
                "period": request.period.rawValue,
                "openCount": openCount,
                "overdueCount": overdueCount,
                "completedCount": completedCount,
                "tasks": items,
                "totalCount": sorted.count,
                "returnedCount": items.count,
                "hasMore": hasMore,
            ]
            if let query = request.query { payload["query"] = query }
            if let nextCursor { payload["nextCursor"] = nextCursor }
            if let coverageNote, !coverageNote.isEmpty { payload["coverageNote"] = coverageNote }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum Routines {
        struct Record: Equatable, Sendable {
            let name: String
            let enabled: Bool
            let triggerKind: String
            let schedule: String
            let source: String
            let durationMinutes: Int
            let statusToday: String?
        }

        static func buildJSON(records: [Record], includeDisabled: Bool = true) throws -> String {
            let visible = includeDisabled ? records : records.filter(\.enabled)
            let enabledCount = records.filter(\.enabled).count
            let items: [[String: Any]] = visible.map { r in
                var entry: [String: Any] = [
                    "name": r.name,
                    "enabled": r.enabled,
                    "triggerKind": r.triggerKind,
                    "schedule": r.schedule,
                    "source": r.source,
                    "durationMinutes": r.durationMinutes,
                ]
                if let statusToday = r.statusToday, !statusToday.isEmpty {
                    entry["statusToday"] = statusToday
                }
                return entry
            }
            let payload: [String: Any] = [
                "totalCount": visible.count,
                "enabledCount": enabledCount,
                "routines": items,
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum Weather {
        struct HourRecord: Equatable, Sendable {
            let date: Date
            let hour: Int
            let tempF: Double
            let feelsF: Double
            let precipChance: Double
            let windMph: Double
            let humidity: Double
            let condition: String
            let symbol: String
        }

        struct DayRecord: Equatable, Sendable {
            let date: Date
            let highF: Double
            let lowF: Double
            let sunrise: Date?
            let sunset: Date?
            let condition: String
            let symbol: String
            let timeZoneID: String
            let hours: [HourRecord]
        }

        struct Request: Equatable {
            let startKey: String
            let endKey: String
            let isWeek: Bool

            static func parse(
                _ args: [String: Any],
                now: Date = Date(),
                calendar: Calendar = .autoupdatingCurrent
            ) throws -> Request {
                let rawDay = (args["day"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawPeriod = (args["period"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let today = calendar.startOfDay(for: now)

                if let rawDay, !rawDay.isEmpty {
                    let key = AssistantLocalDay.key(rawDay, now: now, calendar: calendar)
                    _ = try AssistantCalendarQuery.parseDay(key, calendar: calendar)
                    return Request(startKey: key, endKey: key, isWeek: false)
                }

                let period = (rawPeriod?.isEmpty == false) ? rawPeriod! : "today"
                switch period {
                case "today":
                    let key = AssistantCalendarQuery.dayKey(today, calendar: calendar)
                    return Request(startKey: key, endKey: key, isWeek: false)
                case "tomorrow":
                    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
                    let key = AssistantCalendarQuery.dayKey(tomorrow, calendar: calendar)
                    return Request(startKey: key, endKey: key, isWeek: false)
                case "week", "next7days", "this_week":
                    let last = calendar.date(byAdding: .day, value: 6, to: today) ?? today
                    return Request(
                        startKey: AssistantCalendarQuery.dayKey(today, calendar: calendar),
                        endKey: AssistantCalendarQuery.dayKey(last, calendar: calendar),
                        isWeek: true
                    )
                default:
                    let key = AssistantLocalDay.key(period, now: now, calendar: calendar)
                    _ = try AssistantCalendarQuery.parseDay(key, calendar: calendar)
                    return Request(startKey: key, endKey: key, isWeek: false)
                }
            }
        }

        static func buildJSON(
            days: [DayRecord],
            placeName: String?,
            request: Request,
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> String {
            let matchedDays = days.filter { day in
                let tz = TimeZone(identifier: day.timeZoneID) ?? calendar.timeZone
                var dayCal = Calendar(identifier: .gregorian)
                dayCal.timeZone = tz
                let key = AssistantCalendarQuery.dayKey(day.date, calendar: dayCal)
                return key >= request.startKey && key <= request.endKey
            }

            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
            weekdayFormatter.calendar = Calendar(identifier: .gregorian)
            weekdayFormatter.dateFormat = "EEEE"

            let clockFormatter = DateFormatter()
            clockFormatter.locale = Locale(identifier: "en_US_POSIX")
            clockFormatter.dateFormat = "h:mm a"

            let formattedDays: [[String: Any]] = matchedDays.map { day in
                let tz = TimeZone(identifier: day.timeZoneID) ?? calendar.timeZone
                var dayCal = Calendar(identifier: .gregorian)
                dayCal.timeZone = tz
                weekdayFormatter.timeZone = tz
                clockFormatter.timeZone = tz

                let wetHours = day.hours.filter { $0.precipChance >= 0.30 }
                let maxPrecip = day.hours.map(\.precipChance).max() ?? 0
                let maxWind = day.hours.map(\.windMph).max() ?? 0
                let highlights = day.hours
                    .filter { [8, 12, 16, 20].contains($0.hour) }
                    .map { hour -> [String: Any] in
                        [
                            "hour": hour.hour,
                            "time": clockFormatter.string(from: hour.date),
                            "tempF": Int(hour.tempF.rounded()),
                            "tempC": Int(((hour.tempF - 32.0) * 5.0 / 9.0).rounded()),
                            "precipPercent": Int((hour.precipChance * 100.0).rounded()),
                            "condition": hour.condition,
                        ]
                    }

                var entry: [String: Any] = [
                    "date": AssistantCalendarQuery.dayKey(day.date, calendar: dayCal),
                    "weekday": weekdayFormatter.string(from: day.date),
                    "condition": day.condition,
                    "symbol": day.symbol,
                    "highF": Int(day.highF.rounded()),
                    "lowF": Int(day.lowF.rounded()),
                    "highC": Int(((day.highF - 32.0) * 5.0 / 9.0).rounded()),
                    "lowC": Int(((day.lowF - 32.0) * 5.0 / 9.0).rounded()),
                    "peakPrecipPercent": Int((maxPrecip * 100.0).rounded()),
                    "maxWindMph": Int(maxWind.rounded()),
                ]
                if let sunrise = day.sunrise { entry["sunrise"] = clockFormatter.string(from: sunrise) }
                if let sunset = day.sunset { entry["sunset"] = clockFormatter.string(from: sunset) }
                if !wetHours.isEmpty, let firstWet = wetHours.min(by: { $0.date < $1.date }),
                   let lastWet = wetHours.max(by: { $0.date < $1.date }) {
                    entry["rainWindow"] = "\(clockFormatter.string(from: firstWet.date))–\(clockFormatter.string(from: lastWet.date))"
                }
                if !request.isWeek && !highlights.isEmpty {
                    entry["highlights"] = highlights
                }
                return entry
            }

            var payload: [String: Any] = [
                "startDate": request.startKey,
                "endDate": request.endKey,
                "days": formattedDays,
            ]
            if let placeName, !placeName.isEmpty {
                payload["placeName"] = placeName
            }
            if formattedDays.isEmpty {
                payload["coverageNote"] = days.isEmpty
                    ? "Local weather forecast is unavailable yet. Allow Location access or open Plan to refresh the weather."
                    : "The requested day is outside the available 7-day weather forecast."
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum Podcasts {
        struct EpisodeSummary: Equatable, Sendable {
            let title: String
            let publishedAt: Date?
            let durationMinutes: Int?
            let progressMinutes: Int?
            let completed: Bool
            let hasTranscript: Bool
        }

        struct ShowRecord: Equatable, Sendable {
            let title: String
            let author: String?
            let episodeCount: Int
            let latestEpisodeDate: Date?
            let speed: Double
            let inProgressEpisode: EpisodeSummary?
            let latestEpisodes: [EpisodeSummary]
        }

        static func buildJSON(
            shows: [ShowRecord],
            query: String? = nil,
            filter rawFilter: String? = nil,
            limit rawLimit: Int? = nil
        ) throws -> String {
            let filter = (rawFilter ?? "all").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["all", "in_progress", "recent"].contains(filter) else {
                throw AssistantFailure(message: "Choose a podcast filter: all, in_progress, or recent.")
            }
            let limit = rawLimit ?? 10
            guard (1...15).contains(limit) else {
                throw AssistantFailure(message: "Request between 1 and 15 podcasts.")
            }
            let cleanQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            let wanted = (cleanQuery?.isEmpty == false) ? cleanQuery : nil

            let filtered = shows
                .filter { show in
                    if filter == "in_progress" && show.inProgressEpisode == nil { return false }
                    guard let wanted else { return true }
                    if show.title.localizedStandardContains(wanted) { return true }
                    if let author = show.author, author.localizedStandardContains(wanted) { return true }
                    if let inProg = show.inProgressEpisode, inProg.title.localizedStandardContains(wanted) { return true }
                    return show.latestEpisodes.contains { $0.title.localizedStandardContains(wanted) }
                }
                .sorted { lhs, rhs in
                    if (lhs.inProgressEpisode != nil) != (rhs.inProgressEpisode != nil) {
                        return lhs.inProgressEpisode != nil
                    }
                    switch (lhs.latestEpisodeDate, rhs.latestEpisodeDate) {
                    case let (l?, r?) where l != r: return l > r
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                    }
                }

            func encodeEpisode(_ ep: EpisodeSummary) -> [String: Any] {
                var row: [String: Any] = [
                    "title": ep.title,
                    "completed": ep.completed,
                    "hasTranscript": ep.hasTranscript,
                ]
                if let publishedAt = ep.publishedAt {
                    row["publishedDate"] = AssistantCalendarQuery.dayKey(publishedAt)
                }
                if let duration = ep.durationMinutes { row["durationMinutes"] = duration }
                if let progress = ep.progressMinutes { row["progressMinutes"] = progress }
                return row
            }

            let slice = Array(filtered.prefix(limit))
            let items: [[String: Any]] = slice.map { show in
                var entry: [String: Any] = [
                    "title": show.title,
                    "episodeCount": show.episodeCount,
                    "playbackSpeed": AssistantHealthQuery.round2(show.speed),
                    "latestEpisodes": show.latestEpisodes.prefix(3).map(encodeEpisode),
                ]
                if let author = show.author, !author.isEmpty { entry["author"] = author }
                if let inProgress = show.inProgressEpisode { entry["inProgressEpisode"] = encodeEpisode(inProgress) }
                return entry
            }

            var payload: [String: Any] = [
                "filter": filter,
                "totalSubscribed": shows.count,
                "totalMatched": filtered.count,
                "returnedCount": items.count,
                "hasMore": filtered.count > slice.count,
                "shows": items,
            ]
            if let wanted { payload["query"] = wanted }
            if shows.isEmpty {
                payload["coverageNote"] = "No subscribed podcasts are in your Library yet."
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }
}

#endif
