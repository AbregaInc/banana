import XCTest

final class WorkoutDetailScrollUITest: XCTestCase {
    func testDragOnHeartRateChartScrollsThePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--workout-detail", "latest-swim", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let chart = app.otherElements["workout.chart.Heart rate"]
        guard chart.waitForExistence(timeout: 20) else {
            throw XCTSkip("No local pool swim with a heart rate series on this Simulator/account — nothing to drag against.")
        }
        let frameBefore = chart.frame

        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frameBefore.midX, dy: frameBefore.minY + 0.7 * frameBefore.height))
        let end = origin.withOffset(CGVector(dx: frameBefore.midX, dy: frameBefore.minY + 0.2 * frameBefore.height))
        start.press(forDuration: 0, thenDragTo: end)

        let scrolled = NSPredicate { _, _ in
            !chart.exists || abs(chart.frame.minY - frameBefore.minY) > 20
        }
        let exp = expectation(for: scrolled, evaluatedWith: chart)
        wait(for: [exp], timeout: 4)
    }
}
