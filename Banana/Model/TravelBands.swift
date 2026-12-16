import Foundation

struct TravelBands<Row: Equatable>: Equatable {
    let outbound: [Row]
    let returning: [Row]
    private let spans: [(start: Date, end: Date)]
    private let outboundIndex: MinuteMatchIndex<Row>
    private let returnIndex: MinuteMatchIndex<Row>

    init() {
        outbound = []
        returning = []
        spans = []
        outboundIndex = MinuteMatchIndex()
        returnIndex = MinuteMatchIndex()
    }

    init(_ rows: [Row], isOutbound: (Row) -> Bool, isReturn: (Row) -> Bool, span: (Row) -> (start: Date, end: Date)) {
        outbound = rows.filter(isOutbound)
        returning = rows.filter(isReturn)
        spans = (outbound + returning).map(span)
        outboundIndex = MinuteMatchIndex(outbound.map { (span($0).end, $0) })
        returnIndex = MinuteMatchIndex(returning.map { (span($0).start, $0) })
    }

    func outbound(endingAt date: Date) -> Row? { outboundIndex.first(near: date) }
    func returning(startingAt date: Date) -> Row? { returnIndex.first(near: date) }

    func rows(from start: Date, to end: Date) -> [Row] {
        zip(outbound + returning, spans).compactMap { row, span in span.start < end && span.end > start ? row : nil }
    }

    func differs(from other: Self, from start: Date, to end: Date) -> Bool {
        rows(from: start, to: end) != other.rows(from: start, to: end)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.outbound == rhs.outbound && lhs.returning == rhs.returning
    }
}
