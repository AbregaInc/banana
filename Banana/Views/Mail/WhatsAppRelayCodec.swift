#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Foundation

extension MessagingRelayChat {
    init(_ chat: WhatsAppChat, title: String, preview: WhatsAppChatPreview?) {
        self.init(
            jid: chat.jid,
            name: chat.name,
            title: title,
            kind: chat.kind,
            lastMessageMS: Self.milliseconds(chat.last_message_ts),
            archived: chat.archived,
            unread: chat.unread,
            preview: preview?.text ?? "",
            previewMS: preview?.date.map(Self.milliseconds),
            unreadCount: chat.unread ? chat.unread_count : nil
        )
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    var shownPreview: WhatsAppChatPreview? {
        guard !preview.isEmpty else { return nil }
        return WhatsAppChatPreview(text: preview, date: Date(timeIntervalSince1970: Double(previewMS ?? lastMessageMS) / 1_000))
    }

    var whatsAppChat: WhatsAppChat {
        WhatsAppChat(
            jid: jid,
            name: WhatsAppNames.suggestion(stored: name, resolved: title),
            kind: kind,
            last_message_ts: Date(timeIntervalSince1970: Double(lastMessageMS) / 1_000),
            archived: archived,
            unread: unread,
            unread_count: unreadCount
        )
    }
}

extension MessagingRelayMention {
    init(_ mention: WhatsAppMention) {
        self.init(location: mention.range.location, length: mention.range.length, jid: mention.jid, name: mention.name)
    }

    var whatsAppMention: WhatsAppMention {
        WhatsAppMention(range: NSRange(location: location, length: length), jid: jid, name: name)
    }
}

extension MessagingRelayAction {
    var whatsAppMentions: [WhatsAppMention] { mentions?.map(\.whatsAppMention) ?? [] }

    #if os(macOS)
    func whatsAppMessage(_ text: String) -> WhatsAppAction {
        if let quoteID, !quoteID.isEmpty {
            let (wire, jids) = WhatsAppMention.outgoing(text, mentions: whatsAppMentions)
            return .reply(chat: chatJID, message: quoteID, sender: quoteSenderJID ?? "", text: wire, mentions: jids)
        }
        return .message(chatJID, text: text, mentions: whatsAppMentions)
    }

    func whatsAppAttachment(file: URL) -> WhatsAppAction {
        .attachment(chatJID, file: file, caption: text ?? "", quote: quoteID ?? "", sender: quoteSenderJID ?? "", mentions: whatsAppMentions)
    }
    #endif
}

extension MessagingRelayMessage {
    init(_ row: WhatsAppText) {
        self.init(
            chatJID: row.ChatJID,
            msgID: row.MsgID,
            senderName: row.SenderName,
            senderJID: row.SenderJID,
            timestampMS: row.Timestamp.map { Int64(($0.timeIntervalSince1970 * 1_000).rounded()) },
            chatName: row.ChatName,
            quotedMsgID: row.quoted_msg_id,
            quotedSenderJID: row.quoted_sender_jid,
            mediaCaption: row.MediaCaption,
            filename: row.Filename,
            reactionToID: row.ReactionToID,
            reactionEmoji: row.ReactionEmoji,
            fromMe: row.FromMe,
            displayText: row.DisplayText,
            text: row.Text,
            mediaType: row.MediaType,
            revoked: row.Revoked,
            deletedForMe: row.DeletedForMe,
            location: row.BananaLocation.map {
                MessagingRelayLocation(latitude: $0.latitude, longitude: $0.longitude, name: $0.name, address: $0.address, live: $0.live)
            },
            pollTarget: row.BananaPollTarget,
            poll: row.BananaPoll.map {
                MessagingRelayPoll(question: $0.question, options: $0.options, limit: $0.limit, ballots: $0.ballots, incomplete: $0.incomplete)
            },
            archiveNotice: row.BananaArchiveNotice,
            payloadKind: row.PayloadKind,
            buttons: row.Buttons?.map { MessagingRelayButton(type: $0.type, displayText: $0.display_text, id: $0.id) },
            readBy: row.ReadBy,
            deliveredTo: row.DeliveredTo,
            edited: row.Edited,
            isForwarded: row.IsForwarded,
            mentions: row.mentions?.map { MessagingRelayMention(location: $0.range.location, length: $0.range.length, jid: $0.jid, name: $0.name) },
            mimeType: row.MimeType
        )
    }

    func whatsAppText(localMediaPath: String? = nil) -> WhatsAppText {
        WhatsAppText(
            ChatJID: chatJID,
            MsgID: msgID,
            SenderName: senderName,
            SenderJID: senderJID,
            Timestamp: timestampMS.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
            ChatName: chatName,
            quoted_msg_id: quotedMsgID,
            quoted_sender_jid: quotedSenderJID,
            MediaCaption: mediaCaption,
            Filename: filename,
            ReactionToID: reactionToID,
            ReactionEmoji: reactionEmoji,
            FromMe: fromMe,
            DisplayText: displayText,
            Text: text,
            MediaType: mediaType,
            Revoked: revoked,
            DeletedForMe: deletedForMe,
            BananaLocation: location.map {
                WhatsAppText.Location(latitude: $0.latitude, longitude: $0.longitude, name: $0.name, address: $0.address, live: $0.live)
            },
            BananaPollTarget: pollTarget,
            BananaPoll: poll.map {
                WhatsAppPoll(question: $0.question, options: $0.options, limit: $0.limit, ballots: $0.ballots, incomplete: $0.incomplete)
            },
            BananaArchiveNotice: archiveNotice,
            PayloadKind: payloadKind,
            BananaMediaFile: localMediaPath,
            Buttons: buttons?.map { WhatsAppText.ButtonChoice(type: $0.type, display_text: $0.displayText, id: $0.id) },
            ReadBy: readBy,
            DeliveredTo: deliveredTo,
            Edited: edited,
            IsForwarded: isForwarded,
            mentions: mentions?.map { WhatsAppMention(range: NSRange(location: $0.location, length: $0.length), jid: $0.jid, name: $0.name) },
            MimeType: mimeType
        )
    }
}
#endif
