import XCTest

final class MacCommandRegistryTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    func testBareCalendarKeysNeverFireOutsidePlanAcrossAllSections() {
        let nonPlanSections = AppSection.allCases.filter { $0 != .plan && $0 != .mail }
        XCTAssertFalse(nonPlanSections.isEmpty)

        for section in nonPlanSections {
            for key in MacKeyRouter.barePlanKeys {
                var router = MacKeyRouter()
                let decision = router.route(
                    section: section,
                    key: key,
                    hasOpenInspector: true,
                    mailEnabled: true,
                    now: baseTime
                )
                XCTAssertEqual(decision, .passThrough, "Expected \(key) in \(section) to pass through")
                XCTAssertNil(router.pendingPrefix, "Expected \(key) in \(section) not to arm a prefix")
            }
        }
    }

    func testBareCalendarKeysPerformExpectedActionsInPlan() {
        let expected: [(String, MacCalendarAction)] = [
            ("t", .today),
            ("j", .nextPeriod),
            ("k", .previousPeriod),
            ("g", .pickDate),
            ("d", .dayView),
            ("w", .weekView),
            ("1", .span(1)),
            ("2", .span(2)),
            ("3", .span(3)),
            ("4", .span(4)),
            ("5", .span(5)),
            ("6", .span(6)),
            ("7", .span(7)),
            ("n", .nextEvent),
            ("b", .previousEvent),
            ("c", .newEvent),
            ("s", .shareAvailability),
        ]

        for (key, action) in expected {
            var router = MacKeyRouter()
            let decision = router.route(section: .plan, key: key, now: baseTime)
            XCTAssertEqual(decision, .calendar(action), "Expected \(key) in .plan to route to \(action)")
        }

        var routerWithoutInspector = MacKeyRouter()
        XCTAssertEqual(
            routerWithoutInspector.route(section: .plan, key: "e", hasOpenInspector: false, now: baseTime),
            .passThrough
        )

        var routerWithInspector = MacKeyRouter()
        XCTAssertEqual(
            routerWithInspector.route(section: .plan, key: "e", hasOpenInspector: true, now: baseTime),
            .armedPrefix(MacKeyPrefix(key: "e", at: baseTime))
        )
    }

    func testMailKeyDropPolicyRecordsStuckFocusAndAvoidsTypingNoise() {
        XCTAssertTrue(MacMailKeyDropPolicy.shouldRecord(
            section: .mail,
            key: "e",
            modifiers: [],
            inEditableText: false,
            timeSincePreviousKeyDown: 0.05
        ))
        XCTAssertFalse(MacMailKeyDropPolicy.shouldRecord(
            section: .mail,
            key: "e",
            modifiers: [],
            inEditableText: true,
            timeSincePreviousKeyDown: 0.12
        ))
        XCTAssertTrue(MacMailKeyDropPolicy.shouldRecord(
            section: .mail,
            key: "e",
            modifiers: [],
            inEditableText: true,
            timeSincePreviousKeyDown: 0.9
        ))
        XCTAssertFalse(MacMailKeyDropPolicy.shouldRecord(
            section: .mail,
            key: "j",
            modifiers: [],
            inEditableText: true,
            timeSincePreviousKeyDown: 2.0
        ))
        XCTAssertFalse(MacMailKeyDropPolicy.shouldRecord(
            section: .plan,
            key: "e",
            modifiers: [],
            inEditableText: false,
            timeSincePreviousKeyDown: 2.0
        ))
    }

    func testMailSectionDelegatesToMailKeyDispatchWhenEnabled() {
        for key in MacKeyRouter.barePlanKeys + ["?", "/"] {
            var enabledRouter = MacKeyRouter()
            XCTAssertEqual(
                enabledRouter.route(section: .mail, key: key, mailEnabled: true, now: baseTime),
                .delegateToMail,
                "Expected \(key) in .mail to delegate to MailKeyDispatch"
            )
        }

        for key in MacKeyRouter.barePlanKeys {
            var disabledRouter = MacKeyRouter()
            XCTAssertEqual(
                disabledRouter.route(section: .mail, key: key, mailEnabled: false, now: baseTime),
                .passThrough
            )
        }

        var disabledShortcutsRouter = MacKeyRouter()
        XCTAssertEqual(
            disabledShortcutsRouter.route(section: .mail, key: "?", mailEnabled: false, now: baseTime),
            .openShortcuts
        )
    }

    func testShortcutsAndUndoRemainGlobalOutsideTextFields() {
        for section in AppSection.allCases {
            var undoRouter = MacKeyRouter()
            XCTAssertEqual(
                undoRouter.route(
                    section: section,
                    key: "z",
                    modifiers: .command,
                    inTextField: false,
                    canUndoToast: true,
                    mailEnabled: true,
                    now: baseTime
                ),
                .undoToast,
                "Expected Cmd+Z to undo toast in \(section)"
            )

            XCTAssertEqual(
                undoRouter.route(
                    section: section,
                    key: "z",
                    modifiers: [.command, .shift],
                    inTextField: false,
                    canUndoToast: true,
                    mailEnabled: true,
                    now: baseTime
                ),
                .passThrough,
                "Expected Shift+Cmd+Z not to hijack redo in \(section)"
            )

            XCTAssertEqual(
                undoRouter.route(
                    section: section,
                    key: "z",
                    modifiers: .command,
                    inTextField: true,
                    canUndoToast: true,
                    mailEnabled: true,
                    now: baseTime
                ),
                .passThrough
            )

            if section != .mail {
                for key in ["?", "/"] {
                    var shortcutsRouter = MacKeyRouter()
                    XCTAssertEqual(
                        shortcutsRouter.route(section: section, key: key, mailEnabled: true, now: baseTime),
                        .openShortcuts,
                        "Expected \(key) to open shortcuts in \(section)"
                    )
                    XCTAssertEqual(
                        shortcutsRouter.route(section: section, key: key, inTextField: true, mailEnabled: true, now: baseTime),
                        .passThrough
                    )
                }
            }
        }
    }

    func testEscapeClosesOnlyOpenInspector() {
        var router = MacKeyRouter()
        XCTAssertEqual(
            router.route(section: .plan, key: nil, isEscape: true, hasOpenInspector: true, now: baseTime),
            .calendar(.closeInspector)
        )
        XCTAssertEqual(
            router.route(section: .plan, key: nil, isEscape: true, hasOpenInspector: false, now: baseTime),
            .passThrough
        )
        XCTAssertEqual(
            router.route(section: .notes, key: nil, isEscape: true, hasOpenInspector: false, now: baseTime),
            .passThrough
        )
    }

    func testRSVPPrefixRespectsTimeoutAndSectionChanges() {
        let replies: [(String, GoogleCalendarRSVP)] = [
            ("y", .accepted),
            ("n", .declined),
            ("m", .tentative),
        ]
        for (followUp, rsvp) in replies {
            var router = MacKeyRouter()
            _ = router.route(section: .plan, key: "e", hasOpenInspector: true, now: baseTime)
            let decision = router.route(
                section: .plan,
                key: followUp,
                hasOpenInspector: true,
                now: baseTime.addingTimeInterval(0.5)
            )
            XCTAssertEqual(decision, .calendar(.respond(rsvp)))
            XCTAssertNil(router.pendingPrefix)
        }

        var expiredRouter = MacKeyRouter()
        _ = expiredRouter.route(section: .plan, key: "e", hasOpenInspector: true, now: baseTime)
        XCTAssertEqual(
            expiredRouter.route(
                section: .plan,
                key: "n",
                hasOpenInspector: true,
                now: baseTime.addingTimeInterval(MacKeyRouter.prefixTimeout)
            ),
            .calendar(.nextEvent)
        )

        var sectionSwitchedRouter = MacKeyRouter()
        _ = sectionSwitchedRouter.route(section: .plan, key: "e", hasOpenInspector: true, now: baseTime)
        XCTAssertEqual(
            sectionSwitchedRouter.route(
                section: .notes,
                key: "y",
                hasOpenInspector: false,
                now: baseTime.addingTimeInterval(0.3)
            ),
            .passThrough
        )
        XCTAssertNil(sectionSwitchedRouter.pendingPrefix)
    }

    func testWindowModalAndModifiersSuppressBareKeys() {
        var router = MacKeyRouter()
        XCTAssertEqual(
            router.route(section: .plan, key: "t", isBlockedByWindowOrModal: true, now: baseTime),
            .passThrough
        )
        XCTAssertEqual(
            router.route(section: .plan, key: "t", modifiers: .command, now: baseTime),
            .passThrough
        )
        XCTAssertEqual(
            router.route(section: .plan, key: "t", modifiers: .option, now: baseTime),
            .passThrough
        )
        XCTAssertEqual(
            router.route(section: .plan, key: "t", modifiers: .control, now: baseTime),
            .passThrough
        )
    }

    func testCommandMenuExposesCoreActionsAndFeatureGates() {
        let aiContext = MacCommandContext(
            section: .plan,
            modules: .everything,
            showsAssistant: false,
            hasOpenInspector: false,
            canShareBookingLink: true,
            aiAvailable: true,
            mailAvailable: true,
            whatsAppEligible: false
        )
        let aiEntries = MacCommandRegistry.commandMenuEntries(for: aiContext)
        let byID = Dictionary(uniqueKeysWithValues: aiEntries.map { ($0.id, $0) })

        XCTAssertEqual(byID["open-settings"]?.title, "Open Settings")
        XCTAssertEqual(byID["open-settings"]?.commandMenuShortcut, "⌘,")
        XCTAssertEqual(byID["open-settings"]?.action, .openSettings)

        XCTAssertEqual(byID["search"]?.title, "Search or Ask")
        XCTAssertEqual(byID["search"]?.commandMenuShortcut, "⌘F")
        XCTAssertEqual(byID["search"]?.action, .focusSearch)

        XCTAssertEqual(byID["toggle-chat"]?.title, "Show Chat")
        XCTAssertEqual(byID["toggle-chat"]?.commandMenuShortcut, "⌘J")
        XCTAssertEqual(byID["toggle-chat"]?.action, .toggleChat)

        XCTAssertEqual(byID["toggle-sidebar"]?.title, "Toggle Sidebar")
        XCTAssertEqual(byID["toggle-sidebar"]?.action, .toggleSidebar)

        XCTAssertNotNil(byID["booking-link"])
        XCTAssertNil(byID["accept"])

        var chatOpenContext = aiContext
        chatOpenContext.showsAssistant = true
        chatOpenContext.hasOpenInspector = true
        chatOpenContext.canShareBookingLink = false
        let chatOpenByID = Dictionary(
            uniqueKeysWithValues: MacCommandRegistry.commandMenuEntries(for: chatOpenContext).map { ($0.id, $0) }
        )
        XCTAssertEqual(chatOpenByID["toggle-chat"]?.title, "Hide Chat")
        XCTAssertNotNil(chatOpenByID["accept"])
        XCTAssertNotNil(chatOpenByID["decline"])
        XCTAssertNotNil(chatOpenByID["maybe"])
        XCTAssertNil(chatOpenByID["booking-link"])

        var noAIContext = aiContext
        noAIContext.aiAvailable = false
        let noAIByID = Dictionary(
            uniqueKeysWithValues: MacCommandRegistry.commandMenuEntries(for: noAIContext).map { ($0.id, $0) }
        )
        XCTAssertEqual(noAIByID["search"]?.title, "Search")
        XCTAssertNil(noAIByID["toggle-chat"])
    }

    func testNewItemTitleAdaptsToMailAndWhatsAppEligibility() {
        for section in AppSection.allCases where section != .mail {
            XCTAssertEqual(MacCommandRegistry.newItemTitle(section: section, whatsAppEligible: false), "New Event")
            XCTAssertEqual(MacCommandRegistry.newItemTitle(section: section, whatsAppEligible: true), "New Event")
        }
        XCTAssertEqual(MacCommandRegistry.newItemTitle(section: .mail, whatsAppEligible: false), "New Message")
        XCTAssertEqual(MacCommandRegistry.newItemTitle(section: .mail, whatsAppEligible: true), "New Email")
    }

    func testSectionShortcutsFollowAppSectionMacShortcutsAndModuleChoice() {
        let choices: [ModuleChoice] = [
            .everything,
            .planOnly,
            .only([AppModule.notes.rawValue]),
            .only([AppModule.workouts.rawValue, AppModule.food.rawValue]),
        ]

        for choice in choices {
            let context = MacCommandContext(section: .plan, modules: choice)
            let expectedSections = Array(AppSection.macShortcuts.filter { $0.isShown(with: choice) }.prefix(9))
            let commands = MacCommandRegistry.sectionCommands(for: context)

            XCTAssertEqual(commands.count, expectedSections.count)
            for (index, section) in expectedSections.enumerated() {
                let command = commands[index]
                XCTAssertEqual(command.id, "section-\(section.rawValue)")
                XCTAssertEqual(command.title, "Open \(section.title)")
                XCTAssertEqual(command.menuBarTitle, section.title)
                XCTAssertEqual(command.commandMenuShortcut, "⌘\(index + 1)")
                XCTAssertEqual(command.shortcutsDisplay, "⌘\(index + 1)")
                XCTAssertEqual(command.action, .openSection(section))
            }
        }
    }

    func testShortcutsSheetHasParityWithMenuBarAndKeyMonitor() {
        for aiAvailable in [false, true] {
            for mailAvailable in [false, true] {
                let context = MacCommandContext(
                    section: .mail,
                    modules: .everything,
                    showsAssistant: false,
                    hasOpenInspector: false,
                    canShareBookingLink: true,
                    aiAvailable: aiAvailable,
                    mailAvailable: mailAvailable,
                    whatsAppEligible: true
                )
                let allCommands = MacCommandRegistry.commands(for: context)
                XCTAssertEqual(Set(allCommands.map(\.id)).count, allCommands.count)

                let groups = MacCommandRegistry.shortcutsGroups(for: context)
                let sheetEntries = groups.flatMap(\.entries)
                let sheetByID = Dictionary(uniqueKeysWithValues: sheetEntries.map { ($0.id, $0) })

                for menuEntry in MacCommandRegistry.menuBarEntries(for: context) where menuEntry.menuShortcut != nil {
                    XCTAssertNotNil(sheetByID[menuEntry.id], "Missing \(menuEntry.id) in shortcuts sheet")
                    XCTAssertEqual(sheetByID[menuEntry.id]?.title, menuEntry.title)
                }

                XCTAssertEqual(sheetByID["new-item"]?.title, "New Email")
                XCTAssertEqual(sheetByID["new-item"]?.shortcutsDisplay, "⌘N")
                XCTAssertEqual(sheetByID["search"]?.shortcutsDisplay, "⌘F")
                XCTAssertEqual(sheetByID["shortcuts"]?.shortcutsDisplay, "? / ⌘/")
                XCTAssertEqual(sheetByID["briefing"]?.shortcutsDisplay, "⇧⌘M")
                XCTAssertEqual(sheetByID["report-problem"]?.shortcutsDisplay, "⇧⌘R")
                XCTAssertEqual(sheetByID["undo"]?.shortcutsDisplay, "⌘Z")
                XCTAssertEqual(sheetByID["open-settings"]?.shortcutsDisplay, "⌘,")
                XCTAssertEqual(sheetByID["menu-view-day"]?.shortcutsDisplay, "⌥⌘1")
                XCTAssertEqual(sheetByID["menu-view-3-days"]?.shortcutsDisplay, "⌥⌘3")
                XCTAssertEqual(sheetByID["menu-view-5-days"]?.shortcutsDisplay, "⌥⌘5")
                XCTAssertEqual(sheetByID["menu-view-week"]?.shortcutsDisplay, "⌥⌘7")
                XCTAssertEqual(sheetByID["menu-go-previous"]?.shortcutsDisplay, "⌥⌘←")
                XCTAssertEqual(sheetByID["menu-go-next"]?.shortcutsDisplay, "⌥⌘→")
                XCTAssertEqual(sheetByID["menu-go-today"]?.shortcutsDisplay, "⌘T")
                XCTAssertEqual(sheetByID["close-inspector"]?.shortcutsDisplay, "Esc")
                XCTAssertEqual(sheetByID["toggle-chat"] != nil, aiAvailable)
                XCTAssertEqual(sheetByID["mail-back"] != nil, mailAvailable)
                if mailAvailable {
                    XCTAssertEqual(sheetByID["mail-back"]?.shortcutsDisplay, "⌘[")
                }
            }
        }
    }

    func testKeyComboDistinguishesSlashSeparatorFromSlashKeyCap() {
        let tokens = KeyCombo.tokens("? / ⌘/")
        XCTAssertEqual(
            tokens,
            [
                KeyCombo.Token(text: "?", isSeparator: false),
                KeyCombo.Token(text: "/", isSeparator: true),
                KeyCombo.Token(text: "⌘", isSeparator: false),
                KeyCombo.Token(text: "/", isSeparator: false),
            ]
        )
    }
}
