#if !BANANA_PUBLIC
import Foundation

extension MailID {
    static let conversation = "mail.conversation"
    static let conversationTitle = "mail.conversation.title"
    static let back = "mail.conversation.back"
    static let newer = "mail.conversation.newer"
    static let older = "mail.conversation.older"
    static let done = "mail.conversation.done"
    static let star = "mail.conversation.star"
    static let unread = "mail.conversation.unread"
    static let sampleNote = "mail.list.sampleNote"

    static let control = "mail.control"
    static let pane = "mail.pane"
    static let details = "mail.details"
    static let togglePane = "mail.list.togglePane"
    static let toggleDetails = "mail.pane.toggleDetails"
    static let expand = "mail.pane.expand"
    static let placeMenu = "mail.list.placeMenu"

    static func place(_ title: String) -> String {
        control + ".place." + title
    }
}

#endif
