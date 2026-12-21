import XCTest

final class SupplementEditorDraftTests: XCTestCase {

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testInitFromNilUsesDefaults() {
        let draft = SupplementEditorDraft(supplement: nil, calendar: utcCalendar)
        let parts = utcCalendar.dateComponents([.hour, .minute], from: draft.time)

        XCTAssertTrue(draft.isNew)
        XCTAssertEqual(draft.name, "")
        XCTAssertEqual(draft.kind, .supplement)
        XCTAssertEqual(draft.dose, "")
        XCTAssertEqual(parts.hour, 8)
        XCTAssertEqual(parts.minute, 0)
        XCTAssertTrue(draft.enabled)
        XCTAssertEqual(draft.note, "")
        XCTAssertEqual(draft.ingredients, [])
        XCTAssertNil(draft.anchor)
        XCTAssertFalse(draft.canSave)
    }

    func testInitFromExistingScheduleCopiesAllFieldsAndClampsTime() {
        let id = UUID()
        let anchor = TimingAnchor(moment: .workout, relation: .after, minutes: 30)
        let existing = SupplementSchedule(
            id: id,
            name: "Levothyroxine",
            kind: .medication,
            dose: "50 mcg",
            hour: 25,
            minute: -5,
            enabled: false,
            note: "Empty stomach",
            ingredients: ["Levothyroxine sodium"],
            anchor: anchor
        )

        let draft = SupplementEditorDraft(supplement: existing, calendar: utcCalendar)
        let parts = utcCalendar.dateComponents([.hour, .minute], from: draft.time)

        XCTAssertEqual(draft.existingID, id)
        XCTAssertFalse(draft.isNew)
        XCTAssertEqual(draft.name, "Levothyroxine")
        XCTAssertEqual(draft.kind, .medication)
        XCTAssertEqual(draft.dose, "50 mcg")
        XCTAssertEqual(parts.hour, 23)
        XCTAssertEqual(parts.minute, 0)
        XCTAssertFalse(draft.enabled)
        XCTAssertEqual(draft.note, "Empty stomach")
        XCTAssertEqual(draft.ingredients, ["Levothyroxine sodium"])
        XCTAssertEqual(draft.anchor, anchor)
        XCTAssertTrue(draft.canSave)
    }

    func testCanSaveTrimsWhitespace() {
        var draft = SupplementEditorDraft(supplement: nil, calendar: utcCalendar)
        XCTAssertFalse(draft.canSave)

        draft.name = "   \t  "
        XCTAssertFalse(draft.canSave)

        draft.name = "  Vitamin D3  "
        XCTAssertTrue(draft.canSave)
    }

    func testApplyCatalogEntryUpdatesNameAndNonEmptyFields() {
        var draft = SupplementEditorDraft(supplement: nil, calendar: utcCalendar)
        draft.dose = "1 tablet"
        draft.ingredients = ["Existing"]

        let full = SupplementCatalogEntry(
            id: "1",
            brand: "Nature Made",
            product: "Zinc 30 mg",
            ingredients: ["Zinc"],
            dose: "1 caplet"
        )
        draft.applyCatalogEntry(full)

        XCTAssertEqual(draft.name, full.displayName)
        XCTAssertEqual(draft.dose, "1 caplet")
        XCTAssertEqual(draft.ingredients, ["Zinc"])

        let partial = SupplementCatalogEntry(
            id: "2",
            brand: "",
            product: "Magnesium Glycinate",
            ingredients: [],
            dose: ""
        )
        draft.applyCatalogEntry(partial)

        XCTAssertEqual(draft.name, "Magnesium Glycinate")
        XCTAssertEqual(draft.dose, "1 caplet")
        XCTAssertEqual(draft.ingredients, ["Zinc"])
    }

    func testMakeSchedulePreservesIdentityAndExtractedClockTime() {
        let id = UUID()
        let anchor = TimingAnchor(moment: .wake, relation: .after, minutes: 15)
        var draft = SupplementEditorDraft(
            supplement: SupplementSchedule(id: id, name: "Creatine"),
            calendar: utcCalendar
        )
        draft.name = "Creatine Monohydrate"
        draft.kind = .supplement
        draft.dose = "5 g"
        draft.time = utcCalendar.date(from: .init(hour: 19, minute: 45))!
        draft.enabled = false
        draft.note = "With water"
        draft.ingredients = ["Creatine"]
        draft.anchor = anchor

        let schedule = draft.makeSchedule(calendar: utcCalendar)

        XCTAssertEqual(schedule.id, id)
        XCTAssertEqual(schedule.name, "Creatine Monohydrate")
        XCTAssertEqual(schedule.kind, .supplement)
        XCTAssertEqual(schedule.dose, "5 g")
        XCTAssertEqual(schedule.hour, 19)
        XCTAssertEqual(schedule.minute, 45)
        XCTAssertFalse(schedule.enabled)
        XCTAssertEqual(schedule.note, "With water")
        XCTAssertEqual(schedule.ingredients, ["Creatine"])
        XCTAssertEqual(schedule.anchor, anchor)
    }
}
