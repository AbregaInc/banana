#if !BANANA_PUBLIC && (STRESS_DEVICE_AUDIT || MAIL_ENGINE_HARNESS)
import Foundation

/// Input shared by the physical reader test and the host disk replay.
enum MailLongReaderFixture {
    static let paragraphs = 1200
    static let messageID = "long-reader~1"
    static let threadID = "long-reader"

    static var html: String {
        "<html><body>" + (1...paragraphs).map { section in
            "<p>Section \(section). The team <strong>reviewed</strong> the <a href='https://plan.example/calendar'>calendar</a> and travel arrangements.</p>"
        }.joined() + "</body></html>"
    }

    static func message(html: String) -> (GmailMessage, MIMEExtraction) {
        let bytes = Data(html.utf8)
        let encoded = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let part = GmailPart(partId: "0", mimeType: "text/html", headers: [
            GmailHeader(name: "Content-Type", value: "text/html; charset=utf-8")
        ], body: GmailPartBody(size: bytes.count, data: encoded))
        let message = GmailMessage(id: messageID, threadId: threadID, labelIds: ["INBOX"], snippet: "Section 1.",
                                   historyId: 1, internalDate: 1000, sizeEstimate: bytes.count, payload: part)
        return (message, MIMEStructure.extract(part))
    }
}
#endif
