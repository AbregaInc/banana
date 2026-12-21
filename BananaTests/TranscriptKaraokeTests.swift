import SwiftUI
import XCTest

final class TranscriptKaraokeTests: XCTestCase {
    private func makeWords(_ tokens: [String], step: TimeInterval = 0.4, offset: TimeInterval = 0, speaker: Int? = nil) -> [TranscriptWord] {
        tokens.enumerated().map { index, token in
            let start = offset + Double(index) * step
            return TranscriptWord(text: token, start: start, end: start + step * 0.85, speaker: speaker)
        }
    }

    private func legacyAttributed(_ phrase: Phrase, in words: [TranscriptWord], activeWord: Int?) -> AttributedString {
        var out = AttributedString()
        for i in phrase.range {
            var run = AttributedString(words[i].text)
            if i == activeWord {
                run.foregroundColor = DS.Palette.accent
                run.font = .title3.weight(.bold)
            }
            out += run
            if i != phrase.range.upperBound - 1 { out += AttributedString(" ") }
        }
        return out
    }

    func testPhraseTextPrecomputesJoinedWords() {
        XCTAssertTrue(Phrase.segment([]).isEmpty)

        let single = Phrase.segment(makeWords(["Solo."]))
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0].text, "Solo.")
        XCTAssertEqual(single[0].range, 0..<1)

        let multi = makeWords(["First", "sentence.", "Second", "question?", "Third!"])
        let phrases = Phrase.segment(multi)
        XCTAssertEqual(phrases.map(\.text), ["First sentence.", "Second question?", "Third!"])

        let longWords = makeWords((0..<25).map { "word\($0)" })
        let longPhrases = Phrase.segment(longWords)
        XCTAssertEqual(longPhrases.count, 3)
        for phrase in longPhrases {
            XCTAssertEqual(phrase.text, longWords[phrase.range].map(\.text).joined(separator: " "))
            XCTAssertFalse(phrase.text.hasPrefix(" "))
            XCTAssertFalse(phrase.text.hasSuffix(" "))
        }
    }

    func testActivePhraseIDBoundaryCases() {
        XCTAssertNil(Phrase.activePhraseID(for: nil, in: []))
        XCTAssertNil(Phrase.activePhraseID(for: 0, in: []))

        let singleWords = makeWords(["Only."])
        let singlePhrase = Phrase.segment(singleWords)
        XCTAssertNil(Phrase.activePhraseID(for: nil, in: singlePhrase))
        XCTAssertNil(Phrase.activePhraseID(for: -1, in: singlePhrase))
        XCTAssertEqual(Phrase.activePhraseID(for: 0, in: singlePhrase), 0)
        XCTAssertNil(Phrase.activePhraseID(for: 1, in: singlePhrase))

        let words = makeWords(["One", "two.", "Three", "four", "five.", "Six."])
        let phrases = Phrase.segment(words)
        XCTAssertEqual(phrases.map(\.range), [0..<2, 2..<5, 5..<6])
        XCTAssertNil(Phrase.activePhraseID(for: -1, in: phrases))
        XCTAssertEqual(Phrase.activePhraseID(for: 0, in: phrases), phrases[0].id)
        XCTAssertEqual(Phrase.activePhraseID(for: 1, in: phrases), phrases[0].id)
        XCTAssertEqual(Phrase.activePhraseID(for: 2, in: phrases), phrases[1].id)
        XCTAssertEqual(Phrase.activePhraseID(for: 4, in: phrases), phrases[1].id)
        XCTAssertEqual(Phrase.activePhraseID(for: 5, in: phrases), phrases[2].id)
        XCTAssertNil(Phrase.activePhraseID(for: 6, in: phrases))
        XCTAssertNil(Phrase.activePhraseID(for: 100, in: phrases))
    }

    func testCursorDeduplicatesWithinWordAndTracksTransitions() {
        let words = makeWords(["Hello", "world.", "Next", "phrase."], step: 1.0, offset: 2.0)
        let transcript = Transcript(episodeID: "ep-1", source: .feed, words: words)
        let phrases = Phrase.segment(words)
        var cursor = TranscriptCursor()

        XCTAssertFalse(cursor.update(for: 0.0, transcript: transcript, phrases: phrases))
        XCTAssertNil(cursor.wordIndex)
        XCTAssertNil(cursor.phraseID)
        XCTAssertFalse(cursor.update(for: 1.5, transcript: transcript, phrases: phrases))

        XCTAssertTrue(cursor.update(for: 2.0, transcript: transcript, phrases: phrases))
        XCTAssertEqual(cursor.wordIndex, 0)
        XCTAssertEqual(cursor.phraseID, 0)

        XCTAssertFalse(cursor.update(for: 2.2, transcript: transcript, phrases: phrases))
        XCTAssertFalse(cursor.update(for: 2.4, transcript: transcript, phrases: phrases))
        XCTAssertFalse(cursor.update(for: 2.6, transcript: transcript, phrases: phrases))

        XCTAssertTrue(cursor.update(for: 3.1, transcript: transcript, phrases: phrases))
        XCTAssertEqual(cursor.wordIndex, 1)
        XCTAssertEqual(cursor.phraseID, 0)

        XCTAssertTrue(cursor.update(for: 4.1, transcript: transcript, phrases: phrases))
        XCTAssertEqual(cursor.wordIndex, 2)
        XCTAssertEqual(cursor.phraseID, 1)

        XCTAssertTrue(cursor.update(for: 99.0, transcript: transcript, phrases: phrases))
        XCTAssertEqual(cursor.wordIndex, 3)
        XCTAssertEqual(cursor.phraseID, 1)
        XCTAssertFalse(cursor.update(for: 105.0, transcript: transcript, phrases: phrases))

        var emptyCursor = TranscriptCursor()
        let emptyTranscript = Transcript(episodeID: "empty", source: .feed, words: [])
        XCTAssertFalse(emptyCursor.update(for: 5.0, transcript: emptyTranscript, phrases: []))
        XCTAssertNil(emptyCursor.wordIndex)
        XCTAssertNil(emptyCursor.phraseID)

        var deferredCursor = TranscriptCursor()
        XCTAssertTrue(deferredCursor.update(for: 4.1, transcript: transcript, phrases: []))
        XCTAssertEqual(deferredCursor.wordIndex, 2)
        XCTAssertNil(deferredCursor.phraseID)
        XCTAssertTrue(deferredCursor.update(for: 4.1, transcript: transcript, phrases: phrases))
        XCTAssertEqual(deferredCursor.wordIndex, 2)
        XCTAssertEqual(deferredCursor.phraseID, 1)
    }

    func testActiveWordAttributedStringMatchesOriginalLoop() {
        let singleWords = makeWords(["Solo."])
        let singlePhrase = Phrase.segment(singleWords)[0]
        XCTAssertEqual(
            singlePhrase.attributedText(in: singleWords, activeWord: 0, accent: DS.Palette.accent),
            legacyAttributed(singlePhrase, in: singleWords, activeWord: 0)
        )
        XCTAssertEqual(
            singlePhrase.attributedText(in: singleWords, activeWord: nil, accent: DS.Palette.accent),
            legacyAttributed(singlePhrase, in: singleWords, activeWord: nil)
        )

        let words = makeWords(["Alpha", "beta.", "Gamma", "delta", "epsilon", "zeta."])
        let phrases = Phrase.segment(words)
        XCTAssertEqual(phrases.count, 2)

        for phrase in phrases {
            let candidates: [Int?] = [nil, phrase.range.lowerBound - 1, phrase.range.upperBound] + phrase.range.map { Optional($0) }
            for active in candidates {
                let actual = phrase.attributedText(in: words, activeWord: active, accent: DS.Palette.accent)
                let expected = legacyAttributed(phrase, in: words, activeWord: active)
                XCTAssertEqual(actual, expected)
                XCTAssertEqual(String(actual.characters), phrase.text)
                XCTAssertFalse(String(actual.characters).hasPrefix(" "))
                XCTAssertFalse(String(actual.characters).hasSuffix(" "))
            }
        }
    }

    func testKaraokeTickBenchmarkReducesRuntimeAndSkipsInactiveAttributedStrings() {
        let wordCount = 20_000
        let step: TimeInterval = 0.4
        let words: [TranscriptWord] = (0..<wordCount).map { index in
            let suffix = (index % 10 == 9) ? "." : ""
            let start = Double(index) * step
            return TranscriptWord(text: "w\(index)\(suffix)", start: start, end: start + 0.35, speaker: nil)
        }
        let transcript = Transcript(episodeID: "bench", source: .feed, words: words)
        let phrases = Phrase.segment(words)
        XCTAssertGreaterThanOrEqual(phrases.count, 100)

        let windowStart = phrases.count / 2
        let realizedPhrases = Array(phrases[windowStart..<(windowStart + 30)])
        let tickStartTime = realizedPhrases[0].start
        let tickCount = 1_000
        let tickInterval: TimeInterval = 0.2

        var beforeAttributedBuilds = 0
        var beforeChecksum = 0
        let beforeStart = CFAbsoluteTimeGetCurrent()
        for tick in 0..<tickCount {
            let playhead = tickStartTime + Double(tick) * tickInterval
            for phrase in realizedPhrases {
                _ = phrase.contains(transcript.index(at: playhead))
                let activeWord = transcript.index(at: playhead)
                let attributed = legacyAttributed(phrase, in: transcript.words, activeWord: activeWord)
                beforeAttributedBuilds += 1
                beforeChecksum &+= attributed.characters.count
                _ = phrase.contains(transcript.index(at: playhead))
                _ = phrase.contains(transcript.index(at: playhead))
            }
            _ = Phrase.activePhraseID(for: transcript.index(at: playhead), in: phrases)
        }
        let beforeElapsed = CFAbsoluteTimeGetCurrent() - beforeStart

        var cursor = TranscriptCursor()
        var cursorUpdates = 0
        var activeRowEvaluations = 0
        var inactiveRowEvaluations = 0
        var afterAttributedBuilds = 0
        var afterChecksum = 0
        let afterStart = CFAbsoluteTimeGetCurrent()
        for tick in 0..<tickCount {
            let playhead = tickStartTime + Double(tick) * tickInterval
            guard cursor.update(for: playhead, transcript: transcript, phrases: phrases) else { continue }
            cursorUpdates += 1
            for phrase in realizedPhrases {
                if let activeWord = cursor.wordIndex, phrase.contains(activeWord) {
                    activeRowEvaluations += 1
                    let attributed = phrase.attributedText(in: transcript.words, activeWord: activeWord, accent: DS.Palette.accent)
                    afterAttributedBuilds += 1
                    afterChecksum &+= attributed.characters.count
                } else {
                    inactiveRowEvaluations += 1
                    afterChecksum &+= phrase.text.count
                }
            }
        }
        let afterElapsed = CFAbsoluteTimeGetCurrent() - afterStart

        print("Karaoke ticks \(tickCount), rows \(realizedPhrases.count), words \(wordCount), updates \(cursorUpdates)")
        print("Attributed strings \(beforeAttributedBuilds) to \(afterAttributedBuilds), seconds \(beforeElapsed) to \(afterElapsed)")
        XCTAssertEqual(beforeAttributedBuilds, tickCount * realizedPhrases.count)
        XCTAssertLessThan(cursorUpdates, tickCount)
        XCTAssertGreaterThan(inactiveRowEvaluations, 0)
        XCTAssertEqual(afterAttributedBuilds, activeRowEvaluations)
        XCTAssertGreaterThan(afterAttributedBuilds, 0)
        XCTAssertLessThan(afterAttributedBuilds, beforeAttributedBuilds / 10)
        XCTAssertGreaterThan(beforeChecksum, 0)
        XCTAssertGreaterThan(afterChecksum, 0)
        XCTAssertLessThan(afterElapsed, beforeElapsed)
    }
}
