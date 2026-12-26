import Combine
import Foundation
import XCTest

final class AssistantPerformanceTests: XCTestCase {
    #if BANANA_AI
    func testPublishedRepliesRequireCurrentAccessEvenWhenReopened() {
        let visibility = AssistantMessageVisibility(["calendar", "meal", "note", "meal"]) { $0 == "meal" }
        XCTAssertEqual(visibility.visible(bodyAllowed: true), ["calendar", "meal", "note", "meal"])
        XCTAssertEqual(visibility.visible(bodyAllowed: false), ["calendar", "note"])
        XCTAssertEqual(visibility.visible(bodyAllowed: true), ["calendar", "meal", "note", "meal"])
        XCTAssertEqual(AssistantMessageVisibility(["meal"]) { _ in true }.visible(bodyAllowed: false), [])
    }

    func testWorkspaceSearchCannotBroadenARequestedSection() throws {
        let notes = try AssistantSearchScope(AppSection.notes.rawValue)
        XCTAssertTrue(notes.includes(.notes))
        XCTAssertFalse(notes.includes(.plan))
        let plan = try AssistantSearchScope(AppSection.plan.rawValue)
        XCTAssertTrue(plan.includes(.plan))
        XCTAssertFalse(plan.includes(.notes))
        XCTAssertEqual(try AssistantSearchScope(nil), .all)
        for scope in ["", "unavailable", AppSection.mail.rawValue] {
            XCTAssertThrowsError(try AssistantSearchScope(scope))
        }
    }

    func testRetainedEditorShowsOnlyTheCurrentTurnsResult() {
        struct Turn: ReportConversationMessage, Equatable {
            let id: String
            let role: String
            var text: String = ""
            var presentation = false
        }
        func answer(_ rows: [Turn]) -> Turn? {
            AssistantTurn.currentReply(in: rows) { $0.presentation }
        }
        let request = Turn(id: "input", role: "user", text: "Show my day")
        let old = Turn(id: "previous", role: "assistant", text: "A different reply")
        let activity = Turn(id: "work", role: "activity", text: "Reading the calendar")
        let agenda = Turn(id: "calendar", role: "agenda", presentation: true)
        let error = Turn(id: "issue", role: "error", text: "No calendar access")
        let reply = Turn(id: "reply", role: "assistant", text: "No events")
        let waiting = [old, request, activity]
        XCTAssertNil(answer([]))
        XCTAssertNil(answer([old]))
        XCTAssertNil(answer(waiting))
        for result in [agenda, error, reply] {
            XCTAssertEqual(answer(waiting + [result]), result)
        }
        XCTAssertEqual(answer(waiting + [agenda, error]), error)
    }

    func testInterruptOnlyTargetsTheAdmittedSpokenInput() throws {
        var lifetime = AssistantSpokenLifetime()
        let session = lifetime.session
        let revision = lifetime.revision
        lifetime.admit("spoken", for: revision)
        XCTAssertNil(lifetime.interrupt(in: session, currentInput: "queued"))
        XCTAssertNil(lifetime.interrupt(in: session, currentInput: nil))
        XCTAssertEqual(lifetime.revision, revision)
        XCTAssertEqual(lifetime.admittedInput, "spoken")
        let next = try XCTUnwrap(lifetime.interrupt(in: session, currentInput: "spoken"))
        XCTAssertNil(lifetime.admittedInput)
        lifetime.admit("late", for: revision)
        XCTAssertNil(lifetime.admittedInput)
        lifetime.admit("next", for: next)
        XCTAssertEqual(lifetime.admittedInput, "next")
        lifetime.invalidate()
        XCTAssertNil(lifetime.admittedInput)
        lifetime.admit("next", for: next)
        XCTAssertNil(lifetime.admittedInput)
    }

    func testRepeatedInterruptKeepsTheSameStopUntilInputOrConversationChanges() throws {
        var lifetime = AssistantSpokenLifetime()
        let session = lifetime.session
        lifetime.admit("speech", for: lifetime.revision)
        let input = try XCTUnwrap(lifetime.admittedInput)
        XCTAssertNotNil(lifetime.interrupt(in: session, currentInput: input))
        XCTAssertNotNil(lifetime.interrupt(in: session, currentInput: input))
        XCTAssertTrue(lifetime.canStop(input, in: session, currentInput: input))
        XCTAssertFalse(lifetime.canStop(input, in: session, currentInput: nil))
        XCTAssertFalse(lifetime.canStop(input, in: session, currentInput: "typed"))
        lifetime.admit("another", for: lifetime.revision)
        XCTAssertFalse(lifetime.canStop(input, in: session, currentInput: input))
        lifetime.invalidate()
        XCTAssertFalse(lifetime.canStop(input, in: session, currentInput: input))
    }

    func testInterruptRenewsTheNextReplyWithoutRevivingAnOldConversation() throws {
        var lifetime = AssistantSpokenLifetime()
        let session = lifetime.session
        let first = try XCTUnwrap(lifetime.current(in: session))
        let second = try XCTUnwrap(lifetime.interrupt(in: session))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(lifetime.current(in: session), second)
        lifetime.invalidate()
        lifetime.invalidate()
        let restored = lifetime.revision
        XCTAssertNil(lifetime.current(in: session))
        XCTAssertNil(lifetime.interrupt(in: session))
        XCTAssertEqual(lifetime.revision, restored)
        XCTAssertNotNil(lifetime.current(in: lifetime.session))
    }
    #endif

    #if BANANA_AI && BANANA_FEATURE_VOICE && BANANA_MODULE_FOOD
    private struct SpokenRow: ReportConversationMessage {
        var id: String
        var role: String
        var text: String
    }

    private var chart: AssistantNutritionSurface {
        AssistantNutritionSurface(revision: 1, metric: .carbs, start: "2026-10-01", end: "2026-10-23",
                                   weekdaysOnly: false, compare: false, search: "", spokenRevision: 1)
    }

    private var chartMessages: [SpokenRow] {
        [SpokenRow(id: "input", role: "user", text: "Show my carbs"),
         SpokenRow(id: "activity", role: "activity", text: "Updating nutrition view")]
    }

    @MainActor
    func testSpokenTurnRequiresTheAdmittedMessageEvenForRepeatedWords() throws {
        let prompt = "Show my carbs"
        let earlier = SpokenRow(id: "earlier", role: "user", text: prompt)
        let same = SpokenRow(id: "other", role: "user", text: prompt)
        func ready(_ rows: [SpokenRow], input: String = "input") throws -> Bool {
            try AssistantSpokenResult.arrived(input: input, prompt: prompt, previous: "earlier", messages: rows)
        }
        XCTAssertFalse(try ready([]))
        XCTAssertFalse(try ready([earlier]))
        XCTAssertThrowsError(try ready([earlier], input: "earlier"))
        XCTAssertThrowsError(try ready([same]))
        XCTAssertThrowsError(try ready([SpokenRow(id: "input", role: "user", text: "Stop")]))
        XCTAssertTrue(try ready([earlier] + chartMessages))
        XCTAssertThrowsError(try ready(chartMessages + [same]))
    }

    func testSpokenReceiptDoesNotAdmitAReviewOrAmbiguousRequest() throws {
        var admitted: [String] = []
        func receive(_ raw: String) throws -> AssistantSubmission {
            try AssistantSubmission.spokenReceipt(raw) { admitted.append($0) }
        }
        XCTAssertEqual(try receive(#"{"reviewRequired":true}"#), .review)
        XCTAssertThrowsError(try receive(#"{"reviewRequired":true,"userMessageId":"1:0"}"#))
        XCTAssertThrowsError(try receive(#"{"submissionId":"x","reviewRequired":true,"userMessageId":"1:0"}"#))
        XCTAssertThrowsError(try receive(#"{"userMessageId":"1:0"}"#))
        XCTAssertTrue(admitted.isEmpty)
        XCTAssertEqual(try receive(#"{"submissionId":"x","userMessageId":"1:0"}"#), .accepted)
        XCTAssertEqual(admitted, ["1:0"])
    }

    @MainActor
    func testSpokenActivityAcknowledgesOnlyTheCurrentVerifiedChart() throws {
        let replies = chartMessages
        func answer(_ messages: [SpokenRow], previous: String? = nil, prior: AssistantNutritionSurface? = nil,
                    allowed: Bool = true, workspace: AssistantWorkspaceState? = nil) throws -> String {
            try AssistantSpokenResult.resolve(prompt: "Show my carbs", previous: previous, messages: messages,
                                               workspace: workspace, previousWorkspace: nil,
                                               answer: { $0.role == "assistant" ? $0.text : nil }) {
                chart.spokenResult(since: prior, allowed: allowed) { _ in XCTFail(); return false }
            }
        }
        XCTAssertEqual(try answer(replies), "Your carbohydrates chart is ready.")
        XCTAssertThrowsError(try answer(replies, previous: "input"))
        XCTAssertThrowsError(try answer(replies, prior: chart))
        XCTAssertThrowsError(try answer(replies, allowed: false))
        XCTAssertThrowsError(try answer([replies[0]]))
        XCTAssertThrowsError(try answer([replies[1]]))
        XCTAssertThrowsError(try answer([replies[0], SpokenRow(id: "other", role: "user", text: "Wait"), replies[1]]))
        XCTAssertThrowsError(try answer(replies + [SpokenRow(id: "cancel", role: "error", text: "Stopped")]))
        XCTAssertEqual(try answer(replies + [SpokenRow(id: "reply", role: "assistant", text: "Check the date.")]), "Check the date.")
        let error = SpokenRow(id: "error", role: "error", text: "Stopped")
        XCTAssertThrowsError(try answer([replies[0], error, replies[1]]))
        let preamble = SpokenRow(id: "start", role: "assistant", text: "I’ll look that up.")
        let retry = SpokenRow(id: "retry", role: "assistant", text: "Please choose a date.")
        XCTAssertThrowsError(try answer([replies[0], preamble, replies[1], error]))
        XCTAssertEqual(try answer([replies[0], preamble, replies[1], error, retry]), retry.text)
        let card = SpokenRow(id: "card", role: "card", text: "Your schedule")
        XCTAssertThrowsError(try AssistantSpokenResult.resolve(
            prompt: replies[0].text, previous: nil, messages: replies + [card, error],
            workspace: nil, previousWorkspace: nil,
            answer: { $0.role == "card" ? $0.text : nil }, visual: { XCTFail(); return nil }
        ))
        let another = SpokenRow(id: "another", role: "user", text: "Show my carbs")
        XCTAssertThrowsError(try answer([another] + replies))
        let action = AssistantAction(id: "search", kind: .search, title: "Find")
        XCTAssertThrowsError(try answer(replies, workspace: AssistantWorkspaceState(revision: 1, action: action)))
        var missingReceipt = chart
        missingReceipt.spokenRevision = nil
        XCTAssertNil(missingReceipt.spokenResult(since: nil, allowed: true) { _ in false })
        missingReceipt.spokenRevision = 2
        XCTAssertNil(missingReceipt.spokenResult(since: nil, allowed: true) { _ in false })
        var late = chart
        late.revision += 1
        XCTAssertThrowsError(try answer(replies, prior: late))
        late.spokenRevision = late.revision
        late.start = "2026-11-30"
        XCTAssertNil(late.spokenResult(since: nil, allowed: true) { _ in false })
    }

    func testSpokenMealResultRequiresALiveSourceAndANewUnsavedDraft() {
        var draft = chart
        let meal = UUID(), operation = UUID()
        draft.draftMealID = meal.uuidString
        draft.draftID = operation.uuidString
        draft.draftDate = "2026-10-23"
        draft.revision += 1
        draft.spokenRevision = draft.revision
        XCTAssertEqual(draft.spokenResult(since: chart, allowed: true) { $0 == meal }, "There’s a meal draft to review.")
        XCTAssertNil(draft.spokenResult(since: chart, allowed: true) { _ in false })
        XCTAssertNil(draft.spokenResult(since: chart, allowed: true) { _ in true })
        XCTAssertNil(draft.spokenResult(since: chart, allowed: false) { _ in XCTFail(); return true })
        XCTAssertNil(draft.spokenResult(since: draft, allowed: true) { _ in true })
        var next = draft
        next.revision += 1
        next.spokenRevision = next.revision
        next.compare = true
        XCTAssertNil(next.spokenResult(since: draft, allowed: true) { $0 == meal })
        next.draftDate = nil
        XCTAssertNil(next.spokenResult(since: draft, allowed: true) { $0 == meal })
        next.draftMealID = nil
        next.draftID = nil
        XCTAssertEqual(next.spokenResult(since: draft, allowed: true) { _ in false }, "Your carbohydrates chart is ready.")
        draft.draftID = nil
        XCTAssertNil(draft.spokenResult(since: chart, allowed: true) { $0 == meal })
    }

    @MainActor
    func testCancelledVoiceTurnCannotAcknowledgeAVisibleResult() async {
        let messages = chartMessages
        let task = Task { @MainActor in
            try AssistantSpokenResult.resolve(prompt: "Show my carbs", previous: nil, messages: messages,
                                               workspace: nil, previousWorkspace: nil, answer: { _ in nil }) {
                XCTFail()
                return "Visible"
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail()
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
    #endif

    func testDictationOnlyAppendsInTheSameUnchangedComposer() {
        let origin = AssistantVoiceContext(owner: "active", conversation: "one", scope: "scope")
        let next = [
            AssistantVoiceContext(owner: "another", conversation: "one", scope: "scope"),
            AssistantVoiceContext(owner: "active", conversation: "two", scope: "scope"),
            AssistantVoiceContext(owner: "active", conversation: "one", scope: ""),
            AssistantVoiceContext(owner: "active", conversation: nil, scope: "scope")
        ]
        XCTAssertEqual(Set(next + [origin]).count, 5)
        for destination in next {
            XCTAssertNil(origin.dictation("words", current: destination, original: "", composer: ""))
            XCTAssertNil(origin.dictation("words", current: destination, original: "", composer: "Draft", appendConfirmed: true))
        }
        XCTAssertEqual(origin.dictation("  later  ", current: origin, original: "Meet", composer: "Meet"), "Meet later")
        XCTAssertEqual(origin.dictation("Meet", current: origin, original: "", composer: ""), "Meet")
        XCTAssertNil(origin.dictation("Meet", current: origin, original: "", composer: "New draft"))
        XCTAssertEqual(origin.dictation("Meet", current: origin, original: "", composer: "New draft", appendConfirmed: true), "New draft Meet")
        XCTAssertNil(origin.dictation("Meet", current: origin, original: "Café", composer: "Cafe\u{301}"))
        XCTAssertNil(origin.dictation(" ", current: origin, original: "", composer: ""))
    }

    func testOnlyTypedInputCanRetryAndAnInterruptionCannotDiscardNewerWork() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let pending = directory.appending(path: "pending-input.json")
        let typed = AssistantPendingInput(conversation: "chat", text: "Hello", requestId: "original", spoken: nil)
        let voice = AssistantPendingInput(conversation: "chat", text: "Stop", requestId: "voice", spoken: true)
        try JSONEncoder().encode(voice).write(to: pending)
        let alert = try XCTUnwrap(AssistantPendingInput.load(at: pending).interruption)
        XCTAssertEqual(alert.conversation, "chat")
        XCTAssertTrue(files.fileExists(atPath: pending.path(percentEncoded: false)))
        for replacement in [typed,
                            AssistantPendingInput(conversation: "other", text: "Stop", requestId: "voice", spoken: true),
                            AssistantPendingInput(conversation: "chat", text: "Stop", requestId: "newer", spoken: true)] {
            try JSONEncoder().encode(replacement).write(to: pending)
            try alert.discard(at: pending)
            XCTAssertEqual(try AssistantPendingInput.load(at: pending), replacement)
        }
        XCTAssertNil(typed.interruption)
        try JSONEncoder().encode(voice).write(to: pending)
        try alert.discard(at: pending)
        try alert.discard(at: pending)
        XCTAssertTrue(try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).isEmpty)
    }

    func testSpokenSubmissionRequiresAnExplicitReceipt() throws {
        XCTAssertEqual(try AssistantSubmission.spokenReceipt(#"{"reviewRequired":true}"#), .review)
        XCTAssertEqual(try AssistantSubmission.spokenReceipt(#"{"submissionId":"1"}"#), .accepted)
        for receipt in ["{}", "null", "not JSON", #"{"submissionId":""}"#, #"{"reviewRequired":false}"#,
                        #"{"reviewRequired":true,"submissionId":"1"}"#] {
            XCTAssertThrowsError(try AssistantSubmission.spokenReceipt(receipt))
        }
    }

    func testSpokenReviewStagesOnlyAnUnsentTranscriptInAnUnchangedConversation() {
        let context = AssistantVoiceContext(owner: "active", conversation: "chat", scope: "scope")
        let spoken = "  Read it again.\n\n"
        XCTAssertEqual(context.review(spoken, current: context, composer: ""), "Read it again.")
        XCTAssertNil(context.review(spoken, current: context, composer: "A newer draft"))
        XCTAssertNil(context.review(" \n", current: context, composer: ""))
        for changed in [AssistantVoiceContext(owner: "another", conversation: "chat", scope: "scope"),
                        AssistantVoiceContext(owner: "active", conversation: "other", scope: "scope"),
                        AssistantVoiceContext(owner: "active", conversation: "chat", scope: ""),
                        AssistantVoiceContext(owner: "active", conversation: nil, scope: "scope")] {
            XCTAssertNil(context.review(spoken, current: changed, composer: ""))
        }
    }

    func testMarkdownCachePreservesFormattingAndFiltersUnsafeLinks() {
        let cache = AssistantMarkdownCache(countLimit: 16, totalCostLimit: 4096, observeMemoryPressure: false)
        let sample = "Check **today's plan** at [Docs](https://example.org/notes), email [Noor](mailto:noor@plan.example), and ignore [bad](javascript:alert(1)) or [shortcut](shortcuts://run-shortcut?name=x)."

        let expected = AssistantMarkdownCache.parseUncached(sample)
        let first = cache.attributedString(for: sample)
        XCTAssertEqual(first, expected)
        XCTAssertEqual(cache.parseCount, 1)

        let keptLinks = first.runs.compactMap(\.link)
        XCTAssertEqual(
            keptLinks,
            [URL(string: "https://example.org/notes")!, URL(string: "mailto:noor@plan.example")!]
        )

        for _ in 0..<20 {
            XCTAssertEqual(cache.attributedString(for: sample), expected)
        }
        XCTAssertEqual(cache.parseCount, 1)
    }

    func testMarkdownCacheEnforcesLimitsAndClearsOnMemoryPressure() {
        let bounded = AssistantMarkdownCache(countLimit: 4, totalCostLimit: 256, observeMemoryPressure: false)
        let items = (0..<12).map { "Paragraph \($0) with **bold** text and `code`." }
        for item in items {
            _ = bounded.attributedString(for: item)
        }
        XCTAssertEqual(bounded.parseCount, items.count)

        for item in items {
            _ = bounded.attributedString(for: item)
        }
        XCTAssertGreaterThan(bounded.parseCount, items.count)

        let oversized = String(repeating: "a", count: 512)
        let beforeOversized = bounded.parseCount
        _ = bounded.attributedString(for: oversized)
        _ = bounded.attributedString(for: oversized)
        XCTAssertEqual(bounded.parseCount, beforeOversized + 2)

        let pressureCache = AssistantMarkdownCache(countLimit: 32, totalCostLimit: 8192, observeMemoryPressure: false)
        let sampleItems = (0..<5).map { "Cached message \($0) with *emphasis*." }
        for item in sampleItems {
            _ = pressureCache.attributedString(for: item)
        }
        XCTAssertEqual(pressureCache.parseCount, 5)
        for item in sampleItems {
            _ = pressureCache.attributedString(for: item)
        }
        XCTAssertEqual(pressureCache.parseCount, 5)

        pressureCache.handleMemoryPressure()
        for item in sampleItems {
            _ = pressureCache.attributedString(for: item)
        }
        XCTAssertEqual(pressureCache.parseCount, 10)
    }

    func testStreamingParagraphSplitIsolatesCompletedParagraphsFromTail() {
        XCTAssertEqual(AssistantStreamingParagraphs.split(""), AssistantStreamingParagraphs(completed: [], tail: ""))
        XCTAssertEqual(
            AssistantStreamingParagraphs.split("Single line\nwith break"),
            AssistantStreamingParagraphs(completed: [], tail: "Single line\nwith break")
        )
        XCTAssertEqual(
            AssistantStreamingParagraphs.split("First paragraph.\n\n"),
            AssistantStreamingParagraphs(completed: ["First paragraph."], tail: "")
        )
        XCTAssertEqual(
            AssistantStreamingParagraphs.split("One\n\nTwo\n\nThree in progress"),
            AssistantStreamingParagraphs(completed: ["One", "Two"], tail: "Three in progress")
        )

        let cache = AssistantMarkdownCache(countLimit: 64, totalCostLimit: 65_536, observeMemoryPressure: false)
        let paragraphs = [
            "First paragraph with **bold** summary.",
            "Second paragraph with [safe link](https://example.org/2).",
            "Third paragraph with `inline code` and details.",
        ]
        var accumulated = ""
        var tailRenders = 0
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            if paragraphIndex > 0 { accumulated += "\n\n" }
            for word in paragraph.split(separator: " ") {
                if !accumulated.isEmpty && !accumulated.hasSuffix("\n\n") { accumulated += " " }
                accumulated += word
                let split = AssistantStreamingParagraphs.split(accumulated)
                for completed in split.completed {
                    _ = cache.attributedString(for: completed)
                }
                if !split.tail.isEmpty {
                    _ = AssistantMarkdownCache.parseUncached(split.tail)
                    tailRenders += 1
                }
            }
        }

        XCTAssertEqual(cache.parseCount, paragraphs.count - 1)
        XCTAssertGreaterThan(tailRenders, paragraphs.count)
    }

    @MainActor
    func testStreamingStateCoalescesRapidBurstAndDeliversLeadingAndTrailingEdges() async {
        var clock = ContinuousClock.now
        let state = AssistantStreamingState(coalesceDuration: .milliseconds(25), now: { clock })
        var published: [String] = []
        let cancellable = state.$text
            .dropFirst()
            .sink { published.append($0) }
        defer { cancellable.cancel() }

        for index in 1...60 {
            clock += .milliseconds(1)
            state.update(text: "Token \(index)", for: "conv-1")
        }

        XCTAssertEqual(published, ["Token 1"])
        XCTAssertEqual(state.text, "Token 1")

        clock += .milliseconds(30)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(state.text, "Token 60")
        XCTAssertEqual(published, ["Token 1", "Token 60"])

        clock += .milliseconds(5)
        state.update(text: "Stale token", for: "conv-1")
        state.clear()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state.text, "")
        XCTAssertNil(state.conversationID)

        state.update(text: "Conv A", for: "conv-a")
        XCTAssertEqual(state.text, "Conv A")
        state.update(text: "Conv B", for: "conv-b")
        XCTAssertEqual(state.text, "Conv B")
        XCTAssertEqual(state.conversationID, "conv-b")
    }

    @MainActor
    func testStreamingStateHandlesNonPositiveDurationAndBackwardClock() {
        var clock = ContinuousClock.now
        let immediate = AssistantStreamingState(coalesceDuration: .zero, now: { clock })
        immediate.update(text: "First", for: "conv-1")
        immediate.update(text: "Second", for: "conv-1")
        XCTAssertEqual(immediate.text, "Second")

        let negative = AssistantStreamingState(coalesceDuration: .milliseconds(-5), now: { clock })
        negative.update(text: "Alpha", for: "conv-1")
        negative.update(text: "Beta", for: "conv-1")
        XCTAssertEqual(negative.text, "Beta")

        let earlier = clock
        clock += .milliseconds(20)
        let backward = AssistantStreamingState(coalesceDuration: .milliseconds(50), now: { clock })
        backward.update(text: "Initial", for: "conv-1")
        XCTAssertEqual(backward.text, "Initial")
        clock = earlier
        backward.update(text: "After clock jump", for: "conv-1")
        XCTAssertEqual(backward.text, "After clock jump")
    }

    @MainActor
    func testComposerDraftDebouncesWritesAndFlushesOnLifecycleEvents() async throws {
        let suite = "assistant-composer-draft-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var writes: [(key: String, value: String)] = []
        let state = AssistantComposerDraftState(
            defaults: defaults,
            debounceDuration: .milliseconds(30)
        ) { value, key in
            writes.append((key: key, value: value))
            defaults.set(value, forKey: key)
        }

        let legacyKey = "assistant.draft"
        state.restoreDraft(legacyKey: legacyKey, selected: "c1")

        var typed = ""
        for index in 1...40 {
            typed += index % 5 == 0 ? " " : "a"
            state.updateText(typed)
        }

        XCTAssertEqual(writes.count, 0)
        XCTAssertTrue(state.hasPendingWrite)
        XCTAssertEqual(state.text, typed)

        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(writes.count, 1)
        XCTAssertFalse(state.hasPendingWrite)
        XCTAssertEqual(writes.last?.value, typed)

        let updated = typed + "!"
        state.updateText(updated)
        XCTAssertEqual(writes.count, 1)

        state.reset(legacyKey: legacyKey, selected: "c2")
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.last?.key, AssistantHistoryFiles.draftKey(legacyKey, conversation: "c1"))
        XCTAssertEqual(writes.last?.value, updated)
        XCTAssertEqual(state.text, "")

        let relaunched = AssistantComposerDraftState(defaults: defaults, debounceDuration: .milliseconds(30))
        relaunched.restoreDraft(legacyKey: legacyKey, selected: "c1")
        XCTAssertEqual(relaunched.text, updated)

        state.updateText("Draft in c2")
        XCTAssertEqual(writes.count, 2)
        state.flushPendingWrite()
        XCTAssertEqual(writes.count, 3)
        XCTAssertEqual(defaults.string(forKey: AssistantHistoryFiles.draftKey(legacyKey, conversation: "c2")), "Draft in c2")

        XCTAssertTrue(state.clearAfterSend(matching: "Draft in c2"))
        XCTAssertEqual(state.text, "")
        XCTAssertEqual(defaults.string(forKey: AssistantHistoryFiles.draftKey(legacyKey, conversation: "c2")), "")

        state.updateText("Will be discarded")
        state.discardPendingWrite()
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(defaults.string(forKey: AssistantHistoryFiles.draftKey(legacyKey, conversation: "c2")), "")

        defaults.set("Migrated legacy draft", forKey: legacyKey)
        let migrated = AssistantComposerDraftState(defaults: defaults, debounceDuration: .milliseconds(30))
        migrated.restoreDraft(legacyKey: legacyKey, selected: "c3")
        XCTAssertEqual(migrated.text, "Migrated legacy draft")
        XCTAssertNil(defaults.string(forKey: legacyKey))
        XCTAssertEqual(defaults.string(forKey: AssistantHistoryFiles.draftKey(legacyKey, conversation: "c3")), "Migrated legacy draft")
    }

    @MainActor
    func testReproducibleBeforeAndAfterBenchmarkForStreamingAndComposerTyping() throws {
        let paragraphs = (1...8).map { index in
            "Paragraph \(index) summarizes **milestone \(index)** with [report \(index)](https://example.org/r/\(index)) and `metric_\(index)` details for the weekly review."
        }
        var deltas: [String] = []
        var buffer = ""
        for (index, paragraph) in paragraphs.enumerated() {
            if index > 0 { buffer += "\n\n" }
            for word in paragraph.split(separator: " ") {
                if !buffer.isEmpty && !buffer.hasSuffix("\n\n") { buffer += " " }
                buffer += word
                deltas.append(buffer)
            }
        }

        let beforeStreamStart = CFAbsoluteTimeGetCurrent()
        var beforeParseCount = 0
        var beforeParsedBytes = 0
        for delta in deltas {
            _ = AssistantMarkdownCache.parseUncached(delta)
            beforeParseCount += 1
            beforeParsedBytes += delta.utf8.count
        }
        let beforeStreamMs = (CFAbsoluteTimeGetCurrent() - beforeStreamStart) * 1000

        var simulatedClock = ContinuousClock.now
        var lastTick = simulatedClock
        let streamState = AssistantStreamingState(coalesceDuration: .milliseconds(50), now: { simulatedClock })
        let cache = AssistantMarkdownCache(countLimit: 256, totalCostLimit: 2 * 1024 * 1024, observeMemoryPressure: false)
        var afterTailParseCount = 0
        var afterParsedBytes = 0
        let afterStreamStart = CFAbsoluteTimeGetCurrent()
        var lastRendered = ""
        for delta in deltas {
            simulatedClock += .milliseconds(5)
            streamState.update(text: delta, for: "bench")
            if lastTick.duration(to: simulatedClock) >= .milliseconds(50) {
                streamState.flush()
                lastTick = simulatedClock
            }
            if streamState.text != lastRendered {
                lastRendered = streamState.text
                let split = AssistantStreamingParagraphs.split(lastRendered)
                let beforeCacheParses = cache.parseCount
                for completed in split.completed {
                    _ = cache.attributedString(for: completed)
                }
                if cache.parseCount > beforeCacheParses, let newest = split.completed.last {
                    afterParsedBytes += newest.utf8.count
                }
                if !split.tail.isEmpty {
                    _ = AssistantMarkdownCache.parseUncached(split.tail)
                    afterTailParseCount += 1
                    afterParsedBytes += split.tail.utf8.count
                }
            }
        }
        streamState.flush()
        if streamState.text != lastRendered {
            lastRendered = streamState.text
            let split = AssistantStreamingParagraphs.split(lastRendered)
            let beforeCacheParses = cache.parseCount
            for completed in split.completed {
                _ = cache.attributedString(for: completed)
            }
            if cache.parseCount > beforeCacheParses, let newest = split.completed.last {
                afterParsedBytes += newest.utf8.count
            }
            if !split.tail.isEmpty {
                _ = AssistantMarkdownCache.parseUncached(split.tail)
                afterTailParseCount += 1
                afterParsedBytes += split.tail.utf8.count
            }
        }
        let afterStreamMs = (CFAbsoluteTimeGetCurrent() - afterStreamStart) * 1000
        let afterParseCount = cache.parseCount + afterTailParseCount

        XCTAssertLessThan(afterParseCount, beforeParseCount)
        XCTAssertLessThan(afterParsedBytes, beforeParsedBytes)
        XCTAssertGreaterThanOrEqual(beforeStreamMs, 0)
        XCTAssertGreaterThanOrEqual(afterStreamMs, 0)

        let suite = "assistant-typing-bench-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let threadMessages = (0..<40).map { "Assistant reply \($0) with **summary** and [link](https://example.org/\($0))." }
        var beforeTypingWrites = 0
        var beforeTypingParses = 0
        var typed = ""
        for step in 0..<50 {
            typed.append(step % 6 == 0 ? " " : "x")
            defaults.set(typed, forKey: "bench.before")
            beforeTypingWrites += 1
            for message in threadMessages {
                _ = AssistantMarkdownCache.parseUncached(message)
                beforeTypingParses += 1
            }
        }

        let threadCache = AssistantMarkdownCache(countLimit: 256, totalCostLimit: 2 * 1024 * 1024, observeMemoryPressure: false)
        for message in threadMessages {
            _ = threadCache.attributedString(for: message)
        }
        let initialParses = threadCache.parseCount
        var afterTypingWrites = 0
        let composer = AssistantComposerDraftState(
            defaults: defaults,
            debounceDuration: .milliseconds(350)
        ) { value, key in
            afterTypingWrites += 1
            defaults.set(value, forKey: key)
        }
        composer.restoreDraft(legacyKey: "bench.after", selected: "c1")
        typed = ""
        for step in 0..<50 {
            typed.append(step % 6 == 0 ? " " : "x")
            composer.updateText(typed)
        }

        XCTAssertEqual(beforeTypingWrites, 50)
        XCTAssertEqual(beforeTypingParses, 2000)
        XCTAssertEqual(afterTypingWrites, 0)
        XCTAssertEqual(threadCache.parseCount, initialParses)
        composer.flushPendingWrite()
        XCTAssertEqual(afterTypingWrites, 1)
    }
}
