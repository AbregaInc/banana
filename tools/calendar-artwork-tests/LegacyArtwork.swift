import SwiftUI

struct LegacyCalendarEventArtwork: View {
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
        let tint = paint.tint, ribbons = paint.ribbons
        let twoLine = height >= DS.Event.twoLineMinHeight
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: DS.Space.xs) {
                if paint.isTask {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 9, weight: .semibold))
                } else if paint.completed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9, weight: .semibold))
                } else if paint.skipped {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 9, weight: .semibold))
                } else if showsIcon {
                    Image(systemName: paint.icon)
                        .font(.system(size: 9, weight: .semibold))
                }
                if paint.othersDeclined { LegacyOthersDeclinedMark() }
                if twoLine {
                    Text(paint.title)
                        .font(DS.Typeface.eventTitle)
                        .strikethrough(paint.completed || paint.skipped, color: .secondary)
                        .lineLimit(max(1, Int((height - 20) / 13)))
                } else {
                    (Text(paint.title).font(DS.Typeface.eventTitle)
                        + Text("  \(paint.startText)").font(DS.Typeface.eventMeta).foregroundColor(tint.opacity(0.75)))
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
                        .foregroundStyle(DS.Palette.travel)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                } else {
                    Text(paint.timeRange)
                        .font(DS.Typeface.eventMeta)
                        .foregroundStyle(tint.opacity(0.8))
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(tint)
        .padding(.leading, DS.Space.s + CGFloat(max(ribbons.count - 1, 0)) * 4)
        .padding(.trailing, DS.Space.xs)
        .padding(.vertical, twoLine ? DS.Space.xs : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: twoLine ? .topLeading : .leading)
        .background(tint.opacity(paint.fillOpacity))
        .overlay(alignment: .leading) {
            LegacyEventRibbons(colors: ribbons, opacity: paint.showsAsFree ? 0.4 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
        .legacyFreeBlockTreatment(paint.showsAsFree, tint: tint, cornerRadius: DS.Radius.block)
        .legacyEventReplyTreatment(tentative: paint.tentative, needsAction: paint.needsAction, tint: tint, cornerRadius: DS.Radius.block)
        .opacity(paint.completed ? 0.55 : (paint.skipped ? 0.4 : 1))
    }

    private var mobile: some View {
        let color = paint.tint, ribbons = paint.ribbons
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if paint.isTask {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(color)
                } else if !paint.isEvent {
                    Image(systemName: paint.completed ? "checkmark.circle.fill" : (paint.skipped ? "xmark.circle" : paint.icon))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(color)
                }
                if paint.othersDeclined { LegacyOthersDeclinedMark() }
                Text(paint.title)
                    .font(height < 20 ? .system(size: 9, weight: .semibold) : DS.Typeface.eventTitle)
                    .foregroundStyle(.primary)
                    .strikethrough(paint.completed || paint.skipped, color: .secondary)
                    .lineLimit(height >= 76 ? 3 : (height >= 40 ? 2 : 1))
                if height < 40, paint.hasScheduledTime, paint.isMoment {
                    Text(paint.start, format: .dateTime.hour().minute())
                        .font(DS.Typeface.eventMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(1)
                        .accessibilityIdentifier("grid.cueTime")
                }
                Spacer(minLength: 0)
            }
            if let returnCaption = paint.returnCaption {
                Label(returnCaption, systemImage: "house")
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(DS.Palette.travel)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
            } else if height >= 40 {
                Text(paint.timeRange)
                    .font(DS.Typeface.eventMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if height >= 64, let location = paint.location {
                Text(location)
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, DS.Space.s + CGFloat(max(ribbons.count - 1, 0)) * 4)
        .padding(.trailing, DS.Space.xs)
        .padding(.vertical, height < 16 ? 0 : DS.Space.hair)
        .opacity(height < 9 ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            color.opacity(paint.fillOpacity),
            in: RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
        .overlay(alignment: .leading) {
            LegacyEventRibbons(colors: ribbons, opacity: paint.showsAsFree ? 0.4 : 1, cornerRadius: 1.5)
                .padding(.vertical, 2)
        }
        .legacyFreeBlockTreatment(paint.showsAsFree, tint: color, cornerRadius: DS.Radius.block)
        .legacyEventReplyTreatment(tentative: paint.tentative, needsAction: paint.needsAction, tint: color, cornerRadius: DS.Radius.block)
        .opacity(paint.completed || paint.skipped ? 0.55 : 1)
    }
}

struct LegacyEventRibbons: View {
    let colors: [Color]
    var opacity: Double = 1
    var cornerRadius: CGFloat = 0

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(color.opacity(opacity))
                    .frame(width: DS.Event.spineWidth)
            }
        }
    }
}

struct LegacyOthersDeclinedMark: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(DS.Palette.accent)
            .help("Everyone else declined")
            .accessibilityLabel("Everyone else declined")
    }
}

struct LegacyTentativeStripes: Shape {
    var spacing: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
        return path
    }
}

extension View {
    @ViewBuilder
    func legacyEventReplyTreatment(tentative: Bool, needsAction: Bool, tint: Color,
                             cornerRadius: CGFloat = 4) -> some View {
        if tentative {
            overlay {
                LegacyTentativeStripes()
                    .stroke(tint.opacity(DS.Tint.strong), lineWidth: 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .allowsHitTesting(false)
            }
        } else if needsAction {
            overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(tint.opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        } else {
            self
        }
    }
}

extension View {
    @ViewBuilder
    func legacyFreeBlockTreatment(_ isFree: Bool, tint: Color, cornerRadius: CGFloat = 4) -> some View {
        overlay {
            if isFree {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        tint.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
            }
        }
    }
}
