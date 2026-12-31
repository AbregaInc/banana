import SwiftUI

struct EventRibbons: View {
    let colors: [Color]
    var opacity: Double = 1

    var body: some View {
        if colors.count > 1 {
            VStack(spacing: DS.Space.hair) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                    Circle()
                        .fill(color.opacity(opacity))
                        .frame(width: DS.Event.calendarDot, height: DS.Event.calendarDot)
                }
            }
            .padding(.leading, DS.Space.xs)
            .padding(.top, DS.Space.xs)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

struct OthersDeclinedMark: View {
    var body: some View {
        let badge = DS.FilledControl(DS.Palette.warning)
        Image(systemName: "exclamationmark.triangle.fill")
            .font(DS.Typeface.small(.semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(badge.foreground, badge.background)
            .help("Everyone else declined")
            .accessibilityLabel("Everyone else declined")
    }
}

struct TentativeStripes: Shape {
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
    func eventReplyTreatment(tentative: Bool, needsAction: Bool, tint: Color,
                             cornerRadius: CGFloat = 4) -> some View {
        if tentative {
            overlay(alignment: .leading) {
                TentativeStripes()
                    .stroke(tint, lineWidth: 1.5)
                    .frame(width: 5)
                    .clipped()
                    .padding(.vertical, 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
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

struct CalendarTimeRule: View {
    let segments: [Range<CGFloat>]
    let isToday: Bool

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            let ink = GraphicsContext.Shading.color(isToday ? DS.Palette.danger : Color.secondary.opacity(0.45))
            var rule = Path()
            for segment in segments {
                rule.move(to: CGPoint(x: segment.lowerBound, y: middle))
                rule.addLine(to: CGPoint(x: segment.upperBound, y: middle))
            }
            context.stroke(rule, with: ink, lineWidth: isToday ? 1.5 : 1)
            if isToday, let first = segments.first, first.contains(0), first.upperBound >= 6 {
                context.fill(Path(ellipseIn: CGRect(x: 0, y: middle - 3, width: 6, height: 6)), with: ink)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
