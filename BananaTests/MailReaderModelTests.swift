import XCTest
import Combine

@MainActor final class MailReaderModelTests: XCTestCase {
    func testReaderConvertsOnlyDatedTimesWithExplicitZones() throws {
        let iso = ISO8601DateFormatter()
        let sent = try XCTUnwrap(iso.date(from: "2026-11-25T13:12:00Z"))
        let phrase = "I could do a call after 3pm CT on Mon, Dec 21."
        let note = try XCTUnwrap(MailReaderTime.notes(in: phrase, sent: sent).first)
        XCTAssertEqual(note.date, iso.date(from: "2026-12-21T21:00:00Z"))
        XCTAssertEqual(phrase.prefix(note.end), "I could do a call after 3pm CT on Mon, Dec 21")
        let dated = "Dec 21, 2026 at 11:30pm UTC+05:30"
        XCTAssertEqual(MailReaderTime.notes(in: dated, sent: sent).first?.date, iso.date(from: "2026-12-21T18:00:00Z"))
        let localized = "Réunion — " + dated
        let localizedNote = try XCTUnwrap(MailReaderTime.notes(in: localized, sent: sent).first)
        XCTAssertEqual(localizedNote.date, iso.date(from: "2026-12-21T18:00:00Z"))
        XCTAssertEqual(localizedNote.end, localized.count)
        for ordinary in ["The team reviewed the calendar.", "Section 1200.", "Order 123456 arrived."] {
            XCTAssertTrue(MailReaderTime.notes(in: ordinary, sent: sent).isEmpty, ordinary)
        }
        for ambiguous in ["3pm on Mon, Dec 21", "3pm CT", "3pm CST on Mon, Dec 21",
                          "3pm CT on Fri, Dec 21", "Every week after 3pm CT on Mon, Dec 21",
                          "2:30am ET on March 8, 2026", "1:30am ET on November 1, 2026"] {
            XCTAssertTrue(MailReaderTime.notes(in: ambiguous, sent: sent).isEmpty, ambiguous)
        }
    }

    func testReaderAddressLinksCopyOnlyOneValidatedMailbox() throws {
        func mailbox(_ value: String) throws -> String? {
            MailAttributedText.mailbox(for: try XCTUnwrap(URL(string: value)))
        }
        XCTAssertEqual(try mailbox("mailto:Noor%2BWork@plan.example?subject=Review"), "Noor+Work@plan.example")
        XCTAssertNil(try mailbox("mailto:noor@plan.example,sam@plan.example"))
        XCTAssertNil(try mailbox("mailto:%0Anoor@plan.example"))
        XCTAssertNil(try mailbox("https://plan.example/?contact=noor@plan.example"))
        let text = MailAttributedText.make([.init(text: "Email Noor+Work@plan.example.", link: nil)], detectAddresses: true)
        XCTAssertEqual(text.runs.compactMap { $0.link.flatMap(MailAttributedText.mailbox(for:)) }, ["Noor+Work@plan.example"])
    }

    func testResizeKeepsTheMessageAtTheSameReadingFractionAndTheHeaderAtZero() {
        let first = MailMessageID(account: id.account, message: "first")
        let middle = MailMessageID(account: id.account, message: "middle")
        let frames = [first: CGRect(x: 0, y: 100, width: 320, height: 200),
                      middle: CGRect(x: 0, y: 300, width: 320, height: 900)]
        func mark(_ y: CGFloat) -> MailReadingPlace {
            MailReadingPlace(offset: y, viewport: 300, frames: frames)
        }
        XCTAssertNil(mark(0).message)
        XCTAssertEqual(mark(84).offset, 84)
        XCTAssertNil(mark(84).message)
        XCTAssertEqual(mark(100).message, first)
        XCTAssertEqual(mark(300).message, middle)
        XCTAssertEqual(mark(450).progress, 0.25)
        XCTAssertEqual(mark(600).progress, 0.5)
        XCTAssertEqual(mark(1050).progress, 1)
        XCTAssertNil(mark(1200).message)
    }

    func testLongThreadsKeepUnreadActiveAndUnsettledMessagesVisibleAndFindOlderText() async throws {
        let source = Source()
        let reader = MailReaderModel(id: id, source: source)
        var thread = conversation(body: .text)
        let base = thread.messages[0]
        thread.messages = (0..<12).map { index in
            let key = MailMessageID(account: id.account, message: "item-\(index)")
            return MailMessage(id: key, from: base.from, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil,
                               listName: nil, date: base.date.addingTimeInterval(Double(-index * 60)),
                               isUnread: index == 1, isMine: false, firstLine: "Update", body: .text,
                               attachments: [], delivery: nil, draft: nil)
        }
        thread.messages[2].delivery = .failed(.other)
        thread.messages[3].delivery = .sending
        thread.messages[4].delivery = .waitingForNetwork
        thread.messages[8].isSenderUnverified = true
        let target = thread.messages[5].id
        let hit = thread.messages[6].id
        source.values[hit] = .text(MailPlainText.text("Take the last ferry back"), quoteStartsAt: nil, notices: [])
        let quoted = thread.messages[7].id
        source.values[quoted] = .text(MailText(blocks: [
            MailTextBlock(kind: .paragraph, runs: [.init(text: "Approved")]),
            MailTextBlock(kind: .quote(depth: 1), runs: [.init(text: "Earlier itinerary")])
        ]), quoteStartsAt: 1, notices: [])
        source.onChange?(thread)
        await reader.waitForBodies()
        XCTAssertTrue(reader.isLongThread)
        let matches = await reader.find("LAST ferry")
        XCTAssertEqual(matches.ids, [hit])
        XCTAssertTrue(matches.quotes.isEmpty)
        let quotedMatches = await reader.find("itinerary")
        XCTAssertEqual(quotedMatches.ids, [quoted])
        XCTAssertEqual(quotedMatches.quotes, [quoted])
        XCTAssertTrue(matches.incomplete)
        XCTAssertEqual(matches.status(at: 0), "1 matching message · Downloaded text only")
        let multiple = MailReaderModel.Matches(ids: [hit, quoted])
        XCTAssertEqual(multiple.status(at: 1), "2 of 2 matching messages")
        XCTAssertEqual(MailReaderModel.Matches().status(at: 0), "No matches")
        for index in 0...6 {
            XCTAssertFalse(reader.canFold(reader.messages[index], replyingTo: target, match: hit))
        }
        XCTAssertFalse(reader.canFold(reader.messages[8], replyingTo: nil, match: nil))
        XCTAssertTrue(reader.canFold(reader.messages[5], replyingTo: nil, match: nil))
        reader.setExpanded(true, for: target)
        thread.messages[1].isUnread = false
        source.onChange?(thread)
        XCTAssertTrue(reader.expanded.contains(target))
        XCTAssertFalse(reader.canFold(reader.messages[1], replyingTo: nil, match: nil))
        thread.messages = Array(thread.messages.suffix(4))
        source.onChange?(thread)
        XCTAssertFalse(reader.isLongThread)
        XCTAssertFalse(reader.expanded.contains(target))
        XCTAssertTrue(reader.messages.allSatisfy { !reader.canFold($0, replyingTo: nil, match: nil) })
    }

    func testEachMessageTogglesBetweenItsOriginalAndSimplifiedLayoutInPlace() async {
        let designed = MailMessageID(account: id.account, message: "designed")
        let html = MailMessageID(account: id.account, message: "html")
        let plain = MailMessageID(account: id.account, message: "plain")
        let source = Source()
        source.values = [
            designed: .text(MailText(blocks: []), quoteStartsAt: nil, notices: [.shownAsText, .designedLayout]),
            html: .text(MailText(blocks: []), quoteStartsAt: nil, notices: [.shownAsText]),
            plain: text
        ]
        let reader = MailReaderModel(id: id, source: source)
        var thread = conversation(body: .text)
        let template = thread.messages[0]
        thread.messages = [designed, html, plain].map { messageID in
            MailMessage(id: messageID, from: template.from, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil,
                        listName: nil, date: template.date, isUnread: false, isMine: false, firstLine: "Preview",
                        body: .text, attachments: [], delivery: nil, draft: nil)
        }
        source.onChange?(thread)
        await reader.waitForBodies()

        XCTAssertEqual(reader.bodyLayout(designed), .original)
        XCTAssertEqual(reader.bodyLayout(html), .simplified)
        XCTAssertNil(reader.bodyLayout(plain), "a message with no HTML has no original to show")

        reader.toggleBodyLayout(html)
        XCTAssertEqual(reader.bodyLayout(html), .original)
        XCTAssertEqual(reader.bodyLayout(designed), .original, "one message's choice leaves the others alone")
        reader.toggleBodyLayout(html)
        XCTAssertEqual(reader.bodyLayout(html), .simplified, "the same control returns to the simplified layout")

        reader.toggleBodyLayout(designed)
        XCTAssertEqual(reader.bodyLayout(designed), .simplified)
        reader.toggleBodyLayout(plain)
        XCTAssertNil(reader.bodyLayout(plain))
        XCTAssertEqual(MailBodyLayout.preferred(for: .notOnDevice), nil)
    }

    func testQuoteFoldingKeepsFollowingContentAndOriginalIndices() {
        let blocks = [MailTextBlock(kind: .paragraph, runs: []),
                      MailTextBlock(kind: .quote(depth: 1), runs: []),
                      MailTextBlock(kind: .quote(depth: 2), runs: []),
                      MailTextBlock(kind: .paragraph, runs: [])]
        XCTAssertEqual(MailQuoteFolding.hiddenRange(in: blocks, from: 1, expanded: false), 1..<3)
        XCTAssertNil(MailQuoteFolding.hiddenRange(in: blocks, from: 1, expanded: true))
        for start in [nil, -1, 0, 3, 4] as [Int?] {
            XCTAssertNil(MailQuoteFolding.hiddenRange(in: blocks, from: start, expanded: false))
        }
    }

    func testOutgoingQuoteFoldsItsEntireTailRegardlessOfBlockStyle() {
        let blocks = [MailTextBlock(kind: .paragraph, runs: []),
                      MailTextBlock(kind: .paragraph, runs: []),
                      MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: [])]
        XCTAssertEqual(MailQuoteFolding.hiddenRange(in: blocks, from: 1, expanded: false, entireTail: true), 1..<3)
        XCTAssertNil(MailQuoteFolding.hiddenRange(in: blocks, from: 1, expanded: true, entireTail: true))
        XCTAssertNil(MailQuoteFolding.hiddenRange(in: blocks, from: 0, expanded: false, entireTail: true))
    }

    private final class Source: MailSource {
        var value = MailBody.notOnDevice
        var onChange: (@MainActor (MailConversation?) -> Void)?
        var reads = 0
        var fetched: [MailMessageID] = []
        var cached: MailConversation?
        var liveObservations = 0
        var blocking = false
        var blockStates: [(sender: String, state: MailSenderPolicyStatus?)] {
            handedOut.map { ($0.sender, $0.state) }
        }
        private final class HandedOut {
            let sender: String
            weak var state: MailSenderPolicyStatus?
            init(_ sender: String, _ state: MailSenderPolicyStatus) { self.sender = sender; self.state = state }
        }
        private var handedOut: [HandedOut] = []
        var supportsSenderBlocking: Bool { blocking }
        func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus {
            let state = MailSenderPolicyStatus()
            handedOut.append(HandedOut(sender, state))
            return state
        }

        func cachedConversation(_ id: MailConversationID) async -> MailConversation? { cached }
        func fetchBody(_ id: MailMessageID) { fetched.append(id) }
        var values: [MailMessageID: MailBody] = [:]
        var prefix: MailBody?
        func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody {
            if let prefix { await onOpening(prefix) }
            return await body(id)
        }
        var suspendMessage: MailMessageID?
        var suspendFirst = false
        var waiting: CheckedContinuation<MailBody, Never>?
        var began: (() -> Void)?
        func observeConversation(_ id: MailConversationID, _ change: @escaping @MainActor (MailConversation?) -> Void) -> MailObservation {
            liveObservations += 1
            onChange = change
            return MailObservation {}
        }
        func body(_ id: MailMessageID) async -> MailBody {
            reads += 1
            if (reads == 1 && suspendFirst) || suspendMessage == id {
                return await withCheckedContinuation { waiting = $0; began?() }
            }
            return values[id] ?? value
        }
    }
    private let id = MailConversationID(account: "a@example.com", thread: "thread")
    private var messageID: MailMessageID { MailMessageID(account: id.account, message: "message") }
    private var text: MailBody { .text(MailText(blocks: []), quoteStartsAt: nil, notices: []) }
    private func conversation(body: MailBodyState) -> MailConversation {
        let person = MailPerson(name: "Sender", address: "sender@example.com", isMe: false, isKnown: false, fromTheirMail: false)
        let message = MailMessage(id: messageID, from: person, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil,
            listName: nil, date: Date(timeIntervalSince1970: 0), isUnread: true, isMine: false, firstLine: "Preview",
            body: body, attachments: [], delivery: nil, draft: nil)
        return MailConversation(id: id, subject: "Subject", labels: [], inInbox: true, isStarred: false,
            isImportant: false, isMuted: false, snoozedUntil: nil, system: nil, messages: [message],
            invite: nil, unsubscribe: nil, draft: nil, newestIsMine: false, appliedThrough: 0)
    }
    func testPreparedReaderLoadsCachedContentAndStartsLiveObservationOnOpen() async {
        let source = Source()
        source.cached = conversation(body: .notOnDevice)
        let reader = MailReaderModel(id: id, source: source, prepareOnly: true)
        let prepared = expectation(description: "Cached conversation is ready")
        let title = reader.$title.filter { $0 == "Subject" }.prefix(1).sink { _ in prepared.fulfill() }
        await fulfillment(of: [prepared], timeout: 2)
        title.cancel()
        await reader.waitForBodies()

        XCTAssertEqual(source.liveObservations, 0)
        reader.revealBody(messageID)
        XCTAssertTrue(source.fetched.isEmpty)

        reader.startObserving()
        reader.startObserving()
        XCTAssertEqual(source.liveObservations, 1)
        reader.revealBody(messageID)
        XCTAssertEqual(source.fetched, [messageID])

        reader.stopObserving()
        reader.startObserving()
        XCTAssertEqual(source.liveObservations, 2)
    }

    func testAnOpenReaderHoldsTheBlockStateOfEveryTargetItsMenuOffers() async {
        let source = Source()
        source.blocking = true
        source.cached = conversation(body: .notOnDevice)
        let reader = MailReaderModel(id: id, source: source, prepareOnly: true)
        let prepared = expectation(description: "Cached conversation is ready")
        let title = reader.$title.filter { $0 == "Subject" }.prefix(1).sink { _ in prepared.fulfill() }
        await fulfillment(of: [prepared], timeout: 2)
        title.cancel()
        XCTAssertTrue(source.blockStates.isEmpty, "a conversation prepared out of sight asks for nothing")

        reader.startObserving()
        XCTAssertEqual(source.blockStates.map(\.sender), MailSenderPolicyTarget.orderedBlockTargets(for: "sender@example.com"))
        XCTAssertEqual(source.blockStates.count, 2)
        XCTAssertTrue(source.blockStates.allSatisfy { $0.state != nil }, "each state stays loaded for the menu while the reader is open")

        source.onChange?(conversation(body: .notOnDevice))
        XCTAssertEqual(source.blockStates.count, 2, "the same sender is not asked again")

        reader.stopObserving()
        XCTAssertTrue(source.blockStates.allSatisfy { $0.state == nil }, "a closed reader lets them go")
    }

    func testOutgoingAliasesAreExcludedFromSenderBlockingBeforeContactRecognition() {
        var message = conversation(body: .text).messages[0]
        message.isMine = true
        XCTAssertFalse(message.from.isMe)
        XCTAssertTrue(MailMessageDisplay(message).senderIsMe)
        message.isMine = false
        XCTAssertFalse(MailMessageDisplay(message).senderIsMe)
        message.from = MailPerson(name: "Noor", address: id.account, isMe: true, isKnown: true, fromTheirMail: false)
        XCTAssertTrue(MailMessageDisplay(message).senderIsMe)
    }

    func testAMessageCarriesBothItsFullAndItsShortDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 9, minute: 41))!
        var message = conversation(body: .text).messages[0]
        message.date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 9, minute: 12))!
        let display = MailMessageDisplay(message, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(display.shortDate, "Oct 5")
        XCTAssertTrue(display.date.contains("Mon") && display.date.contains("9:12"), display.date)
        message.date = calendar.date(from: DateComponents(year: 2025, month: 12, day: 2, hour: 9, minute: 12))!
        XCTAssertEqual(MailMessageDisplay(message, now: now, calendar: calendar, locale: locale).shortDate, "Dec 2, 2025")
        let given = MailMessageDisplay(message, now: now, calendar: calendar, locale: locale,
                                       formattedDate: "full", formattedDay: "short")
        XCTAssertEqual([given.date, given.shortDate], ["full", "short"])
    }

    func testBlankSenderNameFallsBackToAddress() {
        var message = conversation(body: .text).messages[0]
        for name in ["", "  \n "] {
            message.from.name = name
            XCTAssertEqual(MailMessageDisplay(message).sender, message.from.address)
            let row = MailRow(id: id, key: MailOrderKey(group: 0, sortKey: 0, tie: 0), date: message.date,
                people: [message.from], peopleTotal: 1, messageCount: 1, subject: "Subject", snippet: "",
                isUnread: false, isStarred: false, isImportant: false, hasAttachment: false, isInvitation: false,
                inInbox: true, isMuted: false, hasPendingChange: false, fromGmailSearch: false, labels: [], reason: nil)
            XCTAssertEqual(MailRowDisplay.who(for: row), message.from.address)
        }
        message.from.name = " Noor "
        XCTAssertEqual(MailMessageDisplay(message).sender, "Noor")
    }

    func testBodyImagesStayInTheBodyAndOnlyDocumentsAreListed() {
        var message = conversation(body: .text).messages[0]
        func file(_ part: String, bodyImage: Bool, mime: String = "image/jpeg",
                  mismatch: Bool = false, executable: Bool = false) -> MailAttachment {
            MailAttachment(id: MailAttachmentID(message: message.id, part: part), name: part + ".jpg",
                mimeType: mime, typeMismatch: mismatch, bytes: 100, localFile: nil,
                isBodyImage: bodyImage, isExecutable: executable)
        }
        message.attachments = [file("logo", bodyImage: true), file("photo", bodyImage: false),
                               file("document", bodyImage: false, mime: "application/pdf"),
                               file("mismatch", bodyImage: true, mismatch: true),
                               file("program", bodyImage: true, executable: true)]
        let display = MailMessageDisplay(message)
        XCTAssertEqual(display.files.map(\.id.part), ["photo", "document", "mismatch", "program"])
        XCTAssertEqual(display.attachments.count, 4)
        XCTAssertEqual(display.files.last?.isProgram, true)
        var thread = conversation(body: .text)
        thread.messages[0] = message
        XCTAssertEqual(MailConversationFacts(thread).attachments.map(\.id.part), ["photo", "document", "mismatch", "program"])
    }

    func testReportHTMLDispatchCanKeepRawMarkupSeparateFromTheSafeOriginal() async throws {
        final class ReportingSource: MailSource {
            func originalHTML(_ id: MailMessageID) async throws -> String? { "<p>safe</p>" }
            func reportHTML(_ id: MailMessageID) async throws -> String? { "<img src=\"cid:picture\">" }
        }
        let source: MailSource = ReportingSource()
        let raw = try await source.reportHTML(messageID)
        let original = try await source.originalHTML(messageID)
        XCTAssertEqual(raw, "<img src=\"cid:picture\">")
        XCTAssertEqual(original, "<p>safe</p>")
    }

    func testDownloadedBodyReplacesCachedPlaceholderWithoutReopening() async {
        let source = Source()
        let observed = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .notOnDevice))
        await observed.waitForBodies()
        XCTAssertEqual(observed.bodies[messageID], .notOnDevice)
        source.value = text
        source.onChange?(conversation(body: .text))
        await observed.waitForBodies()
        XCTAssertEqual(observed.bodies[messageID], text)
    }
    func testUnchangedReadyBodyIsReusedAndRemovedBodyIsEvicted() async {
        let source = Source(); source.value = text
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        XCTAssertEqual(source.reads, 1)
        var empty = conversation(body: .text); empty.messages = []
        source.onChange?(empty)
        XCTAssertTrue(reader.bodies.isEmpty)
    }

    func testLateOldReadCannotOverwriteNewBody() async {
        let source = Source(); source.suspendFirst = true
        let started = expectation(description: "First body read suspended")
        source.began = { started.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .notOnDevice))
        await fulfillment(of: [started], timeout: 2)
        source.value = text
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        source.waiting?.resume(returning: .notOnDevice); source.waiting = nil
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(reader.bodies[messageID], text)
    }
    func testAutosavedDraftStaysInTheComposerInsteadOfDuplicatingAMessageCard() async {
        let source = Source(); source.value = text
        let reader = MailReaderModel(id: id, source: source)
        var value = conversation(body: .text)
        let draftID = MailDraftID(raw: "reply-draft")
        let draftMessage = MailMessageID(account: id.account, message: "local-draft")
        var draft = MailMessage(id: draftMessage, from: value.messages[0].from, to: [], cc: [], bcc: [],
            replyTo: [], deliveredTo: nil, listName: nil, date: Date(timeIntervalSince1970: 1),
            isUnread: false, isMine: true, firstLine: "Work in progress", body: .text,
            attachments: [], delivery: nil, draft: draftID)
        value.messages.append(draft); value.draft = draftID
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [messageID])
        XCTAssertEqual(reader.conversation?.draft, draftID, "Closing the composer still offers Continue")
        XCTAssertNil(reader.bodies[draftMessage]); XCTAssertEqual(source.reads, 1)
        draft.draft = nil; draft.isUnsentDraft = true; value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [messageID])
        XCTAssertNil(reader.bodies[draftMessage]); XCTAssertEqual(source.reads, 1)
        draft.firstLine = "More typing"; value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [messageID])
        XCTAssertEqual(source.reads, 1, "Autosave must not fetch or render another copy of the draft")
        draft.delivery = .held(until: Date(timeIntervalSince1970: 10)); value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [draftMessage, messageID])
        XCTAssertEqual(reader.messages.first?.deliveryText, "Queued")
        draft.delivery = .waitingForNetwork; value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.first?.deliveryText, "Waiting for connection")
        draft.delivery = .failed(.other); value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.first?.deliveryText, "Not sent", "Failures remain visible for retry")
        draft.delivery = nil; value.messages[1] = draft
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [messageID], "Undo returns it to the composer/marker")
        XCTAssertNil(reader.bodies[draftMessage])
        draft.draft = nil; draft.isUnsentDraft = false; value.messages[1] = draft; value.draft = nil
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [draftMessage, messageID], "A sent message stays visible")
    }

    func testHiddenDraftDoesNotPromoteAnOlderVerificationCode() async {
        let source = Source()
        source.value = .text(MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Verification code: 042819")])]), quoteStartsAt: nil, notices: [])
        let reader = MailReaderModel(id: id, source: source)
        var value = conversation(body: .text)
        var draft = value.messages[0]
        draft = MailMessage(id: .init(account: id.account, message: "draft"), from: draft.from,
            to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil, listName: nil,
            date: Date(timeIntervalSince1970: 1), isUnread: false, isMine: true,
            firstLine: "Reply", body: .text, attachments: [], delivery: nil,
            draft: .init(raw: "draft"))
        draft.draft = nil; draft.isUnsentDraft = true; draft.isMine = false
        value.messages.append(draft)
        source.onChange?(value); await reader.waitForBodies()
        XCTAssertEqual(reader.messages.map(\.id), [messageID])
        XCTAssertNil(reader.verificationCode)
    }

    func testCodeUsesNewestIncomingMessageAndClearsForAnOutgoingReply() async {
        let source = Source()
        source.value = .text(MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Verification code: 042819")])]), quoteStartsAt: nil, notices: [])
        let reader = MailReaderModel(id: id, source: source)
        var incoming = conversation(body: .text)
        source.onChange?(incoming)
        await reader.waitForBodies()
        XCTAssertEqual(reader.verificationCode?.value, "042819")
        var reply = incoming.messages[0]
        reply = MailMessage(id: .init(account: id.account, message: "newer"), from: reply.from, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil, listName: nil, date: reply.date.addingTimeInterval(1), isUnread: false, isMine: true, firstLine: "Thanks", body: .text, attachments: [], delivery: nil, draft: nil)
        incoming.messages.append(reply)
        source.onChange?(incoming)
        XCTAssertNil(reader.verificationCode, "An older code disappears before the new body is read")
        await reader.waitForBodies()
        XCTAssertNil(reader.verificationCode)
    }
    func testNewIncomingReplyDoesNotPromoteTheOriginalSubjectsCode() async {
        let source = Source()
        source.value = text
        let reader = MailReaderModel(id: id, source: source)
        var value = conversation(body: .text)
        value.subject = "Verification code: 042819"
        source.onChange?(value)
        await reader.waitForBodies()
        XCTAssertEqual(reader.verificationCode?.value, "042819")
        let old = value.messages[0]
        value.messages.append(MailMessage(id: .init(account: id.account, message: "reply"), from: old.from, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil, listName: nil, date: old.date.addingTimeInterval(1), isUnread: true, isMine: false, firstLine: "Thanks", body: .text, attachments: [], delivery: nil, draft: nil))
        source.onChange?(value)
        XCTAssertNil(reader.verificationCode)
        await reader.waitForBodies()
        XCTAssertNil(reader.verificationCode)
    }

    func testNewestBodyAndCodeAppearBeforeOlderBodiesFinishLoading() async {
        let source = Source()
        let codeBody = MailBody.text(MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Verification code: 042819")])]), quoteStartsAt: nil, notices: [])
        source.values[messageID] = codeBody
        let oldID = MailMessageID(account: id.account, message: "older")
        source.suspendMessage = oldID
        let started = expectation(description: "older body read suspended")
        source.began = { started.fulfill() }
        var value = conversation(body: .text)
        let old = value.messages[0]
        value.messages.append(MailMessage(id: oldID, from: old.from, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil, listName: nil, date: old.date.addingTimeInterval(-1), isUnread: false, isMine: false, firstLine: "Older", body: .text, attachments: [], delivery: nil, draft: nil))
        let reader = MailReaderModel(id: id, source: source)
        let firstPublication = reader.$bodies.sink { bodies in
            if bodies[self.messageID] == codeBody {
                XCTAssertEqual(reader.verificationCode?.value, "042819", "The code above the opening paragraph must be ready with the text")
            }
        }
        defer { firstPublication.cancel() }
        source.onChange?(value)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(reader.verificationCode?.value, "042819", "Reading old history must not delay the top code")
        XCTAssertEqual(reader.bodies[messageID], codeBody)
        XCTAssertEqual(reader.styled[messageID]?.count, 1)
        XCTAssertNil(reader.bodies[oldID])
        source.waiting?.resume(returning: text); source.waiting = nil
        await reader.waitForBodies()
        XCTAssertEqual(reader.bodies[oldID], text)
        XCTAssertEqual(source.reads, 2)
    }

    func testReadableOpeningKeepsItsCodeAndLinksUntilTheCompleteReadReturns() async throws {
        let source = Source()
        let link = try XCTUnwrap(URL(string: "https://plan.example/details"))
        let paragraph = MailTextBlock(kind: .paragraph, runs: [.init(text: "Details", style: .bold, link: link)])
        var blocks = Array(repeating: paragraph, count: MailTuning.readerOpeningBlocks)
        blocks[0] = .init(kind: .paragraph, runs: [.init(text: "Verification code: 042819")])
        let prefix = MailBody.text(.init(blocks: blocks), quoteStartsAt: nil, notices: [])
        let full = MailBody.text(.init(blocks: blocks + [paragraph]), quoteStartsAt: nil, notices: [])
        source.prefix = prefix
        source.suspendFirst = true
        let began = expectation(description: "Waiting for the tail")
        source.began = { began.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await fulfillment(of: [began], timeout: 2)
        XCTAssertNil(reader.bodies[messageID])
        XCTAssertEqual(reader.displayedBody(messageID), prefix)
        XCTAssertEqual(reader.verificationCode?.value, "042819")
        let firstStyles = try XCTUnwrap(reader.styled[messageID]?[1] ?? nil)
        XCTAssertEqual(firstStyles.runs.first?.link, link)
        source.waiting?.resume(returning: full)
        await reader.waitForBodies()
        XCTAssertNil(reader.opening)
        XCTAssertEqual(reader.bodies[messageID], full)
        XCTAssertEqual(reader.styled[messageID]?[1], firstStyles)
        XCTAssertEqual(reader.verificationCode?.value, "042819")
    }

    func testHeaderRefreshKeepsReadableTextUntilItsOwnReadFinishes() async throws {
        let source = Source()
        func body(_ line: String) -> MailBody {
            .text(.init(blocks: [.init(kind: .paragraph, runs: [.init(text: line)])]), quoteStartsAt: nil, notices: [])
        }
        let old = body("Earlier paragraph"), new = body("Updated paragraph")
        source.prefix = old
        source.suspendMessage = messageID
        let first = expectation(description: "First tail pending"), second = expectation(description: "Next read pending")
        source.began = { first.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        var value = conversation(body: .text)
        source.onChange?(value)
        await fulfillment(of: [first], timeout: 2)
        let firstTail = try XCTUnwrap(source.waiting)
        source.prefix = nil
        source.began = { second.fulfill() }
        value.messages[0].isUnread.toggle()
        source.onChange?(value)
        await fulfillment(of: [second], timeout: 2)
        XCTAssertEqual(reader.displayedBody(messageID), old)
        XCTAssertNil(reader.bodies[messageID])
        firstTail.resume(returning: old)
        source.waiting?.resume(returning: new)
        await reader.waitForBodies()
        XCTAssertEqual(reader.displayedBody(messageID), new)
        let styled = try XCTUnwrap(reader.styled[messageID]?.first ?? nil)
        XCTAssertEqual(String(styled.characters), "Updated paragraph")
    }

    func testIncompleteOpeningIsRemovedWhenItsFullReadFails() async {
        let source = Source()
        source.prefix = text
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        XCTAssertNil(reader.opening)
        XCTAssertNil(reader.styled[messageID])
        XCTAssertEqual(reader.displayedBody(messageID), .notOnDevice)
    }

    func testOpeningAndExpensiveBlocksAreStyledBeforePublishingTheBody() async throws {
        let safe = URL(string: "https://plan.example/meeting")
        let plain = MailTextBlock(kind: .paragraph, runs: [.init(text: "Read the plan", style: .bold, link: safe)])
        var blocks = Array(repeating: plain, count: 65)
        blocks.append(.init(kind: .quote(depth: 1), runs: Array(repeating: plain.runs[0], count: 9)))
        blocks.append(.init(kind: .paragraph, runs: [.init(text: String(repeating: "é", count: 513))]))
        blocks.append(.init(kind: .paragraph, runs: [.init(text: "plain", link: URL(string: "file:///private"))]))
        let source = Source()
        let text = MailText(blocks: blocks)
        source.value = .text(text, quoteStartsAt: nil, notices: [])
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        let prepared = try XCTUnwrap(reader.styled[messageID])
        XCTAssertEqual(prepared.count, blocks.count)
        XCTAssertNotNil(prepared[63])
        XCTAssertNil(prepared[64])
        XCTAssertNotNil(prepared[65])
        XCTAssertNotNil(prepared[66])
        XCTAssertNil(prepared[67])
        let rendered = zip(prepared, blocks).map { ready, block in ready ?? MailAttributedText.make(block.runs) }
        XCTAssertEqual(rendered, MailAttributedText.blocks(text))
        XCTAssertEqual(rendered[64].runs.first?.link, safe)
        XCTAssertNil(rendered[67].runs.first?.link)
    }

    func testUnchangedHeadersReuseTheCodeAndChangedSubjectUsesTheCachedBody() async {
        let source = Source()
        source.value = .text(MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "042819")])]), quoteStartsAt: nil, notices: [])
        let reader = MailReaderModel(id: id, source: source)
        var value = conversation(body: .text)
        value.subject = "Your verification code"
        source.onChange?(value)
        await reader.waitForBodies()
        XCTAssertEqual(reader.verificationCode?.value, "042819")
        let reads = source.reads
        value.messages[0].isUnread = false
        source.onChange?(value)
        await reader.waitForBodies()
        XCTAssertEqual(reader.verificationCode?.value, "042819")
        XCTAssertEqual(source.reads, reads)
        value.subject = "Order receipt"
        source.onChange?(value)
        XCTAssertNil(reader.verificationCode)
        await reader.waitForBodies()
        XCTAssertNil(reader.verificationCode)
        XCTAssertEqual(source.reads, reads, "Changing the header must not re-read a ready body")
    }

    func testLateCodeCannotSurviveConversationRemoval() async {
        let source = Source(); source.suspendFirst = true
        let started = expectation(description: "code read suspended")
        source.began = { started.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await fulfillment(of: [started], timeout: 2)
        source.onChange?(nil)
        source.waiting?.resume(returning: .text(MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Verification code: 042819")])]), quoteStartsAt: nil, notices: []))
        source.waiting = nil
        await reader.waitForBodies()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(reader.verificationCode)
    }
    func testRemovedConversationClearsBodiesAndRejectsLateRead() async {
        let source = Source(); source.suspendFirst = true
        let started = expectation(description: "Body read suspended")
        source.began = { started.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await fulfillment(of: [started], timeout: 2)
        source.onChange?(nil)
        source.waiting?.resume(returning: text); source.waiting = nil
        await reader.waitForBodies()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(reader.conversation)
        XCTAssertTrue(reader.bodies.isEmpty)
    }
    func testVisibleMissingBodyFetchesOnceAndExplicitRetryStillWorks() async {
        let source = Source()
        let observed = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .notOnDevice))
        await observed.waitForBodies()
        XCTAssertTrue(source.fetched.isEmpty, "Offscreen messages do not start downloads")
        observed.revealBody(messageID)
        observed.revealBody(messageID)
        XCTAssertEqual(source.fetched, [messageID])
        observed.fetchBody(messageID)
        XCTAssertEqual(source.fetched, [messageID, messageID])
        source.value = text
        source.onChange?(conversation(body: .text))
        await observed.waitForBodies()
        XCTAssertEqual(observed.bodies[messageID], text)
    }
    func testVisibleReadyBodyDoesNotDownloadAgain() async {
        let source = Source(); source.value = text
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        reader.revealBody(messageID)
        XCTAssertTrue(source.fetched.isEmpty)
    }

    func testVisibleBeforeCacheReadFinishesStillFetchesMissingBody() async {
        let source = Source(); source.suspendFirst = true
        let began = expectation(description: "Cache read started")
        source.began = { began.fulfill() }
        let reader = MailReaderModel(id: id, source: source)
        source.onChange?(conversation(body: .text))
        await fulfillment(of: [began], timeout: 2)
        reader.revealBody(messageID)
        XCTAssertTrue(source.fetched.isEmpty)
        source.waiting?.resume(returning: .notOnDevice); source.waiting = nil
        await reader.waitForBodies()
        XCTAssertEqual(source.fetched, [messageID])
    }

    func testAConversationIsReadNewestFirst() {
        let person = MailPerson(name: "Sender", address: "sender@example.com", isMe: false, isKnown: false, fromTheirMail: false)
        func at(_ name: String, _ seconds: TimeInterval) -> MailMessage {
            MailMessage(id: MailMessageID(account: id.account, message: name), from: person, to: [], cc: [], bcc: [],
                replyTo: [], deliveredTo: nil, listName: nil, date: Date(timeIntervalSince1970: seconds), isUnread: false,
                isMine: false, firstLine: "", body: .text, attachments: [], delivery: nil, draft: nil)
        }
        let order = MailReadingOrder.newestFirst([at("a", 10), at("b", 30), at("c", 20), at("d", 30)])
        XCTAssertEqual(order.map(\.id.message), ["d", "b", "c", "a"])
        XCTAssertTrue(MailReadingOrder.newestFirst([]).isEmpty)
    }

    func testThreadStepsShowOnlyWhenThereIsAnotherMessageToStepTo() {
        XCTAssertNil(MailThreadSteps.position(focused: 0, messages: 0))
        XCTAssertNil(MailThreadSteps.position(focused: 0, messages: 1))
        let first = MailThreadSteps.position(focused: 0, messages: 3)
        XCTAssertEqual(first, .init(current: 0, count: 3))
        XCTAssertNil(first?.newer)
        XCTAssertEqual(first?.older, 1)
        let last = MailThreadSteps.position(focused: 9, messages: 3)
        XCTAssertEqual(last, .init(current: 2, count: 3))
        XCTAssertEqual(last?.newer, 1)
        XCTAssertNil(last?.older)
        XCTAssertEqual(MailThreadSteps.position(focused: -4, messages: 2)?.current, 0)
    }

    func testThreadStepsShareARowThatHasRoomAndNeverTakeTheirOwn() {
        XCTAssertEqual(MailThreadSteps.place(bottomBar: true, bottomRowCarriesPages: false), .replyRow)
        XCTAssertEqual(MailThreadSteps.place(bottomBar: true, bottomRowCarriesPages: true), .topRow)
        XCTAssertEqual(MailThreadSteps.place(bottomBar: false, bottomRowCarriesPages: false), .overPage)
        XCTAssertEqual(MailThreadSteps.place(bottomBar: false, bottomRowCarriesPages: true), .overPage)
    }

    func testRemoteLoadStateDrivesWaitingContentRetryAndNotFound() async {
        let source = Source()
        let reader = MailReaderModel(id: id, source: source)
        XCTAssertFalse(reader.isWaitingForContent, "Normal local open does not flash remote loading spinner")

        var retries = 0
        reader.setRemoteLoadState(.loading) { retries += 1 }
        XCTAssertTrue(reader.isWaitingForContent)
        source.onChange?(nil)
        XCTAssertFalse(reader.isLoading)
        XCTAssertTrue(reader.isWaitingForContent, "Keep spinner while on-demand fetch is in flight")

        let stubPerson = MailPerson(name: nil, address: "", isMe: false, isKnown: false, fromTheirMail: false)
        let stubMessage = MailMessage(id: messageID, from: stubPerson, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil,
            listName: nil, date: Date(timeIntervalSince1970: 0), isUnread: true, isMine: false, firstLine: "",
            body: .notOnDevice, attachments: [], delivery: nil, draft: nil)
        let stub = MailConversation(id: id, subject: "", labels: [], inInbox: true, isStarred: false,
            isImportant: false, isMuted: false, snoozedUntil: nil, system: nil, messages: [stubMessage],
            invite: nil, unsubscribe: nil, draft: nil, newestIsMine: false, appliedThrough: 0)
        source.onChange?(stub)
        await reader.waitForBodies()
        XCTAssertTrue(reader.isWaitingForContent, "Empty feed stub must wait for headers/body instead of flashing Unknown sender")

        reader.setRemoteLoadState(.failed)
        XCTAssertFalse(reader.isWaitingForContent)
        XCTAssertEqual(reader.remoteLoadState, .failed)
        reader.retryRemote()
        XCTAssertEqual(retries, 1)

        reader.setRemoteLoadState(.loading)
        source.value = text
        source.onChange?(conversation(body: .text))
        await reader.waitForBodies()
        XCTAssertEqual(reader.remoteLoadState, .idle)
        XCTAssertFalse(reader.isWaitingForContent)

        let missingReader = MailReaderModel(id: id, source: source)
        missingReader.setRemoteLoadState(.notFound)
        source.onChange?(nil)
        XCTAssertEqual(missingReader.remoteLoadState, .notFound)
        XCTAssertFalse(missingReader.isWaitingForContent)
    }
}
