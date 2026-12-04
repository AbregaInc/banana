import Foundation

enum TravelBlockPolicy {
    private static let increment: TimeInterval = 5 * 60

    static func blockDuration(
        routeSeconds: TimeInterval?,
        fallbackMinutes: Int?
    ) -> TimeInterval? {
        let fallback = fallbackMinutes.flatMap { $0 > 0 ? TimeInterval($0 * 60) : nil }
        guard let duration = routeSeconds.flatMap({ $0.isFinite && $0 > 0 ? $0 : nil }) ?? fallback
        else { return nil }
        return max(increment, ceil(duration / increment) * increment)
    }

    static func settledDuration(computed: TimeInterval, written: TimeInterval?) -> TimeInterval {
        guard let written, written > 0, computed < written else { return computed }
        return written - computed <= increment ? written : computed
    }

    static func writtenSpans(_ blocks: [CalendarSyncedTravelBlock],
                             variant: CalendarWriteBackVariant) -> [String: DateInterval] {
        Dictionary(blocks.compactMap { block in
            block.spansByVariant[variant.markerScheme].map { (block.appItemID, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    static func returnHomeInterval(
        departingAt departure: Date,
        routeSeconds: TimeInterval?,
        fallbackMinutes: Int?
    ) -> DateInterval? {
        guard let duration = blockDuration(
            routeSeconds: routeSeconds,
            fallbackMinutes: fallbackMinutes
        ) else { return nil }
        return DateInterval(start: departure, duration: duration)
    }

    static let minimumHomeDwell: TimeInterval = 45 * 60

    static func shouldReserveReturnHome(
        routedDecision: Bool?,
        fallbackMinutes: Int?,
        gapToNext: TimeInterval?
    ) -> Bool {
        if let routedDecision { return routedDecision }
        guard let minutes = fallbackMinutes, minutes > 0 else { return false }
        guard let gapToNext else { return true }
        let eachWay = TimeInterval(minutes * 60)
        return gapToNext >= eachWay * 2 + minimumHomeDwell
    }

    static func syncedReturnHomeIsStillValid(
        blockStart: Date,
        blockEnd: Date,
        nextMeetingStart: Date?
    ) -> Bool {
        let minutes = max(1, Int(blockEnd.timeIntervalSince(blockStart) / 60))
        return shouldReserveReturnHome(
            routedDecision: nil,
            fallbackMinutes: minutes,
            gapToNext: nextMeetingStart.map { $0.timeIntervalSince(blockStart) }
        )
    }
}
