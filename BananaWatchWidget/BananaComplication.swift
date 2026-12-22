import WidgetKit
import SwiftUI
import OSLog

private let complicationLog = Logger(
    subsystem: "com.boris.banana.watchkitapp.watchface",
    category: "timeline"
)

@main
struct BananaComplicationBundle: WidgetBundle {
    var body: some Widget { BananaComplication() }
}

struct BananaEntry: TimelineEntry {
    let date: Date
    let items: [WatchCalendarItem]
}

struct BananaProvider: TimelineProvider {
    private static func previewItems(at date: Date) -> [WatchCalendarItem] {
        [
            WatchCalendarItem(
                id: "preview-1", title: "Design review",
                start: date.addingTimeInterval(12 * 60),
                end: date.addingTimeInterval(42 * 60),
                location: "Studio 4"),
            WatchCalendarItem(
                id: "preview-2", title: "Lunch with Ana",
                start: date.addingTimeInterval(75 * 60),
                end: date.addingTimeInterval(135 * 60),
                location: nil),
        ]
    }

    func placeholder(in context: Context) -> BananaEntry {
        let date = Date.now
        return BananaEntry(date: date, items: Self.previewItems(at: date))
    }

    func getSnapshot(in context: Context, completion: @escaping (BananaEntry) -> Void) {
        complicationLog.notice("snapshot requested preview=\(context.isPreview)")
        let date = Date.now
        let stored = WatchCalendarSnapshotStore.load()
        let source = context.isPreview && stored.isEmpty ? Self.previewItems(at: date) : stored
        completion(BananaEntry(
            date: date,
            items: WatchCalendarSnapshotStore.upcoming(from: source, at: date)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BananaEntry>) -> Void) {
        let date = Date.now
        let stored = WatchCalendarSnapshotStore.load()
        let entry = BananaEntry(
            date: date,
            items: WatchCalendarSnapshotStore.upcoming(from: stored, at: date))
        let nextBoundary = stored
            .flatMap { [$0.start, $0.end] }
            .filter { $0 > date }
            .min()
        let hourly = date.addingTimeInterval(3_600)
        let refresh = min(nextBoundary ?? hourly, hourly)
        complicationLog.notice("live timeline requested; next refresh=\(refresh, privacy: .public)")
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }
}

struct BananaComplication: Widget {
    private static let kind = WatchCalendarSnapshotStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: BananaProvider()) { entry in
            BananaComplicationView(entry: entry)
        }
        .configurationDisplayName("Next events")
        .description("See your next one or two calendar events.")
        #if os(watchOS)
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
        #else
        .supportedFamilies([.accessoryCircular, .accessoryInline, .accessoryRectangular])
        #endif
    }
}

struct BananaComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BananaEntry

    private func time(_ item: WatchCalendarItem, relativeTo reference: Date? = nil) -> String {
        let timing = AgendaEventTiming(start: item.start, end: item.end, now: entry.date)
        if timing.ongoing { return "Now" }
        if !Calendar.current.isDate(item.start, inSameDayAs: reference ?? entry.date) {
            return item.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return item.start.formatted(date: .omitted, time: .shortened)
    }

    private var summary: String {
        guard let first = entry.items.first else { return "No upcoming events" }
        return "\(time(first)), \(first.title)"
    }

    private func eventRow(_ item: WatchCalendarItem, lines: Int, relativeTo day: Date? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(time(item, relativeTo: day))
                .accessibilityLabel(time(item))
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
                .widgetAccentable()
            Text(item.title).lineLimit(lines)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    BananaLogo().padding(4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Agenda")
                .accessibilityValue(summary)
            #if os(watchOS)
            case .accessoryCorner:
                BananaLogo().padding(3)
                    .widgetLabel { Text(entry.items.first.map { time($0) } ?? "Agenda") }
                    .accessibilityLabel("Agenda")
                    .accessibilityValue(summary)
            #endif
            case .accessoryInline:
                if !entry.items.isEmpty {
                    Text(summary).lineLimit(1)
                } else {
                    Label {
                        Text("No upcoming events")
                    } icon: {
                        BananaLogo().frame(width: 14, height: 14)
                    }
                }
            case .accessoryRectangular:
                if entry.items.isEmpty {
                    HStack(spacing: 7) {
                        BananaLogo().frame(width: 24, height: 24)
                        Text("No upcoming events")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        if let item = entry.items.first {
                            eventRow(item, lines: entry.items.count == 1 ? 2 : 1)
                                .font(.caption.weight(.semibold))
                                .layoutPriority(1)
                        }
                        if entry.items.count > 1 {
                            eventRow(entry.items[1], lines: 1, relativeTo: max(entry.items[0].start, entry.date))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            default:
                BananaLogo()
            }
        }
        .widgetURL(URL(string: "bananawatch://agenda"))
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct BananaLogo: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    @ViewBuilder
    var body: some View {
        if renderingMode == .fullColor {
            Image("ComplicationIcon")
                .resizable()
                .scaledToFit()
        } else {
            Image("BananaMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.primary)
                .widgetAccentable()
        }
    }
}
