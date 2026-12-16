import Foundation

struct TravelBands<Row: Equatable>: Equatable {
    let outbound: [Row]
    let returning: [Row]
    private let outboundIndex: MinuteMatchIndex<Row>
    private let returnIndex: MinuteMatchIndex<Row>

    init() {
        outbound = []
        returning = []
        outboundIndex = MinuteMatchIndex()
        returnIndex = MinuteMatchIndex()
    }

    init(_ rows: [Row], isOutbound: (Row) -> Bool, isReturn: (Row) -> Bool, span: (Row) -> (start: Date, end: Date)) {
        outbound = rows.filter(isOutbound)
        returning = rows.filter(isReturn)
        outboundIndex = MinuteMatchIndex(outbound.map { (span($0).end, $0) })
        returnIndex = MinuteMatchIndex(returning.map { (span($0).start, $0) })
    }

    func outbound(endingAt date: Date) -> Row? { outboundIndex.first(near: date) }
    func returning(startingAt date: Date) -> Row? { returnIndex.first(near: date) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.outbound == rhs.outbound && lhs.returning == rhs.returning
    }
}
