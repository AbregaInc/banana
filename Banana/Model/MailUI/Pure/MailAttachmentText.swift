#if !BANANA_PUBLIC
import Foundation

enum MailAttachmentSize {

    static func encoded(_ bytes: Int) -> Int {
        guard bytes > 0 else { return 0 }
        let characters = (bytes + 2) / 3 * 4
        return characters + (characters + 75) / 76 * 2
    }

    static func encoded(_ sizes: [Int]) -> Int {
        sizes.reduce(0) { $0 + encoded($1) }
    }

    static func isOver(_ sizes: [Int]) -> Bool {
        encoded(sizes) > MailTuning.maxEncodedBytes
    }

    static func text(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func fileSize(_ url: URL) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true else { return nil }
        return values.fileSize
    }
}

enum MailAttachmentText {

    static let limitWords = "about 25 MB of attachments"

    static func notAdded(_ name: String, bytes: Int) -> String {
        "\u{201C}\(name)\u{201D} (\(MailAttachmentSize.text(bytes))) wasn\u{2019}t added. Gmail takes \(limitWords)."
    }

    static func overTheLimit(bytes: Int) -> String {
        "\(MailAttachmentSize.text(bytes)) \u{00B7} Gmail takes \(limitWords)"
    }

    static func summary(count: Int, bytes: Int) -> String {
        "\(count) \(count == 1 ? "attachment" : "attachments") \u{00B7} \(MailAttachmentSize.text(bytes))"
    }

    static func couldNotAttach(_ name: String) -> String {
        "Couldn\u{2019}t attach \u{201C}\(name)\u{201D}."
    }

    static let tooLargeToSend = MailToast(
        text: "Too large for Gmail, which takes \(limitWords). Remove one to send.", action: nil)

    static let attaching = MailToast(text: "Still adding attachments", action: nil)

    static func removed(_ name: String) -> MailToast {
        MailToast(text: "Removed \u{201C}\(name)\u{201D}", action: .undo)
    }

    static let program = "A program. It is not opened here."

    static func nameSays(_ kind: String) -> String {
        "Its name says \(kind)."
    }

    static let nothingToPaste = "There is no file or picture to paste."
}

#endif
