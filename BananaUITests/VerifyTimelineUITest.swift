import XCTest

final class VerifyTimelineUITest: XCTestCase {

    private var flickLimit: TimeInterval { UIDevice.current.userInterfaceIdiom == .pad ? 5.5 : 4.5 }
    private var pageLimit: TimeInterval { UIDevice.current.userInterfaceIdiom == .pad ? 2.5 : 1.5 }

    private func timeGrid(_ app: XCUIApplication) -> XCUIElement {
        app.calendarTimeGrid()
    }

    private func measuredDayScroll(_ grid: XCUIElement, up: Bool) {
        func scrollOffset() -> Double? {
            guard let raw = grid.value as? String,
                  let geometry = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            else { return nil }
            return geometry["y"] as? Double
        }
        func visibleHours() -> [String: CGFloat] {
            let viewport = grid.frame
            let labels = grid.staticTexts.matching(NSPredicate(format: "label MATCHES %@",
                                                               "\\p{Nd}{1,2}(?::00)?(?:\\s*[\\p{L}.]+)?"))
            var hours: [String: CGFloat] = [:]
            for hour in labels.allElementsBoundByIndex {
                let frame = hour.frame
                if frame.height > 0 && frame.midY > viewport.minY && frame.midY < viewport.maxY {
                    hours[hour.label] = frame.midY
                }
            }
            return hours
        }
        let start = scrollOffset()
        let before = start == nil ? visibleHours() : [:]
        XCTAssertTrue(start != nil || !before.isEmpty, "The measured scroll needs a visible time grid")
        if up { grid.swipeUp(velocity: .fast) } else { grid.swipeDown(velocity: .fast) }
        if let start {
            guard let end = scrollOffset() else { XCTFail("The measured native viewport disappeared"); return }
            XCTAssertGreaterThan(up ? end - start : start - end, 1)
            return
        }
        let after = visibleHours()
        XCTAssertFalse(after.isEmpty)
        let moved = before.contains { label, y in
            guard let next = after[label] else { return true }
            return up ? y - next > 1 : next - y > 1
        }
        XCTAssertTrue(moved, "Each measured gesture must move the visible hours")
    }

    func testPhysicalBarcodeScannerPresents() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Barcode scanning needs camera hardware; not available on the Simulator.")
        #endif
        let app = XCUIApplication()
        app.launchArguments = ["--wellness", "--ui-audit", "-onboardingCompleted", "YES"]
        addUIInterruptionMonitor(withDescription: "Camera permission") { alert in
            let allow = alert.buttons["Allow"]
            if allow.exists { allow.tap(); return true }
            return false
        }
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.plus("wellness.add").waitForExistence(timeout: 8))
        app.tapAddChoices("wellness.add")
        let scan = app.buttons["wellness.barcodeMeal"]
        XCTAssertTrue(scan.waitForExistence(timeout: 4))
        scan.tap()
        XCTAssertTrue(app.navigationBars["Scan package"].waitForExistence(timeout: 3))
        let scanner = app.buttons["scan.barcode"]
        XCTAssertTrue(scanner.waitForExistence(timeout: 5))
        scanner.tap()
        app.tap()
        keepScreenshot(of: app, named: "Wellness - physical barcode scanner")
    }

    func testWellnessPhotoConfirmationAndCachedCoachRender() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "nutrition", "--wellness", "--store-capture",
                               "--ui-audit", "--disable-icloud", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["nutrition.dayTotal"].firstMatch.waitForExistence(timeout: 8))
        let meal = app.buttons.matching(identifier: "nutrition.meal").matching(
            NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS %@", "Chicken grain bowl", "800")).firstMatch
        XCTAssertTrue(scrollUntilHittable(meal, in: app),
                      "The saved 800 kcal meal must be reachable in the overview\n\(app.debugDescription)")
        XCTAssertTrue(app.plus("wellness.add").exists)
        keepScreenshot(of: app, named: "Wellness - nutrition overview")

        let title = app.descendants(matching: .any)["body.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Taken")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Vitamin D"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.staticTexts["Magnesium"].exists)
        app.tapAddChoices("wellness.addSupplement")
        let supplement = app.buttons["add.supplement"]
        XCTAssertTrue(supplement.waitForExistence(timeout: 5))
        supplement.tap()
        XCTAssertTrue(app.buttons["wellness.searchSupplementCatalog"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Vitamin D"].waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Wellness - supplement schedule")
        title.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Food")).firstMatch.tap()

        app.tapAddChoices("wellness.add")
        let photo = app.buttons["wellness.photoMeal"]
        XCTAssertTrue(photo.waitForExistence(timeout: 4))
        photo.tap()
        XCTAssertTrue(app.navigationBars["Add photos & notes"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["mealDump.add"].isEnabled, "Nothing chosen, nothing to add")
        app.buttons["Cancel"].firstMatch.tap()
    }

    func testGuidedPlansAreOffInWorkouts() {
        let app = XCUIApplication()
        app.launchArguments = ["--workout", "--dummy-health", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["workouts.summaryStrip"].firstMatch.waitForExistence(timeout: 8))
        for _ in 0..<6 { app.swipeUp() }
        XCTAssertFalse(app.buttons["Guided plans"].exists)
        XCTAssertFalse(app.buttons["workouts.guidedPlans"].exists)
    }

    func testTheSwitcherIsPlanBodyNotesLibrary() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the phone's switcher")
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        app.buttons["shell.switcher"].tap()
        for page in ["plan", "body", "notes", "library"] {
            XCTAssertTrue(app.buttons["shell.page.\(page)"].waitForExistence(timeout: 3), "Missing page: \(page)")
        }
        for gone in ["rhythm", "routines", "workouts", "nutrition"] {
            XCTAssertFalse(app.buttons["shell.page.\(gone)"].exists, "Page should be gone: \(gone)")
        }

        app.buttons["shell.page.body"].tap()
        let title = app.descendants(matching: .any)["body.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 4), app.debugDescription)
        title.tap()
        app.buttons["Workouts"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { title.label.hasPrefix("Workouts") }, title.label)
        title.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Food'")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["nutrition.dayTotal"].firstMatch.waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Shell - switcher pages")
    }

    func testPodcastConfigurationLivesBehindCog() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--library-detail", "--ui-audit",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let settings = app.buttons["podcast.settings.button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.settings.autoSkip"].exists)
        func openSettings() {
            XCTAssertTrue(settings.waitForExistence(timeout: 3), app.debugDescription)
            settings.tap()
        }
        openSettings()

        XCTAssertTrue(app.navigationBars["Podcast settings"].waitForExistence(timeout: 3))
        let autoSkip = app.descendants(matching: .any)["podcast.settings.autoSkip"]
        XCTAssertTrue(autoSkip.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
            "Automatically skips publisher pre-roll when starting a new episode. Resuming keeps your saved position.")).firstMatch.exists)

        autoSkip.tap()
        let thirtySeconds = app.buttons["30 seconds"]
        XCTAssertTrue(thirtySeconds.waitForExistence(timeout: 3))
        thirtySeconds.tap()
        XCTAssertTrue(app.staticTexts["30 seconds"].waitForExistence(timeout: 3))
        app.buttons["sheet.close"].tap()
        openSettings()
        XCTAssertTrue(app.navigationBars["Podcast settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["30 seconds"].exists)
        keepScreenshot(of: app, named: "Podcast - settings behind cog")
    }

    func testMobileDayPagesRenderDifferentDatesAndEventIDs() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--calendar-viewport-audit", "--calendar-business-hours-sample",
            "-mobileDayScrollOffset", "560", "-mobileWeekHourHeight", "56",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        func snapshot() -> String { app.calendarDaySnapshot(referenceID: "mobile.day.surface.1") ?? "" }
        XCTAssertTrue(waitUntil {
            let value = snapshot().split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            return value.count == 2 && !value[1].isEmpty
        }, "Wait for today's fixture events, not only the day header")
        func page(forward: Bool) {
            let startX = forward ? 0.72 : 0.12
            let endX = forward ? 0.12 : 0.72
            let before = snapshot()
            grid.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: 0.80))
                .press(
                    forDuration: 0,
                    thenDragTo: grid.coordinate(
                        withNormalizedOffset: CGVector(dx: endX, dy: 0.80)
                    )
                )
            XCTAssertTrue(waitUntil(timeout: 4) { snapshot() != before })
        }

        let today = snapshot()
        XCTAssertFalse(today.isEmpty)
        page(forward: true)
        let tomorrow = snapshot()
        page(forward: false)
        page(forward: false)
        let yesterday = snapshot()

        let snapshots = [yesterday, today, tomorrow]
        XCTAssertEqual(Set(snapshots).count, 3, "Each page must expose its own date and event IDs")
        let eventIDs = snapshots.map { value in
            value.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                .last.map(String.init) ?? ""
        }
        XCTAssertFalse(eventIDs[1].isEmpty, "Today's fixture should contain event IDs")
        XCTAssertNotEqual(eventIDs[0], eventIDs[1], "Yesterday rendered today's events")
        XCTAssertNotEqual(eventIDs[1], eventIDs[2], "Tomorrow rendered today's events")
    }

    func testMobileDayPagesWhenSwipeStartsOnBlankTime() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let title = app.staticTexts.matching(identifier: "mobile.day.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        let before = title.value as? String
        XCTAssertNotNil(before)

        let start = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.80))
        let end = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.80))
        start.press(forDuration: 0, thenDragTo: end)

        let changed = NSPredicate(format: "value != %@", before ?? "")
        expectation(for: changed, evaluatedWith: title)
        waitForExpectations(timeout: 4)
    }

    func testMobileDayTimeGridStillScrollsVertically() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let hour = app.staticTexts["1 AM"]
        XCTAssertTrue(hour.waitForExistence(timeout: 3))
        XCTAssertTrue(hour.isHittable, "Expected the initial hour to be visible")

        let start = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
        let end = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.32))
        start.press(forDuration: 0, thenDragTo: end)
        let moved = NSPredicate(format: "isHittable == false")
        expectation(for: moved, evaluatedWith: hour)
        waitForExpectations(timeout: 3)
    }

    func testMobileDayLongPressDragCreatesEvent() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.18))
            .press(
                forDuration: 0.55,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38))
            )

        XCTAssertTrue(
            app.navigationBars["New event"].waitForExistence(timeout: 4),
            "Long-pressing and dragging an empty Day slot did not create an event"
        )
        XCTAssertTrue(app.textFields["event.title"].exists)
        keepScreenshot(of: app, named: "Day - long press drag creates event")
    }

    func testMobileDayPagingPreservesTimePosition() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let earlyHour = app.staticTexts["1 AM"]
        XCTAssertTrue(earlyHour.waitForExistence(timeout: 3))

        let verticalStart = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
        let verticalEnd = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.32))
        verticalStart.press(forDuration: 0, thenDragTo: verticalEnd)
        XCTAssertFalse(earlyHour.isHittable)

        let title = app.staticTexts.matching(identifier: "mobile.day.title").firstMatch
        let before = title.value as? String
        let horizontalStart = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.80))
        let horizontalEnd = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.80))
        horizontalStart.press(forDuration: 0, thenDragTo: horizontalEnd)
        expectation(for: NSPredicate(format: "value != %@", before ?? ""), evaluatedWith: title)
        waitForExpectations(timeout: 4)
        XCTAssertFalse(earlyHour.isHittable, "Paging must keep the current vertical time position")
    }

    func testMobileDayRepeatedPagingPreservesExactTimePosition() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let surface = app.descendants(matching: .any)
            .matching(identifier: "mobile.day.surface.1")
            .firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 3))

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.38))
            )

        let hourLabels = [
            "6 AM", "7 AM", "8 AM", "9 AM", "10 AM", "11 AM", "12 PM",
            "1 PM", "2 PM", "3 PM", "4 PM", "5 PM", "6 PM", "7 PM"
        ]
        guard let referenceHour = hourLabels.lazy.map({ app.staticTexts[$0] }).first(where: {
            $0.exists && $0.isHittable
        }) else {
            return XCTFail("Vertical scroll left no visible hour label to compare across pages")
        }
        let positionInGrid = { referenceHour.frame.minY - self.timeGrid(app).frame.minY }
        let referenceY = positionInGrid()

        for forward in [true, true, false, false] {
            let before = surface.value as? String ?? ""
            let started = Date()
            grid.coordinate(
                withNormalizedOffset: CGVector(dx: forward ? 0.72 : 0.12, dy: 0.80)
            ).press(
                forDuration: 0,
                thenDragTo: grid.coordinate(
                    withNormalizedOffset: CGVector(dx: forward ? 0.12 : 0.72, dy: 0.80)
                ),
                withVelocity: .fast, thenHoldForDuration: 0
            )
            let deadline = started.addingTimeInterval(pageLimit)
            var after = surface.value as? String
            while Date() < deadline, after == before {
                usleep(20_000)
                after = surface.value as? String
            }
            let elapsed = Date().timeIntervalSince(started)
            XCTAssertNotEqual(after, before, "Adjacent-day swipe did not change date")
            XCTAssertLessThan(
                elapsed,
                pageLimit,
                "Adjacent-day swipe did not update promptly"
            )
            XCTAssertEqual(
                positionInGrid(),
                referenceY,
                accuracy: 2,
                "Adjacent-day swipe changed the visible time position"
            )
        }
        keepScreenshot(of: app, named: "Day - repeated paging preserves exact time position")
    }

    func testMobileDayDenseCalendarScrollAndPagingPerformance() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--dense-day-regression", "--perf-trace",
            "--reset-day-scroll-offset", "--calendar-viewport-audit", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        func grid() -> XCUIElement {
            timeGrid(app)
        }
        XCTAssertTrue(grid().waitForExistence(timeout: 10))
        func snapshot() -> [Substring] {
            (app.calendarDaySnapshot(referenceID: "mobile.day.surface.1") ?? "")
                .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        }
        let viewport = grid()
        func displayedDayItemCount() -> Int {
            if viewport.elementType == .collectionView {
                guard let value = viewport.value as? String,
                      let state = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]
                else { return 0 }
                return state["displayedColumnDescriptors"] as? Int ?? 0
            }
            let parts = snapshot()
            return parts.count == 2 ? parts[1].split(separator: ",").count : 0
        }
        guard waitUntil(timeout: 10, { displayedDayItemCount() > 50 }) else {
            return XCTFail("The displayed day did not load its dense calendar")
        }
        var sawDenseItem = snapshot().last?.contains("dense-0-") == true

        let probe = app.descendants(matching: .any)["day.performance.renderCount"]
        guard probe.waitForExistence(timeout: 2), let renderBaseline = Int(probe.value as? String ?? "") else {
            return XCTFail("Missing the initial Day render count")
        }

        let options = XCTMeasureOptions()
        options.iterationCount = 6
        var iteration = 0
        measure(
            metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric],
            options: options
        ) {
            measuredDayScroll(grid(), up: iteration.isMultiple(of: 2))
            if !sawDenseItem { sawDenseItem = snapshot().last?.contains("dense-0-") == true }
            iteration += 1
        }
        XCTAssertTrue(sawDenseItem, "At least one seeded dense-day item must enter the measured viewport")

        sleep(2)
        guard let finalCount = Int(probe.value as? String ?? "") else { return XCTFail("Lost the Day render count") }
        let renderDelta = finalCount - renderBaseline
        XCTAssertGreaterThanOrEqual(renderDelta, 0, "The render counter reset during scrolling")
        XCTAssertLessThan(renderDelta, 20, "Dense vertical scrolling rebuilt Day \(renderDelta) times")

        guard let before = snapshot().first, !before.isEmpty else { return XCTFail("Missing the selected date") }
        grid().coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.80))
            .press(
                forDuration: 0,
                thenDragTo: grid().coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.80))
            )
        XCTAssertTrue(waitUntil(timeout: 1.5) {
            guard let after = snapshot().first else { return false }
            return !after.isEmpty && after != before
        }, "Dense adjacent day did not appear promptly")
        keepScreenshot(of: app, named: "Day - dense calendar after measured scroll and page")
    }

    func testMobileDaySparseCalendarScrollPerformanceBaseline() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset", "--calendar-viewport-audit",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 10))

        let options = XCTMeasureOptions()
        options.iterationCount = 6
        var iteration = 0
        measure(
            metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric],
            options: options
        ) {
            measuredDayScroll(grid, up: iteration.isMultiple(of: 2))
            iteration += 1
        }
    }

    func testMobileDayAdjacentPageUsesCacheThenBackfillsWithoutJumping() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--day-cache-backfill-regression",
            "--simulate-planning-provider-delay-ms", "2000",
            "--reset-day-scroll-offset", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let surface = app.descendants(matching: .any)
            .matching(identifier: "mobile.day.surface.1")
            .firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 3))

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.38))
            )
        let hourLabels = [
            "6 AM", "7 AM", "8 AM", "9 AM", "10 AM", "11 AM", "12 PM",
            "1 PM", "2 PM", "3 PM", "4 PM", "5 PM", "6 PM", "7 PM"
        ]
        guard let referenceHour = hourLabels.lazy.map({ app.staticTexts[$0] }).first(where: {
            $0.exists && $0.isHittable
        }) else {
            return XCTFail("Vertical scroll left no visible hour label to compare across pages")
        }
        let positionInGrid = { referenceHour.frame.minY - self.timeGrid(app).frame.minY }
        let referenceY = positionInGrid()

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.80))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.80))
            )
        let cacheDeadline = Date().addingTimeInterval(0.45)
        while Date() < cacheDeadline,
              !(surface.value as? String ?? "").contains("cache-neighbor") {
            usleep(20_000)
        }
        XCTAssertTrue(
            (surface.value as? String ?? "").contains("cache-neighbor"),
            "Adjacent Day did not paint from the overlapping cache immediately"
        )
        XCTAssertEqual(
                positionInGrid(),
                referenceY, accuracy: 2)

        let prematureDeadline = Date().addingTimeInterval(0.75)
        while Date() < prematureDeadline,
              !(surface.value as? String ?? "").contains("fresh-neighbor") {
            usleep(20_000)
        }
        XCTAssertFalse(
            (surface.value as? String ?? "").contains("fresh-neighbor"),
            "Simulated provider delay did not hold back fresh data"
        )

        let freshDeadline = Date().addingTimeInterval(5)
        while Date() < freshDeadline,
              !(surface.value as? String ?? "").contains("fresh-neighbor") {
            usleep(20_000)
        }
        let backfilled = surface.value as? String ?? ""
        XCTAssertTrue(backfilled.contains("fresh-neighbor"), "Fresh provider data never backfilled")
        XCTAssertTrue(backfilled.contains("cache-neighbor"), "Backfill blanked cached Day content: \(backfilled)")
        XCTAssertEqual(
                positionInGrid(),
                referenceY,
            accuracy: 2,
            "Backfill changed the visible time position"
        )
        sleep(1)
        keepScreenshot(of: app, named: "Day - adjacent cache with smooth backfill")
    }

    func testMobileDayPinchZoomStillChangesHourDensity() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit",
            "--reset-day-scroll-offset",
            "-mobileWeekHourHeight", "56",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let firstHour = app.staticTexts["1 AM"]
        let secondHour = app.staticTexts["2 AM"]
        XCTAssertTrue(firstHour.waitForExistence(timeout: 3))
        XCTAssertTrue(secondHour.exists)
        let originalSpacing = secondHour.frame.minY - firstHour.frame.minY

        grid.pinch(withScale: 1.5, velocity: 1)
        let expanded = NSPredicate { _, _ in
            secondHour.frame.minY - firstHour.frame.minY > originalSpacing * 1.25
        }
        expectation(for: expanded, evaluatedWith: grid)
        waitForExpectations(timeout: 3)
        keepScreenshot(of: app, named: "Day - pinch zoomed hour density")
    }

    func testMobileDayScrollPositionSurvivesProcessRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let earlyHour = app.staticTexts["1 AM"]
        XCTAssertTrue(earlyHour.waitForExistence(timeout: 3))
        XCTAssertTrue(earlyHour.isHittable)

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.24))
            )
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)
        app.terminate()

        app.launchArguments.removeAll { $0 == "--reset-day-scroll-offset" }
        app.withoutSpaceSync()
        app.launch()
        let relaunchedGrid = timeGrid(app)
        XCTAssertTrue(relaunchedGrid.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["1 AM"].exists)
        XCTAssertFalse(
            app.staticTexts["1 AM"].isHittable,
            "Relaunch reconstructed Day at the top instead of its saved time position"
        )
    }

    func testMobileDayStaysResponsiveDuringUnrelatedLibraryPublishStorm() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-preview", "--day", "--ui-audit",
            "--library-publish-regression", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let earlyHour = app.staticTexts["1 AM"]
        XCTAssertTrue(earlyHour.waitForExistence(timeout: 3))

        let started = Date()
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.24))
            )
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), flickLimit)

        sleep(7)
        let probe = app.descendants(matching: .any)["day.performance.renderCount"]
        XCTAssertTrue(probe.exists)
        let renders = Int(probe.value as? String ?? "") ?? .max
        XCTAssertLessThan(renders, 20, "Library changes rebuilt the Day calendar \(renders) times")
    }

    func testMobileDayScrollStaysResponsiveDuringCalendarPublicationStorm() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--day", "--ui-audit", "--storm-selftest", "--reset-day-scroll-offset",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let earlyHour = app.staticTexts["1 AM"]
        XCTAssertTrue(earlyHour.waitForExistence(timeout: 3))

        let started = Date()
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.24))
            )
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)
        XCTAssertLessThan(
            Date().timeIntervalSince(started),
            flickLimit,
            "Calendar publications prevented XCTest from delivering the vertical flick"
        )

        sleep(7)
        let probe = app.descendants(matching: .any)["day.performance.renderCount"]
        XCTAssertTrue(probe.exists)
        let renders = Int(probe.value as? String ?? "") ?? .max
        XCTAssertLessThan(
            renders,
            20,
            "Transient calendar publications rebuilt the full Day calendar \(renders) times"
        )
    }

    func testMobileDayIgnoresInvisibleSmartSchedulePublications() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-preview", "--ui-audit", "--smart-publish-regression",
            "--reset-day-scroll-offset", "-planMode", "day", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let earlyHour = app.staticTexts["1 AM"]
        XCTAssertTrue(earlyHour.waitForExistence(timeout: 3))

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.24))
            )
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)

        sleep(7)
        let probe = app.descendants(matching: .any)["day.performance.renderCount"]
        XCTAssertTrue(probe.exists)
        let renders = Int(probe.value as? String ?? "") ?? .max
        XCTAssertLessThan(
            renders,
            20,
            "Invisible Smart Schedule publications rebuilt the Day calendar \(renders) times"
        )
    }

    func testCalendarDoesNotRedrawForAnOffscreenRecompute() {
        for mode in ["day", "week"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--ui-preview", "--ui-audit", "--offscreen-recompute-regression",
                "-planMode", mode, "-onboardingCompleted", "YES"
            ]
            app.withoutSpaceSync()
            app.launch()
            XCTAssertTrue(timeGrid(app).waitForExistence(timeout: 8), mode)
            func count(_ id: String) -> Int {
                Int(app.descendants(matching: .any)[id].firstMatch.value as? String ?? "") ?? -1
            }
            XCTAssertTrue(waitUntil(timeout: 5) { count("day.performance.renderCount") > 0 }, mode)
            let renders = count("day.performance.renderCount")
            let preparations = count("calendar.performance.preparations")
            let examined = waitUntil(timeout: 20) {
                count("calendar.performance.preparations") - preparations >= 10
            }
            XCTAssertTrue(examined, "\(mode): the publications never reached the grid, so this measured nothing")
            _ = waitUntil(timeout: 6) { count("calendar.performance.preparations") - preparations >= 20 }
            let redrawn = count("day.performance.renderCount") - renders
            print("offscreen-recompute \(mode): redrawn \(redrawn) for \(count("calendar.performance.preparations") - preparations) publications examined")
            XCTAssertLessThanOrEqual(redrawn, 2,
                "\(mode): an offscreen recompute redrew the calendar \(redrawn) times")
            app.terminate()
        }
    }

    func testMobileDayProductionStartupBackgroundAndVisualPerformance() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--perf-trace", "--reset-day-scroll-offset",
            "-planMode", "day", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 20), "Production startup did not reach Day")
        sleep(18)
        keepScreenshot(of: app, named: "Device production Day after startup")

        let earlyHour = app.staticTexts["1 AM"]
        let started = Date()
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.24))
            )
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)
        XCTAssertLessThan(
            Date().timeIntervalSince(started),
            flickLimit,
            "Production startup work left vertical scrolling unresponsive"
        )

        XCUIDevice.shared.press(.home)
        sleep(12)
        app.activate()
        let restoredGrid = timeGrid(app)
        XCTAssertTrue(restoredGrid.waitForExistence(timeout: 12))
        XCTAssertFalse(
            app.staticTexts["1 AM"].isHittable,
            "Background reconstruction discarded the saved time position"
        )
        keepScreenshot(of: app, named: "Device production Day after background return")
    }

    func testMobileDayProductionSustainedScrollingBackgroundAndRelaunch() {
        executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = [
            "--perf-trace", "--reset-day-scroll-offset",
            "-planMode", "day", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        func grid() -> XCUIElement {
            timeGrid(app)
        }
        func renderCount() -> Int {
            let probe = app.descendants(matching: .any)["day.performance.renderCount"]
            return Int(probe.value as? String ?? "") ?? .max
        }

        XCTAssertTrue(grid().waitForExistence(timeout: 20), "Production startup did not reach Day")
        sleep(25)
        keepScreenshot(of: app, named: "Device sustained production Day after startup")
        let idleBaseline = renderCount()
        XCTAssertNotEqual(idleBaseline, .max, "Missing production render-count probe")

        for index in 0..<12 {
            let down = index.isMultiple(of: 2)
            let startY = down ? 0.78 : 0.25
            let endY = down ? 0.25 : 0.78
            let started = Date()
            grid().coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: startY))
                .press(
                    forDuration: 0,
                    thenDragTo: grid().coordinate(
                        withNormalizedOffset: CGVector(dx: 0.72, dy: endY)
                    )
                )
            XCTAssertLessThan(
                Date().timeIntervalSince(started),
                flickLimit,
                "Vertical flick \(index + 1) blocked behind production calendar work"
            )
        }

        sleep(45)
        let idleRenders = renderCount() - idleBaseline
        XCTAssertLessThan(
            idleRenders,
            30,
            "Day rebuilt \(idleRenders) times during a quiet production minute"
        )
        keepScreenshot(of: app, named: "Device sustained production Day after repeated flicks")

        grid().coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid().coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.18))
            )
        let earlyHour = app.staticTexts["1 AM"]
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)

        XCUIDevice.shared.press(.home)
        sleep(60)
        app.activate()
        XCTAssertTrue(grid().waitForExistence(timeout: 15))
        XCTAssertFalse(earlyHour.isHittable, "Background return reset Day to the top")
        keepScreenshot(of: app, named: "Device sustained production Day after one-minute background")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-day-scroll-offset" }
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(grid().waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["1 AM"].exists)
        XCTAssertFalse(app.staticTexts["1 AM"].isHittable, "Process relaunch reset Day to the top")
        sleep(20)
        keepScreenshot(of: app, named: "Device sustained production Day after process relaunch")
    }

    func testMobileDaySlowCalendarRecomputeDoesNotChainOrBlockScrolling() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--perf-trace", "--slow-occurrence-recompute-regression",
            "--reset-day-scroll-offset", "-planMode", "day", "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 20))

        let started = Date()
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.22))
            )
        expectation(
            for: NSPredicate(format: "isHittable == false"),
            evaluatedWith: app.staticTexts["1 AM"]
        )
        waitForExpectations(timeout: 3)
        XCTAssertLessThan(
            Date().timeIntervalSince(started),
            flickLimit,
            "A deliberately slow calendar pass blocked native vertical scrolling"
        )

        sleep(24)
        let probe = app.descendants(matching: .any)["day.performance.recomputeCount"]
        XCTAssertTrue(probe.exists)
        let passes = Int(probe.value as? String ?? "") ?? .max
        XCTAssertLessThanOrEqual(
            passes,
            2,
            "Overlapping startup/calendar callbacks chained \(passes) full occurrence passes"
        )
    }

    func testMobileDayRealCalendarVisualAndInteractionPerformance() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Reads the phone's own calendar; a simulator has none.")
        #endif
        let app = XCUIApplication()
        app.launchArguments = [
            "--day-real-calendar",
            "--reset-day-scroll-offset",
            "-mobileWeekHourHeight", "56",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        let grid = timeGrid(app)
        XCTAssertTrue(grid.waitForExistence(timeout: 12), "The phone did not reach the Day calendar")
        let surface = app.descendants(matching: .any)
            .matching(identifier: "mobile.day.surface.1")
            .firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 4))

        sleep(2)
        let today = surface.value as? String ?? ""
        XCTAssertFalse(today.isEmpty)
        keepScreenshot(of: app, named: "Device real calendar - today")

        let scrollStarted = Date()
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.78))
            .press(
                forDuration: 0,
                thenDragTo: grid.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.10, dy: 0.24)
                )
            )
        let verticalFlickDuration = Date().timeIntervalSince(scrollStarted)
        XCTAssertLessThan(
            verticalFlickDuration,
            flickLimit,
            "A single vertical flick blocked the UI instead of scrolling responsively"
        )
        let earlyHour = app.staticTexts["1 AM"]
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: earlyHour)
        waitForExpectations(timeout: 3)
        usleep(500_000)
        keepScreenshot(of: app, named: "Device real calendar - after vertical flick")

        var pageDurations: [TimeInterval] = []
        func page(forward: Bool, screenshotName: String) -> String {
            let before = surface.value as? String ?? ""
            let started = Date()
            grid.coordinate(
                withNormalizedOffset: CGVector(dx: forward ? 0.72 : 0.12, dy: 0.80)
            ).press(
                forDuration: 0,
                thenDragTo: grid.coordinate(
                    withNormalizedOffset: CGVector(dx: forward ? 0.12 : 0.72, dy: 0.80)
                )
            )
            expectation(for: NSPredicate(format: "value != %@", before), evaluatedWith: surface)
            waitForExpectations(timeout: 3)
            let duration = Date().timeIntervalSince(started)
            pageDurations.append(duration)
            XCTAssertLessThan(
                duration,
                3.5,
                "Changing days did not render the destination promptly"
            )
            keepScreenshot(of: app, named: screenshotName)
            return surface.value as? String ?? ""
        }

        let tomorrow = page(forward: true, screenshotName: "Device real calendar - tomorrow")
        _ = page(forward: false, screenshotName: "Device real calendar - today restored")
        let yesterday = page(forward: false, screenshotName: "Device real calendar - yesterday")
        XCTAssertEqual(
            Set([today, tomorrow, yesterday]).count,
            3,
            "Adjacent real-calendar pages exposed the same date/event snapshot"
        )

        let timingEvidence = ([verticalFlickDuration] + pageDurations)
            .map { String(format: "%.3f", $0) }
            .joined(separator: ", ")
        let evidence = """
        INTERACTION SECONDS (vertical, next, previous, previous)
        \(timingEvidence)

        TODAY
        \(today)

        TOMORROW
        \(tomorrow)

        YESTERDAY
        \(yesterday)
        """
        let attachment = XCTAttachment(string: evidence)
        attachment.name = "Device real-calendar date and ordered event IDs"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPlanCanOpenNewReminderSheet() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--plan", "-planMode", "day", "--tab", "plan", "--ui-audit", "--disable-icloud", "--no-space-sync",
                               "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let add = app.plus("mobile.week.newEvent")
        XCTAssertTrue(add.waitForExistence(timeout: 8), "the plan has no creation entry point")
        add.tap()
        app.tapShellAddIfShown()
        let newTask = app.buttons["mobile.week.newTask"]
        XCTAssertTrue(newTask.waitForExistence(timeout: 3))
        newTask.tap()

        XCTAssertTrue(app.navigationBars["New reminder"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["task.title"].exists)
        XCTAssertTrue(app.switches["Schedule a time"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["task.duration"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["task.priority"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["task.recurrence"].exists)

        let formAboveKeyboard = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        let nearTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
        formAboveKeyboard.press(forDuration: 0.05, thenDragTo: nearTop)

        let notes = app.descendants(matching: .any)["task.notes"]
        XCTAssertTrue(
            scrollUntilHittable(notes, in: app),
            "Notes should be reachable by dismissing the keyboard and scrolling, not permanently hidden below the fold"
        )
        XCTAssertEqual(notes.label, "Notes")
        XCTAssertNotEqual(notes.placeholderValue, "Notes")
        XCTAssertTrue(app.buttons["Save"].exists)
        keepScreenshot(of: app, named: "Plan - New reminder")
    }

    func testPlanCanOpenNewCalendarEventSheet() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--plan", "-planMode", "day", "--tab", "plan", "--ui-audit", "--disable-icloud", "--no-space-sync",
                               "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let add = app.plus("mobile.week.newEvent")
        XCTAssertTrue(add.waitForExistence(timeout: 8), "the plan has no creation entry point")
        add.tap()
        app.tapShellAddIfShown()
        let newEvent = app.buttons["mobile.week.add.event"]
        XCTAssertTrue(newEvent.waitForExistence(timeout: 3))
        newEvent.tap()

        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["event.title"].exists)
        XCTAssertTrue(app.staticTexts["Starts"].exists)
        XCTAssertTrue(app.buttons["event.save"].exists)
        keepScreenshot(of: app, named: "Plan - New calendar event")
    }

    func testMobileWeekIsSchedulableAndCreatesAFullEvent() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-preview", "--plan", "--tab", "plan", "--ui-audit", "--disable-icloud",
            "-finishSetupDismissed", "YES",
            "-planMode", "week",
            "-mobileWeekLayout", "calendar",
            "-onboardingCompleted", "YES"
        ]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.plus("mobile.week.newEvent").waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["plan.surface.week"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertNotNil(app.calendarGridViewport(), "Week must have a visible, scrollable calendar")
        XCTAssertTrue(app.buttons["mobile.week.more"].exists)
        XCTAssertTrue(app.buttons["Previous week"].exists)
        XCTAssertTrue(app.buttons["Next week"].exists)

        app.buttons["mobile.week.more"].tap()
        let routines = app.buttons["page.more.routines"]
        XCTAssertTrue(routines.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["New task"].exists)
        XCTAssertTrue(app.dismissNativeMenu(item: routines),
                      "More must be dismissed before opening the Add list")
        XCTAssertTrue(app.plus("mobile.week.newEvent").isHittable)

        app.tapAddChoices("mobile.week.newEvent")
        let newCalendarEvent = app.buttons["mobile.week.add.event"]
        XCTAssertTrue(newCalendarEvent.waitForExistence(timeout: 3), "The + menu should offer an event")
        newCalendarEvent.tap()
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["event.title"].exists)
        XCTAssertTrue(app.buttons["event.save"].exists)
        keepScreenshot(of: app, named: "Mobile Week - Full calendar event")
    }

    func testFlightBoardingParserUsesOnlyExplicitSourceTimes() {
        let app = XCUIApplication()
        app.launchArguments = ["--verify-flight-boarding", "--ui-audit"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.staticTexts["BOARDING PARSER PASS"].waitForExistence(timeout: 8))
    }

    func testReturningUserDoesNotReplayOnboarding() {
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertFalse(
            app.buttons["onboarding.continue"].waitForExistence(timeout: 3),
            "A returning user was sent through the new-user onboarding story"
        )

        XCTAssertTrue(waitUntil(timeout: 8) {
            app.buttons["shell.switcher"].exists
                || app.descendants(matching: .any)["shell.rail"].exists
                || app.buttons["shell.railToggle"].exists
        }, "Returning user did not reach the app; a permission is still gating it")
        XCTAssertFalse(app.buttons["Get started"].exists)
        keepScreenshot(of: app, named: "Returning user - no repeated onboarding")
    }

    func testTimelineAssumptionsOnDevice() {
        let app = XCUIApplication()
        app.launchArguments = ["--verify-timeline"]
        app.withoutSpaceSync()
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allowLabels = ["Allow Full Access", "Allow", "Allow While Using App", "OK", "Continue"]

        let deadline = Date().addingTimeInterval(180)
        var finished = false
        while Date() < deadline {
            for label in allowLabels {
                let button = springboard.buttons[label]
                if button.exists && button.isHittable { button.tap() }
            }
            let status = app.staticTexts["verify.status"]
            if status.exists && status.label == "DONE" { finished = true; break }
            sleep(1)
        }

        let summary = app.staticTexts["verify.summary"].exists ? app.staticTexts["verify.summary"].label : "(no summary)"
        let report = app.staticTexts["verify.report"].exists ? app.staticTexts["verify.report"].label : "(no report)"
        print("=== VERIFY SUMMARY ===\n\(summary)")
        print("=== VERIFY REPORT ===\n\(report)")
        add(XCTAttachment(string: "SUMMARY: \(summary)\n\nREPORT:\n\(report)"))

        XCTAssertTrue(finished, "verification harness did not reach DONE within the time budget")
        XCTAssertTrue(summary.contains("0 failed"), "assumptions failed — \(summary)")
    }

    private func allowPendingSystemPrompt(in springboard: XCUIApplication) {
        let labels = ["Allow Full Access", "Allow", "Allow While Using App", "OK", "Continue"]
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            for label in labels {
                let button = springboard.buttons[label]
                if button.exists && button.isHittable {
                    button.tap()
                    return
                }
            }
            usleep(100_000)
        }
    }

    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func scrollUntilHittable(
        _ element: XCUIElement,
        in app: XCUIApplication,
        maxAttempts: Int = 8
    ) -> Bool {
        var attempts = 0
        while !element.isHittable && attempts < maxAttempts {
            app.swipeUp()
            attempts += 1
        }
        return element.isHittable
    }
}
