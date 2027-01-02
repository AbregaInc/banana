import XCTest

final class BottomBarShellUITest: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = [], modules: String = "everything") throws -> XCUIApplication {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad has the rail")
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", modules] + extra
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    func testNativeMailTabShowsItsUnreadBadgeWhileSelected() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health", "--store-capture",
                               "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                               "--tab", "mail", "--mail-fresh"]
        app.withoutSpaceSync()
        app.launch()
        let tabs = app.tabBars.firstMatch
        try XCTSkipUnless(tabs.waitForExistence(timeout: 10), "Requires the native vertical tab bar")
        let mail = tabs.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Email", "Messages")).firstMatch
        XCTAssertTrue(mail.waitForExistence(timeout: 5))
        XCTAssertTrue(mail.isSelected)
        XCTAssertTrue(waitUntil(timeout: 10) {
            (mail.value as? String)?.contains { ($0.wholeNumberValue ?? 0) > 0 } == true
        }, "A selected native Mail tab should expose its positive unread count")
    }

    func testThreadStepsShareTheReadersTopRow() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3"])
        let older = app.buttons["mail.thread.older"].firstMatch
        let newer = app.buttons["mail.thread.newer"].firstMatch
        XCTAssertTrue(older.waitForExistence(timeout: 15), app.debugDescription)
        let anchor = app.buttons[MailID.back].firstMatch
        XCTAssertTrue(anchor.exists, app.debugDescription)
        XCTAssertEqual(older.frame.midY, anchor.frame.midY, accuracy: 6, "the steps share the reader's top row")
        XCTAssertGreaterThanOrEqual(newer.frame.minX, anchor.frame.maxX, "the steps sit after the way back")
        for step in [older, newer] {
            XCTAssertGreaterThanOrEqual(min(step.frame.width, step.frame.height), 43.5)
        }
        let strip = older.frame.union(newer.frame)
        let senders = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.sender."))
        XCTAssertTrue(senders.allElementsBoundByIndex.allSatisfy { !$0.isHittable || !$0.frame.intersects(strip) },
                      "the steps never sit on a message")
        older.tap()
        XCTAssertTrue(waitUntil { newer.isEnabled }, "stepping on leaves a message to step back to")
    }

    func testScrollingTheAddOptionsDismissesOnlyTheKeyboard() throws {
        let app = try launch(["--tab", "plan"])
        app.textFields["shell.field"].tap()
        let options = any(app, "page.add.list")
        XCTAssertTrue(options.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["shell.add"].tap()
        options.swipeUp()
        XCTAssertTrue(waitUntil(timeout: 5) { !app.keyboards.firstMatch.exists }, "Browsing options should make room by dismissing the keyboard")
        XCTAssertTrue(options.exists, "Scrolling must keep the add options open")
        let close = app.buttons["shell.field.clear"]
        XCTAssertTrue(close.isHittable, "The open list keeps its explicit close control")
        close.tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["shell.switcher"].exists)
    }

    func testAddOptionsCoverTheFirstMailRowBelowItsHeader() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let firstRow = app.collectionViews.cells.firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 15))
        let rowFrame = firstRow.frame
        app.textFields["shell.field"].tap()
        let options = any(app, "page.add.list")
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        app.buttons["shell.add"].tap()
        options.swipeUp()
        XCTAssertTrue(waitUntil { !app.keyboards.firstMatch.exists })
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "add-options-header-boundary"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertLessThanOrEqual(options.frame.minY, rowFrame.minY + 0.5,
                                 "The picker must cover content immediately below the real header")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: rowFrame.minX + 24, dy: rowFrame.minY + 2)).tap()
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5))
        XCTAssertFalse(any(app, MailID.conversation).exists,
                       "The open picker must not expose or activate the underlying first message")
    }

    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testMailScrollsBehindTheFloatingBottomControls() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let bar = any(app, "shell.bar")
        XCTAssertGreaterThan(list.frame.maxY, bar.frame.minY + 20,
                             "The list viewport must extend behind the floating controls")
        list.swipeUp()
        XCTAssertTrue(app.buttons["shell.switcher"].isHittable)
        XCTAssertTrue(app.textFields["shell.field"].isHittable)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "mail-under-floating-controls"; picture.lifetime = .keepAlways; add(picture)
    }

    func testCalendarScrollsBehindTheFloatingBottomControls() throws {
        let app = try launch(["--tab", "plan", "-planMode", "week", "-mobileWeekLayout", "calendar",
                              "--calendar-opening-hour", "9"])
        let grid = app.collectionViews["calendar.nativeDay.viewport"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 15))
        let bar = any(app, "shell.bar")
        XCTAssertGreaterThan(grid.frame.maxY, bar.frame.minY + 20)
        grid.swipeUp()
        XCTAssertTrue(app.buttons["shell.switcher"].isHittable)
        XCTAssertTrue(app.textFields["shell.field"].isHittable)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "calendar-under-floating-controls"; picture.lifetime = .keepAlways; add(picture)
    }

    private func shot(_ name: String) {
        guard let path = ProcessInfo.processInfo.environment["SHELL_SHOTS"] else { return }
        let folder = URL(filePath: path)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appending(path: "\(name).png"))
    }

    func testDetailsOpenAsASheetFromMoreAndFromTheSender() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let row = app.collectionViews.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        row.tap()
        let more = app.buttons["mail.reader.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), "the reader's \u{2026}")
        more.tap()
        let item = app.buttons["mail.more.details"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\u{2026} \u{203A} Details: \(app.debugDescription)")
        item.tap()
        let close = app.buttons["mail.details.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the sheet: \(app.debugDescription)")
        let people = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] 'People'")).firstMatch
        XCTAssertTrue(people.waitForExistence(timeout: 5), "the details: \(app.debugDescription)")
        XCTAssertGreaterThan(people.frame.minY, app.windows.firstMatch.frame.height * 0.3, "it opens at half height")
        shot("phone-details")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Done closes it")

        let sender = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mail.sender.'")).firstMatch
        XCTAssertTrue(sender.waitForExistence(timeout: 5), "the sender is a button: \(app.debugDescription)")
        app.openMessageDetails(from: sender)
        XCTAssertTrue(close.waitForExistence(timeout: 5), "a tap on the sender opens Details too")
    }

    func testSenderKeepsCopyAddressOnLongPress() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let row = app.collectionViews.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let sender = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mail.sender.'")).firstMatch
        XCTAssertTrue(sender.wait(for: \.isHittable, toEqual: true, timeout: 5))
        sender.press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["Copy address"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Message details"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["mail.details.close"].exists)
    }

    func testAToastStandsAboveTheBarAndThePlayer() throws {
        for extra in [[String](), ["--sample-episode"]] {
            let app = try launch(["--tab", "plan", "--plan", "--toast-preview"] + extra)
            let toast = any(app, "toast"), bar = any(app, "shell.bar")
            XCTAssertTrue(toast.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(bar.exists)
            XCTAssertTrue(waitUntil(timeout: 3) { toast.frame.maxY <= bar.frame.minY },
                          "toast \(toast.frame) overlaps the bar \(bar.frame)")
            XCTAssertFalse(toast.frame.intersects(app.buttons["shell.switcher"].frame))
            shot(extra.isEmpty ? "toast-above-bar" : "toast-above-player")
            app.terminate()
        }
    }

    func testSkipNoticeClearsExpandedAndFoldedPlayerAndOtherUndo() throws {
        let app = try launch(["--tab", "library", "--library", "--sample-episode", "--player-expanded", "--shell-long-feed", "--skip-notice-preview", "--toast-preview"])
        let notice = any(app, "adSkip.notice"), bar = any(app, "shell.bar"), player = any(app, "shell.player")
        let toast = any(app, "toast")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(player.exists)
        XCTAssertGreaterThanOrEqual(app.buttons["shell.player.play"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["shell.player.hide"].frame.height, 44)
        shot("skip-expanded-player")
        XCTAssertTrue(waitUntil { notice.frame.maxY < bar.frame.minY }, "skip \(notice.frame) covers chrome \(bar.frame)")
        XCTAssertTrue(waitUntil { toast.frame.maxY < notice.frame.minY }, "Undo toasts overlap \(toast.frame), \(notice.frame)")
        XCTAssertLessThanOrEqual(notice.frame.minY - toast.frame.maxY, 20, "keep the notice stack compact")
        XCTAssertTrue(app.buttons["adSkip.undo"].isHittable)
        app.buttons["shell.player.hide"].tap()
        XCTAssertTrue(any(app, "shell.player.chip").waitForExistence(timeout: 3))
        XCTAssertTrue(waitUntil { notice.frame.maxY < bar.frame.minY && toast.frame.maxY < notice.frame.minY })
        shot("skip-folded-player")
        any(app, "shell.player.chip").tap()
        XCTAssertTrue(player.waitForExistence(timeout: 3))
        XCTAssertTrue(waitUntil { notice.frame.maxY < bar.frame.minY && toast.frame.maxY < notice.frame.minY })
        app.buttons["shell.switcher"].tap()
        let settings = app.buttons["shell.page.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 3), "\(settings.frame) \(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
        XCTAssertFalse(app.buttons["toast.undo"].exists)
        shot("skip-with-switcher")
        app.buttons["shell.switcher"].tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 3))
        app.buttons["toast.undo"].tap()
        XCTAssertTrue(toast.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["adSkip.undo"].isHittable)
    }

    func testPodcastHeaderStartsBelowTheCompactNavigationBar() throws {
        let app = try launch(["--tab", "library", "--library", "--sample-episode", "--shell-long-feed", "--skip-notice-preview", "--sample-playing"])
        let show = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'library.podcast.' AND label CONTAINS 'Acquired'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        let header = any(app, "podcast.header")
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let heading = app.staticTexts["library.episodes.heading"].firstMatch
        shot("dense-header-before-count-check")
        XCTAssertTrue(waitUntil { heading.label == "Episodes (40)" }, "Observed heading: \(heading.label); playback: \(app.buttons["podcast.playback"].label)")
        let playback = app.buttons["podcast.playback"]
        XCTAssertEqual(playback.label, "Pause episode")
        playback.tap()
        XCTAssertTrue(waitUntil { playback.label == "Resume episode" })
        let navigation = app.navigationBars.firstMatch
        XCTAssertLessThanOrEqual(header.frame.minY, navigation.frame.maxY + 24, "unused space above the show")
        XCTAssertTrue(app.buttons["Downloaded episode actions"].firstMatch.exists)
        shot("podcast-header-and-bottom-edge")
        app.swipeUp()
        shot("podcast-scrolled-bottom-edge")
    }

    func testEachShortcutHasItsOwnCountAndMoreExcludesThem() throws {
        let app = try launch(["--tab", "plan", "--plan", "--outstanding-reminders", "--mail-fresh"])
        let switcher = app.buttons["shell.switcher"]
        XCTAssertTrue(waitUntil(timeout: 10) { (app.buttons["shell.page.mail"].value as? String)?.contains("need") == true })
        XCTAssertTrue(switcher.label.hasPrefix("More"))
        XCTAssertTrue((app.buttons["shell.page.plan"].value as? String)?.contains("need") == true)
        shot("switcher-badge")
        switcher.tap()
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5))
        XCTAssertTrue((plan.value as? String)?.contains("need") == true, "Plan carries its own count: \(plan.value ?? "")")
        XCTAssertEqual(app.buttons["shell.page.settings"].value as? String ?? "", "", "a page with nothing waiting has no count")
        let mail = app.buttons["shell.page.mail"]
        let unread = Int((mail.value as? String ?? "").split(separator: " ").first ?? "") ?? 0
        XCTAssertGreaterThan(unread, 0, "Mail carries the Inbox's unread: \(mail.value ?? "")")
        shot("switcher-open")
        XCTAssertLessThan(unread, 40, "the badge is unread (\(unread)), not every conversation")
    }

    func testEveryShortcutBadgeIsDrawnAboveTheGlass() throws {
        for tab in ["plan", "mail"] {
            let app = try launch(["--tab", tab, "--plan", "--outstanding-reminders", "--mail-fresh"])
            for page in ["plan", "mail"] {
                let button = app.buttons["shell.page.\(page)"]
                XCTAssertTrue(waitUntil(timeout: 10) { (button.value as? String)?.contains("need") == true })
                XCTAssertTrue(waitUntil(timeout: 5) {
                    guard let filled = try? self.solidBadge(over: button) else { return false }
                    return filled.above > 0.45 && filled.onGlass > 0.45
                }, "\(page)'s count on \(tab): \(String(describing: try? solidBadge(over: button)))")
            }
            shot("badges-above-the-glass-\(tab)")
            app.terminate()
        }
    }

    private func solidBadge(over button: XCUIElement) throws -> (above: Double, onGlass: Double) {
        let picture = XCUIScreen.main.screenshot().image
        let image = try XCTUnwrap(picture.cgImage)
        let scale = CGFloat(image.width) / picture.size.width
        let center = CGPoint(x: button.frame.maxX - 9, y: button.frame.minY + 2)
        func red(_ area: CGRect) throws -> Double {
            let pixels = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale).integral
            let part = try XCTUnwrap(image.cropping(to: pixels))
            var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: part.width, height: part.height, bitsPerComponent: 8,
                                                  bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            let solid = stride(from: 0, to: bytes.count, by: 4).filter {
                bytes[$0] > 170 && bytes[$0 + 1] < 75 && bytes[$0 + 2] < 85
            }
            return Double(solid.count) / Double(part.width * part.height)
        }
        return (try red(CGRect(x: center.x - 6, y: center.y - 8, width: 12, height: 6)),
                try red(CGRect(x: center.x - 6, y: center.y + 2, width: 12, height: 6)))
    }

    func testThePagingButtonsStepEachModeAndTodayReturns() throws {
        for (mode, name, unit) in [("week", "Week", "week"), ("day", "Day", "day")] {
            let app = try launch(["--tab", "plan", "--plan", "-planMode", mode])
            let period = any(app, "plan.mode")
            XCTAssertTrue(period.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(period.label.hasPrefix(name), "\(mode): \(period.label)")
            let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"], today = app.buttons["plan.today"]
            let weather = app.buttons["plan.weather"]
            let more = app.buttons["mobile.week.more"]
            func count(_ predicate: String) -> Int {
                app.descendants(matching: .any).matching(NSPredicate(format: predicate)).count
            }
            XCTAssertEqual(count("identifier == 'plan.mode'"), 1, "one period picker")
            XCTAssertEqual(count("identifier == 'plan.title'"), 0, "no title menu beside it")
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Previous \(unit)")).count, 1, "one \u{2039}")
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Next \(unit)")).count, 1, "one \u{203A}")
            let todays = count("label == 'Today' OR label BEGINSWITH 'Return to'")
            XCTAssertEqual(todays, 0, "no Today on the current \(mode)")
            let slot = weather.exists ? weather : more
            XCTAssertLessThanOrEqual(previous.frame.maxX, period.frame.minX + 1)
            XCTAssertLessThanOrEqual(period.frame.maxX, next.frame.minX + 1)
            XCTAssertLessThanOrEqual(next.frame.maxX, slot.frame.minX + 1)
            if weather.exists { XCTAssertLessThanOrEqual(slot.frame.maxX, more.frame.minX + 1) }
            for control in [period, next, slot, more] {
                XCTAssertEqual(control.frame.midY, previous.frame.midY, accuracy: 12, "on the top row")
            }
            for control in [previous, next] {
                XCTAssertGreaterThanOrEqual(control.frame.height, 43, "a full-size target")
            }
            XCTAssertTrue(more.isHittable)
            let previousFrame = previous.frame, nextFrame = next.frame
            XCTAssertTrue(weather.waitForExistence(timeout: 5) && weather.isHittable)
            let weatherFrame = weather.frame
            let moreFrame = more.frame
            let nextPoint = app.pointAtCenter(of: next)
            if mode == "week" {
                XCTAssertGreaterThanOrEqual(weatherFrame.width, 44)
                XCTAssertGreaterThanOrEqual(weatherFrame.height, 44)
                weather.tap()
                let forecast = app.navigationBars["New York"]
                XCTAssertTrue(forecast.waitForExistence(timeout: 5))
                app.buttons["sheet.close"].tap()
                XCTAssertTrue(forecast.waitForNonExistence(timeout: 5))
            }
            shot("plan-\(mode)")

            let start = period.value as? String
            let dayText = { (offset: Int) -> String in
                Calendar.current.date(byAdding: .day, value: offset, to: Date())!
                    .formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            }
            if mode == "day" { XCTAssertEqual(start, dayText(0), "the picker names the day") }
            nextPoint.tap()
            XCTAssertTrue(waitUntil(timeout: 5) { (period.value as? String) != start && today.exists && today.isEnabled },
                          "it stepped, and Today is back")
            if mode == "day" { XCTAssertEqual(period.value as? String, dayText(1), "\u{203A} steps one day") }
            XCTAssertEqual(count("label == 'Today' OR label BEGINSWITH 'Return to'"), 1, "still one Today")
            XCTAssertTrue(period.label.hasPrefix(name), "the period's name stays")
            func checkFrames() {
                XCTAssertEqual(today.frame, weatherFrame, "Today takes the exact Weather button frame")
                XCTAssertEqual(previous.frame, previousFrame)
                XCTAssertEqual(next.frame, nextFrame)
                XCTAssertEqual(more.frame, moreFrame)
            }
            checkFrames()
            shot("plan-" + mode + "-next")
            let firstFuturePeriod = period.value as? String
            nextPoint.tap()
            XCTAssertTrue(waitUntil(timeout: 5) { (period.value as? String) != firstFuturePeriod })
            if mode == "day" { XCTAssertEqual(period.value as? String, dayText(2)) }
            checkFrames()
            today.tap()
            XCTAssertTrue(waitUntil(timeout: 5) { (period.value as? String) == start && !today.exists },
                          "Today returns, and goes")
            previous.tap()
            XCTAssertTrue(waitUntil(timeout: 5) { (period.value as? String) != start && today.exists }, "back a \(mode)")
            if mode == "day" {
                XCTAssertEqual(period.value as? String, dayText(-1))
            }
            checkFrames()
            app.terminate()
        }
    }

    func testPagingKeepsItsPositionsWithoutForecastData() throws {
        for mode in ["day", "week"] {
            try checkPagingWithoutForecast(mode: mode)
        }
    }

    private func checkPagingWithoutForecast(mode: String) throws {
        let app = try launch(["--tab", "plan", "-planMode", mode])
        let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"]
        let more = app.buttons["mobile.week.more"], today = app.buttons["plan.today"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["plan.weather"].exists)
        let currentFrames = [previous.frame, next.frame, more.frame]

        next.tap()
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual([previous.frame, next.frame, more.frame], currentFrames)
        XCTAssertGreaterThanOrEqual(today.frame.height, 44)
        today.tap()
        XCTAssertTrue(today.waitForNonExistence(timeout: 5))
        XCTAssertEqual([previous.frame, next.frame, more.frame], currentFrames)
        app.terminate()
    }

    func testTheDayHeadingOpensTheDaysListWithoutAnIcon() throws {
        let app = try launch(["--tab", "plan", "--plan", "-planMode", "week"])
        XCTAssertTrue(any(app, "plan.mode").waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show all'")).firstMatch.exists,
                       "no list icon beside the day numbers")
        XCTAssertFalse(app.images["list.bullet"].exists)
        let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar.day.items.'")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5), app.debugDescription)
        day.tap()
        XCTAssertTrue(any(app, "calendar.day.items.list").waitForExistence(timeout: 5), "the day's list")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("zzznomatchingdayitem")
        let empty = any(app, "calendar.day.noMatches")
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        shot("day-no-matches")
        search.buttons.firstMatch.tap()
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
    }

    func testALonePageHasNoShortcutButKeepsSettingsOneTapAway() throws {
        let app = try launch(["--tab", "plan"], modules: "none")
        XCTAssertFalse(app.buttons["shell.page.plan"].exists, "a lone page needs no button to reach itself")
        shot("lone-page")
        app.buttons["shell.switcher"].tap()
        let settings = app.buttons["shell.page.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3), app.debugDescription)
        settings.tap()
        XCTAssertTrue(app.buttons["sheet.close"].firstMatch.waitForExistence(timeout: 5), "Settings didn't open")
    }

    func testTheSwitcherOpensUpwardsClosesAndOpensEachPage() throws {
        let app = try launch(["--tab", "plan"])
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tab bar is gone")
        XCTAssertFalse(app.buttons["page.review"].exists, "Review moved into the switcher")

        let switcher = app.buttons["shell.switcher"]
        switcher.tap()
        let notes = app.buttons["shell.page.notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        let plan = app.buttons["shell.page.plan"], settings = app.buttons["shell.page.settings"]
        XCTAssertEqual(plan.frame.midY, switcher.frame.midY, accuracy: 2)
        XCTAssertLessThan(notes.frame.maxY, switcher.frame.minY + 1)
        XCTAssertLessThan(settings.frame.minY, notes.frame.minY, "Settings is the top of the column")
        XCTAssertTrue(plan.isSelected, "the page showing is marked")

        switcher.tap()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))

        switcher.tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))

        switcher.tap()
        notes.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { self.any(app, "page.title").label == "Notes" }, app.debugDescription)
        switcher.tap()
        app.buttons["shell.page.body"].tap()
        XCTAssertTrue(any(app, "body.title").waitForExistence(timeout: 5), app.debugDescription)

        switcher.tap()
        app.buttons["shell.page.settings"].tap()
        let done = app.buttons["sheet.close"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Settings didn't open")
        done.tap()
        switcher.tap()
        app.buttons["shell.page.review"].tap()
        XCTAssertTrue(app.buttons["sheet.close"].firstMatch.waitForExistence(timeout: 5), "Review didn't open")
    }

    func testTheFieldOffersAddThenSearchResultsAndAsk() throws {
        let app = try launch(["--tab", "plan"])
        let field = app.textFields["shell.field"]
        field.tap()
        XCTAssertTrue(any(app, "page.add.list").waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["shell.add"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["mobile.week.add.event"].exists)
        XCTAssertFalse(app.buttons["shell.switcher"].exists)
        XCTAssertTrue(app.buttons["shell.ai"].isHittable)

        field.typeText("lunch")
        let ask = app.buttons["shell.ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 3))
        XCTAssertTrue(ask.label.contains("Ask Banana"), ask.label)

        app.buttons["shell.field.clear"].tap()
        if app.buttons["shell.field.clear"].exists { app.buttons["shell.field.clear"].tap() }
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["shell.ai"].exists)
        XCTAssertFalse(any(app, "shell.results").exists || any(app, "page.add.list").exists)
    }

    func testAnEmptyQuickSearchSaysWhereItLookedBeforeOfferingWiderSearches() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let field = app.textFields["shell.field"]
        field.tap()
        field.typeText("zxqv987654")
        let none = app.staticTexts["shell.results.none"]
        XCTAssertTrue(none.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(none.label, "No matches on this device")
        let wider = any(app, "shell.more.mail")
        XCTAssertTrue(wider.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(none.frame.maxY, wider.frame.minY, "the result comes before the ways to search further")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Empty quick search"
        capture.lifetime = .keepAlways
        add(capture)
        wider.tap()
        XCTAssertTrue(any(app, "mail.search.close").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "zxqv987654", "the wider search keeps the words")
    }

    func testApplyingAndClearingAMailFilterKeepsTheWordsAndReturnsAllResults() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let field = app.textFields["shell.field"]
        field.tap()
        field.typeText("the")
        let unread = any(app, "mail.search.filter.unread")
        XCTAssertTrue(unread.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertGreaterThanOrEqual(min(unread.frame.width, unread.frame.height), 43.5)
        unread.tap()
        XCTAssertTrue(any(app, "mail.search.close").waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "the")
        XCTAssertTrue(unread.waitForExistence(timeout: 5))
        XCTAssertTrue(unread.isHittable)
        XCTAssertFalse(any(app, "mail.search.filter.starred").exists)
        unread.tap()
        XCTAssertTrue(unread.waitForNonExistence(timeout: 5))
        let count = any(app, MailID.listCount)
        XCTAssertTrue(waitUntil(timeout: 5) {
            count.exists && (count.label.split(separator: " ").compactMap { Int($0) }.first ?? 0) > 5
        })
        XCTAssertEqual(field.value as? String, "the")
    }

    func testResultsFromMailListMailFirstAndShowAllOpensMailsSearch() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let field = app.textFields["shell.field"]
        field.tap()
        field.typeText("the")
        let firstHit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'shell.hit.'")).firstMatch
        XCTAssertTrue(firstHit.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(firstHit.identifier, "shell.hit.mail", "searching from Mail lists mail first")
        let more = any(app, "shell.more.mail")
        XCTAssertTrue(more.waitForExistence(timeout: 5), "more than five conversations: the rest are one tap away")
        XCTAssertFalse(any(app, "shell.calendarSearch").exists)
        more.tap()
        XCTAssertTrue(any(app, "mail.search.close").waitForExistence(timeout: 5), app.debugDescription)
        let count = any(app, "mail.list.count")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("results"), count.label)
        XCTAssertGreaterThan(count.label.split(separator: " ").compactMap { Int($0) }.first ?? 0, 5, count.label)
        let place = any(app, "mail.list.placeMenu")
        XCTAssertTrue(place.label.contains("“the”"), place.label)
        XCTAssertLessThanOrEqual(place.frame.maxX, count.frame.minX + 1)
        XCTAssertGreaterThan(count.frame.midY, place.frame.midY)
        XCTAssertLessThan(count.frame.midY, place.frame.maxY)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Mail query and result count"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertEqual(field.value as? String, "the", "the field holds the words of the search on screen")
        XCTAssertTrue(app.buttons["shell.field.clear"].exists)
        place.tap()
        let edit = app.buttons["Edit search"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 3), app.debugDescription)
        edit.tap()
        XCTAssertEqual(field.value as? String, "the")
        XCTAssertFalse(any(app, "shell.hit.mail").waitForExistence(timeout: 1), "editing changes the mail search in place")
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(any(app, "mail.search.close").waitForNonExistence(timeout: 5), "clearing the words leaves the search")
        XCTAssertFalse(any(app, "mail.list.placeMenu").label.contains("“the”"))
    }

    func testLongMailSearchKeepsItsCountAndActionsVisibleAtLargeText() throws {
        let query = "Checking whether the September client review can move to next week"
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-search", query,
                              "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let place = any(app, MailID.placeMenu)
        let count = any(app, MailID.listCount)
        let close = app.buttons["mail.search.close"]
        let compose = app.buttons[MailID.compose]
        XCTAssertTrue(count.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(place.label.contains(query))
        XCTAssertGreaterThanOrEqual(count.frame.minY, place.frame.maxY - 1)
        XCTAssertLessThanOrEqual(count.frame.maxX, close.frame.minX)
        XCTAssertTrue(close.isHittable && compose.isHittable)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        XCTAssertLessThanOrEqual(close.frame.maxX, compose.frame.minX)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Long Mail query at large text"
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testAnEmailFoundByItsAttachmentSaysWhereTheWordsAre() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let field = app.textFields["shell.field"]
        field.tap()
        field.typeText("retainer")
        let hit = any(app, "shell.hit.mail")
        XCTAssertTrue(hit.waitForExistence(timeout: 5), app.debugDescription)
        let shows = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'monthly retainer'")).firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 5) || hit.label.contains("monthly retainer"), hit.label)
    }

    func testAPickFromTheAddListOpensItOnItsPage() throws {
        let app = try launch(["--tab", "plan"])
        app.textFields["shell.field"].tap()
        app.buttons["shell.add"].tap()
        let reminder = app.buttons["Reminder"].firstMatch
        XCTAssertTrue(reminder.waitForExistence(timeout: 3), app.debugDescription)
        reminder.tap()
        XCTAssertTrue(app.navigationBars.firstMatch.buttons["Cancel"].waitForExistence(timeout: 5)
                      || app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2),
                      "the reminder sheet didn't open")
    }

    func testLargeTextMiniPlayerPreservesSelectionAndTransport() throws {
        let app = try launch(["--tab", "plan", "--sample-episode", "--sample-playing",
                              "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let chip = app.buttons["shell.player.chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let selection = chip.label
        chip.tap()
        let open = app.buttons["shell.player.open"]
        let play = app.buttons["shell.player.play"]
        let fold = app.buttons["shell.player.hide"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertFalse(open.label.isEmpty)
        XCTAssertEqual(selection, "Player, " + open.label)
        XCTAssertEqual(play.label, "Pause")
        XCTAssertFalse(open.frame.intersects(play.frame))
        XCTAssertFalse(open.frame.intersects(fold.frame))
        XCTAssertFalse(play.frame.intersects(fold.frame))
        if app.frame.height > app.frame.width {
            XCTAssertGreaterThanOrEqual(fold.frame.minY, play.frame.maxY)
        }
        shot("player-accessibility-size")
        play.tap()
        XCTAssertTrue(waitUntil { play.label == "Play" })
        fold.tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertEqual(chip.label, selection)
        XCTAssertEqual(app.buttons["shell.player.chip.play"].label, "Play")
        chip.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.sliders["player.scrubber"].waitForExistence(timeout: 5))
    }

    func testThePlayerStartsFoldedInTheFieldOpensFoldsAndASwipeStopsIt() throws {
        let app = try launch(["--tab", "plan", "--sample-episode", "--sample-playing"])
        let capsule = any(app, "shell.player")
        let chip = app.buttons["shell.player.chip"], play = app.buttons["shell.player.chip.play"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(capsule.exists, "the player starts folded into the field")
        let field = app.textFields["shell.field"], ai = app.buttons["shell.ai"]
        XCTAssertGreaterThan(chip.frame.minX, field.frame.minX, "the chip sits at the trailing end of the field")
        XCTAssertLessThanOrEqual(play.frame.maxX, ai.frame.minX + 1)
        XCTAssertGreaterThanOrEqual(play.frame.height, 44)
        XCTAssertEqual(play.label, "Pause")
        play.tap()
        XCTAssertTrue(waitUntil { play.label == "Play" }, "the chip's button pauses")
        shot("player-folded")

        chip.press(forDuration: 1.2)
        let openPlayer = app.buttons["Open Player"]
        XCTAssertTrue(openPlayer.waitForExistence(timeout: 3), app.debugDescription)
        openPlayer.tap()
        XCTAssertTrue(app.sliders["player.scrubber"].waitForExistence(timeout: 5), "the long-press menu opens the full player")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.sliders["player.scrubber"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(chip.waitForExistence(timeout: 3), "closing the full player leaves the chip folded")

        chip.tap()
        XCTAssertTrue(capsule.waitForExistence(timeout: 3), "a tap opens the mini player")
        XCTAssertTrue(chip.waitForNonExistence(timeout: 3))
        XCTAssertLessThan(capsule.frame.maxY, app.buttons["shell.switcher"].frame.minY + 1)

        app.buttons["shell.player.hide"].tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 3), "the mini player folds back into the field")
        let start = chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -140, dy: 0)))
        XCTAssertTrue(chip.waitForNonExistence(timeout: 3), "a swipe away stops playback")
        XCTAssertFalse(capsule.exists)
    }

    func testTheFoldedPlayerKeepsTheBarStillOnATick() throws {
        let app = try launch(["--tab", "plan", "--sample-episode", "--shell-tick", "--perf-trace"])
        XCTAssertTrue(app.buttons["shell.player.chip"].waitForExistence(timeout: 10), app.debugDescription)
        func count(_ id: String) -> Int { Int(any(app, id).value as? String ?? "") ?? -1 }
        XCTAssertTrue(waitUntil(timeout: 10) { count("shell.performance.bar") > 0 }, app.debugDescription)
        _ = waitUntil(timeout: 3) { false }
        let bar = count("shell.performance.bar"), root = count("shell.performance.root")
        let plan = count("day.performance.renderCount")
        _ = waitUntil(timeout: 4.5) { false }
        XCTAssertEqual(count("shell.performance.bar"), bar, "the bar redrew on a tick")
        XCTAssertEqual(count("shell.performance.root"), root, "the shell redrew on a tick")
        XCTAssertEqual(count("day.performance.renderCount"), plan, "the plan redrew on a tick")
    }

    func testThePlaybackTickRedrawsOnlyTheProgressLine() throws {
        let app = try launch(["--tab", "plan", "--sample-episode", "--player-expanded", "--shell-tick", "--perf-trace"])
        XCTAssertTrue(any(app, "shell.player").waitForExistence(timeout: 10))
        func count(_ id: String) -> Int { Int(any(app, id).value as? String ?? "") ?? -1 }
        XCTAssertTrue(waitUntil(timeout: 10) { count("shell.performance.line") > 0 }, app.debugDescription)
        _ = waitUntil(timeout: 3) { false }
        let bar = count("shell.performance.bar"), root = count("shell.performance.root")
        let plan = count("day.performance.renderCount"), line = count("shell.performance.line")
        _ = waitUntil(timeout: 4.5) { false }
        XCTAssertGreaterThanOrEqual(count("shell.performance.line") - line, 3, "the line follows the playhead")
        XCTAssertEqual(count("shell.performance.bar"), bar, "the bar redrew on a tick")
        XCTAssertEqual(count("shell.performance.root"), root, "the shell redrew on a tick")
        XCTAssertEqual(count("day.performance.renderCount"), plan, "the plan redrew on a tick")
    }

    func testTypingASearchRedrawsTheBarOnlyWhenTheFieldModeChanges() throws {
        let app = try launch(["--tab", "plan", "--mail-fresh", "--perf-trace"])
        func count(_ id: String) -> Int { Int(any(app, id).value as? String ?? "") ?? -1 }
        XCTAssertTrue(waitUntil(timeout: 10) { count("shell.performance.bar") > 0 }, app.debugDescription)
        let field = app.textFields["shell.field"]
        field.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { app.keyboards.count > 0 })
        _ = waitUntil(timeout: 1) { false }
        let bar = count("shell.performance.bar")
        field.typeText("meeting")
        _ = waitUntil(timeout: 3) { false }
        let redrawn = count("shell.performance.bar") - bar
        print("bar redrawn \(redrawn) times for 7 keystrokes and their results")
        XCTAssertLessThanOrEqual(redrawn, 2, "the bar redrew \(redrawn) times while typing")
    }

    func testPlanBehindMailWaitsToPrepareItsDays() throws {
        let app = try launch(["--tab", "plan", "-planMode", "day", "--mail-fresh", "--hidden-plan-recompute-regression"])
        func count(_ id: String) -> Int { Int(any(app, id).value as? String ?? "") ?? -1 }
        XCTAssertTrue(waitUntil(timeout: 10) { count("day.performance.renderCount") > 0 }, app.debugDescription)
        let mail = app.buttons["shell.page.mail"]
        XCTAssertTrue(mail.waitForExistence(timeout: 5), app.debugDescription)
        mail.tap()
        XCTAssertTrue(app.collectionViews.cells.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let prepared = count("calendar.performance.preparations")
        XCTAssertTrue(mail.isSelected)
        XCTAssertTrue(waitUntil(timeout: 12) { count("calendar.performance.offscreenChanges") == 20 })
        XCTAssertTrue(mail.isSelected)
        XCTAssertEqual(count("calendar.performance.preparations"), prepared, "Plan prepared its days behind Mail")
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 3))
        plan.tap()
        XCTAssertTrue(waitUntil { plan.isSelected })
        XCTAssertTrue(waitUntil(timeout: 5) { count("calendar.performance.preparations") > prepared },
                      "back in front, Plan drew what changed while it was behind")
    }

    func testTheMailReaderHasBackMoreReplyAndArchive() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let row = app.collectionViews.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.textFields["Search"].exists && app.textFields["Search"].frame.minY < 200)
        row.tap()
        let more = app.buttons["mail.reader.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(any(app, "mail.conversation.back").exists)
        XCTAssertTrue(app.buttons["shell.reply"].exists, "the field reads Reply or ask in a conversation")
        XCTAssertTrue(app.buttons["shell.archive"].exists, "Archive sits beside the field")

        more.tap()
        XCTAssertTrue(app.buttons["Star"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Mark unread"].exists)
        XCTAssertTrue(app.buttons["Older"].exists)
        app.buttons["Star"].tap()

        app.buttons["shell.reply"].tap()
        XCTAssertTrue(any(app, "mail.composer.body").waitForExistence(timeout: 5)
                      || app.textViews.firstMatch.waitForExistence(timeout: 3), "Reply opened no composer")
        let newest = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'mail.sender.'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        let pull = newest.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pull.press(forDuration: 0.05, thenDragTo: pull.withOffset(CGVector(dx: 0, dy: 220)))
        XCTAssertTrue(any(app, "mail.composer.folded").waitForExistence(timeout: 5), "the box folded into the field")
        more.tap()
        let discard = app.buttons["mail.more.discardDraft"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 3) || app.buttons["Discard draft"].waitForExistence(timeout: 2))
        (discard.exists ? discard : app.buttons["Discard draft"].firstMatch).tap()

        XCTAssertTrue(app.buttons["shell.archive"].waitForExistence(timeout: 5))
        let title = any(app, "mail.conversation.title")
        let subject = title.label
        app.buttons["shell.archive"].tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !title.exists || title.label != subject },
                      "Archive didn't take \(subject) away")
    }

    private func attachScreen(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertVisibleConversation(
        _ app: XCUIApplication,
        subject expectedSubject: String,
        step: String,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let title = app.descendants(matching: .any).matching(identifier: MailID.conversationTitle).firstMatch
        let window = app.windows.firstMatch
        let reached = waitUntil(timeout: timeout) {
            guard title.exists, window.exists else { return false }
            let tf = title.frame
            let wf = window.frame
            let onScreen = tf.width > 0 && tf.minX >= wf.minX - 1 && tf.maxX <= wf.maxX + 1
            return onScreen && title.label == expectedSubject && title.isHittable
        }
        let tf = title.exists ? title.frame : .zero
        let wf = window.exists ? window.frame : .zero
        let label = title.exists ? title.label : "<missing>"
        let hittable = title.exists ? title.isHittable : false
        NSLog("RAPID-ARCHIVE-CHECK [%@] expected='%@' actual='%@' titleFrame=%@ windowFrame=%@ hittable=%d",
              step, expectedSubject, label, NSCoder.string(for: tf), NSCoder.string(for: wf), hittable ? 1 : 0)
        attachScreen(step, app: app)
        XCTAssertTrue(reached,
                      "step \(step): expected onscreen '\(expectedSubject)', got '\(label)' titleFrame=\(tf) windowFrame=\(wf) hittable=\(hittable)",
                      file: file, line: line)
    }

    func testRapidArchiveAdvancesVisibleEmailOnEveryTap() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let rowInvite = any(app, MailID.row("invite"))
        XCTAssertTrue(rowInvite.waitForExistence(timeout: 15), app.debugDescription)
        rowInvite.tap()
        assertVisibleConversation(app, subject: "Invitation: Design review", step: "caseA-01-open-invite")

        let archive = app.buttons["shell.archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), app.debugDescription)
        archive.tap()
        assertVisibleConversation(app, subject: "Northwind kickoff", step: "caseA-02-after-single-archive")

        let center = archive.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleTap()
        assertVisibleConversation(app, subject: "Contract draft", step: "caseA-03-after-doubletap-1")

        center.doubleTap()
        assertVisibleConversation(app, subject: "Dispatch no. 212: the week in review", step: "caseA-04-after-doubletap-2")

        any(app, MailID.back).tap()
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(any(app, MailID.row("q3")).waitForExistence(timeout: 5))
        XCTAssertFalse(any(app, MailID.row("invite")).exists)
        XCTAssertFalse(any(app, MailID.row("plain-chain")).exists)
        XCTAssertFalse(any(app, MailID.row("receipt")).exists)
        XCTAssertFalse(any(app, MailID.row("me-newest")).exists)
        XCTAssertFalse(any(app, MailID.row("vip-1")).exists)
        XCTAssertTrue(any(app, MailID.row("newsletter")).exists)

        any(app, MailID.row("q3")).tap()
        assertVisibleConversation(app, subject: "Q3 numbers before Thursday", step: "caseB-01-open-q3")

        center.doubleTap()
        assertVisibleConversation(app, subject: "Standup notes: Monday", step: "caseB-02-after-doubletap-1")

        center.doubleTap()
        assertVisibleConversation(app, subject: "[abrega/app] Update the release notes (#1047)", step: "caseB-03-after-doubletap-2")

        any(app, MailID.back).tap()
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(any(app, MailID.row("q3")).exists)
        XCTAssertFalse(any(app, MailID.row("newsletter")).exists)
        XCTAssertFalse(any(app, MailID.row("standup")).exists)
        XCTAssertFalse(any(app, MailID.row("no-name")).exists)
        XCTAssertTrue(any(app, MailID.row("github-8")).waitForExistence(timeout: 5))

        any(app, MailID.row("github-8")).tap()
        assertVisibleConversation(app, subject: "[abrega/app] Update the release notes (#1047)", step: "caseC-01-open-github8")

        let pager = any(app, MailID.pager)
        XCTAssertTrue(pager.waitForExistence(timeout: 5))
        let from = pager.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55))
        let to = pager.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55))
        from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        assertVisibleConversation(app, subject: "[abrega/app] Add tests for the cursor (#1046)", step: "caseC-02-after-swipe")

        center.doubleTap()
        assertVisibleConversation(app, subject: "Pilot numbers", step: "caseC-03-after-doubletap")

        any(app, MailID.back).tap()
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(any(app, MailID.row("github-8")).waitForExistence(timeout: 5))
        XCTAssertFalse(any(app, MailID.row("github-7")).exists)
        XCTAssertFalse(any(app, MailID.row("github-6")).exists)
        XCTAssertTrue(any(app, MailID.row("vip-2")).exists)
    }
}
