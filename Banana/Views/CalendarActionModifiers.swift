import SwiftUI

extension CalendarEventMoveState {
    func displayStart(_ occurrence: Occurrence) -> Date {
        displayStart(for: occurrence.id, fallback: occurrence.start)
    }
}

enum CalendarMoveCoordinator {
    @MainActor
    static func commitMove(
        _ meeting: MeetingInfo,
        occurrenceID: String,
        to newStart: Date,
        span: CalendarEditSpan,
        moveState: Binding<CalendarEventMoveState>,
        moveError: Binding<String?>,
        smart: SmartScheduleStore,
        occurrences: OccurrenceStore
    ) {
        moveState.wrappedValue.beginMove(occurrenceID: occurrenceID, to: newStart)
        Task { @MainActor in
            await CalendarEventMoveAction.completeMove(
                occurrenceID: occurrenceID,
                updateState: { mutate in mutate(&moveState.wrappedValue) },
                performMove: { await smart.moveMeeting(meeting, to: newStart, span: span) },
                onFailure: { moveError.wrappedValue = $0 },
                onSuccessOfferUndo: {
                    ToastCenter.shared.offerMoveUndo(meeting, from: meeting.start, to: newStart,
                                                     span: span, smart: smart)
                },
                recompute: { await occurrences.recompute() }
            )
        }
    }
}

struct CalendarMoveDialogsModifier: ViewModifier {
    @Binding var pendingRecurringMove: PendingEventMove?
    @Binding var moveState: CalendarEventMoveState
    @Binding var moveError: String?
    let smart: SmartScheduleStore
    let occurrences: OccurrenceStore

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                CalendarActionCopy.recurringMoveTitle,
                isPresented: Binding(get: { pendingRecurringMove != nil },
                                     set: { if !$0 { pendingRecurringMove = nil } }),
                titleVisibility: .visible
            ) {
                Button(CalendarActionCopy.moveThisEventOnly) {
                    if let move = pendingRecurringMove {
                        CalendarMoveCoordinator.commitMove(
                            move.meeting, occurrenceID: move.occurrenceID,
                            to: move.newStart, span: .thisEvent,
                            moveState: $moveState, moveError: $moveError,
                            smart: smart, occurrences: occurrences
                        )
                    }
                    pendingRecurringMove = nil
                }
                Button(CalendarActionCopy.moveEntireSeries) {
                    if let move = pendingRecurringMove {
                        CalendarMoveCoordinator.commitMove(
                            move.meeting, occurrenceID: move.occurrenceID,
                            to: move.newStart, span: .allEvents,
                            moveState: $moveState, moveError: $moveError,
                            smart: smart, occurrences: occurrences
                        )
                    }
                    pendingRecurringMove = nil
                }
                Button("Cancel", role: .cancel) { pendingRecurringMove = nil }
            } message: {
                if let move = pendingRecurringMove {
                    Text(CalendarActionCopy.recurringMoveMessage(title: move.meeting.title, newStart: move.newStart))
                }
            }
            .modifier(CalendarMoveRecoveryModifier(smart: smart))
            .alert(CalendarActionCopy.moveErrorTitle,
                   isPresented: Binding(get: { moveError != nil }, set: { if !$0 { moveError = nil } })) {
                Button("OK", role: .cancel) { moveError = nil }
            } message: {
                Text(moveError ?? "")
            }
    }
}

struct CalendarFailedWriteDialogModifier: ViewModifier {
    @Binding var failedWriteToResolve: UUID?
    let occurrences: OccurrenceStore

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                CalendarActionCopy.failedWriteTitle,
                isPresented: Binding(get: { failedWriteToResolve != nil },
                                     set: { if !$0 { failedWriteToResolve = nil } }),
                titleVisibility: .visible
            ) {
                Button(CalendarActionCopy.failedWriteRetry) {
                    if let ticket = failedWriteToResolve { occurrences.retryPendingWrite(ticket) }
                    failedWriteToResolve = nil
                }
                Button(CalendarActionCopy.failedWriteDiscard, role: .destructive) {
                    if let ticket = failedWriteToResolve { occurrences.discardPendingWrite(ticket) }
                    failedWriteToResolve = nil
                }
                Button(CalendarActionCopy.failedWriteKeep, role: .cancel) { failedWriteToResolve = nil }
            } message: {
                Text(CalendarActionCopy.failedWriteMessage(
                    lastError: failedWriteToResolve.flatMap { occurrences.pendingWrites.entry($0)?.lastError }
                ))
            }
    }
}

struct CalendarSharedSheetsModifier: ViewModifier {
    @Binding var editing: Routine?
    @Binding var inspectingCue: Occurrence?
    @Binding var addingExtraFor: Routine?
    @Binding var reschedulingTask: Occurrence?
    @Binding var editingTask: Occurrence?
    @Binding var afterCueSheet: (() -> Void)?
    let smart: SmartScheduleStore
    let occurrences: OccurrenceStore
    let routines: RoutineStore
    let onMoveCue: (Occurrence) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { RoutineEditorView(draft: $0, isNew: false) }
            .sheet(item: $inspectingCue, onDismiss: {
                afterCueSheet?()
                afterCueSheet = nil
            }) { occurrence in
                if let routine = routines.routines.first(where: { $0.id == occurrence.routineID }) {
                    CueOccurrenceSheet(occurrence: occurrence, routine: routine, plan: smart.plan) { action in
                        switch action {
                        case .move: afterCueSheet = { onMoveCue(occurrence) }
                        case .edit: afterCueSheet = { editing = routine }
                        case .addAnother: afterCueSheet = { addingExtraFor = routine }
                        }
                    }
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 380)
                    #endif
                }
            }
            .sheet(item: $addingExtraFor) { routine in
                OccurrenceTimeSheet(title: "Add \(routine.name)", initial: Date().addingTimeInterval(3_600)) { start in
                    ExceptionStore.shared.addExtra(seriesID: routine.id.uuidString, start: start)
                    Task { await occurrences.recompute() }
                }
            }
            .sheet(item: $reschedulingTask) { occurrence in
                OccurrenceTimeSheet(
                    title: "Reschedule \(occurrence.title)",
                    initial: occurrence.hasScheduledTime
                        ? occurrence.start
                        : Date().addingTimeInterval(3_600)
                ) { newDue in
                    if let id = occurrence.reminderID {
                        Task { await occurrences.rescheduleTask(reminderID: id, to: newDue) }
                    }
                }
            }
            .sheet(item: $editingTask) { occurrence in
                if let id = occurrence.reminderID {
                    NewTaskSheet(reminderID: id, editingOccurrenceID: occurrence.id, title: occurrence.title,
                                 tick: (occurrence.completed, { TaskTick.toggle(occurrence) }),
                                 missed: NewTaskSheet.Missed(occurrence))
                }
            }
    }
}
