#if !BANANA_PUBLIC
import Foundation
import Combine

enum MailReplyStyle: Equatable, Sendable {
    case reply, replyAll, forward
}

struct MailSendPresentation: Equatable, Sendable {
    let scheduled: Bool
    let offersArchive: Bool
    let archives: Bool

    var buttonTitle: String { scheduled ? MailScheduleCopy.schedule : "Send" }
    var actionTitle: String { archives ? "Send and archive" : buttonTitle }
}

struct PendingSend: Equatable, Sendable {
    var draft: MailDraftID
    var host: MailConversationID
}

extension MailSession {
    func resolveDraftQuestion(_ id: MailDraftID, choice: MailChoice) async {
        let editor = composer?.draftID == id ? composer : nil
        editor?.flush(); editor?.isResolving = true
        defer { editor?.isResolving = false }
        do {
            let replacement = try await source.resolveDraftQuestion(id, choice: choice)
            if choice == .useOther, let editor, composer === editor {
                if let replacement { editor.replaceAfterResolution(replacement) }
                else { navigation.setComposer(nil) }
            }
        } catch { showToast(MailToast(text: "Could not save this choice", action: nil)) }
    }

    static let undoHold: TimeInterval = 10

    var composer: MailComposerModel? { navigation.composer }

    func focusComposer(_ field: MailComposerModel.Field? = nil) {
        navigation.revealComposer()
        composer?.askForFocus(field)
    }

    func reply(_ style: MailReplyStyle, requestFocus: Bool = true) {
        if let id = model.open?.id ?? model.cursor, id.isWhatsApp {
            guard allowsChanges, style != .forward, requestFocus, composer == nil else { return }
            if model.open == nil && !pane.isActive { open(id) }
            whatsAppReplyTarget.send(id)
            return
        }
        guard allowsComposing else { explainComposingUnavailable(); return }
        if let composer {
            if !composer.isForeign { focusComposer(); return }
            requestCloseComposer()
            guard self.composer == nil else { return }
        }
        let target: MailConversationID
        if let open = model.open?.id {
            target = open
        } else if pane.isActive, let cursor = model.cursor {
            target = cursor
        } else {
            switch style {
            case .reply: send(.openAndReply(.reply))
            case .forward: send(.openAndReply(.forward))
            case .replyAll: break
            }
            return
        }
        beginReply(style, in: target, requestFocus: requestFocus)
    }

    func reply(_ style: MailReplyStyle, to message: MailMessageID, in conversation: MailConversationID) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        if let composer {
            if !composer.isForeign, composer.replyToMessage == message, composer.replyStyle == style {
                focusComposer()
                return
            }
            requestCloseComposer()
            guard self.composer == nil else { return }
        }
        beginReply(style, in: conversation, message: message)
    }

    private func beginReply(_ style: MailReplyStyle, in conversation: MailConversationID,
                            message: MailMessageID? = nil, requestFocus: Bool = true) {
        guard !conversation.isWhatsApp else { return }
        let start: MailComposeStart
        switch style {
        case .reply: start = .reply(conversation)
        case .replyAll: start = .replyAll(conversation)
        case .forward: start = .forward(conversation)
        }
        begin(start, requestFocus: requestFocus, replyToMessage: message)
    }

    func openOvernightReview(_ review: MailOvernightReview) async {
        guard let live = source.liveMailSource, allowsComposing else { explainComposingUnavailable(); return }
        guard composer == nil else {
            showToast(MailToast(text: "Finish or close your current draft first.", action: nil))
            return
        }
        let request = navigation.draftRequest
        let previous = openConversation
        let previousScope = scope
        let id = review.id
        guard MailHeaderStatus.scopedAccounts(from: live.accounts, scope: scope).contains(where: { $0.id == id.account }) else { return }
        do {
            guard try await live.isCurrentOvernightReview(review.record) else {
                live.overnightReviewChanges.send(nil)
                showToast(MailToast(text: "This reply is no longer waiting for review.", action: nil))
                return
            }
            guard !Task.isCancelled, navigation.draftRequest == request, composer == nil, allowsComposing,
                  openConversation == previous, scope == previousScope,
                  !pendingDraftDiscards.values.contains(where: { $0.conversation == id }) else { return }
            if scope.isWriting || scope.isDrafts { show(.inbox) }
            send(.openExternal(id))
            guard openConversation == id, composer == nil else { return }
            begin(.reply(id), requestFocus: false, replyToMessage: review.record.anchor)
            if composer != nil { PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightReviewOpened") }
        } catch is CancellationError {
            return
        } catch {
            showToast(MailToast(text: "Couldn’t open this reply. Try again.", action: nil))
        }
    }

    func submitOvernightAnswer(
        conversation: MailConversationID,
        anchor: MailMessageID,
        run: MailAIRun,
        record: MailOvernightRecord?,
        form: MailPickerForm
    ) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        guard composer == nil else {
            showToast(MailToast(text: "Finish or close your current draft first.", action: nil))
            return
        }
        guard form.canWrite else { return }
        navigation.pendingOvernightAnswer = MailPendingOvernightAnswer(
            conversation: conversation,
            anchor: anchor,
            run: run,
            record: record,
            task: form.instruction(),
            answersSummary: form.summary()
        )
        begin(.reply(conversation), requestFocus: false, replyToMessage: anchor)
        if composer == nil {
            navigation.pendingOvernightAnswer = nil
        }
    }

    func openOvernightReply(conversation: MailConversationID, anchor: MailMessageID) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        guard composer == nil else {
            showToast(MailToast(text: "Finish or close your current draft first.", action: nil))
            return
        }
        begin(.reply(conversation), requestFocus: true, replyToMessage: anchor)
    }

    func dismissOvernightOutcome(for conversation: MailConversationID) {
        guard let live = source.liveMailSource, let scope = live.draftContext else { return }
        Task {
            guard let found = await live.overnightOutcome(for: conversation) else {
                live.overnightReviewChanges.send([conversation])
                return
            }
            let record = MailOvernightRecord(
                scope: scope,
                conversation: conversation,
                anchor: found.anchor,
                payload: found.payload
            )
            do {
                _ = try await live.clearOvernightOutcome(matching: record)
                PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightDismissed")
            } catch {
                showToast(MailToast(text: "Couldn’t dismiss this overnight reply.", action: nil))
            }
        }
    }

    func compose(requestFocus: Bool = true) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        if composer != nil { focusComposer(); return }
        if pane.isActive, model.open != nil { send(.close) }
        if let kept = keptNewDraft {
            begin(.continuing(kept), requestFocus: requestFocus)
        } else {
            begin(.new, requestFocus: requestFocus)
        }
    }

    func compose(mailto link: MailtoLink, requestFocus: Bool = true) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        if composer != nil {
            requestCloseComposer()
            guard composer == nil else {
                showToast(MailToast(text: "Finish or close your current draft first.", action: nil))
                return
            }
        }
        if pane.isActive, model.open != nil { send(.close) }
        begin(.new, requestFocus: requestFocus, prefill: link)
    }

    func begin(_ start: MailComposeStart, requestFocus: Bool = true, replyToMessage: MailMessageID? = nil, from account: String? = nil, recipient: MailPerson? = nil, prefill: MailtoLink? = nil, host: MailConversationID? = nil, replyStyle: MailReplyStyle? = nil) {
        guard allowsComposing else { explainComposingUnavailable(); return }
        switch start {
        case .continuing(let id):
            guard !discardPending(id) else { return }
        case .reply(let id), .replyAll(let id), .forward(let id):
            guard !pendingDraftDiscards.values.contains(where: { $0.conversation == id }) else { return }
        case .new: break
        }
        let preferredAccount: String?
        switch scope.place {
        case .label(let account, _), .heldRemoval(let account): preferredAccount = account
        default: preferredAccount = scope.account
        }
        let composer = MailComposerModel(start: start, source: source, timers: timers, clock: clock,
                                         device: deviceName, requestFocus: requestFocus, preferredAccount: account ?? preferredAccount,
                                         replyToMessage: replyToMessage, host: host, replyStyle: replyStyle)
        var isNew = false
        switch start {
        case .new: isNew = true
        case .continuing(let id): isNew = id == keptNewDraft
        default: break
        }
        navigation.setComposer(composer, full: isNew)
        composer.load(recipient: recipient, prefill: prefill)
    }

    func prepareToOpen(_ conversation: MailConversationID) -> Bool {
        guard let composer, composer.host != conversation else { return true }
        guard prepareToLeaveComposer() else { return false }
        if composer.host == nil { closeComposer() }
        return true
    }

    func paneShows(_ id: MailConversationID?) {
        guard let id, let host = composer?.host, host != id, model.open == nil else { return }
        closeComposer()
    }

    func typing(_ key: MailKey, shift: Bool, typed: String?, into composer: MailComposerModel) -> Bool {
        switch key {
        case .escape:
            if !composer.consumeEscape() { requestCloseComposer() }
            return true
        case .character(let character):
            guard !composer.failed else { return true }
            let text = typed ?? (shift ? character.uppercased() : String(character))
            if Self.isWritable(text) { composer.typeAhead(text) }
        case .returnKey:
            guard !composer.failed else { return true }
            composer.typeAhead("\n")
        case .delete:
            guard !composer.failed else { return true }
            composer.typeAheadDelete()
        case .up, .down, .left, .right:
            break
        }
        if !composer.failed, !composer.awaitingFocus || navigation.dock?.isFolded == true { focusComposer() }
        return true
    }

    private static func isWritable(_ text: String) -> Bool {
        !text.isEmpty && !text.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) || (0xF700...0xF8FF).contains(scalar.value)
        }
    }

    func requestCloseComposer() {
        if prepareToLeaveComposer() { closeComposer() }
    }

    func prepareToLeaveComposer() -> Bool {
        guard let composer else { return true }
        guard !composer.isResolving, !composer.isDiscarding, !composer.isChoosingFiles else { return false }
        if !composer.files.pending.isEmpty {
            navigation.revealComposer()
            showToast(MailAttachmentText.attaching)
        } else if composer.needsDiscardConfirmation {
            navigation.revealComposer()
            composer.confirmingDiscard = true
        } else if !composer.typedAhead.isEmpty {
            focusComposer(composer.focusRequest?.field)
        } else if !composer.isReady, composer.hasContent {
            navigation.revealComposer()
            showToast(MailToast(text: "Opening draft", action: nil))
        } else if composer.isChangingIdentity {
            navigation.revealComposer()
            showToast(MailToast(text: "Updating sender", action: nil))
        } else if composer.editingLink {
            navigation.revealComposer()
            showToast(MailToast(text: "Finish editing the link first", action: nil))
        } else if composer.timePicker != nil {
            navigation.revealComposer()
            showToast(MailToast(text: "Choose a send time or cancel", action: nil))
        } else if composer.isReady, !composer.isEditingDisabled, let text = composer.unfinishedAddress() {
            showToast(MailToastText.notAnAddress(text))
            focusComposer(composer.problemField)
        } else {
            return true
        }
        return false
    }

    func closeComposer() {
        guard let composer else { return }
        navigation.setComposer(nil)
        switch composer.close() {
        case .kept(let id):
            if composer.host == nil {
                keptNewDraft = id
                showToast(MailToastText.draftKept)
            }
        case .dropped, .pending:
            if let id = composer.draftID, keptNewDraft == id { keptNewDraft = nil }
        }
    }

    struct PendingDraftDiscard {
        let entry: MailUndoEntry
        let draft: MailDraftID
        let conversation: MailConversationID
        let editor: MailComposerModel?
        let announce: Bool
    }

    func discardComposer() {
        guard let composer, composer.canDiscard else { return }
        if composer.failed, composer.draftID == nil {
            requestCloseComposer()
            return
        }
        guard let request = composer.beginDiscard() else { return }
        discard(request, editor: composer, announce: composer.hasContent)
    }

    func discardPending(_ id: MailDraftID) -> Bool {
        pendingDraftDiscards.values.contains { $0.draft == id }
    }

    func discardKept(_ viewed: MailDraft) {
        guard composer?.draftID != viewed.id, !discardPending(viewed.id) else { return }
        discard(MailDraftDiscard(viewed: viewed), editor: nil, announce: true)
    }

    private func discard(_ request: MailDraftDiscard, editor: MailComposerModel?, announce: Bool) {
        let receipt = source.discard(request)
        let entry = MailUndoEntry(kind: .discard(request.viewed.id), receipt: receipt, description: "Discarded draft",
                                  count: 1, scope: scope)
        let pending = PendingDraftDiscard(entry: entry, draft: request.viewed.id, conversation: request.viewed.conversation,
                                          editor: editor, announce: announce)
        if receipt.sequence != 0, receipt.count == nil {
            pendingDraftDiscards[receipt] = pending
        } else {
            finishDiscard(pending, saved: receipt.sequence != 0 && receipt.count == 1)
        }
    }

    func finishDiscard(_ pending: PendingDraftDiscard, saved: Bool) {
        pending.editor?.finishDiscard(saved: saved)
        guard saved else {
            showToast(MailToast(text: "Couldn’t discard. Reopen the draft to check it.", action: nil))
            return
        }
        if let editor = pending.editor {
            let nowMillis = Int64(clock().timeIntervalSince1970 * 1_000)
            if let event = editor.consumeVoiceDraftDiscarded(nowMillis: nowMillis) { recordVoiceFeedback(event) }
            if composer === editor { navigation.setComposer(nil) }
        }
        if case .discard(let id) = pending.entry.kind, keptNewDraft == id { keptNewDraft = nil }
        if pending.announce {
            undoStack.push(pending.entry, at: clock())
            showToast(MailToastText.draftDiscarded)
        }
    }

    func flushComposer() {
        composer?.flush()
    }

    @discardableResult
    func perform(_ chord: MailComposerChord) -> Bool {
        guard let composer, !composer.format.isPresentingSheet, !composer.isChoosingFiles else { return false }
        switch chord {
        case .send: sendComposer()
        case .sendAndDone: sendComposer(thenDone: true)
        case .discard: discardComposer()
        case .sendLater:
            if composer.isReady, composer.allowsScheduling {
                let wasFolded = navigation.dock?.isFolded == true
                navigation.revealComposer()
                if !wasFolded || composer.timePicker == nil { composer.toggleTimePicker() }
            }
        case .recipient(let field):
            navigation.revealComposer()
            guard !composer.editingLink, composer.timePicker == nil else { return true }
            composer.reveal(field)
        case .attach:
            guard !composer.isEditingDisabled, !composer.isResolving else { return true }
            navigation.revealComposer()
            if !composer.chords.perform(.attach) { composer.isChoosingFiles = true }
        case .listMove: return composer.chords.perform(chord)
        case .format, .paragraph, .pastePlain: composer.chords.perform(chord)
        }
        return true
    }

    func sendComposer(thenDone: Bool? = nil) {
        guard composer?.attachmentQuestion == nil else { return }
        sendComposer(thenDone: thenDone, confirmed: nil)
    }

    func confirmSendWithoutAttachment(_ question: MailComposerModel.AttachmentQuestion, in editor: MailComposerModel) {
        guard composer === editor else { return }
        editor.attachmentQuestion = nil
        sendComposer(thenDone: question.archive, confirmed: question)
    }

    private func sendComposer(thenDone: Bool?, confirmed: MailComposerModel.AttachmentQuestion?) {
        guard let composer, !composer.format.isPresentingSheet else { return }
        guard composer.canAttemptSend else {
            if !composer.files.pending.isEmpty {
                navigation.revealComposer()
                showToast(MailAttachmentText.attaching)
            } else if composer.timePicker != nil || composer.editingLink {
                navigation.revealComposer()
            } else if !composer.typedAhead.isEmpty {
                focusComposer(composer.focusRequest?.field)
            }
            return
        }
        if let problem = composer.sendProblem() {
            switch problem {
            case .nothing: showToast(MailToastText.nothingToSend)
            case .nobody: showToast(MailToastText.addSomeone)
            case .notAnAddress(let text): showToast(MailToastText.notAnAddress(text))
            case .attachmentsTooLarge: showToast(MailAttachmentText.tooLargeToSend)
            }
            focusComposer(composer.problemField)
            return
        }
        if composer.schedulePassed(now: clock()) {
            navigation.revealComposer()
            composer.clearSchedule()
            showToast(MailScheduleCopy.timePassed)
            return
        }
        let archives = sendWillArchive(composer, thenDone: thenDone)
        let question = composer.attachmentCheck(archive: archives)
        if let confirmed {
            guard confirmed == question else { return }
        } else if let question {
            navigation.revealComposer()
            composer.attachmentQuestion = question
            return
        }
        let host = composer.host
        guard let draft = composer.handOver() else { return }
        let nowMillis = Int64(clock().timeIntervalSince1970 * 1_000)
        if let event = composer.consumeVoiceDraftSent(finalBody: MailPlainText.string(draft.body), nowMillis: nowMillis) {
            recordVoiceFeedback(event)
        }
        navigation.setComposer(nil)
        source.save(draft)
        if keptNewDraft == draft.id { keptNewDraft = nil }
        if let at = draft.schedule?.at {
            scheduleSend(draft, at: at)
            return
        }

        if archives, let host {
            if model.rows.contains(where: { $0.id == host }) {
                pendingSend = PendingSend(draft: draft.id, host: host)
                send(.act(.sendAndDone, on: host))
                if pendingSend != nil {
                    pendingSend = nil
                    sendAlone(draft)
                }
                return
            }
            pendingSend = PendingSend(draft: draft.id, host: host)
            finishSendAndDone(MailUndoEntry(kind: .change(.sendAndDone, .done),
                receipt: .init(sequence: 0, count: nil), description: "Sent and archived",
                subjects: [draft.subject], count: 1, scope: Self.inbox))
            return
        }
        sendAlone(draft)
    }

    func sendPresentation(_ composer: MailComposerModel) -> MailSendPresentation {
        let available = sendWillArchive(composer, thenDone: true)
        return MailSendPresentation(scheduled: composer.schedule != nil, offersArchive: available,
                                    archives: available && navigation.archiveOnSend)
    }

    func sendWillArchive(_ composer: MailComposerModel, thenDone: Bool? = nil) -> Bool {
        guard composer.schedule == nil, thenDone ?? navigation.archiveOnSend, let host = composer.host else { return false }
        return canPerform(.sendAndDone, on: host)
    }

    func sendAlone(_ draft: MailDraft) {
        let receipt = source.send(draft.id, MailSendOptions(hold: nil, thenDone: false))
        guard receipt.sequence != 0, receipt.count != 0 else { return }
        let entry = MailUndoEntry(
            kind: .send(draft.id, holdEnds: clock().addingTimeInterval(Self.undoHold), doneSubject: nil),
            receipt: receipt, description: MailToastText.sentDescription,
            subjects: [draft.subject], count: 1, scope: scope)
        undoStack.push(entry, at: clock())
        trackDelivery(draft.id, receipt: receipt)
        showToast(Self.sendingToast(thenDone: false))
    }

    func finishSendAndDone(_ half: MailUndoEntry) {
        guard let pending = pendingSend else { return }
        pendingSend = nil
        let receipt = source.send(pending.draft, MailSendOptions(hold: nil, thenDone: true))
        guard receipt.sequence != 0, receipt.count != 0 else { return }
        var entry = half
        entry.receipt = receipt
        entry.kind = .send(pending.draft, holdEnds: clock().addingTimeInterval(Self.undoHold),
                           doneSubject: half.subjects.first)
        undoStack.push(entry, at: clock())
        trackDelivery(pending.draft, receipt: receipt)
        showToast(Self.sendingToast(thenDone: true))
        sentAndDone.send(pending.host)
    }

    func trackDelivery(_ draft: MailDraftID, receipt: MailReceipt) {
        if pendingDeliveryReceipts.count >= MailUndoStack.depth,
           let oldest = pendingDeliveryReceipts.min(by: { $0.value.sequence < $1.value.sequence })?.key {
            pendingDeliveryReceipts.removeValue(forKey: oldest)
            pendingDeliveryRetries.removeValue(forKey: oldest)
        }
        pendingDeliveryReceipts[draft] = receipt
    }

    private static func sendingToast(thenDone: Bool) -> MailToast {
        var toast = MailToastText.sending(thenDone: thenDone)
        toast.lasts = undoHold
        return toast
    }

    func cancelSend(_ entry: MailUndoEntry) {
        guard case .send(let draft, _, _) = entry.kind else { return }
        let request = navigation.advanceDraftRequest()
        cancelling = Task { @MainActor [weak self] in
            guard let self else { return }
            let succeeded = await self.source.cancelSend(draft)
            self.showToast(self.undoStack.outcome(cancelling: entry, succeeded: succeeded).toast)
            let reopen = self.navigation.draftRequest == request && self.composer == nil
            self.reverseDone(of: entry, restoreReading: reopen)
            if succeeded {
                self.pendingDeliveryReceipts.removeValue(forKey: draft)
                if reopen, self.composer == nil { self.begin(.continuing(draft)) }
            }
        }
    }

    func reverseDone(of entry: MailUndoEntry, restoreReading: Bool = true) {
        guard case .send(_, _, let done) = entry.kind, done != nil else { return }
        let restore = restoreReading && composer == nil
        if restore { switchTo(entry.scope) }
        let answer = source.undo(entry.receipt)
        if restore { run(model.handle(.restore(entry, through: answer.sequence))) }
    }

    func settle() async {
        await cancelling?.value
    }
}

#endif
