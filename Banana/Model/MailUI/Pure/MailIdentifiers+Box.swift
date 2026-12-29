#if !BANANA_PUBLIC
import Foundation

extension MailID {
    static let composerBox = "mail.composer.box"
    static let composerHandle = "mail.composer.handle"
    static let composerExpand = "mail.composer.expand"
    static let composerPhoto = "mail.composer.photo"
    static let composerAssistant = "mail.composer.assistant"
    static let composerAssistantField = "mail.composer.assistant.field"
    static let composerAssistantUndo = "mail.composer.assistant.undo"
    static let composerAssistantProvenance = "mail.composer.assistant.provenance"
    static let composerAssistantDiscard = "mail.composer.assistant.discard"
    static let composerAssistantPicker = "mail.composer.assistant.picker"
    static let composerAssistantWrite = "mail.composer.assistant.write"
    static let composerAssistantOther = "mail.composer.assistant.other"
    static let composerAssistantLine = "mail.composer.assistant.line"
    static let composerAssistantDismiss = "mail.composer.assistant.dismiss"
    static let composerAssistantFeedbackNote = "mail.composer.assistant.feedback.note"
    static let composerAssistantFeedbackSend = "mail.composer.assistant.feedback.send"
    static let overnightRunStatus = "mail.overnight.status"
    static let overnightReview = "mail.overnight.review"
    static let overnightReviewItem = "mail.overnight.reviewItem"
    static let overnightRunDismiss = "mail.overnight.dismiss"
    static let composerFolded = "mail.composer.folded"
    static let composerFoldedSend = "mail.composer.folded.send"
    static let composerFoldedSendLater = "mail.composer.folded.sendLater"
    static let composerReplyStyle = "mail.composer.replyStyle"
    static func composerReplyStyleChoice(_ title: String) -> String {
        "mail.composer.replyStyle." + title.lowercased().replacingOccurrences(of: " ", with: "")
    }
    static let discardDraft = "mail.more.discardDraft"
}

#endif
