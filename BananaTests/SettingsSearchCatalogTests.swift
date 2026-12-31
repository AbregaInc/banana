import XCTest

final class SettingsSearchCatalogTests: XCTestCase {
    private var allPages: Set<SettingsPage> {
        Set(SettingsPage.allCases)
    }

    private func fullMacContext() -> SettingsSearchCatalog.Context {
        SettingsSearchCatalog.Context(
            build: SettingsSearchCatalog.BuildFlags(
                isMac: true,
                isDirectMac: true,
                hasAI: true,
                hasTripLearning: true,
                hasVoice: true,
                hasDesktopLink: true,
                hasMail: true,
                hasWhatsApp: true
            ),
            shownPages: allPages,
            whatsAppAvailable: true,
            canShareUsage: true,
            isBananaAccountSignedIn: true,
            canSyncHealth: true,
            canSyncDevice: true,
            speakerLabellingAvailable: true
        )
    }

    private func iosContext(shownPages: Set<SettingsPage>? = nil) -> SettingsSearchCatalog.Context {
        SettingsSearchCatalog.Context(
            build: SettingsSearchCatalog.BuildFlags(
                isMac: false,
                isDirectMac: false,
                hasAI: true,
                hasTripLearning: true,
                hasVoice: true,
                hasDesktopLink: true,
                hasMail: true,
                hasWhatsApp: false
            ),
            shownPages: shownPages ?? allPages,
            whatsAppAvailable: false,
            canShareUsage: true,
            isBananaAccountSignedIn: true,
            canSyncHealth: true,
            canSyncDevice: false,
            speakerLabellingAvailable: true
        )
    }

    func testOneNavigationOrderAndOneOwnerPerDestination() {
        let pages = SettingsGroup.allCases.flatMap(\.pages)
        XCTAssertEqual(pages.count, allPages.count)
        XCTAssertEqual(Set(pages), allPages)
        let visible: Set<SettingsPage> = [.permissions, .accounts, .about, .travel, .mail]
        XCTAssertEqual(SettingsGroup.allCases.flatMap { $0.pages(in: visible) }, [.accounts, .mail, .travel, .permissions, .about])
        XCTAssertTrue(SettingsGroup.devices.pages(in: visible).isEmpty)
    }

    func testActivityRowsShareOneUnlabelledListInNavigationOrder() {
        XCTAssertEqual(SettingsGroup.allCases.compactMap(\.heading), ["Devices", "General"])
        XCTAssertNil(SettingsGroup.activities.heading)
        let expectedOrder: [SettingsPage] = [.calendar, .mail, .travel, .booking, .wake, .workouts, .food, .podcasts]
        let optional: [SettingsPage] = [.mail, .workouts, .food, .podcasts]
        XCTAssertEqual(SettingsGroup.activities.pages, expectedOrder)
        for mask in 0..<(1 << optional.count) {
            let enabled = optional.indices.filter { mask & (1 << $0) != 0 }.map { optional[$0] }
            let shown = Set([.calendar, .booking, .travel, .wake] + enabled + [.accounts, .about])
            let expectedTopLevel: [SettingsPage] = [.calendar] + enabled
            XCTAssertEqual(SettingsGroup.activities.topLevelPages(in: shown), expectedTopLevel)
        }
    }

    func testMacAIDestinationAndDesktopLinkAreSeparateSearchablePages() {
        XCTAssertEqual(SettingsPage.ai.title(isMac: true), "AI")
        XCTAssertEqual(SettingsPage.desktopLink.title(isMac: true), "Desktop Link")
        XCTAssertEqual(SettingsPage.desktopLink.title(isMac: false), "Desktop Link")
        let mac = fullMacContext()
        for query in ["AI", "Claude", "Codex", "Antigravity", "reasoning", "Local model"] {
            let first = SettingsSearchCatalog.destinations(for: query, in: mac).first
            XCTAssertEqual(first?.page, .ai, query)
        }
        for query in ["Desktop Link", "Tailscale", "QR"] {
            let first = SettingsSearchCatalog.destinations(for: query, in: mac).first
            XCTAssertEqual(first?.page, .desktopLink, query)
        }
        let ios = iosContext()
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "Claude", in: ios).isEmpty)
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "Desktop Link", in: ios).first?.page, .desktopLink)
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "booking", in: mac).first?.page, .booking)
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "wake", in: mac).first?.page, .wake)
    }

    func testOfflinePreparationSearchRespectsVoiceAvailability() {
        for query in ["optimize", "optimise", "speech to text"] {
            var context = fullMacContext()
            XCTAssertEqual(SettingsSearchCatalog.destinations(for: query, in: context).first?.page, .dictation)
            context.build.hasVoice = false
            XCTAssertFalse(SettingsSearchCatalog.destinations(for: query, in: context).contains { $0.page == .dictation })
        }
    }

    func testTravelSearchTargetsLocationsWithoutEnablingOtherFeatures() {
        var context = iosContext()
        context.moduleNames = ["Workouts and sleep"]
        for (query, anchor) in [("Work", "travel.work"), ("office", "travel.work"), ("work address", "travel.work"),
                                ("Home", "travel.home"), ("Maps", "travel.directions"), ("mode", "travel.mode")] {
            let first = SettingsSearchCatalog.destinations(for: query, in: context).first
            XCTAssertEqual(first?.page, .travel, query)
            XCTAssertEqual(first?.anchor, anchor, query)
        }
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "default starting point", in: context).isEmpty)
        context.hasBothLocations = true
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "default starting point", in: context).first?.anchor, "travel.start")
    }

    func testSearchGroupsWithoutHidingSeparateDestinationsOrFloodingThePageMatch() throws {
        let context = fullMacContext()
        let walk = SettingsSearchCatalog.destinations(for: " Walk ", in: context)
        let result = try XCTUnwrap(walk.first)
        XCTAssertEqual(walk.map(\.page), [.travel])
        XCTAssertEqual(result.matches, ["Walk short trips", "Usually by"])
        XCTAssertEqual(result.anchor, "travel.walk")
        XCTAssertEqual(result.preview, "Walk short trips · Usually by")
        let calendar = SettingsSearchCatalog.destinations(for: "calendar", in: context)
        XCTAssertEqual(calendar.first?.page, .calendar)
        XCTAssertEqual(calendar.first?.matches, [])
        XCTAssertNil(calendar.first?.anchor)
        XCTAssertTrue(calendar.contains { $0.page == .accounts })
        XCTAssertEqual(Set(calendar.map(\.page)).count, calendar.count)
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "  \n", in: context).isEmpty)
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "accounts colours", in: context).first?.anchor, "calendar.colors")
    }

    func testUnavailableFeaturesAndConditionalRowsNeverAdvertiseDeadLinks() {
        var context = fullMacContext()
        context.build.hasVoice = false
        context.build.hasMail = false
        context.build.hasDesktopLink = false
        for title in ["Dictation", "Mail", "Desktop Link"] {
            let pages = SettingsSearchCatalog.destinations(for: title, in: context).map(\.page)
            XCTAssertTrue(Set(pages).isDisjoint(with: [.dictation, .mail, .desktopLink]))
        }
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "WhatsApp", in: context).first?.page, .accounts)
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "workout cleanup", in: context).isEmpty)
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "sleep & recovery", in: context).isEmpty)
        context.enabledWake = true
        context.recoveryAvailable = true
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "sleep & recovery", in: context).first?.anchor, "wake.recovery")
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "commute nudges", in: context).first?.anchor, "wake.commute")
        context.enabledWake = false
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "commute nudges", in: context).first?.anchor, "wake.enabled")
        var phone = iosContext()
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "workout cleanup", in: phone).isEmpty)
        phone.isPhone = true
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "workout cleanup", in: phone).first?.page, .workouts)
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "spoken shortcuts", in: phone).first?.anchor, "voice.shortcuts")
    }

    func testSearchExplainsWhyAModuleOrPermissionMatchesTheQuery() {
        var context = iosContext()
        context.moduleNames = ["Workouts and sleep", "Notes"]
        context.permissionNames = ["Reminders", "Apple Music"]
        let matches = SettingsSearchCatalog.destinations(for: "work", in: context)
        XCTAssertEqual(matches.first?.anchor, "travel.work")
        XCTAssertEqual(matches.first { $0.page == .modules }?.preview, "Workouts and sleep")
        XCTAssertEqual(SettingsSearchCatalog.destinations(for: "Apple Music", in: context).first?.anchor, "permission.Apple Music")
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "Health", in: context).allSatisfy { $0.page != .permissions })
    }

    func testWatchTransferNamesMatchWhichDeviceActuallySendsTheFiles() {
        var context = iosContext()
        for device in [context, fullMacContext()] {
            let match = SettingsSearchCatalog.destinations(for: "send downloads", in: device).first
            XCTAssertEqual(match?.matches.first, "Request transfer from iPhone")
            XCTAssertEqual(match?.anchor, "watch.transfer")
        }
        context.isPhone = true
        let match = SettingsSearchCatalog.destinations(for: "send downloads", in: context).first
        XCTAssertEqual(match?.matches.first, "Send downloads to Apple Watch")
        XCTAssertEqual(match?.page, .watch)
        context.shownPages.remove(.watch)
        XCTAssertTrue(SettingsSearchCatalog.destinations(for: "send downloads", in: context).isEmpty)
    }

    func testTokenizedMultiWordMatchingAcrossFields() {
        let context = fullMacContext()

        let googleHits = SettingsSearchCatalog.results(for: "google reconnect", in: context)
        XCTAssertTrue(googleHits.contains { $0.title == "Google" && $0.page == .accounts })

        let privacyHits = SettingsSearchCatalog.results(for: "privacy policy", in: context)
        XCTAssertTrue(privacyHits.contains { $0.title == "Privacy Policy" && $0.page == .about })

        let travelZoneHits = SettingsSearchCatalog.results(for: "travel time zone", in: context)
        XCTAssertTrue(travelZoneHits.contains { $0.title == "Second time zone while traveling" && $0.page == .calendar })

        let crossPageHits = SettingsSearchCatalog.results(for: "about terms", in: context)
        XCTAssertTrue(crossPageHits.contains { $0.title == "Terms" && $0.page == .about })

        let accountsColorsHits = SettingsSearchCatalog.results(for: "accounts colors", in: context)
        XCTAssertTrue(accountsColorsHits.contains { $0.title == "Calendar colors" && $0.page == .calendar })
    }

    func testCaseDiacriticAndWhitespaceHandling() {
        let context = fullMacContext()

        XCTAssertTrue(SettingsSearchCatalog.results(for: "", in: context).isEmpty)
        XCTAssertTrue(SettingsSearchCatalog.results(for: "   \t\n ", in: context).isEmpty)

        let upperHits = SettingsSearchCatalog.results(for: "  GOOGLE   RECONNECT  ", in: context)
        XCTAssertTrue(upperHits.contains { $0.title == "Google" })

        let diacriticHits = SettingsSearchCatalog.results(for: "Pr\u{00ED}vacy P\u{00F3}licy", in: context)
        XCTAssertTrue(diacriticHits.contains { $0.title == "Privacy Policy" })

        let partialMiss = SettingsSearchCatalog.results(for: "google nonexistenttoken", in: context)
        XCTAssertTrue(partialMiss.isEmpty)
    }

    func testAllPreviouslyUnindexedControlsAreSearchableWhenActive() {
        let context = fullMacContext()
        let expected: [(query: String, title: String, page: SettingsPage)] = [
            ("share usage", "Share usage", .about),
            ("privacy policy", "Privacy Policy", .about),
            ("terms", "Terms", .about),
            ("sync health", "Sync Health", .accounts),
            ("sync this device", "Sync this device", .accounts),
            ("sign out", "Sign out", .accounts),
            ("all-day events", "All-day events", .calendar),
            ("calendar colors", "Calendar colors", .calendar),
            ("menu bar", "Next meeting in the menu bar", .calendar),
            ("travel time zone", "Second time zone while traveling", .calendar),
            ("who's speaking", "Label who\u{2019}s speaking", .podcasts),
            ("ask about new meal photos", "Ask about new meal photos", .food),
            ("updates", "Updates", .about),
        ]

        for item in expected {
            let hits = SettingsSearchCatalog.results(for: item.query, in: context)
            XCTAssertTrue(
                hits.contains { $0.title == item.title && $0.page == item.page },
                "Expected query '\(item.query)' to match '\(item.title)' on \(item.page.rawValue)"
            )
        }
    }

    func testControlsStayHiddenWhenPlatformFlagsOrModulesAreInactive() {
        let ios = iosContext()
        XCTAssertFalse(SettingsSearchCatalog.results(for: "menu bar", in: ios).contains { $0.title == "Next meeting in the menu bar" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "travel time zone", in: ios).contains { $0.title == "Second time zone while traveling" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "morning briefing", in: ios).contains { $0.title == "Show morning briefing on Mac" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "updates", in: ios).contains { $0.title == "Updates" })

        var appStoreMac = fullMacContext()
        appStoreMac.build.isDirectMac = false
        XCTAssertFalse(SettingsSearchCatalog.results(for: "updates", in: appStoreMac).contains { $0.title == "Updates" })

        var restricted = fullMacContext()
        restricted.canShareUsage = false
        restricted.isBananaAccountSignedIn = false
        restricted.canSyncHealth = false
        restricted.canSyncDevice = false
        restricted.speakerLabellingAvailable = false
        restricted.whatsAppAvailable = false
        restricted.shownPages.remove(.food)
        restricted.shownPages.remove(.podcasts)

        XCTAssertFalse(SettingsSearchCatalog.results(for: "share usage", in: restricted).contains { $0.title == "Share usage" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "sign out", in: restricted).contains { $0.title == "Sign out" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "sync health", in: restricted).contains { $0.title == "Sync Health" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "sync this device", in: restricted).contains { $0.title == "Sync this device" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "speaking", in: restricted).contains { $0.title == "Label who\u{2019}s speaking" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "meal photos", in: restricted).contains { $0.title == "Ask about new meal photos" })
        XCTAssertFalse(SettingsSearchCatalog.results(for: "whatsapp", in: restricted).contains { $0.title == "WhatsApp" })
    }

    func testLabelAlignmentAndLegacyKeywordSupport() {
        let context = fullMacContext()

        let transcriptHits = SettingsSearchCatalog.results(for: "transcript engine", in: context)
        XCTAssertTrue(transcriptHits.contains { $0.title == "Local fallback" && $0.page == .podcasts })
        XCTAssertFalse(transcriptHits.contains { $0.title == "Transcript engine" })

        let playbackLogHits = SettingsSearchCatalog.results(for: "playback log", in: context)
        XCTAssertTrue(playbackLogHits.contains { $0.title == "Diagnostics" && $0.page == .about })
        XCTAssertFalse(playbackLogHits.contains { $0.title == "Playback log" })

        let britishColorHits = SettingsSearchCatalog.results(for: "calendar colours", in: context)
        XCTAssertTrue(britishColorHits.contains { $0.title == "Calendar colors" && $0.page == .calendar })
        XCTAssertFalse(britishColorHits.contains { $0.title == "Calendar colours" })
    }

    func testLegacyAdoptionConfirmationSummaryIsConcise() {
        let mixed = LegacyAdoptionReport(
            examined: 6,
            adopted: 3,
            alreadyAdopted: 1,
            goneFromAppleCalendar: 1,
            notOnGoogle: 1,
            notFoundInGoogle: 0,
            failedChecks: 0
        )
        XCTAssertEqual(mixed.skippedCount, 2)
        XCTAssertEqual(mixed.confirmationSummary, "3 ready to take over, 2 left alone. Nothing else changes.")
        XCTAssertFalse(mixed.confirmationSummary.contains("already gone"))
        XCTAssertFalse(mixed.confirmationSummary.contains("safety check"))

        let allReady = LegacyAdoptionReport(examined: 2, adopted: 2, alreadyAdopted: 0)
        XCTAssertEqual(allReady.skippedCount, 0)
        XCTAssertEqual(allReady.confirmationSummary, "2 ready to take over. Nothing else changes.")
    }
}
