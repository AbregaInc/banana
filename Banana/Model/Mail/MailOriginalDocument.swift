#if !BANANA_PUBLIC
import Foundation
import SwiftSoup

enum MailOriginalDocument {
    static func prepare(_ html: String) throws -> String {
        guard html.utf8.count <= MailHTMLPreparer.maximumBytes else { throw MailHTMLPreparer.Failure.tooLarge }
        guard MailHTMLPreparer.cutAtTagLimit(html) == nil else { throw MailHTMLPreparer.Failure.tooComplex }
        let source = try SwiftSoup.parse(MailCharset.recoverUTF8HTML(html))
        var stack: [(Node, Int)] = [(source, 0)], count = 0
        while let (node, depth) = stack.popLast() {
            count += 1
            guard count <= 50_000, depth <= 64 else { throw MailHTMLPreparer.Failure.tooComplex }
            for child in node.getChildNodes() { stack.append((child, depth + 1)) }
        }
        let bodyRules = try Whitelist.relaxed().addTags("style")
            .addAttributes(":all", "style", "class", "id", "dir")
            .addAttributes("table", "cellpadding", "cellspacing", "border", "align", "bgcolor")
            .addAttributes("td", "align", "valign", "bgcolor", "height")
            .removeProtocols("a", "href", "ftp")
            .removeProtocols("img", "src", "http")
            .addProtocols("img", "src", "cid")
        let headRules = try Whitelist.none().addTags("style")
        let clean = try Cleaner(headWhitelist: headRules, bodyWhitelist: bodyRules).clean(source)
        for image in try clean.select("img") {
            let value = try image.attr("src").trimmingCharacters(in: .whitespacesAndNewlines)
            let words = try image.attr(image.hasAttr("alt") ? "alt" : "title").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.lowercased().hasPrefix("cid:") {
                let id = String(value.dropFirst(4))
                let safe = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                try image.attr("src", "banana-mail-image://message/" + safe)
            } else if value.lowercased().hasPrefix("https:") {
                try image.attr("src", value)
                if let stand = try standIn(for: image, words: words, in: clean) { _ = try image.after(stand) }
            } else if words.isEmpty {
                try image.remove()
            } else {
                try image.replaceWith(TextNode(words, nil))
            }
        }
        let styles = try clean.head()?.html() ?? ""
        let body = try clean.body()?.html() ?? ""
        return styles + body
    }

    private static func standIn(for image: Element, words: String, in document: Document) throws -> Element? {
        let width = Int(try image.attr("width").trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        guard !words.isEmpty, width.map({ $0 >= min(words.count, legibleLetters) * letterWidth }) ?? true else { return nil }
        let declarations = try image.attr("style").split(separator: ";").map {
            $0.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }.filter { $0.count == 2 }
        let lettering = declarations.filter { letteringProperties.contains($0[0].lowercased()) }.map { $0[0].lowercased() + ":" + $0[1] }
        let hidden = declarations.contains { $0[0].lowercased() == "display" && $0[1].lowercased().hasPrefix("none") }
        let style = lettering + (hidden ? ["display:none"] : []) + (width.map { ["width:\($0)px"] } ?? [])
        let stand = try document.createElement("span")
        try stand.attr(standInAttribute, "")
        let classes = try image.attr("class")
        if !classes.isEmpty { try stand.attr("class", classes) }
        if !style.isEmpty { try stand.attr("style", style.joined(separator: ";")) }
        try stand.text(words)
        return stand
    }

    static let standInAttribute = "data-banana-image-text"
    static let legibleLetters = 3
    static let letterWidth = 8
    static let letteringProperties: Set<String> = ["color", "font-family", "font-size", "font-style", "font-weight", "letter-spacing", "line-height", "text-transform"]

    static func page(_ fragment: String, remoteImages: Bool = false, embedded: Bool = false) -> String {
        let sources = (embedded ? ["banana-mail-image:"] : []) + (remoteImages ? ["https:"] : [])
        let imagePolicy = sources.isEmpty ? "'none'" : sources.joined(separator: " ")
        let unloaded = ((remoteImages ? ["[\(standInAttribute)]"] : [#"img[src^="https:" i]"#])
            + (embedded ? [] : [#"img[src^="banana-mail-image:" i]"#])).joined(separator: ",")
        let standIn = "[\(standInAttribute)]{display:-webkit-inline-box;-webkit-box-orient:vertical;-webkit-line-clamp:1;max-width:100%;overflow:hidden;vertical-align:top}"
        let margin = embedded ? 0 : 16
        let intrinsic = embedded ? """
        <style>html:root,html:root body{height:auto!important;min-height:0!important}
        @media(max-width:360px){html:root body a:not([style*="inline-block" i]){white-space:normal!important;overflow-wrap:anywhere!important}}
        </style>
        """ : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src \(imagePolicy); font-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html{color-scheme:light}body{margin:\(margin)px;font:17px -apple-system,sans-serif;color:#1c1c1e;background:#fff;overflow-wrap:anywhere}table{max-width:100%}img{max-width:100%;height:auto}pre{white-space:pre-wrap}\(standIn)\(unloaded){display:none!important;position:absolute!important;visibility:hidden!important}</style>
        </head><body>\(fragment)\(intrinsic)</body></html>
        """
    }

    static let heightMessage = "mailHeight"

    static let fitToWidth = """
    (()=>{const root=document.documentElement,body=document.body;let width=-1;\
    const fit=()=>{root.style.zoom='';width=root.clientWidth;const natural=root.scrollWidth;\
    if(natural>width+1)root.style.zoom=String(width/natural)};\
    const report=()=>{if(root.clientWidth!==width||root.scrollWidth>root.clientWidth+1)fit();\
    const bottom=body.getBoundingClientRect().bottom+window.scrollY+(parseFloat(getComputedStyle(body).marginBottom)||0);\
    window.webkit.messageHandlers.\(heightMessage).postMessage(Math.ceil(bottom))};\
    new ResizeObserver(report).observe(body);report()})();
    """

    static func load(stores: MailStores, id: MailMessageID) async throws -> String? {
        guard let html = try await MailBlobStore(stores: stores).content(account: id.account, messageID: id.message)?.html else { return nil }
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) { try prepare(html) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
#endif
