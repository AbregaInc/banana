#if BANANA_AI
import Foundation

/// Pure query parsing and aggregation helpers for `read_workouts` and `read_sleep_health`.
/// Keeps zero dependencies on HealthKit/Fitness store singletons so unit tests run standalone.
enum AssistantHealthQuery {
    enum Workouts {
        struct Record: Equatable, Sendable {
            let id: String
            let activity: String
            let start: Date
            let durationMinutes: Int
            let distanceMeters: Double?
            let energyKcal: Double?
            let avgHeartRate: Double?
            let maxHeartRate: Double?
            let source: String?
        }

        struct Request: Equatable {
            let window: AssistantCalendarQuery.ResolvedWindow
            let activity: String?
            let limit: Int
            let offset: Int

            static func parse(
                _ args: [String: Any],
                now: Date = Date(),
                calendar: Calendar = .autoupdatingCurrent
            ) throws -> Request {
                let limit = args["limit"] as? Int ?? 10
                guard (1...20).contains(limit) else {
                    throw AssistantFailure(message: "Request between 1 and 20 workouts per page.")
                }
                let offset = try AssistantCalendarQuery.parseCursor(args["cursor"])
                let rawActivity = (args["activity"] as? String ?? args["query"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let activity = (rawActivity?.isEmpty == false) ? rawActivity : nil
                if let activity, activity.count > 80 {
                    throw AssistantFailure(message: "Use a shorter workout activity filter.")
                }
                let window = try AssistantHealthQuery.resolvePastWindow(
                    args,
                    defaultPeriod: "this_week",
                    now: now,
                    calendar: calendar
                )
                return Request(window: window, activity: activity, limit: limit, offset: offset)
            }
        }

        static func buildJSON(
            records: [Record],
            request: Request,
            coverageNote: String? = nil,
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> String {
            let matching = records
                .filter { record in
                    guard record.start >= request.window.start,
                          record.start < request.window.endExclusive else {
                        return false
                    }
                    if let activity = request.activity {
                        return record.activity.localizedStandardContains(activity)
                    }
                    return true
                }
                .sorted { $0.start > $1.start }

            var totalMinutes = 0
            var totalMeters = 0.0
            var totalEnergy = 0.0
            var hasDistance = false
            var hasEnergy = false
            var byActivity: [String: (count: Int, minutes: Int, meters: Double)] = [:]

            for record in matching {
                totalMinutes += max(0, record.durationMinutes)
                var bucket = byActivity[record.activity] ?? (0, 0, 0)
                bucket.count += 1
                bucket.minutes += max(0, record.durationMinutes)
                if let meters = record.distanceMeters, meters.isFinite, meters > 0 {
                    hasDistance = true
                    totalMeters += meters
                    bucket.meters += meters
                }
                if let energy = record.energyKcal, energy.isFinite, energy > 0 {
                    hasEnergy = true
                    totalEnergy += energy
                }
                byActivity[record.activity] = bucket
            }

            let dateFormatter = DateFormatter()
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateFormatter.calendar = Calendar(identifier: .gregorian)
            dateFormatter.timeZone = calendar.timeZone
            dateFormatter.dateFormat = "yyyy-MM-dd"

            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
            weekdayFormatter.calendar = Calendar(identifier: .gregorian)
            weekdayFormatter.timeZone = calendar.timeZone
            weekdayFormatter.dateFormat = "EEEE"

            let timeFormatter = DateFormatter()
            timeFormatter.locale = Locale(identifier: "en_US_POSIX")
            timeFormatter.timeZone = calendar.timeZone
            timeFormatter.dateFormat = "HH:mm"

            let slice = Array(matching.dropFirst(request.offset).prefix(request.limit))
            let hasMore = request.offset + slice.count < matching.count
            let nextCursor = hasMore ? String(request.offset + slice.count) : nil

            let items: [[String: Any]] = slice.map { record in
                var entry: [String: Any] = [
                    "activity": record.activity,
                    "date": dateFormatter.string(from: record.start),
                    "weekday": weekdayFormatter.string(from: record.start),
                    "time": timeFormatter.string(from: record.start),
                    "durationMinutes": record.durationMinutes,
                ]
                if let meters = record.distanceMeters, meters.isFinite, meters > 0 {
                    entry["distanceKm"] = AssistantHealthQuery.round2(meters / 1000.0)
                    entry["distanceMiles"] = AssistantHealthQuery.round2(meters / 1609.344)
                }
                if let energy = record.energyKcal, energy.isFinite, energy > 0 {
                    entry["energyKcal"] = Int(energy.rounded())
                }
                if let avgHR = record.avgHeartRate, avgHR.isFinite, avgHR > 0 {
                    entry["avgHeartRate"] = Int(avgHR.rounded())
                }
                if let maxHR = record.maxHeartRate, maxHR.isFinite, maxHR > 0 {
                    entry["maxHeartRate"] = Int(maxHR.rounded())
                }
                if let source = record.source, !source.isEmpty {
                    entry["source"] = source
                }
                return entry
            }

            var totals: [String: Any] = [
                "totalWorkouts": matching.count,
                "totalDurationMinutes": totalMinutes,
            ]
            if hasDistance {
                totals["totalDistanceKm"] = AssistantHealthQuery.round2(totalMeters / 1000.0)
                totals["totalDistanceMiles"] = AssistantHealthQuery.round2(totalMeters / 1609.344)
            }
            if hasEnergy {
                totals["totalEnergyKcal"] = Int(totalEnergy.rounded())
            }

            let grouped = byActivity
                .map { key, value -> [String: Any] in
                    var row: [String: Any] = [
                        "activity": key,
                        "count": value.count,
                        "durationMinutes": value.minutes,
                    ]
                    if value.meters > 0 {
                        row["distanceKm"] = AssistantHealthQuery.round2(value.meters / 1000.0)
                    }
                    return row
                }
                .sorted { lhs, rhs in
                    let lc = lhs["count"] as? Int ?? 0
                    let rc = rhs["count"] as? Int ?? 0
                    if lc != rc { return lc > rc }
                    return (lhs["activity"] as? String ?? "") < (rhs["activity"] as? String ?? "")
                }

            var windowPayload: [String: Any] = [
                "start": request.window.startKey,
                "end": request.window.endKey,
                "timeZone": calendar.timeZone.identifier,
            ]
            if let coverageNote, !coverageNote.isEmpty {
                windowPayload["coverageNote"] = coverageNote
            }

            var payload: [String: Any] = [
                "window": windowPayload,
                "totals": totals,
                "byActivity": grouped,
                "workouts": items,
                "totalCount": matching.count,
                "returnedCount": items.count,
                "hasMore": hasMore,
            ]
            if let activity = request.activity { payload["activity"] = activity }
            if let nextCursor { payload["nextCursor"] = nextCursor }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    enum SleepAndHealth {
        struct NightRecord: Equatable, Sendable {
            let nightDate: Date
            let bedtime: Date
            let wake: Date
            let asleepMinutes: Double
            let timesUp: Int
            let wakeReasons: [String]
        }

        struct MetricSample: Equatable, Sendable {
            let date: Date
            let value: Double
        }

        struct SnapshotInput: Equatable, Sendable {
            var nights: [NightRecord] = []
            var sleepHours: [MetricSample] = []
            var restingHR: [MetricSample] = []
            var hrv: [MetricSample] = []
            var respiratory: [MetricSample] = []
            var vo2Max: [MetricSample] = []
            var steps: [MetricSample] = []
            var activeEnergyKcal: [MetricSample] = []
            var exerciseMinutes: [MetricSample] = []
            var bodyMassKg: [MetricSample] = []
            var bodyFatPercentage: [MetricSample] = []
            var walkingHeartRate: [MetricSample] = []

            var isEmpty: Bool {
                nights.isEmpty && sleepHours.isEmpty && restingHR.isEmpty && hrv.isEmpty
                    && respiratory.isEmpty && vo2Max.isEmpty && steps.isEmpty
                    && activeEnergyKcal.isEmpty && exerciseMinutes.isEmpty && bodyMassKg.isEmpty
                    && bodyFatPercentage.isEmpty && walkingHeartRate.isEmpty
            }
        }

        enum Focus: String, Equatable {
            case all, sleep, recovery, activity, body
        }

        struct Request: Equatable {
            let window: AssistantCalendarQuery.ResolvedWindow
            let focus: Focus

            static func parse(
                _ args: [String: Any],
                now: Date = Date(),
                calendar: Calendar = .autoupdatingCurrent
            ) throws -> Request {
                let rawFocus = (args["focus"] as? String ?? "all")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard let focus = Focus(rawValue: rawFocus) else {
                    throw AssistantFailure(message: "Choose a supported health focus: all, sleep, recovery, activity, or body.")
                }
                let defaultPeriod = focus == .sleep && args["period"] == nil && args["startDate"] == nil && args["endDate"] == nil
                    ? "this_week"
                    : "this_week"
                let window = try AssistantHealthQuery.resolvePastWindow(
                    args,
                    defaultPeriod: defaultPeriod,
                    now: now,
                    calendar: calendar
                )
                return Request(window: window, focus: focus)
            }
        }

        static func buildJSON(
            snapshot: SnapshotInput,
            request: Request,
            coverageNote: String? = nil,
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> String {
            let clockFormatter = DateFormatter()
            clockFormatter.locale = Locale(identifier: "en_US_POSIX")
            clockFormatter.timeZone = calendar.timeZone
            clockFormatter.dateFormat = "HH:mm"

            func summarize(_ samples: [MetricSample], roundDecimals: Int = 1) -> [String: Any]? {
                let filtered = samples
                    .filter { $0.date >= request.window.start && $0.date < request.window.endExclusive && $0.value.isFinite }
                    .sorted { $0.date < $1.date }
                guard !filtered.isEmpty else { return nil }
                let values = filtered.map(\.value)
                let avg = values.reduce(0, +) / Double(values.count)
                let minVal = values.min() ?? avg
                let maxVal = values.max() ?? avg
                let latest = filtered.last!
                func fmt(_ v: Double) -> Double {
                    roundDecimals == 0 ? v.rounded() : (roundDecimals == 2 ? AssistantHealthQuery.round2(v) : AssistantHealthQuery.round1(v))
                }
                return [
                    "latest": fmt(latest.value),
                    "latestDate": AssistantCalendarQuery.dayKey(latest.date, calendar: calendar),
                    "average": fmt(avg),
                    "min": fmt(minVal),
                    "max": fmt(maxVal),
                    "samplesCount": filtered.count,
                ]
            }

            let includeSleep = request.focus == .all || request.focus == .sleep
            let includeRecovery = request.focus == .all || request.focus == .recovery
            let includeActivity = request.focus == .all || request.focus == .activity
            let includeBody = request.focus == .all || request.focus == .body

            var metrics: [String: Any] = [:]
            if includeSleep, let sleep = summarize(snapshot.sleepHours, roundDecimals: 2) {
                metrics["sleepHours"] = sleep
            }
            if includeRecovery {
                if let rhr = summarize(snapshot.restingHR, roundDecimals: 0) { metrics["restingHRBpm"] = rhr }
                if let hrv = summarize(snapshot.hrv, roundDecimals: 0) { metrics["hrvMs"] = hrv }
                if let resp = summarize(snapshot.respiratory, roundDecimals: 1) { metrics["respiratoryRate"] = resp }
                if let vo2 = summarize(snapshot.vo2Max, roundDecimals: 1) { metrics["vo2Max"] = vo2 }
            }
            if includeActivity {
                if let steps = summarize(snapshot.steps, roundDecimals: 0) { metrics["steps"] = steps }
                if let kcal = summarize(snapshot.activeEnergyKcal, roundDecimals: 0) { metrics["activeEnergyKcal"] = kcal }
                if let ex = summarize(snapshot.exerciseMinutes, roundDecimals: 0) { metrics["exerciseMinutes"] = ex }
                if let whr = summarize(snapshot.walkingHeartRate, roundDecimals: 0) { metrics["walkingHeartRateBpm"] = whr }
            }
            if includeBody {
                if let mass = summarize(snapshot.bodyMassKg, roundDecimals: 1) { metrics["bodyMassKg"] = mass }
                if let fat = summarize(snapshot.bodyFatPercentage, roundDecimals: 1) { metrics["bodyFatPercentage"] = fat }
            }

            let filteredNights: [[String: Any]] = includeSleep
                ? snapshot.nights
                    .filter { $0.nightDate >= request.window.start && $0.nightDate < request.window.endExclusive }
                    .sorted { $0.nightDate > $1.nightDate }
                    .prefix(7)
                    .map { night in
                        let asleepTotalMinutes = max(0, Int(night.asleepMinutes.rounded()))
                        let asleepFormatted = "\(asleepTotalMinutes / 60)h \(asleepTotalMinutes % 60)m"
                        var row: [String: Any] = [
                            "date": AssistantCalendarQuery.dayKey(night.nightDate, calendar: calendar),
                            "bedtime": clockFormatter.string(from: night.bedtime),
                            "wake": clockFormatter.string(from: night.wake),
                            "asleepHours": AssistantHealthQuery.round2(night.asleepMinutes / 60.0),
                            "asleepMinutes": asleepTotalMinutes,
                            "asleepDuration": asleepFormatted,
                            "timesUp": night.timesUp,
                        ]
                        if !night.wakeReasons.isEmpty {
                            row["wakeReasons"] = night.wakeReasons
                        }
                        return row
                    }
                : []

            var note = coverageNote
            if note == nil && metrics.isEmpty && filteredNights.isEmpty {
                note = snapshot.isEmpty
                    ? "No Apple Health sleep or recovery metrics are synced on this device yet. Open Workouts or Review to inspect Health access."
                    : "No Apple Health records were logged for this date range."
            }

            var windowPayload: [String: Any] = [
                "start": request.window.startKey,
                "end": request.window.endKey,
                "timeZone": calendar.timeZone.identifier,
            ]
            if let note, !note.isEmpty {
                windowPayload["coverageNote"] = note
            }

            var payload: [String: Any] = [
                "window": windowPayload,
                "focus": request.focus.rawValue,
                "metrics": metrics,
            ]
            if includeSleep {
                payload["nights"] = filteredNights
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    static func resolvePastWindow(
        _ args: [String: Any],
        defaultPeriod: String,
        now: Date,
        calendar: Calendar
    ) throws -> AssistantCalendarQuery.ResolvedWindow {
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
                let key = AssistantLocalDay.key(startText, now: now, calendar: calendar)
                start = try AssistantCalendarQuery.parseDay(key, calendar: calendar)
            } else {
                start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            }
            if let endText {
                let key = AssistantLocalDay.key(endText, now: now, calendar: calendar)
                end = try AssistantCalendarQuery.parseDay(key, calendar: calendar)
            } else {
                end = today
            }
            guard end >= start else {
                throw AssistantFailure(message: "End date must be on or after start date.")
            }
        } else {
            let period = periodText ?? defaultPeriod
            switch period {
            case "last_night":
                start = calendar.date(byAdding: .day, value: -1, to: today) ?? today
                end = today
            case "today":
                start = today
                end = today
            case "yesterday":
                let y = calendar.date(byAdding: .day, value: -1, to: today) ?? today
                start = y
                end = y
            case "this_week", "thisWeek":
                guard let week = calendar.dateInterval(of: .weekOfYear, for: today) else {
                    throw AssistantFailure(message: "The date range couldn’t be resolved.")
                }
                start = week.start
                end = today
            case "last_week", "lastWeek":
                guard let week = calendar.dateInterval(of: .weekOfYear, for: today),
                      let prevStart = calendar.date(byAdding: .day, value: -7, to: week.start),
                      let prevEnd = calendar.date(byAdding: .day, value: -1, to: week.start) else {
                    throw AssistantFailure(message: "The date range couldn’t be resolved.")
                }
                start = prevStart
                end = prevEnd
            case "last_7_days", "next7days":
                start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
                end = today
            case "recent", "last_14_days":
                start = calendar.date(byAdding: .day, value: -13, to: today) ?? today
                end = today
            case "this_month", "thisMonth":
                guard let month = calendar.dateInterval(of: .month, for: today) else {
                    throw AssistantFailure(message: "The date range couldn’t be resolved.")
                }
                start = month.start
                end = today
            case "last_month", "lastMonth":
                guard let month = calendar.dateInterval(of: .month, for: today),
                      let prevDay = calendar.date(byAdding: .day, value: -1, to: month.start),
                      let prevMonth = calendar.dateInterval(of: .month, for: prevDay),
                      let last = calendar.date(byAdding: .day, value: -1, to: prevMonth.end) else {
                    throw AssistantFailure(message: "The date range couldn’t be resolved.")
                }
                start = prevMonth.start
                end = last
            case "last_30_days":
                start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
                end = today
            case "all":
                start = calendar.date(byAdding: .day, value: -365, to: today) ?? today
                end = today
            default:
                throw AssistantFailure(message: "Choose a supported period (today, yesterday, this_week, last_week, this_month, last_30_days) or explicit dates.")
            }
        }

        guard let endExclusive = calendar.date(byAdding: .day, value: 1, to: end) else {
            throw AssistantFailure(message: "The date range couldn’t be resolved.")
        }
        let spanDays = calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 0
        guard (1...366).contains(spanDays) else {
            throw AssistantFailure(message: "Choose a date range of up to 366 days.")
        }
        return AssistantCalendarQuery.ResolvedWindow(
            start: start,
            endExclusive: endExclusive,
            startKey: AssistantCalendarQuery.dayKey(start, calendar: calendar),
            endKey: AssistantCalendarQuery.dayKey(end, calendar: calendar)
        )
    }

    static func round1(_ value: Double) -> Double { (value * 10.0).rounded() / 10.0 }
    static func round2(_ value: Double) -> Double { (value * 100.0).rounded() / 100.0 }
}

#endif
