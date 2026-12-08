import Foundation
import Testing
@testable import BananaIMessage
import BananaWhatsApp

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
    #expect(Array(args.prefix(2)) == ["--store", store.path])
    return Array(args.dropFirst(2))
}

@Test func whatsAppReturnsToSelectedConversationWithUnmodifiedDraft() throws {
    let draft = "  First line\n\u{22}second\u{22} --help"
    for jid in ["1234@g.us", "1234-5678@g.us", "1234@s.whatsapp.net", "1234@lid"] {
        #expect(try command(.history(jid)) == ["--read-only", "--json", "messages", "list", "--chat", jid])
        #expect(try command(.send(jid, draft)) == ["--json", "send", "text", "--to", jid, "--message", draft, "--no-preview"])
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
    #expect(throws: WhatsAppFailure.self) { try command(.profilePreview("123@g.us")) }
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
