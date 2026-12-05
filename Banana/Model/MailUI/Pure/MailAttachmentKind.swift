#if !BANANA_PUBLIC
import Foundation
import UniformTypeIdentifiers

struct MailAttachmentKind: Equatable, Sendable {
    var type: UTType?
    var symbol: String
    var label: String
    var isProgram: Bool
    var nameSays: String?

    static func of(name: String, mimeType: String, typeMismatch: Bool = false) -> MailAttachmentKind {
        let byName = type(ofName: name)
        var real = UTType(mimeType: mimeType)
        if real == nil || real?.isDynamic == true || real == .data || real == .item { real = byName }
        let disagrees: Bool
        if let real, let byName {
            disagrees = typeMismatch || !(real.conforms(to: byName) || byName.conforms(to: real))
        } else {
            disagrees = typeMismatch && byName != nil
        }
        let program = (real.map(isProgram) ?? false) || (byName.map(isProgram) ?? false)
            || runsWhenOpened(name: name)
        return MailAttachmentKind(
            type: real, symbol: program ? "exclamationmark.triangle" : symbol(for: real),
            label: real?.localizedDescription.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "File",
            isProgram: program, nameSays: disagrees ? byName?.localizedDescription : nil)
    }

    static func type(ofName name: String) -> UTType? {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? nil : UTType(filenameExtension: ext)
    }

    private static let runWhenOpened: Set<String> = [
        "command", "dmg", "pkg", "app", "exe", "msi", "bat", "cmd", "scr", "ps1", "vbs", "jar", "sh", "workflow",
    ]

    static func runsWhenOpened(name: String) -> Bool {
        runWhenOpened.contains((name as NSString).pathExtension.lowercased())
    }

    static func isProgram(_ type: UTType) -> Bool {
        if type.conforms(to: .executable) || type.conforms(to: .application) || type.conforms(to: .script)
            || type.conforms(to: .diskImage) || type.conforms(to: .unixExecutable) {
            return true
        }
        return UTType("com.apple.installer-package-archive").map { type.conforms(to: $0) } ?? false
    }

    private static func symbol(for type: UTType?) -> String {
        guard let type else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .spreadsheet) || type.conforms(to: .commaSeparatedText) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
        if type.conforms(to: .emailMessage) { return "envelope" }
        if type.conforms(to: .zip) || type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}

struct MailAttachmentDisplay: Equatable, Identifiable, Sendable {
    var id: MailAttachmentID
    var name: String
    var sizeText: String
    var symbol: String
    var kindText: String
    var note: String?
    var isProgram: Bool
    var localFile: URL?

    init(_ attachment: MailAttachment) {
        let kind = MailAttachmentKind.of(name: attachment.name, mimeType: attachment.mimeType,
                                         typeMismatch: attachment.typeMismatch)
        id = attachment.id
        name = MailFileName.safe(attachment.name)
        sizeText = MailAttachmentSize.text(attachment.bytes)
        symbol = kind.symbol
        kindText = kind.label
        isProgram = kind.isProgram || attachment.isExecutable
        if isProgram {
            note = MailAttachmentText.program
            symbol = "exclamationmark.triangle"
        } else if let says = kind.nameSays {
            note = MailAttachmentText.nameSays(says)
        }
        localFile = attachment.localFile
    }
}

struct MailDraftAttachmentDisplay: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var sizeText: String
    var symbol: String
    var isProgram: Bool
    var file: URL?

    init(_ attachment: MailDraftAttachment) {
        let kind = MailAttachmentKind.of(name: attachment.name, mimeType: "")
        id = attachment.id
        name = MailFileName.safe(attachment.name)
        sizeText = MailAttachmentSize.text(attachment.bytes)
        isProgram = kind.isProgram || attachment.isExecutable
        symbol = isProgram ? "exclamationmark.triangle" : kind.symbol
        file = attachment.file
    }
}

#endif
