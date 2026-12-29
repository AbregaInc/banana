import CoreGraphics
import Foundation

struct CalendarMobileFrames {
    let event: CGRect
    let outbound: CGRect?
    let returning: CGRect?

    init(span: Range<CGFloat>, start: Date, visualEnd: Date, nextTop: CGFloat?,
         outboundTop: CGFloat?, returnLeg: (start: Date, end: Date)?,
         clock: CalendarDayClockGeometry, visibleStart: Date, visibleEnd: Date,
         height: CGFloat, drag: CGSize = .zero) {
        let x = span.lowerBound
        let width = span.upperBound - x
        let top = clock.y(max(start, visibleStart))
        let bottom = clock.y(min(visualEnd, visibleEnd))
        let natural = bottom - top
        let blockHeight = CalendarBlockHeight.height(natural: natural, minimum: 24,
                                                     roomBelow: nextTop.map { $0 - top - 1 })
        event = CGRect(x: x + drag.width, y: max(0, top) + drag.height, width: width, height: blockHeight)
        if let outboundTop, outboundTop >= 0 {
            outbound = CGRect(x: x, y: outboundTop, width: width, height: max(5, top - outboundTop))
        } else { outbound = nil }
        if let returnLeg {
            let meetingBottom = max(0, top) + max(24, natural)
            let bandTop = max(clock.y(max(returnLeg.start, visibleStart)), meetingBottom)
            let bandBottom = clock.y(min(returnLeg.end, visibleEnd))
            returning = bandTop < height
                ? CGRect(x: x, y: bandTop, width: width, height: max(5, bandBottom - bandTop)) : nil
        } else { returning = nil }
    }
}

struct CalendarGridFocus: Equatable, Sendable {
    let id = UUID()
    let time: Date
    var itemID: String? = nil
}

struct CalendarEditSlot: Equatable, Sendable {
    let eventID: String
    let start: Date
    let end: Date
    var coverHeight: CGFloat = 0

    func moves(_ id: String?, from previousStart: Date, until previousEnd: Date) -> Bool {
        id == eventID && start < end && (start != previousStart || end != previousEnd)
    }

    func projecting<Item: Identifiable>(_ items: [Item], on day: Date, calendar: Calendar,
                                       original: Item, move: (inout Item, Date, Date) -> Void) -> [Item]? {
        guard start < end, let bounds = calendar.dateInterval(of: .day, for: day) else { return nil }
        let present = start < bounds.end && bounds.start < end
        guard present || items.contains(where: { $0.id == original.id }) else { return nil }
        var result = items.filter { $0.id != original.id }
        if present {
            var proposed = original
            move(&proposed, start, end)
            result.append(proposed)
        }
        return result
    }
}

struct CalendarTitleFrame: Equatable, Sendable {
    let request: UUID
    let top: CGFloat
    let height: CGFloat

    init(request: UUID, top: CGFloat, height: CGFloat) {
        self.request = request
        self.top = max(0, top)
        self.height = max(1, min(height, 52))
    }

    func reveal(from offset: CGFloat, viewport: CGFloat, content: CGFloat) -> CGFloat {
        guard viewport > 0, content > 0 else { return offset }
        let margin = min(8, max(0, (viewport - height) / 2))
        let lower = top + min(viewport, height) + margin - viewport
        let upper = max(0, top - margin)
        return min(max(0, content - viewport), max(0, min(upper, max(lower, offset))))
    }

    static func bottomInset(viewBottom: CGFloat, safeBottom: CGFloat, keyboardTop: CGFloat?,
                            footer: CGFloat, automatic: CGFloat, sheetTop: CGFloat? = nil) -> CGFloat {
        let controls = min(safeBottom, keyboardTop ?? safeBottom) - max(0, footer)
        let edge = min(controls, sheetTop ?? controls)
        return max(0, viewBottom - edge - max(0, automatic))
    }

    static func extent(grid: CGFloat, frame: CGRect, protectsTitle: Bool) -> CGFloat {
        guard protectsTitle, frame.minY >= 0, frame.minY < grid else { return grid }
        return max(grid, min(frame.maxY, frame.minY + 24))
    }
}
