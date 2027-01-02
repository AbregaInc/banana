import XCTest

final class ShellRulesTests: XCTestCase {
    func testAPaneTheSystemRestoresWithNothingInItOpensAndThenCloses() {
        var presence = InspectorPresence()
        XCTAssertFalse(presence.isPresented(panel: nil))
        presence.systemSets(true, panel: nil)
        XCTAssertTrue(presence.isPresented(panel: nil), "the request is taken, so closing it is a change the system sees")
        XCTAssertFalse(presence.shouldClose, "not before the column is on screen")
        presence.measured(width: 0.5)
        XCTAssertFalse(presence.shouldClose)
        presence.measured(width: 280)
        XCTAssertTrue(presence.shouldClose)
        presence.closeRestored()
        XCTAssertFalse(presence.isPresented(panel: nil))
        for panel in [WorkspacePanel.details, .chat, .availability] {
            presence.systemSets(true, panel: panel)
            XCTAssertFalse(presence.shouldClose, "a pane with something in it stays open")
            XCTAssertTrue(presence.isPresented(panel: panel))
            presence.systemSets(false, panel: panel)
            XCTAssertFalse(presence.isPresented(panel: nil))
        }
    }

    func testAgendaYieldsToEveryWorkspacePanelAndReturnsOnlyWhenRequested() {
        var agenda = PlanDayAgenda()
        for width in [799.0, 800, 1024, 1440] {
            for day in [true, false] {
                for occupied in [true, false] {
                    for large in [true, false] {
                        agenda.hasRoom = PlanDayAgenda.fits(width: width, day: day, occupied: occupied, accessibilityText: large)
                        agenda.requested = false
                        XCTAssertFalse(agenda.visible)
                        agenda.requested = true
                        XCTAssertEqual(agenda.visible, day && width >= 800 && !occupied && !large)
                    }
                }
            }
        }
    }

    func testWeekDetailsProtectTheReadingWidthWithoutWritingTheSidebarPreference() {
        for rail in [ShellLayout.railColumn, ShellLayout.macRailColumn] {
            for inspector in [ShellLayout.inspectorBounds.lowerBound, ShellLayout.inspectorColumn,
                              ShellLayout.macDetailsColumn + 1, ShellLayout.inspectorBounds.upperBound] {
                for gutter in [40.0, 58, 102, 118] {
                    func fit(_ width: Double, pinned: Bool = false, navigation: Bool = true,
                             days: Int = 7, accessibility: Bool = false) -> PlanPanelLayout {
                        PlanPanelLayout.choose(width: width, days: days, rail: navigation ? rail : 0,
                                               inspector: inspector, gutter: gutter, pinned: pinned,
                                               accessibilityText: accessibility)
                    }
                    let threshold = rail + inspector + gutter + 7 * 144
                    XCTAssertEqual(fit(threshold), .inline)
                    XCTAssertEqual(fit(threshold - 1), .tucked)
                    XCTAssertEqual(fit(threshold - 1, pinned: true), .sheet)
                    XCTAssertEqual(fit(threshold - 1, pinned: true, navigation: false), .inline)
                    XCTAssertEqual(fit(inspector + 699), .sheet)
                    XCTAssertEqual(fit(inspector + 700), .tucked)
                    XCTAssertEqual(fit(inspector + 700, navigation: false), .inline)
                    XCTAssertEqual(fit(threshold, accessibility: true), .sheet)
                    XCTAssertEqual(fit(inspector + rail + 425, days: 1), .inline)
                    XCTAssertEqual(fit(inspector + rail + 424, days: 1), .sheet)
                    XCTAssertEqual(fit(1250, days: 3), .inline)
                }
            }
        }
    }

    func testVisibleDaysAndSelectionFollowTheGridAcrossRotationAndWeekends() {
        for (width, days) in [(519.0, 3), (520, 5), (699, 5), (700, 7)] {
            XCTAssertEqual(PlanPaging.visibleDays(in: width, dayMode: false), days)
            XCTAssertEqual(PlanPaging.visibleDays(in: width, dayMode: true), 1)
            for selected in 0...6 {
                for prior in [nil, 0, 1, 2, 4, 6] {
                    let first = PlanPaging.visibleStart(first: prior, selected: selected, days: days, revealingSelection: true)
                    XCTAssertTrue((first..<(first + days)).contains(selected))
                    XCTAssertGreaterThanOrEqual(first, 0)
                    XCTAssertLessThanOrEqual(first + days, 7)
                    let scrolled = PlanPaging.visibleStart(first: prior, selected: selected, days: days, revealingSelection: false)
                    XCTAssertEqual(scrolled, min(7 - days, prior ?? selected))
                }
            }
        }
        XCTAssertEqual(PlanTopRow.stepLabels(days: 7).next, "Next week")
    }

    func testVisibleRangeAdvancesByCalendarDaysAcrossDSTAndTheNewYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let locale = Locale(identifier: "en_US")
        for (month, day) in [(3, 7), (10, 31), (12, 27)] {
            let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            for days in [3, 5, 7] {
                let first = 7 - days
                let visible = try XCTUnwrap(calendar.date(byAdding: .day, value: first, to: start))
                XCTAssertEqual(PlanPaging.dates(week: start, first: 6, days: days, calendar: calendar, locale: locale),
                               PlanPaging.dates(start: visible, days: days, calendar: calendar, locale: locale))
            }
        }
    }

    func testMacSidebarStartsHiddenOnlyWhenPlanHasNoOtherDestinations() {
        for pages: [ShellPage] in [[.plan], [.plan, .mail], [.plan, .workouts], [.plan, .food]] {
            for calendars in [false, true] {
                XCTAssertEqual(ShellRailVisibility.macShown(preference: nil, pages: pages, hasCalendars: calendars),
                               pages != [.plan] || calendars)
                for choice in [true, false] {
                    XCTAssertEqual(ShellRailVisibility.macShown(preference: choice, pages: pages, hasCalendars: calendars), choice)
                }
            }
        }
    }

    func testShortcutsOnlyIncludeEnabledDestinationsInEveryModuleCombination() {
        for mask in 0..<64 {
            let pages = ShellPage.listed(.init(mail: mask & 1 != 0, workouts: mask & 2 != 0,
                                               food: mask & 4 != 0, notes: mask & 8 != 0,
                                               library: mask & 16 != 0, review: mask & 32 != 0))
            let direct = ShellPage.shortcuts(pages)
            XCTAssertEqual(direct.last, .plan)
            XCTAssertEqual(direct.count, min(2, pages.filter { !$0.opensOver }.count))
            XCTAssertEqual(Set(direct).count, direct.count)
            XCTAssertTrue(direct.allSatisfy { pages.contains($0) && !$0.opensOver })
            if pages.contains(.mail) { XCTAssertEqual(direct, [.mail, .plan]) }
        }
        XCTAssertEqual(ShellPage.shortcuts([.plan, .notes, .library, .settings]), [.notes, .plan])
    }

    func testBackAndCloseSitInTheSideBarAndOnlyTheMainActionOnTheTopRow() {
        for role in SideBarControls.Role.allCases {
            XCTAssertEqual(SideBarControls.place(of: role), role == .main ? .topRow : .sideBar, "\(role)")
        }
        XCTAssertEqual(SideBarControls.place(of: .back), .sideBar)
        XCTAssertEqual(SideBarControls.place(of: .dismiss), .sideBar)
        XCTAssertEqual(SideBarControls.place(of: .main), .topRow)
    }

    func testSettingsIsInMainNavigationEvenWithOnlyPlanEnabled() {
        let pages = ShellPage.listed(.init())
        XCTAssertEqual(pages, [.plan, .settings])
        XCTAssertTrue(ShellPage.sideBarSwitcherShown(bottomBar: true, verticalBar: true, pages: pages))
        XCTAssertTrue(ShellPage.settings.opensOver)
    }

    func testShortcutsRequireMultiplePagesAndVerticalNavigationKeepsSettings() {
        for mask in 0..<64 {
            let pages = ShellPage.listed(.init(mail: mask & 1 != 0, workouts: mask & 2 != 0,
                                               food: mask & 4 != 0, notes: mask & 8 != 0,
                                               library: mask & 16 != 0, review: mask & 32 != 0))
            let switchable = pages.filter { !$0.opensOver }
            XCTAssertEqual(ShellPage.switches(pages), switchable.count > 1)
            XCTAssertEqual(ShellPage.shortcutsShown(pages), switchable.count > 1 ? ShellPage.shortcuts(pages) : [])
            for bottomBar in [false, true] {
                for verticalBar in [false, true] {
                    XCTAssertEqual(ShellPage.sideBarSwitcherShown(bottomBar: bottomBar, verticalBar: verticalBar, pages: pages),
                                   bottomBar && verticalBar && pages.contains(.settings))
                }
            }
        }
        XCTAssertFalse(ShellPage.switches([.plan, .review, .settings]))
        XCTAssertEqual(ShellPage.shortcutsShown([.plan, .settings]), [])
        XCTAssertEqual(ShellPage.shortcutsShown([.plan, .notes, .settings]), [.notes, .plan])
        XCTAssertFalse(ShellPage.sideBarSwitcherShown(bottomBar: true, verticalBar: true, pages: []))
    }

    func testRecentSearchesTrimDeduplicateAndBoundExplicitSelections() {
        let previous = ["Lunch", "Tomorrow", "Run"]
        XCTAssertEqual(ShellSearchRules.record("  lunch \n", in: previous), ["lunch", "Tomorrow", "Run"])
        XCTAssertEqual(ShellSearchRules.record("New", in: previous), ["New", "Lunch", "Tomorrow"])
        XCTAssertEqual(ShellSearchRules.record(" ", in: previous), previous)
        XCTAssertEqual(ShellSearchRules.record(String(repeating: "x", count: 129), in: previous), previous)
    }

    func testEventSelectionKeepsChatUntilDetailsAreRequested() {
        XCTAssertEqual(WorkspacePanel.afterSelectingEvent(current: .chat), .chat)
        XCTAssertEqual(WorkspacePanel.afterSelectingEvent(current: .chat, explicitlyInspecting: true), .details)
        XCTAssertEqual(WorkspacePanel.afterSelectingEvent(current: nil), .details)
        XCTAssertEqual(WorkspacePanel.afterSelectingEvent(current: .availability), .details)
    }

    func testOnlyChatFollowsWorkspaceNavigation() {
        XCTAssertEqual(WorkspacePanel.afterLeavingPlan(current: .chat), .chat)
        XCTAssertNil(WorkspacePanel.afterLeavingPlan(current: .details))
        XCTAssertNil(WorkspacePanel.afterLeavingPlan(current: .availability))
        XCTAssertNil(WorkspacePanel.afterLeavingPlan(current: nil))
    }

    func testCalendarCreationUsesAnExplicitCommandAndKeepsThePhrase() {
        guard case .event(let phrase) = ShellSearchRules.creation(" Add Dentist Friday at 4 pm ") else {
            return XCTFail("Expected a native event draft")
        }
        XCTAssertEqual(phrase, "Dentist Friday at 4 pm")
        XCTAssertEqual(ShellSearchRules.creation("Create a calendar event dentist tomorrow")?.title, "Draft event")
        XCTAssertEqual(ShellSearchRules.creation("Add a reminder to call")?.title, "Draft reminder")
        XCTAssertNil(ShellSearchRules.creation("Dentist Friday"))
        XCTAssertNil(ShellSearchRules.creation("Add Sam to the appointment Friday"))
        XCTAssertNil(ShellSearchRules.creation("Schedule the appointment tomorrow?"))
    }

    func testOnlyTheModulesThatAreOnAreListedWithSettingsLast() {
        XCTAssertEqual(ShellPage.listed(.init()), [.plan, .settings])
        var on = ShellPage.Modules(mail: true, workouts: true, food: false, notes: true, library: true, review: true)
        XCTAssertEqual(ShellPage.listed(on), [.plan, .mail, .workouts, .notes, .library, .review, .settings])
        on.workouts = false
        XCTAssertEqual(ShellPage.listed(on), [.plan, .mail, .notes, .library, .review, .settings],
                       "Workouts disappears when switched off")
        on.food = true
        XCTAssertEqual(ShellPage.listed(on), [.plan, .mail, .food, .notes, .library, .review, .settings],
                       "Food sits directly in the switcher")
        on.workouts = true
        XCTAssertEqual(ShellPage.listed(on), [.plan, .mail, .workouts, .food, .notes, .library, .review, .settings],
                       "Workouts and Food both sit directly in the switcher")
    }

    func testTheRailLightsTheSectionsOwnPageOrNone() {
        XCTAssertEqual(ShellPage.showing(.plan), .plan)
        XCTAssertEqual(ShellPage.showing(.workouts), .workouts)
        XCTAssertEqual(ShellPage.showing(.nutrition), .food)
        XCTAssertEqual(ShellPage.showing(.sleep), .review)
        XCTAssertEqual(ShellPage.showing(.settings), .settings)
        XCTAssertNil(ShellPage.showing(.routines))
        XCTAssertNil(ShellPage.showing(.assistant))
    }

    func testReturnRoutesClearRequestsToAskAndKeepsShortQueriesInSearch() {
        XCTAssertTrue(ShellSearchRules.isDirectAsk("When is my next run?"))
        XCTAssertTrue(ShellSearchRules.isDirectAsk("Move my run to Friday"))
        XCTAssertFalse(ShellSearchRules.isDirectAsk("Friday lunch"))
        XCTAssertFalse(ShellSearchRules.isDirectAsk("studio"))
        XCTAssertFalse(ShellSearchRules.isDirectAsk("  "))
    }

    func testReviewAndSettingsOpenOverThePage() {
        XCTAssertEqual(ShellPage.allCases.filter(\.opensOver), [.review, .settings])
    }

    func testTheFieldShowsAddWhenFocusedAndEmptyAndResultsOnceThereAreWords() {
        XCTAssertEqual(ShellFieldMode.of(text: "", focused: false), .idle)
        XCTAssertEqual(ShellFieldMode.of(text: "  ", focused: true), .add)
        XCTAssertEqual(ShellFieldMode.of(text: "lunch", focused: true), .results)
        XCTAssertEqual(ShellFieldMode.of(text: "lunch", focused: false), .results,
                       "putting the keyboard away keeps what was found on screen")
        XCTAssertFalse(ShellFieldMode.idle.hidesSideButtons)
        XCTAssertTrue(ShellFieldMode.add.hidesSideButtons)
        XCTAssertTrue(ShellFieldMode.results.hidesSideButtons)
    }

    func testNotesAndWorkoutsSearchThemselvesFromTheShellField() {
        XCTAssertEqual(ShellPageSearch.of(.notes), ShellPageSearch(scope: "notes", prompt: "Search notes"))
        XCTAssertEqual(ShellPageSearch.of(.workouts), ShellPageSearch(scope: "workouts", prompt: "Search workouts"))
        for section in AppSection.allCases where section != .notes && section != .workouts {
            XCTAssertNil(ShellPageSearch.of(section), "\(section) keeps the search across pages")
        }
        XCTAssertEqual(ShellFieldMode.of(text: "standup", focused: true, searchesPage: true), .page)
        XCTAssertEqual(ShellFieldMode.of(text: "standup", focused: false, searchesPage: true), .filtered)
        XCTAssertEqual(ShellFieldMode.of(text: "", focused: true, searchesPage: true), .add, "focus still offers Add")
        XCTAssertEqual(ShellFieldMode.of(text: "Add dentist Friday at 4 pm", focused: true, searchesPage: true), .results,
                       "a command still drafts what it asks for")
        XCTAssertEqual(ShellFieldMode.of(text: "standup", focused: true, searchesPage: false), .results)
        for mode in [ShellFieldMode.page, .filtered] {
            XCTAssertFalse(mode.showsResults, "the page itself shows what was found")
            XCTAssertTrue(mode.asks, "the words can still go to Banana")
        }
        XCTAssertTrue(ShellFieldMode.page.hidesSideButtons)
        XCTAssertFalse(ShellFieldMode.filtered.hidesSideButtons, "a kept filter leaves the pages one tap away")
        XCTAssertTrue(ShellFieldMode.add.showsResults)
        XCTAssertTrue(ShellFieldMode.results.showsResults)
        XCTAssertFalse(ShellFieldMode.add.asks)
    }

    func testAMailSearchHoldsItsWordsInTheFieldAndClearingThemLeavesIt() {
        let notes = ShellPageSearch.of(.notes)
        XCTAssertEqual(ShellPageSearch.shown(section: notes, mailSearchShowing: true), .mail)
        XCTAssertEqual(ShellPageSearch.shown(section: nil, mailSearchShowing: true), .mail)
        XCTAssertEqual(ShellPageSearch.shown(section: notes, mailSearchShowing: false), notes)
        XCTAssertNil(ShellPageSearch.shown(section: nil, mailSearchShowing: false))
        XCTAssertEqual(ShellFieldMode.of(text: "budget", focused: false, searchesPage: true), .filtered,
                       "the field shows the words with its clear button while the results show")
        XCTAssertNotEqual(ShellFieldMode.of(text: "budget", focused: false, searchesPage: true), .idle)
        XCTAssertTrue(ShellPageSearch.leavesMailSearch(page: .mail, text: ""))
        XCTAssertTrue(ShellPageSearch.leavesMailSearch(page: .mail, text: "  "))
        XCTAssertFalse(ShellPageSearch.leavesMailSearch(page: .mail, text: "b"))
        XCTAssertFalse(ShellPageSearch.leavesMailSearch(page: notes, text: ""))
        XCTAssertFalse(ShellPageSearch.leavesMailSearch(page: nil, text: ""))
        XCTAssertEqual(ShellPageSearch.searchesMailAgain(page: .mail, text: " budget plans ", showing: "budget"), "budget plans")
        XCTAssertNil(ShellPageSearch.searchesMailAgain(page: .mail, text: "budget", showing: "budget"))
        XCTAssertNil(ShellPageSearch.searchesMailAgain(page: .mail, text: "", showing: "budget"))
        XCTAssertNil(ShellPageSearch.searchesMailAgain(page: notes, text: "budget plans", showing: nil))
    }

    @MainActor func testTheFieldWordsForAMailSearchAreNeverEmpty() {
        let typed = LiveFilterParser.parse("budget from Noor", scope: "mail").searchExpression
        XCTAssertEqual(MailPlacesModel.searchWords(typed, typed: "budget from Noor"), "budget from Noor")
        XCTAssertEqual(MailPlacesModel.searchWords("budget", typed: nil), "budget")
        let textOnly = LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: "budget")]).searchExpression
        XCTAssertEqual(MailPlacesModel.searchWords(textOnly, typed: nil), "budget")
        let unread = LiveFilter(scope: "mail", terms: [.init(field: "unread", op: "is", value: "true")]).searchExpression
        XCTAssertEqual(MailPlacesModel.searchWords(unread, typed: nil), MailPlacesModel.searchTitle(unread))
        XCTAssertEqual(MailPlacesModel.searchWords(" ", typed: "  "), "Search results")
        for expression in [typed, "budget", textOnly, unread, "", "banana-filter:broken"] {
            XCTAssertFalse(MailPlacesModel.searchWords(expression, typed: nil).trimmingCharacters(in: .whitespaces).isEmpty, expression)
        }
    }

    func testEachPageKeepsItsOwnSearchWords() {
        var words = ShellPageWords()
        let notes = ShellPageSearch.of(.notes), workouts = ShellPageSearch.of(.workouts)
        XCTAssertEqual(words.text(on: notes), "")
        words.set("standup", for: "notes")
        words.set("runs this week", for: "workouts")
        XCTAssertEqual(words.text(on: notes), "standup")
        XCTAssertEqual(words.text(on: workouts), "runs this week")
        XCTAssertEqual(words.text(on: nil), "", "other pages start empty")
        words.set("", for: "notes")
        XCTAssertEqual(words["notes"], "")
        XCTAssertEqual(words, { var kept = ShellPageWords(); kept.set("runs this week", for: "workouts"); return kept }())
    }

    func testAnOpenAddPickerSurvivesKeyboardFocusLossUntilDismissed() {
        XCTAssertEqual(ShellFieldMode.of(text: "", focused: true, presented: true), .add)
        XCTAssertEqual(ShellFieldMode.of(text: "", focused: false, presented: true), .add,
                       "A scroll dismisses the keyboard, not the task being browsed")
        XCTAssertEqual(ShellFieldMode.of(text: "", focused: false, presented: false), .idle)
        XCTAssertEqual(ShellFieldMode.of(text: "meal", focused: false, presented: true), .results)
    }

    func testSearchesWaitForTwoCharacters() {
        XCTAssertNil(ShellSearchRules.query(""))
        XCTAssertNil(ShellSearchRules.query(" l "))
        XCTAssertEqual(ShellSearchRules.query("  lu "), "lu")
    }

    func testAPlanTitleMatchesWhenEveryWordStartsOneOfItsWords() {
        XCTAssertTrue(ShellSearchRules.titleMatches("Lunch with Sam", query: "lunch sam"))
        XCTAssertTrue(ShellSearchRules.titleMatches("Lunch with Sam", query: "LUN"))
        XCTAssertTrue(ShellSearchRules.titleMatches("Café review", query: "cafe"))
        XCTAssertFalse(ShellSearchRules.titleMatches("Lunch with Sam", query: "unch"))
        XCTAssertFalse(ShellSearchRules.titleMatches("Lunch with Sam", query: "lunch tom"))
        XCTAssertFalse(ShellSearchRules.titleMatches("Lunch", query: ""))
    }

    func testThePlayerSitsAboveTheBarFoldsIntoTheFieldAndGivesWayToTyping() {
        for expanded in [false, true] {
            XCTAssertEqual(ShellPlayerPlacement.of(loaded: false, expanded: expanded, fieldInUse: false), .none)
            XCTAssertEqual(ShellPlayerPlacement.of(loaded: true, expanded: expanded, fieldInUse: true), .none)
        }
        XCTAssertEqual(ShellPlayerPlacement.of(loaded: true, expanded: true, fieldInUse: false), .capsule)
        XCTAssertEqual(ShellPlayerPlacement.of(loaded: true, expanded: false, fieldInUse: false), .chip)
    }

    func testThePlayerStartsFoldedAndKeepsThePersonsChoice() {
        XCTAssertFalse(ShellPlayerPlacement.expanded(stored: nil), "folded into the field until someone opens it")
        XCTAssertTrue(ShellPlayerPlacement.expanded(stored: true))
        XCTAssertFalse(ShellPlayerPlacement.expanded(stored: false))
        XCTAssertEqual(ShellPlayerPlacement.of(loaded: true, expanded: ShellPlayerPlacement.expanded(stored: nil),
                                               fieldInUse: false), .chip)
    }

    func testResultGroupsKeepTheFieldsOrderAndSkipEmptyOnes() {
        struct Hit: Identifiable { let id: String }
        var groups = ShellSearchGroups<Hit>()
        XCTAssertTrue(groups.isEmpty)
        groups.notes = [Hit(id: "n")]
        groups.plan = [Hit(id: "p")]
        XCTAssertEqual(groups.nonEmpty, [.plan, .notes])
        XCTAssertEqual(groups.items(.plan).map(\.id), ["p"])
    }

    func testResultsListThePagesOwnKindFirst() {
        struct Hit: Identifiable { let id: String }
        var groups = ShellSearchGroups<Hit>()
        groups.plan = [Hit(id: "p")]
        groups.mail = [Hit(id: "m")]
        groups.notes = [Hit(id: "n")]
        XCTAssertEqual(groups.ordered(from: .mail), [.mail, .plan, .notes], "searching from Mail: mail first")
        XCTAssertEqual(groups.ordered(from: .notes), [.notes, .plan, .mail])
        XCTAssertEqual(groups.ordered(from: .plan), [.plan, .mail, .notes])
        XCTAssertEqual(groups.ordered(from: .workouts), [.plan, .mail, .notes], "a page the field finds nothing for keeps the field's order")
        groups.mail = []
        XCTAssertEqual(groups.ordered(from: .mail), [.plan, .notes], "an empty group is not listed first")
    }

    func testARefreshThatFindsTheSameMoreRowChangesNothing() {
        struct Hit: Identifiable { let id: String }
        var groups = ShellSearchGroups<Hit>()
        XCTAssertNil(groups.settingMore(.mail, false), "no more row, none asked for")
        groups = groups.settingMore(.mail, true) ?? groups
        XCTAssertEqual(groups.more, [.mail])
        XCTAssertNil(groups.settingMore(.mail, true), "the same more row again")
        XCTAssertEqual(groups.settingMore(.notes, true)?.more, [.mail, .notes])
        XCTAssertEqual(groups.settingMore(.mail, false)?.more, [])
    }

    func testTheRailIsForALandscapeIPadsRoomAndEverythingNarrowerHasTheBar() {
        XCTAssertEqual(ShellLayout.of(width: 402), .bottomBar, "a phone")
        XCTAssertEqual(ShellLayout.of(width: 956), .bottomBar, "a phone on its side")
        XCTAssertEqual(ShellLayout.of(width: 744), .bottomBar, "an iPad mini upright")
        XCTAssertEqual(ShellLayout.of(width: 1_032), .bottomBar, "a 13-inch iPad upright")
        XCTAssertEqual(ShellLayout.of(width: 1_133), .rail, "an iPad mini on its side")
        XCTAssertEqual(ShellLayout.of(width: 1_376), .rail, "a 13-inch iPad on its side")
    }

    func testPlanStepButtonsNameTheStep() {
        XCTAssertEqual(PlanTopRow.stepLabels(days: 1).previous, "Previous day")
        XCTAssertEqual(PlanTopRow.stepLabels(days: 7).next, "Next week")
        XCTAssertEqual(PlanTopRow.stepLabels(days: 3).next, "Next 3 days")
    }

    func testPlanPagesFromOnePlacePerShell() {
        for shell in [PlanPaging.Shell.wide, .bottomBar] {
            XCTAssertFalse(PlanPaging.drawsDateLine(shell), "no date line under \(shell)'s bar")
        }
        XCTAssertTrue(PlanPaging.drawsDateLine(.classic))
        XCTAssertEqual(PlanPaging.shell(bottomBar: false, wide: true), .wide)
        XCTAssertEqual(PlanPaging.shell(bottomBar: true, wide: false), .bottomBar)
        XCTAssertEqual(PlanPaging.shell(bottomBar: false, wide: false), .classic)
    }

    func testThePeriodPickerNamesTheDatesOnScreen() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d))!
        }
        func dates(_ start: Date, _ days: Int) -> String {
            PlanPaging.dates(start: start, days: days, calendar: calendar, locale: locale)
        }
        XCTAssertEqual(dates(date(2026, 11, 4), 1), "Wed, Nov 4")
        XCTAssertEqual(dates(date(2026, 11, 2), 7), "Nov 2\u{2013}8")
        XCTAssertEqual(dates(date(2026, 11, 8), 3), "Nov 8\u{2013}10")
        XCTAssertEqual(dates(date(2026, 10, 30), 7), "Oct 30\u{2013}Nov 5")
        XCTAssertEqual(dates(date(2026, 12, 29), 7), "Dec 29, 2026\u{2013}Jan 4, 2027")
    }

    func testCalendarAccountContainsSharedCopiesAndKeepsLocalItems() {
        let primary = "google:first", copies = ["google:second"]
        XCTAssertTrue(ShellCalendarRules.includes(primary, alsoOn: copies, in: ["google:first"]))
        XCTAssertTrue(ShellCalendarRules.includes(primary, alsoOn: copies, in: ["google:second"]))
        XCTAssertFalse(ShellCalendarRules.includes(primary, alsoOn: copies, in: ["google:third"]))
        XCTAssertTrue(ShellCalendarRules.includes(nil, alsoOn: [], in: ["google:third"]))
    }

    func testSidebarLeavesRoomForLabelsAndMacWindowButtons() {
        XCTAssertGreaterThanOrEqual(ShellLayout.railColumn, 180)
        XCTAssertGreaterThanOrEqual(ShellLayout.macRailColumn, 180)
        XCTAssertLessThanOrEqual(ShellLayout.railColumn, 220)
        XCTAssertLessThanOrEqual(ShellLayout.macRailColumn, 220)
    }

    func testBadgesAreTheOldTabCountsAddedUpOnTheSwitcher() {
        var counts = ActionItems.Counts()
        counts.plan = 2; counts.food = 1; counts.taken = 3
        XCTAssertEqual(ShellBadge.count(.plan, counts), 2)
        XCTAssertEqual(ShellBadge.count(.workouts, counts), 0)
        XCTAssertEqual(ShellBadge.count(.food, counts), 4)
        XCTAssertEqual(ShellBadge.count(.mail, counts), 0)
        XCTAssertEqual(ShellBadge.count(.mail, counts, mail: 12), 12, "Mail: the Inbox\u{2019}s unread")
        XCTAssertEqual(ShellBadge.total([.plan, .mail, .workouts, .food], counts, mail: 12), 18)
        XCTAssertEqual(ShellBadge.total([.plan, .workouts, .food], counts, mail: 12), 6, "Mail off: not added")
        XCTAssertEqual(ShellBadge.total([.plan, .mail, .workouts, .food, .settings], counts), 6)
        XCTAssertEqual(ShellBadge.total([.plan, .mail, .workouts, .settings], counts), 2, "Food off: its count is not added")
        XCTAssertNil(ShellBadge.text(0))
        XCTAssertEqual(ShellBadge.text(7), "7")
        XCTAssertEqual(ShellBadge.text(99), "99")
        XCTAssertEqual(ShellBadge.text(100), "99+")
        XCTAssertEqual(ShellBadge.spoken(1), "1 needs attention")
        XCTAssertEqual(ShellBadge.spoken(3), "3 need attention")
        XCTAssertNil(ShellBadge.spoken(0))
    }

    func testToastClearsOnlyTheChromeThatIsPresent() {
        XCTAssertEqual(ShellToastInset.bottom(footerHeight: 120), 120)
        XCTAssertEqual(ShellToastInset.bottom(footerHeight: 60), 60, "wide player")
        XCTAssertEqual(ShellToastInset.bottom(footerHeight: 0), 0, "no footer")
    }

    func testTheFullComposerNeverClaimsMoreHeightThanTheDisplayLeavesAboveTheKeyboard() {
        for window in [320.0, 568, 678, 874, 1366] {
            for keyboard in [0.0, 216, 291, 336, 420] {
                let height = ShellComposerRoom.height(window: window, topInset: 59, keyboard: keyboard, bottomInset: 34, gap: 8)
                let covered = keyboard > 0 ? keyboard : 34
                XCTAssertGreaterThanOrEqual(height, 0)
                if height > 0 {
                    XCTAssertLessThanOrEqual(59 + ShellComposerRoom.topRow + height + 8 + covered, window,
                                             "window \(window), keyboard \(keyboard)")
                }
            }
        }
        XCTAssertEqual(ShellComposerRoom.height(window: 874, topInset: 62, keyboard: 336, bottomInset: 34, gap: 8), 416)
        XCTAssertEqual(ShellComposerRoom.height(window: 874, topInset: 62, keyboard: 0, bottomInset: 34, gap: 8), 718)
        XCTAssertEqual(ShellComposerRoom.height(window: 678, topInset: 59, keyboard: 336, bottomInset: 0, gap: 8), 223,
                       "a short display gets the room it has, not a fixed minimum")
        XCTAssertEqual(ShellComposerRoom.height(window: 320, topInset: 59, keyboard: 291, bottomInset: 0, gap: 8), 0)
    }

    func testTheFullComposerStartsBelowTheTitleRowWhereverThatRowEnds() {
        XCTAssertEqual(ShellComposerRoom.height(window: 678, topInset: 5, titleRowBottom: 72, keyboard: 336, bottomInset: 0, gap: 8), 262,
                       "a title row that ends lower than the reserved row is cleared in full")
        XCTAssertEqual(ShellComposerRoom.height(window: 874, topInset: 62, titleRowBottom: 100, keyboard: 336, bottomInset: 34, gap: 8), 416,
                       "a title row inside the reserved row changes nothing")
        XCTAssertEqual(ShellComposerRoom.height(window: 874, topInset: 62, titleRowBottom: nil, keyboard: 336, bottomInset: 34, gap: 8), 416)
        XCTAssertEqual(ShellComposerRoom.height(window: 874, topInset: 62, titleRowBottom: 160, keyboard: 336, bottomInset: 34, gap: 8), 370,
                       "a taller title row at large text sizes is cleared too")
        for window in [320.0, 568, 678, 874, 1366] {
            for title in [0.0, 44, 72, 111, 160, 400] {
                let height = ShellComposerRoom.height(window: window, topInset: 59, titleRowBottom: title, keyboard: 291, bottomInset: 34, gap: 8)
                XCTAssertGreaterThanOrEqual(height, 0)
                if height > 0 { XCTAssertLessThanOrEqual(title + height + 8 + 291, window, "window \(window), title \(title)") }
            }
        }
    }

    func testGeneralToastClearsTheWholeSkipNoticeForEveryMeasuredHeight() {
        for footer in [0.0, 52, 120, 180] {
            for notice in [36.0, 60, 100] {
                XCTAssertGreaterThan(ShellToastInset.bottom(footerHeight: footer, noticeHeight: notice), footer + notice)
            }
        }
    }

    func testPageSymbolsComeFromTheSectionsTable() {
        XCTAssertEqual(ShellPage.library.symbol, "headphones")
        XCTAssertEqual(ShellPage.plan.symbol, "calendar")
        XCTAssertEqual(ShellPage.workouts.symbol, AppSection.workouts.outlineSymbol)
        XCTAssertEqual(ShellPage.food.symbol, AppSection.nutrition.outlineSymbol)
        XCTAssertEqual(ShellPage.notes.symbol, AppSection.notes.outlineSymbol)
        for page in ShellPage.allCases { XCTAssertFalse(page.symbol.contains(".fill"), page.rawValue) }
    }

    func testAttentionChipsFoldOnlyPastTheLimit() {
        XCTAssertTrue(PlanAttentionLine.shown(2, limit: 3) == (2, 0))
        XCTAssertTrue(PlanAttentionLine.shown(3, limit: 3) == (3, 0))
        XCTAssertTrue(PlanAttentionLine.shown(5, limit: 3) == (2, 3))
        XCTAssertTrue(PlanAttentionLine.shown(9, limit: nil) == (9, 0))
    }

    func testAttentionRoutineHandoffDefersAndTakesOnce() {
        var handoff = PlanAttentionRoutineHandoff<String>()
        XCTAssertNil(handoff.pending)
        XCTAssertNil(handoff.take())
        handoff.deferOpen("routine-1")
        XCTAssertEqual(handoff.pending, "routine-1")
        handoff.deferOpen("routine-2")
        XCTAssertEqual(handoff.take(), "routine-2")
        XCTAssertNil(handoff.pending)
        XCTAssertNil(handoff.take())
    }

    func testAttentionChipsDelegateRoutineSheetsToWeekViewWithoutLoopSheetContention() throws {
        let attentionSource = try String(contentsOf: SourceTree.root.appending(path: "Banana/Views/PlanAttentionView.swift"), encoding: .utf8)
        let weekSource = try String(contentsOf: SourceTree.root.appending(path: "Banana/Views/WeekView.swift"), encoding: .utf8)

        XCTAssertFalse(attentionSource.contains("CueOccurrenceSheet"),
                       "PlanAttentionView must delegate routine sheets to WeekView's CalendarSharedSheetsModifier")

        let chipViewStart = try XCTUnwrap(attentionSource.range(of: "private func chipView("))
        let completeStart = try XCTUnwrap(attentionSource.range(of: "private func complete(", range: chipViewStart.upperBound..<attentionSource.endIndex))
        let chipViewBody = attentionSource[chipViewStart.lowerBound..<completeStart.lowerBound]
        XCTAssertFalse(chipViewBody.contains(".sheet("), "chipView must not attach .sheet modifiers inside ForEach")

        let chipsStart = try XCTUnwrap(attentionSource.range(of: "struct PlanAttentionChips: View"))
        let chipsEnd = try XCTUnwrap(attentionSource.range(of: "private struct AttentionChip: View", range: chipsStart.upperBound..<attentionSource.endIndex))
        let chipsSource = attentionSource[chipsStart.lowerBound..<chipsEnd.lowerBound]
        XCTAssertFalse(chipsSource.contains("Group {"), "PlanAttentionChips must not host sheets on a Group")
        XCTAssertTrue(chipsSource.contains(".sheet(isPresented: $showingAll, onDismiss: openPendingRoutine)"),
                      "PlanAttentionList dismissal must hand off pending routines in onDismiss")

        let listStart = try XCTUnwrap(attentionSource.range(of: "struct PlanAttentionList: View"))
        let listSource = attentionSource[listStart.lowerBound..<attentionSource.endIndex]
        XCTAssertTrue(listSource.contains("var onOpenRoutine: (Occurrence) -> Void"))
        XCTAssertTrue(listSource.contains("CueCompletion.toggle(item.occurrence)"))
        XCTAssertTrue(listSource.contains("onOpenRoutine(item.occurrence)"))
        XCTAssertTrue(listSource.contains("frame(minWidth: 44, minHeight: 44)"))

        let callSites = weekSource.components(separatedBy: "PlanAttentionChips(").dropFirst()
        XCTAssertEqual(callSites.count, 3, "WeekView hosts desktop, wrapped mobile, and horizontal mobile attention chips")
        for site in callSites {
            let line = site.prefix { $0 != "\n" }
            XCTAssertTrue(line.contains("onOpenRoutine: { inspectingCue = $0 }"),
                          "Every PlanAttentionChips call site must route routines to inspectingCue: \(line)")
        }
    }

    func testThePlanGridDoesNotObserveTheAttentionStores() throws {
        let source = try String(contentsOf: SourceTree.root.appending(path: "Banana/Views/WeekView.swift"), encoding: .utf8)
        for store in ["MealInboxStore", "WellnessStore", "AnchoredTimingHub"] {
            XCTAssertFalse(source.contains("@ObservedObject private var") && source.contains("= \(store).shared"),
                           "WeekView observes \(store)")
        }
        XCTAssertFalse(source.contains("PlanAttentionBand"), "the attention band is gone")
    }

    func testTheMacsRailHasNoSettings() {
        let on = ShellPage.Modules()
        XCTAssertEqual(ShellPage.rail(on, mac: true), [.plan])
        XCTAssertEqual(ShellPage.rail(on, mac: false), [.plan, .settings])
    }

    func testGooglesEventsJoinPlansOnceInPlanOrder() {
        typealias Found = ShellSearchRules.PlanFound<String>
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        func found(_ calendarID: String, _ id: String, _ name: String, _ start: Date) -> Found {
            Found(start: start, key: ShellSearchRules.planKey(calendarID: calendarID, eventID: id), hit: name)
        }
        let onDevice = [found("work", "review", "review", now + day), found("work", "standup", "standup", now - 7 * day)]
        let joined = ShellSearchRules.joinPlan(onDevice, adding: [
            found("work", "review", "review again", now + day),
            found("home", "review", "review at home", now + day + 60),
            found("work", "offsite", "offsite", now + 30 * day),
            found("work", "kickoff", "kickoff", now - 200 * day),
            found("work", "lunch", "lunch", now - 3_600),
        ], now: now, calendar: calendar)
        XCTAssertEqual(joined.map(\.hit), ["lunch", "review", "review at home", "offsite", "standup", "kickoff"],
                       "each event once; today and later soonest first, then the past latest first")
        XCTAssertEqual(ShellSearchRules.joinPlan(joined, adding: [], now: now, calendar: calendar), joined, "joining nothing changes nothing")
    }

    func testAnEventOnSeveralCalendarsIsListedOnceAsPlanShowsIt() {
        typealias Found = ShellSearchRules.PlanFound<String>
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now - 20 * 86_400, end = start + 3_600
        func found(_ calendarID: String, _ id: String, _ title: String, start: Date = start, end: Date = end,
                   copyOf: Set<String> = []) -> Found {
            Found(start: start, key: ShellSearchRules.planKey(calendarID: calendarID, eventID: id), hit: calendarID + ":" + title,
                  sameEvent: ShellSearchRules.sameEvent(start: start, end: end, title: title),
                  source: "src-" + calendarID + id, copyOf: copyOf)
        }
        let joined = ShellSearchRules.joinPlan([found("work", "a1", "Dinner with Sam")], adding: [
            found("home", "b7", "dinner with sam!"),
            found("home", "b8", "Dinner with Sam", start: start + 1_800, end: end + 1_800),
            found("home", "b9", "Board meeting"),
            found("family", "c1", "Busy", copyOf: ["src-worka1"]),
            found("family", "c2", "Busy", start: start - 86_400, end: start - 82_800, copyOf: ["src-elsewhere"]),
        ], now: now)
        XCTAssertEqual(Set(joined.map(\.hit)), ["work:Dinner with Sam", "home:Dinner with Sam", "home:Board meeting", "family:Busy"])
        XCTAssertEqual(joined.filter { $0.hit == "family:Busy" }.map(\.key), [ShellSearchRules.planKey(calendarID: "family", eventID: "c2")],
                       "a Busy copy whose original isn't listed stays, as in Day and Week")
        let copyFirst = ShellSearchRules.joinPlan([found("family", "c1", "Busy", copyOf: ["src-worka1"])],
                                                  adding: [found("work", "a1", "Dinner with Sam")], now: now)
        XCTAssertEqual(copyFirst.map(\.hit), ["work:Dinner with Sam"])
    }

    func testAFoundEmailSaysWhereItsWordsAreWhenItsSubjectDoesnt() {
        XCTAssertEqual(ShellSearchRules.mailDetail(subject: "Retainer for December", snippet: "Hi Noor, the retainer is",
                                                   people: "Jane Park", date: "Mon Nov 23", searched: "retainer"),
                       "Jane Park · Mon Nov 23", "the subject already says why")
        XCTAssertEqual(ShellSearchRules.mailDetail(subject: "Signed documents and the logo pack",
                                                   snippet: "…The monthly retainer is 4,800 dollars… · Services-agreement.pdf",
                                                   people: "Jane Park", date: "Mon Nov 23", searched: "Retainer"),
                       "Jane Park · …The monthly retainer is 4,800 dollars… · Services-agreement.pdf",
                       "the words in a file")
        XCTAssertEqual(ShellSearchRules.mailDetail(subject: "Lunch", snippet: "See you at noon",
                                                   people: "Mei Chen", date: "Yesterday", searched: "invoice"),
                       "Mei Chen · Yesterday", "a preview that doesn't explain it either keeps the date")
    }

    func testSideBarHoldsEachScreensControlsOnlyWhereThereIsASideBar() {
        let screens: [SideBarControls.Screen] = [.plan(reviewAvailable: true), .plan(reviewAvailable: false),
                                                 .mailList, .mailReader, .chat]
        for screen in screens {
            XCTAssertEqual(SideBarControls.controls(on: screen, verticalBar: false), [])
        }
        XCTAssertEqual(SideBarControls.controls(on: .plan(reviewAvailable: true), verticalBar: true), [.options, .review])
        XCTAssertEqual(SideBarControls.controls(on: .plan(reviewAvailable: false), verticalBar: true), [.options])
        XCTAssertEqual(SideBarControls.controls(on: .mailList, verticalBar: true), [.compose, .options])
        XCTAssertEqual(SideBarControls.controls(on: .mailReader, verticalBar: true), [.back, .archive, .reply, .options])
        XCTAssertEqual(SideBarControls.controls(on: .chat, verticalBar: true), [.back, .options])
    }

    func testTheTitleRowLeavesTheBarForThePageAtAccessibilityTextSizes() {
        XCTAssertTrue(SideBarControls.titleRowInBar(verticalBar: true, accessibilityText: false))
        XCTAssertFalse(SideBarControls.titleRowInBar(verticalBar: true, accessibilityText: true))
        XCTAssertFalse(SideBarControls.titleRowInBar(verticalBar: false, accessibilityText: false))
        XCTAssertFalse(SideBarControls.titleRowInBar(verticalBar: false, accessibilityText: true))
    }

    func testMailTakesKeyFocusOnlyWithAHardwareKeyboard() {
        XCTAssertTrue(MailKeyFocus.takes(inFront: true, typing: false, hardwareKeyboard: true))
        XCTAssertFalse(MailKeyFocus.takes(inFront: true, typing: false, hardwareKeyboard: false))
        XCTAssertFalse(MailKeyFocus.takes(inFront: true, typing: true, hardwareKeyboard: true))
        XCTAssertFalse(MailKeyFocus.takes(inFront: false, typing: false, hardwareKeyboard: true))
    }

    func testAnOpenConversationTakesTheSideBarFromTheMailList() {
        XCTAssertEqual(SideBarControls.mailScreen(readerOpen: false, chatOpen: false), .mailList)
        XCTAssertEqual(SideBarControls.mailScreen(readerOpen: true, chatOpen: false), .mailReader)
        XCTAssertEqual(SideBarControls.mailScreen(readerOpen: false, chatOpen: true), .chat)
        XCTAssertEqual(SideBarControls.mailScreen(readerOpen: true, chatOpen: true), .chat)
        for reader in [false, true] {
            for chat in [false, true] where reader || chat {
                let open = SideBarControls.controls(on: SideBarControls.mailScreen(readerOpen: reader, chatOpen: chat),
                                                    verticalBar: true)
                XCTAssertEqual(open.first, .back)
                XCTAssertFalse(open.contains(.compose))
            }
        }
    }

    func testAStagedMacUpdateInstallsOnceTheMacHasBeenLeftAlone() {
        XCTAssertFalse(MacUpdateMoment.installsNow(sinceInput: 0, playing: false))
        XCTAssertFalse(MacUpdateMoment.installsNow(sinceInput: MacUpdateMoment.quiet - 1, playing: false))
        XCTAssertTrue(MacUpdateMoment.installsNow(sinceInput: MacUpdateMoment.quiet, playing: false))
        XCTAssertTrue(MacUpdateMoment.installsNow(sinceInput: 3600, playing: false))
    }

    func testAStagedMacUpdateWaitsWhileAudioPlays() {
        XCTAssertFalse(MacUpdateMoment.installsNow(sinceInput: 3600, playing: true))
    }

    func testAnOpenChatOwnsTheBottomOfTheScreen() {
        XCTAssertTrue(ShellBarPresence.shows(keyboardUp: false, fieldInUse: false, mailComposing: false, chatOpen: false))
        XCTAssertFalse(ShellBarPresence.shows(keyboardUp: false, fieldInUse: false, mailComposing: false, chatOpen: true))
        XCTAssertFalse(ShellBarPresence.shows(keyboardUp: true, fieldInUse: true, mailComposing: false, chatOpen: true))
    }

    func testTheBarLeavesForTheKeyboardUnlessItsFieldOrTheMailComposerIsInUse() {
        XCTAssertFalse(ShellBarPresence.shows(keyboardUp: true, fieldInUse: false, mailComposing: false, chatOpen: false))
        XCTAssertTrue(ShellBarPresence.shows(keyboardUp: true, fieldInUse: true, mailComposing: false, chatOpen: false))
        XCTAssertTrue(ShellBarPresence.shows(keyboardUp: true, fieldInUse: false, mailComposing: true, chatOpen: false))
    }

    func testTheSideBarsClipTrimsTheSidesAndTheTopAndLeavesTheBottomOpen() {
        let bounds = CGRect(x: 12, y: 40, width: 300, height: 500)
        let clip = SideBarEdge.clip(bounds)
        XCTAssertEqual(clip.minX, bounds.minX)
        XCTAssertEqual(clip.maxX, bounds.maxX)
        XCTAssertEqual(clip.minY, bounds.minY)
        XCTAssertGreaterThan(clip.maxY, bounds.maxY)
    }

    func testOnlyCurrentProviderAttemptCanUpdateAnAnswer() {
        let initial = ShellSearchAttempt(query: "plan")
        let retry = ShellSearchAttempt(query: "plan")
        XCTAssertTrue(retry.isCurrent(retry, answered: "plan", text: " plan "))
        XCTAssertFalse(initial.isCurrent(retry, answered: "plan", text: "plan"))
        XCTAssertFalse(retry.isCurrent(nil, answered: "plan", text: "plan"))
        XCTAssertFalse(retry.isCurrent(retry, answered: "plan", text: "planning"))
        XCTAssertFalse(retry.isCurrent(retry, answered: nil, text: "plan"))
    }

    func testSearchStatusWaitsForEveryActiveProviderBeforeShowingEmpty() {
        var status = ShellSearchStatus()
        XCTAssertFalse(status.isLoading)
        XCTAssertFalse(status.isSettled)
        XCTAssertFalse(status.showsLoading(hasResults: false))
        XCTAssertFalse(status.showsEmpty(hasResults: false))

        status = .starting(active: [.plan, .mail, .notes])
        XCTAssertEqual(status[.plan], .loading)
        XCTAssertEqual(status[.mail], .loading)
        XCTAssertEqual(status[.notes], .loading)
        XCTAssertEqual(status[.whatsApp], .idle)
        XCTAssertTrue(status.showsLoading(hasResults: false))
        XCTAssertFalse(status.showsLoading(hasResults: true))
        XCTAssertFalse(status.showsEmpty(hasResults: false))

        status.set(.plan, to: .ready)
        status.set(.notes, to: .ready)
        XCTAssertTrue(status.isLoading, "Mail has not emitted its first snapshot yet")
        XCTAssertTrue(status.showsLoading(hasResults: false))
        XCTAssertFalse(status.showsEmpty(hasResults: false))

        status.set(.mail, to: .ready)
        XCTAssertFalse(status.isLoading)
        XCTAssertTrue(status.isSettled)
        XCTAssertFalse(status.showsLoading(hasResults: false))
        XCTAssertTrue(status.showsEmpty(hasResults: false))
        XCTAssertFalse(status.showsEmpty(hasResults: true))

        status.reset()
        XCTAssertEqual(status[.plan], .idle)
        XCTAssertFalse(status.isSettled)
    }

    func testSearchStatusSurfacesProviderFailureWithoutShowingEmpty() {
        var status = ShellSearchStatus.starting(active: [.plan, .mail, .notes, .whatsApp])
        status.set(.plan, to: .ready)
        status.set(.mail, to: .ready)
        status.set(.notes, to: .ready)
        status.set(.whatsApp, to: .failed("WhatsApp search failed"))

        XCTAssertFalse(status.isLoading)
        XCTAssertTrue(status.isSettled)
        XCTAssertTrue(status.hasFailure)
        XCTAssertEqual(status.failureMessage(for: .whatsApp), "WhatsApp search failed")
        XCTAssertNil(status.failureMessage(for: .mail))
        XCTAssertFalse(status.showsEmpty(hasResults: false), "a failed provider must not look like zero matches")
        XCTAssertFalse(status.showsEmpty(hasResults: true))
        XCTAssertFalse(status.showsLoading(hasResults: true))

        status.set(.whatsApp, to: .loading)
        XCTAssertFalse(status.hasFailure)
        XCTAssertTrue(status.showsLoading(hasResults: false))
        XCTAssertFalse(status.showsLoading(hasResults: true))

        status.set(.whatsApp, to: .ready)
        XCTAssertTrue(status.showsEmpty(hasResults: false))
    }

    func testSearchSelectionOrdersHitsBySectionAndMovesWithArrows() {
        struct Hit: Identifiable, Equatable { let id: String }
        var groups = ShellSearchGroups<Hit>()
        groups.plan = [Hit(id: "p1"), Hit(id: "p2")]
        groups.mail = [Hit(id: "m1")]
        groups.notes = [Hit(id: "n1")]

        let fromMail = ShellSearchSelection<String>.orderedHits(in: groups, from: .mail)
        XCTAssertEqual(fromMail.map(\.id), ["m1", "p1", "p2", "n1"])

        let fromPlan = ShellSearchSelection<String>.orderedHits(in: groups, from: .plan)
        XCTAssertEqual(fromPlan.map(\.id), ["p1", "p2", "m1", "n1"])

        let ids = fromMail.map(\.id)
        var selection = ShellSearchSelection<String>()
        XCTAssertFalse(selection.move(.up, in: ids))
        XCTAssertNil(selection.selectedID)

        XCTAssertTrue(selection.move(.down, in: ids))
        XCTAssertEqual(selection.selectedID, "m1")
        XCTAssertEqual(selection.selectedIndex(in: ids), 0)
        XCTAssertEqual(selection.selectedHit(in: fromMail), Hit(id: "m1"))

        XCTAssertTrue(selection.move(.down, in: ids))
        XCTAssertEqual(selection.selectedID, "p1")
        XCTAssertTrue(selection.move(.down, in: ids))
        XCTAssertEqual(selection.selectedID, "p2")
        XCTAssertTrue(selection.move(.down, in: ids))
        XCTAssertEqual(selection.selectedID, "n1")
        XCTAssertTrue(selection.move(.down, in: ids))
        XCTAssertEqual(selection.selectedID, "n1", "Down clamps at the last hit")

        XCTAssertTrue(selection.move(.up, in: ids))
        XCTAssertEqual(selection.selectedID, "p2")
        XCTAssertTrue(selection.move(.up, in: ids))
        XCTAssertEqual(selection.selectedID, "p1")
        XCTAssertTrue(selection.move(.up, in: ids))
        XCTAssertEqual(selection.selectedID, "m1")
        XCTAssertTrue(selection.move(.up, in: ids))
        XCTAssertNil(selection.selectedID, "Up from the first hit clears selection")

        XCTAssertFalse(selection.move(.down, in: []))
        XCTAssertNil(selection.selectedID)
    }

    func testSearchSelectionReconcilesWhenHitsUpdateOrReset() {
        var selection = ShellSearchSelection<String>()
        XCTAssertTrue(selection.move(.down, in: ["p1", "p2"]))
        XCTAssertTrue(selection.move(.down, in: ["p1", "p2"]))
        XCTAssertEqual(selection.selectedID, "p2")

        selection.reconcile(with: ["m1", "p1", "p2", "n1"])
        XCTAssertEqual(selection.selectedID, "p2", "selection follows the same hit when earlier groups arrive")
        XCTAssertEqual(selection.selectedIndex(in: ["m1", "p1", "p2", "n1"]), 2)

        selection.reconcile(with: ["m1", "n1"])
        XCTAssertNil(selection.selectedID, "selection clears when the highlighted hit disappears")

        XCTAssertTrue(selection.move(.down, in: ["m1", "n1"]))
        selection.reset()
        XCTAssertNil(selection.selectedID)
    }

    func testMacSidebarToggleAlwaysTogglesRailAndClosesTuckedDetailsWhenOpening() {
        XCTAssertEqual(ShellRailVisibility.macToggle(to: false, showsDetails: true, fitWithRail: .tucked),
                       .init(preference: false, closeDetails: false))
        XCTAssertEqual(ShellRailVisibility.macToggle(to: false, showsDetails: false, fitWithRail: .inline),
                       .init(preference: false, closeDetails: false))
        XCTAssertEqual(ShellRailVisibility.macToggle(to: true, showsDetails: true, fitWithRail: .inline),
                       .init(preference: true, closeDetails: false))
        XCTAssertEqual(ShellRailVisibility.macToggle(to: true, showsDetails: true, fitWithRail: .tucked),
                       .init(preference: true, closeDetails: true))
        XCTAssertEqual(ShellRailVisibility.macToggle(to: true, showsDetails: true, fitWithRail: .sheet),
                       .init(preference: true, closeDetails: false))
        XCTAssertEqual(ShellRailVisibility.macToggle(to: true, showsDetails: false, fitWithRail: .tucked),
                       .init(preference: true, closeDetails: false))
    }

    func testMacSessionRestoreRoundTripsValidAnchorDayAndRejectsGarbage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 12)))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 19, hour: 15)))
        XCTAssertEqual(MacSessionRestore.encodedAnchorDay(offset: 0, visibleStart: day, calendar: calendar), "")
        let encoded = MacSessionRestore.encodedAnchorDay(offset: 1, visibleStart: day, calendar: calendar)
        XCTAssertEqual(encoded, "2026-04-19")
        let decoded = try XCTUnwrap(MacSessionRestore.decodedAnchorDay(encoded, today: today, calendar: calendar))
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: decoded),
                       DateComponents(year: 2026, month: 4, day: 19))
        XCTAssertNil(MacSessionRestore.decodedAnchorDay("", today: today, calendar: calendar))
        XCTAssertNil(MacSessionRestore.decodedAnchorDay("not-a-day", today: today, calendar: calendar))
        XCTAssertEqual(MacSessionRestore.restorableSection(from: AppSection.mail.rawValue), .mail)
        XCTAssertNil(MacSessionRestore.restorableSection(from: AppSection.settings.rawValue))
    }

    func testPlanPagingAnchorTitleAndTodayCueCoverAllCalendarBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_US")
        let ref2026 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31)))

        let sameMonthStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7)))
        XCTAssertEqual(
            PlanPaging.anchorTitle(start: sameMonthStart, days: 7, reference: ref2026, calendar: calendar, locale: locale),
            PlanPaging.AnchorTitle(primary: "December", secondary: "2026")
        )

        let crossMonthStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30)))
        XCTAssertEqual(
            PlanPaging.anchorTitle(start: crossMonthStart, days: 7, reference: ref2026, calendar: calendar, locale: locale),
            PlanPaging.AnchorTitle(primary: "Nov \u{2013} Dec", secondary: "2026")
        )

        let crossYearStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        XCTAssertEqual(
            PlanPaging.anchorTitle(start: crossYearStart, days: 7, reference: ref2026, calendar: calendar, locale: locale),
            PlanPaging.AnchorTitle(primary: "Dec \u{2013} Jan", secondary: "2027")
        )

        let sameYearDay = PlanPaging.anchorTitle(start: ref2026, days: 1, reference: ref2026, calendar: calendar, locale: locale)
        XCTAssertEqual(sameYearDay.primary, "Thu, Dec 31")
        XCTAssertNil(sameYearDay.secondary)

        let nextYearDayDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 4)))
        let nextYearDay = PlanPaging.anchorTitle(start: nextYearDayDate, days: 1, reference: ref2026, calendar: calendar, locale: locale)
        XCTAssertEqual(nextYearDay.primary, "Mon, Jan 4")
        XCTAssertEqual(nextYearDay.secondary, "2027")

        XCTAssertEqual(PlanPaging.todayCue(offset: 0), .current)
        XCTAssertEqual(PlanPaging.todayCue(offset: 2), .back)
        XCTAssertEqual(PlanPaging.todayCue(offset: -3), .forward)
    }

    func testMacWindowGeometryRestoresDisplayZoomFullScreenAndDisconnectedFallbacks() throws {
        let laptop = MacDisplayDescriptor(
            uuid: "DISPLAY-LAPTOP",
            name: "Built-in Retina Display",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1084)
        )
        let external = MacDisplayDescriptor(
            uuid: "DISPLAY-STUDIO",
            name: "Studio Display",
            frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415)
        )

        let savedOnExternal = MacWindowSnapshot(
            frame: CGRect(x: 1900, y: 120, width: 1480, height: 980),
            normalFrame: CGRect(x: 1900, y: 120, width: 1480, height: 980),
            displayUUID: external.uuid,
            displayName: external.name,
            screenVisibleFrame: external.visibleFrame,
            isZoomed: false,
            isFullScreen: false
        )
        let exactPlan = try XCTUnwrap(MacWindowGeometry.resolvedPlan(
            for: savedOnExternal,
            displays: [laptop, external],
            fallbackDisplayIndex: 0
        ))
        XCTAssertEqual(exactPlan.frame, savedOnExternal.frame)
        XCTAssertFalse(exactPlan.shouldZoom)
        XCTAssertFalse(exactPlan.shouldEnterFullScreen)

        let disconnectedPlan = try XCTUnwrap(MacWindowGeometry.resolvedPlan(
            for: savedOnExternal,
            displays: [laptop],
            fallbackDisplayIndex: 0
        ))
        XCTAssertTrue(laptop.visibleFrame.contains(disconnectedPlan.frame))
        XCTAssertEqual(disconnectedPlan.frame.size, CGSize(width: 1480, height: 980))

        let zoomedSnapshot = MacWindowSnapshot(
            frame: external.visibleFrame,
            normalFrame: CGRect(x: 1900, y: 120, width: 1200, height: 820),
            displayUUID: external.uuid,
            displayName: external.name,
            screenVisibleFrame: external.visibleFrame,
            isZoomed: true,
            isFullScreen: false
        )
        let zoomedPlan = try XCTUnwrap(MacWindowGeometry.resolvedPlan(
            for: zoomedSnapshot,
            displays: [laptop, external],
            fallbackDisplayIndex: 0
        ))
        XCTAssertEqual(zoomedPlan.frame, external.visibleFrame)
        XCTAssertTrue(zoomedPlan.shouldZoom)
        XCTAssertEqual(zoomedPlan.normalFrame, zoomedSnapshot.normalFrame)

        XCTAssertTrue(MacWindowGeometry.isEffectivelyZoomed(
            frame: CGRect(x: 1729, y: 1, width: 2558, height: 1413),
            visibleFrame: external.visibleFrame,
            reportedZoomed: false
        ))
        XCTAssertFalse(MacWindowGeometry.isEffectivelyZoomed(
            frame: CGRect(x: 1728, y: 0, width: 1280, height: 1415),
            visibleFrame: external.visibleFrame,
            reportedZoomed: false
        ))

        let fullScreenSnapshot = MacWindowSnapshot(
            frame: external.frame,
            normalFrame: CGRect(x: 1840, y: 90, width: 1300, height: 860),
            displayUUID: external.uuid,
            displayName: external.name,
            screenVisibleFrame: external.visibleFrame,
            isZoomed: false,
            isFullScreen: true
        )
        let fullScreenPlan = try XCTUnwrap(MacWindowGeometry.resolvedPlan(
            for: fullScreenSnapshot,
            displays: [laptop, external],
            fallbackDisplayIndex: 0
        ))
        XCTAssertTrue(fullScreenPlan.shouldEnterFullScreen)
        XCTAssertEqual(fullScreenPlan.frame, fullScreenSnapshot.normalFrame)

        XCTAssertTrue(MacWindowGeometry.capturesWindowState(arguments: ["/Applications/Banana.app/Contents/MacOS/Banana"]))
        XCTAssertFalse(MacWindowGeometry.capturesWindowState(arguments: ["Banana", "--ui-audit"]))
        XCTAssertFalse(MacWindowGeometry.capturesWindowState(arguments: ["Banana", "--mac-window-size", "800x780"]))
        XCTAssertFalse(MacWindowGeometry.capturesWindowState(arguments: ["Banana", "-ApplePersistenceIgnoreState", "YES"]))
    }
}
