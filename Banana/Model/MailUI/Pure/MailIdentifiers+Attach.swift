#if !BANANA_PUBLIC
import Foundation

extension MailID {
    static let attach = "mail.composer.attach"
    static let attachments = "mail.composer.attachments"
    static func attachmentChip(_ name: String) -> String { attachments + "." + name }
    static func attachmentRemove(_ name: String) -> String { attachments + "." + name + ".remove" }
    static let attachmentsSummary = "mail.composer.attachments.summary"
    static let attachmentsNotice = "mail.composer.attachments.notice"

    static let formatBar = "mail.composer.format"
    static let formatToggle = "mail.composer.format.toggle"
    static let formatBold = "mail.composer.format.bold"
    static let formatItalic = "mail.composer.format.italic"
    static let formatUnderline = "mail.composer.format.underline"
    static let composerSchedulingLink = "mail.composer.schedulingLink"
    static let insertSchedulingLink = "mail.composer.insertLink"
    static let offerTimes = "mail.composer.offerTimes"
    static let attachFiles = "mail.composer.attachFiles"
    static let formatLink = "mail.composer.format.link"
    static let formatLinkField = "mail.composer.format.link.field"
    static let formatIndent = "mail.composer.format.indent"
    static let formatOutdent = "mail.composer.format.outdent"
    static let formatBullets = "mail.composer.format.bullets"
    static let formatNumbers = "mail.composer.format.numbers"
    static let formatQuote = "mail.composer.format.quote"

    static func receivedAttachment(_ name: String) -> String { "mail.conversation.attachment." + name }
    static let attachmentNote = "mail.conversation.attachment.note"
    static let attachmentFailure = "mail.conversation.attachment.failure"
}

#endif
