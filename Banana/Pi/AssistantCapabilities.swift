#if BANANA_AI
import Foundation

@MainActor
enum AssistantCapabilities {
    static func freeTime(_ args: [String: Any], now: Date = Date()) async throws -> String {
        let calendar = Calendar.app
        let today = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: 366, to: today) else {
            throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
        }
        let date = try (args["date"] as? String).map { requested in
            try AssistantFreeTime.weekday(requested, after: now, calendar: calendar)
                ?? AssistantLocalDay.date(AssistantLocalDay.key(requested, now: now, calendar: calendar), calendar: calendar)
        }
        let days = try AssistantFreeTime.days(date: date, period: args["period"] as? String,
                                              now: now, horizon: horizon, calendar: calendar)
        let duration = args["durationMinutes"] as? Int ?? 30
        let limit = args["limit"] as? Int ?? 8
        guard (1...720).contains(duration), (1...8).contains(limit) else {
            throw AssistantFailure(message: "Choose a duration of 1 to 720 minutes and up to eight openings.")
        }
        let windows = try days.compactMap { day -> DateInterval? in
            if args["weekdaysOnly"] as? Bool == true && calendar.isDateInWeekend(day) { return nil }
            let start = try AssistantFreeTime.time(args["after"] as? String ?? "09:00", day: day, calendar: calendar)
            let end = try AssistantFreeTime.time(args["before"] as? String ?? "17:00", day: day, calendar: calendar)
            guard start < end else { throw AssistantFailure(message: "Choose an increasing time window.") }
            return max(start, now) < end ? DateInterval(start: max(start, now), end: end) : nil
        }
        guard let first = windows.first, let last = windows.last else {
            throw AssistantFailure(message: "That time window has already ended.")
        }
        let busy = try await calendarBusy(from: first.start, to: last.end)
        let free = windows.flatMap { AssistantFreeTime.slots(in: $0, busy: busy, minimum: TimeInterval(duration * 60)) }
        let ordered = args["longestFirst"] as? Bool == true ? free.sorted {
            $0.duration == $1.duration ? $0.start < $1.start : $0.duration > $1.duration
        } : free
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = "HH:mm"
        let key = { AssistantLocalDay.key($0, calendar: calendar) }
        let result: [String: Any] = [
            "date": key(first.start), "through": key(last.end), "timeZone": calendar.timeZone.identifier,
            "minimumMinutes": duration, "coverage": "Included Google calendars, busy events only",
            "windows": ordered.prefix(limit).map { ["date": key($0.start), "start": format.string(from: $0.start),
                                                "end": format.string(from: $0.end)] },
            "hasMore": free.count > limit,
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }

    static func checkCalendarInterval(_ args: [String: Any], now: Date = .now) async throws -> String {
        guard let from = args["start"] as? String, let to = args["end"] as? String,
              let start = AssistantFreeTime.absoluteTime(from), let end = AssistantFreeTime.absoluteTime(to),
              validInterval(start, end, now: now) else {
            throw AssistantFailure(message: "Choose a future time range of up to 12 hours within the next 365 days.")
        }
        return try await intervalAnswer(start: start, end: end, from: from, to: to)
    }

    static func checkTime(_ args: [String: Any], now: Date = .now) async throws -> String {
        var calendar = Calendar.app
        if let zone = args["timeZone"] as? String {
            guard let resolved = timeZone(zone) else { throw AssistantFailure(message: "Use an IANA time zone or a UTC offset such as -08:00.") }
            calendar.timeZone = resolved
        }
        guard let requested = args["day"] as? String, let startText = args["start"] as? String else {
            throw AssistantFailure(message: "Give the day and the 24-hour start time to check.")
        }
        let key = AssistantLocalDay.key(requested, now: now, calendar: calendar)
        let day = try AssistantLocalDay.date(key, calendar: calendar)
        let start = try AssistantFreeTime.time(startText, day: day, calendar: calendar)
        let end: Date
        if let endText = args["end"] as? String {
            end = try AssistantFreeTime.time(endText, day: day, calendar: calendar)
        } else {
            let minutes = args["durationMinutes"] as? Int ?? 60
            guard (5...720).contains(minutes) else { throw AssistantFailure(message: "Choose a length of 5 to 720 minutes.") }
            end = start.addingTimeInterval(TimeInterval(minutes * 60))
        }
        guard validInterval(start, end, now: now) else {
            throw AssistantFailure(message: "That time has passed or is more than 365 days away; ask the owner instead.")
        }
        let iso = ISO8601DateFormatter()
        iso.timeZone = calendar.timeZone
        return try await intervalAnswer(start: start, end: end, from: iso.string(from: start), to: iso.string(from: end))
    }

    static func timeZone(_ raw: String) -> TimeZone? {
        if let zone = TimeZone(identifier: raw) { return zone }
        let text = raw.uppercased().replacingOccurrences(of: "UTC", with: "").replacingOccurrences(of: "GMT", with: "")
        guard let sign = text.first, sign == "+" || sign == "-" else { return nil }
        let parts = text.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard (1...2).contains(parts.count), (0...14).contains(parts[0]), parts.count == 1 || (0...59).contains(parts[1]) else { return nil }
        let seconds = (parts[0] * 3600 + (parts.count == 2 ? parts[1] * 60 : 0)) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    private static func intervalAnswer(start: Date, end: Date, from: String, to: String) async throws -> String {
        let busy = try await calendarBusy(from: start, to: end)
        let conflict = busy.contains { $0.start < end && $0.end > start }
        let local = DateIntervalFormatter()
        local.dateStyle = .medium
        local.timeStyle = .short
        local.timeZone = .current
        let label = local.string(from: start, to: end)
        let status = conflict ? "You have a conflict" : "You’re free"
        let answer = "\(status) on your included Google calendars for \(label) (\(TimeZone.current.identifier))."
        let result = CalendarIntervalResult(available: !conflict, answer: answer, start: from, end: to)
        return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
    }

    private struct CalendarIntervalResult: Encodable {
        let available: Bool
        let answer: String
        let start: String
        let end: String
    }

    private static func validInterval(_ start: Date, _ end: Date, now: Date) -> Bool {
        start >= now && start.timeIntervalSince(now) < 366 * 86_400 &&
            end > start && end.timeIntervalSince(start) <= 12 * 3_600
    }

    static func composerIntervalAvailable(from start: Date, to end: Date, account: String, now: Date = .now) async throws -> Bool {
        guard !account.isEmpty else { throw AssistantFailure(message: "Select a calendar account before checking this time.") }
        guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
              start >= now, end > start, end.timeIntervalSince(start) <= 12 * 3600 else {
            throw AssistantFailure(message: "Check a future time window of up to 12 hours before replying.")
        }
        let busy = try await calendarBusy(from: start, to: end, account: account)
        let service = GoogleCalendarService.shared
        guard service.accounts.contains(where: { $0.id == account }), !service.accountsNeedingReconnect.contains(account) else {
            throw composerCoverageFailure(account: account)
        }
        return !busy.contains { $0.start < end && $0.end > start }
    }

    private static func composerCoverageFailure(account: String) -> AssistantFailure {
        let service = GoogleCalendarService.shared
        if service.accountsNeedingReconnect.contains(account) {
            return AssistantFailure(message: "Reconnect this calendar account before checking the proposed time.")
        }
        guard service.accounts.contains(where: { $0.id == account }) else {
            return AssistantFailure(message: "This calendar account is unavailable. Check the proposed time before replying.")
        }
        return AssistantFailure(message: "Banana couldn’t verify the entire time window on this account’s included calendars. Check the proposed time before replying.")
    }

    private static func calendarBusy(from start: Date, to end: Date, account: String? = nil) async throws -> [DateInterval] {
        let settings = SmartScheduleStore.shared.settings
        let read = await GoogleCalendarService.shared.windowFetch(from: start, to: end,
            excluding: settings.excludedCalendarIDs, allDay: settings.allDayChoice, account: account)
        try Task.checkCancellation()
        guard read.isComplete, !read.covered.isEmpty else {
            if let account { throw composerCoverageFailure(account: account) }
            throw AssistantFailure(message: "Some included Google calendars couldn’t be checked. Open Plan to check the connections before choosing a time.")
        }
        return read.window.busyIntervals.compactMap { value in
            value.start < value.end ? DateInterval(start: value.start, end: value.end) : nil
        }
    }

    static func execute(_ request: String) async throws -> String {
        guard let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
              let name = value["name"] as? String, let arguments = value["arguments"] as? [String: Any] else {
            throw AssistantFailure(message: "The assistant sent an invalid app action.")
        }
        let result: Any
        switch name {
        #if BANANA_MODULE_NOTES
        case "list_notes":
            let limit = min(20, max(1, arguments["limit"] as? Int ?? 5))
            let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = (arguments["kind"] as? String).flatMap {
                VoiceNote.Kind(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let eventID = (arguments["eventId"] as? String).flatMap {
                let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let offset = try AssistantCalendarQuery.parseCursor(arguments["cursor"])
            var rows: [VoiceNote]
            var totalCount: Int
            if let page = try? await VoiceNoteStore.shared.page(
                search: query,
                archived: false,
                offset: offset,
                limit: limit,
                kind: kind,
                eventID: eventID
            ) {
                rows = page.rows
                totalCount = page.total
                if totalCount == 0 && offset == 0 {
                    let tokens = VoiceNote.searchTokens(from: query)
                    if tokens.count >= 2,
                       let broad = try? await VoiceNoteStore.shared.page(
                           search: tokens[0],
                           archived: false,
                           offset: 0,
                           limit: 200,
                           kind: kind,
                           eventID: eventID
                       ) {
                        let filtered = broad.rows.filter { $0.matchesAllSearchTokens(tokens) }
                        rows = Array(filtered.prefix(limit))
                        totalCount = filtered.count
                    }
                }
            } else {
                let fetched = await VoiceNoteStore.shared.searchResults(
                    query,
                    limit: offset + limit + 1,
                    kind: kind,
                    eventID: eventID
                )
                let slice = offset < fetched.count ? Array(fetched.dropFirst(offset).prefix(limit)) : []
                rows = slice
                totalCount = offset + slice.count + (fetched.count > offset + limit ? 1 : 0)
            }
            let paging = AssistantCalendarQuery.notesPagination(
                totalCount: totalCount,
                offset: offset,
                returnedCount: rows.count
            )
            var payload: [String: Any] = [
                "notes": rows.map { Self.noteSummaryPayload($0) },
                "totalCount": totalCount,
                "returnedCount": rows.count,
                "hasMore": paging.hasMore,
            ]
            if let nextCursor = paging.nextCursor { payload["nextCursor"] = nextCursor }
            if let pagination = paging.pagination { payload["pagination"] = pagination }
            result = payload
        case "read_note":
            guard let raw = arguments["id"] as? String, let id = UUID(uuidString: raw),
                  let note = VoiceNoteStore.shared.note(id) else {
                throw AssistantFailure(message: "That note could not be found.")
            }
            let offset = max(0, arguments["offset"] as? Int ?? 0)
            let limit = min(60, max(1, arguments["limit"] as? Int ?? 40))
            result = Self.noteDetailPayload(note, offset: offset, limit: limit)
        case "create_note":
            guard let text = arguments["text"] as? String, let operation = value["operationId"] as? String,
                  let id = UUID(uuidString: operation) else { throw AssistantFailure(message: "The note action is invalid.") }
            try VoiceNoteStore.shared.addAssistantNote(id: id, text: text)
            result = ["id": id.uuidString, "saved": true] as [String: Any]
        #endif
        case "day_plan":
            let calendar = Calendar.app
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.isLenient = false
            let requested = arguments["date"] as? String ?? "today"
            let text = AssistantLocalDay.key(requested, calendar: calendar)
            guard let day = formatter.date(from: text), formatter.string(from: day) == text else {
                throw AssistantFailure(message: "Use a date in YYYY-MM-DD format.")
            }
            let store = OccurrenceStore.shared
            let today = calendar.startOfDay(for: Date())
            guard let daysFromToday = calendar.dateComponents([.day], from: today, to: day).day,
                  abs(daysFromToday) <= 366,
                  let end = calendar.date(byAdding: .day, value: store.horizonDays, to: today),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else {
                throw AssistantFailure(message: "I can check daily plans within a year of today.")
            }
            let inLocalHorizon = day >= today && day < end
            if inLocalHorizon || AppSupport.isPiSampleWorkspace {
                guard let computed = store.lastComputed else {
                    throw AssistantFailure(message: "The day plan has not loaded yet. Open Plan and try again.")
                }
                let items = store.planningWindow(from: day, to: dayEnd)
                var payload: [String: Any] = [
                    "date": text,
                    "timeZone": calendar.timeZone.identifier,
                    "items": items.prefix(20).map { item in
                        ["title": item.title, "start": item.start.ISO8601Format(), "end": item.end?.ISO8601Format() ?? "",
                         "kind": item.behavior.rawValue, "hasScheduledTime": item.hasScheduledTime,
                         "startTimeZone": item.meeting?.startTimeZone ?? "", "endTimeZone": item.meeting?.endTimeZone ?? ""] as [String: Any]
                    },
                    "hasMore": items.count > 20,
                    "updatedAt": computed.ISO8601Format(),
                    "sampleData": AppSupport.isPiSampleWorkspace,
                    "isComplete": inLocalHorizon || AppSupport.isPiSampleWorkspace,
                ]
                if !inLocalHorizon && !AppSupport.isPiSampleWorkspace {
                    payload["coverageNote"] = "Google Calendar is not connected; events outside the local horizon couldn’t be checked."
                }
                result = payload
            } else {
                let google = GoogleCalendarService.shared
                let settings = SmartScheduleStore.shared.settings
                if google.isConnected {
                    let fetch = await google.windowFetch(from: day, to: dayEnd, excluding: settings.excludedCalendarIDs, allDay: settings.allDayChoice)
                    try Task.checkCancellation()
                    let includedCount = google.calendars.filter { calendarItem in
                        !calendarItem.isDeleted && !calendarItem.isHidden
                            && !settings.excludedCalendarIDs.contains(GoogleCalendarService.calendarInfoID(calendarItem.id))
                    }.count
                    let complete = fetch.isComplete && (includedCount == 0 || !fetch.covered.isEmpty)
                    var entries: [(id: String?, start: Date, isAllDay: Bool, dict: [String: Any])] = []
                    for meeting in fetch.window.allDayEvents where !meeting.isAvailabilityOnly {
                        entries.append((
                            id: meeting.eventID,
                            start: meeting.start,
                            isAllDay: true,
                            dict: [
                                "title": meeting.title,
                                "start": meeting.start.ISO8601Format(),
                                "end": meeting.end?.ISO8601Format() ?? "",
                                "kind": OccurrenceBehavior.allDay.rawValue,
                                "hasScheduledTime": false,
                                "startTimeZone": meeting.startTimeZone ?? "",
                                "endTimeZone": meeting.endTimeZone ?? "",
                            ]
                        ))
                    }
                    for meeting in fetch.window.meetings where !meeting.isAvailabilityOnly {
                        let isAllDay = meeting.isAllDay
                        entries.append((
                            id: meeting.eventID,
                            start: meeting.start,
                            isAllDay: isAllDay,
                            dict: [
                                "title": meeting.title,
                                "start": meeting.start.ISO8601Format(),
                                "end": meeting.end?.ISO8601Format() ?? "",
                                "kind": (isAllDay ? OccurrenceBehavior.allDay : .event).rawValue,
                                "hasScheduledTime": !isAllDay,
                                "startTimeZone": meeting.startTimeZone ?? "",
                                "endTimeZone": meeting.endTimeZone ?? "",
                            ]
                        ))
                    }
                    if day >= today {
                        for item in store.pendingWrites.optimisticOccurrences where item.start < dayEnd && item.resolvedEnd > day {
                            guard item.behavior == .event || item.behavior == .allDay,
                                  item.meeting?.isAvailabilityOnly != true else { continue }
                            let itemID = item.meeting?.eventID ?? item.id
                            if let id = item.meeting?.eventID, entries.contains(where: { $0.id == id }) { continue }
                            entries.append((
                                id: itemID,
                                start: item.start,
                                isAllDay: item.behavior == .allDay,
                                dict: [
                                    "title": item.title,
                                    "start": item.start.ISO8601Format(),
                                    "end": (item.end ?? item.resolvedEnd).ISO8601Format(),
                                    "kind": item.behavior.rawValue,
                                    "hasScheduledTime": item.hasScheduledTime,
                                    "startTimeZone": item.meeting?.startTimeZone ?? "",
                                    "endTimeZone": item.meeting?.endTimeZone ?? "",
                                ]
                            ))
                        }
                    }
                    let sorted = entries.sorted { lhs, rhs in
                        if lhs.start != rhs.start { return lhs.start < rhs.start }
                        if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay && !rhs.isAllDay }
                        let lTitle = (lhs.dict["title"] as? String) ?? ""
                        let rTitle = (rhs.dict["title"] as? String) ?? ""
                        return lTitle.localizedCaseInsensitiveCompare(rTitle) == .orderedAscending
                    }
                    var payload: [String: Any] = [
                        "date": text,
                        "timeZone": calendar.timeZone.identifier,
                        "items": Array(sorted.prefix(20).map(\.dict)),
                        "hasMore": sorted.count > 20,
                        "updatedAt": Date().ISO8601Format(),
                        "sampleData": false,
                        "isComplete": complete,
                    ]
                    if !complete {
                        payload["coverageNote"] = "Some included Google calendars couldn’t be fetched for this day; results may be incomplete."
                    }
                    result = payload
                } else {
                    let items = store.planningWindow(from: day, to: dayEnd)
                    result = [
                        "date": text,
                        "timeZone": calendar.timeZone.identifier,
                        "items": items.prefix(20).map { item in
                            ["title": item.title, "start": item.start.ISO8601Format(), "end": item.end?.ISO8601Format() ?? "",
                             "kind": item.behavior.rawValue, "hasScheduledTime": item.hasScheduledTime,
                             "startTimeZone": item.meeting?.startTimeZone ?? "", "endTimeZone": item.meeting?.endTimeZone ?? ""] as [String: Any]
                        },
                        "hasMore": items.count > 20,
                        "updatedAt": (store.lastComputed ?? Date()).ISO8601Format(),
                        "sampleData": false,
                        "isComplete": false,
                        "coverageNote": "Google Calendar is not connected; events outside the local horizon couldn’t be checked.",
                    ] as [String: Any]
                }
            }
        default: throw AssistantFailure(message: "That app action is not supported.")
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }

    static func listCalendarEvents(_ args: [String: Any], now: Date = Date()) async throws -> String {
        let calendar = Calendar.app
        let store = OccurrenceStore.shared
        let google = GoogleCalendarService.shared
        let settings = SmartScheduleStore.shared.settings
        let request = try AssistantCalendarQuery.Request.parse(
            args,
            now: now,
            horizonDays: store.horizonDays,
            calendar: calendar
        )

        var calendarTitles: [String: String] = [:]
        for item in SmartScheduleStore.shared.availableCalendars {
            calendarTitles[item.id] = item.title
        }
        for item in google.calendars {
            let infoID = GoogleCalendarService.calendarInfoID(item.id)
            if calendarTitles[infoID] == nil {
                calendarTitles[infoID] = item.displayTitle
            }
            if calendarTitles[item.id] == nil {
                calendarTitles[item.id] = item.displayTitle
            }
        }

        func resolveAlsoOn(_ ids: [String], primaryID: String?) -> [String] {
            var seen: Set<String> = []
            if let primaryID, let primaryTitle = calendarTitles[primaryID] {
                seen.insert(primaryTitle)
            }
            var result: [String] = []
            for id in ids where id != primaryID {
                guard let title = calendarTitles[id], !title.isEmpty, seen.insert(title).inserted else { continue }
                result.append(title)
            }
            return result
        }

        func mapAttendees(_ attendees: [MeetingAttendee]?) -> [AssistantCalendarQuery.AttendeeRecord] {
            (attendees ?? []).map {
                AssistantCalendarQuery.AttendeeRecord(
                    name: $0.name,
                    email: $0.email,
                    status: $0.responseStatus,
                    isOrganizer: $0.isOrganizer,
                    isCurrentUser: $0.isCurrentUser
                )
            }
        }

        func mapOccurrences(_ items: [Occurrence]) -> [AssistantCalendarQuery.EventRecord] {
            items.compactMap { occurrence in
                guard occurrence.behavior == .event || occurrence.behavior == .allDay,
                      occurrence.meeting?.isAvailabilityOnly != true else {
                    return nil
                }
                let meeting = occurrence.meeting
                let isAllDay = occurrence.behavior == .allDay || meeting?.isAllDay == true
                return AssistantCalendarQuery.EventRecord(
                    id: meeting?.eventID ?? occurrence.id,
                    title: occurrence.title,
                    start: occurrence.start,
                    end: occurrence.end ?? occurrence.resolvedEnd,
                    isAllDay: isAllDay,
                    calendarTitle: meeting?.calendarID.flatMap { calendarTitles[$0] },
                    location: meeting?.address,
                    details: meeting?.searchDetails,
                    skipped: occurrence.skipped,
                    syncState: occurrence.syncState?.rawValue,
                    isRecurring: meeting?.isRecurring ?? false,
                    myResponse: meeting?.myResponse?.rawValue,
                    othersAllDeclined: meeting?.othersAllDeclined ?? false,
                    showsAsFree: meeting?.showsAsFree ?? false,
                    joinURL: meeting?.joinURL?.absoluteString,
                    alsoOnCalendars: meeting.map { resolveAlsoOn($0.alsoOnCalendarIDs, primaryID: $0.calendarID) } ?? [],
                    attendees: mapAttendees(meeting?.attendees)
                )
            }
        }

        func mapMeeting(_ meeting: MeetingInfo, isAllDay: Bool) -> AssistantCalendarQuery.EventRecord? {
            guard !meeting.isAvailabilityOnly else { return nil }
            return AssistantCalendarQuery.EventRecord(
                id: meeting.eventID,
                title: meeting.title,
                start: meeting.start,
                end: meeting.end,
                isAllDay: isAllDay || meeting.isAllDay,
                calendarTitle: meeting.calendarID.flatMap { calendarTitles[$0] },
                location: meeting.address,
                details: meeting.searchDetails,
                isRecurring: meeting.isRecurring,
                myResponse: meeting.myResponse?.rawValue,
                othersAllDeclined: meeting.othersAllDeclined,
                showsAsFree: meeting.showsAsFree,
                joinURL: meeting.joinURL?.absoluteString,
                alsoOnCalendars: resolveAlsoOn(meeting.alsoOnCalendarIDs, primaryID: meeting.calendarID),
                attendees: mapAttendees(meeting.attendees)
            )
        }

        let today = calendar.startOfDay(for: now)
        guard let horizonEnd = calendar.date(byAdding: .day, value: store.horizonDays, to: today) else {
            throw AssistantFailure(message: "The calendar date couldn’t be resolved.")
        }
        let inLocalHorizon = request.window.start >= today && request.window.endExclusive <= horizonEnd

        let records: [AssistantCalendarQuery.EventRecord]
        let source: AssistantCalendarQuery.Source
        let isComplete: Bool
        let coverageNote: String?

        if AppSupport.isPiSampleWorkspace {
            records = mapOccurrences(store.planningWindow(from: request.window.start, to: request.window.endExclusive))
            source = .localHorizon
            isComplete = true
            coverageNote = nil
        } else {
            if inLocalHorizon {
                await store.recomputeIfStale(reason: "assistant calendar query")
                try Task.checkCancellation()
            }

            if inLocalHorizon && store.lastComputed != nil {
                records = mapOccurrences(store.planningWindow(from: request.window.start, to: request.window.endExclusive))
                source = .localHorizon
                if google.isConnected && (google.hasDegradedSources || google.lastError != nil) {
                    isComplete = false
                    coverageNote = "Some Google calendars couldn’t be refreshed; results may be incomplete."
                } else if !google.isConnected {
                    isComplete = true
                    coverageNote = "Google Calendar is not connected; only on-device events are shown."
                } else {
                    isComplete = true
                    coverageNote = nil
                }
            } else if google.isConnected {
                let fetch = await google.windowFetch(
                    from: request.window.start,
                    to: request.window.endExclusive,
                    excluding: settings.excludedCalendarIDs,
                    allDay: settings.allDayChoice
                )
                try Task.checkCancellation()
                let remoteRecords = fetch.window.meetings.compactMap { mapMeeting($0, isAllDay: false) }
                    + fetch.window.allDayEvents.compactMap { mapMeeting($0, isAllDay: true) }
                let pending = store.pendingWrites.optimisticOccurrences.filter { occurrence in
                    occurrence.start < request.window.endExclusive && occurrence.resolvedEnd > request.window.start
                }
                let pendingRecords = mapOccurrences(pending)
                records = remoteRecords + pendingRecords
                source = pendingRecords.isEmpty ? .googleLive : .localAndGoogle
                let includedCount = google.calendars.filter { calendarItem in
                    !calendarItem.isDeleted && !calendarItem.isHidden
                        && !settings.excludedCalendarIDs.contains(GoogleCalendarService.calendarInfoID(calendarItem.id))
                }.count
                let complete = fetch.isComplete && (includedCount == 0 || !fetch.covered.isEmpty)
                isComplete = complete
                coverageNote = complete
                    ? nil
                    : "Some included Google calendars couldn’t be fetched for this range; results may be incomplete."
            } else if inLocalHorizon {
                throw AssistantFailure(message: "The calendar has not loaded yet. Open Plan and try again.")
            } else {
                records = mapOccurrences(store.planningWindow(from: request.window.start, to: request.window.endExclusive))
                source = .localHorizon
                isComplete = false
                coverageNote = "Google Calendar is not connected; events outside the local horizon couldn’t be checked."
            }
        }

        return try AssistantCalendarQuery.buildJSON(
            events: records,
            request: request,
            source: source,
            isComplete: isComplete,
            coverageNote: coverageNote,
            calendar: calendar
        )
    }

    static func readWorkouts(_ args: [String: Any], now: Date = Date()) async throws -> String {
        #if BANANA_MODULE_WORKOUTS
        guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Body is unavailable for this account.") }
        let calendar = Calendar.app
        let request = try AssistantHealthQuery.Workouts.Request.parse(args, now: now, calendar: calendar)
        await FitnessStore.shared.whenLoaded()
        try Task.checkCancellation()
        let summaries = FitnessStore.shared.summaries
        let health = OccurrenceStore.shared.health
        let healthWorkouts = health?.workouts ?? []
        let hiddenIDs = health?.hiddenWorkoutIDs ?? []
        let merged = WorkoutEntry.merge(summaries: summaries, health: healthWorkouts, hiddenHealthIDs: hiddenIDs)
        let records = merged.map { entry in
            AssistantHealthQuery.Workouts.Record(
                id: entry.id,
                activity: entry.activity,
                start: entry.start,
                durationMinutes: max(0, Int((entry.duration / 60.0).rounded())),
                distanceMeters: entry.distanceMeters,
                energyKcal: entry.health?.energyKcal ?? entry.summary?.totalEnergy,
                avgHeartRate: entry.health?.avgHeartRate ?? entry.summary?.avgHeartRate,
                maxHeartRate: entry.health?.maxHeartRate,
                source: entry.health?.source.isEmpty == false ? entry.health?.source : (entry.summary != nil ? "Banana" : nil)
            )
        }
        let coverageNote: String? = (health == nil && summaries.isEmpty)
            ? "Apple Health workouts aren’t connected or synced to this device yet. Open Workouts to check Health access."
            : nil
        return try AssistantHealthQuery.Workouts.buildJSON(
            records: records,
            request: request,
            coverageNote: coverageNote,
            calendar: calendar
        )
        #else
        throw AssistantFailure(message: "Workouts are not enabled in this build.")
        #endif
    }

    static func readSleepHealth(_ args: [String: Any], now: Date = Date()) async throws -> String {
        #if BANANA_MODULE_WORKOUTS
        guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Body is unavailable for this account.") }
        let calendar = Calendar.app
        let request = try AssistantHealthQuery.SleepAndHealth.Request.parse(args, now: now, calendar: calendar)
        let health = OccurrenceStore.shared.health
        let trends = health?.trends ?? HealthTrends()
        let settings = SmartScheduleStore.shared
        let classified = SleepNights.classified(
            trends.nights,
            labels: settings.nightWakeLabelKinds,
            babyDuty: settings.settings.babyDutyAtNight
        )
        let toSamples: ([MetricPoint]) -> [AssistantHealthQuery.SleepAndHealth.MetricSample] = { points in
            points.map { AssistantHealthQuery.SleepAndHealth.MetricSample(date: $0.date, value: $0.value) }
        }
        let nights = classified.map { night in
            var seen: Set<String> = []
            var reasons: [String] = []
            for wake in night.wakes where wake.kind.gotUp {
                let label = wake.kind.label
                if seen.insert(label).inserted { reasons.append(label) }
            }
            return AssistantHealthQuery.SleepAndHealth.NightRecord(
                nightDate: night.night,
                bedtime: night.bedtime,
                wake: night.wake,
                asleepMinutes: night.asleepMinutes,
                timesUp: night.timesUp,
                wakeReasons: reasons
            )
        }
        let snapshot = AssistantHealthQuery.SleepAndHealth.SnapshotInput(
            nights: nights,
            sleepHours: toSamples(trends.sleepHours),
            restingHR: toSamples(trends.restingHR),
            hrv: toSamples(trends.hrv),
            respiratory: toSamples(trends.respiratory),
            vo2Max: toSamples(trends.vo2Max),
            steps: toSamples(trends.steps),
            activeEnergyKcal: toSamples(trends.activeEnergyKcal),
            exerciseMinutes: toSamples(trends.exerciseMinutes),
            bodyMassKg: toSamples(trends.bodyMassKg),
            bodyFatPercentage: toSamples(trends.bodyFatPercentage),
            walkingHeartRate: toSamples(trends.walkingHeartRate)
        )
        let coverageNote: String? = health == nil
            ? "Health metrics are unavailable until Apple Health is connected on iPhone. Open Review to inspect Health sync."
            : nil
        return try AssistantHealthQuery.SleepAndHealth.buildJSON(
            snapshot: snapshot,
            request: request,
            coverageNote: coverageNote,
            calendar: calendar
        )
        #else
        throw AssistantFailure(message: "Sleep and health metrics are not enabled in this build.")
        #endif
    }

    static func listTasks(_ args: [String: Any], now: Date = Date()) async throws -> String {
        let calendar = Calendar.app
        let request = try AssistantDailyQuery.Tasks.Request.parse(args)
        let store = OccurrenceStore.shared
        await store.recomputeIfStale(reason: "assistant tasks")
        try Task.checkCancellation()
        let records = store.occurrences
            .filter { $0.behavior == .task }
            .map { occ in
                AssistantDailyQuery.Tasks.Record(
                    id: occ.id,
                    title: occ.title,
                    due: occ.instanceDue ?? (occ.overdue ? occ.start : (occ.hasScheduledTime || occ.behavior == .task ? occ.start : nil)),
                    hasTime: occ.hasScheduledTime,
                    completed: occ.completed,
                    overdue: occ.overdue,
                    priority: 0,
                    recurring: occ.isRepeatingTask
                )
            }
        let coverageNote: String? = (!store.remindersAuthorized && !AppSupport.isPiSampleWorkspace && records.isEmpty)
            ? "Apple Reminders access is not granted. Open Plan or Settings to allow Reminders."
            : nil
        return try AssistantDailyQuery.Tasks.buildJSON(
            records: records,
            request: request,
            now: now,
            coverageNote: coverageNote,
            calendar: calendar
        )
    }

    static func readRoutines(_ args: [String: Any], now: Date = Date()) throws -> String {
        let includeDisabled = args["includeDisabled"] as? Bool ?? true
        let store = RoutineStore.shared
        let activePodcastID: UUID? = nil
        let moments = store.moments(now: now, wakeTime: nil, activePodcastID: activePodcastID)
        var statusByID: [UUID: String] = [:]
        var timeByID: [UUID: String] = [:]
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = Calendar.app.timeZone
        timeFormatter.dateFormat = "h:mm a"
        for moment in moments {
            let status: String
            switch moment.status {
            case .active: status = "active"
            case .done: status = "done"
            case .upcoming: status = "upcoming"
            case .manual: status = "manual"
            }
            statusByID[moment.routine.id] = status
            if let time = moment.time { timeByID[moment.routine.id] = timeFormatter.string(from: time) }
        }
        let records = store.routines.map { routine in
            AssistantDailyQuery.Routines.Record(
                name: routine.name,
                enabled: routine.enabled,
                triggerKind: routine.triggerKind.rawValue,
                schedule: timeByID[routine.id] ?? routine.triggerDescription,
                source: routine.sourceLabel,
                durationMinutes: routine.durationMinutes,
                statusToday: statusByID[routine.id]
            )
        }
        return try AssistantDailyQuery.Routines.buildJSON(records: records, includeDisabled: includeDisabled)
    }

    static func readWeather(_ args: [String: Any], now: Date = Date()) throws -> String {
        let calendar = Calendar.app
        let request = try AssistantDailyQuery.Weather.Request.parse(args, now: now, calendar: calendar)
        let weather = WeatherStore.shared
        let (locatedDays, locatedPlace) = weather.located(at: now)
        let dayRecords = locatedDays.map { day in
            AssistantDailyQuery.Weather.DayRecord(
                date: day.date,
                highF: day.highF,
                lowF: day.lowF,
                sunrise: day.sunrise,
                sunset: day.sunset,
                condition: day.condition,
                symbol: day.symbol,
                timeZoneID: day.timeZone.identifier,
                hours: day.hours.map { hour in
                    AssistantDailyQuery.Weather.HourRecord(
                        date: hour.date,
                        hour: hour.hour,
                        tempF: hour.tempF,
                        feelsF: hour.feelsF,
                        precipChance: hour.precip,
                        windMph: hour.windMph,
                        humidity: hour.humidity,
                        condition: hour.condition,
                        symbol: hour.symbol
                    )
                }
            )
        }
        return try AssistantDailyQuery.Weather.buildJSON(
            days: dayRecords,
            placeName: locatedPlace ?? weather.placeName,
            request: request,
            calendar: calendar
        )
    }

    static func readPodcasts(_ args: [String: Any]) async throws -> String {
        #if BANANA_MODULE_PODCASTS
        let library = WakeCoordinator.shared.library
        await library.whenLoaded()
        try Task.checkCancellation()
        let query = args["query"] as? String
        let filter = args["filter"] as? String
        let limit = args["limit"] as? Int
        let shows = library.podcasts.map { podcast -> AssistantDailyQuery.Podcasts.ShowRecord in
            let page = (try? podcast.episodePage(offset: 0, limit: 3)) ?? []
            var inProgress: AssistantDailyQuery.Podcasts.EpisodeSummary? = nil
            let latest: [AssistantDailyQuery.Podcasts.EpisodeSummary] = page.map { episode in
                let progress = library.progressValue(episodeID: episode.id)
                let durationMinutes = episode.duration.map { max(1, Int(($0 / 60.0).rounded())) }
                let progressMinutes = progress.map { max(0, Int(($0.position / 60.0).rounded())) }
                let completed = progress?.completed ?? podcast.completed.contains(episode.id)
                let summary = AssistantDailyQuery.Podcasts.EpisodeSummary(
                    title: episode.title,
                    publishedAt: episode.pubDate,
                    durationMinutes: durationMinutes,
                    progressMinutes: progressMinutes,
                    completed: completed,
                    hasTranscript: !episode.availableTranscriptSources.isEmpty
                )
                if inProgress == nil && !completed && (progress?.position ?? 0) > 5 {
                    inProgress = summary
                }
                return summary
            }
            if inProgress == nil {
                for (episodeID, pos) in podcast.positions where pos > 5 && !podcast.completed.contains(episodeID) {
                    if let episode = podcast.episode(episodeID) {
                        inProgress = AssistantDailyQuery.Podcasts.EpisodeSummary(
                            title: episode.title,
                            publishedAt: episode.pubDate,
                            durationMinutes: episode.duration.map { max(1, Int(($0 / 60.0).rounded())) },
                            progressMinutes: max(0, Int((pos / 60.0).rounded())),
                            completed: false,
                            hasTranscript: !episode.availableTranscriptSources.isEmpty
                        )
                        break
                    }
                }
            }
            return AssistantDailyQuery.Podcasts.ShowRecord(
                title: podcast.title,
                author: podcast.author,
                episodeCount: podcast.episodeCount,
                latestEpisodeDate: podcast.latestEpisodeDate,
                speed: podcast.speed,
                inProgressEpisode: inProgress,
                latestEpisodes: latest
            )
        }
        return try AssistantDailyQuery.Podcasts.buildJSON(
            shows: shows,
            query: query,
            filter: filter,
            limit: limit
        )
        #else
        throw AssistantFailure(message: "Podcasts are not enabled in this build.")
        #endif
    }

    #if BANANA_MODULE_NOTES
    static func noteSummaryPayload(_ note: VoiceNote) -> [String: Any] {
        let rawText = note.transcript ?? ""
        let speakerCount = Set(note.timedWords?.compactMap(\.speaker) ?? []).count
        var entry: [String: Any] = [
            "id": note.id.uuidString,
            "kind": note.kind.rawValue,
            "text": String(rawText.prefix(280)),
            "truncated": rawText.count > 280,
            "createdAt": note.createdAt.ISO8601Format(),
            "hasTimedTranscript": !(note.timedWords?.isEmpty ?? true),
            "speakerCount": speakerCount,
            "hasSummary": note.summary != nil,
        ]
        if let eventID = note.context?.eventID { entry["eventId"] = eventID }
        if let eventTitle = note.context?.eventTitle { entry["eventTitle"] = eventTitle }
        if let eventStart = note.context?.eventStart { entry["eventStart"] = eventStart.ISO8601Format() }
        if let userNotes = note.userNotes, !userNotes.isEmpty {
            entry["userNotesPreview"] = String(userNotes.prefix(160))
        }
        return entry
    }

    static func noteDetailPayload(_ note: VoiceNote, offset: Int = 0, limit: Int = 40) -> [String: Any] {
        let text = note.transcript ?? ""
        var payload: [String: Any] = [
            "id": note.id.uuidString,
            "kind": note.kind.rawValue,
            "createdAt": note.createdAt.ISO8601Format(),
            "text": String(text.prefix(2400)),
            "truncated": text.count > 2400,
        ]
        if let title = note.context?.eventTitle { payload["eventTitle"] = title }
        if let eventID = note.context?.eventID { payload["eventId"] = eventID }
        if let eventStart = note.context?.eventStart { payload["eventStart"] = eventStart.ISO8601Format() }
        if let attendees = note.context?.attendees, !attendees.isEmpty { payload["attendees"] = attendees }
        if let userNotes = note.userNotes, !userNotes.isEmpty { payload["userNotes"] = userNotes }
        if let speakerNames = note.speakerNames, !speakerNames.isEmpty {
            payload["speakerNames"] = Dictionary(uniqueKeysWithValues: speakerNames.map { (String($0.key), $0.value) })
        }
        if let summary = note.summary {
            func encodeItems(_ items: [GroundedItem]) -> [[String: Any]] {
                items.map { item in
                    var dict: [String: Any] = ["text": item.text]
                    if let speaker = item.speaker { dict["speaker"] = speaker }
                    if let timestamp = item.timestamp { dict["second"] = Int(timestamp.rounded(.down)) }
                    return dict
                }
            }
            payload["summary"] = [
                "overview": summary.overview,
                "decisions": encodeItems(summary.decisions),
                "commitments": encodeItems(summary.commitments),
                "actionItems": encodeItems(summary.actionItems),
            ] as [String: Any]
        }
        let allTurns = note.speakerTurns()
        if !allTurns.isEmpty {
            let safeOffset = max(0, min(offset, allTurns.count))
            let slice = Array(allTurns.dropFirst(safeOffset).prefix(max(1, limit)))
            payload["turns"] = slice.map { [$0.second, $0.speaker, $0.text] as [Any] }
            payload["totalTurns"] = allTurns.count
            payload["turnOffset"] = safeOffset
            payload["hasMoreTurns"] = safeOffset + slice.count < allTurns.count
        }
        return payload
    }
    #endif

    static func readPodcastTranscript(_ args: [String: Any]) async throws -> String {
        #if BANANA_MODULE_PODCASTS
        let requestedID = (args["episodeId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let podcastFilter = ((args["podcast"] as? String) ?? (args["show"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = min(60, max(1, args["limit"] as? Int ?? 35))

        let library = WakeCoordinator.shared.library
        await library.whenLoaded()
        let podcasts = await MainActor.run { library.podcasts }
        var candidates: [(podcast: Podcast, episode: Episode)] = []
        for podcast in podcasts {
            if !podcastFilter.isEmpty && !podcast.title.localizedCaseInsensitiveContains(podcastFilter) {
                continue
            }
            let episodes = (try? podcast.episodePage(offset: 0, limit: 150)) ?? podcast.episodes
            for episode in episodes where TranscriptStore.shared.has(episode.id) {
                candidates.append((podcast, episode))
            }
        }

        var selected: (podcast: Podcast, episode: Episode, transcript: Transcript)?
        var listedMatches: [[String: Any]] = []

        if !requestedID.isEmpty, let direct = candidates.first(where: { $0.episode.id == requestedID }) {
            if let transcript = await TranscriptStore.shared.transcriptAsync(for: direct.episode.id) {
                selected = (direct.podcast, direct.episode, transcript)
            }
        } else if !query.isEmpty {
            let titleHits = candidates.filter {
                $0.episode.title.localizedCaseInsensitiveContains(query)
                    || $0.podcast.title.localizedCaseInsensitiveContains(query)
            }
            let pool = titleHits.isEmpty ? Array(candidates.prefix(20)) : titleHits
            let terms = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 }
            for item in pool {
                guard let transcript = await TranscriptStore.shared.transcriptAsync(for: item.episode.id) else { continue }
                let fullText = transcript.words.map(\.text).joined(separator: " ").lowercased()
                let titleMatch = item.episode.title.localizedCaseInsensitiveContains(query)
                    || item.podcast.title.localizedCaseInsensitiveContains(query)
                let contentMatch = !terms.isEmpty && terms.contains(where: { fullText.contains($0) })
                if titleMatch || contentMatch {
                    var info: [String: Any] = [
                        "episodeId": item.episode.id,
                        "episodeTitle": item.episode.title,
                        "podcastTitle": item.podcast.title,
                    ]
                    if let date = item.episode.pubDate { info["pubDate"] = date.ISO8601Format() }
                    listedMatches.append(info)
                    if selected == nil {
                        selected = (item.podcast, item.episode, transcript)
                    }
                }
            }
        } else {
            for item in candidates.prefix(10) {
                var info: [String: Any] = [
                    "episodeId": item.episode.id,
                    "episodeTitle": item.episode.title,
                    "podcastTitle": item.podcast.title,
                ]
                if let date = item.episode.pubDate { info["pubDate"] = date.ISO8601Format() }
                listedMatches.append(info)
            }
            if candidates.count == 1, let only = candidates.first,
               let transcript = await TranscriptStore.shared.transcriptAsync(for: only.episode.id) {
                selected = (only.podcast, only.episode, transcript)
            }
        }

        guard let match = selected else {
            let emptyPayload: [String: Any] = [
                "found": false,
                "episodes": listedMatches,
                "segments": [] as [[Any]],
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: emptyPayload, options: [.sortedKeys]), as: UTF8.self)
        }

        let phrases = Phrase.segment(match.transcript.words)
        let labels = match.transcript.speakerLabels
        var turns: [(second: Int, speaker: String, text: String)] = []
        var activeSpeaker: String?
        var activeStart = 0
        var buffer = ""
        for phrase in phrases {
            let line = match.transcript.words[phrase.range].map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let speaker = phrase.speaker.map { labels[$0] ?? "Speaker \($0 + 1)" } ?? ""
            let second = Int(phrase.start.rounded(.down))
            if let current = activeSpeaker, !phrase.startsTurn, current == speaker, buffer.count < 260 {
                buffer += (buffer.isEmpty ? "" : " ") + line
            } else {
                if let current = activeSpeaker, !buffer.isEmpty {
                    turns.append((activeStart, current, buffer))
                }
                activeSpeaker = speaker
                activeStart = second
                buffer = line
            }
        }
        if let current = activeSpeaker, !buffer.isEmpty {
            turns.append((activeStart, current, buffer))
        }

        let terms = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 }
        let matchedIndices = terms.isEmpty ? [] : turns.indices.filter { index in
            let lowered = turns[index].text.lowercased()
            return terms.contains(where: { lowered.contains($0) })
        }

        let windowTurns: ArraySlice<(second: Int, speaker: String, text: String)>
        let effectiveOffset: Int
        let hasMore: Bool
        if !matchedIndices.isEmpty && args["offset"] == nil {
            var included = Set<Int>()
            for idx in matchedIndices {
                for around in max(0, idx - 1)...min(turns.count - 1, idx + 1) {
                    included.insert(around)
                }
            }
            let sorted = included.sorted().prefix(limit).map { turns[$0] }
            windowTurns = ArraySlice(sorted)
            effectiveOffset = 0
            hasMore = included.count > limit
        } else {
            effectiveOffset = min(offset, turns.count)
            windowTurns = turns.dropFirst(effectiveOffset).prefix(limit)
            hasMore = effectiveOffset + windowTurns.count < turns.count
        }

        var payload: [String: Any] = [
            "found": true,
            "episodeId": match.episode.id,
            "episodeTitle": match.episode.title,
            "podcastTitle": match.podcast.title,
            "totalTurns": turns.count,
            "offset": effectiveOffset,
            "hasMore": hasMore,
            "segments": windowTurns.map { [$0.second, $0.speaker, $0.text] as [Any] },
        ]
        if listedMatches.count > 1 { payload["episodes"] = listedMatches }
        return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        #else
        throw AssistantFailure(message: "Podcasts are unavailable in this build.")
        #endif
    }

    static func searchContacts(_ args: [String: Any]) async throws -> String {
        let request = try AssistantContactQuery.Request.parse(args)
        let picks = GuestPicks.picks(for: request.query)
        let guestPeople = await GuestSources.people()
        try Task.checkCancellation()

        var candidates = guestPeople.map { person in
            AssistantContactQuery.Candidate(
                name: person.name,
                email: person.email,
                source: person.inContacts ? "contacts" : "calendar",
                metCount: person.met,
                lastSeen: person.lastMet,
                isPreferredPick: (picks[person.email.lowercased()] ?? 0) > 0
            )
        }

        #if !BANANA_PUBLIC
        if ModuleStore.shared.includes(.email),
           FeatureAccessStore.shared.mailContext != nil,
           let session = await MailApplication.shared.readySession(),
           let mailSource = session.source.liveMailSource {
            let mailPeople = await mailSource.people(matching: request.query, limit: 15)
            try Task.checkCancellation()
            for person in mailPeople where !person.isMe {
                candidates.append(AssistantContactQuery.Candidate(
                    name: person.name,
                    email: person.address,
                    source: "mail",
                    metCount: person.isKnown ? 1 : 0,
                    lastSeen: nil,
                    isPreferredPick: (picks[person.address.lowercased()] ?? 0) > 0
                ))
            }
        }
        #endif

        let ranked = AssistantContactQuery.rankAndDedupe(
            query: request.query,
            candidates: candidates,
            limit: request.limit
        )
        let formatted: [[String: Any]] = ranked.map { candidate in
            var entry: [String: Any] = [
                "email": candidate.email,
                "source": candidate.source,
                "metCount": candidate.metCount,
            ]
            if let name = candidate.name { entry["name"] = name }
            return entry
        }
        var payload: [String: Any] = [
            "contacts": formatted,
            "returnedCount": formatted.count,
            "contactsAuthorized": GuestSources.contactsAllowed,
        ]
        if formatted.isEmpty && !GuestSources.contactsAllowed {
            payload["note"] = "Apple Contacts access has not been granted yet; only calendar and mail correspondents were searched."
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
    }

    static func readBookingLink(_ args: [String: Any]) async throws -> String {
        let includeTypes = args["includeTypes"] as? Bool ?? true
        let booking = BookingCenter.shared
        let typeStore = BookingTypeStore.shared
        let available = booking.isAvailable
        let confirmedLink = booking.link?.absoluteString
        let effectiveURL = booking.shareURL?.absoluteString
        let handle = booking.state.handle
        let hasConfirmedLink = confirmedLink != nil

        var typeEntries: [[String: Any]] = []
        if includeTypes {
            let serviceLinksBySlug = Dictionary(uniqueKeysWithValues: booking.state.types.map { ($0.slug, $0) })
            if !typeStore.types.isEmpty {
                for entry in typeStore.types {
                    let remote = serviceLinksBySlug[entry.type.slug]
                    let urlString: String?
                    if let remoteURL = remote?.link.absoluteString {
                        urlString = remoteURL
                    } else if let handle, let baseLink = BookingHandle.link(base: booking.site, handle: handle) {
                        urlString = baseLink.appending(path: entry.type.slug).absoluteString
                    } else {
                        urlString = nil
                    }
                    var item: [String: Any] = [
                        "title": entry.type.title,
                        "slug": entry.type.slug,
                        "durationMinutes": entry.type.minutes,
                        "active": entry.type.active,
                    ]
                    if let urlString { item["url"] = urlString }
                    typeEntries.append(item)
                }
            } else {
                for remote in booking.state.types {
                    typeEntries.append([
                        "title": remote.title,
                        "slug": remote.slug,
                        "active": remote.active,
                        "url": remote.link.absoluteString,
                    ])
                }
            }
        }

        var payload: [String: Any] = [
            "available": available,
            "hasConfirmedLink": hasConfirmedLink,
            "canShare": booking.canShare,
            "bookingTypes": typeEntries,
        ]
        if let handle, !handle.isEmpty { payload["handle"] = handle }
        if let bookingURL = confirmedLink ?? effectiveURL { payload["bookingURL"] = bookingURL }
        if !available {
            payload["note"] = "Booking requires signing in to a Banana account in Settings."
        } else if !hasConfirmedLink {
            payload["note"] = "No booking link handle has been claimed yet; claim one in Settings > Booking."
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
    }

    #if !BANANA_PUBLIC
    private static let personalContextRefreshIntervalMillis: Int64 = 6 * 3_600 * 1_000

    static func activePersonalContextAccount(requested: String? = nil) -> String? {
        let connected = GoogleCalendarService.shared.accounts
            .map { PersonalContextStore.normalizeAccount($0.email) }
            .filter { !$0.isEmpty }
        guard !connected.isEmpty else { return nil }
        if let raw = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let normalized = PersonalContextStore.normalizeAccount(raw)
            return connected.contains(normalized) ? normalized : nil
        }
        if let primary = GoogleCalendarService.shared.accountEmail {
            let normalizedPrimary = PersonalContextStore.normalizeAccount(primary)
            if connected.contains(normalizedPrimary) { return normalizedPrimary }
        }
        return connected.first
    }

    @discardableResult
    static func buildAndSavePersonalContextProfile(
        account: String,
        now: Date = Date(),
        store: PersonalContextStore = .shared
    ) async -> PersonalContextProfile {
        let normalized = PersonalContextStore.normalizeAccount(account)
        let settings = SmartScheduleStore.shared.settings
        let tzIdentifier = Calendar.app.timeZone.identifier
        let schedule = PersonalContextScheduleInput(
            timeZoneIdentifier: tzIdentifier,
            defaultWakeMinutes: settings.defaultWakeMinutes,
            prepBufferMinutes: settings.prepBufferMinutes,
            weekendMode: settings.weekendMode.rawValue,
            weekStartWeekday: settings.weekStartWeekday,
            reserveTaskTime: settings.reserveTaskTime
        )
        let routines = RoutineStore.shared.routines.map { routine in
            PersonalContextRoutineInput(
                name: routine.name,
                schedule: routine.triggerDescription,
                triggerKind: routine.triggerKind.rawValue,
                durationMinutes: routine.durationMinutes,
                enabled: routine.enabled
            )
        }
        let calendars = GoogleCalendarService.shared.calendars
            .filter { PersonalContextStore.normalizeAccount($0.accountEmail) == normalized && !$0.isDeleted && !$0.isHidden }
            .map { (id: $0.id, title: $0.displayTitle) }
        let existingPreferences = store.load(account: normalized)?.preferences ?? []
        let cacheDirectory = GoogleEventDiskCache.directory

        let profile = await Task.detached(priority: .utility) {
            var inputs: [PersonalContextEventInput] = []
            var seen = Set<String>()
            let fractionalISO = ISO8601DateFormatter()
            fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let standardISO = ISO8601DateFormatter()
            standardISO.formatOptions = [.withInternetDateTime]
            let dayFormatter = DateFormatter()
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.calendar = Calendar(identifier: .gregorian)
            dayFormatter.timeZone = TimeZone(identifier: tzIdentifier) ?? .current
            dayFormatter.dateFormat = "yyyy-MM-dd"

            func parseDate(_ edge: GoogleEvent.EventDate?) -> (date: Date?, isAllDay: Bool) {
                if let dt = edge?.dateTime {
                    return (fractionalISO.date(from: dt) ?? standardISO.date(from: dt), false)
                }
                if let d = edge?.date {
                    return (dayFormatter.date(from: d), true)
                }
                return (nil, false)
            }

            for cal in calendars {
                guard let snapshot = GoogleEventDiskCache.load(calendarID: cal.id, in: cacheDirectory) else { continue }
                for event in snapshot.events where event.status != "cancelled" {
                    let eventKey = (event.iCalUID ?? event.id ?? UUID().uuidString) + "|" + (event.start?.dateTime ?? event.start?.date ?? "")
                    guard seen.insert(eventKey).inserted else { continue }
                    let parsedStart = parseDate(event.start)
                    let parsedEnd = parseDate(event.end)
                    guard let start = parsedStart.date else { continue }
                    let isAllDay = parsedStart.isAllDay || parsedEnd.isAllDay
                    let end = parsedEnd.date ?? start.addingTimeInterval(isAllDay ? 86_400 : 3_600)
                    let attendees = (event.attendees ?? []).compactMap { att -> PersonalContextAttendeeInput? in
                        guard let email = att.email else { return nil }
                        return PersonalContextAttendeeInput(
                            email: email,
                            displayName: att.displayName,
                            isSelf: att.selfAttendee == true
                        )
                    }
                    let isRecurring = !(event.recurrence ?? []).isEmpty || event.recurringEventId != nil
                    inputs.append(PersonalContextEventInput(
                        title: event.summary ?? "",
                        calendarTitle: cal.title,
                        start: start,
                        end: end,
                        isAllDay: isAllDay,
                        isRecurring: isRecurring,
                        recurrenceHint: event.recurrence?.first,
                        attendees: attendees
                    ))
                }
            }

            return PersonalContextProfile.build(
                account: normalized,
                schedule: schedule,
                events: inputs,
                routines: routines,
                existingPreferences: existingPreferences,
                now: now
            )
        }.value

        try? store.save(profile)
        return profile
    }

    static func refreshPersonalContextIfNeeded(now: Date = Date(), store: PersonalContextStore = .shared) async {
        guard let account = activePersonalContextAccount() else { return }
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        if let cached = store.load(account: account),
           nowMillis >= cached.updatedAtMillis,
           nowMillis - cached.updatedAtMillis < personalContextRefreshIntervalMillis {
            return
        }
        _ = await buildAndSavePersonalContextProfile(account: account, now: now, store: store)
    }

    static func readPersonalContext(_ args: [String: Any], now: Date = Date(), store: PersonalContextStore = .shared) async throws -> String {
        let section = args["section"] as? String
        let requestedAccount = args["account"] as? String
        let refresh = args["refresh"] as? Bool ?? false
        let targetAccount: String
        if let raw = requestedAccount?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let matched = activePersonalContextAccount(requested: raw) else {
                throw AssistantFailure(message: "That account is not connected in Banana.")
            }
            targetAccount = matched
        } else if let active = activePersonalContextAccount() {
            targetAccount = active
        } else {
            let payload: [String: Any] = [
                "available": false,
                "groundingNote": PersonalContextProfile.groundingBoundaryLine,
                "note": "Connect a Google account in Settings to build a local personal context profile.",
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }

        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        let profile: PersonalContextProfile
        if !refresh,
           let cached = store.load(account: targetAccount),
           nowMillis >= cached.updatedAtMillis,
           nowMillis - cached.updatedAtMillis < personalContextRefreshIntervalMillis {
            profile = cached
        } else {
            profile = await buildAndSavePersonalContextProfile(account: targetAccount, now: now, store: store)
        }
        try Task.checkCancellation()
        do {
            return try profile.inspectableJSON(section: section)
        } catch let error as PersonalContextError {
            throw AssistantFailure(message: error.localizedDescription)
        }
    }
    #endif
}

#endif
