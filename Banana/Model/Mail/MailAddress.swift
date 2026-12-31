#if !BANANA_PUBLIC
import Foundation

enum MailAddressRules {

    static let maxAddressBytes = 320

    static let maxNameCharacters = 256

    static func isValid(_ address: String) -> Bool {
        normalized(address) != nil
    }

    static func normalized(_ address: String) -> String? {
        guard !address.isEmpty, address.utf8.count <= maxAddressBytes else { return nil }

        let scalars = Array(address.unicodeScalars)
        var at: Int?
        for (offset, scalar) in scalars.enumerated() where scalar == "@" {
            if at != nil { return nil }
            at = offset
        }
        guard let at, at > 0, at < scalars.count - 1 else { return nil }

        let local = scalars[..<at]
        guard isAllowedLocalPart(local) else { return nil }
        guard let host = asciiHost(scalars[(at + 1)...]) else { return nil }
        return String(String.UnicodeScalarView(local)) + "@" + host
    }

    static func displayName(_ name: String?, address: String) -> String? {
        guard let name else { return nil }
        let shown = singleSpaced(cleaned(name))
        guard !shown.isEmpty, shown.unicodeScalars.count <= maxNameCharacters else { return nil }

        let folded = shown.precomposedStringWithCompatibilityMapping
        for text in [shown, folded] where text.unicodeScalars.contains(where: isAddressPunctuation) {
            return nil
        }
        if readsAsURL(folded) { return nil }
        if MailScripts.hasWordMixingLookAlikeScripts(shown) { return nil }
        return shown
    }

    static func cleaned(_ text: String) -> String {
        MailHiddenCharacters.removing(from: text)
    }

    private static func isAddressPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "@" || scalar == "<" || scalar == ">"
    }

    private static func isLetterMarkOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber:
            return true
        default:
            return false
        }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    private static func isAllowedASCIILocal(_ value: UInt32) -> Bool {
        switch value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            return true
        case 0x21, 0x23...0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x2F, 0x3D, 0x3F, 0x5E...0x60, 0x7B...0x7E:
            return true
        default:
            return false
        }
    }

    private static func isAllowedLocalPart(_ local: ArraySlice<Unicode.Scalar>) -> Bool {
        var hasNonASCII = false
        for scalar in local {
            if scalar.value < 0x80 {
                guard isAllowedASCIILocal(scalar.value) else { return false }
            } else {
                hasNonASCII = true
                guard isLetterMarkOrDigit(scalar), !scalar.properties.isDefaultIgnorableCodePoint
                else { return false }
            }
        }
        guard hasNonASCII else { return true }
        guard let first = local.first, !isMark(first) else { return false }
        let text = String(String.UnicodeScalarView(local))
        guard isStableUnderFolding(text) else { return false }
        return !MailScripts.hasWordMixingLookAlikeScripts(text)
    }

    private static func asciiHost(_ domain: ArraySlice<Unicode.Scalar>) -> String? {
        var hasNonASCII = false
        for scalar in domain {
            if scalar.value < 0x80 {
                switch scalar.value {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F: continue
                default: return nil
                }
            }
            hasNonASCII = true
            guard isLetterMarkOrDigit(scalar), !scalar.properties.isDefaultIgnorableCodePoint
            else { return nil }
        }
        var host = String(String.UnicodeScalarView(domain))
        if hasNonASCII {
            guard isStableUnderFolding(host) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            guard let encoded = components.encodedHost else { return nil }
            host = encoded
        }
        host = host.lowercased()
        guard host.utf8.count <= 253 else { return nil }
        var labels = 0
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            guard !label.isEmpty, label.utf8.count <= 63 else { return nil }
            for byte in label.utf8 {
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                     UInt8(ascii: "-"), UInt8(ascii: "_"):
                    continue
                default:
                    return nil
                }
            }
            labels += 1
        }
        return labels >= 2 ? host : nil
    }

    private static func isStableUnderFolding(_ text: String) -> Bool {
        text.precomposedStringWithCompatibilityMapping.unicodeScalars.elementsEqual(text.unicodeScalars)
    }

    static func singleSpaced(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.append(scalar)
        }
        return String(out)
    }

    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func readsAsURL(_ text: String) -> Bool {
        if text.contains("://") { return true }
        guard let detector = linkDetector else { return false }
        let lowered = text.lowercased()
        let range = NSRange(location: 0, length: (lowered as NSString).length)
        return detector.firstMatch(in: lowered, options: [], range: range) != nil
    }
}

enum MailScripts {

    private static let patterns: [NSRegularExpression]? = {
        var compiled: [NSRegularExpression] = []
        for pattern in [#"\p{Script=Latin}"#, #"\p{Script=Cyrillic}"#, #"\p{Script=Greek}"#] {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
            compiled.append(expression)
        }
        return compiled
    }()

    static var patternsCompile: Bool { patterns != nil }

    static func hasWordMixingLookAlikeScripts(_ text: String) -> Bool {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x80 }) else { return false }
        guard let patterns else { return true }

        var word = String.UnicodeScalarView()
        var wordHasNonASCII = false
        func mixes() -> Bool {
            defer { word = String.UnicodeScalarView(); wordHasNonASCII = false }
            guard wordHasNonASCII else { return false }
            let string = String(word)
            let range = NSRange(location: 0, length: string.utf16.count)
            var scripts = 0
            for expression in patterns where expression.firstMatch(in: string, options: [], range: range) != nil {
                scripts += 1
            }
            return scripts > 1
        }
        for scalar in text.unicodeScalars {
            if isWordCharacter(scalar) {
                word.append(scalar)
                if scalar.value >= 0x80 { wordHasNonASCII = true }
            } else if mixes() {
                return true
            }
        }
        return mixes()
    }

    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber:
            return true
        default:
            return false
        }
    }
}

struct MailAddress: Hashable, Sendable {
    var name: String?
    var address: String

    var key: String { address.lowercased() }

    var domain: String {
        guard let at = address.lastIndex(of: "@") else { return "" }
        return String(address[address.index(after: at)...]).lowercased()
    }
}

struct MailAddressList: Equatable, Sendable {

    enum Item: Equatable, Sendable {
        case mailbox(MailAddress)
        case emptyGroup(String)
        case unreadable(String)
    }

    var items: [Item]
    var isComplete: Bool
    var hasGroup: Bool = false

    var mailboxes: [MailAddress] {
        items.compactMap { if case .mailbox(let mailbox) = $0 { return mailbox } else { return nil } }
    }

    var hasUnreadable: Bool {
        items.contains { if case .unreadable = $0 { return true } else { return false } }
    }

    static let empty = MailAddressList(items: [], isComplete: true)

    static let maxInputCharacters = 262_144

    static let maxUnreadableCharacters = 200

    static func parse(_ text: String, isComplete: Bool = true) -> MailAddressList {
        var scalars = Array(text.unicodeScalars)
        var complete = isComplete
        if scalars.count > maxInputCharacters {
            scalars.removeSubrange(maxInputCharacters...)
            complete = false
        }
        var reader = Reader(scalars)
        reader.run()
        var items = reader.items
        if !complete, !items.isEmpty { items.removeLast() }
        return MailAddressList(items: items, isComplete: complete, hasGroup: reader.sawGroup)
    }

    private struct Word {
        var text: String
        var quoted: Bool
    }

    private struct Reader {
        let s: [Unicode.Scalar]
        var items: [Item] = []
        private(set) var sawGroup = false

        private var closeOfComment: [Int]
        private var hasParens = false
        private var noMoreQuotes = false
        private var noMoreAngleCloses = false

        private var words: [Word] = []
        private var comments: [String] = []
        private var angle: String?
        private var unquotedWordsWithAt = 0
        private var group: String?
        private var groupMembers = 0

        init(_ scalars: [Unicode.Scalar]) {
            s = scalars
            hasParens = scalars.contains("(")
            closeOfComment = hasParens ? Array(repeating: -1, count: scalars.count) : []
            var open: [Int] = []
            var i = 0
            while hasParens, i < scalars.count {
                switch scalars[i] {
                case "\\": i += 1
                case "(": open.append(i)
                case ")": if let start = open.popLast() { closeOfComment[start] = i }
                default: break
                }
                i += 1
            }
        }

        mutating func run() {
            var i = 0
            let n = s.count
            while i < n {
                let c = s[i]
                if isSpace(c) { i += 1; continue }
                switch c {
                case ",":
                    flush(); i += 1
                case ";":
                    flush()
                    if group != nil { endGroup() }
                    i += 1
                case "(" where commentClose(at: i) >= 0:
                    let close = commentClose(at: i)
                    comments.append(commentText(from: i + 1, to: close))
                    i = close + 1
                case "\"" where !noMoreQuotes:
                    if let end = closingQuote(after: i) {
                        pushWord(quotedText(from: i + 1, to: end), quoted: true)
                        i = end + 1
                    } else {
                        noMoreQuotes = true
                        i = atom(from: i)
                    }
                case "<" where !noMoreAngleCloses:
                    if let end = closingAngle(after: i) {
                        pushAngle(String(String.UnicodeScalarView(s[(i + 1)..<end])))
                        i = end + 1
                    } else {
                        noMoreAngleCloses = true
                        i = atom(from: i)
                    }
                case ":" where startsGroup():
                    startGroup(); i += 1
                default:
                    i = atom(from: i)
                }
            }
            flush()
            if group != nil { endGroup() }
        }

        private func commentClose(at i: Int) -> Int { hasParens ? closeOfComment[i] : -1 }

        private func isSpace(_ c: Unicode.Scalar) -> Bool {
            c.properties.isWhitespace || c.properties.generalCategory == .control
        }

        private func endsAtom(_ c: Unicode.Scalar) -> Bool {
            switch c {
            case ",", ";", "\"", "(", "<", ":": return true
            default: return isSpace(c)
            }
        }

        private mutating func atom(from start: Int) -> Int {
            var j = start + 1
            while j < s.count, !endsAtom(s[j]) { j += 1 }
            pushWord(String(String.UnicodeScalarView(s[start..<j])), quoted: false)
            return j
        }

        private func closingQuote(after open: Int) -> Int? {
            var j = open + 1
            while j < s.count {
                if s[j] == "\\" { j += 2; continue }
                if s[j] == "\"" { return j }
                j += 1
            }
            return nil
        }

        private func closingAngle(after open: Int) -> Int? {
            var j = open + 1
            while j < s.count { if s[j] == ">" { return j }; j += 1 }
            return nil
        }

        private func quotedText(from start: Int, to end: Int) -> String {
            var out = String.UnicodeScalarView()
            var j = start
            while j < end {
                if s[j] == "\\", j + 1 < end { j += 1 }
                out.append(s[j])
                j += 1
            }
            return String(out)
        }

        private func commentText(from start: Int, to end: Int) -> String {
            quotedText(from: start, to: end)
        }

        private mutating func pushWord(_ text: String, quoted: Bool) {
            if angle != nil { flush() }
            words.append(Word(text: text, quoted: quoted))
            if !quoted, text.contains("@") { unquotedWordsWithAt += 1 }
        }

        private mutating func pushAngle(_ content: String) {
            if angle != nil { flush() }
            angle = content
        }

        private func startsGroup() -> Bool {
            group == nil && angle == nil && !words.isEmpty && unquotedWordsWithAt == 0
        }

        private mutating func startGroup() {
            group = name(from: words, comments: comments) ?? ""
            sawGroup = true
            words = []
            comments = []
            unquotedWordsWithAt = 0
            groupMembers = 0
        }

        private mutating func endGroup() {
            if groupMembers == 0, let name = group { items.append(.emptyGroup(name)) }
            group = nil
            groupMembers = 0
        }

        private mutating func flush() {
            defer { words = []; comments = []; angle = nil; unquotedWordsWithAt = 0 }
            let hadAnything = !words.isEmpty || !comments.isEmpty || angle != nil
            guard hadAnything else { return }

            let wordTexts = words.map(\.text)
            if let angle {
                emit(address: angle, name: name(from: words, comments: comments),
                     unreadableText: (wordTexts + ["<" + angle + ">"]).joined(separator: " "))
                return
            }

            let candidates = words.indices.filter {
                !words[$0].quoted && MailAddressRules.normalized(words[$0].text) != nil
            }
            switch candidates.count {
            case 1:
                let at = candidates[0]
                var rest = words
                rest.remove(at: at)
                emit(address: words[at].text, name: name(from: rest, comments: comments),
                     unreadableText: wordTexts.joined(separator: " "))
            default:
                let text = (words.isEmpty ? comments : wordTexts).joined(separator: " ")
                if !text.isEmpty { addUnreadable(text) }
            }
        }

        private mutating func emit(address raw: String, name: String?, unreadableText: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let address = MailAddressRules.normalized(trimmed) {
                items.append(.mailbox(MailAddress(name: name, address: address)))
                if group != nil { groupMembers += 1 }
            } else {
                addUnreadable(unreadableText)
            }
        }

        private mutating func addUnreadable(_ text: String) {
            let cleaned = MailHeaderText.display(MailHeaderText.decodeEncodedWords(text))
            let cut = String(String.UnicodeScalarView(
                cleaned.unicodeScalars.prefix(MailAddressList.maxUnreadableCharacters)))
            guard !cut.isEmpty else { return }
            items.append(.unreadable(cut))
            if group != nil { groupMembers += 1 }
        }

        private func name(from words: [Word], comments: [String]) -> String? {
            let source = words.isEmpty ? comments : words.map(\.text)
            guard !source.isEmpty else { return nil }
            let text = MailAddressRules.singleSpaced(MailHeaderText.display(
                MailHeaderText.decodeEncodedWords(source.joined(separator: " "))))
            return text.isEmpty ? nil : text
        }
    }
}

enum MailHeaderText {

    static func unstructured(_ value: String) -> String {
        display(decodeEncodedWords(unfold(value)))
    }

    static func unfold(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else { return value }
        let scalars = Array(value.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            guard c == "\r" || c == "\n" else { out.append(c); i += 1; continue }
            var next = i + 1
            if c == "\r", next < scalars.count, scalars[next] == "\n" { next += 1 }
            if next < scalars.count, scalars[next] == " " || scalars[next] == "\t" {
                i = next
            } else {
                out.append(" ")
                i = next
            }
        }
        return String(out)
    }

    static func display(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        let needsWork = scalars.contains { needsDisplayWork($0) }
        if needsWork {
            var mapped: [Unicode.Scalar] = []
            mapped.reserveCapacity(scalars.count)
            for scalar in scalars {
                switch scalar.properties.generalCategory {
                case .control:
                    if scalar.properties.isWhitespace { mapped.append(" ") }
                case .lineSeparator, .paragraphSeparator:
                    mapped.append(" ")
                default:
                    mapped.append(scalar)
                }
            }
            let cleaned = MailHiddenCharacters.removing(from: String(String.UnicodeScalarView(mapped)))
            scalars = Array(cleaned.unicodeScalars)
        }
        var start = 0
        var end = scalars.count
        while start < end, scalars[start].properties.isWhitespace { start += 1 }
        while end > start, scalars[end - 1].properties.isWhitespace { end -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[start..<end])
        return String(out)
    }

    private static func needsDisplayWork(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    static let maxEncodedWordCharacters = 1_024

    static func decodeEncodedWords(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        let s = Array(text.unicodeScalars)
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var pendingSpace: [Unicode.Scalar] = []
        var run: Run?

        func flushRun() {
            guard let finished = run else { return }
            out.append(contentsOf: finished.decoded().unicodeScalars)
            run = nil
        }

        var i = 0
        while i < s.count {
            if s[i] == "=", i + 1 < s.count, s[i + 1] == "?", let word = encodedWord(in: s, at: i) {
                if let charset = run?.charset {
                    if charset == word.charset {
                        run?.append(word)
                    } else {
                        flushRun()
                        run = Run(word)
                    }
                } else {
                    out.append(contentsOf: pendingSpace)
                    run = Run(word)
                }
                pendingSpace = []
                i = word.end
                continue
            }
            if s[i].properties.isWhitespace {
                pendingSpace.append(s[i])
                i += 1
                continue
            }
            flushRun()
            out.append(contentsOf: pendingSpace)
            pendingSpace = []
            out.append(s[i])
            i += 1
        }
        flushRun()
        out.append(contentsOf: pendingSpace)
        return String(String.UnicodeScalarView(out))
    }

    private struct Word {
        let charset: String
        let bytes: [UInt8]
        let end: Int
    }

    private struct Run {
        let charset: String
        var bytes: [UInt8]
        init(_ word: Word) {
            charset = word.charset
            bytes = word.bytes
        }
        mutating func append(_ word: Word) {
            bytes += word.bytes
        }
        func decoded() -> String {
            MailCharset.text(bytes, charset: charset)
        }
    }

    private static func encodedWord(in s: [Unicode.Scalar], at start: Int) -> Word? {
        let limit = min(s.count, start + maxEncodedWordCharacters)
        var j = start + 2

        let charsetStart = j
        while j < limit, s[j] != "?", !s[j].properties.isWhitespace { j += 1 }
        guard j < limit, s[j] == "?", j > charsetStart else { return nil }
        let rawCharset = String(String.UnicodeScalarView(s[charsetStart..<j]))
        j += 1

        guard j + 1 < limit, s[j + 1] == "?" else { return nil }
        let kind = s[j]
        j += 2

        let textStart = j
        while j < limit, s[j] != "?", !s[j].properties.isWhitespace { j += 1 }
        guard j + 1 < limit, s[j] == "?", s[j + 1] == "=" else { return nil }
        let text = s[textStart..<j]
        let end = j + 2

        guard let charset = MailCharset.canonicalName(rawCharset) else { return nil }
        let bytes: [UInt8]?
        switch kind {
        case "B", "b": bytes = decodeB(text)
        case "Q", "q": bytes = decodeQ(text)
        default: bytes = nil
        }
        guard let bytes else { return nil }
        return Word(charset: charset, bytes: bytes, end: end)
    }

    private static func decodeB(_ text: ArraySlice<Unicode.Scalar>) -> [UInt8]? {
        var ascii = [UInt8]()
        ascii.reserveCapacity(text.count + 3)
        for scalar in text {
            guard scalar.value < 0x80 else { return nil }
            ascii.append(UInt8(scalar.value))
        }
        while ascii.count % 4 != 0 { ascii.append(UInt8(ascii: "=")) }
        guard let data = Data(base64Encoded: Data(ascii)) else { return nil }
        return [UInt8](data)
    }

    private static func decodeQ(_ text: ArraySlice<Unicode.Scalar>) -> [UInt8]? {
        let s = Array(text)
        var bytes = [UInt8]()
        bytes.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            let c = s[i]
            guard c.value < 0x80 else { return nil }
            if c == "_" {
                bytes.append(0x20)
            } else if c == "=", i + 2 < s.count, let high = hex(s[i + 1]), let low = hex(s[i + 2]) {
                bytes.append(high << 4 | low)
                i += 2
            } else {
                bytes.append(UInt8(c.value))
            }
            i += 1
        }
        return bytes
    }

    private static func hex(_ c: Unicode.Scalar) -> UInt8? {
        switch c.value {
        case 0x30...0x39: return UInt8(c.value - 0x30)
        case 0x41...0x46: return UInt8(c.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(c.value - 0x61 + 10)
        default: return nil
        }
    }
}

enum MailCharset {

    static func canonicalName(_ name: String) -> String? {
        var base = name
        if let star = base.firstIndex(of: "*") { base = String(base[..<star]) }
        base = base.lowercased()
        guard !base.isEmpty, base.utf8.count <= 64 else { return nil }
        return base == "utf8" ? "utf-8" : base
    }

    static func encoding(named name: String) -> String.Encoding? {
        guard let base = canonicalName(name) else { return nil }
        if base == "utf-8" { return .utf8 }
        let cf = CFStringConvertIANACharSetNameToEncoding(base as CFString)
        guard cf != CFStringEncoding(kCFStringEncodingInvalidId) else { return nil }
        let raw = CFStringConvertEncodingToNSStringEncoding(cf)
        guard raw != 0, raw != UInt(kCFStringEncodingInvalidId) else { return nil }
        return String.Encoding(rawValue: raw)
    }

    static func text(_ bytes: [UInt8], charset: String?) -> String {
        if let charset, let encoding = encoding(named: charset) {
            if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
            if (encoding == .isoLatin1 || encoding == .windowsCP1252 || encoding == .ascii),
               hasHighUTF8PunctuationOrEmoji(bytes),
               let utf8 = String(data: Data(bytes), encoding: .utf8) {
                return utf8
            }
            if let text = String(data: Data(bytes), encoding: encoding) { return text }
        }
        return unknownCharsetText(bytes)
    }

    static func recoverUTF8Text(_ text: String) -> String {
        recoverCP1252Mojibake(text)
    }

    static func recoverUTF8HTML(_ html: String) -> String {
        let cp1252Fixed = recoverCP1252Mojibake(html)
        if cp1252Fixed != html { return cp1252Fixed }
        var input = html
        let mayNeedRepair = input.withUTF8 { bytes in
            guard let start = bytes.baseAddress else { return false }
            return memchr(start, 0xc3, bytes.count) != nil
        }
        guard mayNeedRepair else { return html }
        let misplacedSpace = "Â\u{00A0}"
        guard let first = html.range(of: misplacedSpace, options: .literal),
              html.range(of: misplacedSpace, options: .literal, range: first.upperBound..<html.endIndex) != nil,
              html.prefix(4_096).range(of: #"(?i)<meta\s+[^<>]{0,512}\bcharset\s*=\s*["']?utf-?8\b"#,
                                       options: .regularExpression) != nil,
              let bytes = html.data(using: .isoLatin1),
              let repaired = String(data: bytes, encoding: .utf8) else { return html }
        return repaired
    }

    private static let cp1252ExtraBytes: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85,
        0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A,
        0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92,
        0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97,
        0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C,
        0x017E: 0x9E, 0x0178: 0x9F,
    ]

    private static func cp1252Byte(for scalar: Unicode.Scalar) -> UInt8? {
        let value = scalar.value
        if value <= 0xFF { return UInt8(value) }
        return cp1252ExtraBytes[value]
    }

    private static func containsCP1252UTF8Marker(_ text: String) -> Bool {
        var input = text
        return input.withUTF8 { bytes in
            guard let base = bytes.baseAddress, bytes.count >= 4 else { return false }
            let limit = bytes.count
            var offset = 0
            while offset < limit {
                guard let hit = memchr(base.advanced(by: offset), 0xC3, limit - offset) else { return false }
                let idx = UnsafeRawPointer(base).distance(to: hit)
                if idx + 1 < limit {
                    let b1 = bytes[idx + 1]
                    if b1 == 0xA2, idx + 4 < limit, bytes[idx + 2] == 0xE2, bytes[idx + 3] == 0x82, bytes[idx + 4] == 0xAC {
                        return true
                    }
                    if b1 == 0xB0, idx + 3 < limit, bytes[idx + 2] == 0xC5, bytes[idx + 3] == 0xB8 {
                        return true
                    }
                }
                offset = idx + 1
            }
            return false
        }
    }

    private static func hasHighUTF8PunctuationOrEmoji(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, buffer.count >= 3 else { return false }
            let count = buffer.count
            var offset = 0
            while offset + 2 < count {
                guard let hit = memchr(base.advanced(by: offset), 0xE2, count - offset) else { break }
                let idx = UnsafeRawPointer(base).distance(to: hit)
                if idx + 2 < count,
                   (buffer[idx + 1] == 0x80 || buffer[idx + 1] == 0x81 || buffer[idx + 1] == 0x82),
                   (0x80...0xBF).contains(buffer[idx + 2]) {
                    return true
                }
                offset = idx + 1
            }
            offset = 0
            while offset + 3 < count {
                guard let hit = memchr(base.advanced(by: offset), 0xF0, count - offset) else { break }
                let idx = UnsafeRawPointer(base).distance(to: hit)
                if idx + 3 < count,
                   buffer[idx + 1] == 0x9F,
                   (0x80...0xBF).contains(buffer[idx + 2]),
                   (0x80...0xBF).contains(buffer[idx + 3]) {
                    return true
                }
                offset = idx + 1
            }
            return false
        }
    }

    private static func decodeCP1252Span(_ scalars: Substring.UnicodeScalarView) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(scalars.count)
        for scalar in scalars {
            guard let byte = cp1252Byte(for: scalar) else { return nil }
            bytes.append(byte)
        }
        guard let decoded = String(data: Data(bytes), encoding: .utf8),
              decoded.unicodeScalars.count < scalars.count else { return nil }
        return decoded
    }

    private static func recoverCP1252Mojibake(_ text: String) -> String {
        guard containsCP1252UTF8Marker(text) else { return text }
        if let repaired = decodeCP1252Span(text[...].unicodeScalars) {
            return repaired
        }
        var out = ""
        out.reserveCapacity(text.count)
        var runStart: String.Index?
        var changed = false
        func flushRun(upTo end: String.Index) {
            guard let start = runStart else { return }
            let slice = text[start..<end]
            if containsCP1252UTF8Marker(String(slice)),
               let repaired = decodeCP1252Span(slice.unicodeScalars) {
                out.append(repaired)
                changed = true
            } else {
                out.append(contentsOf: slice)
            }
            runStart = nil
        }
        var index = text.startIndex
        while index < text.endIndex {
            let scalar = text.unicodeScalars[index]
            if cp1252Byte(for: scalar) != nil {
                if runStart == nil { runStart = index }
            } else {
                flushRun(upTo: index)
                out.unicodeScalars.append(scalar)
            }
            index = text.unicodeScalars.index(after: index)
        }
        flushRun(upTo: text.endIndex)
        return changed ? out : text
    }

    static func unknownCharsetText(_ bytes: [UInt8]) -> String {
        if let text = String(data: Data(bytes), encoding: .utf8) { return text }
        if let text = String(data: Data(bytes), encoding: .windowsCP1252) { return text }
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte < 0x80 {
                out.append(Unicode.Scalar(byte))
            } else if let one = String(data: Data([byte]), encoding: .windowsCP1252) {
                out.append(contentsOf: one.unicodeScalars)
            } else {
                out.append("\u{FFFD}")
            }
        }
        return String(String.UnicodeScalarView(out))
    }
}

#endif
