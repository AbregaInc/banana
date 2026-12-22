import SwiftUI
import WidgetKit

struct AgendaEntry: TimelineEntry {
    let date: Date
    let agenda: WidgetAgenda?
}

struct AgendaProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgendaEntry {
        AgendaEntry(date: Date(), agenda: .sample(now: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (AgendaEntry) -> Void) {
        let agenda = WidgetAgenda.load() ?? (context.isPreview ? .sample(now: Date()) : nil)
        completion(AgendaEntry(date: Date(), agenda: agenda))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgendaEntry>) -> Void) {
        let now = Date()
        let agenda = WidgetAgenda.load()
        var dates = [now] + (agenda?.changePoints(after: now) ?? [])
        for step in 1...16 { dates.append(now.addingTimeInterval(Double(step) * 900)) }
        let entries = Array(Set(dates)).sorted().map { AgendaEntry(date: $0, agenda: agenda) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(4 * 3600))))
    }
}

enum WidgetTime {
    static func clock(_ date: Date) -> String { TimeRangeText.time(date) }

    static func timing(_ event: WidgetAgenda.Event, at now: Date) -> AgendaEventTiming {
        AgendaEventTiming(start: event.start, end: event.end, now: now)
    }

    static func start(_ timing: AgendaEventTiming, relativeTo day: Date) -> String {
        let time = clock(timing.start)
        guard let label = timing.dayLabel(relativeTo: day) else { return time }
        return "\(label) · \(time)"
    }

    static func departure(_ leave: Date, relativeTo day: Date? = nil, now: Date) -> String {
        let calendar = Calendar.current
        if let day, calendar.isDate(leave, inSameDayAs: day) { return "Leave \(clock(leave))" }
        let label = calendar.isDate(leave, inSameDayAs: now) ? "today" : leave.formatted(.dateTime.weekday(.abbreviated))
        return "Leave \(label) \(clock(leave))"
    }

    static func status(_ event: WidgetAgenda.Event, at now: Date, relativeTo day: Date) -> String {
        let timing = timing(event, at: now)
        if timing.ongoing { return "Now · until \(clock(event.end))" }
        let time = start(timing, relativeTo: day)
        guard let leave = timing.upcomingDeparture(event.leaveBy) else { return time }
        return "\(time) · \(departure(leave, relativeTo: event.start, now: now))"
    }

    static func detail(_ event: WidgetAgenda.Event) -> String? {
        if event.isVirtual { return event.joinURL != nil ? "Video call" : nil }
        guard let address = event.location?.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty, address.caseInsensitiveCompare(event.title) != .orderedSame else { return nil }
        return address
    }
}

struct CalendarBar: View {
    let hex: String?
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(CalendarColor.color(hex: hex) ?? .secondary)
            .frame(width: 3)
    }
}

private func upcoming(_ agenda: WidgetAgenda?, at now: Date) -> [WidgetAgenda.Event] {
    guard let agenda else { return [] }
    let focus = agenda.focus(at: now)
    let rest = agenda.events.filter { $0.end > now && $0.id != focus?.id }.sorted { $0.start < $1.start }
    return (focus.map { [$0] } ?? []) + rest
}

struct NextMeetingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BananaNextMeeting", provider: AgendaProvider()) { entry in
            FamilyReader { NextMeetingView(entry: entry, family: $0) }
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("Next meeting")
        .description("What's next, and when to leave for it.")
        .supportedFamilies([.accessoryRectangular, .accessoryInline, .accessoryCircular, .systemSmall])
    }
}

struct FamilyReader<Content: View>: View {
    @Environment(\.widgetFamily) private var family
    @ViewBuilder let content: (WidgetFamily) -> Content
    var body: some View { content(family) }
}

struct NextMeetingView: View {
    let entry: AgendaEntry
    let family: WidgetFamily

    var body: some View {
        let event = entry.agenda?.focus(at: entry.date)
        switch family {
        case .accessoryInline: inline(event)
        case .accessoryCircular: circular(event)
        case .systemSmall: small(event)
        default: rectangular(event)
        }
    }

    @ViewBuilder private func inline(_ event: WidgetAgenda.Event?) -> some View {
        if let event {
            let timing = WidgetTime.timing(event, at: entry.date)
            if let leave = timing.upcomingDeparture(event.leaveBy) {
                Label("\(WidgetTime.departure(leave, relativeTo: entry.date, now: entry.date)) · \(event.title)", systemImage: event.travelSymbol ?? "car.fill")
            } else {
                let time = timing.ongoing ? "Now" : WidgetTime.start(timing, relativeTo: entry.date)
                Label("\(time) · \(event.title)", systemImage: "calendar")
            }
        } else {
            Label("No more meetings", systemImage: "calendar")
        }
    }

    @ViewBuilder private func rectangular(_ event: WidgetAgenda.Event?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let event {
                let timing = WidgetTime.timing(event, at: entry.date)
                let status = WidgetTime.status(event, at: entry.date, relativeTo: entry.date)
                ViewThatFits(in: .horizontal) {
                    Text(status)
                    if let leave = timing.upcomingDeparture(event.leaveBy) {
                        Text(WidgetTime.departure(leave, now: entry.date))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(status)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .widgetAccentable()
                Text(event.title)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .allowsTightening(true)
            } else {
                Label("No more meetings", systemImage: "calendar").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private func circular(_ event: WidgetAgenda.Event?) -> some View {
        if let event {
            let timing = WidgetTime.timing(event, at: entry.date)
            let leave = timing.upcomingDeparture(event.leaveBy)
            VStack(spacing: 0) {
                Image(systemName: leave != nil ? (event.travelSymbol ?? "car.fill") : "calendar").font(.caption)
                Text(timing.ongoing ? "Now" : TimeRangeText.clockOnly(leave ?? event.start))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(event.title), \(WidgetTime.status(event, at: entry.date, relativeTo: entry.date))")
        } else {
            Image(systemName: "calendar").accessibilityLabel("No more meetings")
        }
    }

    @ViewBuilder private func small(_ event: WidgetAgenda.Event?) -> some View {
        if let event {
            let timing = WidgetTime.timing(event, at: entry.date)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle().fill(CalendarColor.color(hex: event.colorHex) ?? .secondary).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    let time = timing.ongoing ? "until \(WidgetTime.clock(event.end))" : WidgetTime.clock(event.start)
                    Text("\(timing.heading()) · \(time)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(event.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(4)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                AgendaEventFooter(event: event, date: entry.date)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("No more meetings").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct AgendaEventFooter: View {
    let event: WidgetAgenda.Event
    let date: Date

    var body: some View {
        if let leave = WidgetTime.timing(event, at: date).upcomingDeparture(event.leaveBy) {
            Label {
                Text(WidgetTime.departure(leave, relativeTo: event.start, now: date))
            } icon: {
                Image(systemName: event.travelSymbol ?? "car.fill").foregroundStyle(DS.Palette.travel)
            }
            .font(.caption.weight(.semibold))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        } else if let detail = WidgetTime.detail(event) {
            Label(detail, systemImage: event.isVirtual ? "video.fill" : "mappin")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct DayGridWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BananaDayGrid", provider: AgendaProvider()) { entry in
            FamilyReader { AgendaListView(entry: entry, family: $0) }
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("Up next")
        .description("Your next meetings, and when to leave.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct AgendaListView: View {
    let entry: AgendaEntry
    let family: WidgetFamily

    var body: some View {
        let events = upcoming(entry.agenda, at: entry.date)
        if let first = events.first {
            if family == .systemLarge { large(first, rest: Array(events.dropFirst())) }
            else { medium(first, rest: Array(events.dropFirst().prefix(3))) }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.date.formatted(.dateTime.weekday(.wide).day()).uppercased())
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("No more meetings").font(.headline)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func medium(_ first: WidgetAgenda.Event, rest: [WidgetAgenda.Event]) -> some View {
        let timing = WidgetTime.timing(first, at: entry.date)
        return HStack(alignment: .top, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                CalendarBar(hex: first.colorHex)
                VStack(alignment: .leading, spacing: 3) {
                    Text(timing.heading())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(first.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(3)
                        .minimumScaleFactor(0.75)
                        .allowsTightening(true)
                    Text(first.start <= entry.date ? "until \(WidgetTime.clock(first.end))" : WidgetTime.clock(first.start))
                        .font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
                    Spacer(minLength: 0)
                    AgendaEventFooter(event: first, date: entry.date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !rest.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    rows(rest, startingOn: timing.displayDay, titleLines: rest.count < 3 ? 2 : 1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func large(_ first: WidgetAgenda.Event, rest: [WidgetAgenda.Event]) -> some View {
        let day = WidgetTime.timing(first, at: entry.date).displayDay
        return VStack(alignment: .leading, spacing: 8) {
            Text(day.formatted(.dateTime.weekday(.wide).month().day()))
                .font(.caption.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            hero(first, titleLines: 2)
            if !rest.isEmpty {
                Divider()
                rows(Array(rest.prefix(5)), startingOn: day, titleLines: 1)
            }
            Spacer(minLength: 0)
        }
    }

    private func hero(_ event: WidgetAgenda.Event, titleLines: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            CalendarBar(hex: event.colorHex)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(titleLines)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                Text(WidgetTime.status(event, at: entry.date, relativeTo: WidgetTime.timing(event, at: entry.date).displayDay))
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                if let detail = WidgetTime.detail(event) {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func rows(_ events: [WidgetAgenda.Event], startingOn firstDay: Date, titleLines: Int) -> some View {
        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
            let day = index == 0 ? firstDay : WidgetTime.timing(events[index - 1], at: entry.date).displayDay
            row(event, relativeTo: day, titleLines: titleLines)
        }
    }

    private func row(_ event: WidgetAgenda.Event, relativeTo day: Date, titleLines: Int) -> some View {
        let timing = WidgetTime.timing(event, at: entry.date)
        let time = timing.ongoing ? "Now · until \(WidgetTime.clock(event.end))" : WidgetTime.start(timing, relativeTo: day)
        return HStack(alignment: .top, spacing: 7) {
            CalendarBar(hex: event.colorHex).frame(height: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(time)
                        .accessibilityLabel(timing.ongoing ? time : event.start.formatted(date: .abbreviated, time: .shortened))
                        .monospacedDigit()
                        .layoutPriority(1)
                    if event.isTentative {
                        Image(systemName: "questionmark.circle")
                            .accessibilityLabel("Tentative")
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Text(event.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(titleLines)
                    .foregroundStyle(event.showsAsFree ? .secondary : .primary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension WidgetAgenda {
    static func sample(now: Date) -> WidgetAgenda {
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        func event(_ id: String, _ title: String, _ start: Double, _ minutes: Double, _ color: String,
                   location: String? = nil, virtual: Bool = false, leave: Double? = nil,
                   tentative: Bool = false, free: Bool = false) -> Event {
            .init(id: id, title: title, start: at(start), end: at(start + minutes), colorHex: color,
                  location: location, isVirtual: virtual,
                  joinURL: virtual ? URL(string: "https://meet.google.com/abc-defg-hij") : nil,
                  leaveBy: leave.map(at), travelMinutes: leave.map { Int(start - $0) },
                  isTentative: tentative, showsAsFree: free)
        }
        return WidgetAgenda(generatedAt: now, events: [
            event("1", "Quarterly planning review with the product and design leads", 25, 60, "#1A73E8",
                  location: "500 Howard St, San Francisco", leave: 5),
            event("2", "1:1 with Sam", 120, 30, "#33B679", virtual: true, tentative: true),
            event("3", "Lunch with Maya", 165, 60, "#F4511E", location: "Tartine, 18th St"),
            event("4", "Board prep", 240, 45, "#1A73E8", virtual: true),
            event("5", "Dinner", 330, 90, "#F4511E", free: true),
            event("6", "Morning run", 60 * 20, 60, "#8E24AA"),
            event("7", "Design sync", 60 * 23, 30, "#1A73E8", virtual: true),
        ])
    }
}

#if DEBUG && os(iOS)
struct WidgetGalleryView: View {
    var body: some View {
        let now = Date()
        let entry = AgendaEntry(date: now, agenda: WidgetAgenda.load() ?? .sample(now: now))
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !ProcessInfo.processInfo.arguments.contains("--home-only") {
                    Text("Lock Screen").font(.headline)
                    HStack(spacing: 12) {
                        lock { NextMeetingView(entry: entry, family: .accessoryRectangular) }
                            .frame(width: 172, height: 76)
                        lock { NextMeetingView(entry: entry, family: .accessoryCircular) }
                            .frame(width: 76, height: 76)
                            .clipShape(Circle())
                    }
                    lock { NextMeetingView(entry: entry, family: .accessoryInline) }
                        .frame(width: 300, height: 26)
                }
                Text("Home Screen").font(.headline)
                home { NextMeetingView(entry: entry, family: .systemSmall) }
                    .frame(width: 170, height: 170)
                home { AgendaListView(entry: entry, family: .systemMedium) }
                    .frame(width: 364, height: 170)
                home { AgendaListView(entry: entry, family: .systemLarge) }
                    .frame(width: 364, height: 382)
            }
            .padding()
        }
        .background(LinearGradient(colors: [Color(red: 0.12, green: 0.2, blue: 0.35),
                                            Color(red: 0.35, green: 0.18, blue: 0.3)],
                                   startPoint: .top, endPoint: .bottom))
        .preferredColorScheme(.dark)
    }

    private func lock(@ViewBuilder _ content: () -> some View) -> some View {
        content().foregroundStyle(.white)
    }

    private func home(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(16)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
#endif
