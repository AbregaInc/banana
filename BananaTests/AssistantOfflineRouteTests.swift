import XCTest

final class AssistantOfflineRouteTests: XCTestCase {
    private typealias Entry = AssistantOfflineLedger.Entry

    private func defaults() -> UserDefaults {
        let name = "AssistantOfflineRouteTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testARequestIsSentNormallyUnlessItNeedsAMacThatIsAway() {
        for remembered in [nil, AssistantOfflineChoice.answerOnDevice, .sendWhenMacIsBack] {
            XCTAssertEqual(AssistantRoute.resolve(selectionUsesMac: false, macReachable: false, remembered: remembered), .send)
            XCTAssertEqual(AssistantRoute.resolve(selectionUsesMac: false, macReachable: true, remembered: remembered), .send)
            XCTAssertEqual(AssistantRoute.resolve(selectionUsesMac: true, macReachable: true, remembered: remembered), .send)
            XCTAssertTrue(AssistantRoute.resolve(selectionUsesMac: true, macReachable: false, remembered: remembered).offersChoice)
        }
        XCTAssertFalse(AssistantRoute.send.offersChoice)
        XCTAssertEqual(AssistantRoute.send.choices, [])
        XCTAssertNil(AssistantRoute.send.primary)
        XCTAssertNil(AssistantRoute.send.returnKeyChoice)
    }

    func testTheSelectionUsesTheMacOnlyWhenPairedAndNotKeptOnTheDevice() {
        XCTAssertTrue(AssistantRoute.selectionUsesMac(isPaired: true, isDiagnostic: false, keptOnDevice: false))
        XCTAssertFalse(AssistantRoute.selectionUsesMac(isPaired: false, isDiagnostic: false, keptOnDevice: false))
        XCTAssertFalse(AssistantRoute.selectionUsesMac(isPaired: true, isDiagnostic: true, keptOnDevice: false))
        XCTAssertFalse(AssistantRoute.selectionUsesMac(isPaired: true, isDiagnostic: false, keptOnDevice: true))
    }

    func testTheFirstOfferLeadsWithAnAnswerNowAndWaitsForATap() {
        let route = AssistantRoute.resolve(selectionUsesMac: true, macReachable: false, remembered: nil)
        XCTAssertEqual(route, .offer(primary: .answerOnDevice, remembered: false))
        XCTAssertEqual(route.choices, [.answerOnDevice, .sendWhenMacIsBack])
        XCTAssertEqual(route.primary, .answerOnDevice)
        XCTAssertNil(route.returnKeyChoice, "nothing is chosen for the person before they have chosen once")
    }

    func testTheRememberedChoiceLeadsAndTheOtherStaysOffered() {
        for choice in AssistantOfflineChoice.allCases {
            let route = AssistantRoute.resolve(selectionUsesMac: true, macReachable: false, remembered: choice)
            XCTAssertEqual(route, .offer(primary: choice, remembered: true))
            XCTAssertEqual(route.choices, [choice, choice.other])
            XCTAssertEqual(route.returnKeyChoice, choice)
            XCTAssertNotEqual(choice.other, choice)
            XCTAssertEqual(choice.other.other, choice)
        }
    }

    func testTheChoiceIsRememberedInDefaults() {
        let store = defaults()
        XCTAssertNil(AssistantOfflineChoice.remembered(in: store))
        AssistantOfflineChoice.sendWhenMacIsBack.remember(in: store)
        XCTAssertEqual(AssistantOfflineChoice.remembered(in: store), .sendWhenMacIsBack)
        AssistantOfflineChoice.answerOnDevice.remember(in: store)
        XCTAssertEqual(AssistantOfflineChoice.remembered(in: store), .answerOnDevice)
        XCTAssertNil(AssistantOfflineChoice.remembered(in: store, key: "another.key"))
        store.set("somethingElse", forKey: AssistantOfflineChoice.defaultsKey)
        XCTAssertNil(AssistantOfflineChoice.remembered(in: store))
    }

    func testCopyNamesTheDeviceInHand() {
        XCTAssertEqual(AssistantOfflineChoice.answerOnDevice.title(deviceName: "iPhone"), "Answer on this phone")
        XCTAssertEqual(AssistantOfflineChoice.answerOnDevice.title(deviceName: "iPad"), "Answer on this iPad")
        XCTAssertEqual(AssistantOfflineChoice.sendWhenMacIsBack.title(deviceName: "iPhone"), "Send when Mac is back")
        XCTAssertEqual(AssistantOfflineCopy.answered(deviceName: "iPhone"), "Answered on this phone")
        XCTAssertEqual(AssistantOfflineCopy.answered(deviceName: "iPad"), "Answered on this iPad")
        XCTAssertEqual(AssistantOfflineCopy.waiting, "Waiting for Mac")
        XCTAssertEqual(AssistantOfflineCopy.redo, "Redo on Mac")
        XCTAssertEqual(AssistantOfflineCopy.unavailable, "Mac unavailable")
        XCTAssertNotEqual(AssistantOfflineChoice.answerOnDevice.identifier, AssistantOfflineChoice.sendWhenMacIsBack.identifier)
    }

    func testAnAnswerFromThisDeviceOffersARedoOnlyWhileTheMacAnswers() {
        let answer = AssistantOfflineLedger.PhoneAnswer(id: "a", conversation: "1", text: "How many times have I met Noor?")
        XCTAssertEqual(AssistantPhoneAnswerFollowUp.of(answer, macReachable: true), .redoOnMac)
        XCTAssertEqual(AssistantPhoneAnswerFollowUp.of(answer, macReachable: false), .macUnavailable)
        var redone = answer
        redone.redone = true
        XCTAssertEqual(AssistantPhoneAnswerFollowUp.of(redone, macReachable: true), .none)
        XCTAssertEqual(AssistantPhoneAnswerFollowUp.of(redone, macReachable: false), .none)
    }

    func testRequestsQueueInOrderPerConversation() {
        var ledger = AssistantOfflineLedger()
        XCTAssertTrue(ledger.isEmpty)
        XCTAssertNotNil(ledger.enqueue(id: "a", conversation: "1", text: "  First  "))
        XCTAssertNotNil(ledger.enqueue(id: "b", conversation: "2", text: "Second"))
        XCTAssertNotNil(ledger.enqueue(id: "c", conversation: "1", text: "Third"))
        XCTAssertEqual(ledger.waiting.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(ledger.waiting.first?.text, "First")
        XCTAssertEqual(ledger.waiting(in: "1").map(\.id), ["a", "c"])
        XCTAssertEqual(ledger.waiting(in: "2").map(\.id), ["b"])
        XCTAssertEqual(ledger.waiting(in: nil), [])
        XCTAssertFalse(ledger.isEmpty)
    }

    func testEmptyAndRepeatedRequestsAreNotQueued() {
        var ledger = AssistantOfflineLedger()
        XCTAssertNil(ledger.enqueue(id: "a", conversation: "1", text: " \n "))
        XCTAssertNil(ledger.enqueue(id: "", conversation: "1", text: "Words"))
        XCTAssertNil(ledger.enqueue(id: "a", conversation: "", text: "Words"))
        XCTAssertNotNil(ledger.enqueue(id: "a", conversation: "1", text: "Words"))
        XCTAssertNil(ledger.enqueue(id: "a", conversation: "1", text: "Words"))
        XCTAssertEqual(ledger.waiting.count, 1)
    }

    func testCancelRemovesOnlyThatRequest() {
        var ledger = AssistantOfflineLedger()
        ledger.enqueue(id: "a", conversation: "1", text: "First")
        ledger.enqueue(id: "b", conversation: "1", text: "Second")
        XCTAssertEqual(ledger.cancel("a")?.text, "First")
        XCTAssertNil(ledger.cancel("a"))
        XCTAssertNil(ledger.cancel("missing"))
        XCTAssertEqual(ledger.waiting.map(\.id), ["b"])
    }

    func testNothingRunsUntilAMacAnswersThenTheQueueDrainsInOrder() {
        var ledger = AssistantOfflineLedger()
        for id in ["a", "b", "c"] { ledger.enqueue(id: id, conversation: "1", text: "Ask " + id) }
        XCTAssertNil(ledger.next(macReachable: false))
        XCTAssertEqual(ledger.waiting.count, 3)

        var ran: [String] = []
        while let item = ledger.next(macReachable: true) {
            ran.append(item.id)
            ledger.handedToMac(item.id)
        }
        XCTAssertEqual(ran, ["a", "b", "c"])
        XCTAssertTrue(ledger.waiting.isEmpty)
        XCTAssertNil(ledger.next(macReachable: true))
    }

    func testARequestThatCouldNotBeHandedOverKeepsItsPlace() {
        var ledger = AssistantOfflineLedger()
        ledger.enqueue(id: "a", conversation: "1", text: "First")
        ledger.enqueue(id: "b", conversation: "1", text: "Second")
        XCTAssertEqual(ledger.next(macReachable: true)?.id, "a")
        XCTAssertEqual(ledger.next(macReachable: true)?.id, "a")
        XCTAssertNil(ledger.next(macReachable: false))
        XCTAssertEqual(ledger.waiting.map(\.id), ["a", "b"])
    }

    func testAnsweringAWaitingRequestOnTheDeviceTakesItOffTheQueueAndLabelsItsReply() {
        var ledger = AssistantOfflineLedger()
        ledger.enqueue(id: "a", conversation: "1", text: "First")
        ledger.enqueue(id: "b", conversation: "1", text: "Second")
        ledger.answeringOnDevice(id: "a", conversation: "1", text: "First", after: "m2")
        XCTAssertEqual(ledger.waiting.map(\.id), ["b"])
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m4", in: "1"))

        ledger.settle(conversation: "1", entries: [
            Entry(id: "m1", role: "user", text: "Earlier"), Entry(id: "m2", role: "assistant", text: "Earlier reply"),
            Entry(id: "m3", role: "user", text: "First"), Entry(id: "m3:tools", role: "activity", text: "Reading notes"),
            Entry(id: "m4", role: "assistant", text: "Reply"),
        ])
        XCTAssertEqual(ledger.phoneAnswer(forMessage: "m4", in: "1")?.id, "a")
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m2", in: "1"))
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m4", in: "2"))
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m4", in: nil))
    }

    func testAReplyIsLabelledOnlyOnceItsOwnQuestionIsInTheConversation() {
        var ledger = AssistantOfflineLedger()
        let before = [Entry(id: "m1", role: "user", text: "Same words"), Entry(id: "m2", role: "assistant", text: "Old reply")]
        ledger.answeringOnDevice(id: "a", conversation: "1", text: "Same words", after: "m2")
        ledger.settle(conversation: "1", entries: before)
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m2", in: "1"), "an earlier reply to the same words is not this answer")

        ledger.settle(conversation: "2", entries: before + [Entry(id: "m3", role: "user", text: "Same words"),
                                                              Entry(id: "m4", role: "assistant", text: "New reply")])
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m4", in: "2"))

        ledger.settle(conversation: "1", entries: before + [Entry(id: "m3", role: "user", text: "Other words"),
                                                              Entry(id: "m4", role: "assistant", text: "Other reply")])
        XCTAssertNil(ledger.phoneAnswer(forMessage: "m4", in: "1"))

        ledger.settle(conversation: "1", entries: before + [Entry(id: "m3", role: "user", text: " Same words\n"),
                                                              Entry(id: "m4", role: "agenda", text: "")])
        XCTAssertEqual(ledger.phoneAnswer(forMessage: "m4", in: "1")?.id, "a")
    }

    func testAnAnswerThatFailedLeavesNoLabel() {
        var ledger = AssistantOfflineLedger()
        ledger.answeringOnDevice(id: "a", conversation: "1", text: "Question", after: nil)
        ledger.settle(conversation: "1", entries: [Entry(id: "m1", role: "user", text: "Question"),
                                                   Entry(id: "m1:error", role: "error", text: "This response stopped.")])
        XCTAssertTrue(ledger.phoneAnswers.isEmpty)
        XCTAssertTrue(ledger.isEmpty)
    }

    func testRedoOnMacQueuesTheSameRequestOnce() {
        var ledger = AssistantOfflineLedger()
        ledger.answeringOnDevice(id: "a", conversation: "1", text: "Question", after: nil)
        ledger.settle(conversation: "1", entries: [Entry(id: "m1", role: "user", text: "Question"),
                                                   Entry(id: "m2", role: "assistant", text: "Reply")])
        XCTAssertEqual(ledger.phoneAnswer(forMessage: "m2", in: "1")?.redone, false)

        let queued = ledger.redoOnMac("a", id: "r")
        XCTAssertEqual(queued, AssistantOfflineLedger.Waiting(id: "r", conversation: "1", text: "Question"))
        XCTAssertEqual(ledger.phoneAnswer(forMessage: "m2", in: "1")?.redone, true)
        XCTAssertNil(ledger.redoOnMac("a", id: "again"))
        XCTAssertNil(ledger.redoOnMac("missing", id: "other"))
        XCTAssertEqual(ledger.waiting.map(\.id), ["r"])

        XCTAssertNil(ledger.next(macReachable: false), "with no Mac the redo waits")
        XCTAssertEqual(ledger.next(macReachable: true)?.text, "Question", "with a Mac it runs at once")
        ledger.handedToMac("r")
        XCTAssertTrue(ledger.waiting.isEmpty)
        XCTAssertEqual(ledger.phoneAnswers.count, 1)
    }

    func testTheLedgerSurvivesRelaunch() throws {
        var ledger = AssistantOfflineLedger()
        ledger.enqueue(id: "a", conversation: "1", text: "First")
        ledger.enqueue(id: "b", conversation: "2", text: "Second")
        ledger.answeringOnDevice(id: "c", conversation: "1", text: "Third", after: "m0")
        ledger.settle(conversation: "1", entries: [Entry(id: "m1", role: "user", text: "Third"),
                                                   Entry(id: "m2", role: "assistant", text: "Reply")])
        ledger.redoOnMac("c", id: "d")

        let restored = AssistantOfflineLedger.decoded(try ledger.encoded())
        XCTAssertEqual(restored, ledger)
        XCTAssertEqual(restored.waiting.map(\.id), ["a", "b", "d"])
        XCTAssertEqual(restored.next(macReachable: true)?.id, "a")
        XCTAssertEqual(restored.phoneAnswer(forMessage: "m2", in: "1")?.redone, true)
    }

    func testAMissingOrDamagedFileStartsEmpty() {
        XCTAssertEqual(AssistantOfflineLedger.decoded(nil), AssistantOfflineLedger())
        XCTAssertEqual(AssistantOfflineLedger.decoded(Data("not json".utf8)), AssistantOfflineLedger())
    }

    func testDeletingAConversationForgetsItsRequests() {
        var ledger = AssistantOfflineLedger()
        ledger.enqueue(id: "a", conversation: "1", text: "First")
        ledger.enqueue(id: "b", conversation: "2", text: "Second")
        ledger.answeringOnDevice(id: "c", conversation: "1", text: "Third", after: nil)
        ledger.forget(conversation: "1")
        XCTAssertEqual(ledger.waiting.map(\.id), ["b"])
        XCTAssertTrue(ledger.phoneAnswers.isEmpty)
    }

    func testLabelsAreBounded() {
        var ledger = AssistantOfflineLedger()
        for index in 0..<(AssistantOfflineLedger.answerLimit + 20) {
            ledger.answeringOnDevice(id: "a\(index)", conversation: "c\(index)", text: "Question", after: nil)
        }
        XCTAssertEqual(ledger.phoneAnswers.count, AssistantOfflineLedger.answerLimit)
        XCTAssertEqual(ledger.phoneAnswers.last?.id, "a\(AssistantOfflineLedger.answerLimit + 19)")
    }
}
