import Foundation

@MainActor
enum MailSourceProbe {

    nonisolated static let everyMember: Set<String> = [
        "activate()", "setVisible(_:)",
        "accounts", "canCompose", "supportsScheduledSend", "supportsAccountSwitching", "observeAccounts(_:)", "observePlaces(_:)", "cachedFirstPage(_:)",
        "supportsSenderBlocking", "senderPolicyStatus(account:sender:)", "setSenderBlocked(_:account:sender:)",
        "syncLimit", "setSyncLimit(_:)", "conversationsBeyond(_:)",
        "observeList(_:limit:_:)", "observeConversation(_:_:)", "conversation(_:)", "cachedConversation(_:)", "body(_:)", "originalHTML(_:)",
        "resource(_:for:presentation:)", "suggestions(for:)", "people(matching:limit:)",
        "queryTokens(_:)", "decideLink(_:in:)", "draft(_:)", "status", "badges",
        "attachmentProgress(_:)", "storageUsed()",
        "apply(_:to:)", "undo(_:)", "retry(_:)", "discard(_:) receipt",
        "freshDraft(_:)", "newDraft(_:)", "save(_:)", "addAttachment(_:to:)", "removeAttachment(_:from:)",
        "makeEditable(_:)", "quoteAsText(in:)", "changeIdentity(of:to:)",
        "resource(_:forDraft:presentation:)", "discard(_:) draft", "send(_:_:)",
        "cancelSend(_:)", "retrySend(_:)", "resolveDraftQuestion(_:choice:)", "hasUnfinishedSends", "finishSends(within:)",
        "answer(_:_:)",
        "checkNow()", "askGmail(_:)", "wants(_:)", "onScreen(_:)", "fetchBody(_:)", "fetchAttachment(_:)",
        "showPictures(in:always:)", "pictureRules()",
        "removePictureRule(_:)",
        "requestPermission(account:)",
        "saveSplits(_:)", "createLabel(named:account:)", "unsubscribe(_:expected:)",
        "removeDownloadedMail(account:)", "reconsiderKeptMail(account:)",
        "observeEvents(_:)",
    ]

    nonisolated static let fallbackMembers: Set<String> = [
        "liveMailSource", "refreshNow()", "reportHTML(_:)", "body(_:onOpening:)", "addAttachment(_:to:basedOn:)", "removeAttachment(_:from:basedOn:)"
    ]

    static func defaultsReached(by source: MailSource) async -> Set<String> {
        MailNotYet.reset()
        await touchEveryMember(of: source)
        let reached = MailNotYet.reachedNames
        MailNotYet.reset()
        return reached
    }

    static func touchEveryMember(of source: MailSource) async {
        let account = "probe@example.com"
        let conversation = MailConversationID(account: account, thread: "probe-thread")
        let message = MailMessageID(account: account, message: "probe-message")
        let attachment = MailAttachmentID(message: message, part: "0")
        let draft = MailDraftID(raw: "probe-draft")
        let inbox = MailScope(place: .mailbox(.inbox))
        let search = MailScope(place: .search("probe"))
        let picture = URL(string: "https://example.com/probe.png")!
        let receipt = MailReceipt(sequence: 0, count: 0)

        source.activate()
        source.setVisible(false)
        _ = source.liveMailSource

        _ = source.accounts
        _ = source.canCompose
        _ = source.supportsScheduledSend
        _ = source.supportsAccountSwitching
        _ = source.supportsSenderBlocking
        _ = source.senderPolicyStatus(account: account, sender: "sender@example.com")
        try? await source.setSenderBlocked(false, account: account, sender: "sender@example.com")
        let observations = [
            source.observeAccounts { _ in },
            source.observePlaces { _ in },
            source.observeList(inbox, limit: MailTuning.firstPageRows) { _ in },
            source.observeConversation(conversation) { _ in },
            source.observeEvents { _ in },
        ]
        _ = source.cachedFirstPage(inbox)
        _ = await source.conversation(conversation)
        _ = await source.cachedConversation(conversation)
        _ = await source.body(message)
        _ = await source.body(message, onOpening: { _ in })
        _ = try? await source.originalHTML(message)
        _ = try? await source.reportHTML(message)
        _ = await source.resource(picture, for: message, presentation: .warming)
        _ = await source.suggestions(for: "probe")
        _ = await source.people(matching: "probe", limit: 1)
        _ = source.queryTokens("probe")
        _ = await source.decideLink(picture, in: message)
        _ = await source.draft(draft)
        _ = source.status
        _ = source.badges
        _ = source.attachmentProgress(attachment)
        _ = await source.storageUsed()

        source.apply(.read(true), to: .conversations([conversation]))
        source.undo(receipt)
        source.retry(receipt)
        source.discard(receipt)

        _ = await source.freshDraft(.new(account: account))
        let made = await source.newDraft(.new(account: account))
        source.save(made)
        _ = await source.addAttachment(URL(filePath: "/dev/null"), to: draft)
        source.removeAttachment("probe-attachment", from: draft)
        _ = await source.addAttachment(URL(filePath: "/dev/null"), to: draft, basedOn: "probe-version")
        source.removeAttachment("probe-attachment", from: draft, basedOn: "probe-version")
        _ = await source.makeEditable(draft)
        _ = await source.quoteAsText(in: draft)
        _ = await source.changeIdentity(of: draft, to: account)
        _ = await source.resource(picture, forDraft: draft, presentation: .warming)
        source.discard(MailDraftDiscard(viewed: made))
        source.send(draft, MailSendOptions(hold: nil, thenDone: false))
        _ = await source.cancelSend(draft)
        source.retrySend(draft)
        _ = try? await source.resolveDraftQuestion(draft, choice: .acknowledge)
        _ = source.hasUnfinishedSends
        await source.finishSends(within: 0)

        source.answer(MailQuestion.ID(raw: "probe-question"), .acknowledge)

        source.checkNow()
        _ = source.syncLimit
        source.setSyncLimit(.sixMonths)
        _ = await source.conversationsBeyond(.oneMonth)
        source.askGmail(search)
        source.wants([conversation])
        source.onScreen([conversation])
        source.fetchBody(message)
        source.fetchAttachment(attachment)
        source.showPictures(in: message, always: nil)
        _ = await source.pictureRules()
        source.removePictureRule(.domain("example.com"))

        _ = await source.requestPermission(account: account)
        source.saveSplits([])
        _ = source.createLabel(named: "probe", account: account)
        _ = await source.unsubscribe(conversation, expected: URL(string: "https://plan.example/unsubscribe")!)
        await source.removeDownloadedMail(account: account)
        source.reconsiderKeptMail(account: account)

        observations.forEach { $0.cancel() }
    }
}
