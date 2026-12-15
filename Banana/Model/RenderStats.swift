import CoreGraphics
import Foundation

enum RenderStats {
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var lifetimeCounts: [String: Int] = [:]
    private static let lock = NSLock()
    #if DEBUG
    nonisolated(unsafe) static var observer: ((String) -> Void)?
    #endif
    @MainActor private static var gridFrame = CGRect.null

    @MainActor static func noteGridFrame(_ frame: CGRect, offset: CGFloat) {
        let frame = CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(), width: frame.width.rounded(), height: frame.height.rounded())
        guard frame.width > 1, frame.height > 1, frame != gridFrame else { return }
        gridFrame = frame
        note("Grid.resize")
        #if DEBUG
        observer?("Grid.frame x=\(Int(frame.minX)) y=\(Int(frame.minY)) w=\(Int(frame.width)) h=\(Int(frame.height)) offset=\(Int(offset))")
        #endif
    }

    static func note(_ view: String) {
        #if DEBUG
        observer?(view)
        #endif
        lock.lock()
        counts[view, default: 0] += 1
        lifetimeCounts[view, default: 0] += 1
        lock.unlock()
    }

    static func count(_ view: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[view, default: 0]
    }

    static func lifetimeCount(_ view: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return lifetimeCounts[view, default: 0]
    }

    static func lifetimeSnapshot() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        return lifetimeCounts
    }

    static func drain() -> [(view: String, count: Int)] {
        lock.lock()
        let snapshot = counts
        counts.removeAll(keepingCapacity: true)
        lock.unlock()
        return snapshot.sorted { $0.value > $1.value }.map { (view: $0.key, count: $0.value) }
    }
}
