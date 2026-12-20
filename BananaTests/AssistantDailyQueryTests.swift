import XCTest

final class AssistantDailyQueryTests: XCTestCase {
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

    func testTasksFilteringSortingCountsAndPagination() throws {
        let now = try date(2026, 12, 2, 10, 0)
        let records = [
            AssistantDailyQuery.Tasks.Record(
                id: "t1",
                title: "Submit lab forms",
                due: try date(2026, 12, 1, 17, 0),
                hasTime: true,
                completed: false,
                overdue: true,
                priority: 1,
                recurring: false
            ),
            AssistantDailyQuery.Tasks.Record(
                id: "t2",
                title: "Pick up prescription",
                due: try date(2026, 12, 2, 16, 0),
                hasTime: true,
                completed: false,
                overdue: false,
                priority: 5,
                recurring: false
            ),
            AssistantDailyQuery.Tasks.Record(
                id: "t3",
                title: "Renew registration",
                due: try date(2026, 12, 3, 9, 0),
                hasTime: false,
                completed: false,
                overdue: false,
                priority: 9,
                recurring: true
            ),
            AssistantDailyQuery.Tasks.Record(
                id: "t4",
                title: "Water plants",
                due: try date(2026, 12, 1, 8, 0),
                hasTime: false,
                completed: true,
                overdue: false,
                priority: 0,
                recurring: true
            ),
        ]

        let todayReq = try AssistantDailyQuery.Tasks.Request.parse(["period": "today"])
        let today = try decode(AssistantDailyQuery.Tasks.buildJSON(records: records, request: todayReq, now: now, calendar: calendar))
        XCTAssertEqual(today["openCount"] as? Int, 3)
        XCTAssertEqual(today["overdueCount"] as? Int, 1)
        XCTAssertEqual(today["completedCount"] as? Int, 1)
        let todayTasks = try XCTUnwrap(today["tasks"] as? [[String: Any]])
        XCTAssertEqual(todayTasks.map { $0["id"] as? String }, ["t1", "t2"])
        XCTAssertEqual(todayTasks.map { $0["title"] as? String }, ["Submit lab forms", "Pick up prescription"])
        XCTAssertEqual(todayTasks.first?["priority"] as? String, "high")

        let tomorrowReq = try AssistantDailyQuery.Tasks.Request.parse(["period": "tomorrow"])
        let tomorrow = try decode(AssistantDailyQuery.Tasks.buildJSON(records: records, request: tomorrowReq, now: now, calendar: calendar))
        let tomorrowTasks = try XCTUnwrap(tomorrow["tasks"] as? [[String: Any]])
        XCTAssertEqual(tomorrowTasks.map { $0["title"] as? String }, ["Renew registration"])

        let completedReq = try AssistantDailyQuery.Tasks.Request.parse(["status": "completed"])
        XCTAssertEqual(completedReq.period, .all)
        let completed = try decode(AssistantDailyQuery.Tasks.buildJSON(records: records, request: completedReq, now: now, calendar: calendar))
        let completedTasks = try XCTUnwrap(completed["tasks"] as? [[String: Any]])
        XCTAssertEqual(completedTasks.map { $0["title"] as? String }, ["Water plants"])

        XCTAssertThrowsError(try AssistantDailyQuery.Tasks.Request.parse(["status": "archived"]))
    }

    func testRoutinesFiltersDisabledWhilePreservingEnabledCount() throws {
        let records = [
            AssistantDailyQuery.Routines.Record(
                name: "Morning stretch",
                enabled: true,
                triggerKind: "Morning alarm",
                schedule: "07:00 daily",
                source: "Native",
                durationMinutes: 15,
                statusToday: "Ready"
            ),
            AssistantDailyQuery.Routines.Record(
                name: "Weekend reset",
                enabled: false,
                triggerKind: "Scheduled",
                schedule: "09:00 Sun",
                source: "Native",
                durationMinutes: 20,
                statusToday: nil
            ),
        ]
        let onlyEnabled = try decode(AssistantDailyQuery.Routines.buildJSON(records: records, includeDisabled: false))
        XCTAssertEqual(onlyEnabled["totalCount"] as? Int, 1)
        XCTAssertEqual(onlyEnabled["enabledCount"] as? Int, 1)
        let all = try decode(AssistantDailyQuery.Routines.buildJSON(records: records, includeDisabled: true))
        XCTAssertEqual(all["totalCount"] as? Int, 2)
        XCTAssertEqual(all["enabledCount"] as? Int, 1)
    }

    func testWeatherFormattingRainWindowAndWeekSummary() throws {
        let now = try date(2026, 12, 2, 8, 0)
        let day1 = try date(2026, 12, 2, 0, 0)
        let day2 = try date(2026, 12, 3, 0, 0)
        let days = [
            AssistantDailyQuery.Weather.DayRecord(
                date: day1,
                highF: 52,
                lowF: 38,
                sunrise: try date(2026, 12, 2, 7, 2),
                sunset: try date(2026, 12, 2, 16, 31),
                condition: "Afternoon rain",
                symbol: "cloud.rain.fill",
                timeZoneID: "America/New_York",
                hours: [
                    .init(date: try date(2026, 12, 2, 8, 0), hour: 8, tempF: 41, feelsF: 37, precipChance: 0.1, windMph: 6, humidity: 0.7, condition: "Cloudy", symbol: "cloud.fill"),
                    .init(date: try date(2026, 12, 2, 12, 0), hour: 12, tempF: 49, feelsF: 45, precipChance: 0.65, windMph: 14, humidity: 0.85, condition: "Rain", symbol: "cloud.rain.fill"),
                    .init(date: try date(2026, 12, 2, 16, 0), hour: 16, tempF: 46, feelsF: 41, precipChance: 0.45, windMph: 18, humidity: 0.8, condition: "Showers", symbol: "cloud.drizzle.fill"),
                ]
            ),
            AssistantDailyQuery.Weather.DayRecord(
                date: day2,
                highF: 48,
                lowF: 34,
                sunrise: nil,
                sunset: nil,
                condition: "Clear",
                symbol: "sun.max.fill",
                timeZoneID: "America/New_York",
                hours: []
            ),
        ]

        let todayReq = try AssistantDailyQuery.Weather.Request.parse(["period": "today"], now: now, calendar: calendar)
        let today = try decode(AssistantDailyQuery.Weather.buildJSON(days: days, placeName: "Harbor Point", request: todayReq, calendar: calendar))
        XCTAssertEqual(today["placeName"] as? String, "Harbor Point")
        let todayList = try XCTUnwrap(today["days"] as? [[String: Any]])
        XCTAssertEqual(todayList.count, 1)
        XCTAssertEqual(todayList.first?["peakPrecipPercent"] as? Int, 65)
        XCTAssertEqual(todayList.first?["maxWindMph"] as? Int, 18)
        XCTAssertNotNil(todayList.first?["rainWindow"])
        XCTAssertNotNil(todayList.first?["highlights"])

        let weekReq = try AssistantDailyQuery.Weather.Request.parse(["period": "week"], now: now, calendar: calendar)
        let week = try decode(AssistantDailyQuery.Weather.buildJSON(days: days, placeName: nil, request: weekReq, calendar: calendar))
        let weekList = try XCTUnwrap(week["days"] as? [[String: Any]])
        XCTAssertEqual(weekList.count, 2)
        XCTAssertNil(weekList.first?["highlights"])
    }

    func testPodcastsFilteringSortingAndQueryMatching() throws {
        let now = try date(2026, 12, 2, 12, 0)
        let earlier = try date(2026, 11, 29, 12, 0)
        let inProg = AssistantDailyQuery.Podcasts.EpisodeSummary(
            title: "Understanding Sleep Spindles",
            publishedAt: now,
            durationMinutes: 48,
            progressMinutes: 19,
            completed: false,
            hasTranscript: true
        )
        let shows = [
            AssistantDailyQuery.Podcasts.ShowRecord(
                title: "Systems Weekly",
                author: "A. Jordan",
                episodeCount: 12,
                latestEpisodeDate: now,
                speed: 1.5,
                inProgressEpisode: nil,
                latestEpisodes: [
                    .init(title: "Storage Internals", publishedAt: now, durationMinutes: 60, progressMinutes: nil, completed: false, hasTranscript: false),
                ]
            ),
            AssistantDailyQuery.Podcasts.ShowRecord(
                title: "Neurology Notes",
                author: "Dr. Chen",
                episodeCount: 8,
                latestEpisodeDate: earlier,
                speed: 1.25,
                inProgressEpisode: inProg,
                latestEpisodes: [inProg]
            ),
        ]

        let inProgress = try decode(AssistantDailyQuery.Podcasts.buildJSON(shows: shows, filter: "in_progress"))
        XCTAssertEqual(inProgress["totalMatched"] as? Int, 1)
        let matchedShows = try XCTUnwrap(inProgress["shows"] as? [[String: Any]])
        XCTAssertEqual(matchedShows.first?["title"] as? String, "Neurology Notes")

        let queryMatch = try decode(AssistantDailyQuery.Podcasts.buildJSON(shows: shows, query: "storage"))
        XCTAssertEqual(queryMatch["totalMatched"] as? Int, 1)
        let queryShows = try XCTUnwrap(queryMatch["shows"] as? [[String: Any]])
        XCTAssertEqual(queryShows.first?["title"] as? String, "Systems Weekly")
    }
}
