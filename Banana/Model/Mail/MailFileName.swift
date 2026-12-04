#if !BANANA_PUBLIC
import Foundation

enum MailHiddenCharacters {

    static func isDirectionControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    static var joiningPatternsCompile: Bool { JoiningTypes.patterns != nil }

    static func removing(from text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.properties.isDefaultIgnorableCodePoint }) else {
            return text
        }
        var text = text
        if text.unicodeScalars.contains(where: isDirectionControl) {
            var without = String.UnicodeScalarView()
            for scalar in text.unicodeScalars where !isDirectionControl(scalar) { without.append(scalar) }
            text = String(without)
        }
        let s = Array(text.unicodeScalars)
        let n = s.count
        var keep = [Bool](repeating: true, count: n)
        var clusters: (start: [Int], end: [Int])?
        let joining = JoiningTypes()

        var i = 0
        while i < n {
            let scalar = s[i]
            guard scalar.properties.isDefaultIgnorableCodePoint else { i += 1; continue }

            if isDirectionControl(scalar) {
                keep[i] = false
            } else if scalar.properties.isVariationSelector {
                keep[i] = i > 0 && keep[i - 1] && isVisible(s[i - 1])
            } else if scalar.value == 0x200D {
                if clusters == nil { clusters = clusterBounds(of: text, count: n) }
                keep[i] = joinsEmoji(s, at: i, clusters: clusters) || followsVirama(s, keep, at: i)
            } else if scalar.value == 0x200C {
                keep[i] = followsVirama(s, keep, at: i) || joinsLetters(s, at: i, joining)
            } else if (0xE0020...0xE007F).contains(scalar.value) {
                let end = tagRunEnd(s, from: i)
                let keepRun = isFlagTagSequence(s, keep, from: i, to: end)
                for k in i..<end { keep[k] = keepRun }
                i = end
                continue
            } else {
                keep[i] = false
            }
            i += 1
        }

        var kept = String.UnicodeScalarView()
        for (scalar, stays) in zip(s, keep) where stays { kept.append(scalar) }
        return String(kept)
    }

    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        !scalar.properties.isWhitespace && !scalar.properties.isDefaultIgnorableCodePoint
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x80 && scalar.properties.isEmoji
    }

    private static func clusterBounds(of text: String, count: Int) -> (start: [Int], end: [Int]) {
        var starts = [Int](repeating: 0, count: count)
        var ends = [Int](repeating: 0, count: count)
        var offset = 0
        for character in text {
            let size = character.unicodeScalars.count
            for k in offset..<min(offset + size, count) { starts[k] = offset; ends[k] = offset + size }
            offset += size
        }
        return (starts, ends)
    }

    private static func joinsEmoji(_ s: [Unicode.Scalar], at i: Int,
                                   clusters: (start: [Int], end: [Int])?) -> Bool {
        guard let clusters else { return false }
        let first = clusters.start[i], last = clusters.end[i]
        guard i > first, i + 1 < last else { return false }
        var before = i - 1
        while before > first, s[before].properties.isVariationSelector { before -= 1 }
        return isEmoji(s[before]) && isEmoji(s[i + 1])
    }

    private static func followsVirama(_ s: [Unicode.Scalar], _ keep: [Bool], at i: Int) -> Bool {
        i > 0 && keep[i - 1] && s[i - 1].properties.canonicalCombiningClass == .virama
    }

    private static func joinsLetters(_ s: [Unicode.Scalar], at i: Int, _ joining: JoiningTypes) -> Bool {
        var before = i - 1
        var skipped = 0
        while before >= 0, joining.type(of: s[before]) == .transparent {
            before -= 1
            skipped += 1
            if skipped > 8 { return false }
        }
        guard before >= 0 else { return false }
        let left = joining.type(of: s[before])
        guard left == .left || left == .dual else { return false }

        var after = i + 1
        skipped = 0
        while after < s.count, joining.type(of: s[after]) == .transparent {
            after += 1
            skipped += 1
            if skipped > 8 { return false }
        }
        guard after < s.count else { return false }
        let right = joining.type(of: s[after])
        return right == .right || right == .dual
    }

    private static func isTag(_ scalar: Unicode.Scalar) -> Bool { (0xE0020...0xE007F).contains(scalar.value) }

    private static func tagRunEnd(_ s: [Unicode.Scalar], from start: Int) -> Int {
        var end = start
        while end < s.count, isTag(s[end]) { end += 1 }
        return end
    }

    private static func isFlagTagSequence(_ s: [Unicode.Scalar], _ keep: [Bool], from start: Int,
                                          to end: Int) -> Bool {
        guard start > 0, keep[start - 1], s[start - 1].value == 0x1F3F4, end - start >= 2,
              s[end - 1].value == 0xE007F else { return false }
        return s[start..<(end - 1)].allSatisfy { $0.value != 0xE007F }
    }

    private enum JoiningType { case left, dual, right, transparent, none }

    private final class JoiningTypes {

        static let patterns: [(JoiningType, NSRegularExpression)]? = {
            let wanted: [(JoiningType, String)] = [(.left, #"\p{jt=L}"#), (.dual, #"\p{jt=D}"#),
                                                   (.right, #"\p{jt=R}"#), (.transparent, #"\p{jt=T}"#)]
            var compiled: [(JoiningType, NSRegularExpression)] = []
            for (type, pattern) in wanted {
                guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
                compiled.append((type, expression))
            }
            return compiled
        }()

        private var known: [UInt32: JoiningType] = [:]

        func type(of scalar: Unicode.Scalar) -> JoiningType {
            if scalar.value < 0x0300 { return .none }
            if let cached = known[scalar.value] { return cached }
            var found = JoiningType.none
            if let patterns = Self.patterns {
                let text = String(scalar)
                let range = NSRange(location: 0, length: text.utf16.count)
                for (type, expression) in patterns
                where expression.firstMatch(in: text, options: [], range: range) != nil {
                    found = type
                    break
                }
            }
            known[scalar.value] = found
            return found
        }
    }
}

enum MailFileName {

    static let fallback = "Attachment"

    static let maxBytes = 255

    static let maxExtensionBytes = 32

    static func safe(_ name: String) -> String {
        var visible = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if isSeparator(scalar) { continue }
            if scalar.properties.isWhitespace { visible.append(" "); continue }
            if scalar.properties.generalCategory == .control { continue }
            visible.append(scalar)
        }
        let cleaned = Array(MailHiddenCharacters.removing(from: String(visible)).unicodeScalars)

        var kept: [Unicode.Scalar] = []
        kept.reserveCapacity(min(cleaned.count, 4 * maxBytes))
        var lastWasSpace = true
        for scalar in cleaned {
            if scalar.properties.isWhitespace {
                if !lastWasSpace { kept.append(" "); lastWasSpace = true }
                continue
            }
            kept.append(scalar)
            lastWasSpace = false
        }

        var start = 0
        while start < kept.count, isInert(kept[start], leading: true) { start += 1 }
        var end = kept.count
        while end > start, isInert(kept[end - 1], leading: false) { end -= 1 }

        guard start < end else { return fallback }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: kept[start..<end])
        return fit(String(text))
    }

    private static func fit(_ text: String) -> String {
        guard text.utf8.count > maxBytes else { return text }

        var base = text
        var suffix = ""
        if let dot = text.lastIndex(of: "."), dot != text.startIndex {
            let candidate = String(text[dot...])
            if candidate.utf8.count - 1 <= maxExtensionBytes, !candidate.contains(" "),
               candidate.count > 1 {
                base = String(text[..<dot])
                suffix = candidate
            }
        }

        let room = maxBytes - suffix.utf8.count
        var kept = ""
        var used = 0
        for character in base {
            let size = String(character).utf8.count
            if used + size > room { break }
            kept.append(character)
            used += size
        }
        while kept.unicodeScalars.last == " " { kept.unicodeScalars.removeLast() }
        return kept.isEmpty ? fallback + suffix : kept + suffix
    }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == ":" || scalar.value == 0
    }

    private static func isInert(_ scalar: Unicode.Scalar, leading: Bool) -> Bool {
        if scalar == " " || scalar.properties.isDefaultIgnorableCodePoint { return true }
        return leading && scalar == "."
    }
}

#endif
