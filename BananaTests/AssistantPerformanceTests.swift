import Combine
import Foundation
import XCTest

final class AssistantPerformanceTests: XCTestCase {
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
