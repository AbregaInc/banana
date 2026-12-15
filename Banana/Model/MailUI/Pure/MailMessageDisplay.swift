#if !BANANA_PUBLIC
import Foundation

enum MailOverflowFade {
    struct Edges: Equatable, Sendable {
        var leading: Bool
        var trailing: Bool
    }

    static func edges(offset: Double, content: Double, viewport: Double, rightToLeft: Bool = false) -> Edges {
        let before = offset > 1
        let after = content - viewport - offset > 1
        return rightToLeft ? Edges(leading: after, trailing: before) : Edges(leading: before, trailing: after)
    }
}

struct MailMessageDisplay: Equatable, Identifiable, Sendable {
    var id: MailMessageID
    var sender: String
    var senderAddress: String
    var canReply: Bool
    var delivery: MailDelivery?
    var deliveryText: String? {
        switch delivery {
        case .held?: "Queued"
        case .scheduled?: "Scheduled"
        case .sending?: "Sending"
        case .waitingForNetwork?: "Waiting for connection"
        case .checking?: "Send unconfirmed"
        case .failed?: "Not sent"
        case .asking?: "Send needs review"
        case .sentLate?: "Sent"
        default: nil
        }
    }
    var deliveryIsWorking: Bool { if case .sending? = delivery { true } else { false } }
    var senderIsMe: Bool
    var isSenderUnverified: Bool
    var face: MailFace
    var to, cc: [MailPerson]
    var recipients: String
    var date: String
    var shortDate: String
    var firstLine: String
    var attachments: [String]
    var files: [MailAttachmentDisplay]
    var inlineImages: [MailAttachmentDisplay]
    var sampleNote: String?
    var scheduled: Scheduled?

    struct Scheduled: Equatable, Sendable {
        var draft: MailDraftID
        var at: Date
        var when: String
        var isLate: Bool
    }

    nonisolated static let sampleMark = "~sample-"

    init(_ message: MailMessage, now: Date = Date(), calendar: Calendar = .current,
         locale: Locale = .current, formattedDate: String? = nil, formattedDay: String? = nil) {
        id = message.id
        canReply = message.canReply
        delivery = message.delivery
        let name = message.from.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        sender = message.from.isMe ? "me" : (name.flatMap { $0.isEmpty ? nil : $0 } ?? (message.from.address.isEmpty ? "Unknown sender" : message.from.address))
        senderAddress = message.from.address
        senderIsMe = message.isMine || message.from.isMe
        isSenderUnverified = message.isSenderUnverified
        var resolvedFace = MailFace(message.from)
        if message.isSenderUnverified { resolvedFace.address = "" }
        face = resolvedFace
        to = message.to
        cc = message.cc
        let names = message.to.map { person -> String in
            if person.isMe { return "me" }
            return person.name?.split(separator: " ").first.map(String.init) ?? person.address
        }
        recipients = "to " + names.joined(separator: ", ")
        date = formattedDate ?? MailDateText.full(message.date, calendar: calendar, locale: locale)
        shortDate = formattedDay ?? MailDateText.day(message.date, now: now, calendar: calendar, locale: locale)
        firstLine = message.firstLine
        var standalone: [MailAttachment] = []
        var inline: [MailAttachmentDisplay] = []
        for file in message.attachments {
            if file.isInline, file.mimeType.lowercased().hasPrefix("image/"),
               !file.typeMismatch, !file.isExecutable {
                inline.append(MailAttachmentDisplay(file))
            } else {
                standalone.append(file)
            }
        }
        inlineImages = inline
        attachments = standalone.map {
            "\($0.name) \u{00B7} " + ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file)
        }
        files = standalone.map(MailAttachmentDisplay.init)
        scheduled = Self.scheduled(message, now: now, calendar: calendar, locale: locale)
        if message.id.message.contains(Self.sampleMark) {
            if case .held? = message.delivery {
                sampleNote = "Sending\u{2026} \u{00B7} sample, so nothing is really sent"
            } else if scheduled != nil {
                sampleNote = "Sample \u{00B7} nothing will really be sent"
            } else {
                sampleNote = "Sample \u{00B7} nothing was really sent"
            }
        }
    }

    private static func scheduled(_ message: MailMessage, now: Date, calendar: Calendar,
                                  locale: Locale) -> Scheduled? {
        guard let draft = message.draft else { return nil }
        switch message.delivery {
        case .scheduled(let at)?:
            return Scheduled(draft: draft, at: at,
                             when: MailScheduleCopy.when(at, now: now, calendar: calendar, locale: locale),
                             isLate: false)
        case .asking(_, .sendLate(_, let since))?:
            return Scheduled(draft: draft, at: since,
                             when: MailScheduleCopy.when(since, now: now, calendar: calendar, locale: locale),
                             isLate: true)
        default:
            return nil
        }
    }
}

#endif
