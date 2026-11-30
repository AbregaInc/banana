import XCTest

/// Drives an installed app through a list of steps read from a JSON file, saving a screenshot and the
/// element tree after each one. Used to record the Google OAuth review video (docs/release/
/// google-oauth-verification-reply.md) against the review build; skipped unless REVIEW_WALK names the
/// steps file (pass it to `xcodebuild test-without-building` as TEST_RUNNER_REVIEW_WALK).
///
/// Steps: {"app": "banana"|"springboard"|"safari", "tap": {"id"|"label"|"contains": s, "index": n},
/// "type": s, "key": s, "modifiers": "cmd,shift", "wait": seconds, "waitFor": {...same as tap},
/// "swipe": "up"|"down"|"left"|"right", "launch": true, "terminate": true, "note": s}
/// The simulator is held in landscape for the whole walk: the review video is horizontal.
final class GoogleReviewWalkUITest: XCTestCase {
    func testWalk() throws {
        guard let path = ProcessInfo.processInfo.environment["REVIEW_WALK"] else {
            throw XCTSkip("REVIEW_WALK not set")
        }
        // Web pages (Google's sign-in) never go idle, and XCUITest waits for idle before and after
        // every event: minutes per tap, dead time on video. The walk waits explicitly instead.
        Self.skipQuiescenceWaits()
        XCUIDevice.shared.orientation = .landscapeLeft
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let spec = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let bundle = spec["bundle"] as? String ?? "com.boris.banana.beta"
        let out = URL(fileURLWithPath: spec["out"] as? String ?? "/Users/Shared/banana-review-walk")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let apps: [String: XCUIApplication] = [
            "banana": XCUIApplication(bundleIdentifier: bundle),
            "springboard": XCUIApplication(bundleIdentifier: "com.apple.springboard"),
            "safari": XCUIApplication(bundleIdentifier: "com.apple.SafariViewService"),
        ]
        let steps = spec["steps"] as? [[String: Any]] ?? []
        var log = "", taps = ""
        for (n, step) in steps.enumerated() {
            let app = apps[step["app"] as? String ?? "banana"]!
            var result = "ok"
            if step["launch"] as? Bool == true { app.launch() }
            if step["activate"] as? Bool == true { app.activate() }
            if step["terminate"] as? Bool == true { app.terminate() }
            if let w = step["wait"] as? Double { Thread.sleep(forTimeInterval: w) }
            if let q = step["waitFor"] as? [String: Any] {
                let e = element(app, q)
                result = e.waitForExistence(timeout: q["timeout"] as? Double ?? 20) ? "found" : "NOT FOUND"
            }
            if let q = step["tap"] as? [String: Any] {
                let e = element(app, q)
                if e.waitForExistence(timeout: q["timeout"] as? Double ?? 10) {
                    // Where and when the tap lands, so the recording can show it (taps.txt: epoch,
                    // centre in points, and the window size, all in the current orientation).
                    // A control off screen is scrolled to by the tap, so its frame is read again
                    // after the tap when it is still there and now on screen.
                    let before = e.frame, w = app.windows.firstMatch.frame, at = Date().timeIntervalSince1970
                    if q["force"] as? Bool == true {
                        e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    } else { e.tap() }
                    let after = e.exists ? e.frame : before
                    let f = w.contains(CGPoint(x: after.midX, y: after.midY)) && !after.isEmpty ? after : before
                    taps += String(format: "%.3f %.1f %.1f %.1f %.1f\n", at, f.midX, f.midY, w.width, w.height)
                    try? taps.write(to: out.appendingPathComponent("taps.txt"), atomically: true, encoding: .utf8)
                } else { result = "TAP TARGET NOT FOUND" }
            }
            if let t = step["type"] as? String { app.typeText(t) }
            if let k = step["key"] as? String {
                var flags: XCUIElement.KeyModifierFlags = []
                for m in (step["modifiers"] as? String ?? "").split(separator: ",") {
                    switch m { case "cmd": flags.insert(.command); case "shift": flags.insert(.shift)
                    case "alt": flags.insert(.option); case "ctrl": flags.insert(.control); default: break }
                }
                app.typeKey(k, modifierFlags: flags)
            }
            if let s = step["swipe"] as? String {
                switch s { case "up": app.swipeUp(); case "down": app.swipeDown()
                case "left": app.swipeLeft(); default: app.swipeRight() }
            }
            if let p = step["pause"] as? Double { Thread.sleep(forTimeInterval: p) }
            let name = String(format: "%02d", n)
            if step["shot"] as? Bool != false {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appendingPathComponent("\(name).png"))
            }
            if step["dump"] as? Bool == true {
                try? app.debugDescription.write(to: out.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            }
            log += "\(name) \(step["note"] as? String ?? "") -> \(result)\n"
            try? log.write(to: out.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            if result.contains("NOT FOUND"), step["optional"] as? Bool != true { break }
        }
    }

    private static func skipQuiescenceWaits() {
        guard let cls = NSClassFromString("XCUIApplicationProcess") else { return }
        for name in ["waitForQuiescenceIncludingAnimationsIdle:", "waitForQuiescenceIncludingAnimationsIdle:isPreEvent:"] {
            let sel = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(cls, sel) else { continue }
            let noop: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
            method_setImplementation(method, imp_implementationWithBlock(noop))
        }
    }

    private func element(_ app: XCUIApplication, _ q: [String: Any]) -> XCUIElement {
        let index = q["index"] as? Int ?? 0
        let any = app.descendants(matching: .any)
        if let id = q["id"] as? String { return any.matching(identifier: id).element(boundBy: index) }
        if let label = q["label"] as? String {
            return any.matching(NSPredicate(format: "label == %@", label)).element(boundBy: index)
        }
        let text = q["contains"] as? String ?? ""
        return any.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).element(boundBy: index)
    }
}
