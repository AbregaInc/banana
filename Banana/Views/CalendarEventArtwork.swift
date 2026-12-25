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
    var location: String? = nil
    var ribbonInset: CGFloat { ribbons.count > 1 ? DS.Event.calendarDot + DS.Space.xs : 0 }
}

struct CalendarEventArtwork: View {
    enum Layout { case desktop, mobile }
    let paint: CalendarEventPaint
    let height: CGFloat
    let layout: Layout
    var showsIcon = true

    @ViewBuilder var body: some View {
        switch layout {
        case .desktop: desktop
        case .mobile: mobile
        }
    }

    private var desktop: some View {
        let tint = paint.tint, ink = DS.Event.ink(paint.tint), ribbons = paint.ribbons
        let twoLine = height >= DS.Event.twoLineMinHeight
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: DS.Space.xs) {
                if paint.isTask {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : "circle")
                        .font(DS.Typeface.small(.semibold))
                } else if paint.completed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DS.Typeface.small(.semibold))
                } else if paint.skipped {
                    Image(systemName: "xmark.circle")
                        .font(DS.Typeface.small(.semibold))
                } else if showsIcon {
                    Image(systemName: paint.icon)
                        .font(DS.Typeface.small(.semibold))
                }
                if paint.othersDeclined { OthersDeclinedMark() }
                if twoLine {
                    Text(paint.title)
                        .font(DS.Typeface.eventTitle)
                        .strikethrough(paint.completed || paint.skipped, color: .secondary)
                        .lineLimit(max(1, Int((height - 20) / 13)))
                } else {
                    let title = Text(paint.title).font(DS.Typeface.eventTitle)
                    let start = Text("  \(paint.startText)").font(DS.Typeface.eventMeta)
                    Text("\(title)\(start)")
                        .strikethrough(paint.completed || paint.skipped, color: .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if twoLine {
                if let returnCaption = paint.returnCaption {
                    Label(returnCaption,
                          systemImage: "house")
                        .font(DS.Typeface.eventMeta.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                } else {
                    Text(paint.timeRange)
                        .font(DS.Typeface.eventMeta)
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(ink)
        .padding(.leading, DS.Space.s + paint.ribbonInset)
        .padding(.trailing, DS.Space.xs)
        .padding(.vertical, twoLine ? DS.Space.xs : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: twoLine ? .topLeading : .leading)
        .background(tint.opacity(paint.fillOpacity))
        .overlay(alignment: .leading) {
            EventRibbons(colors: ribbons, opacity: paint.showsAsFree ? 0.4 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
        .freeBlockTreatment(paint.showsAsFree, tint: tint, cornerRadius: DS.Radius.block)
        .eventReplyTreatment(tentative: paint.tentative, needsAction: paint.needsAction, tint: tint, cornerRadius: DS.Radius.block)
        .opacity(paint.completed ? 0.55 : (paint.skipped ? 0.4 : 1))
    }

    private var mobile: some View {
        let color = paint.tint, ink = DS.Event.ink(paint.tint), ribbons = paint.ribbons
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if paint.isTask {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : "circle")
                        .font(DS.Typeface.small(.semibold))
                        .foregroundStyle(ink)
                } else if !paint.isEvent {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : (paint.skipped ? "xmark.circle" : paint.icon))
                        .font(DS.Typeface.small(.semibold))
                        .foregroundStyle(ink)
                }
                if paint.othersDeclined { OthersDeclinedMark() }
                let title = Text(paint.title)
                    .font(DS.Typeface.eventTitle)
                    .foregroundStyle(.primary)
                    .strikethrough(paint.completed || paint.skipped, color: .secondary)
                    .lineLimit(height >= 76 ? 3 : (height >= 40 ? 2 : 1))
                if height < 40, paint.hasScheduledTime, paint.isMoment {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            title.fixedSize()
                            Text(paint.start, format: .dateTime.hour().minute())
                                .font(DS.Typeface.eventMeta)
                                .foregroundStyle(ink)
                                .lineLimit(1)
                                .fixedSize()
                                .accessibilityIdentifier("grid.cueTime")
                        }
                        title.truncationMode(.tail)
                    }
                } else {
                    title
                }
                Spacer(minLength: 0)
            }
            if let returnCaption = paint.returnCaption {
                Label(returnCaption, systemImage: "house")
                .font(DS.Typeface.small(.semibold, design: .rounded))
                .foregroundStyle(Color.primary)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
            } else if height >= 40 {
                Text(paint.timeRange)
                    .font(DS.Typeface.eventMeta)
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            if height >= 64, let location = paint.location {
                Text(location)
                    .font(DS.Typeface.small(design: .rounded))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
        }
        .padding(.leading, DS.Space.s + paint.ribbonInset)
        .padding(.trailing, DS.Space.xs)
        .padding(.vertical, height < 16 ? 0 : DS.Space.hair)
        .opacity(height < 9 ? 0 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height, alignment: .topLeading)
        .background(
            color.opacity(paint.fillOpacity),
            in: RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
        .overlay(alignment: .leading) {
            EventRibbons(colors: ribbons, opacity: paint.showsAsFree ? 0.4 : 1, cornerRadius: 1.5)
                .padding(.vertical, 2)
        }
        .freeBlockTreatment(paint.showsAsFree, tint: color, cornerRadius: DS.Radius.block)
        .eventReplyTreatment(tentative: paint.tentative, needsAction: paint.needsAction, tint: color, cornerRadius: DS.Radius.block)
        .opacity(paint.completed || paint.skipped ? 0.55 : 1)
    }
}
