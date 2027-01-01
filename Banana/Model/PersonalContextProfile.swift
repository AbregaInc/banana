#if !BANANA_PUBLIC
import CryptoKit
import Foundation

struct PersonalContextScheduleInput: Equatable, Sendable {
    var timeZoneIdentifier: String
    var defaultWakeMinutes: Int
    var prepBufferMinutes: Int
    var weekendMode: String
    var weekStartWeekday: Int
    var reserveTaskTime: Bool
}

struct PersonalContextAttendeeInput: Equatable, Sendable {
    var email: String
    var displayName: String?
    var isSelf: Bool
}

struct PersonalContextEventInput: Equatable, Sendable {
    var title: String
    var calendarTitle: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var isRecurring: Bool
    var recurrenceHint: String?
    var attendees: [PersonalContextAttendeeInput]
    var isOrganizedBySelf: Bool = true
}

struct PersonalContextRoutineInput: Equatable, Sendable {
    var name: String
    var schedule: String
    var triggerKind: String
    var durationMinutes: Int
    var enabled: Bool
}

struct WorkingHoursProfile: Codable, Equatable, Sendable {
    var timeZoneIdentifier: String
    var typicalStartHour: Int
    var typicalStartMinute: Int
    var typicalEndHour: Int
    var typicalEndMinute: Int
    var defaultWakeMinutes: Int
    var prepBufferMinutes: Int
    var weekendMode: String
    var weekStartWeekday: Int
    var reserveTaskTime: Bool
    var sampleWeekdayCount: Int
}

struct CalendarHabitsProfile: Codable, Equatable, Sendable {
    var medianMeetingMinutes: Int
    var avgWeekdayMeetings: Double
    var busiestWeekday: String?
    var lightestWeekday: String?
    var morningMeetingShare: Double
    var weekendEventShare: Double
    var timedEventCount: Int
}

struct ContactRelationship: Codable, Equatable, Sendable {
    var email: String
    var name: String?
    var interactionCount: Int
    var lastInteractionDay: String
    var contextLabel: String?
    var recencyScore: Double
}

struct RecurringWorkflow: Codable, Equatable, Sendable {
    var title: String
    var source: String
    var cadence: String
    var typicalTime: String?
    var durationMinutes: Int?
    var calendarTitle: String?
    var occurrenceCount: Int
}

struct UserPreferenceNote: Codable, Equatable, Sendable {
    var id: String
    var category: String
    var text: String
    var updatedAtMillis: Int64
}

enum PersonalContextError: LocalizedError, Equatable {
    case invalidSection(String)
    case invalidAccount
    case emptyPreference

    var errorDescription: String? {
        switch self {
        case .invalidSection(let section):
            return "Unknown personal context section “\(section)”."
        case .invalidAccount:
            return "A valid account address is required for personal context."
        case .emptyPreference:
            return "Preference text cannot be empty."
        }
    }
}

struct PersonalContextProfile: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maxContacts = 12
    static let maxWorkflows = 10
    static let maxPreferences = 20
    static let compactPromptCharLimit = 550
    static let fullPromptCharLimit = 1200
    static let groundingBoundaryLine =
        "Personal habits and preferences only — always check live calendar, mail, and tasks tools for facts and availability."

    var schemaVersion: Int
    var account: String
    var updatedAtMillis: Int64
    var workingHours: WorkingHoursProfile
    var calendarHabits: CalendarHabitsProfile
    var frequentContacts: [ContactRelationship]
    var recurringWorkflows: [RecurringWorkflow]
    var preferences: [UserPreferenceNote]

    static func empty(
        account: String,
        timeZoneIdentifier: String = Calendar.current.timeZone.identifier,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> PersonalContextProfile {
        PersonalContextProfile(
            schemaVersion: currentSchemaVersion,
            account: PersonalContextStore.normalizeAccount(account),
            updatedAtMillis: nowMillis,
            workingHours: WorkingHoursProfile(
                timeZoneIdentifier: timeZoneIdentifier,
                typicalStartHour: 9,
                typicalStartMinute: 0,
                typicalEndHour: 17,
                typicalEndMinute: 0,
                defaultWakeMinutes: 6 * 60 + 30,
                prepBufferMinutes: 60,
                weekendMode: "hold",
                weekStartWeekday: 2,
                reserveTaskTime: true,
                sampleWeekdayCount: 0
            ),
            calendarHabits: CalendarHabitsProfile(
                medianMeetingMinutes: 30,
                avgWeekdayMeetings: 0,
                busiestWeekday: nil,
                lightestWeekday: nil,
                morningMeetingShare: 0,
                weekendEventShare: 0,
                timedEventCount: 0
            ),
            frequentContacts: [],
            recurringWorkflows: [],
            preferences: []
        )
    }

    static func build(
        account: String,
        schedule: PersonalContextScheduleInput,
        events: [PersonalContextEventInput],
        routines: [PersonalContextRoutineInput],
        existingPreferences: [UserPreferenceNote] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PersonalContextProfile {
        let normalizedAccount = PersonalContextStore.normalizeAccount(account)
        let resolvedZone = TimeZone(identifier: schedule.timeZoneIdentifier) ?? calendar.timeZone
        var cal = calendar
        cal.timeZone = resolvedZone
        cal.firstWeekday = max(1, min(7, schedule.weekStartWeekday))

        let windowStart = now.addingTimeInterval(-90 * 86_400)
        let windowEnd = now.addingTimeInterval(30 * 86_400)
        let contactStart = now.addingTimeInterval(-180 * 86_400)

        let windowEvents = events.filter { $0.end > $0.start && $0.start >= windowStart && $0.start <= windowEnd }
        let contactEvents = events.filter { $0.end > $0.start && $0.start >= contactStart && $0.start <= windowEnd }

        let workingHours = buildWorkingHours(
            events: windowEvents,
            schedule: schedule,
            calendar: cal,
            timeZone: resolvedZone
        )
        let calendarHabits = buildCalendarHabits(events: windowEvents, calendar: cal)
        let contacts = buildFrequentContacts(
            events: contactEvents,
            ownerAccount: normalizedAccount,
            now: now,
            calendar: cal,
            timeZone: resolvedZone
        )
        let workflows = buildRecurringWorkflows(
            events: windowEvents,
            routines: routines,
            calendar: cal,
            timeZone: resolvedZone
        )
        let sanitizedPrefs = normalizePreferences(existingPreferences)

        return PersonalContextProfile(
            schemaVersion: currentSchemaVersion,
            account: normalizedAccount,
            updatedAtMillis: Int64(now.timeIntervalSince1970 * 1_000),
            workingHours: workingHours,
            calendarHabits: calendarHabits,
            frequentContacts: contacts,
            recurringWorkflows: workflows,
            preferences: sanitizedPrefs
        )
    }

    func promptGuidance(compact: Bool = true) -> String {
        let limit = compact ? Self.compactPromptCharLimit : Self.fullPromptCharLimit
        var lines: [String] = [Self.groundingBoundaryLine]

        let startStr = Self.formatClock(hour: workingHours.typicalStartHour, minute: workingHours.typicalStartMinute)
        let endStr = Self.formatClock(hour: workingHours.typicalEndHour, minute: workingHours.typicalEndMinute)
        lines.append("Working hours (\(Self.sanitizePromptText(workingHours.timeZoneIdentifier))): \(startStr)-\(endStr), prep \(workingHours.prepBufferMinutes)m, weekend \(Self.sanitizePromptText(workingHours.weekendMode))")

        var habitBits: [String] = ["median meeting \(calendarHabits.medianMeetingMinutes)m"]
        if let busiest = calendarHabits.busiestWeekday, !busiest.isEmpty {
            habitBits.append("busiest \(Self.sanitizePromptText(busiest))")
        }
        if let lightest = calendarHabits.lightestWeekday, !lightest.isEmpty {
            habitBits.append("lightest \(Self.sanitizePromptText(lightest))")
        }
        if calendarHabits.timedEventCount > 0 {
            let morningPct = Int((calendarHabits.morningMeetingShare * 100).rounded())
            habitBits.append("morning \(morningPct)%")
        }
        lines.append("Calendar habits: " + habitBits.joined(separator: ", "))

        let contactCap = compact ? 4 : 8
        let contactItems = frequentContacts.prefix(contactCap).map { contact in
            if let name = contact.name, !name.isEmpty {
                return "\(Self.sanitizePromptText(name)) <\(Self.sanitizePromptText(contact.email))>"
            }
            return Self.sanitizePromptText(contact.email)
        }.filter { !$0.isEmpty }
        if !contactItems.isEmpty {
            lines.append("Frequent contacts: " + contactItems.joined(separator: "; "))
        }

        let workflowCap = compact ? 4 : 8
        let workflowItems = recurringWorkflows.prefix(workflowCap).map { wf in
            let timeSuffix = wf.typicalTime.map { " @ \($0)" } ?? ""
            return "\(Self.sanitizePromptText(wf.title)) (\(Self.sanitizePromptText(wf.cadence))\(timeSuffix))"
        }.filter { !$0.isEmpty }
        if !workflowItems.isEmpty {
            lines.append("Recurring workflows: " + workflowItems.joined(separator: "; "))
        }

        let prefCap = compact ? 4 : 10
        let prefItems = preferences.prefix(prefCap).map { pref in
            let body = Self.sanitizePromptText(pref.text)
            let cat = Self.sanitizePromptText(pref.category)
            return cat.isEmpty ? body : "[\(cat)] \(body)"
        }.filter { !$0.isEmpty }
        if !prefItems.isEmpty {
            lines.append("Preferences: " + prefItems.joined(separator: "; "))
        }

        var output = lines[0]
        for line in lines.dropFirst() {
            let candidate = output + "\n" + line
            if candidate.count <= limit {
                output = candidate
            } else {
                let remaining = limit - output.count - 1
                if remaining >= 24 {
                    let prefixLen = remaining - 3
                    output += "\n" + String(line.prefix(prefixLen)) + "..."
                }
                break
            }
        }
        if output.count > limit {
            return String(output.prefix(limit))
        }
        return output
    }

    func inspectableJSON(section: String? = nil) throws -> String {
        let normalizedSection = (section ?? "all")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let selectedSection = normalizedSection.isEmpty ? "all" : normalizedSection

        struct FullPayload: Encodable {
            let schemaVersion: Int
            let account: String
            let updatedAtMillis: Int64
            let groundingNote: String
            let workingHours: WorkingHoursProfile
            let calendarHabits: CalendarHabitsProfile
            let frequentContacts: [ContactRelationship]
            let recurringWorkflows: [RecurringWorkflow]
            let preferences: [UserPreferenceNote]
        }
        struct SectionPayload<T: Encodable>: Encodable {
            let schemaVersion: Int
            let account: String
            let updatedAtMillis: Int64
            let groundingNote: String
            let section: String
            let data: T
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payloadData: Data

        switch selectedSection {
        case "all":
            payloadData = try encoder.encode(FullPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                workingHours: workingHours,
                calendarHabits: calendarHabits,
                frequentContacts: frequentContacts,
                recurringWorkflows: recurringWorkflows,
                preferences: preferences
            ))
        case "working_hours":
            payloadData = try encoder.encode(SectionPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                section: selectedSection,
                data: workingHours
            ))
        case "calendar_habits":
            payloadData = try encoder.encode(SectionPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                section: selectedSection,
                data: calendarHabits
            ))
        case "contacts":
            payloadData = try encoder.encode(SectionPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                section: selectedSection,
                data: frequentContacts
            ))
        case "workflows":
            payloadData = try encoder.encode(SectionPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                section: selectedSection,
                data: recurringWorkflows
            ))
        case "preferences":
            payloadData = try encoder.encode(SectionPayload(
                schemaVersion: schemaVersion,
                account: account,
                updatedAtMillis: updatedAtMillis,
                groundingNote: Self.groundingBoundaryLine,
                section: selectedSection,
                data: preferences
            ))
        default:
            throw PersonalContextError.invalidSection(selectedSection)
        }

        return String(decoding: payloadData, as: UTF8.self)
    }

    private static func buildWorkingHours(
        events: [PersonalContextEventInput],
        schedule: PersonalContextScheduleInput,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> WorkingHoursProfile {
        var earliestByDay: [String: Int] = [:]
        var latestByDay: [String: Int] = [:]
        let dayFormatter = makeDayFormatter(timeZone: timeZone)

        for event in events where !event.isAllDay && !calendar.isDateInWeekend(event.start) {
            let dayKey = dayFormatter.string(from: event.start)
            let startComps = calendar.dateComponents([.hour, .minute], from: event.start)
            let startMins = max(0, min(23 * 60 + 59, (startComps.hour ?? 9) * 60 + (startComps.minute ?? 0)))

            let sameDay = calendar.isDate(event.end, inSameDayAs: event.start)
            let endMins: Int
            if sameDay {
                let endComps = calendar.dateComponents([.hour, .minute], from: event.end)
                endMins = max(startMins, min(23 * 60 + 59, (endComps.hour ?? 17) * 60 + (endComps.minute ?? 0)))
            } else {
                endMins = 23 * 60 + 59
            }

            if let existing = earliestByDay[dayKey] {
                earliestByDay[dayKey] = min(existing, startMins)
            } else {
                earliestByDay[dayKey] = startMins
            }
            if let existing = latestByDay[dayKey] {
                latestByDay[dayKey] = max(existing, endMins)
            } else {
                latestByDay[dayKey] = endMins
            }
        }

        let dayStarts = earliestByDay.values.sorted()
        let dayEnds = latestByDay.values.sorted()
        let startMins: Int
        let endMins: Int
        if dayStarts.count >= 2 && dayEnds.count >= 2 {
            let medStart = max(5 * 60, min(14 * 60, integerMedian(dayStarts) ?? 9 * 60))
            let medEnd = max(medStart + 60, min(23 * 60, integerMedian(dayEnds) ?? 17 * 60))
            startMins = medStart
            endMins = medEnd
        } else {
            startMins = 9 * 60
            endMins = 17 * 60
        }

        return WorkingHoursProfile(
            timeZoneIdentifier: timeZone.identifier,
            typicalStartHour: startMins / 60,
            typicalStartMinute: startMins % 60,
            typicalEndHour: endMins / 60,
            typicalEndMinute: endMins % 60,
            defaultWakeMinutes: schedule.defaultWakeMinutes,
            prepBufferMinutes: schedule.prepBufferMinutes,
            weekendMode: schedule.weekendMode,
            weekStartWeekday: schedule.weekStartWeekday,
            reserveTaskTime: schedule.reserveTaskTime,
            sampleWeekdayCount: dayStarts.count
        )
    }

    private static func buildCalendarHabits(
        events: [PersonalContextEventInput],
        calendar: Calendar
    ) -> CalendarHabitsProfile {
        let timed = events.filter { !$0.isAllDay && $0.end > $0.start }
        let durations = timed
            .map { max(1, Int(($0.end.timeIntervalSince($0.start) / 60.0).rounded())) }
            .sorted()
        let medianMinutes = integerMedian(durations) ?? 30

        let dayFormatter = makeDayFormatter(timeZone: calendar.timeZone)
        var weekdayCounts: [Int: Int] = [:]
        var activeWeekdayKeys = Set<String>()
        var morningCount = 0
        var weekdayTimedCount = 0

        for event in timed {
            let weekday = calendar.component(.weekday, from: event.start)
            let hour = calendar.component(.hour, from: event.start)
            if hour < 12 { morningCount += 1 }
            if !calendar.isDateInWeekend(event.start) {
                weekdayTimedCount += 1
                weekdayCounts[weekday, default: 0] += 1
                activeWeekdayKeys.insert(dayFormatter.string(from: event.start))
            }
        }

        let weekendCount = events.filter { calendar.isDateInWeekend($0.start) }.count
        let avgWeekday = activeWeekdayKeys.isEmpty
            ? 0.0
            : roundTwoDecimals(Double(weekdayTimedCount) / Double(activeWeekdayKeys.count))
        let morningShare = timed.isEmpty ? 0.0 : roundTwoDecimals(Double(morningCount) / Double(timed.count))
        let weekendShare = events.isEmpty ? 0.0 : roundTwoDecimals(Double(weekendCount) / Double(events.count))

        let workdays = [2, 3, 4, 5, 6]
        let nonZeroWorkdays = workdays.compactMap { day -> (Int, Int)? in
            guard let count = weekdayCounts[day], count > 0 else { return nil }
            return (day, count)
        }
        let busiestDayNum = nonZeroWorkdays.max { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.0 > rhs.0
        }?.0
        let lightestDayNum = nonZeroWorkdays.min { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.0 < rhs.0
        }?.0

        return CalendarHabitsProfile(
            medianMeetingMinutes: medianMinutes,
            avgWeekdayMeetings: avgWeekday,
            busiestWeekday: busiestDayNum.map(weekdayName),
            lightestWeekday: lightestDayNum.map(weekdayName),
            morningMeetingShare: morningShare,
            weekendEventShare: weekendShare,
            timedEventCount: timed.count
        )
    }

    private static func buildFrequentContacts(
        events: [PersonalContextEventInput],
        ownerAccount: String,
        now: Date,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> [ContactRelationship] {
        struct Accumulator {
            var count: Int = 0
            var score: Double = 0
            var latestDate: Date
            var nameCounts: [String: Int] = [:]
            var contextCounts: [String: Int] = [:]
        }

        let dayFormatter = makeDayFormatter(timeZone: timeZone)
        var byEmail: [String: Accumulator] = [:]

        for event in events {
            let ageDays = max(0.0, now.timeIntervalSince(event.start) / 86_400.0)
            guard ageDays <= 180.0 else { continue }
            let weight = exp(-ageDays / 90.0)
            let context = event.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)

            var seenInEvent = Set<String>()
            for attendee in event.attendees {
                guard !attendee.isSelf else { continue }
                let email = PersonalContextStore.normalizeAccount(attendee.email)
                guard !email.isEmpty,
                      email != ownerAccount,
                      isHumanPersonEmail(email),
                      seenInEvent.insert(email).inserted else { continue }

                var acc = byEmail[email] ?? Accumulator(latestDate: event.start)
                acc.count += 1
                acc.score += weight
                if event.start > acc.latestDate { acc.latestDate = event.start }
                if let safeName = safeContactDisplayName(attendee.displayName) {
                    acc.nameCounts[safeName, default: 0] += 1
                }
                if !context.isEmpty {
                    acc.contextCounts[context, default: 0] += 1
                }
                byEmail[email] = acc
            }
        }

        let built = byEmail.map { email, acc -> ContactRelationship in
            let bestName = acc.nameCounts.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key
            let bestContext = acc.contextCounts.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key
            return ContactRelationship(
                email: email,
                name: bestName,
                interactionCount: acc.count,
                lastInteractionDay: dayFormatter.string(from: acc.latestDate),
                contextLabel: bestContext,
                recencyScore: roundTwoDecimals(acc.score)
            )
        }

        return built.sorted { lhs, rhs in
            if lhs.recencyScore != rhs.recencyScore { return lhs.recencyScore > rhs.recencyScore }
            if lhs.interactionCount != rhs.interactionCount { return lhs.interactionCount > rhs.interactionCount }
            return lhs.email < rhs.email
        }
        .prefix(maxContacts)
        .map { $0 }
    }

    private static func buildRecurringWorkflows(
        events: [PersonalContextEventInput],
        routines: [PersonalContextRoutineInput],
        calendar: Calendar,
        timeZone: TimeZone
    ) -> [RecurringWorkflow] {
        var workflows: [RecurringWorkflow] = []
        var seenKeys = Set<String>()

        for routine in routines where routine.enabled {
            let cleanTitle = routine.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            let key = "routine:" + cleanTitle.lowercased()
            guard seenKeys.insert(key).inserted else { continue }
            workflows.append(RecurringWorkflow(
                title: cleanTitle,
                source: "routine",
                cadence: routine.schedule.trimmingCharacters(in: .whitespacesAndNewlines),
                typicalTime: nil,
                durationMinutes: routine.durationMinutes > 0 ? routine.durationMinutes : nil,
                calendarTitle: nil,
                occurrenceCount: 1
            ))
        }

        workflows.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        struct EventSeriesBucket {
            var displayTitle: String
            var count: Int = 0
            var cadences: [String: Int] = [:]
            var times: [String: Int] = [:]
            var durations: [Int] = []
            var calendars: [String: Int] = [:]
        }

        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = timeZone
        timeFormatter.dateFormat = "HH:mm"

        var buckets: [String: EventSeriesBucket] = [:]
        for event in events where event.isRecurring && event.isOrganizedBySelf {
            let cleanTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            let normTitle = cleanTitle.lowercased()
            var bucket = buckets[normTitle] ?? EventSeriesBucket(displayTitle: cleanTitle)
            bucket.count += 1
            let hint = (event.recurrenceHint?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "recurring"
            bucket.cadences[hint, default: 0] += 1
            if !event.isAllDay {
                bucket.times[timeFormatter.string(from: event.start), default: 0] += 1
                let mins = max(1, Int((event.end.timeIntervalSince(event.start) / 60.0).rounded()))
                bucket.durations.append(mins)
            }
            let calName = event.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !calName.isEmpty {
                bucket.calendars[calName, default: 0] += 1
            }
            buckets[normTitle] = bucket
        }

        let calendarWorkflows = buckets.values.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.displayTitle < rhs.displayTitle
        }.map { bucket in
            let cadence = bucket.cadences.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? "recurring"
            let time = bucket.times.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
            let duration = integerMedian(bucket.durations.sorted())
            let calTitle = bucket.calendars.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
            return RecurringWorkflow(
                title: bucket.displayTitle,
                source: "calendar",
                cadence: cadence,
                typicalTime: time,
                durationMinutes: duration,
                calendarTitle: calTitle,
                occurrenceCount: bucket.count
            )
        }

        for item in calendarWorkflows {
            let key = "calendar:" + item.title.lowercased()
            if seenKeys.insert(key).inserted {
                workflows.append(item)
            }
        }

        return Array(workflows.prefix(maxWorkflows))
    }

    private static func normalizePreferences(_ prefs: [UserPreferenceNote]) -> [UserPreferenceNote] {
        var byID: [String: UserPreferenceNote] = [:]
        for pref in prefs {
            let cleanID = pref.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanText = sanitizePromptText(pref.text)
            let cleanCategory = sanitizePromptText(pref.category)
            guard !cleanID.isEmpty, !cleanText.isEmpty else { continue }
            let candidate = UserPreferenceNote(
                id: cleanID,
                category: cleanCategory.isEmpty ? "general" : cleanCategory,
                text: cleanText,
                updatedAtMillis: pref.updatedAtMillis
            )
            if let existing = byID[cleanID], existing.updatedAtMillis > candidate.updatedAtMillis {
                continue
            }
            byID[cleanID] = candidate
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.updatedAtMillis != rhs.updatedAtMillis { return lhs.updatedAtMillis > rhs.updatedAtMillis }
            return lhs.id < rhs.id
        }
        .prefix(maxPreferences)
        .map { $0 }
    }

    static func safeContactDisplayName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = sanitizePromptText(raw)
        guard !cleaned.isEmpty, cleaned.count <= 40, !cleaned.contains("@") else { return nil }
        let words = cleaned.split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(words.count) else { return nil }
        let allowedPunct = CharacterSet(charactersIn: " -'’.,")
        guard cleaned.unicodeScalars.allSatisfy({
            CharacterSet.letters.contains($0)
                || CharacterSet.nonBaseCharacters.contains($0)
                || allowedPunct.contains($0)
        }) else {
            return nil
        }
        return cleaned
    }

    static func sanitizePromptText(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return stripped
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isHumanPersonEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
        let local = String(parts[0])
        let domain = String(parts[1])
        if domain.hasSuffix("resource.calendar.google.com") || domain.hasSuffix("group.calendar.google.com") {
            return false
        }
        let blockedLocals = ["noreply", "no-reply", "donotreply", "do-not-reply", "mailer-daemon"]
        return !blockedLocals.contains(where: { local.contains($0) })
    }

    private static func makeDayFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func integerMedian(_ sorted: [Int]) -> Int? {
        guard !sorted.isEmpty else { return nil }
        return sorted[sorted.count / 2]
    }

    private static func roundTwoDecimals(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    private static func formatClock(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", max(0, min(23, hour)), max(0, min(59, minute)))
    }

    private static func weekdayName(_ weekday: Int) -> String {
        switch weekday {
        case 1: return "Sunday"
        case 2: return "Monday"
        case 3: return "Tuesday"
        case 4: return "Wednesday"
        case 5: return "Thursday"
        case 6: return "Friday"
        case 7: return "Saturday"
        default: return "Weekday"
        }
    }
}

struct PersonalContextStore: Sendable {
    static var defaultDirectory: URL {
        AppSupport.directory.appending(path: "PersonalContext", directoryHint: .isDirectory)
    }

    static var shared: PersonalContextStore {
        PersonalContextStore(baseDirectory: defaultDirectory)
    }

    let baseDirectory: URL

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    static func normalizeAccount(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func encodeAccountHex(_ account: String) -> String {
        let normalized = normalizeAccount(account)
        return Data(normalized.utf8).map { String(format: "%02x", $0) }.joined()
    }

    static func decodeAccountHex(_ hex: String) -> String? {
        guard !hex.isEmpty, hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let nextIndex = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<nextIndex], radix: 16) else { return nil }
            bytes.append(byte)
            index = nextIndex
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8) else { return nil }
        let normalized = normalizeAccount(decoded)
        return normalized.isEmpty ? nil : normalized
    }

    func accountDirectory(for account: String) -> URL {
        let hex = Self.encodeAccountHex(account)
        let folder = hex.isEmpty ? "default" : hex
        return baseDirectory.appending(path: folder, directoryHint: .isDirectory)
    }

    func fileURL(for account: String) -> URL {
        accountDirectory(for: account).appending(path: "profile.json", directoryHint: .notDirectory)
    }

    func load(account: String) -> PersonalContextProfile? {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return nil }
        let url = fileURL(for: normalized)
        guard let data = try? Data(contentsOf: url),
              let profile = try? JSONDecoder().decode(PersonalContextProfile.self, from: data) else {
            return nil
        }
        guard Self.normalizeAccount(profile.account) == normalized else {
            return nil
        }
        return profile
    }

    func save(_ profile: PersonalContextProfile) throws {
        let normalized = Self.normalizeAccount(profile.account)
        guard !normalized.isEmpty else { throw PersonalContextError.invalidAccount }
        try ensureBaseDirectoryExists()
        let dir = accountDirectory(for: normalized)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path(percentEncoded: false))

        var normalizedProfile = profile
        normalizedProfile.account = normalized
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalizedProfile)
        let url = fileURL(for: normalized)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    }

    @discardableResult
    func setPreference(
        account: String,
        id: String,
        category: String,
        text: String,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws -> PersonalContextProfile {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { throw PersonalContextError.invalidAccount }
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = PersonalContextProfile.sanitizePromptText(text)
        let cleanCategory = PersonalContextProfile.sanitizePromptText(category)
        guard !cleanID.isEmpty, !cleanText.isEmpty else { throw PersonalContextError.emptyPreference }

        var profile = load(account: normalized) ?? PersonalContextProfile.empty(account: normalized, nowMillis: nowMillis)
        profile.preferences.removeAll { $0.id == cleanID }
        profile.preferences.insert(
            UserPreferenceNote(
                id: cleanID,
                category: cleanCategory.isEmpty ? "general" : cleanCategory,
                text: cleanText,
                updatedAtMillis: nowMillis
            ),
            at: 0
        )
        profile.preferences = Array(profile.preferences.prefix(PersonalContextProfile.maxPreferences))
        profile.updatedAtMillis = max(profile.updatedAtMillis, nowMillis)
        try save(profile)
        return profile
    }

    func removePreference(account: String, id: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty, var profile = load(account: normalized) else { return }
        profile.preferences.removeAll { $0.id == id }
        try save(profile)
    }

    func clearPreferences(account: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty, var profile = load(account: normalized) else { return }
        profile.preferences = []
        try save(profile)
    }

    func storedAccounts() -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoded = entries.compactMap { entry -> String? in
            let profilePath = entry.appending(path: "profile.json", directoryHint: .notDirectory)
            guard FileManager.default.fileExists(atPath: profilePath.path(percentEncoded: false)) else { return nil }
            return Self.decodeAccountHex(entry.lastPathComponent)
        }
        return Array(Set(decoded)).sorted()
    }

    func purge(account: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return }
        let dir = accountDirectory(for: normalized)
        if FileManager.default.fileExists(atPath: dir.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    func purgeAll() throws {
        if FileManager.default.fileExists(atPath: baseDirectory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: baseDirectory)
        }
    }

    private func ensureBaseDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path(percentEncoded: false))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = baseDirectory
        try? dir.setResourceValues(values)
    }
}
#endif
