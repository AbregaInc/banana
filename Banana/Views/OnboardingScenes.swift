import SwiftUI

struct ArtSpace {
    let scale: CGFloat
    let top: CGFloat
    let bleed: CGFloat

    func x(_ value: CGFloat) -> CGFloat { value * scale }
    func y(_ value: CGFloat) -> CGFloat { (value - top) * scale }
    func point(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: x(px), y: y(py)) }
    func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: x(x0), y: y(y0), width: (x1 - x0) * scale, height: (y1 - y0) * scale)
    }
    func length(_ value: CGFloat) -> CGFloat { value * scale }
    func local(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: x0 * scale, y: y0 * scale, width: (x1 - x0) * scale, height: (y1 - y0) * scale)
    }
    func font(_ px: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: px * scale, weight: weight) }
}

struct ArtCanvas<Content: View>: View {
    let top: CGFloat
    let bottom: CGFloat
    @ViewBuilder let content: (ArtSpace) -> Content
    @Environment(\.firstRunBleed) private var bleed
    @Environment(\.firstRunFullBleed) private var fullBleed
    @Environment(\.firstRunArtFit) private var fit

    var body: some View {
        canvas
            .frame(width: fit.drawnWidth)
            .frame(maxWidth: fit.drawnWidth == nil ? nil : .infinity)
            .padding(.horizontal, fullBleed ? -FirstRun.margin : 0)
    }

    private var canvas: some View {
        Color.clear
            .aspectRatio(FirstRun.artWidth / (bottom - top), contentMode: .fit)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    let scale = proxy.size.width / FirstRun.artWidth
                    ZStack(alignment: .topLeading) {
                        content(ArtSpace(scale: scale, top: top, bleed: scale > 0 ? (bleed + fit.sideRoom) / scale : 0))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityHidden(true)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

extension View {
    func placed(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
    }
}

struct BandShape: Shape {
    let top: [CGPoint]
    let bottom: [CGPoint]
    let art: ArtSpace

    func path(in _: CGRect) -> Path {
        func p(_ point: CGPoint) -> CGPoint { art.point(point.x, point.y) }
        var path = Path()
        if art.bleed > 1 {
            let leftSpan = art.bleed
            let rightSpan = art.bleed
            let leftHandle = min(leftSpan * 0.42, 220)
            let rightHandle = min(rightSpan * 0.42, 220)

            let topLeftSlope = (top[1].y - top[0].y) / max(abs(top[1].x - top[0].x), 1)
            let topLeftOuterY = top[0].y - topLeftSlope * leftHandle * 1.15
            let topLeftC2 = CGPoint(x: top[0].x - leftHandle, y: top[0].y - topLeftSlope * leftHandle)
            let topLeftC1 = CGPoint(x: -leftSpan + leftHandle, y: topLeftOuterY)

            let topRightSlope = (top[3].y - top[2].y) / max(abs(top[3].x - top[2].x), 1)
            let topRightOuterY = top[3].y + topRightSlope * rightHandle * 1.05
            let topRightC1 = CGPoint(x: top[3].x + rightHandle, y: top[3].y + topRightSlope * rightHandle)
            let topRightC2 = CGPoint(x: FirstRun.artWidth + rightSpan - rightHandle, y: topRightOuterY)

            let bottomRightSlope = (bottom[0].y - bottom[1].y) / max(abs(bottom[0].x - bottom[1].x), 1)
            let bottomRightOuterY = bottom[0].y + bottomRightSlope * rightHandle * 1.05
            let bottomRightC1 = CGPoint(x: FirstRun.artWidth + rightSpan - rightHandle, y: bottomRightOuterY)
            let bottomRightC2 = CGPoint(x: bottom[0].x + rightHandle, y: bottom[0].y + bottomRightSlope * rightHandle)

            let bottomLeftSlope = (bottom[3].y - bottom[2].y) / max(abs(bottom[3].x - bottom[2].x), 1)
            let bottomLeftOuterY = bottom[3].y + bottomLeftSlope * leftHandle * 1.15
            let bottomLeftC1 = CGPoint(x: bottom[3].x - leftHandle, y: bottom[3].y + bottomLeftSlope * leftHandle)
            let bottomLeftC2 = CGPoint(x: -leftSpan + leftHandle, y: bottomLeftOuterY)

            path.move(to: art.point(-leftSpan, topLeftOuterY))
            path.addCurve(to: p(top[0]), control1: p(topLeftC1), control2: p(topLeftC2))
            path.addCurve(to: p(top[3]), control1: p(top[1]), control2: p(top[2]))
            path.addCurve(to: art.point(FirstRun.artWidth + rightSpan, topRightOuterY),
                          control1: p(topRightC1), control2: p(topRightC2))
            path.addLine(to: art.point(FirstRun.artWidth + rightSpan, bottomRightOuterY))
            path.addCurve(to: p(bottom[0]), control1: p(bottomRightC1), control2: p(bottomRightC2))
            path.addCurve(to: p(bottom[3]), control1: p(bottom[1]), control2: p(bottom[2]))
            path.addCurve(to: art.point(-leftSpan, bottomLeftOuterY),
                          control1: p(bottomLeftC1), control2: p(bottomLeftC2))
            path.closeSubpath()
        } else {
            path.move(to: art.point(-art.bleed, top[0].y))
            path.addLine(to: p(top[0]))
            path.addCurve(to: p(top[3]), control1: p(top[1]), control2: p(top[2]))
            path.addLine(to: art.point(FirstRun.artWidth + art.bleed, top[3].y))
            path.addLine(to: art.point(FirstRun.artWidth + art.bleed, bottom[0].y))
            path.addLine(to: p(bottom[0]))
            path.addCurve(to: p(bottom[3]), control1: p(bottom[1]), control2: p(bottom[2]))
            path.addLine(to: art.point(-art.bleed, bottom[3].y))
            path.closeSubpath()
        }
        return path
    }
}

struct MascotPicture: View {
    let name: String
    let rect: CGRect
    var rim: CGFloat = 3
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(name)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .background {
                if colorScheme == .light {
                    Image(name)
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(FirstRun.page)
                        .padding(-rim)
                }
            }
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.32 : 0.10),
                radius: colorScheme == .dark ? 12 : 5,
                y: colorScheme == .dark ? 6 : 3
            )
            .placed(rect)
    }
}

struct CalendarPanel<Blocks: View>: View {
    let title: String
    let dot: Color
    let text: Color
    let art: ArtSpace
    let frame: CGRect
    @ViewBuilder let blocks: Blocks

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: art.length(24), style: .continuous)
                .fill(FirstRun.card)
                .overlay { RoundedRectangle(cornerRadius: art.length(24), style: .continuous).strokeBorder(FirstRun.cardLine, lineWidth: 1) }
                .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
            VStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { _ in
                    Spacer(minLength: 0)
                    Rectangle().fill(FirstRun.grid).frame(height: 1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, art.length(90))
            .padding(.horizontal, art.length(28))
            HStack(spacing: art.length(16)) {
                Circle().fill(dot).frame(width: art.length(34), height: art.length(34))
                Text(title).font(art.font(38)).foregroundStyle(text).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.top, art.length(36))
            .padding(.horizontal, art.length(36))
            blocks
        }
        .placed(frame)
    }
}

struct PanelBlock: View {
    let art: ArtSpace
    let rect: CGRect
    var fill: Color? = nil
    var stroke: Color? = nil
    var title: String? = nil
    var detail: String? = nil
    var textColour: Color = FirstRun.ink

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: art.length(14), style: .continuous)
        ZStack(alignment: .leading) {
            if let fill { shape.fill(fill) }
            if let stroke { shape.strokeBorder(stroke, lineWidth: art.length(5)) }
            if let title {
                VStack(alignment: .leading, spacing: art.length(4)) {
                    Text(title).font(art.font(38))
                    if let detail { Text(detail).font(art.font(32)).monospacedDigit() }
                }
                .foregroundStyle(textColour)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, art.length(28))
            }
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
    }
}

extension ArtSpace {
    func rect(_ frame: CGRect) -> CGRect { rect(frame.minX, frame.minY, frame.maxX, frame.maxY) }
}

struct WelcomeScene: View {
    let art: ArtSpace
    var mail = false

    var body: some View {
        BandShape(top: [CGPoint(x: 0, y: 525), CGPoint(x: 330, y: 432), CGPoint(x: 700, y: 440), CGPoint(x: 1024, y: 585)],
                  bottom: [CGPoint(x: 1024, y: 985), CGPoint(x: 820, y: 878), CGPoint(x: 330, y: 885), CGPoint(x: 0, y: 968)],
                  art: art)
            .fill(FirstRun.yellow)
        if mail {
            CalendarPanel(title: "Calendar", dot: FirstRun.lilac.dot, text: FirstRun.lilac.text, art: art,
                          frame: art.rect(53, 549, 313, 942)) {
                PanelBlock(art: art, rect: art.local(38, 138, 163, 198), fill: FirstRun.lilac.block)
                PanelBlock(art: art, rect: art.local(92, 265, 226, 325), fill: FirstRun.coral.block)
            }
            MailPanel(art: art, frame: art.rect(327, 549, 581, 942))
        } else {
            RoundedRectangle(cornerRadius: art.length(26), style: .continuous)
                .fill(FirstRun.card)
                .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                .placed(art.rect(110, 527, 578, 942))
            row("Team meeting", minutes: 9 * 60, colours: FirstRun.lilac, top: 548)
            row("Lunch", minutes: 12 * 60 + 30, colours: FirstRun.mint, top: 676)
            row("Time for you", minutes: 16 * 60, colours: FirstRun.coral, top: 804)
        }
        MascotPicture(name: "MascotWelcome", rect: art.rect(FirstRunArt.welcome.mascot))
    }

    private func row(_ title: String, minutes: Int, colours: (fill: Color, dot: Color, text: Color, block: Color),
                     top: CGFloat) -> some View {
        HStack(spacing: art.length(18)) {
            Circle().fill(colours.dot).frame(width: art.length(38), height: art.length(38))
            Text(title).font(art.font(33)).foregroundStyle(colours.text).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: art.length(8))
            Text(DayClock.parts(minutes).time).font(art.font(31, .regular)).monospacedDigit()
                .foregroundStyle(FirstRun.ink)
        }
        .padding(.horizontal, art.length(24))
        .frame(width: art.length(424), height: art.length(115))
        .background(colours.fill, in: RoundedRectangle(cornerRadius: art.length(20), style: .continuous))
        .position(art.rect(132, top, 556, top + 115).center)
    }
}

struct ModulesScene: View {
    let art: ArtSpace

    var body: some View {
        if let ground = FirstRunArt.modules.ground {
            Ellipse()
                .fill(FirstRun.yellow)
                .placed(art.rect(ground))
        }
        MascotPicture(name: "MascotModules", rect: art.rect(FirstRunArt.modules.mascot))
    }
}

struct SunriseScene: View {
    let art: ArtSpace
    private let centre = CGPoint(x: 590, y: 1145)
    private let radius: CGFloat = 245

    var body: some View {
        ForEach([-144.0, -122.0, -100.0, -78.0, -56.0], id: \.self) { angle in
            let a = angle * .pi / 180
            Path { path in
                path.move(to: art.point(centre.x + cos(a) * 290, centre.y + sin(a) * 290))
                path.addLine(to: art.point(centre.x + cos(a) * 345, centre.y + sin(a) * 345))
            }
            .stroke(FirstRun.yellow, style: StrokeStyle(lineWidth: art.length(14), lineCap: .round))
        }
        Path { path in
            path.addArc(center: art.point(centre.x, centre.y), radius: art.length(radius),
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.closeSubpath()
        }
        .fill(FirstRun.yellow)
        MascotPicture(name: "MascotWake", rect: art.rect(FirstRunArt.wake.mascot))
    }
}

struct MoonriseScene: View {
    let art: ArtSpace

    var body: some View {
        Circle()
            .fill(FirstRun.lilacShape)
            .mask {
                ZStack {
                    Rectangle()
                    Circle().frame(width: art.length(300), height: art.length(300))
                        .offset(x: art.length(95), y: -art.length(70))
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .placed(art.rect(124, 780, 484, 1140))
        ForEach([(416.0, 843.0, 42.0), (344.0, 915.0, 30.0), (528.0, 960.0, 36.0)], id: \.0) { star in
            Image(systemName: "sparkle")
                .resizable()
                .scaledToFit()
                .foregroundStyle(FirstRun.lilacShape)
                .placed(art.rect(star.0 - star.2, star.1 - star.2, star.0 + star.2, star.1 + star.2))
        }
        BandShape(top: [CGPoint(x: 0, y: 1185), CGPoint(x: 300, y: 1060), CGPoint(x: 720, y: 1080), CGPoint(x: 1024, y: 1170)],
                  bottom: [CGPoint(x: 1024, y: 1250), CGPoint(x: 700, y: 1250), CGPoint(x: 300, y: 1250), CGPoint(x: 0, y: 1250)],
                  art: art)
            .fill(LinearGradient(stops: [.init(color: FirstRun.lilacShape, location: 0),
                                         .init(color: FirstRun.lilacShape, location: 0.8),
                                         .init(color: FirstRun.lilacShape.opacity(0), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        MascotPicture(name: "MascotWindDown", rect: art.rect(FirstRunArt.windDown.mascot))
    }
}

struct ConnectScene: View {
    let art: ArtSpace
    var mail = false

    var body: some View {
        BandShape(top: [CGPoint(x: 0, y: 590), CGPoint(x: 250, y: 470), CGPoint(x: 650, y: 470), CGPoint(x: 1024, y: 690)],
                  bottom: [CGPoint(x: 1024, y: 1060), CGPoint(x: 850, y: 990), CGPoint(x: 300, y: 930), CGPoint(x: 0, y: 985)],
                  art: art)
            .fill(FirstRun.yellow)
        CalendarPanel(title: "Work", dot: FirstRun.lilac.dot, text: FirstRun.lilac.text, art: art,
                      frame: art.rect(58, 592, 397, 990)) {
            PanelBlock(art: art, rect: art.local(59, 146, 230, 208), fill: FirstRun.lilac.block)
            PanelBlock(art: art, rect: art.local(132, 257, 283, 317), fill: FirstRun.lilac.block)
        }
        if mail {
            MailPanel(art: art, frame: art.rect(405, 592, 724, 990))
        } else {
            CalendarPanel(title: "Personal", dot: FirstRun.mint.dot, text: FirstRun.mint.text, art: art,
                          frame: art.rect(405, 592, 724, 990)) {
                PanelBlock(art: art, rect: art.local(60, 166, 210, 221), fill: FirstRun.mint.block)
                PanelBlock(art: art, rect: art.local(110, 276, 260, 331), fill: FirstRun.coral.block)
            }
        }
        MascotPicture(name: "MascotConnect", rect: art.rect(FirstRunArt.connect.mascot))
    }
}

struct MailPanel: View {
    let art: ArtSpace
    let frame: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: art.length(24), style: .continuous)
                .fill(FirstRun.card)
                .overlay { RoundedRectangle(cornerRadius: art.length(24), style: .continuous).strokeBorder(FirstRun.cardLine, lineWidth: 1) }
                .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
            HStack(spacing: art.length(16)) {
                Image(systemName: "envelope").font(art.font(34)).foregroundStyle(FirstRun.mint.text)
                Text("Email").font(art.font(38)).foregroundStyle(FirstRun.mint.text).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.top, art.length(36))
            .padding(.horizontal, art.length(36))
            VStack(alignment: .leading, spacing: art.length(48)) {
                message(FirstRun.mint.dot)
                message(DS.Palette.Brand.yellow)
                message(FirstRun.coral.dot)
            }
            .padding(.top, art.length(124))
            .padding(.leading, art.length(44))
        }
        .placed(frame)
    }

    private func message(_ colour: Color) -> some View {
        HStack(alignment: .center, spacing: art.length(16)) {
            Circle().fill(colour).frame(width: art.length(40), height: art.length(40))
            VStack(alignment: .leading, spacing: art.length(14)) {
                Capsule().fill(FirstRun.busyGrey).frame(width: art.length(104), height: art.length(8))
                Capsule().fill(FirstRun.busyGrey).frame(width: art.length(136), height: art.length(8))
            }
        }
    }
}

struct CalendarsScene: View {
    let art: ArtSpace
    let busy: String
    var busyColour: Color = FirstRun.lilac.dot
    let notBusy: String?
    var notBusyColour: Color = FirstRun.coral.dot

    var body: some View {
        Circle()
            .fill(FirstRun.lilacShape)
            .placed(art.rect(230, 418, 882, 1070))
            .mask(alignment: .topLeading) { Rectangle().frame(width: art.length(1024), height: art.y(760)) }
        Capsule().fill(FirstRun.lilacShape).placed(art.rect(773, 425, 858, 439))
        Capsule().fill(FirstRun.lilacShape).placed(art.rect(832, 476, 896, 490))
        CalendarPanel(title: busy, dot: busyColour, text: busyColour, art: art,
                      frame: art.rect(371, 605, 653, 955)) {
            PanelBlock(art: art, rect: art.local(45, 180, 190, 250), fill: busyColour.opacity(DS.Tint.strong))
        }
        if let notBusy {
            CalendarPanel(title: notBusy, dot: notBusyColour, text: notBusyColour, art: art,
                          frame: art.rect(673, 605, 973, 955)) {
                PanelBlock(art: art, rect: art.local(42, 175, 205, 235), stroke: notBusyColour)
            }
        }
        MascotPicture(name: "MascotCalendars", rect: art.rect(FirstRunArt.calendars.mascot))
    }
}

struct CopiesScene: View {
    let art: ArtSpace
    let source: String
    let destination: String

    var body: some View {
        RoundedRectangle(cornerRadius: art.length(70), style: .continuous)
            .fill(FirstRun.yellow)
            .placed(art.rect(62, 497, 962, 988))
        let from = DayClock.hour(14), to = DayClock.hour(15, withPeriod: true)
        CalendarPanel(title: source, dot: FirstRun.mint.dot, text: FirstRun.mint.text, art: art,
                      frame: art.rect(124, 558, 442, 942)) {
            PanelBlock(art: art, rect: art.local(24, 188, 292, 310), fill: FirstRun.mint.fill,
                       title: "Meeting", detail: "\(from)\u{2013}\(to)", textColour: FirstRun.mint.text)
        }
        Image(systemName: "arrow.right")
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .foregroundStyle(DS.Palette.Brand.night)
            .placed(art.rect(474, 722, 550, 770))
        CalendarPanel(title: destination, dot: FirstRun.lilac.dot, text: FirstRun.lilac.text, art: art,
                      frame: art.rect(580, 558, 900, 942)) {
            PanelBlock(art: art, rect: art.local(26, 188, 296, 310), fill: FirstRun.busyGrey,
                       title: "Busy", detail: "\(from)\u{2013}\(to)", textColour: DS.Palette.Brand.night.opacity(0.75))
        }
        MascotPicture(name: "MascotCopies", rect: art.rect(FirstRunArt.copies.mascot))
    }
}

struct DoneScene: View {
    let art: ArtSpace

    var body: some View {
        BandShape(top: [CGPoint(x: 0, y: 665), CGPoint(x: 350, y: 640), CGPoint(x: 700, y: 575), CGPoint(x: 1024, y: 560)],
                  bottom: [CGPoint(x: 1024, y: 845), CGPoint(x: 700, y: 845), CGPoint(x: 300, y: 845), CGPoint(x: 0, y: 845)],
                  art: art)
            .fill(FirstRun.yellow)
        confetti(432, 544, FirstRun.lilacShape, -30)
        confetti(928, 477, FirstRun.lilacShape, 25)
        confetti(896, 568, FirstRun.mint.block, 20)
        MascotPicture(name: "MascotDone", rect: art.rect(FirstRunArt.done.mascot))
    }

    private func confetti(_ x: CGFloat, _ y: CGFloat, _ colour: Color, _ angle: Double) -> some View {
        Capsule().fill(colour)
            .frame(width: art.length(48), height: art.length(16))
            .rotationEffect(.degrees(angle))
            .position(art.point(x, y))
    }
}
