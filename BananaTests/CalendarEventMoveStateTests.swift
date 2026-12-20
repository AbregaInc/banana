import XCTest

final class CalendarEventMoveStateTests: XCTestCase {
    private let originalStart = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let movedStart = Date(timeIntervalSinceReferenceDate: 800_003_600)
    private let otherStart = Date(timeIntervalSinceReferenceDate: 800_007_200)

    func testDisplayStartPrefersOptimisticStartUntilCleared() {
        var state = CalendarEventMoveState()
        XCTAssertEqual(state.displayStart(for: "occ-1", fallback: originalStart), originalStart)
        XCTAssertFalse(state.isSaving("occ-1"))

        state.beginMove(occurrenceID: "occ-1", to: movedStart)
        XCTAssertEqual(state.displayStart(for: "occ-1", fallback: originalStart), movedStart)
        XCTAssertTrue(state.isSaving("occ-1"))

        state.finishSaving(occurrenceID: "occ-1")
        XCTAssertFalse(state.isSaving("occ-1"))
        XCTAssertEqual(state.displayStart(for: "occ-1", fallback: originalStart), movedStart)

        state.clearOptimisticStart(occurrenceID: "occ-1")
        XCTAssertEqual(state.displayStart(for: "occ-1", fallback: originalStart), originalStart)
    }

    func testIndependentMovesDoNotClobberEachOther() {
        var state = CalendarEventMoveState()
        state.beginMove(occurrenceID: "occ-1", to: movedStart)
        state.beginMove(occurrenceID: "occ-2", to: otherStart)

        state.finishSaving(occurrenceID: "occ-1")
        state.clearOptimisticStart(occurrenceID: "occ-1")

        XCTAssertFalse(state.isSaving("occ-1"))
        XCTAssertEqual(state.displayStart(for: "occ-1", fallback: originalStart), originalStart)
        XCTAssertTrue(state.isSaving("occ-2"))
        XCTAssertEqual(state.displayStart(for: "occ-2", fallback: originalStart), otherStart)
    }

    @MainActor
    func testCommitMoveSuccessPreservesSideEffectOrder() async {
        var state = CalendarEventMoveState()
        var steps: [String] = []
        var reportedError: String?

        await CalendarEventMoveAction.commit(
            occurrenceID: "occ-1",
            to: movedStart,
            updateState: { mutate in mutate(&state) },
            performMove: {
                XCTAssertEqual(state.optimisticStart["occ-1"], movedStart)
                XCTAssertTrue(state.isSaving("occ-1"))
                steps.append("move")
                return nil
            },
            onFailure: { error in
                reportedError = error
                steps.append("failure")
            },
            onSuccessOfferUndo: {
                XCTAssertFalse(state.isSaving("occ-1"))
                XCTAssertEqual(state.optimisticStart["occ-1"], movedStart)
                steps.append("undo")
            },
            recompute: {
                XCTAssertEqual(state.optimisticStart["occ-1"], movedStart)
                steps.append("recompute")
            }
        )

        XCTAssertEqual(steps, ["move", "undo", "recompute"])
        XCTAssertNil(reportedError)
        XCTAssertFalse(state.isSaving("occ-1"))
        XCTAssertNil(state.optimisticStart["occ-1"])
    }

    @MainActor
    func testCommitMoveFailureRollsBackOptimisticStartAndSavingState() async {
        var state = CalendarEventMoveState()
        var steps: [String] = []
        var reportedError: String?

        await CalendarEventMoveAction.commit(
            occurrenceID: "occ-1",
            to: movedStart,
            updateState: { mutate in mutate(&state) },
            performMove: {
                XCTAssertEqual(state.optimisticStart["occ-1"], movedStart)
                XCTAssertTrue(state.isSaving("occ-1"))
                steps.append("move")
                return "Calendar is read-only."
            },
            onFailure: { error in
                XCTAssertFalse(state.isSaving("occ-1"))
                XCTAssertNil(state.optimisticStart["occ-1"])
                reportedError = error
                steps.append("failure")
            },
            onSuccessOfferUndo: {
                steps.append("undo")
            },
            recompute: {
                steps.append("recompute")
            }
        )

        XCTAssertEqual(steps, ["move", "failure"])
        XCTAssertEqual(reportedError, "Calendar is read-only.")
        XCTAssertFalse(state.isSaving("occ-1"))
        XCTAssertNil(state.optimisticStart["occ-1"])
    }

    func testCanonicalActionCopyUsesTypographicApostrophesAndQuotes() {
        XCTAssertEqual(CalendarActionCopy.recurringMoveTitle, "This event repeats")
        XCTAssertEqual(CalendarActionCopy.moveThisEventOnly, "Move this event only")
        XCTAssertEqual(CalendarActionCopy.moveEntireSeries, "Move entire series")
        XCTAssertEqual(CalendarActionCopy.moveErrorTitle, "Couldn\u{2019}t move that event")
        XCTAssertEqual(CalendarActionCopy.failedWriteTitle, "This event hasn\u{2019}t been saved")
        XCTAssertEqual(CalendarActionCopy.failedWriteRetry, "Try again")
        XCTAssertEqual(CalendarActionCopy.failedWriteDiscard, "Discard")
        XCTAssertEqual(CalendarActionCopy.failedWriteKeep, "Keep for later")
        XCTAssertEqual(CalendarActionCopy.failedWriteFallbackMessage, "It couldn\u{2019}t be written to your calendar.")

        XCTAssertFalse(CalendarActionCopy.moveErrorTitle.contains("'"))
        XCTAssertFalse(CalendarActionCopy.failedWriteTitle.contains("'"))
        XCTAssertFalse(CalendarActionCopy.failedWriteFallbackMessage.contains("'"))

        XCTAssertEqual(CalendarActionCopy.failedWriteMessage(lastError: "Server rejected write."),
                       "Server rejected write.")
        XCTAssertEqual(CalendarActionCopy.failedWriteMessage(lastError: nil),
                       "It couldn\u{2019}t be written to your calendar.")

        let message = CalendarActionCopy.recurringMoveMessage(title: "Standup", newStart: movedStart)
        XCTAssertTrue(message.hasPrefix("Move \u{201C}Standup\u{201D} to "))
        XCTAssertTrue(message.hasSuffix("?"))
    }
}
