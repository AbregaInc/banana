#if BANANA_AI
import SwiftUI

struct AssistantCard: Decodable, Equatable {
    struct EventItem: Decodable, Equatable {
        var eventKey: String? = nil
        var title: String
        var date: String
        var weekday: String?
        var time: String?
        var isAllDay: Bool?
        var calendar: String?
        var location: String?
        var conflict: Bool?
        var hasJoinURL: Bool?
        var joinURL: String?
    }

    struct FreeSlot: Decodable, Equatable {
        var date: String
        var weekday: String?
        var start: String
        var end: String
        var durationMinutes: Int
    }

    struct TaskItem: Decodable, Equatable {
        var id: String? = nil
        var title: String
        var date: String? = nil
        var due: String?
        var overdue: Bool
        var completed: Bool
        var priority: String?
        var recurring: Bool?
    }

    struct WorkoutItem: Decodable, Equatable {
        var activity: String
        var date: String
        var weekday: String?
        var time: String?
        var durationMinutes: Int
        var distanceKm: Double?
        var energyKcal: Int?
        var avgHeartRate: Int?
    }

    struct HealthMetric: Decodable, Equatable {
        var key: String
        var label: String
        var latest: Double
        var average: Double?
        var unit: String
    }

    struct NightSummary: Decodable, Equatable {
        var date: String
        var bedtime: String
        var wake: String
        var asleepHours: Double
        var timesUp: Int
    }

    struct WeatherDay: Decodable, Equatable {
        var date: String
        var weekday: String
        var condition: String
        var symbol: String
        var highF: Int
        var lowF: Int
        var peakPrecipPercent: Int
        var maxWindMph: Int?
        var rainWindow: String?
    }

    struct RoutineItem: Decodable, Equatable {
        var name: String
        var triggerKind: String?
        var schedule: String
        var durationMinutes: Int
        var enabled: Bool
        var statusToday: String?
    }

    struct InboxThread: Decodable, Equatable {
        var subject: String
        var sender: String
        var date: String
        var unread: Bool
        var hasAttachment: Bool
        var latestMessageIsMine: Bool?
    }

    struct NoteItem: Decodable, Equatable {
        var id: String
        var text: String
        var createdAt: String?
    }

    struct BookingTypeItem: Decodable, Equatable {
        var title: String
        var slug: String?
        var durationMinutes: Int?
        var active: Bool?
        var url: String?
    }

    var kind: String
    var title: String
    var windowLabel: String?
    var totalCount: Int?
    var returnedCount: Int?
    var hasMore: Bool?
    var overlapsCount: Int?
    var minimumMinutes: Int?
    var openCount: Int?
    var overdueCount: Int?
    var completedCount: Int?
    var totalWorkouts: Int?
    var totalDurationMinutes: Int?
    var totalDistanceKm: Double?
    var totalEnergyKcal: Int?
    var placeName: String?
    var enabledCount: Int?
    var mailbox: String?
    var bookingURL: String?
    var bookingHandle: String?
    var bookingAvailable: Bool?
    var hasConfirmedLink: Bool?
    var canShare: Bool?
    var bookingNote: String?
    var items: [EventItem]?
    var slots: [FreeSlot]?
    var tasks: [TaskItem]?
    var workouts: [WorkoutItem]?
    var metrics: [HealthMetric]?
    var latestNight: NightSummary?
    var days: [WeatherDay]?
    var routines: [RoutineItem]?
    var threads: [InboxThread]?
    var notes: [NoteItem]?
    var bookingTypes: [BookingTypeItem]?
}

struct AssistantCardView: View, Equatable {
    let card: AssistantCard
    var pickSlot: ((AssistantCard.FreeSlot) -> Void)? = nil
    @ScaledMetric(relativeTo: .headline) private var headingLineHeight: CGFloat = 20
    @Environment(\.locale) private var locale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.card == rhs.card
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            header
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: DS.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .strokeBorder(DS.Palette.separator)
                .allowsHitTesting(false)
        }
        .textSelection(.enabled)
        .accessibilityIdentifier("assistant.card.\(card.kind)")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: symbolName)
                .foregroundStyle(DS.Palette.accent)
                .frame(minHeight: headingLineHeight)
            heading
                .frame(maxWidth: .infinity, alignment: .leading)
            if let section = targetSection {
                Button {
                    AssistantWorkspace.open(section)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: headingLineHeight)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Open \(section.title)")
                .accessibilityIdentifier("assistant.card.\(card.kind).open")
            }
        }
    }

    @ViewBuilder private var heading: some View {
        let title = Text(card.kind == "free_slots" ? "Free time" : card.title).font(.headline)
        if card.kind != "free_slots", let summaryBadge {
            let summary = Text(summaryBadge)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    title.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: DS.Space.s)
                    summary.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    title
                    summary
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            title.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch card.kind {
        case "events":
            eventsContent
        case "free_slots":
            freeSlotsContent
        case "tasks":
            tasksContent
        case "workouts":
            workoutsContent
        case "health":
            healthContent
        case "weather":
            weatherContent
        case "routines":
            routinesContent
        case "inbox":
            inboxContent
        case "notes":
            notesContent
        case "booking_link":
            bookingLinkContent
        default:
            EmptyView()
        }
    }

    private var symbolName: String {
        switch card.kind {
        case "events": "calendar"
        case "free_slots": "clock"
        case "tasks": "checklist"
        case "workouts": "figure.run"
        case "health": "heart.text.square"
        case "weather": card.days?.first?.symbol ?? "cloud.sun.fill"
        case "routines": "repeat"
        case "inbox": "tray.fill"
        case "notes": "note.text"
        case "booking_link": "link"
        default: "square.grid.2x2"
        }
    }

    private var summaryBadge: String? {
        switch card.kind {
        case "events":
            guard let total = card.totalCount else { return nil }
            return card.hasMore == true ? "\(total)+" : "\(total)"
        case "free_slots":
            guard let count = card.slots?.count else { return nil }
            return "\(count)"
        case "tasks":
            let open = card.openCount ?? 0
            let overdue = card.overdueCount ?? 0
            return overdue > 0 ? "\(open) · \(overdue) overdue" : "\(open) open"
        case "workouts":
            guard let total = card.totalWorkouts else { return nil }
            return "\(total)"
        case "routines":
            guard let enabled = card.enabledCount, let total = card.totalCount else { return nil }
            return "\(enabled)/\(total)"
        case "inbox":
            guard let count = card.returnedCount else { return nil }
            return card.hasMore == true ? "\(count)+" : "\(count)"
        case "notes":
            guard let total = card.totalCount else { return nil }
            return card.hasMore == true ? "\(total)+" : "\(total)"
        case "booking_link":
            guard let types = card.bookingTypes, !types.isEmpty else { return nil }
            return "\(types.count)"
        default:
            return nil
        }
    }

    private var targetSection: AppSection? {
        switch card.kind {
        case "events", "free_slots", "tasks", "weather": return .plan
        case "workouts": return .workouts
        case "health": return .review
        case "routines": return .routines
        case "inbox": return ModuleStore.shared.includes(.email) ? .mail : nil
        case "notes": return .notes
        case "booking_link": return .settings
        default: return nil
        }
    }

    @ViewBuilder
    private var eventsContent: some View {
        let items = card.items ?? []
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
            if index > 0 { Divider() }
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Button {
                    AssistantWorkspace.open(
                        .plan,
                        itemID: AssistantPlanTarget.eventItemID(eventKey: item.eventKey, date: item.date)
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                        HStack(spacing: DS.Space.s) {
                            Text(dateTimeLabel(date: item.date, weekday: item.weekday, time: item.time))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if let calendar = item.calendar {
                                Text(calendar)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                if item.conflict == true {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(DS.Palette.warning)
                        .accessibilityLabel("Conflict")
                }
                if let raw = item.joinURL, let parsed = URL(string: raw), let url = LinkPolicy.allowed(parsed) {
                    Link("Join", destination: url)
                        .font(.caption.weight(.semibold))
                } else if item.hasJoinURL == true {
                    Image(systemName: "video.fill")
                        .font(.caption)
                        .foregroundStyle(DS.Palette.accent)
                        .accessibilityLabel("Video link")
                }
            }
        }
    }

    @ViewBuilder
    private var freeSlotsContent: some View {
        let slots = card.slots ?? []
        ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
            if index > 0 { Divider() }
            let row = HStack(spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(clockRange(date: slot.date, start: slot.start, end: slot.end))
                        .font(.body.weight(.medium))
                    Text(dayLabel(date: slot.date, weekday: slot.weekday))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Space.s)
                if pickSlot != nil, slot.durationMinutes >= 15 {
                    Image(systemName: "plus.circle")
                        .foregroundStyle(DS.Palette.accent)
                        .accessibilityHidden(true)
                }
            }
            if let pickSlot, slot.durationMinutes >= 15 {
                Button {
                    pickSlot(slot)
                } label: {
                    row.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Use this time")
            } else {
                row
            }
        }
    }

    @ViewBuilder
    private var tasksContent: some View {
        let tasks = card.tasks ?? []
        ForEach(Array(tasks.enumerated()), id: \.offset) { index, task in
            if index > 0 { Divider() }
            Button {
                AssistantWorkspace.open(
                    .plan,
                    itemID: AssistantPlanTarget.taskItemID(id: task.id, date: task.date, due: task.due)
                )
            } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(task.overdue ? DS.Palette.danger : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .font(.subheadline.weight(.medium))
                            .strikethrough(task.completed)
                            .multilineTextAlignment(.leading)
                        if let due = task.due {
                            Text(due)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(task.overdue ? DS.Palette.danger : .secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if let priority = task.priority {
                        Text(priority.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var workoutsContent: some View {
        HStack(spacing: DS.Space.m) {
            if let minutes = card.totalDurationMinutes {
                metricCell(label: "Duration", value: "\(minutes) min")
            }
            if let km = card.totalDistanceKm {
                metricCell(label: "Distance", value: String(format: "%.1f km", km))
            }
            if let kcal = card.totalEnergyKcal {
                metricCell(label: "Energy", value: "\(kcal) kcal")
            }
        }
        let workouts = card.workouts ?? []
        ForEach(Array(workouts.enumerated()), id: \.offset) { index, w in
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.activity)
                        .font(.subheadline.weight(.medium))
                    Text(dateTimeLabel(date: w.date, weekday: w.weekday, time: w.time))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Space.s)
                Text(workoutTrailing(w))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var healthContent: some View {
        let metrics = card.metrics ?? []
        if !metrics.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: DS.Space.s) {
                ForEach(metrics, id: \.key) { metric in
                    metricCell(
                        label: metric.label,
                        value: formattedMetric(metric.latest, unit: metric.unit)
                    )
                }
            }
        }
        if let night = card.latestNight {
            if !metrics.isEmpty { Divider() }
            HStack(spacing: DS.Space.s) {
                Text(night.date)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("\(night.bedtime)–\(night.wake)")
                    .font(.subheadline.monospacedDigit())
                Spacer(minLength: DS.Space.s)
                Text(formattedSleep(hours: night.asleepHours))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var weatherContent: some View {
        let days = card.days ?? []
        ForEach(Array(days.enumerated()), id: \.offset) { index, day in
            if index > 0 { Divider() }
            HStack(spacing: DS.Space.s) {
                Image(systemName: day.symbol)
                    .frame(width: 20)
                    .foregroundStyle(DS.Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(day.weekday) · \(day.condition)")
                        .font(.subheadline.weight(.medium))
                    if let window = day.rainWindow {
                        Text("\(day.peakPrecipPercent)% precip · \(window)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if day.peakPrecipPercent > 0 {
                        Text("\(day.peakPrecipPercent)% precip")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: DS.Space.s)
                Text("\(day.highF)° / \(day.lowF)°")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var routinesContent: some View {
        let routines = card.routines ?? []
        ForEach(Array(routines.enumerated()), id: \.offset) { index, routine in
            if index > 0 { Divider() }
            HStack(spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(routine.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(routine.enabled ? .primary : .secondary)
                    Text("\(routine.schedule) · \(routine.durationMinutes) min")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Space.s)
                Text(routine.statusToday ?? (routine.enabled ? "Enabled" : "Off"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var inboxContent: some View {
        let threads = card.threads ?? []
        ForEach(Array(threads.enumerated()), id: \.offset) { index, thread in
            if index > 0 { Divider() }
            Button {
                AssistantWorkspace.open(.mail, mailQuery: thread.subject)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Circle()
                        .fill(thread.unread ? DS.Palette.accent : .clear)
                        .frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(thread.subject)
                            .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                            .lineLimit(1)
                        Text("\(thread.sender) · \(thread.date)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: DS.Space.s)
                    if thread.latestMessageIsMine == true {
                        Text("Waiting")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    if thread.hasAttachment {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var notesContent: some View {
        let notes = card.notes ?? []
        ForEach(Array(notes.enumerated()), id: \.offset) { index, note in
            if index > 0 { Divider() }
            Button {
                AssistantWorkspace.open(.notes, itemID: "note:\(note.id)")
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(note.text)
                        .font(.subheadline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: DS.Space.s)
                    if let createdAt = note.createdAt, !createdAt.isEmpty {
                        Text(createdAt)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var bookingLinkContent: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let urlString = card.bookingURL, !urlString.isEmpty {
                HStack(alignment: .center, spacing: DS.Space.s) {
                    Text(urlString)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: DS.Space.s)
                    if card.hasConfirmedLink == true || card.canShare == true {
                        Button("Copy Booking Link") {
                            _ = BookingCenter.shared.copyLink(confirm: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("assistant.card.booking_link.copy")
                    }
                }
            } else if let note = card.bookingNote, !note.isEmpty {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            let types = (card.bookingTypes ?? []).filter { $0.active != false }
            ForEach(Array(types.enumerated()), id: \.offset) { _, item in
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                        if let minutes = item.durationMinutes {
                            Text("\(minutes) min")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if let itemURL = item.url, !itemURL.isEmpty {
                        Button("Copy") {
                            BookingCenter.copy(itemURL)
                            ToastCenter.shared.notify("Link copied")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
    }

    private func metricCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    private func dateTimeLabel(date: String, weekday: String?, time: String?) -> String {
        let day = dayLabel(date: date, weekday: weekday)
        guard let time, !time.isEmpty else { return day }
        let clocks = time.components(separatedBy: "–").map { $0.trimmingCharacters(in: .whitespaces) }
        let shown = clocks.count == 2 ? clockRange(date: date, start: clocks[0], end: clocks[1]) : time
        return day + " · " + shown
    }

    private func dayLabel(date: String, weekday: String?) -> String {
        let calendar = AssistantLocalDay.calendar()
        guard let day = try? AssistantLocalDay.date(date, calendar: calendar) else {
            return weekday.map { "\($0) \(date)" } ?? date
        }
        let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale,
                                     calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? style : style.year())
    }

    private func clockRange(date: String, start: String, end: String) -> String {
        let calendar = AssistantLocalDay.calendar()
        guard let day = try? AssistantLocalDay.date(date, calendar: calendar),
              let first = try? AssistantFreeTime.time(start, day: day, calendar: calendar),
              let last = try? AssistantFreeTime.time(end, day: day, calendar: calendar),
              first < last else { return start + "–" + end }
        let style = Date.IntervalFormatStyle(date: .omitted, time: .shortened, locale: locale,
                                             calendar: calendar, timeZone: calendar.timeZone)
        return style.format(first..<last)
    }

    private func workoutTrailing(_ workout: AssistantCard.WorkoutItem) -> String {
        var parts = ["\(workout.durationMinutes)m"]
        if let km = workout.distanceKm { parts.append(String(format: "%.1f km", km)) }
        if let hr = workout.avgHeartRate { parts.append("\(hr) bpm") }
        return parts.joined(separator: " · ")
    }

    private func formattedMetric(_ value: Double, unit: String) -> String {
        let numberText = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
        return unit.isEmpty ? numberText : "\(numberText) \(unit)"
    }

    private func formattedSleep(hours: Double) -> String {
        let totalMinutes = max(0, Int((hours * 60).rounded()))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return m == 0 ? "\(h)h asleep" : "\(h)h \(m)m asleep"
    }
}

#if DEBUG && os(iOS)
struct AssistantCardAlignmentPreview: View {
    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.m) {
                AssistantCardView(card: AssistantCard(kind: "tasks", title: "Tasks", openCount: 3))
                AssistantCardView(card: AssistantCard(kind: "tasks",
                                                     title: "Tasks to finish before the end of the week",
                                                     openCount: 6, overdueCount: 2))
            }
            .padding()
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)
        }
    }
}
#endif

#endif
