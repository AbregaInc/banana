import Foundation

struct InputAttendee: Decodable {
    let name: String?
    let email: String
    let status: String?
    let isOrganizer: Bool?
    let isCurrentUser: Bool?
}

struct InputContact: Decodable {
    let name: String?
    let email: String
    let source: String?
    let metCount: Int?
    let lastSeen: String?
    let isPreferredPick: Bool?
}

struct InputEvent: Decodable {
    let id: String?
    let title: String
    let date: String
    let start: String?
    let end: String?
    let isAllDay: Bool?
    let calendarTitle: String?
    let location: String?
    let details: String?
    let skipped: Bool?
    let isRecurring: Bool?
    let recurrenceSummary: String?
    let myResponse: String?
    let othersAllDeclined: Bool?
    let showsAsFree: Bool?
    let joinURL: String?
    let alsoOnCalendars: [String]?
    let attendees: [InputAttendee]?
}

struct InputWorkout: Decodable {
    let id: String
    let activity: String
    let start: String
    let durationMinutes: Int
    let distanceMeters: Double?
    let energyKcal: Double?
    let avgHeartRate: Double?
    let maxHeartRate: Double?
    let source: String?
}

struct InputNight: Decodable {
    let nightDate: String
    let bedtime: String
    let wake: String
    let asleepMinutes: Double
    let timesUp: Int
    let wakeReasons: [String]?
}

struct InputMetricSample: Decodable {
    let date: String
    let value: Double
}

struct InputSleepHealth: Decodable {
    let nights: [InputNight]?
    let sleepHours: [InputMetricSample]?
    let restingHR: [InputMetricSample]?
    let hrv: [InputMetricSample]?
    let steps: [InputMetricSample]?
    let activeEnergyKcal: [InputMetricSample]?
    let exerciseMinutes: [InputMetricSample]?
}

struct InputTask: Decodable {
    let id: String
    let title: String
    let due: String?
    let hasTime: Bool?
    let completed: Bool
    let overdue: Bool
    let priority: Int?
    let recurring: Bool?
}

struct InputRoutine: Decodable {
    let name: String
    let enabled: Bool
    let triggerKind: String
    let schedule: String
    let source: String
    let durationMinutes: Int
    let statusToday: String?
}

struct InputWeatherHour: Decodable {
    let date: String
    let hour: Int
    let tempF: Double
    let feelsF: Double
    let precipChance: Double
    let windMph: Double
    let humidity: Double
    let condition: String
    let symbol: String
}

struct InputWeatherDay: Decodable {
    let date: String
    let highF: Double
    let lowF: Double
    let sunrise: String?
    let sunset: String?
    let condition: String
    let symbol: String
    let timeZoneID: String
    let hours: [InputWeatherHour]
}

struct InputWeather: Decodable {
    let placeName: String?
    let days: [InputWeatherDay]
}

struct InputPodcastEpisode: Decodable {
    let title: String
    let publishedAt: String?
    let durationMinutes: Int?
    let progressMinutes: Int?
    let completed: Bool
    let hasTranscript: Bool
}

struct InputPodcastShow: Decodable {
    let title: String
    let author: String?
    let episodeCount: Int
    let latestEpisodeDate: String?
    let speed: Double
    let inProgressEpisode: InputPodcastEpisode?
    let latestEpisodes: [InputPodcastEpisode]
}

struct DriverInput: Decodable {
    let op: String
    let now: String
    let timeZone: String
    let events: [InputEvent]?
    let contacts: [InputContact]?
    let workouts: [InputWorkout]?
    let sleepHealth: InputSleepHealth?
    let tasks: [InputTask]?
    let routines: [InputRoutine]?
    let weather: InputWeather?
    let podcasts: [InputPodcastShow]?
    let argumentsRaw: String
    let mailTool: String?
    let actionTool: String?
}

func makeISO(_ iso: String) -> Date {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = fmt.date(from: iso) { return d }
    let plain = ISO8601DateFormatter()
    return plain.date(from: iso)!
}

func buildRecords(_ inputEvents: [InputEvent], calendar: Calendar) -> [AssistantCalendarQuery.EventRecord] {
    inputEvents.compactMap { ev in
        guard let day = try? AssistantCalendarQuery.parseDay(ev.date, calendar: calendar) else { return nil }
        let attendees = (ev.attendees ?? []).map {
            AssistantCalendarQuery.AttendeeRecord(
                name: $0.name,
                email: $0.email,
                status: $0.status,
                isOrganizer: $0.isOrganizer ?? false,
                isCurrentUser: $0.isCurrentUser ?? false
            )
        }
        if ev.isAllDay == true {
            let end = calendar.date(byAdding: .day, value: 1, to: day)!
            return AssistantCalendarQuery.EventRecord(
                id: ev.id,
                title: ev.title,
                start: day,
                end: end,
                isAllDay: true,
                calendarTitle: ev.calendarTitle,
                location: ev.location,
                details: ev.details,
                skipped: ev.skipped ?? false,
                syncState: nil,
                isRecurring: ev.isRecurring ?? false,
                myResponse: ev.myResponse,
                othersAllDeclined: ev.othersAllDeclined ?? false,
                showsAsFree: ev.showsAsFree ?? false,
                joinURL: ev.joinURL,
                alsoOnCalendars: ev.alsoOnCalendars ?? [],
                attendees: attendees
            )
        }
        let sParts = (ev.start ?? "09:00").split(separator: ":").compactMap { Int($0) }
        let eParts = (ev.end ?? "10:00").split(separator: ":").compactMap { Int($0) }
        let start = calendar.date(bySettingHour: sParts[0], minute: sParts[1], second: 0, of: day)!
        let end = calendar.date(bySettingHour: eParts[0], minute: eParts[1], second: 0, of: day)!
        return AssistantCalendarQuery.EventRecord(
            id: ev.id,
            title: ev.title,
            start: start,
            end: end,
            isAllDay: false,
            calendarTitle: ev.calendarTitle,
            location: ev.location,
            details: ev.details,
            skipped: ev.skipped ?? false,
            syncState: nil,
            isRecurring: ev.isRecurring ?? false,
            myResponse: ev.myResponse,
            othersAllDeclined: ev.othersAllDeclined ?? false,
            showsAsFree: ev.showsAsFree ?? false,
            joinURL: ev.joinURL,
            alsoOnCalendars: ev.alsoOnCalendars ?? [],
            attendees: attendees
        )
    }
}

func busyIntervals(from records: [AssistantCalendarQuery.EventRecord]) -> [DateInterval] {
    records.compactMap { rec in
        guard !rec.isAllDay, !rec.skipped, !rec.showsAsFree, !rec.othersAllDeclined,
              rec.myResponse != "declined", let end = rec.end, rec.start < end else {
            return nil
        }
        return DateInterval(start: rec.start, end: end)
    }
}

func jsonString(_ object: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

@main
enum CalendarEmailDriverMain {
    static func main() throws {
        do {
            let data = (try FileHandle.standardInput.readToEnd()) ?? Data()
            let input = try JSONDecoder().decode(DriverInput.self, from: data)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: input.timeZone)!
            cal.firstWeekday = 1
            let now = makeISO(input.now)
            let args = (try JSONSerialization.jsonObject(with: Data(input.argumentsRaw.utf8)) as? [String: Any]) ?? [:]
            let records = buildRecords(input.events ?? [], calendar: cal)

            switch input.op {
            case "list_calendar_events":
                let req = try AssistantCalendarQuery.Request.parse(args, now: now, horizonDays: 90, calendar: cal)
                let out = try AssistantCalendarQuery.buildJSON(
                    events: records,
                    request: req,
                    source: .localHorizon,
                    isComplete: true,
                    calendar: cal
                )
                print(out)

            case "find_free_time":
                let today = cal.startOfDay(for: now)
                let horizon = cal.date(byAdding: .day, value: 366, to: today)!
                let date = try (args["date"] as? String).map { raw in
                    try AssistantFreeTime.weekday(raw, after: now, calendar: cal)
                        ?? AssistantCalendarQuery.parseDay(AssistantLocalDay.key(raw, now: now, calendar: cal), calendar: cal)
                }
                let days = try AssistantFreeTime.days(
                    date: date,
                    period: args["period"] as? String,
                    now: now,
                    horizon: horizon,
                    calendar: cal
                )
                let duration = args["durationMinutes"] as? Int ?? 30
                let limit = args["limit"] as? Int ?? 8
                guard (1...720).contains(duration), (1...8).contains(limit) else {
                    throw AssistantFailure(message: "Choose a duration of 1 to 720 minutes and up to eight openings.")
                }
                let windows = try days.compactMap { day -> DateInterval? in
                    if args["weekdaysOnly"] as? Bool == true && cal.isDateInWeekend(day) { return nil }
                    let start = try AssistantFreeTime.time(args["after"] as? String ?? "09:00", day: day, calendar: cal)
                    let end = try AssistantFreeTime.time(args["before"] as? String ?? "17:00", day: day, calendar: cal)
                    guard start < end else { throw AssistantFailure(message: "Choose an increasing time window.") }
                    return max(start, now) < end ? DateInterval(start: max(start, now), end: end) : nil
                }
                guard let first = windows.first, let last = windows.last else {
                    throw AssistantFailure(message: "That time window has already ended.")
                }
                let busy = busyIntervals(from: records).filter { $0.start < last.end && $0.end > first.start }
                let free = windows.flatMap { AssistantFreeTime.slots(in: $0, busy: busy, minimum: TimeInterval(duration * 60)) }
                let ordered = args["longestFirst"] as? Bool == true
                    ? free.sorted { $0.duration == $1.duration ? $0.start < $1.start : $0.duration > $1.duration }
                    : free
                let timeFmt = DateFormatter()
                timeFmt.locale = Locale(identifier: "en_US_POSIX")
                timeFmt.timeZone = cal.timeZone
                timeFmt.dateFormat = "HH:mm"
                let out: [String: Any] = [
                    "date": AssistantCalendarQuery.dayKey(first.start, calendar: cal),
                    "through": AssistantCalendarQuery.dayKey(last.end, calendar: cal),
                    "timeZone": cal.timeZone.identifier,
                    "minimumMinutes": duration,
                    "coverage": "Included Google calendars, busy events only",
                    "windows": ordered.prefix(limit).map {
                        [
                            "date": AssistantCalendarQuery.dayKey($0.start, calendar: cal),
                            "start": timeFmt.string(from: $0.start),
                            "end": timeFmt.string(from: $0.end),
                        ]
                    },
                    "hasMore": free.count > limit,
                ]
                print(try jsonString(out))

            case "check_calendar_interval":
                guard let from = args["start"] as? String,
                      let to = args["end"] as? String,
                      let start = AssistantFreeTime.absoluteTime(from),
                      let end = AssistantFreeTime.absoluteTime(to),
                      start >= now, start.timeIntervalSince(now) < 366 * 86_400,
                      end > start, end.timeIntervalSince(start) <= 12 * 3_600 else {
                    throw AssistantFailure(message: "Choose a future time range of up to 12 hours within the next 365 days.")
                }
                let busy = busyIntervals(from: records).filter { $0.start < end && $0.end > start }
                let conflict = !busy.isEmpty
                let local = DateIntervalFormatter()
                local.dateStyle = .medium
                local.timeStyle = .short
                local.timeZone = cal.timeZone
                let label = local.string(from: start, to: end)
                let answer = (conflict ? "You have a conflict" : "You’re free") + " on your included Google calendars for \(label) (\(cal.timeZone.identifier))."
                print(try jsonString([
                    "available": !conflict,
                    "answer": answer,
                    "start": from,
                    "end": to,
                    "isComplete": true,
                ]))

            case "check_time":
                var zoneCal = cal
                if let zone = args["timeZone"] as? String, !zone.isEmpty {
                    guard let resolved = TimeZone(identifier: zone) ?? {
                        let cleaned = zone.uppercased().replacingOccurrences(of: "UTC", with: "").replacingOccurrences(of: "GMT", with: "")
                        guard let sign = cleaned.first, sign == "+" || sign == "-" else { return nil }
                        let parts = cleaned.dropFirst().split(separator: ":").compactMap { Int($0) }
                        guard (1...2).contains(parts.count), (0...14).contains(parts[0]), parts.count == 1 || (0...59).contains(parts[1]) else { return nil }
                        return TimeZone(secondsFromGMT: (parts[0] * 3600 + (parts.count == 2 ? parts[1] * 60 : 0)) * (sign == "-" ? -1 : 1))
                    }() else {
                        throw AssistantFailure(message: "Use an IANA time zone or a UTC offset such as -08:00.")
                    }
                    zoneCal.timeZone = resolved
                }
                guard let requested = args["day"] as? String, let startText = args["start"] as? String else {
                    throw AssistantFailure(message: "Give the day and the 24-hour start time to check.")
                }
                let day = try AssistantFreeTime.weekday(requested, after: now, calendar: zoneCal)
                    ?? AssistantCalendarQuery.parseDay(AssistantLocalDay.key(requested, now: now, calendar: zoneCal), calendar: zoneCal)
                let start = try AssistantFreeTime.time(startText, day: day, calendar: zoneCal)
                let end: Date
                if let endText = args["end"] as? String {
                    end = try AssistantFreeTime.time(endText, day: day, calendar: zoneCal)
                } else {
                    let minutes = args["durationMinutes"] as? Int ?? 60
                    guard (5...720).contains(minutes) else { throw AssistantFailure(message: "Choose a length of 5 to 720 minutes.") }
                    end = start.addingTimeInterval(TimeInterval(minutes * 60))
                }
                guard start >= now, start.timeIntervalSince(now) < 366 * 86_400,
                      end > start, end.timeIntervalSince(start) <= 12 * 3_600 else {
                    throw AssistantFailure(message: "That time has passed or is more than 365 days away; ask the owner instead.")
                }
                let iso = ISO8601DateFormatter()
                iso.timeZone = zoneCal.timeZone
                let busy = busyIntervals(from: records).filter { $0.start < end && $0.end > start }
                let conflict = !busy.isEmpty
                let local = DateIntervalFormatter()
                local.dateStyle = .medium
                local.timeStyle = .short
                local.timeZone = cal.timeZone
                let label = local.string(from: start, to: end)
                let answer = (conflict ? "You have a conflict" : "You’re free") + " on your included Google calendars for \(label) (\(cal.timeZone.identifier))."
                print(try jsonString([
                    "available": !conflict,
                    "answer": answer,
                    "start": iso.string(from: start),
                    "end": iso.string(from: end),
                    "isComplete": true,
                ]))

            case "day_plan":
                let requested = args["date"] as? String ?? "today"
                let key = AssistantLocalDay.key(requested, now: now, calendar: cal)
                let day = try AssistantCalendarQuery.parseDay(key, calendar: cal)
                let today = cal.startOfDay(for: now)
                guard let diff = cal.dateComponents([.day], from: today, to: day).day, abs(diff) <= 366,
                      let dayEnd = cal.date(byAdding: .day, value: 1, to: day) else {
                    throw AssistantFailure(message: "I can check daily plans within a year of today.")
                }
                let dayItems = records.filter { rec in
                    let end = rec.end ?? rec.start.addingTimeInterval(3600)
                    return rec.start < dayEnd && end > day
                }.map { rec -> [String: Any] in
                    [
                        "title": rec.title,
                        "start": rec.start.ISO8601Format(),
                        "end": (rec.end ?? rec.start.addingTimeInterval(3600)).ISO8601Format(),
                        "kind": rec.isAllDay ? "allDay" : "event",
                        "hasScheduledTime": !rec.isAllDay,
                    ]
                }
                print(try jsonString([
                    "date": key,
                    "timeZone": cal.timeZone.identifier,
                    "items": Array(dayItems.prefix(20)),
                    "hasMore": dayItems.count > 20,
                    "sampleData": false,
                    "isComplete": true,
                ]))

            case "search_contacts":
                let req = try AssistantContactQuery.Request.parse(args)
                let candidates = (input.contacts ?? []).map { contact in
                    AssistantContactQuery.Candidate(
                        name: contact.name,
                        email: contact.email,
                        source: contact.source ?? "calendar",
                        metCount: contact.metCount ?? 0,
                        lastSeen: contact.lastSeen.flatMap { try? AssistantCalendarQuery.parseDay($0, calendar: cal) },
                        isPreferredPick: contact.isPreferredPick ?? false
                    )
                }
                let ranked = AssistantContactQuery.rankAndDedupe(query: req.query, candidates: candidates, limit: req.limit)
                let formatted: [[String: Any]] = ranked.map { candidate in
                    var entry: [String: Any] = [
                        "email": candidate.email,
                        "source": candidate.source,
                        "metCount": candidate.metCount,
                    ]
                    if let name = candidate.name { entry["name"] = name }
                    return entry
                }
                print(try jsonString([
                    "contacts": formatted,
                    "returnedCount": formatted.count,
                    "contactsAuthorized": false,
                ]))

            case "validate_event":
                guard let rawTitle = args["title"] as? String, !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw AssistantFailure(message: "Give the event a title.")
                }
                let isAllDay = (args["isAllDay"] as? Bool) == true
                let startDate: Date
                if let rawSourceStart = args["sourceStart"] as? String, !rawSourceStart.isEmpty {
                    guard let parsed = ISO8601DateFormatter().date(from: rawSourceStart) else {
                        throw AssistantFailure(message: "Use ISO-8601 timestamps for sourceStart and sourceEnd.")
                    }
                    startDate = parsed
                } else {
                    let dayText = (args["day"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let dayDate: Date
                    if let dayText, !dayText.isEmpty {
                        let key = AssistantLocalDay.key(dayText, now: now, calendar: cal)
                        dayDate = try AssistantCalendarQuery.parseDay(key, calendar: cal)
                    } else {
                        dayDate = cal.startOfDay(for: now)
                    }
                    if isAllDay {
                        startDate = dayDate
                    } else if let rawTime = args["time"] as? String, !rawTime.isEmpty {
                        let parts = rawTime.split(separator: ":").compactMap { Int($0) }
                        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]),
                              let built = cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: dayDate) else {
                            throw AssistantFailure(message: "Use 24-hour HH:mm format for the event time.")
                        }
                        startDate = built
                    } else {
                        startDate = dayDate
                    }
                }
                let availableCalendars = Array(Set(records.compactMap(\.calendarTitle))).sorted().map { (id: $0.lowercased(), title: $0) }
                var resolvedCalendarTitle: String?
                if let rawCalendar = args["calendar"] as? String, !rawCalendar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let matchedCal = AssistantCalendarQuery.resolveCalendar(named: rawCalendar, in: availableCalendars) else {
                        throw AssistantFailure(message: "I couldn’t find a writable calendar matching \"\(rawCalendar)\".")
                    }
                    resolvedCalendarTitle = matchedCal.title
                }
                if let rawGuests = args["guests"], !(rawGuests is NSNull) {
                    guard let guestList = rawGuests as? [Any] else {
                        throw AssistantFailure(message: "Guests must be a list of email addresses.")
                    }
                    for entry in guestList {
                        guard let email = entry as? String, AssistantContactQuery.isPlausibleEmail(email) else {
                            throw AssistantFailure(message: "Every guest needs a valid email address (look up contacts first if needed).")
                        }
                    }
                }
                let recurrenceSpec = try AssistantCalendarRecurrence.parse(args, start: startDate, isAllDay: isAllDay, now: now, calendar: cal)
                var result: [String: Any] = ["ok": true]
                if let resolvedCalendarTitle { result["calendarTitle"] = resolvedCalendarTitle }
                if let recurrenceSpec {
                    result["recurrenceSummary"] = recurrenceSpec.summary
                    result["recurrenceRule"] = recurrenceSpec.rrule
                }
                print(try jsonString(result))

            case "validate_event_action":
                let actionTool = input.actionTool ?? ""
                let eventKey = args["eventKey"] as? String
                let eventTitle = args["eventTitle"] as? String
                let eventDay = args["eventDay"] as? String
                let match = AssistantCalendarQuery.resolveEventTarget(
                    eventKey: eventKey,
                    eventTitle: eventTitle,
                    eventDay: eventDay,
                    in: records,
                    now: now,
                    calendar: cal
                )
                let target: AssistantCalendarQuery.EventRecord
                switch match {
                case .notFound:
                    throw AssistantFailure(message: "Could not find a matching calendar event.")
                case .ambiguous(let candidates):
                    let choices = candidates.prefix(4).map { item in
                        let d = AssistantCalendarQuery.dayKey(item.start, calendar: cal)
                        let t = item.isAllDay ? "All-day" : item.start.formatted(date: .omitted, time: .shortened)
                        return "\(item.title) on \(d) (\(t))"
                    }.joined(separator: "; ")
                    throw AssistantFailure(message: "Multiple matching events were found: \(choices). Specify eventKey or the exact date.")
                case .unique(let record):
                    target = record
                }
                var out: [String: Any] = [
                    "ok": true,
                    "matchedTitle": target.title,
                    "matchedDate": AssistantCalendarQuery.dayKey(target.start, calendar: cal),
                    "isRecurring": target.isRecurring,
                ]
                switch actionTool {
                case "prepare_event_update":
                    let availableCalendars = Array(Set(records.compactMap(\.calendarTitle))).sorted().map { (id: $0.lowercased(), title: $0) }
                    if let rawCal = args["newCalendar"] as? String, !rawCal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        guard let matchedCal = AssistantCalendarQuery.resolveCalendar(named: rawCal, in: availableCalendars) else {
                            throw AssistantFailure(message: "I couldn’t find a writable calendar matching \"\(rawCal)\".")
                        }
                        out["newCalendarTitle"] = matchedCal.title
                    }
                    for guestKey in ["addGuests", "removeGuests"] {
                        if let rawGuests = args[guestKey], !(rawGuests is NSNull) {
                            guard let guestList = rawGuests as? [Any] else {
                                throw AssistantFailure(message: "\(guestKey) must be a list of email addresses.")
                            }
                            for entry in guestList {
                                guard let email = entry as? String, AssistantContactQuery.isPlausibleEmail(email) else {
                                    throw AssistantFailure(message: "Every guest email in \(guestKey) must be a valid email address.")
                                }
                            }
                        }
                    }
                    let effectiveAllDay = (args["newIsAllDay"] as? Bool) ?? target.isAllDay
                    var effectiveStart = target.start
                    if let rawNewDay = args["newDay"] as? String, !rawNewDay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let resolvedDayKey = AssistantLocalDay.key(rawNewDay, now: now, calendar: cal)
                        let newDayDate = try AssistantCalendarQuery.parseDay(resolvedDayKey, calendar: cal)
                        let comps = cal.dateComponents([.hour, .minute], from: target.start)
                        effectiveStart = cal.date(bySettingHour: comps.hour ?? 9, minute: comps.minute ?? 0, second: 0, of: newDayDate) ?? newDayDate
                    }
                    if let rawNewTime = args["newTime"] as? String, !rawNewTime.isEmpty {
                        let parts = rawNewTime.split(separator: ":").compactMap { Int($0) }
                        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]),
                              let updated = cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: cal.startOfDay(for: effectiveStart)) else {
                            throw AssistantFailure(message: "Use 24-hour HH:mm format for newTime.")
                        }
                        effectiveStart = updated
                    }
                    let rec = try AssistantCalendarRecurrence.parse(args, start: effectiveStart, isAllDay: effectiveAllDay, now: now, calendar: cal)
                    if (args["recurrence"] as? String)?.lowercased() == "none" {
                        out["recurrenceSummary"] = "Does not repeat"
                    } else if let rec {
                        out["recurrenceSummary"] = rec.summary
                    }
                case "prepare_event_cancel":
                    break
                case "prepare_event_rsvp":
                    guard let response = (args["response"] as? String)?.lowercased(),
                          ["accepted", "declined", "tentative"].contains(response) else {
                        throw AssistantFailure(message: "Choose accepted, declined, or tentative.")
                    }
                    let hasSelfInvite = target.attendees.contains(where: { $0.isCurrentUser }) || target.myResponse != nil
                    guard hasSelfInvite else {
                        throw AssistantFailure(message: "That event does not appear to be an invitation you can RSVP to.")
                    }
                    out["response"] = response
                default:
                    throw AssistantFailure(message: "Unsupported calendar action tool.")
                }
                print(try jsonString(out))

            case "validate_mail":
                switch input.mailTool ?? "" {
                case "read_mail_inbox":
                    _ = try AssistantMailQuery.ListRequest.parseInbox(args)
                case "search_mail":
                    _ = try AssistantMailQuery.ListRequest.parseSearch(args)
                case "read_mail_thread":
                    _ = try AssistantMailQuery.ThreadRequest.parse(args)
                case "read_mail_attachments":
                    _ = try AssistantMailQuery.AttachmentRequest.parse(args)
                case "prepare_mail_draft":
                    _ = try AssistantMailQuery.MailDraftRequest.parse(args)
                case "prepare_mail_reply":
                    _ = try AssistantMailQuery.MailReplyRequest.parse(args)
                case "prepare_mail_triage":
                    _ = try AssistantMailQuery.MailTriageRequest.parse(args, now: now, calendar: cal)
                default:
                    throw AssistantFailure(message: "Unsupported mail tool.")
                }
                print("{\"ok\":true}")

            case "read_workouts":
                let req = try AssistantHealthQuery.Workouts.Request.parse(args, now: now, calendar: cal)
                let workouts = (input.workouts ?? []).map {
                    AssistantHealthQuery.Workouts.Record(
                        id: $0.id,
                        activity: $0.activity,
                        start: makeISO($0.start),
                        durationMinutes: $0.durationMinutes,
                        distanceMeters: $0.distanceMeters,
                        energyKcal: $0.energyKcal,
                        avgHeartRate: $0.avgHeartRate,
                        maxHeartRate: $0.maxHeartRate,
                        source: $0.source
                    )
                }
                print(try AssistantHealthQuery.Workouts.buildJSON(records: workouts, request: req, calendar: cal))

            case "read_sleep_health":
                let req = try AssistantHealthQuery.SleepAndHealth.Request.parse(args, now: now, calendar: cal)
                let s = input.sleepHealth
                let snapshot = AssistantHealthQuery.SleepAndHealth.SnapshotInput(
                    nights: (s?.nights ?? []).map {
                        .init(nightDate: makeISO($0.nightDate), bedtime: makeISO($0.bedtime), wake: makeISO($0.wake), asleepMinutes: $0.asleepMinutes, timesUp: $0.timesUp, wakeReasons: $0.wakeReasons ?? [])
                    },
                    sleepHours: (s?.sleepHours ?? []).map { .init(date: makeISO($0.date), value: $0.value) },
                    restingHR: (s?.restingHR ?? []).map { .init(date: makeISO($0.date), value: $0.value) },
                    hrv: (s?.hrv ?? []).map { .init(date: makeISO($0.date), value: $0.value) },
                    steps: (s?.steps ?? []).map { .init(date: makeISO($0.date), value: $0.value) },
                    activeEnergyKcal: (s?.activeEnergyKcal ?? []).map { .init(date: makeISO($0.date), value: $0.value) },
                    exerciseMinutes: (s?.exerciseMinutes ?? []).map { .init(date: makeISO($0.date), value: $0.value) }
                )
                print(try AssistantHealthQuery.SleepAndHealth.buildJSON(snapshot: snapshot, request: req, calendar: cal))

            case "list_tasks":
                let req = try AssistantDailyQuery.Tasks.Request.parse(args)
                let tasks = (input.tasks ?? []).map {
                    AssistantDailyQuery.Tasks.Record(
                        id: $0.id,
                        title: $0.title,
                        due: $0.due.map(makeISO),
                        hasTime: $0.hasTime ?? true,
                        completed: $0.completed,
                        overdue: $0.overdue,
                        priority: $0.priority ?? 0,
                        recurring: $0.recurring ?? false
                    )
                }
                print(try AssistantDailyQuery.Tasks.buildJSON(records: tasks, request: req, now: now, calendar: cal))

            case "read_routines":
                let includeDisabled = args["includeDisabled"] as? Bool ?? true
                let routines = (input.routines ?? []).map {
                    AssistantDailyQuery.Routines.Record(
                        name: $0.name,
                        enabled: $0.enabled,
                        triggerKind: $0.triggerKind,
                        schedule: $0.schedule,
                        source: $0.source,
                        durationMinutes: $0.durationMinutes,
                        statusToday: $0.statusToday
                    )
                }
                print(try AssistantDailyQuery.Routines.buildJSON(records: routines, includeDisabled: includeDisabled))

            case "read_weather":
                let req = try AssistantDailyQuery.Weather.Request.parse(args, now: now, calendar: cal)
                let w = input.weather
                let days = (w?.days ?? []).map { day in
                    AssistantDailyQuery.Weather.DayRecord(
                        date: makeISO(day.date),
                        highF: day.highF,
                        lowF: day.lowF,
                        sunrise: day.sunrise.map(makeISO),
                        sunset: day.sunset.map(makeISO),
                        condition: day.condition,
                        symbol: day.symbol,
                        timeZoneID: day.timeZoneID,
                        hours: day.hours.map {
                            .init(date: makeISO($0.date), hour: $0.hour, tempF: $0.tempF, feelsF: $0.feelsF, precipChance: $0.precipChance, windMph: $0.windMph, humidity: $0.humidity, condition: $0.condition, symbol: $0.symbol)
                        }
                    )
                }
                print(try AssistantDailyQuery.Weather.buildJSON(days: days, placeName: w?.placeName, request: req, calendar: cal))

            case "read_podcasts":
                let shows = (input.podcasts ?? []).map { show in
                    func mapEp(_ ep: InputPodcastEpisode) -> AssistantDailyQuery.Podcasts.EpisodeSummary {
                        .init(title: ep.title, publishedAt: ep.publishedAt.map(makeISO), durationMinutes: ep.durationMinutes, progressMinutes: ep.progressMinutes, completed: ep.completed, hasTranscript: ep.hasTranscript)
                    }
                    return AssistantDailyQuery.Podcasts.ShowRecord(
                        title: show.title,
                        author: show.author,
                        episodeCount: show.episodeCount,
                        latestEpisodeDate: show.latestEpisodeDate.map(makeISO),
                        speed: show.speed,
                        inProgressEpisode: show.inProgressEpisode.map(mapEp),
                        latestEpisodes: show.latestEpisodes.map(mapEp)
                    )
                }
                print(try AssistantDailyQuery.Podcasts.buildJSON(
                    shows: shows,
                    query: args["query"] as? String,
                    filter: args["filter"] as? String,
                    limit: args["limit"] as? Int
                ))

            default:
                throw AssistantFailure(message: "Unsupported driver op: \(input.op)")
            }
        } catch let failure as AssistantFailure {
            print(try jsonString(["error": failure.message]))
            exit(1)
        } catch {
            print(try jsonString(["error": error.localizedDescription]))
            exit(1)
        }
    }
}
