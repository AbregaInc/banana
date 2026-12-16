import XCTest

@MainActor
final class AppVisibilityTests: XCTestCase {

    private var originalGrace: TimeInterval = 0

    override func setUp() {
        super.setUp()
        originalGrace = AppVisibility.snapshotGrace
        AppVisibility.snapshotGrace = 0.05
    }

    override func tearDown() {
        AppVisibility.snapshotGrace = originalGrace
        super.tearDown()
    }

    func testWorkStopsImmediatelyOnBackground() {
        let visibility = AppVisibility()
        visibility.set(active: false)
        XCTAssertFalse(visibility.isActive, "write-back and re-planning must not run in a pocket")
    }

    #if os(iOS)
    func testALaunchNoSceneComesForwardForLeavesTheFront() async {
        var noted = 0
        let visibility = AppVisibility()
        await visibility.noteLaunch(notifications: NotificationCenter(), settle: .zero, state: { .background },
                                    inBackground: { noted += 1 }).value
        XCTAssertFalse(visibility.isActive, "a push or refresh launch must not run the work of an app on screen")
        XCTAssertEqual(noted, 1, "the journal says the launch was in the background")
    }

    func testALaunchTheOwnerOpensStaysInFront() async {
        for state in [UIApplication.State.inactive, .active] {
            var noted = 0
            let visibility = AppVisibility()
            await visibility.noteLaunch(notifications: NotificationCenter(), settle: .zero, state: { state },
                                        inBackground: { noted += 1 }).value
            XCTAssertTrue(visibility.isActive)
            XCTAssertTrue(visibility.rendersContent)
            XCTAssertEqual(noted, 0)
        }
    }

    func testALaunchThatLeftTheFrontBeforeTheCheckIsNotNotedAgain() async {
        var noted = 0
        let visibility = AppVisibility()
        visibility.set(active: false)
        await visibility.noteLaunch(notifications: NotificationCenter(), settle: .zero, state: { .background },
                                    inBackground: { noted += 1 }).value
        XCTAssertFalse(visibility.isActive)
        XCTAssertEqual(noted, 0)
    }

    func testOpeningAfterABackgroundLaunchComesToTheFront() async {
        for arrival in [UIScene.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            let notifications = NotificationCenter()
            let visibility = AppVisibility()
            await visibility.noteLaunch(notifications: notifications, settle: .zero, state: { .background }).value
            notifications.post(name: arrival, object: nil)
            XCTAssertTrue(visibility.isActive, "\(arrival.rawValue) must bring the app to the front")
            XCTAssertTrue(visibility.rendersContent)
        }
    }
    #endif

    func testDrawingContinuesBrieflyAfterBackgrounding() {
        let visibility = AppVisibility()
        visibility.set(active: false)
        XCTAssertTrue(visibility.rendersContent,
                      "the tree must still draw so iOS photographs the real screen, not a blank")
    }

    func testDrawingStopsOnceTheGraceElapses() async throws {
        let visibility = AppVisibility()
        visibility.set(active: false)
        try await Task.sleep(for: .seconds(AppVisibility.snapshotGrace * 6))
        XCTAssertFalse(visibility.rendersContent, "the pocket case still has to stop rendering")
    }

    func testReturningBeforeTheGraceElapsesCancelsTheBlank() async throws {
        let visibility = AppVisibility()
        visibility.set(active: false)
        visibility.set(active: true)
        try await Task.sleep(for: .seconds(AppVisibility.snapshotGrace * 6))
        XCTAssertTrue(visibility.rendersContent, "a queued blank must not fire after returning")
        XCTAssertTrue(visibility.isActive)
    }

    func testReturningAfterBlankingRestoresDrawing() async throws {
        let visibility = AppVisibility()
        visibility.set(active: false)
        try await Task.sleep(for: .seconds(AppVisibility.snapshotGrace * 6))
        XCTAssertFalse(visibility.rendersContent)
        visibility.set(active: true)
        XCTAssertTrue(visibility.rendersContent)
        XCTAssertTrue(visibility.isActive)
    }

    func testRepeatedBackgroundingDoesNotStackBlanks() async throws {
        let visibility = AppVisibility()
        visibility.set(active: false)
        visibility.set(active: false)
        visibility.set(active: true)
        try await Task.sleep(for: .seconds(AppVisibility.snapshotGrace * 6))
        XCTAssertTrue(visibility.rendersContent, "a second background must not leave a stray blank")
    }
}
