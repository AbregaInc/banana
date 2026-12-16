import Foundation
import Testing
@testable import BananaWhatsApp

private let group = "120363000000000001@g.us"

private func arguments(_ action: WhatsAppAction) throws -> [String] {
    let module = WhatsAppModule(executable: URL(filePath: "/fixture/wacli"), store: URL(filePath: "/fixture/store"))
    return Array(try #require(module.process(for: action).arguments).dropFirst(2))
}

private func output(_ data: String) -> Data {
    Data(#"{"success":true,"data":\#(data),"error":null}"#.utf8)
}

private let twoRead = output(#"{"action":"mark-read","chat":"120363000000000001@g.us","ok":true,"receipt":"unknown","receipts":2,"sender_notified":null}"#)
private let oneHidden = output(#"{"action":"mark-read","chat":"120363000000000001@g.us","ok":true,"receipt":"read-self","receipts":1,"sender_notified":false}"#)
private let nothingUnread = output(#"{"action":"mark-read","chat":"120363000000000001@g.us","local_only":true,"ok":true,"receipts":0}"#)
private let chatStateOnly = output(#"{"action":"mark-read","chat":"120363000000000001@g.us","ok":true}"#)

private struct Refusal: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@Test func readingAsksTheConnectorForReadReceiptsUpToWhatWasShown() throws {
    #expect(try arguments(.readReceipts(chat: group, through: "3EB0VISIBLE"))
        == ["--json", "chats", "mark-read", "--chat", group, "--through-message-id", "3EB0VISIBLE", "--receipts"])
    #expect(try arguments(.readReceipts(chat: group, through: nil))
        == ["--json", "chats", "mark-read", "--chat", group, "--receipts"])
    for through in ["", " 3EB0VISIBLE", "3EB0VISIBLE\n"] {
        #expect(throws: WhatsAppFailure.self) { try arguments(.readReceipts(chat: group, through: through)) }
    }
    #expect(throws: WhatsAppFailure.self) { try arguments(.readReceipts(chat: "--help", through: nil)) }
}

@Test func receiptOutputSaysHowManyWentAndWhetherTheSenderIsTold() throws {
    #expect(try WhatsAppRead.receiptsSent(twoRead, in: group, names: .init()) == .sent(2, hidden: false))
    #expect(try WhatsAppRead.receiptsSent(oneHidden, in: group, names: .init()) == .sent(1, hidden: true))
    #expect(try WhatsAppRead.receiptsSent(nothingUnread, in: group, names: .init()) == .sent(0, hidden: false))
    #expect(throws: WhatsAppInbox.Failure.self) { try WhatsAppRead.receiptsSent(chatStateOnly, in: group, names: .init()) }
    #expect(throws: WhatsAppInbox.Failure.self) { try WhatsAppRead.receiptsSent(twoRead, in: "120363000000000002@g.us", names: .init()) }
    #expect(throws: WhatsAppInbox.Failure.self) {
        try WhatsAppRead.receiptsSent(Data(#"{"success":false,"data":null,"error":"not connected"}"#.utf8), in: group, names: .init())
    }
}

@Test func aReadSendsReceiptsFirstThenMarksTheChat() async {
    var steps: [String] = []
    let report = await WhatsAppRead.perform(chat: group, names: .init(),
                                            receipts: { steps.append("receipts"); return twoRead },
                                            chatState: { steps.append("chat state") })
    #expect(steps == ["receipts", "chat state"])
    #expect(report.reachedWhatsApp)
    #expect(report.receipts == .sent(2, hidden: false))
    #expect(report.chatStateFailure == nil)
    #expect(report.journal.hasPrefix("receipts 2 read, chat marked read, "))
    #expect(report.journal.hasSuffix(" ms"))
}

@Test func aReadThatReachesWhatsAppEitherWayIsTaken() async {
    let receiptsOnly = await WhatsAppRead.perform(chat: group, names: .init(),
                                                  receipts: { oneHidden },
                                                  chatState: { throw Refusal("app state key 120363000000000001@g.us unavailable") })
    #expect(receiptsOnly.reachedWhatsApp)
    #expect(receiptsOnly.journal.hasPrefix("receipts 1 read-self, chat not marked (app state key <jid> unavailable), "))

    let chatOnly = await WhatsAppRead.perform(chat: group, names: .init(),
                                              receipts: { throw Refusal("message 3EB0 has no valid group sender") },
                                              chatState: {})
    #expect(chatOnly.reachedWhatsApp)
    #expect(chatOnly.journal.hasPrefix("receipts failed (message 3EB0 has no valid group sender), chat marked read, "))
}

@Test func aReadNeitherPartDeliveredIsNotTakenAndSaysWhy() async {
    let report = await WhatsAppRead.perform(chat: group, names: .init(),
                                            receipts: { throw Refusal("not connected") },
                                            chatState: { throw Refusal("sync WhatsApp chat state before update: timeout") })
    #expect(!report.reachedWhatsApp)
    #expect(report.failure == "not connected; sync WhatsApp chat state before update: timeout")
    #expect(report.journal.hasPrefix("not taken: receipts failed (not connected), chat not marked (sync WhatsApp chat state before update: timeout), "))
}

@Test func theJournalNamesNoChatOrPerson() {
    let message = "send read receipts to 15550001111@s.whatsapp.net in 120363000000000001@g.us for 99887766:12@lid"
    #expect(WhatsAppReadReport.withoutIdentities(message) == "send read receipts to <jid> in <jid> for <jid>")
}
