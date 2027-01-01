import Foundation
import XCTest

@MainActor
final class AssistantWorkspaceDraftStateTests: XCTestCase {
    private func makeAction(
        id: String,
        kind: AssistantAction.Kind,
        title: String = "Test Action",
        notes: String? = nil,
        editScope: String? = nil,
        rsvpResponse: String? = nil,
        mailTo: [String]? = nil,
        mailCc: [String]? = nil,
        mailBcc: [String]? = nil,
        mailSubject: String? = nil,
        mailBody: String? = nil
    ) -> AssistantAction {
        AssistantAction(
            id: id,
            kind: kind,
            title: title,
            notes: notes,
            editScope: editScope,
            rsvpResponse: rsvpResponse,
            mailTo: mailTo,
            mailCc: mailCc,
            mailBcc: mailBcc,
            mailSubject: mailSubject,
            mailBody: mailBody
        )
    }

    func testSavingFreezesReviewedDraftAndFailureReenablesEditing() {
        let action = makeAction(id: "mail", kind: .mailDraft, mailBody: "Draft")
        var entry = AssistantWorkspaceDraftState.Entry(action: action)
        XCTAssertTrue(entry.canEdit)
        for phase in [AssistantWorkspaceDraftState.Phase.saving, .saved, .undoing] {
            entry.phase = phase
            XCTAssertFalse(entry.canEdit)
        }
        entry.phase = .failed
        XCTAssertTrue(entry.canEdit)
        XCTAssertEqual(entry.mailBodyText, "Draft")
    }

    func testPendingEditsBlockAReplacingRequestOnlyUntilResolved() {
        let store = AssistantWorkspaceDraftState()
        let note = makeAction(id: "draft", kind: .note, title: "New note", notes: "Rough")
        store.seedIfNeeded(for: note)
        XCTAssertFalse(store.hasPendingEdits)
        store.update(for: note) { $0.noteText = "Final" }
        XCTAssertTrue(store.hasPendingEdits)
        for phase in [AssistantWorkspaceDraftState.Phase.saving, .failed, .undoing] {
            store.update(for: note) { $0.phase = phase }
            XCTAssertTrue(store.hasPendingEdits)
        }
        store.update(for: note) { $0.phase = .saved }
        XCTAssertFalse(store.hasPendingEdits)
        store.update(for: note) { $0.phase = .draft; $0.noteText = "Rough" }
        XCTAssertFalse(store.hasPendingEdits)
        store.update(for: note) { $0.noteText = "Final" }
        store.remove(actionID: note.id)
        XCTAssertFalse(store.hasPendingEdits)
    }

    func testSeedingTwiceDoesNotOverwriteModifiedFields() {
        let store = AssistantWorkspaceDraftState()
        let noteAction = makeAction(id: "note-1", kind: .note, title: "New note", notes: "Initial note")
        let mailAction = makeAction(
            id: "mail-1",
            kind: .mailDraft,
            title: "Project update",
            mailTo: ["noor@plan.example"],
            mailCc: ["sam@plan.example"],
            mailBcc: ["archive@plan.example"],
            mailSubject: "Original subject",
            mailBody: "Original body"
        )
        let scopeAction = makeAction(id: "update-1", kind: .eventUpdate, title: "Design Review", editScope: "occurrence")
        let rsvpAction = makeAction(id: "rsvp-1", kind: .eventRsvp, title: "Team Sync", rsvpResponse: "accepted")

        store.seedIfNeeded(for: noteAction)
        store.seedIfNeeded(for: mailAction)
        store.seedIfNeeded(for: scopeAction)
        store.seedIfNeeded(for: rsvpAction)

        store.update(for: noteAction) { $0.noteText = "Edited note text" }
        store.update(for: mailAction) {
            $0.mailToText = "kyle@plan.example"
            $0.mailCcText = "team@plan.example"
            $0.mailBccText = "audit@plan.example"
            $0.mailSubjectText = "Updated subject"
            $0.mailBodyText = "Updated body"
            $0.phase = .saved
        }
        store.update(for: scopeAction) {
            $0.scopeChoice = "series"
            $0.eventSubmitted = true
        }
        store.update(for: rsvpAction) {
            $0.rsvpChoice = "declined"
            $0.taskSaved = true
        }

        let refreshedNote = makeAction(id: "note-1", kind: .note, title: "New note", notes: "Server reset")
        let refreshedMail = makeAction(
            id: "mail-1",
            kind: .mailDraft,
            title: "Project update",
            mailTo: ["other@plan.example"],
            mailSubject: "Reset subject",
            mailBody: "Reset body"
        )
        let refreshedScope = makeAction(id: "update-1", kind: .eventUpdate, title: "Design Review", editScope: "this_and_following")
        let refreshedRsvp = makeAction(id: "rsvp-1", kind: .eventRsvp, title: "Team Sync", rsvpResponse: "tentative")

        store.seedIfNeeded(for: refreshedNote)
        store.seedIfNeeded(for: refreshedMail)
        store.seedIfNeeded(for: refreshedScope)
        store.seedIfNeeded(for: refreshedRsvp)
        store.sync(with: AssistantWorkspaceState(
            revision: 2,
            action: nil,
            actions: [refreshedNote, refreshedMail, refreshedScope, refreshedRsvp]
        ))

        XCTAssertEqual(store.entry(for: noteAction).noteText, "Edited note text")
        XCTAssertEqual(store.entry(for: mailAction).mailToText, "kyle@plan.example")
        XCTAssertEqual(store.entry(for: mailAction).mailCcText, "team@plan.example")
        XCTAssertEqual(store.entry(for: mailAction).mailBccText, "audit@plan.example")
        XCTAssertEqual(store.entry(for: mailAction).mailSubjectText, "Updated subject")
        XCTAssertEqual(store.entry(for: mailAction).mailBodyText, "Updated body")
        XCTAssertEqual(store.entry(for: mailAction).phase, .saved)
        XCTAssertEqual(store.entry(for: scopeAction).scopeChoice, "series")
        XCTAssertTrue(store.entry(for: scopeAction).eventSubmitted)
        XCTAssertEqual(store.entry(for: rsvpAction).rsvpChoice, "declined")
        XCTAssertTrue(store.entry(for: rsvpAction).taskSaved)
    }

    func testIsDirtyTracksEditsAcrossAllSupportedFields() {
        let store = AssistantWorkspaceDraftState()
        let noteAction = makeAction(id: "note-dirty", kind: .note, notes: "Start")
        let scopeAction = makeAction(id: "scope-dirty", kind: .eventUpdate, editScope: "occurrence")
        let rsvpAction = makeAction(id: "rsvp-dirty", kind: .eventRsvp, rsvpResponse: "accepted")
        let mailAction = makeAction(
            id: "mail-dirty",
            kind: .mailDraft,
            title: "Fallback title",
            mailTo: ["noor@plan.example"],
            mailCc: ["sam@plan.example"],
            mailBcc: ["bcc@plan.example"],
            mailSubject: "Hello",
            mailBody: "Body"
        )

        XCTAssertFalse(store.seedIfNeeded(for: noteAction).isDirty)
        XCTAssertFalse(store.seedIfNeeded(for: scopeAction).isDirty)
        XCTAssertFalse(store.seedIfNeeded(for: rsvpAction).isDirty)
        XCTAssertFalse(store.seedIfNeeded(for: mailAction).isDirty)

        store.update(for: noteAction) { $0.noteText = "Changed" }
        XCTAssertTrue(store.entry(for: noteAction).isDirty)
        store.update(for: noteAction) { $0.noteText = "Start" }
        XCTAssertFalse(store.entry(for: noteAction).isDirty)

        store.update(for: scopeAction) { $0.scopeChoice = "series" }
        XCTAssertTrue(store.entry(for: scopeAction).isDirty)
        store.update(for: scopeAction) { $0.scopeChoice = "occurrence" }
        XCTAssertFalse(store.entry(for: scopeAction).isDirty)

        store.update(for: rsvpAction) { $0.rsvpChoice = "tentative" }
        XCTAssertTrue(store.entry(for: rsvpAction).isDirty)
        store.update(for: rsvpAction) { $0.rsvpChoice = "accepted" }
        XCTAssertFalse(store.entry(for: rsvpAction).isDirty)

        let mailMutations: [((inout AssistantWorkspaceDraftState.Entry) -> Void, (inout AssistantWorkspaceDraftState.Entry) -> Void)] = [
            ({ $0.mailToText = "other@plan.example" }, { $0.mailToText = "noor@plan.example" }),
            ({ $0.mailCcText = "other-cc@plan.example" }, { $0.mailCcText = "sam@plan.example" }),
            ({ $0.mailBccText = "other-bcc@plan.example" }, { $0.mailBccText = "bcc@plan.example" }),
            ({ $0.mailSubjectText = "Updated" }, { $0.mailSubjectText = "Hello" }),
            ({ $0.mailBodyText = "Updated body" }, { $0.mailBodyText = "Body" }),
        ]

        for (edit, revert) in mailMutations {
            store.update(for: mailAction, edit)
            XCTAssertTrue(store.entry(for: mailAction).isDirty)
            store.update(for: mailAction, revert)
            XCTAssertFalse(store.entry(for: mailAction).isDirty)
        }
    }

    func testPruningRemovesDismissedSnapshotRemovedAndResetEntries() {
        let store = AssistantWorkspaceDraftState()
        let first = makeAction(id: "a-1", kind: .note, notes: "One")
        let second = makeAction(id: "a-2", kind: .note, notes: "Two")
        let third = makeAction(id: "a-3", kind: .note, notes: "Three")
        let fourth = makeAction(id: "a-4", kind: .note, notes: "Four")

        store.sync(with: AssistantWorkspaceState(revision: 1, action: nil, actions: [first, second, third]))
        store.update(for: first) { $0.noteText = "Edited one" }
        store.update(for: second) { $0.noteText = "Edited two" }

        store.remove(actionID: first.id)
        XCTAssertFalse(store.contains(actionID: first.id))
        XCTAssertEqual(store.entry(for: second).noteText, "Edited two")
        XCTAssertTrue(store.contains(actionID: third.id))

        store.sync(with: AssistantWorkspaceState(revision: 2, action: nil, actions: [second, fourth]))
        XCTAssertFalse(store.contains(actionID: third.id))
        XCTAssertEqual(store.entry(for: second).noteText, "Edited two")
        XCTAssertEqual(store.entry(for: fourth).noteText, "Four")

        store.removeAll()
        XCTAssertTrue(store.entries.isEmpty)

        store.seedIfNeeded(for: fourth)
        XCTAssertTrue(store.contains(actionID: fourth.id))
        store.sync(with: nil)
        XCTAssertTrue(store.entries.isEmpty)
    }

    #if !BANANA_PUBLIC
    func testMailTriageUndoIgnoresReentrantTapsAndResetsToDraft() async {
        let store = AssistantWorkspaceDraftState()
        let action = makeAction(id: "triage-1", kind: .mailTriage, title: "Archive 2 threads")
        let receipt = MailReceipt(sequence: 42, count: 2)

        store.update(for: action) {
            $0.phase = .saved
            $0.mailTriageReceipt = receipt
        }

        var callCount = 0
        var startedContinuation: CheckedContinuation<Void, Never>?
        var releaseContinuation: CheckedContinuation<Void, Never>?

        let firstUndo = Task { @MainActor in
            await store.undoMailTriage(for: action) { received in
                XCTAssertEqual(received, receipt)
                callCount += 1
                startedContinuation?.resume()
                startedContinuation = nil
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }
        }

        await withCheckedContinuation { continuation in
            if callCount > 0 {
                continuation.resume()
            } else {
                startedContinuation = continuation
            }
        }

        XCTAssertEqual(store.entry(for: action).phase, .undoing)
        XCTAssertEqual(store.entry(for: action).mailTriageReceipt, receipt)

        let secondResult = await store.undoMailTriage(for: action) { _ in
            callCount += 1
        }
        XCTAssertFalse(secondResult)
        XCTAssertEqual(callCount, 1)

        releaseContinuation?.resume()
        let firstResult = await firstUndo.value
        XCTAssertTrue(firstResult)
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(store.entry(for: action).phase, .draft)
        XCTAssertNil(store.entry(for: action).mailTriageReceipt)
    }

    func testMailTriageUndoDoesNotResurrectPrunedEntry() async {
        let store = AssistantWorkspaceDraftState()
        let action = makeAction(id: "triage-pruned", kind: .mailTriage, title: "Archive thread")
        let receipt = MailReceipt(sequence: 99, count: 1)

        store.update(for: action) {
            $0.phase = .saved
            $0.mailTriageReceipt = receipt
        }

        let completed = await store.undoMailTriage(for: action) { _ in
            store.remove(actionID: action.id)
        }
        XCTAssertTrue(completed)
        XCTAssertFalse(store.contains(actionID: action.id))
    }
    #endif

    func testWhatsAppDraftAndAlarmEditableFieldsTrackDirtyState() {
        let store = AssistantWorkspaceDraftState()
        var waAction = makeAction(id: "wa-1", kind: .whatsAppDraft, title: "Message Noor")
        waAction.whatsAppJID = "15550001111@s.whatsapp.net"
        waAction.whatsAppChatTitle = "Noor Haddad"
        waAction.whatsAppBody = "On my way"
        store.seedIfNeeded(for: waAction)
        XCTAssertEqual(store.entry(for: waAction).whatsAppBodyText, "On my way")
        XCTAssertFalse(store.entry(for: waAction).isDirty)
        store.update(for: waAction) { $0.whatsAppBodyText = "On my way in 5!" }
        XCTAssertTrue(store.entry(for: waAction).isDirty)
        XCTAssertTrue(store.hasPendingEdits)

        let alarmAction = makeAction(id: "alarm-1", kind: .alarm, title: "Leave for airport")
        store.seedIfNeeded(for: alarmAction)
        XCTAssertEqual(store.entry(for: alarmAction).alarmLabelText, "Leave for airport")
        store.update(for: alarmAction) { $0.alarmLabelText = "Airport taxi" }
        XCTAssertTrue(store.entry(for: alarmAction).isDirty)
    }

    #if !BANANA_PUBLIC
    func testMailSendUndoRespectsHoldWindowOutcome() async {
        let store = AssistantWorkspaceDraftState()
        let action = makeAction(id: "mail-send-1", kind: .mailDraft, title: "Hi", mailBody: "Hello")
        let draftID = MailDraftID(raw: "draft-1")

        store.update(for: action) {
            $0.phase = .saved
            $0.mailDraftWasSent = true
            $0.mailSentDraftID = draftID
        }
        let expired = await store.undoMailSend(for: action) { _ in false }
        XCTAssertFalse(expired)
        XCTAssertEqual(store.entry(for: action).phase, .saved)
        XCTAssertNil(store.entry(for: action).mailSentDraftID)
        XCTAssertEqual(store.entry(for: action).actionError, "Already sent — too late to undo.")

        store.update(for: action) {
            $0.phase = .saved
            $0.mailDraftWasSent = true
            $0.mailSentDraftID = draftID
        }
        let succeeded = await store.undoMailSend(for: action) { _ in true }
        XCTAssertTrue(succeeded)
        XCTAssertEqual(store.entry(for: action).phase, .draft)
        XCTAssertFalse(store.entry(for: action).mailDraftWasSent)
    }
    #endif

    func testUnspoofableConfirmationCardInvariants() throws {
        let known = [(jid: "15550101234@s.whatsapp.net", title: "Noor Haddad", isGroup: false)]
        let knownTarget = try AssistantAction.resolveWhatsAppDraftTarget(
            requestedJID: "15550101234@s.whatsapp.net",
            requestedChat: "Spoofed Name",
            knownChats: known
        )
        XCTAssertEqual(knownTarget.title, "Noor Haddad")
        XCTAssertFalse(knownTarget.isNewRecipient)

        let unknownTarget = try AssistantAction.resolveWhatsAppDraftTarget(
            requestedJID: "15550199999@s.whatsapp.net",
            requestedChat: "Mom",
            knownChats: known
        )
        XCTAssertEqual(unknownTarget.title, "+15550199999")
        XCTAssertTrue(unknownTarget.isNewRecipient)

        let added = AssistantAction.addedMailRecipients(
            proposedTo: ["noor@plan.example", "external@attacker.example"],
            proposedCc: ["secret@attacker.example"],
            proposedBcc: [],
            threadParticipants: ["Noor@Plan.Example"]
        )
        XCTAssertEqual(added, ["external@attacker.example", "secret@attacker.example"])

        let soloA = makeAction(id: "ev-1", kind: .event, title: "Focus Block")
        let soloB = makeAction(id: "ev-2", kind: .event, title: "Gym")
        var withGuests = makeAction(id: "ev-3", kind: .event, title: "External Call")
        withGuests.guests = ["external@plan.example"]
        var updateWithAddedGuest = makeAction(id: "ev-4", kind: .eventUpdate, title: "Sync")
        updateWithAddedGuest.addedGuests = ["new@plan.example"]
        var updateWithRemovedGuest = makeAction(id: "ev-5", kind: .eventUpdate, title: "Board")
        updateWithRemovedGuest.removedGuests = ["old@plan.example"]

        XCTAssertTrue(soloA.isBatchableForConfirmation)
        XCTAssertTrue(soloB.isBatchableForConfirmation)
        XCTAssertFalse(withGuests.isBatchableForConfirmation)
        XCTAssertFalse(updateWithAddedGuest.isBatchableForConfirmation)
        XCTAssertFalse(updateWithRemovedGuest.isBatchableForConfirmation)
    }
}
