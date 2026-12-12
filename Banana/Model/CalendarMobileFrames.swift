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
