import XCTest
import AppKit
import Darwin

final class ReleaseLaunchTests: XCTestCase {
    private var app: XCUIApplication!
    private var sidebarPages = Set(["plan"])
    private var localNetworkPurpose: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let accountHome = getpwuid(getuid())?.pointee.pw_dir else {
            throw NSError(domain: "ReleaseLaunch", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Cannot resolve the test account home directory"])
        }
        let marker = URL(filePath: String(cString: accountHome), directoryHint: .isDirectory)
            .appending(path: ".config/banana/mac-release-test-account")
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)),
              let path = ProcessInfo.processInfo.environment["BANANA_RELEASE_APP"],
              let bundle = Bundle(path: path), let identifier = bundle.bundleIdentifier else {
            throw NSError(domain: "ReleaseLaunch", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Run tools/mac-release-tests.py in the dedicated test account"])
        }
        guard !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == identifier }) else {
            throw NSError(domain: "ReleaseLaunch", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "Candidate identity is already running; refusing to terminate or attach to it"])
        }
        let modules = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "BananaModules") as? String)
        let destinations = ["BANANA_MODULE_EMAIL": "mail", "BANANA_MODULE_WORKOUTS": "body",
                            "BANANA_MODULE_FOOD": "body", "BANANA_MODULE_NOTES": "notes",
                            "BANANA_MODULE_PODCASTS": "library"]
        sidebarPages.formUnion(modules.split(whereSeparator: \.isWhitespace).compactMap { destinations[String($0)] })
        localNetworkPurpose = bundle.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        app = XCUIApplication(url: URL(filePath: path))
    }

    override func tearDownWithError() throws {
        if let app, app.state != .notRunning {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "release-final-state"
            image.lifetime = .keepAlways
            add(image)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "release-accessibility-state"
            tree.lifetime = .keepAlways
            add(tree)
            app.terminate()
        }
    }

    private func ready(_ element: XCUIElement, _ description: String) {
        let usable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [usable], timeout: 30), .completed, description)
    }

    private func declineLocalNetworkIfRequested() {
        guard let purpose = localNetworkPurpose, !purpose.isEmpty else { return }
        for identifier in ["com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent"] {
            let system = XCUIApplication(bundleIdentifier: identifier)
            guard system.state != .notRunning else { continue }
            let buttons = system.buttons.matching(NSPredicate(format: "title == %@ OR title == %@", "Don’t Allow", "Don't Allow"))
            guard buttons.count == 1 else { continue }
            let message = system.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@ OR title == %@",
                                                                  purpose, purpose, purpose)).firstMatch
            guard message.exists else {
                let tree = XCTAttachment(string: system.debugDescription)
                tree.name = "unexpected-startup-prompt"
                add(tree)
                continue
            }
            let deny = buttons.firstMatch
            ready(deny, "Decline local network access for the signed-out launch")
            deny.click()
            XCTAssertTrue(message.waitForNonExistence(timeout: 10))
            return
        }
    }

    private func checkSidebar(shown: Bool) {
        let toggle = app.buttons["shell.railToggle"]
        let pages = sidebarPages.sorted().map { app.buttons["shell.page.\($0)"] }
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            toggle.isHittable && toggle.label == (shown ? "Hide sidebar" : "Show sidebar")
                && pages.allSatisfy { ($0.exists && $0.isHittable) == shown }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed,
                       "Expected sidebar visibility \(shown) for \(sidebarPages.sorted())")
    }

    private var period: XCUIElement {
        app.descendants(matching: .any)["mac.planner.view"].firstMatch
    }

    private func choose(_ name: String) {
        ready(period, "Plan period menu")
        if period.title == name { return }
        period.click()
        var item: XCUIElement?
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            item = self.app.menuItems.matching(identifier: name).allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
            return item != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 30), .completed, "Calendar view \(name)")
        guard let item else { return }
        item.click()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.period.title == name
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed)
    }

    private func survivesStartup() {
        let exited = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.state == .notRunning
        }, object: nil)
        exited.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [exited], timeout: 10), .completed,
                       "App exited during deferred startup")
    }

    func testFirstLaunchOnboardingCalendarAndRelaunch() {
        app.launch()
        ready(app.staticTexts["onboarding.terms"], "Fresh account must show the normal welcome")
        survivesStartup()
        declineLocalNetworkIfRequested()
        app.buttons["onboarding.continue"].click()
        ready(app.descendants(matching: .any)["onboarding.wake.time"].firstMatch, "Wake setup")
        app.buttons["onboarding.continue"].click()
        ready(app.descendants(matching: .any)["onboarding.windDown.time"].firstMatch, "Wind-down setup")
        app.buttons["onboarding.continue"].click()
        ready(app.buttons["onboarding.notNow"], "Continue without a Google account")
        app.buttons["onboarding.notNow"].click()
        choose("Day")
        choose("Week")
        let initiallyShown = sidebarPages.count > 1
        checkSidebar(shown: initiallyShown)
        let initialWeek = Date()
        let before = period.value as? String
        XCTAssertNotNil(before, "Period must expose the displayed dates")
        ready(app.buttons["plan.next"], "Next period")
        app.buttons["plan.next"].click()
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (self.period.value as? String) != before
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed)
        let today = app.buttons["plan.today"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        if today.isEnabled {
            ready(today, "Return to today")
            today.click()
        } else {
            XCTAssertFalse(Calendar.current.isDate(initialWeek, equalTo: Date(), toGranularity: .weekOfYear))
        }
        let dayID = DateFormatter()
        dayID.locale = Locale(identifier: "en_US_POSIX")
        dayID.dateFormat = "yyyy-MM-dd"
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let sameWeek = Calendar.current.isDate(initialWeek, equalTo: Date(), toGranularity: .weekOfYear)
            let currentDay = self.app.staticTexts["mac.week.day.\(dayID.string(from: Date()))"]
            return currentDay.exists && !today.exists && (!sameWeek || (self.period.value as? String) == before)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 10), .completed)
        app.buttons["shell.railToggle"].click()
        checkSidebar(shown: !initiallyShown)
        app.terminate()
        app.launch()
        ready(period, "Relaunch must restore Plan")
        checkSidebar(shown: !initiallyShown)
        app.buttons["shell.railToggle"].click()
        checkSidebar(shown: initiallyShown)
        XCTAssertFalse(app.staticTexts["onboarding.terms"].exists, "Onboarding completion must persist")
        choose("Day")
        choose("Week")
        survivesStartup()
    }

    func testFoundationDateOperatorsOnRuntime() {
        guard let imports = ProcessInfo.processInfo.environment["BANANA_RELEASE_DATE_OPERATORS"] else {
            XCTFail("Runner must inventory the exact candidate's imported Date operators")
            return
        }
        let operators = imports.split(separator: ",").map(String.init)
        XCTAssertTrue(operators.allSatisfy { [">=", "<="].contains($0) })
        let inventory = XCTAttachment(string: "Candidate Date operator imports: \(imports)")
        inventory.lifetime = .keepAlways
        add(inventory)
        let values: [Double] = [-Double.infinity, -1, 0, 1, Double.infinity, Double.nan]
        for lhs in values {
            for rhs in values {
                let left = Date(timeIntervalSinceReferenceDate: lhs)
                let right = Date(timeIntervalSinceReferenceDate: rhs)
                if operators.contains(">=") { XCTAssertEqual(left >= right, lhs >= rhs) }
                if operators.contains("<=") { XCTAssertEqual(left <= right, lhs <= rhs) }
            }
        }
    }
}
