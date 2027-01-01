#if BANANA_AI
import Foundation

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
                if !record.id.isEmpty {
                    item["id"] = record.id
                }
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

    enum Taken {
        struct ItemRecord: Equatable {
            let id: String
            let name: String
            let kind: String
            let dose: String
            let scheduledTime: String
            let status: String
            let loggedAt: Date?
        }

        static func buildJSON(
            dateKey: String,
            records: [ItemRecord],
            query: String?,
            coverageNote: String? = nil
        ) throws -> String {
            let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            let wanted = (trimmed?.isEmpty == false) ? trimmed : nil
            let filtered = wanted.map { needle in
                records.filter {
                    $0.name.localizedCaseInsensitiveContains(needle)
                        || $0.kind.localizedCaseInsensitiveContains(needle)
                        || $0.dose.localizedCaseInsensitiveContains(needle)
                }
            } ?? records
            let takenCount = filtered.filter { $0.status == "taken" }.count
            let skippedCount = filtered.filter { $0.status == "skipped" }.count
            let dueCount = filtered.filter { $0.status == "due" }.count
            let items: [[String: Any]] = filtered.map { item in
                var dict: [String: Any] = [
                    "id": item.id,
                    "name": item.name,
                    "kind": item.kind,
                    "dose": item.dose,
                    "scheduledTime": item.scheduledTime,
                    "status": item.status,
                ]
                if let loggedAt = item.loggedAt { dict["loggedAt"] = loggedAt.ISO8601Format() }
                return dict
            }
            var payload: [String: Any] = [
                "date": dateKey,
                "totalCount": filtered.count,
                "takenCount": takenCount,
                "skippedCount": skippedCount,
                "dueCount": dueCount,
                "items": items,
            ]
            if let wanted { payload["query"] = wanted }
            if let coverageNote { payload["coverageNote"] = coverageNote }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum Alarms {
        struct OneOffRecord: Equatable {
            let id: String
            let label: String
            let fire: Date
            let isPast: Bool
        }

        static func buildJSON(
            oneOffs: [OneOffRecord],
            wakeAlarmTimes: [Date],
            timeZone: TimeZone = .current
        ) throws -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let oneOffItems: [[String: Any]] = oneOffs.map { item in
                [
                    "id": item.id,
                    "label": item.label,
                    "fireAt": item.fire.ISO8601Format(),
                    "localTime": formatter.string(from: item.fire),
                    "isPast": item.isPast,
                ]
            }
            let wakeItems = wakeAlarmTimes.sorted().map { formatter.string(from: $0) }
            let payload: [String: Any] = [
                "timeZone": timeZone.identifier,
                "oneOffAlarms": oneOffItems,
                "wakeAlarms": wakeItems,
                "count": oneOffItems.count + wakeItems.count,
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum Travel {
        struct FlightRecord: Equatable {
            let destination: String
            let departure: Date
            let arrival: Date
            let boardingAt: Date?
            let leaveBy: Date?
            let toAirportMinutes: Int?
            let bufferMinutes: Int
            let international: Bool
            let stayName: String?
            let toStayMinutes: Int?
        }

        struct CommuteRecord: Equatable {
            let title: String
            let start: Date
            let leaveBy: Date
            let travelMinutes: Int
            let mode: String?
            let rainChance: Double?
        }

        static func buildJSON(
            flights: [FlightRecord],
            commutes: [CommuteRecord],
            timeZone: TimeZone = .current
        ) throws -> String {
            let flightItems: [[String: Any]] = flights.map { flight in
                var dict: [String: Any] = [
                    "destination": flight.destination,
                    "departure": flight.departure.ISO8601Format(),
                    "arrival": flight.arrival.ISO8601Format(),
                    "bufferMinutes": flight.bufferMinutes,
                    "international": flight.international,
                ]
                if let boardingAt = flight.boardingAt { dict["boardingAt"] = boardingAt.ISO8601Format() }
                if let leaveBy = flight.leaveBy { dict["leaveBy"] = leaveBy.ISO8601Format() }
                if let toAirport = flight.toAirportMinutes { dict["toAirportMinutes"] = toAirport }
                if let stayName = flight.stayName, !stayName.isEmpty { dict["stayName"] = stayName }
                if let toStay = flight.toStayMinutes { dict["toStayMinutes"] = toStay }
                return dict
            }
            let commuteItems: [[String: Any]] = commutes.map { leg in
                var dict: [String: Any] = [
                    "title": leg.title,
                    "start": leg.start.ISO8601Format(),
                    "leaveBy": leg.leaveBy.ISO8601Format(),
                    "travelMinutes": leg.travelMinutes,
                ]
                if let mode = leg.mode, !mode.isEmpty { dict["mode"] = mode }
                if let rain = leg.rainChance { dict["rainChancePercent"] = Int((rain * 100).rounded()) }
                return dict
            }
            var payload: [String: Any] = [
                "timeZone": timeZone.identifier,
                "flights": flightItems,
                "commutes": commuteItems,
                "flightCount": flightItems.count,
                "commuteCount": commuteItems.count,
            ]
            if flightItems.isEmpty && commuteItems.isEmpty {
                payload["coverageNote"] = "No upcoming flights or commute legs are currently calculated."
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum WhatsApp {
        struct ChatRecord: Equatable {
            let jid: String
            let title: String
            let isGroup: Bool
            let unread: Bool
            let archived: Bool
            let preview: String
            let lastDate: Date?
        }

        struct MessageRecord: Equatable {
            let id: String
            let chatJID: String
            let chatTitle: String
            let sender: String
            let fromMe: Bool
            let sent: Date?
            let text: String
            let mediaType: String?
        }

        enum TriageAction: String, CaseIterable {
            case archive, unarchive
            case markRead = "mark_read"
            case markUnread = "mark_unread"
        }

        static func buildChatsJSON(
            chats: [ChatRecord],
            unreadOnly: Bool,
            includeArchived: Bool,
            query: String?,
            limit: Int,
            coverageNote: String? = nil
        ) throws -> String {
            let bounded = min(25, max(1, limit))
            let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            let wanted = (trimmed?.isEmpty == false) ? trimmed : nil
            let filtered = chats.filter { chat in
                if unreadOnly && !chat.unread { return false }
                if !includeArchived && chat.archived { return false }
                if let wanted {
                    return chat.title.localizedCaseInsensitiveContains(wanted)
                        || chat.preview.localizedCaseInsensitiveContains(wanted)
                        || chat.jid.localizedCaseInsensitiveContains(wanted)
                }
                return true
            }
            let slice = Array(filtered.prefix(bounded))
            let items: [[String: Any]] = slice.map { chat in
                var dict: [String: Any] = [
                    "jid": chat.jid,
                    "title": chat.title,
                    "isGroup": chat.isGroup,
                    "unread": chat.unread,
                    "archived": chat.archived,
                    "preview": String(chat.preview.prefix(220)),
                ]
                if let lastDate = chat.lastDate { dict["lastDate"] = lastDate.ISO8601Format() }
                return dict
            }
            var payload: [String: Any] = [
                "totalCount": filtered.count,
                "unreadCount": chats.filter { $0.unread && !$0.archived }.count,
                "returnedCount": items.count,
                "hasMore": filtered.count > slice.count,
                "chats": items,
            ]
            if let wanted { payload["query"] = wanted }
            if let coverageNote { payload["coverageNote"] = coverageNote }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }

        static func buildMessagesJSON(
            chat: ChatRecord?,
            choices: [ChatRecord],
            messages: [MessageRecord],
            query: String?,
            hasMore: Bool,
            coverageNote: String? = nil
        ) throws -> String {
            let items: [[String: Any]] = messages.map { msg in
                var dict: [String: Any] = [
                    "id": msg.id,
                    "chatJID": msg.chatJID,
                    "chatTitle": msg.chatTitle,
                    "sender": msg.fromMe ? "Me" : msg.sender,
                    "fromMe": msg.fromMe,
                    "text": String(msg.text.prefix(1200)),
                ]
                if let sent = msg.sent { dict["sent"] = sent.ISO8601Format() }
                if let mediaType = msg.mediaType, !mediaType.isEmpty { dict["mediaType"] = mediaType }
                return dict
            }
            var payload: [String: Any] = [
                "returnedCount": items.count,
                "hasMore": hasMore,
                "messages": items,
            ]
            if let chat {
                payload["chat"] = [
                    "jid": chat.jid,
                    "title": chat.title,
                    "isGroup": chat.isGroup,
                    "unread": chat.unread,
                ] as [String: Any]
            }
            if !choices.isEmpty {
                payload["choices"] = choices.prefix(6).map { choice in
                    [
                        "jid": choice.jid,
                        "title": choice.title,
                        "isGroup": choice.isGroup,
                        "preview": String(choice.preview.prefix(120)),
                    ] as [String: Any]
                }
            }
            if let query, !query.isEmpty { payload["query"] = query }
            if let coverageNote { payload["coverageNote"] = coverageNote }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum PodcastControl {
        enum Action: String {
            case play, pause, toggle
            case skipForward = "skip_forward"
            case skipBack = "skip_back"
        }

        struct Request: Equatable {
            let action: Action
            let query: String?
            let seconds: Double

            static func parse(_ args: [String: Any]) throws -> Request {
                guard let raw = (args["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      let action = Action(rawValue: raw) else {
                    throw AssistantFailure(message: "Choose play, pause, toggle, skip_forward, or skip_back.")
                }
                let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawSeconds = (args["seconds"] as? Double) ?? (args["seconds"] as? Int).map(Double.init) ?? 30
                let seconds = min(300, max(5, rawSeconds))
                return Request(action: action, query: query?.isEmpty == false ? query : nil, seconds: seconds)
            }
        }
    }

    enum PersonalPreference {
        enum Action: String { case save, remove }

        struct Request: Equatable {
            let action: Action
            let id: String
            let category: String
            let text: String

            static func parse(_ args: [String: Any]) throws -> Request {
                let rawAction = ((args["action"] as? String) ?? "save").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let action = Action(rawValue: rawAction) else {
                    throw AssistantFailure(message: "Choose save or remove for a personal preference.")
                }
                let rawCategory = ((args["category"] as? String) ?? "general").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let category = ["scheduling", "communication", "health", "general"].contains(rawCategory) ? rawCategory : "general"
                let text = ((args["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let providedID = ((args["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if action == .save {
                    guard !text.isEmpty, text.count <= 240 else {
                        throw AssistantFailure(message: "Preference text must be between 1 and 240 characters.")
                    }
                    let id = providedID.isEmpty ? slug(from: text) : providedID
                    return Request(action: .save, id: id, category: category, text: text)
                }
                guard !providedID.isEmpty || !text.isEmpty else {
                    throw AssistantFailure(message: "Name which preference to remove.")
                }
                return Request(action: .remove, id: providedID.isEmpty ? slug(from: text) : providedID, category: category, text: text)
            }

            static func slug(from text: String) -> String {
                let words = text.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .prefix(6)
                let joined = words.joined(separator: "-")
                return joined.isEmpty ? "pref" : joined
            }
        }
    }

    enum WebFetch {
        static let maxCharacters = 10_000

        static func validateURL(_ raw: String) throws -> URL {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 2048 else {
                throw AssistantFailure(message: "Enter a valid web address.")
            }
            let normalized: String
            if !trimmed.contains("://") {
                let firstSegment = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
                normalized = firstSegment.contains(".") ? "https://" + trimmed : trimmed
            } else {
                normalized = trimmed
            }
            guard let url = URL(string: normalized),
                  let scheme = url.scheme?.lowercased(), scheme == "https",
                  let host = url.host?.lowercased(), !host.isEmpty else {
                throw AssistantFailure(message: "Only secure https:// web addresses can be read.")
            }
            if isBlockedHost(host) {
                throw AssistantFailure(message: "Local or private network addresses cannot be fetched.")
            }
            return url
        }

        static func isBlockedHost(_ host: String) -> Bool {
            let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            if lower == "localhost"
                || lower.hasSuffix(".localhost")
                || lower.hasSuffix(".local")
                || lower.hasSuffix(".internal")
                || lower == "::1"
                || lower.hasPrefix("fe80:")
                || lower.hasPrefix("fc")
                || lower.hasPrefix("fd") {
                return true
            }
            let octets = lower.split(separator: ".").compactMap { Int($0) }
            if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
                if octets[0] == 10 || octets[0] == 127 || octets[0] == 0 { return true }
                if octets[0] == 169 && octets[1] == 254 { return true }
                if octets[0] == 192 && octets[1] == 168 { return true }
                if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
                if octets[0] == 100 && (64...127).contains(octets[1]) { return true }
            }
            return false
        }

        static func extractReadableText(fromHTML html: String, maxCharacters limit: Int = maxCharacters) -> (title: String?, text: String, truncated: Bool) {
            let title = firstMatch(in: html, pattern: "<title[^>]*>([\\s\\S]*?)</title>")
                .map(decodeEntities)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var cleaned = html
            for tag in ["script", "style", "noscript", "svg"] {
                cleaned = removingMatches(in: cleaned, pattern: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>")
            }
            cleaned = replacingMatches(in: cleaned, pattern: "</?(?:p|div|br|li|tr|h[1-6]|section|article|header|footer)[^>]*>", with: "\n")
            cleaned = replacingMatches(in: cleaned, pattern: "<[^>]+>", with: " ")
            cleaned = decodeEntities(cleaned)
            let lines = cleaned.components(separatedBy: .newlines)
                .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let joined = lines.joined(separator: "\n")
            let truncated = joined.count > limit
            let text = truncated ? String(joined.prefix(limit)) : joined
            return (title?.isEmpty == false ? title : nil, text, truncated)
        }

        private static func firstMatch(in text: String, pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }

        private static func removingMatches(in text: String, pattern: String) -> String {
            replacingMatches(in: text, pattern: pattern, with: " ")
        }

        private static func replacingMatches(in text: String, pattern: String, with replacement: String) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
            return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }

        private static func decodeEntities(_ text: String) -> String {
            text.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&nbsp;", with: " ")
        }
    }
}

#endif
