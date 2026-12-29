#if !BANANA_PUBLIC
import Foundation

extension MailID {
    static let composer = "mail.composer"
    static let composerClose = "mail.composer.close"
    static let composerTo = "mail.composer.to"
    static let composerRecipients = "mail.composer.recipients"
    static let composerSignatureMenu = "mail.composer.signature.menu"
    static let composerSubject = "mail.composer.subject"
    static let composerBody = "mail.composer.body"
    static let composerQuote = "mail.composer.quote"
    static let composerSuggestions = "mail.composer.suggestions"
    static let send = "mail.composer.send"
    static let sendAndDone = "mail.composer.sendAndDone"
    static let archiveOnSend = "mail.composer.archiveOnSend"
    static let composerShortcuts = "mail.composer.shortcuts"

    static let discard = "mail.composer.discard"
    static let composerSampleNote = "mail.composer.sampleNote"
    static let composerLoadFailure = "mail.composer.loadFailure"
    static let composerLoadRetry = "mail.composer.loadRetry"
    static let compose = "mail.list.compose"
    static let replyMenu = "mail.conversation.reply"
    static let draftMarker = "mail.conversation.draft"
    static let draftMarkerAIBadge = "mail.conversation.draft.ai"
    static let continueDraft = "mail.conversation.draft.continue"

    static func suggestion(_ address: String) -> String {
        composerSuggestions + "." + address
    }
}

#endif
