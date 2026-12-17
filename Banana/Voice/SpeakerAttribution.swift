#if BANANA_FEATURE_VOICE
#if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
import Foundation

enum SpeakerAttribution {
    static let minimumLocalSpeakerSeconds: TimeInterval = 5.0
    static let nearestSpeakerMaxGapSeconds: TimeInterval = 2.0
    static let echoDedupWindowSeconds: TimeInterval = 0.6
    static let echoDedupMinWords = 3

    static func significantSpeakerIDs(in turns: [SpeakerTurn]) -> Set<Int> {
        var durationBySpeaker: [Int: TimeInterval] = [:]
        var total: TimeInterval = 0
        for turn in turns {
            let dur = max(0, turn.end - turn.start)
            guard dur > 0 else { continue }
            durationBySpeaker[turn.speaker, default: 0] += dur
            total += dur
        }
        guard total > 0 else { return [] }
        return Set(durationBySpeaker.filter { $0.value >= minimumLocalSpeakerSeconds }.keys)
    }

    static func labelWordsByOverlap(
        _ words: [TranscriptWord],
        with turns: [SpeakerTurn],
        nearestFallbackGap: TimeInterval? = SpeakerAttribution.nearestSpeakerMaxGapSeconds
    ) -> [TranscriptWord] {
        guard !turns.isEmpty else { return words }
        let sortedTurns = turns.sorted { $0.start < $1.start }
        return words.map { word in
            var copy = word
            copy.speaker = speakerID(for: word, in: sortedTurns, nearestFallbackGap: nearestFallbackGap)
            return copy
        }
    }

    static func speakerID(
        for word: TranscriptWord,
        in sortedTurns: [SpeakerTurn],
        nearestFallbackGap: TimeInterval? = SpeakerAttribution.nearestSpeakerMaxGapSeconds
    ) -> Int? {
        let wStart = word.start
        let wEnd = max(word.end, word.start + 0.05)

        var overlapBySpeaker: [Int: TimeInterval] = [:]
        for turn in sortedTurns {
            let overlapStart = max(wStart, turn.start)
            let overlapEnd = min(wEnd, turn.end)
            if overlapEnd > overlapStart {
                overlapBySpeaker[turn.speaker, default: 0] += (overlapEnd - overlapStart)
            }
        }
        if let best = overlapBySpeaker.max(by: {
            if abs($0.value - $1.value) > 1e-6 { return $0.value < $1.value }
            return $0.key > $1.key
        }) {
            return best.key
        }

        guard let maxGap = nearestFallbackGap else { return nil }

        var nearestSpeaker: Int?
        var smallestGap = maxGap
        for turn in sortedTurns {
            let gap: TimeInterval
            if wEnd < turn.start {
                gap = turn.start - wEnd
            } else if wStart > turn.end {
                gap = wStart - turn.end
            } else {
                gap = 0
            }
            if gap <= smallestGap {
                smallestGap = gap
                nearestSpeaker = turn.speaker
            }
        }
        return nearestSpeaker
    }

    static func mergeDualChannel(
        micWords: [TranscriptWord],
        micDiarization: [SpeakerTurn]?,
        systemWords: [TranscriptWord],
        systemDiarization: [SpeakerTurn]?,
        meLabel: String = "You"
    ) -> (words: [TranscriptWord], speakerNames: [Int: String]) {
        var speakerNames: [Int: String] = [:]
        let filteredMicWords = deduplicateResidualEcho(micWords: micWords, systemWords: systemWords)

        let labeledMic: [TranscriptWord]
        let nextRemoteStartID: Int
        if let micDiarization {
            let significant = significantSpeakerIDs(in: micDiarization)
            if significant.count > 1 {
                let filteredTurns = micDiarization.filter { significant.contains($0.speaker) }
                let dominant = dominantSpeakerID(in: filteredTurns)
                var mapping: [Int: Int] = [:]
                if let dominant {
                    mapping[dominant] = 0
                    speakerNames[0] = meLabel
                }
                for id in significant.sorted() where mapping[id] == nil {
                    mapping[id] = mapping.count
                }
                let rawLabeled = labelWordsByOverlap(filteredMicWords, with: filteredTurns)
                labeledMic = rawLabeled.map { word in
                    var copy = word
                    copy.speaker = word.speaker.flatMap { mapping[$0] } ?? 0
                    return copy
                }
                nextRemoteStartID = max(1, mapping.count)
            } else {
                if !filteredMicWords.isEmpty { speakerNames[0] = meLabel }
                labeledMic = filteredMicWords.map { word in
                    var copy = word
                    copy.speaker = 0
                    return copy
                }
                nextRemoteStartID = 1
            }
        } else {
            if !filteredMicWords.isEmpty { speakerNames[0] = meLabel }
            labeledMic = filteredMicWords.map { word in
                var copy = word
                copy.speaker = 0
                return copy
            }
            nextRemoteStartID = 1
        }

        let labeledSystem: [TranscriptWord]
        if !systemWords.isEmpty {
            if let systemDiarization, !systemDiarization.isEmpty {
                let rawLabeled = labelWordsByOverlap(systemWords, with: systemDiarization)
                var seenRemote: [Int: Int] = [:]
                var nextID = nextRemoteStartID
                labeledSystem = rawLabeled.map { word in
                    var copy = word
                    if let raw = word.speaker {
                        if let mapped = seenRemote[raw] {
                            copy.speaker = mapped
                        } else {
                            let assigned = nextID
                            seenRemote[raw] = assigned
                            nextID += 1
                            copy.speaker = assigned
                        }
                    } else {
                        copy.speaker = nextRemoteStartID
                    }
                    return copy
                }
            } else {
                labeledSystem = systemWords.map { word in
                    var copy = word
                    copy.speaker = nextRemoteStartID
                    return copy
                }
            }
        } else {
            labeledSystem = []
        }

        let merged = (labeledMic + labeledSystem).sorted { lhs, rhs in
            if abs(lhs.start - rhs.start) > 1e-4 { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        return (merged, speakerNames)
    }

    static func applyCalendarAttendeeNames(
        speakerNames: [Int: String],
        words: [TranscriptWord],
        attendees: [String],
        meLabel: String = "You",
        currentUserNames: [String] = []
    ) -> [Int: String] {
        var remoteIDs: [Int] = []
        var seenRemote = Set<Int>()
        for word in words {
            if let speaker = word.speaker,
               speaker != 0,
               speakerNames[speaker] == nil,
               seenRemote.insert(speaker).inserted {
                remoteIDs.append(speaker)
            }
        }
        guard remoteIDs.count == 1 else {
            return speakerNames
        }

        var excluded = Set(currentUserNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        excluded.insert(meLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        excluded.insert("you")

        var otherAttendees: [String] = []
        var seenNames = Set<String>()
        for raw in attendees {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !excluded.contains(key), seenNames.insert(key).inserted else { continue }
            otherAttendees.append(trimmed)
        }
        guard otherAttendees.count == 1 else {
            return speakerNames
        }

        var updated = speakerNames
        updated[remoteIDs[0]] = otherAttendees[0]
        return updated
    }

    private static func dominantSpeakerID(in turns: [SpeakerTurn]) -> Int? {
        var totals: [Int: TimeInterval] = [:]
        for turn in turns {
            totals[turn.speaker, default: 0] += max(0, turn.end - turn.start)
        }
        return totals.max(by: {
            if abs($0.value - $1.value) > 1e-6 { return $0.value < $1.value }
            return $0.key > $1.key
        })?.key
    }

    static func deduplicateResidualEcho(micWords: [TranscriptWord], systemWords: [TranscriptWord]) -> [TranscriptWord] {
        guard micWords.count >= echoDedupMinWords, systemWords.count >= echoDedupMinWords else {
            return micWords
        }
        let micNormalized = micWords.map { normalizedToken($0.text) }
        let sysNormalized = systemWords.map { normalizedToken($0.text) }
        var droppedIndices = Set<Int>()

        var micIndex = 0
        while micIndex <= micWords.count - echoDedupMinWords {
            let maxLen = min(12, micWords.count - micIndex)
            var matchedLength = 0
            for length in stride(from: maxLen, through: echoDedupMinWords, by: -1) {
                let slice = Array(micNormalized[micIndex..<(micIndex + length)])
                guard slice.allSatisfy({ !$0.isEmpty }) else { continue }
                let mStart = micWords[micIndex].start
                let mEnd = micWords[micIndex + length - 1].end
                if containsMatchingRun(slice, in: sysNormalized, systemWords: systemWords, windowStart: mStart - echoDedupWindowSeconds, windowEnd: mEnd + echoDedupWindowSeconds) {
                    matchedLength = length
                    break
                }
            }
            if matchedLength >= echoDedupMinWords {
                for offset in 0..<matchedLength {
                    droppedIndices.insert(micIndex + offset)
                }
                micIndex += matchedLength
            } else {
                micIndex += 1
            }
        }

        guard !droppedIndices.isEmpty else { return micWords }
        return micWords.enumerated().compactMap { droppedIndices.contains($0.offset) ? nil : $0.element }
    }

    private static func containsMatchingRun(
        _ needle: [String],
        in sysTokens: [String],
        systemWords: [TranscriptWord],
        windowStart: TimeInterval,
        windowEnd: TimeInterval
    ) -> Bool {
        let len = needle.count
        guard sysTokens.count >= len else { return false }
        for idx in 0...(sysTokens.count - len) {
            let sysStart = systemWords[idx].start
            let sysEnd = systemWords[idx + len - 1].end
            if sysEnd < windowStart { continue }
            if sysStart > windowEnd { break }
            if Array(sysTokens[idx..<(idx + len)]) == needle {
                return true
            }
        }
        return false
    }

    private static func normalizedToken(_ text: String) -> String {
        let chars = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return chars
    }
}
#endif
#endif
