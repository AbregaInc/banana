#if DEBUG && os(iOS)
import UIKit
import QuartzCore

@MainActor
enum FrameProbe {
    private static var link: CADisplayLink?
    private static var lastTimestamp: CFTimeInterval = 0
    private static var frameCount = 0
    private static var hitchCount = 0
    private static var windowStart: CFTimeInterval = 0
    private static var label = "frame-probe"

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("--frame-probe")
    }

    static func start(label: String) {
        stop()
        self.label = label
        frameCount = 0
        hitchCount = 0
        lastTimestamp = 0
        windowStart = CACurrentMediaTime()
        let target = FrameProbeTarget()
        let l = CADisplayLink(target: target, selector: #selector(FrameProbeTarget.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    static func stop() {
        link?.invalidate()
        link = nil
        if frameCount > 0 { report() }
    }

    fileprivate static func tick(_ displayLink: CADisplayLink) {
        let now = displayLink.timestamp
        if lastTimestamp > 0 {
            let delta = now - lastTimestamp
            frameCount += 1
            if delta > displayLink.duration * 2 { hitchCount += 1 }
        }
        lastTimestamp = now
        if now - windowStart >= 1.0 {
            report()
            frameCount = 0
            hitchCount = 0
            windowStart = now
        }
    }

    private static func report() {
        let elapsed = max(CACurrentMediaTime() - windowStart, 0.001)
        let fps = Double(frameCount) / elapsed
        PlaybackDiagnostics.shared.log("📈 FRAME PROBE \(label)",
                                       "fps=\(String(format: "%.1f", fps)) hitches=\(hitchCount) frames=\(frameCount) window=\(String(format: "%.2f", elapsed))s")
    }
}

private final class FrameProbeTarget: NSObject {
    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated { FrameProbe.tick(link) }
    }
}
#endif
