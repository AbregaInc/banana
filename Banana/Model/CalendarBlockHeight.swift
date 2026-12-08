import CoreGraphics

enum CalendarBlockHeight {
    static func height(natural: CGFloat, minimum: CGFloat, roomBelow: CGFloat?) -> CGFloat {
        let readable = max(natural, minimum)
        guard let roomBelow else { return readable }
        return max(natural, min(readable, roomBelow))
    }
}
