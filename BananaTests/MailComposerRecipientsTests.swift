#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailComposerRecipientsTests: XCTestCase {

    func testTemporaryWritingDirectionIsLocalToTheEditorAndLeavesMixedScriptTextIntact() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.body = "موعد الخميس\nThursday at 10:00."
        let draft = try XCTUnwrap(composer.currentDraft())
        let format = composer.format
        XCTAssertEqual(format.direction, .automatic)
        XCTAssertEqual(format.direction.layout(in: .rightToLeft), .rightToLeft)
        XCTAssertEqual(DS.Mail.composerControlDirection, .leftToRight)
        format.direction = .leftToRight
        XCTAssertEqual(format.direction.layout(in: .rightToLeft), .leftToRight)
        XCTAssertEqual(MailComposerFormat().direction, .automatic)
        format.direction = .rightToLeft
        XCTAssertEqual(format.direction.layout(in: .leftToRight), .rightToLeft)
        format.direction = .automatic
        XCTAssertEqual(format.direction.layout(in: .leftToRight), .leftToRight)
        XCTAssertEqual(composer.currentDraft()?.body, draft.body)
    }

    func testWritingSummaryRequiresSettledFamiliarRecipientsAndLeavesTheDraftIntact() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.focusLanded(on: .body)
        XCTAssertNil(composer.writingSummary(focused: .body))
        let known = MailFixtureConversations.sam
        composer.to = [known]
        composer.subject = "Thursday"
        composer.bcc = [MailPerson(name: nil, address: "copy@plan.example", isMe: false, isKnown: true, fromTheirMail: false)]
        let summary = try XCTUnwrap(composer.writingSummary(focused: .body))
        XCTAssertEqual(summary.counts, "Bcc 1")
        XCTAssertFalse(summary.spoken.contains("copy@"))
        XCTAssertEqual(composer.writingSummary(focused: nil), summary)
        XCTAssertNil(composer.writingSummary(focused: .subject))
        composer.askForFocus(.to)
        XCTAssertNil(composer.writingSummary(focused: .body))
        composer.focusLanded(on: .to)
        XCTAssertNil(composer.writingSummary(focused: nil))
        composer.focusLanded(on: .body)
        composer.bccText = "unfinished"
        XCTAssertNil(composer.writingSummary(focused: .body))
        composer.bccText = ""
        composer.cc = [MailPerson(name: nil, address: "other@plan.example", isMe: false, isKnown: false, fromTheirMail: false)]
        XCTAssertNil(composer.writingSummary(focused: .body))
        composer.cc = [MailPerson(name: nil, address: "other@plan.example", isMe: false, isKnown: true, fromTheirMail: true)]
        XCTAssertNil(composer.writingSummary(focused: .body))
        composer.cc = []
        composer.identityNotice = .sender
        XCTAssertNil(composer.writingSummary(focused: .body))
        composer.identityNotice = nil
        XCTAssertEqual(composer.writingSummary(focused: .body), summary)
        XCTAssertEqual(composer.subject, "Thursday")
        XCTAssertEqual(composer.to, [known])
        XCTAssertEqual(composer.bcc.first?.address, "copy@plan.example")
        let reply = await h.reply(to: "q3")
        reply.to = [known]
        XCTAssertNil(reply.writingSummary(focused: .body))
    }

    func testMatchKeepsOriginalSpellingAndCanSpanTheDomainBreak() throws {
        let name = "Équipe"
        let address = "office@plan.example"
        XCTAssertEqual(String(name[try XCTUnwrap(MailAddressLines.match(in: name, query: " equ "))]), "Équ")
        XCTAssertEqual(String(address[try XCTUnwrap(MailAddressLines.match(in: address, query: "CE@P"))]), "ce@p")
        XCTAssertNil(MailAddressLines.match(in: address, query: " "))
    }

    func testReturnCueFollowsKeyboardMovementAndResetsForNewInputAndAcceptance() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.ccText = "sa"
        await composer.waitForSuggestions()
        XCTAssertFalse(composer.navigatingSuggestions)
        composer.moveHighlight(by: 1)
        XCTAssertTrue(composer.navigatingSuggestions)
        composer.ccText = "sam"
        await composer.waitForSuggestions()
        XCTAssertFalse(composer.navigatingSuggestions)
        composer.moveHighlight(by: -1)
        let first = try XCTUnwrap(composer.suggestions.first)
        composer.acceptHighlightedOrCommit(.cc)
        XCTAssertEqual(composer.cc, [first])
        XCTAssertFalse(composer.navigatingSuggestions)
        XCTAssertTrue(composer.suggestions.isEmpty)
    }

    func testReplyAllSummarizesCopiesOnlyWhenTheAddressesAreSettled() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        let first = try XCTUnwrap(composer.to.first)
        let single = try XCTUnwrap(composer.recipientSummary(focused: .body))
        XCTAssertEqual(single.first, first)
        XCTAssertEqual(single.counts, "")
        XCTAssertEqual(single.spoken, "To \(first.address)")
        XCTAssertEqual(composer.hiddenCopies(summarized: true), [.cc, .bcc])
        XCTAssertNil(composer.recipientSummary(focused: .to))
        composer.askForFocus(.to)
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.focusLanded(on: .to)
        composer.focusLanded(on: .body)
        XCTAssertEqual(composer.recipientSummary(focused: .body), single)
        composer.ccText = "one@plan.example, two@plan.example, three@plan.example,"
        let previous = try XCTUnwrap(composer.currentDraft())
        let summary = try XCTUnwrap(composer.recipientSummary(focused: .body))
        XCTAssertEqual(summary.first, first)
        XCTAssertEqual(summary.counts, "Cc 3")
        XCTAssertEqual(summary.spoken, "To \(first.address), Cc 3")
        XCTAssertEqual(composer.hiddenRows, [.bcc])
        composer.revealCopies()
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.focusLanded(on: .bcc)
        XCTAssertNil(composer.recipientSummary(focused: .bcc))
        XCTAssertEqual(composer.recipientSummary(focused: .body), summary)
        let current = try XCTUnwrap(composer.currentDraft())
        XCTAssertEqual(current.to, previous.to)
        XCTAssertEqual(current.cc, previous.cc)
        XCTAssertEqual(current.bcc, previous.bcc)
        XCTAssertEqual(current.signature, previous.signature)
    }

    func testRecipientSummaryNeverConcealsUnfinishedInputOrMislabelsBlindCopies() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.bccText = "private@plan.example,"
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.toText = "one@plan.example, two@plan.example,"
        XCTAssertEqual(composer.hiddenRows, [.cc])
        composer.revealCopies()
        XCTAssertEqual(composer.focusRequest?.field, .cc)
        composer.focusLanded(on: .cc)
        composer.ccText = "three@plan.example,"
        let summary = try XCTUnwrap(composer.recipientSummary(focused: .body))
        XCTAssertEqual(summary.counts, "+1 · Cc 1 · Bcc 1")
        XCTAssertEqual(summary.spoken, "To one@plan.example, and 1 more, Cc 1, Bcc 1")
        XCTAssertFalse(summary.spoken.contains("private@"))
        for field in MailRecipientField.all {
            XCTAssertNil(composer.recipientSummary(focused: field.field))
            composer.setText("unfinished", of: field)
            XCTAssertNil(composer.recipientSummary(focused: .body))
            XCTAssertEqual(composer.sendProblem(), .notAnAddress("unfinished"))
            XCTAssertNil(composer.recipientSummary(focused: nil))
            composer.setText("", of: field)
            XCTAssertEqual(composer.recipientSummary(focused: .body), summary)
        }
    }

    func testRevealingCopiesFocusesOnlyAMissingField() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.revealCopies()
        XCTAssertEqual(composer.hiddenRows, [])
        XCTAssertEqual(composer.focusRequest?.field, .cc)
        composer.askForFocus(.body)
        let request = composer.focusRequest
        composer.revealCopies()
        XCTAssertEqual(composer.focusRequest, request)
    }

    func testEmptyCopyFieldsCanBeReopenedAfterReturningToTheSummary() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.toText = "one@plan.example, two@plan.example,"
        composer.revealCopies()
        composer.focusLanded(on: .cc)
        composer.focusLanded(on: .body)
        XCTAssertNotNil(composer.recipientSummary(focused: .body))
        XCTAssertTrue(composer.hiddenRows.isEmpty)
        XCTAssertEqual(composer.hiddenCopies(summarized: true), [.cc, .bcc])
        composer.revealCopies(summarized: true)
        XCTAssertEqual(composer.focusRequest?.field, .cc)
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.ccText = "third@plan.example,"
        XCTAssertTrue(composer.hiddenCopies(summarized: true).isEmpty)
    }

    func testLongRecipientListsRemainIntactAcrossFocusAndDraftChanges() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.toText = "first@plan.example, second@plan.example,"
        composer.ccText = (1...100).map { "person\($0)@plan.example," }.joined()
        composer.bccText = "blind@plan.example,"
        let previous = try XCTUnwrap(composer.currentDraft())
        XCTAssertEqual(previous.cc.count, 100)
        let summary = try XCTUnwrap(composer.recipientSummary(focused: nil))
        XCTAssertEqual(summary.counts, "+1 · Cc 100 · Bcc 1")
        composer.askForFocus(.to)
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.focusLanded(on: .to)
        XCTAssertNil(composer.recipientSummary(focused: .to))
        composer.isChoosingFrom = true
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.isChoosingFrom = false
        composer.isResolving = true
        XCTAssertNil(composer.recipientSummary(focused: .body))
        composer.isResolving = false
        XCTAssertEqual(composer.recipientSummary(focused: .body), summary)
        let current = try XCTUnwrap(composer.currentDraft())
        XCTAssertEqual(current.to, previous.to)
        XCTAssertEqual(current.cc, previous.cc)
        XCTAssertEqual(current.bcc, previous.bcc)
    }

    func testContactCardDraftUsesTheMessageAccountAndSelectedAddress() async throws {
        let harness = MailWriteHarness()
        let account = MailFixtureConversations.secondAccount
        let recipient = MailFixtureConversations.sam
        harness.session.begin(.new, from: account, recipient: recipient)
        let composer = try XCTUnwrap(harness.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.draft?.account, account)
        XCTAssertEqual(composer.to.map(\.address), [recipient.address])
        XCTAssertEqual(composer.focusRequest?.field, .subject)
    }

    func testCcAndBccAreHiddenUntilAskedFor() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        XCTAssertTrue(composer.shows(.to))
        XCTAssertFalse(composer.shows(.cc))
        XCTAssertFalse(composer.shows(.bcc))
        XCTAssertEqual(composer.hiddenRows, [.cc, .bcc], "the words at the end of the To row")

        composer.reveal(.cc)
        XCTAssertTrue(composer.shows(.cc))
        XCTAssertEqual(composer.hiddenRows, [.bcc])
        XCTAssertEqual(composer.focusRequest?.field, .cc, "the caret goes to the row asked for")

        composer.reveal(.bcc)
        XCTAssertEqual(composer.hiddenRows, [])
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
    }

    func testARowWithSomeoneInItIsShownWithoutBeingAskedFor() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        XCTAssertFalse(composer.shows(.cc))
        composer.cc = [MailFixtureConversations.jane]
        XCTAssertTrue(composer.shows(.cc))
        XCTAssertEqual(composer.hiddenRows, [.bcc])
    }

    func testEachRowCompletesAgainstThePeopleInTheMail() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.reveal(.cc)
        composer.reveal(.bcc)

        composer.ccText = "sa"
        await composer.waitForSuggestions()
        XCTAssertEqual(composer.suggestionField, .cc)
        XCTAssertEqual(composer.suggestions.first?.address, "sam@lee.example")
        composer.acceptHighlightedOrCommit(.cc)
        XCTAssertEqual(composer.cc.map(\.address), ["sam@lee.example"])
        XCTAssertEqual(composer.ccText, "")
        XCTAssertEqual(composer.suggestions, [])

        composer.bccText = "ja"
        await composer.waitForSuggestions()
        XCTAssertEqual(composer.suggestionField, .bcc)
        composer.accept(try XCTUnwrap(composer.suggestions.first), into: .bcc)
        XCTAssertEqual(composer.bcc.map(\.address), ["jane@parkdesign.example"])
        XCTAssertEqual(composer.to, [], "each row is its own")
    }

    func testReturnNeverCommitsASuggestionFromThePreviousQuery() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.toText = "sa"
        await composer.waitForSuggestions()
        XCTAssertFalse(composer.suggestions.isEmpty)
        composer.toText = "noor@plan.example"
        XCTAssertTrue(composer.suggestions.isEmpty)
        composer.acceptHighlightedOrCommit(.to)
        await composer.waitForSuggestions()
        XCTAssertEqual(composer.to.map(\.address), ["noor@plan.example"])
        XCTAssertTrue(composer.suggestions.isEmpty)
    }

    func testLeavingAnAddressFieldCancelsDelayedSearchResultsAndEscapeOnlyClosesSuggestions() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.toText = "sa"
        composer.focusLeft(.to, movingTo: .body)
        await composer.waitForSuggestions()
        XCTAssertTrue(composer.suggestions.isEmpty)
        composer.ccText = "ja"
        await composer.waitForSuggestions()
        XCTAssertFalse(composer.suggestions.isEmpty)
        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertTrue(h.composer === composer)
        XCTAssertTrue(composer.suggestions.isEmpty)
        XCTAssertEqual(composer.ccText, "ja")
    }

    func testPuttingAwayAnUnfinishedAddressReopensItInsteadOfSavingOnlyTheBody() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        composer.body = "Ready when you are."
        composer.bccText = "unfinished@"
        XCTAssertTrue(composer.requiresExplicitClose)
        h.session.dock(.minimize)
        h.session.dock(.dragEnded(translation: 80))
        XCTAssertTrue(h.composer === composer)
        XCTAssertEqual(h.session.navigation.dock?.mode, .docked)
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        XCTAssertEqual(composer.bccText, "unfinished@")
        XCTAssertEqual(h.toasts.last, MailToastText.notAnAddress("unfinished@"))
        composer.bccText = "noor@plan.example"
        h.session.requestCloseComposer()
        XCTAssertNil(h.composer)
    }

    func testSomeoneAlreadyInARowIsNotOfferedOrAddedAgain() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.cc = [MailFixtureConversations.sam]
        composer.toText = "sa"
        await composer.waitForSuggestions()
        XCTAssertFalse(composer.suggestions.contains { $0.address == "sam@lee.example" })

        composer.toText = ""
        composer.accept(MailFixtureConversations.sam, into: .to)
        XCTAssertEqual(composer.to, [], "he is in Cc already")
        XCTAssertEqual(composer.cc.map(\.address), ["sam@lee.example"])
    }

    func testAnAddressThatMatchesNobodyIsAcceptedAndShownByItsAddress() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.reveal(.bcc)
        composer.bccText = "Pat Quinn <pat@quinn.example>,"
        let pat = try XCTUnwrap(composer.bcc.first)
        XCTAssertEqual(pat.address, "pat@quinn.example")
        XCTAssertFalse(pat.isKnown, "he has not written to this address")
        XCTAssertEqual(pat.chipLabel, "pat@quinn.example", "shown by its address, so a look-alike cannot pass for a friend")
        XCTAssertEqual(composer.bccText, "")
    }

    func testSomethingThatIsNotAnAddressStaysAsTypedAndStopsTheSendInItsRow() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        composer.reveal(.cc)
        composer.ccText = "sam@"
        XCTAssertEqual(composer.sendProblem(), .notAnAddress("sam@"))
        XCTAssertEqual(composer.problemField, .cc, "focus goes to the row with the problem")
        XCTAssertEqual(composer.ccText, "sam@", "nothing is thrown away")
        h.session.sendComposer()
        XCTAssertEqual(h.toasts.last?.text, "\u{201C}sam@\u{201D} isn't an address.")
        XCTAssertEqual(composer.focusRequest?.field, .cc)
        XCTAssertNotNil(h.composer, "and nothing was sent")
    }

    func testAMessageToBccAloneCanBeSent() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.bcc = [MailFixtureConversations.jane]
        composer.body = "Hello"
        XCTAssertNil(composer.sendProblem())
    }

    func testRecipientArtworkFitsInsideSeparateEditAndRemoveTargets() {
        let target = DS.Mail.controlTarget
        let height = target - 2 * DS.Mail.recipientInset
        let removeWidth = target - DS.Mail.recipientRemoveInset
        XCTAssertEqual(height, 20)
        XCTAssertEqual(removeWidth, 18)
        XCTAssertGreaterThanOrEqual(DS.Mail.recipientTextPadding - DS.Mail.recipientInset, DS.Space.hair)
        XCTAssertGreaterThanOrEqual(target, DS.Row.iconTile)
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(target, 44)
        XCTAssertEqual(DS.Mail.recipientRowSpacing, 0)
        #endif
    }

    func testLongAddressesWrapInTheSharedColumnWhenAllTargetsFit() {
        for target: CGFloat in [28, 44] {
            for ideal: CGFloat in [120, 195, 360, 900] {
                let needed = MailRecipientRowFrames.inlineMinimum(ideal: ideal, typing: 120, target: target, gap: 4)
                XCTAssertEqual(needed, min(ideal, max(120, 4 * target + 4)))
                var columns = MailRecipientRowFrames.Columns()
                columns.include(label: 50, minimum: needed, copies: 44, gap: 4)
                XCTAssertFalse(columns.stacks(in: 326))
                XCTAssertTrue(columns.stacks(in: needed + 101))
            }
        }
    }

    func testCopyRevealFollowsTheLastVisibleFieldBeforeTheMissingCopy() async {
        let h = MailWriteHarness()
        let draft = await h.newMessage()
        XCTAssertEqual(draft.copyRevealRow, .to)
        draft.cc = [MailFixtureConversations.sam]
        XCTAssertEqual(draft.copyRevealRow, .cc)
        XCTAssertEqual(draft.hiddenRows, [.bcc])
        draft.bcc = [MailFixtureConversations.jane]
        XCTAssertNil(draft.copyRevealRow)
        draft.cc = []
        XCTAssertEqual(draft.copyRevealRow, .to)
        XCTAssertEqual(draft.hiddenRows, [.cc])
        draft.revealCopies()
        XCTAssertEqual(draft.focusRequest?.field, .cc)
        XCTAssertNil(draft.copyRevealRow)
        XCTAssertEqual(draft.bcc.map(\.address), [MailFixtureConversations.jane.address])
    }

    func testRowFitsTheWidestAddressAndTheFinalInsertionTarget() {
        for (widths, target, expected) in [([CGFloat](), 44, 44), ([163], 44, 211),
                                           ([190, 199, 173], 44, 221), ([234, 120], 44, 234),
                                           ([163, 183], 0, 183)] {
            let chips = widths.map { CGSize(width: $0, height: 44) }
            let minimum = MailRecipientRowFrames.readableWidth(chips: chips[...], typing: CGFloat(target), gap: 4)
            XCTAssertEqual(minimum, CGFloat(expected))
        }
    }

    func testAStoredDraftDoesNotDescribeBlindCopiesAsDirectRecipients() {
        let first = MailPerson(name: nil, address: "noor@plan.example", isMe: false, isKnown: false, fromTheirMail: false)
        XCTAssertNil(MailRecipientSummary.preview(to: [], cc: 0, bcc: 0))
        XCTAssertEqual(MailRecipientSummary.preview(to: [], cc: 0, bcc: 2), "Bcc 2")
        XCTAssertEqual(MailRecipientSummary.preview(to: [], cc: 1, bcc: 1), "Cc 1 · Bcc 1")
        XCTAssertEqual(MailRecipientSummary.preview(to: [first], cc: 0, bcc: 0), "To noor@plan.example")
        XCTAssertEqual(MailRecipientSummary.preview(to: [first, MailFixtureConversations.jane], cc: 3, bcc: 1),
                       "To noor@plan.example · +1 · Cc 3 · Bcc 1")
    }

    func testOversizedAddressCanWrapBesideTheTypingTargetWithoutMakingEitherButtonTooSmall() {
        for width in [CGFloat(88), 135, 136, 256, 326, 376, 704] {
            let limit = MailRecipientRowFrames.lastChipLimit(width: width, typing: 44, gap: 4)
            XCTAssertGreaterThanOrEqual(limit, 88)
            XCTAssertEqual(limit, width < 136 ? width : width - 48)
            XCTAssertEqual(MailRecipientRowFrames.lastChipLimit(width: width, typing: 0, gap: 4), width)
        }
    }

    func testTheWholeRecipientGroupSharesTheWidestLabelAndReflowsTogether() {
        let fields: [(CGFloat, CGFloat, CGFloat)] = [(64, 246, 44), (64, 240, 0), (76, 258, 0)]
        for order in [fields, Array(fields.reversed())] {
            var columns = MailRecipientRowFrames.Columns()
            for (label, entry, copies) in order {
                columns.include(label: label, minimum: entry, copies: copies, gap: 4)
            }
            XCTAssertEqual(columns.label, 76)
            XCTAssertFalse(columns.stacks(in: nil))
            XCTAssertFalse(columns.stacks(in: .infinity))
            for width in [CGFloat(256), 326, 373.5, 374, 376, 704] {
                let frames = fields.map { _, entry, copies in
                    MailRecipientRowFrames(width: width, label: CGSize(width: columns.label, height: 44),
                                           copies: CGSize(width: copies, height: copies), minimum: entry,
                                           target: 44, gap: 4, stacked: columns.stacks(in: width)) { available in
                        CGSize(width: available ?? entry, height: 44)
                    }
                }
                XCTAssertEqual(Set(frames.map(\.entry.minX)), [width < 374 ? 0 : 80])
                for (frame, field) in zip(frames, fields) {
                    XCTAssertGreaterThanOrEqual(frame.entry.width, min(width, field.1))
                    XCTAssertTrue(frame.entry.intersection(frame.copies).isEmpty)
                }
            }
        }
    }

    func testAddressKeepsItsOwnLineUntilItAndTheEntryBothFit() {
        let widths = [CGSize(width: 163, height: 44)]
        let needed = MailRecipientRowFrames.readableWidth(chips: widths[...], typing: 44, gap: 4)
        for width in [CGFloat(256), 326, 353, 354, 376] {
            let row = MailRecipientRowFrames(width: width, label: CGSize(width: 83, height: 44),
                                             copies: CGSize(width: 44, height: 44), minimum: needed,
                                             target: 44, gap: 8, stacked: false) { _ in
                CGSize(width: needed, height: 44)
            }
            XCTAssertGreaterThanOrEqual(row.entry.width, needed)
            XCTAssertEqual(row.size.height, width < 354 ? 88 : 44)
            XCTAssertEqual(row.entry.minX, width < 354 ? 0 : 91)
        }
    }

    func testRecipientLayoutReflowsBeforeTheAddressLosesItsSpace() {
        for width in [CGFloat(236), 256, 296, 311, 326, 376, 704, 1024] {
            for trailing in [CGFloat(0), 55, 84, 160] {
                for large in [false, true] {
                    let label = CGSize(width: large ? 164 : 82, height: 44)
                    let copies = CGSize(width: trailing, height: trailing == 0 ? 0 : 44)
                    let row = MailRecipientRowFrames(width: width, label: label, copies: copies, minimum: 180,
                                                     target: 44, gap: 8, stacked: large) { proposed in
                        CGSize(width: proposed ?? 420, height: 140)
                    }
                    XCTAssertEqual(row.size.width, width)
                    XCTAssertGreaterThanOrEqual(row.entry.width, 180)
                    XCTAssertEqual(row.entry.height, 140)
                    XCTAssertEqual(row.entry.maxY, row.size.height)
                    XCTAssertTrue(row.label.intersection(row.entry).isEmpty)
                    if trailing > 0 {
                        XCTAssertEqual(row.copies.maxX, width)
                        XCTAssertTrue(row.label.intersection(row.copies).isEmpty)
                        XCTAssertTrue(row.copies.intersection(row.entry).isEmpty)
                    }
                    if large || width < 180 + label.width + 8 + (trailing == 0 ? 0 : trailing + 8) {
                        XCTAssertEqual(row.entry.width, width)
                        XCTAssertGreaterThanOrEqual(row.entry.minY, row.label.maxY)
                    } else {
                        XCTAssertEqual(row.entry.minY, 0)
                        XCTAssertEqual(row.entry.minX, row.label.maxX + 8)
                    }
                }
            }
        }
    }

    func testLineBreakIsOnlyForDisplayAndKeepsTheDomainTogether() {
        let value = "opportunities.international.team+work@plan.example"
        let person = MailPerson(name: nil, address: value, isMe: false, isKnown: false, fromTheirMail: false)
        XCTAssertEqual(person.chipLines.wrappingAddress, "opportunities.international.team+work\u{200B}@plan.example")
        XCTAssertEqual(person.chipLabel, value)
        XCTAssertEqual(person.address, value)
        XCTAssertEqual(person.chipLines.spoken, value)
        let named = MailAddressLines(name: "Noor Haddad", address: value)
        XCTAssertEqual(named.primary, "Noor Haddad")
        XCTAssertEqual(named.detail, value)
        XCTAssertEqual(named.spoken, "Noor Haddad, " + value)
    }

    func testAddressRowsNeverRepeatAnAddressOrHideItBehindAName() {
        let address = "noor@plan.example"
        for name in [nil, "", "  ", address, " NOOR@PLAN.EXAMPLE "] {
            let label = MailAddressLines(name: name, address: address)
            XCTAssertEqual(label.primary, address)
            XCTAssertNil(label.detail)
            XCTAssertEqual(label.spoken, address)
        }
        let named = MailAddressLines(name: "  Noor Haddad ", address: address)
        XCTAssertEqual(named.primary, "Noor Haddad")
        XCTAssertEqual(named.detail, address)
        XCTAssertEqual(named.spoken, "Noor Haddad, noor@plan.example")
        let inferred = MailAddressLines(name: "Noor", address: address, fromTheirMail: true)
        XCTAssertEqual(inferred.primary, address)
        XCTAssertEqual(inferred.detail, "from their mail")
    }

    func testEditingAChipPreservesAnythingBeingTypedNextToIt() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        let person = MailFixtureConversations.jane
        for field in MailRecipientField.all {
            composer.accept(person, into: field)
            composer.setText("unfinished@", of: field)
            composer.edit(person)
            XCTAssertEqual(composer.text(of: field), "unfinished@")
            XCTAssertEqual(composer.people(in: field), [person])
            XCTAssertEqual(composer.focusRequest?.field, field.field)
            let second = "\(field.label.lowercased())@plan.example"
            composer.setText(second, of: field)
            composer.edit(person)
            XCTAssertEqual(composer.text(of: field), person.address)
            XCTAssertEqual(composer.people(in: field).map(\.address), [second])
            composer.setText("", of: field)
        }
    }

    func testAChipCanBeEditedMovedAndRemoved() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        let sam = try XCTUnwrap(composer.to.first)

        composer.move(sam, to: .bcc)
        XCTAssertEqual(composer.to, [])
        XCTAssertEqual(composer.bcc.map(\.address), ["sam@lee.example"])
        XCTAssertTrue(composer.shows(.bcc))

        composer.edit(sam)
        XCTAssertEqual(composer.bcc, [], "the chip is text again")
        XCTAssertEqual(composer.bccText, "sam@lee.example")
        XCTAssertEqual(composer.focusRequest?.field, .bcc)

        composer.bccText = "sam@lee.example,"
        XCTAssertEqual(composer.bcc.map(\.address), ["sam@lee.example"], "and a chip again")

        composer.removeLastRecipient(from: .bcc)
        XCTAssertEqual(composer.bcc, [])
        composer.cc = [MailFixtureConversations.jane]
        composer.remove(MailFixtureConversations.jane)
        XCTAssertEqual(composer.cc, [])
    }

    func testCcAndBccAreKeptWithTheDraftAndGoOutWithTheMessage() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        let draft = try XCTUnwrap(composer.draftID)
        composer.cc = [MailFixtureConversations.jane]
        composer.bcc = [MailFixtureConversations.ana]
        composer.body = "Looping you both in."
        composer.flush()
        let kept = await h.source.draft(draft)
        XCTAssertEqual(kept?.cc.map(\.address), ["jane@parkdesign.example"])
        XCTAssertEqual(kept?.bcc.map(\.address), ["ana@northwind.example"])

        h.session.sendComposer()
        let sent = try await h.lastMessage("q3")
        XCTAssertEqual(sent.cc.map(\.address), ["jane@parkdesign.example"])
        XCTAssertEqual(sent.bcc.map(\.address), ["ana@northwind.example"])
    }

    func testAComposerWithOnlyABccIsContentAndIsKept() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        XCTAssertFalse(composer.hasContent)
        composer.bcc = [MailFixtureConversations.jane]
        XCTAssertTrue(composer.hasContent, "he chose someone")
    }

    func testKeysTypedBeforeTheCaretLandInTheCcFieldAndTriggerNoCommand() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        let inbox = h.session.model.rows.map(\.id)
        composer.reveal(.cc)

        for key: Character in ["s", "a", "e"] { h.press(key) }
        XCTAssertEqual(composer.typedAhead, "sae")
        XCTAssertEqual(h.session.model.rows.map(\.id), inbox, "nothing was marked Done")
        XCTAssertTrue(h.session.undoStack.isEmpty)

        composer.focusLanded(on: .cc)
        XCTAssertEqual(composer.ccText, "sae", "in order, in the field the caret landed in")
        XCTAssertEqual(composer.toText, "")
        XCTAssertEqual(composer.typedAhead, "")
    }

    func testKeysTypedOnTheWayToBccLandInBcc() async {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        composer.reveal(.bcc)
        h.press("j")
        composer.focusLanded(on: .bcc)
        XCTAssertEqual(composer.bccText, "j")
    }

    func testEditingAChipPreservesRecipientInDraftAndRestoresChipOnFocusLeave() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        let original = try XCTUnwrap(composer.to.first)

        composer.edit(original)
        XCTAssertTrue(composer.to.isEmpty)
        XCTAssertEqual(composer.toText, original.address)
        XCTAssertEqual(composer.currentDraft()?.to, [original],
                       "autosave still keeps the edited recipient")

        composer.focusLeft(.to, movingTo: .body)
        XCTAssertEqual(composer.to, [original], "leaving the field restores the chip and its metadata")
        XCTAssertEqual(composer.toText, "")

        composer.toText = String(MailFixtureConversations.jane.address.prefix(4))
        await composer.waitForSuggestions()
        let expectedSuggestions = composer.suggestions
        XCTAssertFalse(expectedSuggestions.isEmpty)
        composer.focusLeft(.to, movingTo: nil)
        XCTAssertEqual(composer.suggestions, expectedSuggestions,
                       "losing focus while clicking a suggestion keeps the popup open")
    }

    func testClosingOrFlushingCommitsTypedRecipientsSoReopeningShowsThem() async throws {
        let h = MailWriteHarness()
        let composer = await h.newMessage()
        let id = try XCTUnwrap(composer.draftID)
        composer.toText = MailFixtureConversations.jane.address
        composer.body = "See attached schedule."
        h.session.closeComposer()

        h.session.begin(.continuing(id), requestFocus: false)
        let reopened = try XCTUnwrap(h.composer)
        await reopened.waitForDraft()
        XCTAssertEqual(reopened.to.map(\.address), [MailFixtureConversations.jane.address])
    }

    func testContinuingAReplyDraftSetsHostAndStyleBeforeLoadCompletes() async throws {
        let h = MailWriteHarness()
        let first = await h.reply(to: "q3")
        let draftID = try XCTUnwrap(first.draftID)
        let hostID = try XCTUnwrap(first.host)
        let expectedRecipients = first.to.map(\.address)
        first.body = "On it."
        h.session.closeComposer()

        h.session.begin(.continuing(draftID), requestFocus: false, host: hostID, replyStyle: .reply)
        let continuing = try XCTUnwrap(h.composer)
        XCTAssertEqual(continuing.host, hostID)
        XCTAssertEqual(continuing.answers, hostID)
        XCTAssertEqual(continuing.replyStyle, .reply)
        XCTAssertEqual(continuing.title, "Reply")

        await continuing.waitForDraft()
        XCTAssertEqual(continuing.to.map(\.address), expectedRecipients)
    }
}
#endif
