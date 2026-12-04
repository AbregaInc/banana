import Foundation
import UserNotifications

enum NotificationService {
    static func requestAuthorization() async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
            return true
        }
        #endif
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            Log.wake.notice("[notifications] request → \(granted ? "granted" : "not granted", privacy: .public)")
            return granted
        } catch {
            Log.wake.notice("[notifications] request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    @MainActor private static var lastFingerprints: [String: Int] = [:]

    @MainActor private static func alreadyScheduled(_ key: String, _ fingerprint: Int) -> Bool {
        if lastFingerprints[key] == fingerprint { return true }
        lastFingerprints[key] = fingerprint
        return false
    }

    private static func combine(_ hasher: inout Hasher, _ date: Date) {
        hasher.combine(Int(date.timeIntervalSince1970 / 60))
    }

    static func scheduleBedtimes(_ plan: WakePlan, settings: SmartScheduleSettings) async {
        let center = UNUserNotificationCenter.current()
        let now = Date()

        var hasher = Hasher()
        hasher.combine(settings.bedtimeRemindersEnabled)
        hasher.combine(settings.windDownEnabled)
        if settings.bedtimeRemindersEnabled {
            for day in plan.days {
                guard let bedtime = day.bedtime, let wake = day.wake, bedtime > now else { continue }
                combine(&hasher, day.date); combine(&hasher, bedtime); combine(&hasher, wake)
            }
        }
        if await alreadyScheduled("bed", hasher.finalize()) { return }

        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter {
            $0.hasPrefix("banana.bed.") || $0.hasPrefix("banana.wind.")
                || $0.hasPrefix("quarters.bed.") || $0.hasPrefix("quarters.wind.")
        }
        NotificationWrites.removePending(ours)

        guard settings.bedtimeRemindersEnabled else { return }

        let cal = Calendar.current
        let formatter = DateFormatter()
        formatter.timeStyle = .short; formatter.dateStyle = .none

        for day in plan.days {
            guard let bedtime = day.bedtime, let wake = day.wake, bedtime > now else { continue }
            let wakeStr = formatter.string(from: wake)
            let key = String(Int(day.date.timeIntervalSince1970))

            add(center, id: "banana.bed.\(key)",
                title: "Time for bed",
                body: "Head to bed now to hit your \(wakeStr) wake.",
                at: bedtime, cal: cal)

            if settings.windDownEnabled,
               let windDown = cal.date(byAdding: .minute, value: -30, to: bedtime), windDown > now {
                add(center, id: "banana.wind.\(key)",
                    title: "Wind down",
                    body: "Start winding down — bed in 30 minutes for your \(wakeStr) wake.",
                    at: windDown, cal: cal)
            }
        }
    }

    static func scheduleLeaveByAlerts(meetings: [Date: MeetingInfo], travelMinutes: [Date: Int],
                                      mode: TransitMode, enabled: Bool) async {
        let center = UNUserNotificationCenter.current()
        let now = Date()

        var hasher = Hasher()
        hasher.combine(enabled)
        if enabled {
            hasher.combine(mode)
            for (day, info) in meetings.sorted(by: { $0.key < $1.key }) {
                guard info.hasPhysicalLocation, let travel = travelMinutes[day], travel > 0,
                      info.start > now else { continue }
                combine(&hasher, day); combine(&hasher, info.start); hasher.combine(travel)
                hasher.combine(info.title)
            }
        }
        if await alreadyScheduled("leave", hasher.finalize()) { return }

        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter {
            $0.hasPrefix("banana.leave.") || $0.hasPrefix("quarters.leave.")
        }
        NotificationWrites.removePending(ours)
        guard enabled else { return }

        let cal = Calendar.current
        let time = DateFormatter(); time.timeStyle = .short; time.dateStyle = .none
        let verb = mode == .walk ? "walk" : (mode == .transit ? "trip" : "drive")

        for (day, info) in meetings {
            guard info.hasPhysicalLocation, let travel = travelMinutes[day], travel > 0 else { continue }
            guard let alertAt = cal.date(byAdding: .minute, value: -(travel + 5), to: info.start), alertAt > now else { continue }
            let leaveBy = cal.date(byAdding: .minute, value: -travel, to: info.start) ?? info.start
            add(center, id: "banana.leave.\(Int(day.timeIntervalSince1970))",
                title: "Leave soon",
                body: "~\(travel) min \(verb) to \(info.title) at \(time.string(from: info.start)). Leave by \(time.string(from: leaveBy)).",
                at: alertAt, cal: cal)
        }
    }

    struct CommuteLeg: Equatable {
        let title: String
        let start: Date
        let leaveBy: Date
        let travelMinutes: Int
        var detail: TravelLegDetail? = nil
        var rain: WeatherStore.RainOutlook? = nil
    }

    static func scheduleCommuteAlerts(_ legs: [CommuteLeg], bufferMinutes: Int, mode: TransitMode, enabled: Bool) async {
        let center = UNUserNotificationCenter.current()
        let now = Date()

        var hasher = Hasher()
        hasher.combine(enabled)
        if enabled {
            hasher.combine(mode); hasher.combine(bufferMinutes)
            for leg in legs where leg.leaveBy > now {
                combine(&hasher, leg.start); combine(&hasher, leg.leaveBy); hasher.combine(leg.travelMinutes)
                hasher.combine(leg.detail?.mode)
                hasher.combine(leg.title)
                hasher.combine(leg.rain?.peakChance)
            }
        }
        if await alreadyScheduled("commute", hasher.finalize()) { return }

        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter {
            $0.hasPrefix("banana.commute.") || $0.hasPrefix("quarters.commute.")
        }
        NotificationWrites.removePending(ours)
        guard enabled else { return }

        let cal = Calendar.current
        let time = DateFormatter(); time.timeStyle = .short; time.dateStyle = .none
        func verb(_ mode: TransitMode) -> String { mode == .walk ? "walk" : (mode == .transit ? "trip" : "drive") }

        for (i, leg) in legs.enumerated() {
            guard let alertAt = cal.date(byAdding: .minute, value: -bufferMinutes, to: leg.leaveBy), alertAt > now else { continue }
            var body = "\(leg.travelMinutes) min \(verb(leg.detail?.mode ?? mode)) to \(leg.title) at \(time.string(from: leg.start)) — leave by \(time.string(from: leg.leaveBy))."
            if let rain = leg.rain {
                body += " ☔️ \(rain.peakChance)% \(rain.condition.lowercased()) from \(time.string(from: rain.startsAt)) — take a coat."
            }
            add(center, id: "banana.commute.\(Int(leg.start.timeIntervalSince1970))-\(i)",
                title: "Time to head out",
                body: body,
                at: alertAt, cal: cal)
        }
    }

    static func scheduleEventAlerts(_ candidates: [EventAlertPlan.Candidate],
                                    leads: [Int],
                                    quiet: [String] = [],
                                    now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await EventAlerts.deliveredIDs()
        let items = EventAlertPlan.items(from: candidates, leads: leads, now: now)
            .filter { !delivered.contains(Self.eventAlertID($0)) }
        await BananaAccount.shared.alertSettingsChanged(leads: leads)

        var hasher = Hasher()
        for lead in leads { hasher.combine(lead) }
        for item in items {
            hasher.combine(item.id)
            combine(&hasher, item.fireAt)
            hasher.combine(item.title)
        }
        if await alreadyScheduled("event", hasher.finalize()) {
            await BananaAccount.shared.reportHeldAlerts(await EventAlerts.heldIDs(), quiet: quiet)
            return
        }

        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter { $0.hasPrefix(EventAlerts.localPrefix) }
        NotificationWrites.removePending(ours)

        let cal = Calendar.current
        let time = DateFormatter(); time.timeStyle = .short; time.dateStyle = .none
        for item in items {
            add(center, id: EventAlerts.localPrefix + Self.eventAlertID(item),
                title: item.title,
                body: EventAlertPlan.body(for: item, now: item.fireAt, formatter: time),
                at: item.fireAt, cal: cal)
        }
        await BananaAccount.shared.reportHeldAlerts(items.map(Self.eventAlertID), quiet: quiet)
    }

    static func eventAlertID(_ item: EventAlertPlan.Item) -> String { BananaService.alertID(planItemID: item.id) }

    private static func add(_ center: UNUserNotificationCenter, id: String, title: String, body: String,
                            at date: Date, cal: Calendar) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        NotificationWrites.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
