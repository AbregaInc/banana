import XCTest

final class AssistantNutritionTests: XCTestCase {
    private let calendar = AssistantNutrition.calendar(TimeZone(identifier: "America/New_York")!)
    private func surface() -> AssistantNutritionSurface {
        .init(revision: 1, metric: .protein, start: "2026-03-07", end: "2026-03-09", weekdaysOnly: false, compare: true, search: "")
    }

    func testWeeksStartOnTheConfiguredWeekdayAcrossDaylightSaving() throws {
        var configured = calendar
        let now = try AssistantNutrition.date("2026-03-10", calendar: configured)
        for (weekday, first, last, current) in [(1, "2026-03-01", "2026-03-07", "2026-03-08"), (2, "2026-03-02", "2026-03-08", "2026-03-09")] {
            configured.firstWeekday = weekday
            let prior = try AssistantNutrition.resolve(surface(), period: "last_week", now: now, calendar: configured)
            let active = try AssistantNutrition.resolve(surface(), period: "this_week", now: now, calendar: configured)
            XCTAssertEqual(prior.start, first)
            XCTAssertEqual(prior.end, last)
            XCTAssertEqual(active.start, current)
            XCTAssertEqual(active.end, "2026-03-10")
        }
    }

    func testMealReviewCanCloseAfterTheOriginalIsDeletedAndTracksTheSavedCopy() throws {
        let original = try meal("2026-03-08", 12)
        let saved = try meal("2026-03-09", 18)
        var view = surface()
        XCTAssertEqual(view.mealReview(in: [original]), .chart)
        view.draftMealID = original.id.uuidString.lowercased()
        view.draftID = saved.id.uuidString.lowercased()
        view.draftDate = "2026-03-09"
        XCTAssertEqual(view.mealReview(in: [original]), .draft(original, try AssistantNutrition.date("2026-03-09"), saved.id))
        XCTAssertEqual(view.mealReview(in: []), .unavailable)
        XCTAssertEqual(view.mealReview(in: [saved]), .saved(saved))
        XCTAssertEqual(view.mealReview(in: [original, saved]), .saved(saved))
        view.draftDate = "invalid"
        XCTAssertEqual(view.mealReview(in: [original]), .unavailable)
        view.draftID = nil
        XCTAssertEqual(view.mealReview(in: [original]), .unavailable)
    }
    private func meal(_ day: String, _ protein: Double, name: String = "Breakfast") throws -> MealEntry {
        MealEntry(date: try AssistantNutrition.date(day, calendar: calendar), items: [
            MealItem(name: "Yogurt", serving: "1 cup", macros: .init(calories: 100, proteinGrams: protein))
        ], name: name)
    }
    #if BANANA_AI
    @MainActor func testEmptyFoodResultsDoNotReportAZeroIntake() throws {
        var view = surface()
        func text(_ meals: [MealEntry]) -> String {
            AssistantNutrition.summary(AssistantNutrition.days(view, meals: meals, calendar: calendar), surface: view)
        }
        XCTAssertTrue(text([]).hasPrefix("No meals logged"))
        let entry = try meal("2026-03-08", 0)
        XCTAssertTrue(text([entry]).contains("1 of 3 days logged"))
        view.search = "lentils"
        XCTAssertTrue(text([entry]).hasPrefix("No matching meals"))
    }
    #endif

    func testFoodSearchUsesWholePhrasesWithinOneLoggedName() throws {
        let names = ["Graham crackers", "Ham sandwich", "Pineapple, raw", "Apple pie", "Egg, whole, dried", "Eggplant"]
        let meals = try names.map { item -> MealEntry in
            var entry = try meal("2026-03-09", 8, name: "Snack")
            entry.items[0].name = item
            return entry
        }
        for (query, expected) in [("ham", [1]), ("apple", [3]), ("eggs", [4]), ("Snack Graham", []), ("ham sandwich", [1])] {
            var view = surface()
            view.search = query
            let matches = AssistantNutrition.days(view, meals: meals, calendar: calendar).flatMap(\.meals)
            XCTAssertEqual(matches.map(\.id), expected.map { meals[$0].id }, query)
        }
    }

    func testSampleCountsCoverChartTotalsRegardlessOfSelectedPreview() throws {
        var view = surface()
        view.selectedDay = "2026-03-09"
        let entries = try [meal("2026-03-04", 11, name: "Sample"), meal("2026-03-08", 7, name: "Sample"),
                           meal("2026-03-09", 1)]
        let days = AssistantNutrition.timeline(view, meals: entries, calendar: calendar)
        let counts = AssistantNutrition.sampleCounts(days) { $0.name == "Sample" }
        XCTAssertEqual(days.compactMap(\.value).reduce(0, +), 8)
        XCTAssertEqual(counts.current, 1)
        XCTAssertEqual(counts.prior, 1)
        view.weekdaysOnly = true
        let filtered = AssistantNutrition.timeline(view, meals: entries, calendar: calendar)
        let reduced = AssistantNutrition.sampleCounts(filtered) { $0.name == "Sample" }
        XCTAssertEqual(reduced.current, 0)
        XCTAssertEqual(reduced.prior, 1)
    }

    func testMissingDaysAreNotZeroAndSameDayMealsSum() throws {
        let days = AssistantNutrition.days(surface(), meals: [try meal("2026-03-07", 10), try meal("2026-03-07", 20)], calendar: calendar)
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].value, 30)
        XCTAssertNil(days[1].value)
        XCTAssertNil(days[2].value)
    }
    func testPreviousIntervalUsesCalendarDaysAcrossDST() throws {
        let days = AssistantNutrition.days(surface(), meals: [try meal("2026-03-04", 15), try meal("2026-03-06", 25)], calendar: calendar)
        XCTAssertEqual(days.map(\.id), ["2026-03-07", "2026-03-08", "2026-03-09"])
        XCTAssertEqual(days[0].previous, 15)
        XCTAssertEqual(days[2].previous, 25)
    }
    func testWeekdaysAndFoodSearchFilterActualEntries() throws {
        var view = surface(); view.weekdaysOnly = true; view.search = "yogurt"
        let days = AssistantNutrition.days(view, meals: [try meal("2026-03-09", 18)], calendar: calendar)
        XCTAssertEqual(days.map(\.id), ["2026-03-09"])
        XCTAssertEqual(days.first?.value, 18)
        view.search = "not logged"
        XCTAssertNil(AssistantNutrition.days(view, meals: [try meal("2026-03-09", 18)], calendar: calendar).first?.value)
    }
    func testMealNameSearchAndMetricSelection() throws {
        var view = surface(); view.search = "breakfast"; view.metric = .calories
        XCTAssertEqual(AssistantNutrition.days(view, meals: [try meal("2026-03-09", 18)], calendar: calendar).last?.value, 100)
    }
    func testInvalidDatesRangesAndSelectionAreRejected() throws {
        XCTAssertThrowsError(try AssistantNutrition.date("2026-02-30", calendar: calendar))
        var view = surface(); view.end = "2026-03-01"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: calendar))
        view = surface(); view.end = "2027-01-01"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: calendar))
        view = surface(); view.weekdaysOnly = true; view.selectedDay = "2026-03-08"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: calendar))
        view = surface(); view.selectedDay = "2026-03-10"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: calendar))
    }
    func testDraftRequiresValidMealIdentityAndDate() throws {
        var view = surface(); view.draftMealID = "invented"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: calendar))
        view.draftMealID = UUID().uuidString; view.draftDate = "2026-03-10"
        XCTAssertNoThrow(try AssistantNutrition.validate(view, calendar: calendar))
    }
    func testRelativePeriodsUseNativeCalendarArithmetic() throws {
        let now = try AssistantNutrition.date("2026-03-09", calendar: calendar)
        let month = try AssistantNutrition.resolve(surface(), period: "this_month", now: now, calendar: calendar)
        XCTAssertEqual(month.start, "2026-03-01"); XCTAssertEqual(month.end, "2026-03-09")
        let last = try AssistantNutrition.resolve(surface(), period: "last_month", now: now, calendar: calendar)
        XCTAssertEqual(last.start, "2026-02-01"); XCTAssertEqual(last.end, "2026-02-28")
        let week = try AssistantNutrition.resolve(surface(), period: "last_7_days", now: now, calendar: calendar)
        XCTAssertEqual(week.start, "2026-03-03"); XCTAssertEqual(week.end, "2026-03-09")
        var monday = calendar; monday.firstWeekday = 2
        let currentWeek = try AssistantNutrition.resolve(surface(), period: "this_week", now: now, calendar: monday)
        XCTAssertEqual(currentWeek.start, "2026-03-09"); XCTAssertEqual(currentWeek.end, "2026-03-09")
    }
    func testWeekdayFilterAlsoExcludesPriorWeekendMeals() throws {
        var view = surface(); view.start = "2026-03-09"; view.end = "2026-03-10"; view.weekdaysOnly = true
        let days = AssistantNutrition.days(view, meals: [try meal("2026-03-07", 20), try meal("2026-03-08", 30)], calendar: calendar)
        XCTAssertEqual(days.count, 2)
        XCTAssertTrue(days.allSatisfy { $0.previous == nil })
    }
    func testBothPeriodsNormalizeMidnightOffsetChanges() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let local = AssistantNutrition.calendar(zone)
        let entries = try ["2026-09-06", "2026-09-07", "2026-09-08", "2026-09-09"].map { day -> MealEntry in
            var entry = try meal(day, 7)
            entry.date = try AssistantNutrition.date(day, calendar: local).addingTimeInterval(43_200)
            return entry
        }
        var view = surface()
        view.start = "2026-09-06"
        view.end = "2026-09-08"
        let current = AssistantNutrition.timeline(view, meals: entries, calendar: local)
        XCTAssertEqual(current.map(\.id), ["2026-09-06", "2026-09-07", "2026-09-08"])
        XCTAssertEqual(current.compactMap(\.value), [7, 7, 7])
        view.end = "2026-12-08"
        XCTAssertThrowsError(try AssistantNutrition.validate(view, calendar: local))
        view.start = "2026-09-09"
        view.end = "2026-09-11"
        for limited in [false, true] {
            view.weekdaysOnly = limited
            let prior = AssistantNutrition.timeline(view, meals: entries, calendar: local)
            XCTAssertEqual(prior.compactMap(\.previous), limited ? [7, 7] : [7, 7, 7])
            XCTAssertEqual(prior.compactMap(\.value), [7])
        }
    }
    func testNoComparisonDescribesOnlyTheVisibleSelection() throws {
        var view = surface()
        let meals = try [meal("2026-03-05", 7)]
        let prior = AssistantNutrition.timeline(view, meals: meals, calendar: calendar)
        XCTAssertNil(AssistantNutrition.comparisonMessage(prior, surface: view))
        view.search = "lemon"
        let filtered = AssistantNutrition.timeline(view, meals: meals, calendar: calendar)
        XCTAssertEqual(AssistantNutrition.comparisonMessage(filtered, surface: view), "No matching meals in the previous period.")
        view.search = ""
        XCTAssertEqual(AssistantNutrition.comparisonMessage([], surface: view), "No meals logged in the previous period.")
        view.weekdaysOnly = true
        XCTAssertEqual(AssistantNutrition.comparisonMessage([], surface: view), "No matching meals in the previous period.")
        view.compare = false
        XCTAssertNil(AssistantNutrition.comparisonMessage([], surface: view))
    }
    func testPriorWeekdayDoesNotDependOnDayInCurrentInterval() throws {
        var view = surface()
        view.weekdaysOnly = true
        view.start = "2026-12-01"
        view.end = "2026-12-26"
        let meals = try [meal("2026-11-30", 7), meal("2026-12-24", 11), meal("2026-12-25", 12), meal("2026-12-26", 19)]
        let period = AssistantNutrition.timeline(view, meals: meals, calendar: calendar)
        let days = AssistantNutrition.days(view, meals: meals, calendar: calendar)
        XCTAssertEqual(days.count, 19)
        XCTAssertEqual(days.compactMap(\.value), [11, 12])
        XCTAssertEqual(period.compactMap(\.previous), [7])
        let last = try XCTUnwrap(period.last)
        XCTAssertFalse(last.isVisible)
        XCTAssertEqual(AssistantNutrition.key(last.previousDate, calendar: calendar), "2026-11-30")
        XCTAssertTrue(last.meals.isEmpty)
        XCTAssertNil(last.value)
        XCTAssertEqual(last.previous, 7)
    }
    func testWeekendOnlyViewStillFindsPriorMatchingWeekdays() throws {
        var view = surface()
        view.weekdaysOnly = true
        view.end = "2026-03-08"
        view.search = "snack"
        let meals = try [meal("2026-03-04", 9, name: "Snack"), meal("2026-03-05", 0, name: "Snack"),
                         meal("2026-03-06", 17), meal("2026-03-07", 12, name: "Snack")]
        let timeline = AssistantNutrition.timeline(view, meals: meals, calendar: calendar)
        XCTAssertTrue(AssistantNutrition.days(view, meals: meals, calendar: calendar).isEmpty)
        XCTAssertEqual(timeline.compactMap(\.previous), [0])
        XCTAssertTrue(timeline.flatMap(\.meals).isEmpty)
    }
    func testPreviousPeriodIncludesEachEligibleDayExactlyOnceAcrossDST() throws {
        let anchor = try AssistantNutrition.date("2026-03-02", calendar: calendar)
        let dates = try (-14...20).map { try XCTUnwrap(calendar.date(byAdding: .day, value: $0, to: anchor)) }
        let meals = try dates.map { try meal(AssistantNutrition.key($0, calendar: calendar), 1) }
        for start in 14...20 {
            for length in 1...14 {
                var view = surface()
                view.weekdaysOnly = true
                view.start = AssistantNutrition.key(dates[start], calendar: calendar)
                view.end = AssistantNutrition.key(dates[start + length - 1], calendar: calendar)
                let series = AssistantNutrition.timeline(view, meals: meals, calendar: calendar)
                let before = dates[(start - length)..<start].filter { !calendar.isDateInWeekend($0) }
                let current = dates[start..<(start + length)].filter { !calendar.isDateInWeekend($0) }
                XCTAssertEqual(series.filter { $0.previous != nil }.map(\.previousDate), before)
                XCTAssertEqual(series.filter(\.isVisible).map(\.date), current)
                XCTAssertEqual(series.compactMap(\.value).count, current.count)
                XCTAssertEqual(series.compactMap(\.previous).count, before.count)
            }
        }
    }
}
