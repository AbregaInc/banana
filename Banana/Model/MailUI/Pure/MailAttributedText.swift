#if !BANANA_PUBLIC
import Foundation

/// The one place a message's meaning (`MailText`) becomes text with styles (MAIL-UX: "the UI
/// maps it to attributed text with its own type styles, in one place"). No HTML is parsed here
/// or anywhere in a screen; the engine has already said what the message means.
///
/// Safe links use the system URL action on iOS, iPadOS and macOS.
enum MailAttributedText {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static let maxLinkDetectionBytes = 65_536
    private static let linkChunkBytes = 4_096

    static func mailbox(for link: URL) -> String? {
        guard link.scheme?.lowercased() == "mailto",
              let parts = URLComponents(url: link, resolvingAgainstBaseURL: false), parts.host == nil,
              MailAddressRules.isValid(parts.path) else { return nil }
        return parts.path
    }

    /// One block's runs, with their styles.
    static func make(_ runs: [MailTextRun], detectLinks: Bool = true) -> AttributedString {
        guard let first = runs.first else { return AttributedString() }
        var out = styled(first, detectLinks: detectLinks)
        for run in runs.dropFirst() { out.append(styled(run, detectLinks: detectLinks)) }
        return out
    }

    /// Compatibility entry point for callers passing `detectAddresses:`.
    static func make(_ runs: [MailTextRun], detectAddresses: Bool) -> AttributedString {
        make(runs, detectLinks: detectAddresses)
    }

    /// Returns validated `(range, url)` link matches inside plain text, chunking long runs so
    /// multi-kilobyte plain-text emails remain bounded and clickable.
    static func detectedLinkMatches(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard let linkDetector, !text.isEmpty, mightContainLink(text) else { return [] }
        let scanEnd: String.Index
        if text.utf8.count > maxLinkDetectionBytes {
            var idx = text.utf8.index(text.utf8.startIndex, offsetBy: maxLinkDetectionBytes)
            while idx > text.startIndex, idx.samePosition(in: text) == nil {
                idx = text.utf8.index(before: idx)
            }
            scanEnd = idx
        } else {
            scanEnd = text.endIndex
        }
        var matches: [(Range<String.Index>, URL)] = []
        var cursor = text.startIndex
        while cursor < scanEnd {
            let chunkEnd = nextChunkEnd(in: text, from: cursor, limit: scanEnd)
            let slice = text[cursor..<chunkEnd]
            if mightContainLink(slice) {
                let nsRange = NSRange(slice.startIndex..<slice.endIndex, in: text)
                for match in linkDetector.matches(in: text, range: nsRange) {
                    guard let rawURL = match.url,
                          let span = Range(match.range, in: text),
                          let validated = validatedDetectedURL(rawURL, matchedText: text[span]) else { continue }
                    matches.append((span, validated))
                }
            }
            cursor = chunkEnd
        }
        return matches
    }

    /// Fast O(n) byte filter avoiding `NSDataDetector` on prose without `@`, `://`, or `<alnum>.<alpha>`.
    private static func mightContainLink<S: StringProtocol>(_ text: S) -> Bool {
        var prev2: UInt8 = 0
        var prev1: UInt8 = 0
        for b in text.utf8 {
            if b == UInt8(ascii: "@") { return true }
            if b == UInt8(ascii: "/"), prev1 == UInt8(ascii: "/"), prev2 == UInt8(ascii: ":") {
                return true
            }
            if prev1 == UInt8(ascii: ".") {
                let prevAlnum = (prev2 >= UInt8(ascii: "a") && prev2 <= UInt8(ascii: "z"))
                    || (prev2 >= UInt8(ascii: "A") && prev2 <= UInt8(ascii: "Z"))
                    || (prev2 >= UInt8(ascii: "0") && prev2 <= UInt8(ascii: "9"))
                    || prev2 == UInt8(ascii: "-")
                let nextAlpha = (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                    || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                if prevAlnum && nextAlpha { return true }
            }
            prev2 = prev1
            prev1 = b
        }
        return false
    }

    private static func nextChunkEnd(in text: String, from start: String.Index, limit: String.Index) -> String.Index {
        let utf8 = text.utf8
        let remaining = utf8.distance(from: start, to: limit)
        guard remaining > linkChunkBytes else { return limit }
        var candidate = utf8.index(start, offsetBy: linkChunkBytes)
        while candidate > start, candidate.samePosition(in: text) == nil {
            candidate = utf8.index(before: candidate)
        }
        // Prefer breaking at whitespace/newline near the boundary so a URL is never split across chunks.
        var scan = candidate
        var steps = 0
        while scan > start && steps < 512 {
            let prev = text.index(before: scan)
            if text[prev].isWhitespace {
                return scan
            }
            scan = prev
            steps += 1
        }
        scan = candidate
        steps = 0
        while scan < limit && steps < linkChunkBytes {
            if text[scan].isWhitespace {
                return text.index(after: scan)
            }
            scan = text.index(after: scan)
            steps += 1
        }
        return candidate > start ? candidate : limit
    }

    private static func validatedDetectedURL(_ url: URL, matchedText: Substring) -> URL? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "mailto" {
            return mailbox(for: url) != nil ? url : nil
        }
        guard let safe = MailBodyHTML.safeLink(url) else { return nil }
        let lowerMatch = matchedText.lowercased()
        let hasExplicitScheme = lowerMatch.hasPrefix("http://") || lowerMatch.hasPrefix("https://")
        if !hasExplicitScheme {
            guard safe.host?.contains(".") == true else { return nil }
            if safe.scheme?.lowercased() == "http" {
                var components = URLComponents(url: safe, resolvingAgainstBaseURL: false)
                components?.scheme = "https"
                return MailBodyHTML.safeLink(components?.url)
            }
        }
        return safe
    }

    private static func styled(_ run: MailTextRun, detectLinks: Bool) -> AttributedString {
        var attributes = AttributeContainer()
        var intent = InlinePresentationIntent()
        if run.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
        if run.style.contains(.italic) { intent.insert(.emphasized) }
        if run.style.contains(.code) { intent.insert(.code) }
        if !intent.isEmpty { attributes.inlinePresentationIntent = intent }
        if let link = MailBodyHTML.safeLink(run.link) { attributes.link = link }
        if run.style.contains(.underline) { attributes.underlineStyle = .single }
        if run.style.contains(.strikethrough) { attributes.strikethroughStyle = .single }
        var piece = AttributedString(run.text, attributes: attributes)
        if detectLinks, run.link == nil {
            for match in detectedLinkMatches(in: run.text) {
                guard let lo = AttributedString.Index(match.range.lowerBound, within: piece),
                      let hi = AttributedString.Index(match.range.upperBound, within: piece) else { continue }
                piece[lo..<hi].link = match.url
            }
        }
        return piece
    }

    /// Every block of a message, styled, with safe links detected. Its fonts are applied by the
    /// view, so the result does not depend on the pane's width or text size.
    static func blocks(_ text: MailText) -> [AttributedString] { text.blocks.map { make($0.runs, detectLinks: true) } }

    /// The body's text as the reader draws it: `.text`'s text, or `.designed`'s plain text.
    static func blocks(_ body: MailBody) -> [AttributedString]? {
        displayText(in: body).map { blocks($0) }
    }

    /// Prepare the beginning and expensive paragraphs off the main thread. A lazy row
    /// can style a short later paragraph when the reader actually scrolls to it.
    static func openingBlocks(_ body: MailBody) -> [AttributedString?]? {
        guard let text = displayText(in: body) else { return nil }
        return text.blocks.enumerated().map { index, block in
            if index < 64 || block.runs.count > 8 { return make(block.runs, detectLinks: true) }
            var bytes = 0
            for run in block.runs {
                bytes += run.text.utf8.count + (run.link?.absoluteString.utf8.count ?? 0)
                if bytes > 1024 { return make(block.runs, detectLinks: true) }
            }
            return nil
        }
    }

    private static func displayText(in body: MailBody) -> MailText? {
        switch body {
        case .text(let text, _, _): return text
        case .designed(_, _, _, let plain, _): return plain
        case .notOnDevice: return nil
        }
    }

    /// The block's text without styles: for a snippet, a test, or VoiceOver.
    static func plain(_ runs: [MailTextRun]) -> String {
        runs.map(\.text).joined()
    }
}

#endif
