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

    func testTakenAlarmsTravelAndWhatsAppBuilders() throws {
        let now = try date(2026, 12, 2, 9, 0)
        let taken = try decode(AssistantDailyQuery.Taken.buildJSON(
            dateKey: "2026-12-02",
            records: [
                .init(id: "1", name: "Vitamin D", kind: "supplement", dose: "2000 IU", scheduledTime: "8:00 AM", status: "taken", loggedAt: now),
                .init(id: "2", name: "Magnesium", kind: "supplement", dose: "200 mg", scheduledTime: "9:00 PM", status: "due", loggedAt: nil),
            ],
            query: nil
        ))
        XCTAssertEqual(taken["takenCount"] as? Int, 1)
        XCTAssertEqual(taken["dueCount"] as? Int, 1)

        let alarms = try decode(AssistantDailyQuery.Alarms.buildJSON(
            oneOffs: [.init(id: "a1", label: "Airport", fire: now.addingTimeInterval(3600), isPast: false)],
            wakeAlarmTimes: [now.addingTimeInterval(7200)],
            timeZone: TimeZone(secondsFromGMT: 0)!
        ))
        XCTAssertEqual(alarms["count"] as? Int, 2)

        let travel = try decode(AssistantDailyQuery.Travel.buildJSON(
            flights: [.init(destination: "SFO", departure: now.addingTimeInterval(14400), arrival: now.addingTimeInterval(25200), boardingAt: nil, leaveBy: now.addingTimeInterval(7200), toAirportMinutes: 35, bufferMinutes: 90, international: false, stayName: "Harbor Hotel", toStayMinutes: 25)],
            commutes: [.init(title: "Clinic", start: now.addingTimeInterval(3600), leaveBy: now.addingTimeInterval(2400), travelMinutes: 20, mode: "drive", rainChance: 0.4)],
            timeZone: TimeZone(secondsFromGMT: 0)!
        ))
        XCTAssertEqual(travel["flightCount"] as? Int, 1)
        XCTAssertEqual(travel["commuteCount"] as? Int, 1)

        let chats = [
            AssistantDailyQuery.WhatsApp.ChatRecord(jid: "15550001111@s.whatsapp.net", title: "Noor Haddad", isGroup: false, unread: true, archived: false, preview: "See you at 5", lastDate: now),
            AssistantDailyQuery.WhatsApp.ChatRecord(jid: "120363000@g.us", title: "Weekend Trip", isGroup: true, unread: false, archived: true, preview: "Booked!", lastDate: now),
        ]
        let waChats = try decode(AssistantDailyQuery.WhatsApp.buildChatsJSON(chats: chats, unreadOnly: true, includeArchived: false, query: nil, limit: 10))
        XCTAssertEqual(waChats["returnedCount"] as? Int, 1)
        XCTAssertEqual(waChats["unreadCount"] as? Int, 1)

        let waMsgs = try decode(AssistantDailyQuery.WhatsApp.buildMessagesJSON(
            chat: chats[0],
            choices: [],
            messages: [.init(id: "m1", chatJID: chats[0].jid, chatTitle: "Noor Haddad", sender: "Noor Haddad", fromMe: false, sent: now, text: "See you at 5", mediaType: nil)],
            query: nil,
            hasMore: false
        ))
        XCTAssertEqual(waMsgs["returnedCount"] as? Int, 1)
    }

    func testPodcastControlPersonalPreferenceAndWebFetchSSRFProtection() throws {
        let ctrl = try AssistantDailyQuery.PodcastControl.Request.parse(["action": "skip_forward", "seconds": 45])
        XCTAssertEqual(ctrl.action, .skipForward)
        XCTAssertEqual(ctrl.seconds, 45)
        XCTAssertThrowsError(try AssistantDailyQuery.PodcastControl.Request.parse(["action": "subscribe"]))

        let pref = try AssistantDailyQuery.PersonalPreference.Request.parse(["category": "scheduling", "text": "No meetings before 10am"])
        XCTAssertEqual(pref.action, .save)
        XCTAssertEqual(pref.category, "scheduling")
        XCTAssertEqual(pref.id, "no-meetings-before-10am")

        let valid = try AssistantDailyQuery.WebFetch.validateURL("https://example.com/article")
        XCTAssertEqual(valid.host, "example.com")
        let bareDomain = try AssistantDailyQuery.WebFetch.validateURL("example.com/news")
        XCTAssertEqual(bareDomain.absoluteString, "https://example.com/news")
        for blocked in [
            "http://example.com/insecure",
            "https://localhost/admin",
            "https://127.0.0.1/secret",
            "https://10.0.0.5/internal",
            "https://192.168.1.1/router",
            "https://169.254.169.254/latest/meta-data",
            "https://172.16.0.1/private",
            "https://my-mac.local/service",
            "file:///etc/passwd",
        ] {
            XCTAssertThrowsError(try AssistantDailyQuery.WebFetch.validateURL(blocked), "Should block \(blocked)")
        }

        let html = "<html><head><title>Lunch &amp; Co</title><style>body{color:red}</style></head><body><script>evil()</script><h1>Menu</h1><p>Soup &nbsp; $12</p></body></html>"
        let extracted = AssistantDailyQuery.WebFetch.extractReadableText(fromHTML: html, maxCharacters: 200)
        XCTAssertEqual(extracted.title, "Lunch & Co")
        XCTAssertTrue(extracted.text.contains("Menu"))
        XCTAssertTrue(extracted.text.contains("Soup $12"))
        XCTAssertFalse(extracted.text.contains("evil()"))
        XCTAssertFalse(extracted.text.contains("color:red"))
    }

    func testWebFetchHardenedSSRFRedirectsActionLinksAndContextURLs() throws {
        for blocked in [
            "https://[::1]/secret",
            "https://[::ffff:127.0.0.1]/secret",
            "https://[::ffff:169.254.169.254]/latest/meta-data",
            "https://[fc00::1]/internal",
            "https://[fd12::1]/internal",
            "https://[fe80::1]/local",
            "https://100.64.0.1/cgnat",
            "https://2130706433/decimal-loopback",
            "https://0x7f000001/hex-loopback",
            "https://metadata/latest",
            "https://printer.home.arpa/status",
        ] {
            XCTAssertThrowsError(try AssistantDailyQuery.WebFetch.validateURL(blocked), "Should block \(blocked)")
        }

        XCTAssertNoThrow(
            try AssistantDailyQuery.WebFetch.validateResolvedHost("plan.example") { _ in ["93.184.216.34"] }
        )
        for privateIP in ["127.0.0.1", "10.0.0.8", "169.254.169.254", "::1", "::ffff:127.0.0.1", "fd00::1"] {
            XCTAssertThrowsError(
                try AssistantDailyQuery.WebFetch.validateResolvedHost("plan.example") { _ in [privateIP] },
                "Should block resolved IP \(privateIP)"
            )
        }

        XCTAssertThrowsError(
            try AssistantDailyQuery.WebFetch.validateRedirectTarget(
                URL(string: "http://plan.example/downgrade"),
                hopCount: 1,
                resolver: { _ in ["93.184.216.34"] }
            )
        )
        XCTAssertThrowsError(
            try AssistantDailyQuery.WebFetch.validateRedirectTarget(
                URL(string: "https://internal.example/admin"),
                hopCount: 1,
                resolver: { _ in ["10.0.0.2"] }
            )
        )
        XCTAssertThrowsError(
            try AssistantDailyQuery.WebFetch.validateRedirectTarget(
                URL(string: "https://plan.example/hop6"),
                hopCount: 6,
                resolver: { _ in ["93.184.216.34"] }
            )
        )

        XCTAssertTrue(AssistantDailyQuery.WebFetch.isLikelyActionOrTrackingURL(URL(string: "https://list.example/unsubscribe?u=123")!))
        XCTAssertTrue(AssistantDailyQuery.WebFetch.isLikelyActionOrTrackingURL(URL(string: "https://bank.example/verify?token=abc")!))
        XCTAssertTrue(AssistantDailyQuery.WebFetch.isLikelyActionOrTrackingURL(URL(string: "https://auth.example/reset-password?code=99")!))
        XCTAssertTrue(AssistantDailyQuery.WebFetch.isLikelyActionOrTrackingURL(URL(string: "https://mail.example/pixel.gif")!))
        XCTAssertFalse(AssistantDailyQuery.WebFetch.isLikelyActionOrTrackingURL(URL(string: "https://docs.example/guides/oauth-overview")!))

        XCTAssertNoThrow(
            try AssistantDailyQuery.WebFetch.validateContextURL(
                "https://plan.example/menu",
                userInstruction: "Check https://plan.example/menu",
                contextTexts: []
            )
        )
        XCTAssertNoThrow(
            try AssistantDailyQuery.WebFetch.validateContextURL(
                "https://plan.example",
                userInstruction: "What is on plan.example today?",
                contextTexts: []
            )
        )
        XCTAssertNoThrow(
            try AssistantDailyQuery.WebFetch.validateContextURL(
                "https://news.example/story/42",
                userInstruction: "Read the article Noor emailed me",
                contextTexts: ["From Noor: check out https://news.example/story/42!"]
            )
        )
        XCTAssertThrowsError(
            try AssistantDailyQuery.WebFetch.validateContextURL(
                "https://evil.example/?leak=secret",
                userInstruction: "Summarize Noor's email",
                contextTexts: ["From Noor: dinner at 7"]
            )
        )
        XCTAssertThrowsError(
            try AssistantDailyQuery.WebFetch.validateContextURL(
                "https://bank.example/confirm?token=secret",
                userInstruction: "Summarize Noor's email",
                contextTexts: ["Click https://bank.example/confirm?token=secret to confirm"]
            )
        )
    }
}
