import XCTest

final class AssistantHealthQueryTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func decode(_ json: String) throws -> [String: Any] {
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testWorkoutsPeriodResolutionAndValidation() throws {
        // Wednesday 2026-12-02 10:00 EST.
        let now = try date(2026, 12, 2, 10, 0)

        let thisWeek = try AssistantHealthQuery.Workouts.Request.parse([:], now: now, calendar: calendar)
        XCTAssertEqual(thisWeek.window.startKey, "2026-11-29")
        XCTAssertEqual(thisWeek.window.endKey, "2026-12-02")

        let lastWeek = try AssistantHealthQuery.Workouts.Request.parse(["period": "last_week"], now: now, calendar: calendar)
        XCTAssertEqual(lastWeek.window.startKey, "2026-11-22")
        XCTAssertEqual(lastWeek.window.endKey, "2026-11-28")

        let lastNight = try AssistantHealthQuery.resolvePastWindow(["period": "last_night"], defaultPeriod: "today", now: now, calendar: calendar)
        XCTAssertEqual(lastNight.startKey, "2026-12-01")
        XCTAssertEqual(lastNight.endKey, "2026-12-02")

        XCTAssertThrowsError(try AssistantHealthQuery.Workouts.Request.parse(["limit": 25], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantHealthQuery.Workouts.Request.parse(["period": "next_month"], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantHealthQuery.Workouts.Request.parse(["startDate": "2026-12-02", "endDate": "2026-11-30"], now: now, calendar: calendar))
    }

    func testWorkoutsFilteringAggregationAndPagination() throws {
        let now = try date(2026, 12, 2, 18, 0)
        let records = [
            AssistantHealthQuery.Workouts.Record(
                id: "w1",
                activity: "Running",
                start: try date(2026, 12, 2, 7, 15),
                durationMinutes: 40,
                distanceMeters: 8000,
                energyKcal: 510,
                avgHeartRate: 152,
                maxHeartRate: 174,
                source: "Banana Watch"
            ),
            AssistantHealthQuery.Workouts.Record(
                id: "w2",
                activity: "Strength Training",
                start: try date(2026, 12, 1, 17, 30),
                durationMinutes: 50,
                distanceMeters: nil,
                energyKcal: 340,
                avgHeartRate: 121,
                maxHeartRate: 148,
                source: "Apple Watch"
            ),
            AssistantHealthQuery.Workouts.Record(
                id: "w3",
                activity: "Running",
                start: try date(2026, 11, 30, 7, 0),
                durationMinutes: 30,
                distanceMeters: 5000,
                energyKcal: 320,
                avgHeartRate: nil,
                maxHeartRate: nil,
                source: nil
            ),
        ]

        let page1Req = try AssistantHealthQuery.Workouts.Request.parse(["period": "last_7_days", "limit": 2], now: now, calendar: calendar)
        let page1 = try decode(AssistantHealthQuery.Workouts.buildJSON(records: records, request: page1Req, calendar: calendar))
        XCTAssertEqual(page1["totalCount"] as? Int, 3)
        XCTAssertEqual(page1["returnedCount"] as? Int, 2)
        XCTAssertEqual(page1["hasMore"] as? Bool, true)
        XCTAssertEqual(page1["nextCursor"] as? String, "2")

        let totals = try XCTUnwrap(page1["totals"] as? [String: Any])
        XCTAssertEqual(totals["totalWorkouts"] as? Int, 3)
        XCTAssertEqual(totals["totalDurationMinutes"] as? Int, 120)
        XCTAssertEqual(totals["totalDistanceKm"] as? Double, 13.0)
        XCTAssertEqual(totals["totalEnergyKcal"] as? Int, 1170)

        let byActivity = try XCTUnwrap(page1["byActivity"] as? [[String: Any]])
        XCTAssertEqual(byActivity.first?["activity"] as? String, "Running")
        XCTAssertEqual(byActivity.first?["count"] as? Int, 2)

        let runsReq = try AssistantHealthQuery.Workouts.Request.parse(["period": "last_7_days", "activity": "run"], now: now, calendar: calendar)
        let runs = try decode(AssistantHealthQuery.Workouts.buildJSON(records: records, request: runsReq, calendar: calendar))
        XCTAssertEqual(runs["totalCount"] as? Int, 2)
        XCTAssertEqual(runs["hasMore"] as? Bool, false)
    }

    func testSleepAndHealthFocusFilteringAndEmptyCoverageNote() throws {
        let now = try date(2026, 12, 2, 9, 0)
        let nightDate = try date(2026, 12, 1, 0, 0)
        let bedtime = try date(2026, 12, 1, 23, 15)
        let wake = try date(2026, 12, 2, 6, 45)

        let snapshot = AssistantHealthQuery.SleepAndHealth.SnapshotInput(
            nights: [
                .init(nightDate: nightDate, bedtime: bedtime, wake: wake, asleepMinutes: 420, timesUp: 1, wakeReasons: ["water"]),
            ],
            sleepHours: [
                .init(date: try date(2026, 12, 1, 7, 0), value: 7.5),
                .init(date: try date(2026, 12, 2, 7, 0), value: 7.0),
            ],
            restingHR: [
                .init(date: try date(2026, 12, 1, 7, 0), value: 52),
                .init(date: try date(2026, 12, 2, 7, 0), value: 50),
            ],
            hrv: [
                .init(date: try date(2026, 12, 2, 7, 0), value: 68),
            ],
            steps: [
                .init(date: try date(2026, 12, 2, 9, 0), value: 8420),
            ]
        )

        let recoveryReq = try AssistantHealthQuery.SleepAndHealth.Request.parse(["period": "last_7_days", "focus": "recovery"], now: now, calendar: calendar)
        let recovery = try decode(AssistantHealthQuery.SleepAndHealth.buildJSON(snapshot: snapshot, request: recoveryReq, calendar: calendar))
        XCTAssertNil(recovery["nights"])
        let recMetrics = try XCTUnwrap(recovery["metrics"] as? [String: Any])
        XCTAssertNil(recMetrics["sleepHours"])
        XCTAssertNil(recMetrics["steps"])
        let rhr = try XCTUnwrap(recMetrics["restingHRBpm"] as? [String: Any])
        XCTAssertEqual(rhr["latest"] as? Double, 50)
        XCTAssertEqual(rhr["average"] as? Double, 51)
        XCTAssertEqual(rhr["samplesCount"] as? Int, 2)

        let sleepReq = try AssistantHealthQuery.SleepAndHealth.Request.parse(["period": "last_night", "focus": "sleep"], now: now, calendar: calendar)
        let sleep = try decode(AssistantHealthQuery.SleepAndHealth.buildJSON(snapshot: snapshot, request: sleepReq, calendar: calendar))
        let nights = try XCTUnwrap(sleep["nights"] as? [[String: Any]])
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?["asleepHours"] as? Double, 7.0)
        XCTAssertEqual(nights.first?["asleepMinutes"] as? Int, 420)
        XCTAssertEqual(nights.first?["asleepDuration"] as? String, "7h 0m")
        XCTAssertEqual(nights.first?["timesUp"] as? Int, 1)

        let fractionalSnapshot = AssistantHealthQuery.SleepAndHealth.SnapshotInput(
            nights: [
                .init(nightDate: nightDate, bedtime: bedtime, wake: wake, asleepMinutes: 432, timesUp: 1, wakeReasons: []),
            ]
        )
        let fractionalSleep = try decode(AssistantHealthQuery.SleepAndHealth.buildJSON(snapshot: fractionalSnapshot, request: sleepReq, calendar: calendar))
        let fractionalNights = try XCTUnwrap(fractionalSleep["nights"] as? [[String: Any]])
        XCTAssertEqual(fractionalNights.first?["asleepHours"] as? Double, 7.2)
        XCTAssertEqual(fractionalNights.first?["asleepMinutes"] as? Int, 432)
        XCTAssertEqual(fractionalNights.first?["asleepDuration"] as? String, "7h 12m")

        let emptyReq = try AssistantHealthQuery.SleepAndHealth.Request.parse(["period": "last_7_days"], now: now, calendar: calendar)
        let empty = try decode(AssistantHealthQuery.SleepAndHealth.buildJSON(snapshot: .init(), request: emptyReq, calendar: calendar))
        let window = try XCTUnwrap(empty["window"] as? [String: Any])
        XCTAssertTrue((window["coverageNote"] as? String)?.contains("Health") == true)
    }
}
