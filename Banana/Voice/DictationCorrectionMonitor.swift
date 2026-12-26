#if BANANA_FEATURE_VOICE
import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
#elseif os(iOS)
import UIKit
#endif

struct DictionarySuggestion: Equatable, Hashable, Sendable {
    let observed: String
    let target: String
}

enum DictionaryCorrectionDetector {
    private static let maxTokenCount = 256

    static func suggestion(
        insertedText: String,
        editedText: String,
        knownTerms: Set<String> = [],
        isRecognizedWord: (String) -> Bool = { _ in false }
    ) -> DictionarySuggestion? {
        let oldTokens = tokenize(insertedText)
        let newTokens = tokenize(editedText)
        guard !oldTokens.isEmpty, !newTokens.isEmpty else { return nil }

        var prefix = 0
        while prefix < oldTokens.count, prefix < newTokens.count, oldTokens[prefix] == newTokens[prefix] {
            prefix += 1
        }
        var suffix = 0
        while prefix + suffix < oldTokens.count,
              prefix + suffix < newTokens.count,
              oldTokens[oldTokens.count - 1 - suffix] == newTokens[newTokens.count - 1 - suffix] {
            suffix += 1
        }

        let oldSlice = Array(oldTokens[prefix..<(oldTokens.count - suffix)])
        let newSlice = Array(newTokens[prefix..<(newTokens.count - suffix)])
        guard !oldSlice.isEmpty, !newSlice.isEmpty,
              oldSlice.count <= maxTokenCount, newSlice.count <= maxTokenCount else {
            return nil
        }

        let lowerKnown = Set(knownTerms.map { $0.lowercased() })
        let segments = alignedChangedSpans(from: oldSlice, to: newSlice)
        for segment in segments {
            guard !segment.observed.isEmpty, !segment.target.isEmpty,
                  segment.observed.count <= 2, segment.target.count <= 2 else {
                continue
            }
            let observed = segment.observed.joined(separator: " ")
            let target = segment.target.joined(separator: " ")
            if let valid = validateCandidate(
                observed: observed,
                target: target,
                knownLowerTerms: lowerKnown,
                isRecognizedWord: isRecognizedWord
            ) {
                return valid
            }
        }
        return nil
    }

    private struct ChangeSpan {
        let observed: [String]
        let target: [String]
    }

    private static func alignedChangedSpans(from a: [String], to b: [String]) -> [ChangeSpan] {
        let n = a.count
        let m = b.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        for i in 1...n {
            for j in 1...m {
                if a[i - 1] == b[j - 1] {
                    dp[i][j] = dp[i - 1][j - 1]
                } else {
                    dp[i][j] = min(dp[i - 1][j - 1] + 1, min(dp[i - 1][j] + 1, dp[i][j - 1] + 1))
                }
            }
        }

        enum Step { case equal, change(String?, String?) }
        var steps: [Step] = []
        var i = n
        var j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0, a[i - 1] == b[j - 1], dp[i][j] == dp[i - 1][j - 1] {
                steps.append(.equal)
                i -= 1
                j -= 1
            } else if i > 0, j > 0, dp[i][j] == dp[i - 1][j - 1] + 1 {
                steps.append(.change(a[i - 1], b[j - 1]))
                i -= 1
                j -= 1
            } else if i > 0, dp[i][j] == dp[i - 1][j] + 1 {
                steps.append(.change(a[i - 1], nil))
                i -= 1
            } else {
                steps.append(.change(nil, b[j - 1]))
                j -= 1
            }
        }
        steps.reverse()

        var spans: [ChangeSpan] = []
        var obs: [String] = []
        var tgt: [String] = []
        for step in steps {
            switch step {
            case .equal:
                if !obs.isEmpty || !tgt.isEmpty {
                    spans.append(ChangeSpan(observed: obs, target: tgt))
                    obs.removeAll(keepingCapacity: true)
                    tgt.removeAll(keepingCapacity: true)
                }
            case .change(let o, let t):
                if let o { obs.append(o) }
                if let t { tgt.append(t) }
            }
        }
        if !obs.isEmpty || !tgt.isEmpty {
            spans.append(ChangeSpan(observed: obs, target: tgt))
        }
        return spans
    }

    private static func validateCandidate(
        observed: String,
        target: String,
        knownLowerTerms: Set<String>,
        isRecognizedWord: (String) -> Bool
    ) -> DictionarySuggestion? {
        guard target.count >= 3, target.count <= 48, observed.count >= 2 else { return nil }
        let letterCount = target.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return nil }
        guard !knownLowerTerms.contains(target.lowercased()) else { return nil }

        let specialShape = isSpecialShape(target)
        if observed.caseInsensitiveCompare(target) == .orderedSame && !specialShape {
            return nil
        }

        if !specialShape && !target.contains(" ") {
            let firstUpperOnly = target.first?.isUppercase == true
                && target.dropFirst().allSatisfy { $0.isLowercase }
            if target == target.lowercased() || firstUpperOnly {
                if isRecognizedWord(target.lowercased()) { return nil }
            }
        }

        let obsNorm = observed.lowercased()
        let tgtNorm = target.lowercased()
        let dist = levenshtein(obsNorm, tgtNorm)
        let denom = max(obsNorm.count, tgtNorm.count)
        guard denom > 0 else { return nil }
        let similarity = 1.0 - Float(dist) / Float(denom)

        if specialShape {
            let sameStart = obsNorm.first == tgtNorm.first || consonantStartCompatible(obsNorm.first, tgtNorm.first)
            guard similarity >= 0.45 && (sameStart || similarity >= 0.60) else { return nil }
        } else {
            guard similarity >= 0.60 else { return nil }
        }

        return DictionarySuggestion(observed: observed, target: target)
    }

    private static func isSpecialShape(_ term: String) -> Bool {
        let letters = term.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let upperCount = letters.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        let hasInternalUpper = term.dropFirst().unicodeScalars.contains { CharacterSet.uppercaseLetters.contains($0) }
        let hasDigit = term.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        return (upperCount >= 2 && upperCount == letters.count) || hasInternalUpper || hasDigit
    }

    private static func consonantStartCompatible(_ a: Character?, _ b: Character?) -> Bool {
        guard let a, let b else { return false }
        if a == b { return true }
        let groups: [Set<Character>] = [["c", "k", "q", "s"], ["f", "p"], ["g", "j"], ["v", "w"]]
        return groups.contains { $0.contains(a) && $0.contains(b) }
    }

    private static func tokenize(_ text: String) -> [String] {
        let trimmedChars = CharacterSet.alphanumerics.inverted
        return text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let core = String(raw).trimmingCharacters(in: trimmedChars)
            return core.isEmpty ? nil : core
        }
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a)
        let t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var row = Array(0...t.count)
        for i in 1...s.count {
            var next = [i] + Array(repeating: 0, count: t.count)
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                next[j] = min(next[j - 1] + 1, row[j] + 1, row[j - 1] + cost)
            }
            row = next
        }
        return row[t.count]
    }
}

@MainActor
final class InAppDictationCorrectionTracker {
    private var baselineText: String?
    private var trackingDeadline: Date?
    private var debounceTask: Task<Void, Never>?
    private var expiration: Task<Void, Never>?

    var isTracking: Bool {
        guard let deadline = trackingDeadline else { return false }
        guard Date() <= deadline else {
            cancel()
            return false
        }
        return baselineText != nil
    }

    func recordInsertion(_ fullTextAfterInsertion: String, window: TimeInterval = 30) {
        cancel()
        baselineText = fullTextAfterInsertion
        trackingDeadline = Date().addingTimeInterval(window)
        expiration = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(window))
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    func textDidChange(to currentText: String) {
        guard let baseline = baselineText, let deadline = trackingDeadline else { return }
        if Date() > deadline {
            cancel()
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self,
                  let activeBaseline = self.baselineText,
                  let activeDeadline = self.trackingDeadline,
                  Date() <= activeDeadline else { return }
            let vocab = VoiceVocabulary.shared
            let known = Set((vocab.customTerms + vocab.suppressedTerms).map { $0.lowercased() })
            if let candidate = DictionaryCorrectionDetector.suggestion(
                insertedText: activeBaseline,
                editedText: currentText,
                knownTerms: known,
                isRecognizedWord: Self.isSpellCheckWord
            ) {
                self.cancel()
                ToastCenter.shared.present("Add \u{201C}\(candidate.target)\u{201D} to vocabulary?", actionTitle: "Add") {
                    VoiceVocabulary.shared.addTerm(candidate.target)
                    VoiceVocabulary.shared.addAlias(observed: candidate.observed, target: candidate.target)
                }
            }
        }
    }

    func cancel() {
        expiration?.cancel()
        expiration = nil
        debounceTask?.cancel()
        debounceTask = nil
        baselineText = nil
        trackingDeadline = nil
    }

    static func isSpellCheckWord(_ word: String) -> Bool {
        #if os(macOS)
        return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0).location == NSNotFound
        #elseif os(iOS)
        return UITextChecker().rangeOfMisspelledWord(
            in: word,
            range: NSRange(location: 0, length: word.utf16.count),
            startingAt: 0,
            wrap: false,
            language: "en"
        ).location == NSNotFound
        #else
        return false
        #endif
    }
}

#if os(macOS)
@MainActor
final class SystemDictationCorrectionWatcher {
    private final class SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
    }

    private var task: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?

    func watch(
        targetPID: pid_t,
        element: AXUIElement,
        baselineValue: String,
        onSuggestion: @escaping @MainActor (DictionarySuggestion) -> Void
    ) {
        cancel()
        guard AXIsProcessTrusted() else { return }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != targetPID {
                Task { @MainActor in self?.cancel() }
            }
        }

        let boxed = SendableAXElement(element)
        task = Task { @MainActor [weak self] in
            let nonSecure = await Task.detached(priority: .utility) {
                MacPasteTransactionController.isNonSecureElement(boxed.element)
            }.value
            guard nonSecure, !Task.isCancelled else {
                self?.cancel()
                return
            }
            for delaySeconds in [4, 6] {
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard !Task.isCancelled, let self else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { continue }
                let currentValue = await Self.readValueAsync(from: boxed.element)
                guard let currentValue, currentValue != baselineValue else { continue }
                let vocab = VoiceVocabulary.shared
                let known = Set((vocab.customTerms + vocab.suppressedTerms).map { $0.lowercased() })
                if let candidate = DictionaryCorrectionDetector.suggestion(
                    insertedText: baselineValue,
                    editedText: currentValue,
                    knownTerms: known,
                    isRecognizedWord: InAppDictationCorrectionTracker.isSpellCheckWord
                ) {
                    self.cancel()
                    onSuggestion(candidate)
                    return
                }
            }
            self?.cancel()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    static func readValueAsync(from element: AXUIElement) async -> String? {
        let boxed = SendableAXElement(element)
        return await Task.detached(priority: .utility) {
            MacPasteTransactionController.readTextValue(from: boxed.element)
        }.value
    }
}
#endif
#endif
