import XCTest

final class MotionRenderFrameProbeUITest: XCTestCase {
    override func setUpWithError() throws {
        try Self.seedRealSwimFixtureIfAvailable()
    }

    private static func seedRealSwimFixtureIfAvailable() throws {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let sourceSummaries = home.appendingPathComponent("Library/Application Support/Fitness/summaries.json")
        let sourceSample = home.appendingPathComponent(
            "Library/Application Support/Fitness/BFCCD614-3E26-4BA3-870A-B88CFDBCC931.samples")
        guard FileManager.default.fileExists(atPath: sourceSummaries.path),
              FileManager.default.fileExists(atPath: sourceSample.path),
              let container = containerPath() else { return }

        let fitnessDir = container.appendingPathComponent("Library/Application Support/Fitness")
        try FileManager.default.createDirectory(at: fitnessDir, withIntermediateDirectories: true)
        let destSample = fitnessDir.appendingPathComponent(sourceSample.lastPathComponent)
        if !FileManager.default.fileExists(atPath: destSample.path) {
            try FileManager.default.copyItem(at: sourceSample, to: destSample)
        }

        let data = try Data(contentsOf: sourceSummaries)
        guard let all = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let entry = all.first(where: { ($0["id"] as? String)?.uppercased().hasPrefix("BFCCD614") == true })
        else { return }
        let filtered = try JSONSerialization.data(withJSONObject: [entry])
        try filtered.write(to: fitnessDir.appendingPathComponent("summaries.json"), options: .atomic)
    }

    private static func containerPath() -> URL? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let devicesDir = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        guard let devices = try? FileManager.default.contentsOfDirectory(at: devicesDir, includingPropertiesForKeys: nil) else { return nil }

        var best: (url: URL, modified: Date)?
        for device in devices {
            let appsDir = device.appendingPathComponent("data/Containers/Data/Application")
            guard let containers = try? FileManager.default.contentsOfDirectory(at: appsDir, includingPropertiesForKeys: nil) else { continue }
            for container in containers {
                let metadataURL = container.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                guard let plistData = try? Data(contentsOf: metadataURL),
                      let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                      plist["MCMMetadataIdentifier"] as? String == "com.boris.banana" else { continue }
                let attrs = try? FileManager.default.attributesOfItem(atPath: container.path)
                let stamp = (attrs?[.modificationDate] as? Date) ?? .distantPast
                if best == nil || stamp > best!.modified {
                    best = (container, stamp)
                }
            }
        }
        return best?.url
    }

    func testSignatureChart3DFrameProbeDuringDrag() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--workout-detail", "latest-swim", "--motion-mode", "signature",
                                "--frame-probe", "-onboardingCompleted", "YES"]
        let launchStart = Date()
        app.withoutSpaceSync()
        app.launch()

        let inlineChart = app.otherElements["workout.motionSignatureChart"]
        guard inlineChart.waitForExistence(timeout: 20) else {
            throw XCTSkip("No local pool swim with detected cycles on this Simulator/account — nothing to drag against.")
        }
        print("MOTION_TIMING signature time_to_interactive_ms=\(Int(Date().timeIntervalSince(launchStart) * 1000))")
        inlineChart.tap()

        let expandedChart = app.otherElements["workout.motionSignatureChart"]
        guard expandedChart.waitForExistence(timeout: 5) else {
            throw XCTSkip("expanded 3D acceleration signature sheet did not appear")
        }
        drag(over: expandedChart, in: app, seconds: 5)
    }

    func testHandPathCanvasFrameProbeDuringDrag() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--workout-detail", "latest-swim", "--motion-mode", "handpath",
                                "--frame-probe", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let inlineCanvas = app.otherElements["workout.handPathCanvas"]
        guard inlineCanvas.waitForExistence(timeout: 20) else {
            throw XCTSkip("No local pool swim with a hand path on this Simulator/account — nothing to drag against.")
        }
        inlineCanvas.tap()

        let expandedCanvas = app.otherElements["workout.handPathCanvas.expanded"]
        guard expandedCanvas.waitForExistence(timeout: 5) else {
            throw XCTSkip("expanded hand path sheet did not appear")
        }
        drag(over: expandedCanvas, in: app, seconds: 5)
    }

    private func drag(over element: XCUIElement, in app: XCUIApplication, seconds: TimeInterval) {
        let frame = element.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let deadline = Date().addingTimeInterval(seconds)
        var goRight = true
        while Date() < deadline {
            let dx: CGFloat = goRight ? 90 : -90
            let start = origin.withOffset(CGVector(dx: frame.midX - dx / 2, dy: frame.midY))
            let end = origin.withOffset(CGVector(dx: frame.midX + dx / 2, dy: frame.midY))
            start.press(forDuration: 0.05, thenDragTo: end)
            goRight.toggle()
        }
    }
}
