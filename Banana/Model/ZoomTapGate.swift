import Foundation

struct ZoomTapGate {
    static let settle: TimeInterval = 0.4
    static let limit: TimeInterval = 3

    private var zooming = false
    private var lastChange: Date = .distantPast
    private var liftedAt: Date?

    mutating func pinchChanged(at now: Date = Date()) {
        zooming = true
        lastChange = now
    }

    mutating func fingersLifted(at now: Date = Date()) {
        guard zooming else { return }
        zooming = false
        liftedAt = now
    }

    func allowsTap(at now: Date = Date()) -> Bool {
        if zooming { return now.timeIntervalSince(lastChange) > Self.limit }
        guard let liftedAt else { return true }
        return now.timeIntervalSince(liftedAt) >= Self.settle
    }
}

@MainActor
enum GridZoom {
    static var gate = ZoomTapGate()
}
