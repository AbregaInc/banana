import XCTest

final class TaskDurationDraftTests: XCTestCase {
    private let key = "taskAuthoringDurationMinutes"

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "task-duration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testOpeningAndCancellingLeaveDurationLocalToTheDraft() throws {
        let defaults = try isolatedDefaults()
        var draft = TaskDurationDraft(defaultMinutes: 30, defaults: defaults)
        XCTAssertEqual(draft.minutes, 30)
        draft.minutes = 90
        XCTAssertEqual(TaskDurationDraft(defaultMinutes: 30, defaults: defaults).minutes, 30)
        XCTAssertNil(defaults.object(forKey: key))
    }

    @MainActor
    func testSavingATimedReminderRemembersTheDurationOnlyAfterCreation() async throws {
        let defaults = try isolatedDefaults()
        defaults.set(45, forKey: key)
        var draft = TaskDurationDraft(defaultMinutes: 30, defaults: defaults)
        XCTAssertEqual(draft.minutes, 45)
        draft.minutes = 90
        await draft.save(isNew: true, hasTime: true, defaults: defaults) { minutes in
            XCTAssertEqual(minutes, 90)
            XCTAssertEqual(defaults.integer(forKey: self.key), 45)
        }
        XCTAssertEqual(TaskDurationDraft(defaultMinutes: 30, defaults: defaults).minutes, 90)
    }

    @MainActor
    func testEditingAndDateOnlySavesPreservePerItemMinutesAndLeaveTheDefaultAlone() async throws {
        let defaults = try isolatedDefaults()
        defaults.set(45, forKey: key)
        for (isNew, hasTime) in [(false, true), (false, false), (true, false)] {
            var draft = TaskDurationDraft(defaultMinutes: 30, defaults: defaults)
            draft.minutes = 120
            XCTAssertEqual(defaults.integer(forKey: key), 45)
            var saved: Int?
            await draft.save(isNew: isNew, hasTime: hasTime, defaults: defaults) { saved = $0 }
            XCTAssertEqual(saved, 120)
            XCTAssertEqual(defaults.integer(forKey: key), 45)
        }
    }

    @MainActor
    func testFailedCreationRetainsDraftAndPreviousDefault() async throws {
        enum Failure: Error { case rejected }
        let defaults = try isolatedDefaults()
        defaults.set(45, forKey: key)
        var draft = TaskDurationDraft(defaultMinutes: 30, defaults: defaults)
        draft.minutes = 15
        do {
            try await draft.save(isNew: true, hasTime: true, defaults: defaults) { _ in throw Failure.rejected }
            XCTFail("Expected the save error")
        } catch Failure.rejected {
            XCTAssertEqual(draft.minutes, 15)
            XCTAssertEqual(defaults.integer(forKey: key), 45)
        }
    }
}

final class EventAuthoringGuardrailsTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var end: Date { start.addingTimeInterval(3_600) }

    private func makeEditBaseline() -> EventEditDraftSnapshot {
        EventEditDraftSnapshot(
            title: "Design review",
            start: start,
            end: end,
            isAllDay: false,
            location: "Studio A",
            structuredLocation: nil,
            notes: "Agenda",
            availability: .busy,
            destinationCalendarInfoID: "google-calendar:primary",
            firstAlert: -2,
            secondAlert: -1,
            recurrence: .none,
            addedGuestEmails: [],
            removedGuests: [],
            guestQuery: ""
        )
    }

    private func makeNewBaseline() -> NewEventDraftSnapshot {
        NewEventDraftSnapshot(
            title: "",
            start: start,
            end: end,
            isAllDay: false,
            location: "",
            structuredLocation: nil,
            videoCallLink: "",
            hasGoogleMeet: false,
            notes: "",
            calendarID: "google-calendar:primary",
            recurrence: .none,
            alertMinutesBefore: 10,
            secondaryAlertMinutesBefore: -1,
            availability: .busy,
            guestEmails: [],
            guestQuery: ""
        )
    }

    func testOnlySimpleTimedEditsStartWithTheShortForm() {
        for flags in 0..<128 {
            let quick = EventTimeEditor.compact(editable: flags & 1 == 0, calendarAvailable: flags & 2 == 0,
                allDay: flags & 4 != 0, recurring: flags & 8 != 0, guests: flags & 16, needsRoom: flags & 32 != 0,
                expanded: flags & 64 != 0)
            XCTAssertEqual(quick, flags == 0)
        }
    }

    func testSlotSummaryIncludesBothDatesAcrossMidnightAndOmitsInvalidRanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")
        let night = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23, minute: 30)))
        func text(_ minutes: Int) -> String {
            EventTimeEditor.title(start: night, end: night.addingTimeInterval(TimeInterval(minutes * 60)),
                                  calendar: calendar, locale: locale)
        }
        XCTAssertEqual(text(-1), "")
        XCTAssertEqual(text(0), "")
        XCTAssertTrue(text(10).contains("Oct 31"))
        XCTAssertFalse(text(10).contains("Nov"))
        XCTAssertTrue(text(60).contains("Oct 31"))
        XCTAssertTrue(text(60).contains("Nov 1"))
        XCTAssertTrue(text(60).contains("12:30 AM"))
    }

    func testSlotSummaryDistinguishesBothClocksAcrossOffsetChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.timeZone = zone
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let end = day.addingTimeInterval(150 * 60)
        for start in [day.addingTimeInterval(90 * 60), day.addingTimeInterval(-30 * 60)] {
            let left = try XCTUnwrap(zone.abbreviation(for: start))
            let right = try XCTUnwrap(zone.abbreviation(for: end))
            XCTAssertNotEqual(left, right)
            for language in ["en_US", "en_GB"] {
                let title = EventTimeEditor.title(start: start, end: end, calendar: calendar,
                                                  locale: Locale(identifier: language))
                XCTAssertTrue(title.contains(left) && title.contains(right), title)
            }
        }
    }



    func testEditingExcludesItsOwnOccurrenceAndMirrorButKeepsOtherOverlaps() {
        func overlaps(_ id: String?, copies: [String] = [], seconds: Double = 0) -> Bool {
            EventTimeEditor.overlaps(start: start, end: end,
                busy: DateInterval(start: start.addingTimeInterval(seconds), duration: 3600),
                eventID: id, copies: copies, editing: ["original", "alias"], sourceKey: "own")
        }
        XCTAssertFalse(overlaps("original"))
        XCTAssertFalse(overlaps("alias"))
        XCTAssertFalse(overlaps("mirror", copies: ["own"]))
        XCTAssertTrue(overlaps("mirror", copies: ["own", "other"]))
        XCTAssertTrue(overlaps("other"))
        XCTAssertTrue(overlaps(nil))
        XCTAssertFalse(overlaps("before", seconds: -3600))
        XCTAssertFalse(overlaps("after", seconds: 3600))
        XCTAssertTrue(overlaps("night", seconds: -3599))
        XCTAssertFalse(EventTimeEditor.overlaps(start: start, end: end, busy: nil, eventID: nil, copies: [],
                                                 editing: [], sourceKey: nil))
    }

    func testAnUnavailableCalendarPreventsMovingAnEventAndPreservesPersonalOnlyEdits() {
        func valid(full: Bool = true, personal: Bool = true, writable: Bool = true, title: String = "Team",
                   duration: TimeInterval = 1800) -> Bool {
            EventTimeEditor.canSave(editable: full, personalChanges: personal, calendarAvailable: writable,
                                    title: title, start: start, end: start.addingTimeInterval(duration))
        }
        XCTAssertTrue(valid())
        XCTAssertFalse(valid(writable: false))
        XCTAssertFalse(valid(title: " \t "))
        XCTAssertFalse(valid(duration: 0))
        XCTAssertTrue(valid(full: false, writable: false))
        XCTAssertFalse(valid(full: false, personal: false))
        var draft = makeEditBaseline()
        draft.firstAlert = 15
        draft.secondAlert = 1440
        var moved = draft
        moved.start = start.addingTimeInterval(120)
        moved.end = end.addingTimeInterval(120)
        XCTAssertTrue(moved.hasUnsavedChanges(comparedTo: draft))
        XCTAssertEqual([moved.firstAlert, moved.secondAlert], [15, 1440])
        XCTAssertEqual([draft.start, draft.end], [start, end])
    }

    func testEventEditorAlertMapsSaveAndDeleteTitlesDistinctly() {
        let saveAlert = EventEditorAlert.saveFailure(detail: "Disk full")
        XCTAssertEqual(saveAlert.title, "Couldn\u{2019}t save event")
        XCTAssertEqual(saveAlert.message, "Couldn\u{2019}t keep your changes on this device: Disk full")

        let blankSaveAlert = EventEditorAlert.saveFailure(detail: "   ")
        XCTAssertEqual(blankSaveAlert.title, "Couldn\u{2019}t save event")
        XCTAssertEqual(blankSaveAlert.message, EventEditorAlert.defaultSaveFailureMessage)

        let deleteAlert = EventEditorAlert.deleteFailure()
        XCTAssertEqual(deleteAlert.title, "Couldn\u{2019}t delete event")
        XCTAssertEqual(deleteAlert.message, EventEditorAlert.defaultDeleteFailureMessage)

        let blankDeleteAlert = EventEditorAlert.deleteFailure(detail: " \n ")
        XCTAssertEqual(blankDeleteAlert.title, "Couldn\u{2019}t delete event")
        XCTAssertEqual(blankDeleteAlert.message, EventEditorAlert.defaultDeleteFailureMessage)

        let detailedDeleteAlert = EventEditorAlert.deleteFailure(detail: "Queue unavailable.")
        XCTAssertEqual(detailedDeleteAlert.title, "Couldn\u{2019}t delete event")
        XCTAssertEqual(detailedDeleteAlert.message, "Queue unavailable.")
    }

    func testDeleteConfirmationPolicyDistinguishesSingleAndRecurringEvents() {
        let single = EventDeleteConfirmation.forEvent(isRecurring: false)
        XCTAssertEqual(single, .single)
        XCTAssertEqual(single.title, "Delete event?")

        let recurring = EventDeleteConfirmation.forEvent(isRecurring: true)
        XCTAssertEqual(recurring, .recurring)
        XCTAssertEqual(recurring.title, "Delete repeating event?")
    }

    func testEditDraftDirtyStateTracksAllFieldsAndRevertsCleanly() {
        let baseline = makeEditBaseline()
        XCTAssertFalse(baseline.hasUnsavedChanges(comparedTo: baseline))

        var whitespaceGuest = baseline
        whitespaceGuest.guestQuery = "   \n "
        XCTAssertFalse(whitespaceGuest.hasUnsavedChanges(comparedTo: baseline))

        let sampleLocation = CalendarEventLocation(title: "Room 4", latitude: 37.33, longitude: -122.01, placeID: "place-1")
        let daily = EventRecurrence.rule(EventRepeat(frequency: .daily))

        let mutations: [(inout EventEditDraftSnapshot) -> Void] = [
            { $0.title = "Design review updated" },
            { $0.start = self.start.addingTimeInterval(900) },
            { $0.end = self.end.addingTimeInterval(900) },
            { $0.isAllDay = true },
            { $0.location = "Studio B" },
            { $0.structuredLocation = sampleLocation },
            { $0.notes = "Updated agenda" },
            { $0.availability = .free },
            { $0.destinationCalendarInfoID = "google-calendar:secondary" },
            { $0.firstAlert = 15 },
            { $0.secondAlert = 30 },
            { $0.recurrence = daily },
            { $0.addedGuestEmails = ["noor@plan.example"] },
            { $0.removedGuests = ["sam@plan.example"] },
            { $0.guestQuery = "noor" },
        ]

        for mutate in mutations {
            var edited = baseline
            mutate(&edited)
            XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: baseline))
        }

        var reverted = baseline
        reverted.title = "Temporary"
        XCTAssertTrue(reverted.hasUnsavedChanges(comparedTo: baseline))
        reverted.title = baseline.title
        XCTAssertFalse(reverted.hasUnsavedChanges(comparedTo: baseline))
    }

    func testEditDraftDirtyStateNormalizesGuestEmailCaseAndOrder() {
        var baseline = makeEditBaseline()
        baseline.addedGuestEmails = ["noor@plan.example", "sam@plan.example"]
        baseline.removedGuests = ["pat@plan.example"]

        var reordered = baseline
        reordered.addedGuestEmails = ["SAM@plan.example", "NOOR@plan.example"]
        reordered.removedGuests = ["PAT@plan.example"]
        XCTAssertFalse(reordered.hasUnsavedChanges(comparedTo: baseline))
    }

    func testNewEventDraftDirtyStateTracksAllFieldsAndRevertsCleanly() {
        let baseline = makeNewBaseline()
        XCTAssertFalse(baseline.hasUnsavedChanges(comparedTo: baseline))

        var whitespaceGuest = baseline
        whitespaceGuest.guestQuery = "   "
        XCTAssertFalse(whitespaceGuest.hasUnsavedChanges(comparedTo: baseline))

        let sampleLocation = CalendarEventLocation(title: "Cafe", latitude: 37.33, longitude: -122.01, placeID: "place-2")
        let weekly = EventRecurrence.rule(EventRepeat(frequency: .weekly, weekdays: [.monday]))

        let mutations: [(inout NewEventDraftSnapshot) -> Void] = [
            { $0.title = "Lunch with Noor" },
            { $0.start = self.start.addingTimeInterval(1_800) },
            { $0.end = self.end.addingTimeInterval(1_800) },
            { $0.isAllDay = true },
            { $0.location = "Downtown" },
            { $0.structuredLocation = sampleLocation },
            { $0.videoCallLink = "https://meet.google.com/abc-defg-hij" },
            { $0.hasGoogleMeet = true },
            { $0.notes = "Bring prototype" },
            { $0.calendarID = "google-calendar:work" },
            { $0.recurrence = weekly },
            { $0.alertMinutesBefore = 30 },
            { $0.secondaryAlertMinutesBefore = 5 },
            { $0.availability = .free },
            { $0.guestEmails = ["noor@plan.example"] },
            { $0.guestQuery = "sam" },
        ]

        for mutate in mutations {
            var edited = baseline
            mutate(&edited)
            XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: baseline))
        }

        var reverted = baseline
        reverted.notes = "Draft note"
        XCTAssertTrue(reverted.hasUnsavedChanges(comparedTo: baseline))
        reverted.notes = ""
        XCTAssertFalse(reverted.hasUnsavedChanges(comparedTo: baseline))
    }

    func testNewEventDraftDirtyStateNormalizesGuestEmailCaseAndOrder() {
        var baseline = makeNewBaseline()
        baseline.guestEmails = ["noor@plan.example", "sam@plan.example"]

        var reordered = baseline
        reordered.guestEmails = ["Sam@Plan.Example", "Noor@Plan.Example"]
        XCTAssertFalse(reordered.hasUnsavedChanges(comparedTo: baseline))
    }

    func testNewEventSaveEligibilityRequiresWritableCalendarAndValidFields() {
        let valid = NewEventSaveEligibility(
            title: "Team sync",
            timeRangeIsValid: true,
            videoCallLinkIsValid: true,
            isSaving: false,
            isFilling: false,
            calendarID: "google-calendar:primary"
        )
        XCTAssertTrue(valid.canSave)

        var missingCalendar = valid
        missingCalendar.calendarID = nil
        XCTAssertFalse(missingCalendar.canSave)

        var emptyTitle = valid
        emptyTitle.title = "   \n "
        XCTAssertFalse(emptyTitle.canSave)

        var invalidTime = valid
        invalidTime.timeRangeIsValid = false
        XCTAssertFalse(invalidTime.canSave)

        var invalidLink = valid
        invalidLink.videoCallLinkIsValid = false
        XCTAssertFalse(invalidLink.canSave)

        var saving = valid
        saving.isSaving = true
        XCTAssertFalse(saving.canSave)

        var filling = valid
        filling.isFilling = true
        XCTAssertFalse(filling.canSave)
    }

    func testNewEventCalendarNoticeHandlesStandaloneAndAssistantModes() {
        XCTAssertEqual(
            NewEventCalendarNotice.message(isAssistantDraft: false, hasWritableCalendars: false, calendarID: nil),
            NewEventCalendarNotice.standaloneMessage
        )
        XCTAssertNil(
            NewEventCalendarNotice.message(isAssistantDraft: false, hasWritableCalendars: true, calendarID: "google-calendar:primary")
        )
        XCTAssertEqual(
            NewEventCalendarNotice.message(isAssistantDraft: true, hasWritableCalendars: false, calendarID: nil),
            NewEventCalendarNotice.assistantMessage
        )
        XCTAssertNil(
            NewEventCalendarNotice.message(isAssistantDraft: true, hasWritableCalendars: true, calendarID: "google-calendar:primary")
        )
    }
}
