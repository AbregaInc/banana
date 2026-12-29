import SwiftUI

struct CalendarEventPaint: Equatable {
    var title: String
    var start: Date
    var startText: String
    var timeRange: String
    var icon: String
    var isTask: Bool = false
    var isEvent: Bool = true
    var isMoment: Bool = false
    var hasScheduledTime: Bool = true
    var completed: Bool = false
    var skipped: Bool = false
    var othersDeclined: Bool = false
    var showsAsFree: Bool = false
    var tentative: Bool = false
    var needsAction: Bool = false
    var tint: Color = .blue
    var ribbons: [Color] = [.blue]
    var fillOpacity: Double = DS.Event.fill
    var returnCaption: String? = nil
    var inlineArrival: String? = nil
    var location: String? = nil
    var emphasis: CalendarEmphasis = .usual
    var conflict = false
    var selected = false
    var reservesSyncBadge = false

    var trailingInset: CGFloat { DS.Space.xs + (reservesSyncBadge ? DS.Event.syncBadgeWidth : 0) }

    func ink(increasedContrast: Bool) -> Color {
        let opacity = emphasis.textOpacity(selected: selected, increasedContrast: increasedContrast)
        return opacity == 1 ? .primary : Color.primary.opacity(opacity)
    }

    func textLayout(height: CGFloat, desktop: Bool, typeSize: DynamicTypeSize) -> DS.Event.TextLayout {
        DS.Event.TextLayout(height: height, desktop: desktop, hasLocation: location != nil,
                            typeSize: typeSize, hasArrival: returnCaption != nil)
    }

    func symbols(layout: DS.Event.TextLayout, showsIcon: Bool, distinguish: Bool) -> (title: String?, time: String?) {
        let status = CalendarEventStatus(completed: completed, skipped: skipped, task: isTask, conflict: conflict,
                                         needsReply: needsAction, tentative: tentative, free: showsAsFree)
        let meaningful = showsIcon && (!isEvent || icon != "calendar")
        let besideTime = layout.showsTime && returnCaption == nil && !timeRange.isEmpty
        return status.symbols(besideTime: besideTime, distinguish: distinguish, fallback: meaningful ? icon : nil)
    }

    struct ClockLine {
        let text: String
        let symbol: String?
        let home: Bool
        let allowsStartOnly: Bool
    }

    func clockLine(layout: DS.Event.TextLayout, desktop: Bool, symbol: String?) -> ClockLine? {
        if let returnCaption, !desktop || layout.showsTime {
            return ClockLine(text: returnCaption, symbol: "house", home: true, allowsStartOnly: false)
        }
        guard layout.showsTime, !timeRange.isEmpty else { return nil }
        return ClockLine(text: timeRange, symbol: symbol, home: false, allowsStartOnly: hasScheduledTime)
    }

    func inlineTime(layout: DS.Event.TextLayout, desktop: Bool) -> String? {
        guard !layout.showsTime else { return nil }
        if !desktop, let inlineArrival { return inlineArrival }
        guard hasScheduledTime, desktop ? !startText.isEmpty : isMoment else { return nil }
        return startLabel
    }

    var startLabel: String {
        guard hasScheduledTime else { return "" }
        return startText.isEmpty ? TimeRangeText.time(start) : startText
    }

    var ribbonInset: CGFloat { ribbons.count > 1 ? DS.Event.calendarDot + DS.Space.xs : 0 }
}

struct CalendarEventArtwork: View {
    enum Layout { case desktop, mobile }
    let paint: CalendarEventPaint
    let height: CGFloat
    let layout: Layout
    var showsIcon = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish

    @Environment(\.dynamicTypeSize) private var typeSize

    private var desktop: Bool { layout == .desktop }
    private var ink: Color { paint.ink(increasedContrast: contrast == .increased) }

    var body: some View {
        let metrics = paint.textLayout(height: height, desktop: desktop, typeSize: typeSize)
        let symbols = paint.symbols(layout: metrics, showsIcon: desktop ? showsIcon : !paint.isEvent, distinguish: distinguish)
        let block = RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous)
        let tint = paint.tint
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            if metrics.showsText {
                header(metrics, symbol: symbols.title)
                detail(metrics, symbol: symbols.time)
            }
        }
        .foregroundStyle(ink)
        .padding(.leading, DS.Space.s + paint.ribbonInset)
        .padding(.trailing, paint.trailingInset)
        .padding(.vertical, metrics.verticalInset)
        .frame(maxWidth: .infinity, maxHeight: desktop ? .infinity : nil,
               alignment: metrics.centerSingleLine ? .leading : .topLeading)
        .frame(height: desktop ? nil : height, alignment: .topLeading)
        .background(tint.opacity(paint.fillOpacity))
        .overlay(alignment: .leading) {
            EventRibbons(colors: paint.ribbons, opacity: paint.showsAsFree ? 0.4 : 1)
        }
        .clipShape(block)
        .freeBlockTreatment(paint.showsAsFree, tint: tint, cornerRadius: DS.Radius.block)
        .eventReplyTreatment(tentative: paint.tentative, needsAction: paint.needsAction,
                             tint: tint, cornerRadius: DS.Radius.block)
    }

    private func header(_ metrics: DS.Event.TextLayout, symbol: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            if let symbol {
                Image(systemName: symbol)
                    .font(DS.Typeface.small(.semibold))
                    .accessibilityHidden(true)
            }
            if paint.othersDeclined { OthersDeclinedMark() }
            let title = Text(paint.title)
                .font(DS.Typeface.eventTitle)
                .strikethrough(paint.completed || paint.skipped, color: .secondary)
                .lineLimit(metrics.titleLines)
            if let clock = paint.inlineTime(layout: metrics, desktop: desktop) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                        let time = Text(clock)
                            .font(DS.Typeface.eventMeta)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityIdentifier("grid.cueTime")
                        if !desktop { time }
                        title.fixedSize()
                        if desktop { time }
                    }
                    title.truncationMode(.tail)
                }
            } else {
                title
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func detail(_ metrics: DS.Event.TextLayout, symbol: String?) -> some View {
        if let line = paint.clockLine(layout: metrics, desktop: desktop, symbol: symbol) {
            let homeFont = desktop ? DS.Typeface.eventMeta.weight(.semibold) : DS.Typeface.small(.semibold, design: .rounded)
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.hair) {
                if let mark = line.symbol {
                    Image(systemName: mark)
                        .font(line.home ? homeFont : DS.Typeface.small(.semibold))
                        .accessibilityHidden(true)
                }
                ViewThatFits(in: .horizontal) {
                    Text(line.text).fixedSize()
                    if line.allowsStartOnly { Text(paint.startLabel).fixedSize() }
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            .font(line.home ? homeFont : DS.Typeface.eventMeta)
            .foregroundStyle(line.home ? Color.primary : ink)
            .lineLimit(1)
        }
        if metrics.showsLocation, let location = paint.location {
            Text(location)
                .font(DS.Typeface.small(design: .rounded))
                .lineLimit(1)
        }
    }
}
