import Foundation

struct CalendarEventMoveState: Equatable {
    var optimisticStart: [String: Date] = [:]
    var savingEventIDs: Set<String> = []

    func displayStart(for occurrenceID: String, fallback: Date) -> Date {
        optimisticStart[occurrenceID] ?? fallback
    }

    func isSaving(_ occurrenceID: String) -> Bool {
        savingEventIDs.contains(occurrenceID)
    }

    mutating func beginMove(occurrenceID: String, to newStart: Date) {
        optimisticStart[occurrenceID] = newStart
        savingEventIDs.insert(occurrenceID)
    }

    mutating func finishSaving(occurrenceID: String) {
        savingEventIDs.remove(occurrenceID)
    }

    mutating func clearOptimisticStart(occurrenceID: String) {
        optimisticStart[occurrenceID] = nil
    }
}

enum CalendarEventMoveAction {
    @MainActor
    static func commit(
        occurrenceID: String,
        to newStart: Date,
        updateState: ((inout CalendarEventMoveState) -> Void) -> Void,
        performMove: () async -> String?,
        onFailure: (String) -> Void,
        onSuccessOfferUndo: () -> Void,
        recompute: () async -> Void
    ) async {
        updateState { $0.beginMove(occurrenceID: occurrenceID, to: newStart) }
        await completeMove(
            occurrenceID: occurrenceID,
            updateState: updateState,
            performMove: performMove,
            onFailure: onFailure,
            onSuccessOfferUndo: onSuccessOfferUndo,
            recompute: recompute
        )
    }

    @MainActor
    static func completeMove(
        occurrenceID: String,
        updateState: ((inout CalendarEventMoveState) -> Void) -> Void,
        performMove: () async -> String?,
        onFailure: (String) -> Void,
        onSuccessOfferUndo: () -> Void,
        recompute: () async -> Void
    ) async {
        let failure = await performMove()
        updateState { $0.finishSaving(occurrenceID: occurrenceID) }
        if let failure {
            updateState { $0.clearOptimisticStart(occurrenceID: occurrenceID) }
            onFailure(failure)
        } else {
            onSuccessOfferUndo()
            await recompute()
            updateState { $0.clearOptimisticStart(occurrenceID: occurrenceID) }
        }
    }
}

enum CalendarActionCopy {
    static let recurringMoveTitle = "This event repeats"
    static let moveThisEventOnly = "Move this event only"
    static let moveEntireSeries = "Move entire series"
    static let moveErrorTitle = "Couldn\u{2019}t move that event"
    static let failedWriteTitle = "This event hasn\u{2019}t been saved"
    static let failedWriteRetry = "Try again"
    static let failedWriteDiscard = "Discard"
    static let failedWriteKeep = "Keep for later"
    static let failedWriteFallbackMessage = "It couldn\u{2019}t be written to your calendar."

    static func recurringMoveMessage(title: String, newStart: Date) -> String {
        "Move \u{201C}\(title)\u{201D} to \(newStart.formatted(.dateTime.weekday().hour().minute()))?"
    }

    static func failedWriteMessage(lastError: String?) -> String {
        lastError ?? failedWriteFallbackMessage
    }
}
