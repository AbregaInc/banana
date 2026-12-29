#if !BANANA_PUBLIC
import Foundation

extension MailSession {

    func scheduleSend(_ draft: MailDraft, at: Date) {
        let receipt = source.send(draft.id, MailSendOptions(hold: nil, thenDone: false, at: at))
        guard receipt.sequence != 0, receipt.count != 0 else { return }
        undoStack.push(
            MailUndoEntry(kind: .send(draft.id, holdEnds: at, doneSubject: nil), receipt: receipt,
                          description: MailScheduleCopy.scheduledDescription, subjects: [draft.subject],
                          count: 1, scope: scope), at: clock())
        showToast(MailScheduleCopy.scheduledToast(at, now: clock()))
    }

    func editScheduled(_ draft: MailDraftID) {
        guard prepareToLeaveComposer() else { return }
        let request = navigation.advanceDraftRequest()
        cancelling = Task { @MainActor [weak self] in
            guard let self, self.navigation.draftRequest == request else { return }
            guard await self.source.cancelSend(draft) else {
                self.showToast(MailScheduleCopy.alreadyGone)
                return
            }
            guard self.navigation.draftRequest == request else {
                self.showToast(MailScheduleCopy.keptAsDraft)
                return
            }
            self.requestCloseComposer()
            guard self.composer == nil else { return }
            self.begin(.continuing(draft))
        }
    }

    func cancelSchedule(_ draft: MailDraftID, at: Date) {
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.source.cancelSend(draft) else {
                self.showToast(MailScheduleCopy.alreadyGone)
                return
            }
            self.pushRestore(draft, to: at, description: MailScheduleCopy.cancelledDescription)
            self.showToast(MailScheduleCopy.backToDraft)
        }
    }

    func keepAsDraft(_ draft: MailDraftID) {
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.source.cancelSend(draft) else {
                self.showToast(MailScheduleCopy.alreadyGone)
                return
            }
            self.showToast(MailScheduleCopy.keptAsDraft)
        }
    }

    func reschedule(_ draft: MailDraftID, from old: Date, to new: Date) {
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.source.cancelSend(draft) else {
                self.showToast(MailScheduleCopy.alreadyGone)
                return
            }
            let receipt = self.source.send(draft, MailSendOptions(hold: nil, thenDone: false, at: new))
            guard receipt.sequence != 0, receipt.count != 0 else { return }
            var toast = MailScheduleCopy.rescheduledToast(new, now: self.clock())
            if old > self.clock() {
                self.pushRestore(draft, to: old, description: MailScheduleCopy.rescheduledDescription,
                                 receipt: receipt)
            } else {
                toast.action = nil
            }
            self.showToast(toast)
        }
    }

    func sendScheduledNow(_ id: MailDraftID) {
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.source.cancelSend(id), let draft = await self.source.draft(id) else {
                self.showToast(MailScheduleCopy.alreadyGone)
                return
            }
            self.sendAlone(draft)
        }
    }

    private func pushRestore(_ draft: MailDraftID, to time: Date, description: String,
                             receipt: MailReceipt = MailReceipt(sequence: 1, count: 1)) {
        undoStack.push(MailUndoEntry(kind: .schedule(draft, restoreTo: time), receipt: receipt,
                                     description: description, count: 1, scope: scope), at: clock())
    }

    func restoreSchedule(_ draft: MailDraftID, at: Date) {
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.source.cancelSend(draft)
            guard at > self.clock() else {
                self.showToast(MailToastText.cannotBeUndone)
                return
            }
            let receipt = self.source.send(draft, MailSendOptions(hold: nil, thenDone: false, at: at))
            guard receipt.sequence != 0, receipt.count != 0 else {
                self.showToast(MailToastText.cannotBeUndone)
                return
            }
            self.showToast(MailToastText.undone(previous: self.undoStack.top?.description))
        }
    }

    func openDraft(_ conversation: MailConversationID) {
        guard prepareToLeaveComposer() else { return }
        let request = navigation.advanceDraftRequest()
        cancelling = Task { @MainActor [weak self] in
            guard let self, self.navigation.draftRequest == request else { return }
            let selected: MailDraftID?
            if let id = MailDraftID.fromRowThread(conversation.thread) { selected = id }
            else { selected = await self.source.conversation(conversation)?.draft }
            guard let id = selected, let draft = await self.source.draft(id), draft.account == conversation.account,
                  self.navigation.draftRequest == request, !self.discardPending(id) else { return }
            if self.composer?.draftID == id {
                self.focusComposer()
                return
            }
            self.requestCloseComposer()
            guard self.composer == nil else { return }
            if !draft.isReply && !draft.isForward {
                self.send(.place(conversation))
            } else if conversation != draft.conversation {
                self.send(.openDraft(row: conversation, reading: draft.conversation))
            } else {
                self.send(self.pane.isActive ? .place(draft.conversation) : .open(draft.conversation))
            }
            let host: MailConversationID? = draft.isReply || draft.isForward ? draft.conversation : nil
            self.begin(.continuing(id), host: host, replyStyle: MailComposerModel.replyStyle(for: draft))
        }
    }
}

#endif
