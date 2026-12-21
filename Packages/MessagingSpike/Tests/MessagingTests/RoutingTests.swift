import Foundation
import Testing
@testable import BananaIMessage
@testable import BananaWhatsApp

@Test func iMessageReplyRequiresSameConversation() throws {
    let group = "iMessage;+;chat1234"
    try IMessageModule.validateReply(thread: group, resolvedID: group, text: "Agreed")
    for other in [nil, "", "iMessage;+;chat5678", "iMessage;-;noor@plan.example"] {
        #expect(throws: IMessageFailure.self) {
            try IMessageModule.validateReply(thread: group, resolvedID: other, text: "Agreed")
        }
    }
    #expect(throws: IMessageFailure.self) {
        try IMessageModule.validateReply(thread: group, resolvedID: group, text: " \n")
    }
}

private let executable = URL(filePath: "/fixture/wacli")
private let store = URL(filePath: "/fixture/private store")
private func command(_ action: WhatsAppAction) throws -> [String] {
    let module = WhatsAppModule(executable: executable, store: store)
    let process = try module.process(for: action)
    #expect(process.executableURL == executable)
    let args = try #require(process.arguments)
    #expect(Array(args.prefix(2)) == ["--store", store.path(percentEncoded: false)])
    return Array(args.dropFirst(2))
}

@Test func whatsAppReturnsToSelectedConversationWithUnmodifiedDraft() throws {
    #expect(try command(.markRead(chat: "1@g.us", through: "visible")) == ["--json","chats","mark-read","--chat","1@g.us","--through-message-id","visible"])
    #expect(throws: WhatsAppFailure.self) { try command(.markRead(chat: "1@g.us", through: "")) }
    let draft = "  First line\n\u{22}second\u{22} --help"
    for jid in ["1234@g.us", "1234-5678@g.us", "1234@s.whatsapp.net", "1234@lid"] {
        #expect(try command(.history(jid)) == ["--read-only", "--json", "messages", "list", "--chat", jid])
        #expect(try command(.send(jid, draft)) == ["--json", "send", "text", "--to", jid, "--message", draft, "--no-preview"])
    }
}

@Test func aChatOpenedWithAnUnreadRunCanReadALongerLatestPage() throws {
    #expect(try command(.history("1@g.us", limit: 150)) == ["--read-only", "--json", "messages", "list", "--chat", "1@g.us", "--limit", "150"])
    #expect(try command(.history("1@g.us", limit: WhatsAppInbox.UnreadDivider.longestPage)).suffix(2) == ["--limit", "250"])
    for limit in [0, -1, WhatsAppInbox.UnreadDivider.longestPage + 1] {
        #expect(throws: WhatsAppFailure.self) { try command(.history("1@g.us", limit: limit)) }
    }
}

@Test func whatsAppRejectsAmbiguousDestinationsAndEmptyMessages() {
    for value in ["", "Study group", "1234", "1234@broadcast", "--help", "1@g.us@lid"] {
        #expect(throws: WhatsAppFailure.self) { try command(.send(value, "Hello")) }
    }
    #expect(throws: WhatsAppFailure.self) { try command(.send("1234@g.us", "\n ")) }
}

@Test func whatsAppSyncAndReadsUseOneStore() throws {
    #expect(try command(.pair) == ["auth"])
    #expect(try command(.sync) == ["--events", "sync", "--follow", "--presence-mode", "quiet"])
    #expect(try command(.conversations) == ["--read-only", "--json", "chats", "list"])
    #expect(try command(.changes(checkpoint: nil)) == ["--read-only", "--json", "messages", "changes", "--checkpoint"])
    #expect(try command(.changes(checkpoint: "cursor")) == ["--read-only", "--json", "messages", "changes", "--since", "cursor"])
}

@Test func appPairsBeforeStartingTheSendCapableSyncProcess() throws {
    #expect(try command(.pairInApp) == ["--events", "auth", "--qr-format", "text", "--idle-exit", "3s"])
    #expect(try command(.earlier("123@g.us", "cursor")) ==
        ["--read-only", "--json", "messages", "list", "--chat", "123@g.us", "--cursor", "cursor"])
}

@Test func groupReactionCarriesTargetAndAuthorEvenWhenRemoving() throws {
    #expect(try command(.profilePreview("456@lid")) == ["--timeout", "6s", "--json", "profile", "picture-info", "--sync-owner-preview", "--jid", "456@lid"])
    #expect(try command(.profilePreview("123@g.us")).last == "123@g.us")
    #expect(try command(.react(chat: "123@g.us", message: "original", sender: "456@lid", emoji: "")) ==
        ["--json", "send", "react", "--to", "123@g.us", "--id", "original", "--reaction", "", "--sender", "456@lid"])
    #expect(throws: WhatsAppFailure.self) {
        try command(.react(chat: "123@g.us", message: "original", sender: "", emoji: "👍"))
    }
}

@Test func stickersDownloadTheExactMessageAndRecoverOnExplicitRetry() throws {
    let direct = ["--json", "media", "download", "--chat", "123@g.us", "--id", "sticker"]
    #expect(try command(.downloadMedia(chat: "123@g.us", message: "sticker", recover: false)) == direct)
    #expect(try command(.downloadMedia(chat: "123@g.us", message: "sticker", recover: true)) == direct + ["--retry-on-phone"])
    #expect(throws: WhatsAppFailure.self) { try command(.downloadMedia(chat: "123@g.us", message: "", recover: false)) }
}

@Test func reactionsAcceptSingleUnicodeEmojiIncludingComposedSequences() {
    for emoji in ["💚", "❤️", "👩🏽‍💻", "1️⃣", "🇨🇦"] { #expect(WhatsAppInbox.isReactionEmoji(emoji)) }
    for text in ["", "1", "ab", "🙌🙌", "#"] { #expect(!WhatsAppInbox.isReactionEmoji(text)) }
}

@Test func profilePreviewsRequireTheRequestedIdentityAndAWhatsAppImageHost() throws {
    let jid = "123@lid"
    for (peer, address, valid) in [(jid, "https://pps.whatsapp.net/photo", true),
                                  ("456@lid", "https://pps.whatsapp.net/photo", false),
                                  (jid, "https://whatsapp.net.example/photo", false)] {
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["jid": peer, "url": address]])
        #expect((WhatsAppModule.profilePreviewURL(data, for: jid) != nil) == valid)
    }
    #expect(WhatsAppModule.profilePreviewURL(Data(#"{"success":true,"data":{"jid":"123@lid"}}"#.utf8), for: jid) == nil)
}

@Test func ballotsRespectTheTargetAndExplicitRetraction() throws {
    let base = ["--json","poll","vote","--to","1@g.us","--id","poll"]
    #expect(try command(.vote(chat: "1@g.us", poll: "poll", options: ["First","Second"])) == base + ["--option","First","--option","Second"])
    #expect(try command(.vote(chat: "1@g.us", poll: "poll", options: [])) == base + ["--retract"])
    let data = Data(#"{"success":true,"data":{"sent":true,"to":"1@g.us","id":"v","target":"poll","selected":["Second"]}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedVote(data,in:"1@g.us",target:"poll",options:["Second"],names:.init()))
    #expect(try !WhatsAppInbox.acceptedVote(data,in:"1@g.us",target:"other",options:["Second"],names:.init()))
    #expect(try !WhatsAppInbox.acceptedVote(data,in:"1@g.us",target:"poll",options:[],names:.init()))
}

@Test func composerActionsPreserveConversationAndMessageAnchors() throws {
    let chat = "111@g.us"
    #expect(try command(.reply(chat:chat,message:"one",sender:"222@lid",text:"yes")).suffix(5) == ["--reply-to","one","--no-preview","--reply-to-sender","222@lid"])
    #expect(try command(.edit(chat:chat,message:"one",text:"updated")).suffix(4) == ["--id","one","--message","updated"])
    #expect(try command(.createPoll(chat:chat,question:"When?",options:["Tue","Fri"],multiple:true)).suffix(6) == ["--multi","2","--option","Tue","--option","Fri"])
    #expect(throws: WhatsAppFailure.self) { try command(.createPoll(chat:chat,question:"When?",options:["Fri"," Fri "],multiple:false)) }
    #expect(try command(.select(chat:chat,message:"one",type:"list_row",option:"choice")).suffix(4) == ["--type","list_row","--button-id","choice"])
    let file = URL(filePath: "/tmp/fixture.png")
    #expect(try command(.attach(chat: chat, file: file, caption: "Photo", quote: "one", sender: "222@lid")).suffix(6) == ["--caption","Photo","--reply-to","one","--reply-to-sender","222@lid"])
    #expect(try command(.voice(chat: chat, file: file)).suffix(5) == ["voice","--to",chat,"--file",file.path(percentEncoded: false)])
    #expect(try command(.context(chat: chat, message: "one")).suffix(6) == ["--id","one","--before","0","--after","0"])
    let edit = WhatsAppAction.edit(chat:chat,message:"one",text:"updated")
    let data = Data(#"{"success":true,"data":{"edited":true,"id":"ack","to":"111@g.us","target":"one","message":"updated"}}"#.utf8)
    #expect(edit.acknowledged(data,in:chat,names:.init()))
    #expect(!edit.acknowledged(data,in:"333@g.us",names:.init()))
}

@Test func composedMentionsKeepExactRecipientThroughDraftEdits() throws {
    let text = "Hi @Noor @Noor"
    let first = WhatsAppMention(range: NSRange(location: 3,length: 5),jid: "2@lid",name: "Noor")
    let second = WhatsAppMention(range: NSRange(location: 9,length: 5),jid: "3@lid",name: "Noor")
    let next = "📷 Hi @Noor @Noor"
    let adjusted = WhatsAppMention.afterEditing(text,to: next,mentions: [first,second])
    #expect(WhatsAppMention.outgoing(next,mentions: adjusted).0 == "📷 Hi @2 @3")
    let edited = "Hi @new @Noor"
    let surviving = WhatsAppMention.afterEditing(text,to: edited,mentions: [first,second])
    #expect(WhatsAppMention.outgoing(edited,mentions: surviving).1 == ["3@lid"])
    #expect(try command(.send("1@g.us","@2",mentions:["2@lid"])).suffix(2) == ["--mention","2@lid"])

    let file = URL(filePath: "/tmp/fixture.jpg")
    #expect(try command(.attach(chat: "1@g.us", file: file, caption: "Look @2", mentions: ["2@lid", "15550100123@s.whatsapp.net"])).suffix(6)
            == ["--caption", "Look @2", "--mention", "2@lid", "--mention", "15550100123@s.whatsapp.net"])
    for bad in ["1@g.us", "123@broadcast", "not-a-jid", ""] {
        #expect(throws: WhatsAppFailure.self) {
            try command(.attach(chat: "1@g.us", file: file, caption: "Look", mentions: [bad]))
        }
    }
    let relayed = WhatsAppAction.attachment("1@g.us", file: file, caption: "Look @Noor", mentions: [WhatsAppMention(range: NSRange(location: 5, length: 5), jid: "2@lid", name: "Noor")])
    #expect(try command(relayed).suffix(4) == ["--caption", "Look @2", "--mention", "2@lid"])
    #expect(!WhatsAppMention.isValidJID("1@g.us"))
    #expect(!WhatsAppMention.isValidJID("123:1@s.whatsapp.net"))
    #expect(WhatsAppMention.isValidJID("15550100123@s.whatsapp.net"))
    #expect(WhatsAppMention.isValidJID("42@lid"))
}

@Test func nativeChatHandoffAcceptsOnlyPhoneIdentities() {
    #expect(WhatsAppChat.nativeChatURL(jid: "15550100123@s.whatsapp.net")?.query == "phone=15550100123")
    for jid in ["123@lid","123@g.us","123&x=1@s.whatsapp.net"] {
        #expect(WhatsAppChat.nativeChatURL(jid: jid) == nil)
    }
}

@Test func cardResponsesMatchTheActualActionAndTarget() throws {
    let action = WhatsAppAction.respond(chat: "1@g.us",message: "parent",action: .eventResponse,value: "GOING")
    let data = Data(#"{"success":true,"data":{"sent":true,"id":"receipt","to":"1@g.us","target":"parent","action":"event_response","value":["GOING"]}}"#.utf8)
    #expect(action.acknowledged(data,in: "1@g.us",names: .init()))
    #expect(!WhatsAppAction.respond(chat: "1@g.us",message: "another",action: .eventResponse,value: "GOING").acknowledged(data,in: "1@g.us",names: .init()))
    #expect(!WhatsAppAction.respond(chat: "1@g.us",message: "parent",action: .eventResponse,value: "MAYBE").acknowledged(data,in: "1@g.us",names: .init()))
    #expect(throws: WhatsAppFailure.self) { try command(.respond(chat: "1@g.us",message: "parent",action: .eventResponse,value: "invalid")) }
}

@Test func timerAcknowledgementMatchesDurationAndChat() throws {
    let change = WhatsAppAction.timer(chat: "1@g.us",seconds: 86400)
    #expect(try command(change).suffix(4) == ["--chat","1@g.us","--seconds","86400"])
    let data = Data(#"{"success":true,"data":{"action":"timer","to":"1@g.us","seconds":86400}}"#.utf8)
    #expect(change.acknowledged(data,in: "1@g.us",names: .init()))
    #expect(!WhatsAppAction.timer(chat: "1@g.us",seconds: 0).acknowledged(data,in: "1@g.us",names: .init()))
    #expect(!change.acknowledged(data,in: "2@g.us",names: .init()))
    #expect(throws: WhatsAppFailure.self) { try command(.timer(chat: "1@g.us",seconds: 10)) }
}

@Test func mainAndSecondaryRoutingSurvivesReloadAndIsolatesAccountsAndProviders() throws {
    let email = MessagesConversationKey.mail(account: "one", thread: "thread")
    let chat = MessagesConversationKey.whatsApp(account: "one", chat: "thread")
    let other = MessagesConversationKey.mail(account: "two", thread: "thread")
    var routing = MessagesInboxRouting()
    #expect(routing.includes(email, in: .main))
    routing.move(email, to: .secondary)
    routing = try JSONDecoder().decode(MessagesInboxRouting.self, from: JSONEncoder().encode(routing))
    #expect(!routing.includes(email, in: .main))
    #expect(routing.includes(email, in: .secondary))
    #expect(routing.includes(chat, in: .main))
    #expect(routing.includes(other, in: .main))
    routing.move(email, to: .main)
    #expect(routing.secondary.isEmpty)
    #expect(try command(.inboxChats(50, unreadOnly: true)) == command(.inboxChats(50)) + ["--unread"])
}

@Test func unreadFiltersApplyIndependentlyByProvider() {
    let mail = MessagesConversationKey.mail(account: "one", thread: "thread")
    let chat = MessagesConversationKey.whatsApp(account: "two", chat: "group")
    for hideReadMail in [false, true] {
        for hideReadChats in [false, true] {
            #expect(mail.requiresUnread(mail: hideReadMail, whatsApp: hideReadChats) == hideReadMail)
            #expect(chat.requiresUnread(mail: hideReadMail, whatsApp: hideReadChats) == hideReadChats)
        }
    }
}

@Test func archivedTextSearchUsesBoundedReadOnlyPagesAndLiteralArguments() throws {
    #expect(try command(.search("--chat", limit: 5, cursor: nil)) == ["--read-only","--json","messages","search","--limit","5","--","--chat"])
    #expect(try command(.search("design review", limit: 5, cursor: "next")).suffix(4) == ["--cursor","next","--","design review"])
    #expect(throws: WhatsAppFailure.self) { try command(.search("", limit: 5, cursor: nil)) }
    #expect(throws: WhatsAppFailure.self) { try command(.search("words", limit: 101, cursor: nil)) }
}

@Test func chatRowMutationsUseExactChatAndSnoozeRestoresOriginalLane() throws {
    #expect(try command(.archivedChats("work", limit: 25)) == ["--read-only", "--json", "chats", "list", "--archived", "--query", "work", "--limit", "25"])
    for change in [WhatsAppAction.ChatChange.archive, .unarchive, .read, .unread] {
        #expect(try command(.changeChat("1@g.us", change)) == ["--json","chats",change.rawValue,"--chat","1@g.us"])
        #expect(throws: WhatsAppFailure.self) { try command(.changeChat("--help", change)) }
    }
    var routing = try JSONDecoder().decode(MessagesInboxRouting.self, from: Data(#"{"secondary":[]}"#.utf8))
    let chat = MessagesConversationKey.whatsApp(account: "one", chat: "1@g.us")
    let until = Date().addingTimeInterval(600)
    routing.move(chat, to: .secondary)
    routing.snooze(chat, until: until)
    #expect(!routing.includes(chat, in: .secondary))
    routing = try JSONDecoder().decode(MessagesInboxRouting.self, from: JSONEncoder().encode(routing))
    #expect(routing.nextWake == until)
    routing.wake(at: until)
    #expect(routing.includes(chat, in: .secondary))
    #expect(routing.nextWake == nil)
}

@Test func unsnoozingKeepsOtherDeadlinesAndLaneMembership() {
    let first = MessagesConversationKey.whatsApp(account: "1", chat: "2@g.us")
    let other = MessagesConversationKey.mail(account: "noor@plan.example", thread: "notes")
    var routing = MessagesInboxRouting()
    routing.move(first, to: .secondary)
    routing.snooze(first, until: .distantFuture)
    routing.snooze(other, until: .distantFuture)
    routing.unsnooze(first)
    #expect(routing.snoozed == [other: .distantFuture])
    #expect(routing.includes(first, in: .secondary))
    #expect(!routing.includes(first, in: .main))
}

@Test func inboxRefreshRunsOnlyForVisibleActiveLinkedInbox() {
    func mode(active: Bool = true, visible: Bool = true, enabled: Bool = true,
              scope: MessagesAccountScope = .all, direct: Bool = false, paired: Bool = true) -> MessagesInboxRefresh? {
        MessagesInboxRefresh.mode(active: active, visible: visible, enabled: enabled, scope: scope,
                                  direct: direct, paired: paired)
    }
    #expect(mode() == .relay)
    #expect(mode(scope: .whatsApp, direct: true, paired: false) == .direct)
    #expect(mode(paired: false) == nil)
    for direct in [true, false] {
        #expect(mode(visible: false, direct: direct) == nil)
        #expect(mode(active: false, direct: direct) == nil)
        #expect(mode(enabled: false, direct: direct) == nil)
        #expect(mode(scope: .email, direct: direct) == nil)
    }
}

@Test func hiddenInboxSkipsSessionAndPairingChecks() {
    var checks = 0
    func linked() -> Bool {
        checks += 1
        return true
    }
    let hidden = MessagesInboxRefresh.mode(active: true, visible: false, enabled: true, scope: .all,
                                          direct: linked(), paired: linked())
    #expect(hidden == nil)
    #expect(checks == 0)
    let visible = MessagesInboxRefresh.mode(active: true, visible: true, enabled: true, scope: .all,
                                           direct: linked(), paired: linked())
    #expect(visible == .direct)
    #expect(checks == 1)
}

@Test func whatsAppLinkedDeviceUsesBananaAndTheSystemName() throws {
    #expect(WhatsAppDeviceLabel.make("  Studio Mac\n") == "Banana - Studio Mac")
    #expect(WhatsAppDeviceLabel.make("iPad") == "Banana - iPad")
    #expect(WhatsAppDeviceLabel.make(" \n") == "Banana")
    #expect(WhatsAppDeviceLabel.make(nil) == "Banana")
    let module = WhatsAppModule(executable: executable, store: store)
    let label = try #require(module.process(for: .pairInApp).environment?["WACLI_DEVICE_LABEL"])
    #expect(label == "Banana" || label.hasPrefix("Banana - "))
    for action in [WhatsAppAction.pair, .sync] {
        #expect(try module.process(for: action).environment?["WACLI_DEVICE_LABEL"] == label)
    }
}

@Test func pickingAMemberReplacesTheTypedQueryWithAMentionThatSendsTheirJID() {
    #expect(WhatsAppMention.query(in: "Lunch @No") == "No")
    #expect(WhatsAppMention.query(in: "@") == "")
    #expect(WhatsAppMention.query(in: "noor@plan.example") == nil)
    #expect(WhatsAppMention.query(in: "Lunch @ now") == nil)
    let (text, mentions) = WhatsAppMention.picking(jid: "15550100123@s.whatsapp.net", name: "Noor Haddad", in: "Lunch @No", mentions: [])
    #expect(text == "Lunch @Noor Haddad ")
    #expect(mentions == [WhatsAppMention(range: NSRange(location: 6, length: 12), jid: "15550100123@s.whatsapp.net", name: "Noor Haddad")])
    let (second, both) = WhatsAppMention.picking(jid: "15550100456@s.whatsapp.net", name: "Sami Aziz", in: text + "and @", mentions: mentions)
    #expect(second == "Lunch @Noor Haddad and @Sami Aziz ")
    #expect(WhatsAppMention.outgoing(second, mentions: both) == ("Lunch @15550100123 and @15550100456 ", ["15550100123@s.whatsapp.net", "15550100456@s.whatsapp.net"]))
}

@Test func aMessageWithMentionsSendsTheWireTextAndEachMentionedJID() throws {
    let module = WhatsAppModule(executable: URL(filePath: "/fixture/wacli"), store: URL(filePath: "/fixture/store"))
    let group = "120363000000000001@g.us"
    let noor = WhatsAppMention(range: NSRange(location: 3, length: 12), jid: "15550100123@s.whatsapp.net", name: "Noor Haddad")
    let mentioned = try #require(module.process(for: .message(group, text: "Hi @Noor Haddad", mentions: [noor])).arguments)
    #expect(Array(mentioned.dropFirst(2)) == ["--json", "send", "text", "--to", group, "--message", "Hi @15550100123", "--no-preview",
                                             "--mention", "15550100123@s.whatsapp.net"])
    let plain = try #require(module.process(for: .message(group, text: "Hi @Noor Haddad", mentions: [])).arguments)
    #expect(Array(plain.dropFirst(2)) == ["--json", "send", "text", "--to", group, "--message", "Hi @Noor Haddad", "--no-preview"])
}
