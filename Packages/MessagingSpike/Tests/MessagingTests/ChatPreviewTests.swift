@testable import BananaWhatsApp
import Foundation
import Testing

private let me = "15550009999@s.whatsapp.net"
private let noor = "15550001111@s.whatsapp.net"
private let direct = noor
private let group = "120363000000000001@g.us"
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func linkedNames() throws -> WhatsAppNames {
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"15550009999@s.whatsapp.net"}}"#.utf8))
    return names
}

private func row(_ id: String, in chat: String = direct, from sender: String = noor, at minute: Double,
                 text: String = "", fields: [String: Any] = [:]) -> [String: Any] {
    let base: [String: Any] = [
        "ChatJID": chat, "MsgID": id, "SenderJID": sender, "SenderName": sender == me ? "" : "Noor Haddad",
        "FromMe": sender == me, "Timestamp": ISO8601DateFormatter().string(from: start.addingTimeInterval(minute * 60)),
        "Text": text, "DisplayText": text.isEmpty ? "(message)" : text, "MediaType": "", "Revoked": false, "DeletedForMe": false,
    ]
    return base.merging(fields) { _, override in override }
}

private func records(_ rows: [[String: Any]]) throws -> [WhatsAppText] {
    try WhatsAppInbox.records(JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]]))
}

private func chat(_ jid: String, kind: String = "dm", lastMinute: Double) -> WhatsAppChat {
    WhatsAppChat(jid: jid, name: "", kind: kind, last_message_ts: start.addingTimeInterval(lastMinute * 60), archived: false, unread: false)
}

@Test func rowPreviewIsTheLatestMessageAPersonWouldReadWithItsOwnTime() throws {
    let names = try linkedNames()
    let page = try records([
        row("security", at: 9, fields: ["PayloadKind": "stub:E2E_ENCRYPTED"]),
        row("receipt", at: 8, fields: ["PayloadKind": "protocolMessage:INITIAL_SECURITY_NOTIFICATION_SETTING_SYNC"]),
        row("blank", at: 7, fields: ["PayloadKind": "messageContextInfo"]),
        row("hidden", at: 6, text: "Removed here", fields: ["DeletedForMe": true]),
        row("mine", from: me, at: 5, text: "On my way"),
        row("theirs", at: 4, text: "Where are you?"),
        row("left", in: group, at: 12, fields: ["PayloadKind": "stub:GROUP_PARTICIPANT_LEAVE"]),
        row("timer", in: group, at: 11, fields: ["PayloadKind": "protocolMessage:EPHEMERAL_SETTING"]),
        row("plan", in: group, at: 3, text: "Dinner at eight"),
    ])
    let previews = WhatsAppInbox.previews(page, names: names)
    #expect(previews[direct] == WhatsAppChatPreview(text: "You: On my way", date: start.addingTimeInterval(5 * 60)))
    #expect(previews[group] == WhatsAppChatPreview(text: "Noor Haddad: Dinner at eight", date: start.addingTimeInterval(3 * 60)))
    #expect(WhatsAppInbox.previews(Array(page.prefix(4)), names: names).isEmpty)
    let thread = WhatsAppInbox.timeline(records: page, cursor: nil, in: direct, names: names).messages
    #expect(thread.last(where: { $0.BananaNotice == nil })?.id == "mine")
}

@Test func mediaWithoutACaptionPreviewsAsAShortLabel() throws {
    let cases: [([String: Any], String)] = [
        (["MediaType": "image", "DisplayText": "Sent image"], "Photo"),
        (["MediaType": "image", "DisplayText": "Sent image", "MediaCaption": "Garden at noon"], "Garden at noon"),
        (["MediaType": "video", "DisplayText": "Sent video"], "Video"),
        (["MediaType": "gif", "DisplayText": "Sent gif"], "GIF"),
        (["MediaType": "audio", "DisplayText": "Sent audio", "MimeType": "audio/ogg; codecs=opus"], "Voice message"),
        (["MediaType": "audio", "DisplayText": "Sent audio", "MimeType": "audio/mpeg"], "Audio"),
        (["MediaType": "document", "DisplayText": "Sent document", "Filename": "Agenda.pdf"], "Agenda.pdf"),
        (["MediaType": "document", "DisplayText": "Sent document"], "Document"),
        (["MediaType": "sticker", "DisplayText": "Sent sticker"], "Sticker"),
        (["MediaType": "location", "DisplayText": "Sent location"], "Location"),
        (["MediaType": "live_location", "DisplayText": "Sent live location"], "Live location"),
        (["MediaType": "contact", "DisplayText": "Sent contact"], "Contact"),
        (["Text": "[Album: 3 images]", "DisplayText": "[Album: 3 images]"], "3 photos"),
        (["Revoked": true], "Message deleted"),
    ]
    for (fields, expected) in cases {
        let page = try records([row("media", at: 1, fields: fields)])
        #expect(WhatsAppInbox.previews(page, names: try linkedNames())[direct]?.text == expected)
        #expect(page.first?.listText == expected)
    }
}

@Test func reactionsPreviewTheWayWhatsAppListsThem() throws {
    let names = try linkedNames()
    let page = try records([
        row("love", at: 9, fields: ["ReactionToID": "plan", "ReactionEmoji": "❤️"]),
        row("plan", from: me, at: 5, text: "See you at six"),
        row("group-laugh", in: group, at: 9, fields: ["ReactionToID": "group-mine", "ReactionEmoji": "😂"]),
        row("group-mine", in: group, from: me, at: 4, text: "Bring snacks"),
    ])
    let previews = WhatsAppInbox.previews(page, names: names)
    #expect(previews[direct] == WhatsAppChatPreview(text: "Reacted ❤️ to “See you at six”", date: start.addingTimeInterval(9 * 60)))
    #expect(previews[group]?.text == "Noor Haddad reacted 😂 to “Bring snacks”")

    let own = try records([
        row("thumbs", from: me, at: 9, fields: ["ReactionToID": "question", "ReactionEmoji": "👍"]),
        row("question", at: 5, text: "Still on for six?"),
    ])
    #expect(WhatsAppInbox.previews(own, names: names)[direct]?.text == "You reacted 👍 to “Still on for six?”")
    let unknownTarget = try records([row("thumbs", from: me, at: 9, fields: ["ReactionToID": "older", "ReactionEmoji": "👍"])])
    #expect(WhatsAppInbox.previews(unknownTarget, names: names)[direct]?.text == "You reacted 👍 to a message")

    let skipped = try records([
        row("withdrawn", at: 12, fields: ["ReactionToID": "plan", "ReactionEmoji": ""]),
        row("love", at: 11, fields: ["ReactionToID": "plan", "ReactionEmoji": "❤️"]),
        row("between-others", in: group, at: 10, fields: ["ReactionToID": "group-theirs", "ReactionEmoji": "🔥"]),
        row("group-theirs", in: group, at: 8, text: "Photos are up"),
        row("unknown", at: 9, fields: ["ReactionToID": "gone", "ReactionEmoji": "😮"]),
        row("plan", from: me, at: 5, text: "See you at six"),
    ])
    let quiet = WhatsAppInbox.previews(skipped, names: names)
    #expect(quiet[direct] == WhatsAppChatPreview(text: "You: See you at six", date: start.addingTimeInterval(5 * 60)))
    #expect(quiet[group]?.text == "Noor Haddad: Photos are up")
}

private actor ReadRecorder {
    private(set) var jids: [String] = []

    func record(_ jid: String) {
        jids.append(jid)
    }
}

private actor ConcurrencyTracker {
    private let releaseThreshold: Int
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var started = 0
    private var gateOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(releaseThreshold: Int) {
        self.releaseThreshold = releaseThreshold
    }

    func enter() async {
        active += 1
        if active > peak { peak = active }
        started += 1
        if started >= releaseThreshold {
            gateOpen = true
            let pending = waiters
            waiters.removeAll()
            for continuation in pending { continuation.resume() }
        } else if !gateOpen {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
    }

    func exit() {
        active -= 1
    }
}

private actor CancellationGate {
    private let target: Int
    private(set) var started = 0
    private var released = false
    private var readyWaiter: CheckedContinuation<Void, Never>?
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []

    init(target: Int) {
        self.target = target
    }

    func enterAndHold() async {
        started += 1
        if started == target {
            readyWaiter?.resume()
            readyWaiter = nil
        }
        if !released {
            await withCheckedContinuation { continuation in
                holdWaiters.append(continuation)
            }
        }
    }

    func waitUntilStarted() async {
        if started >= target { return }
        await withCheckedContinuation { continuation in
            readyWaiter = continuation
        }
    }

    func releaseAll() {
        released = true
        let pending = holdWaiters
        holdWaiters.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

private actor BatchCollector {
    private(set) var batches: [[WhatsAppPreviewBook.ChatHistory]] = []

    func append(_ batch: [WhatsAppPreviewBook.ChatHistory]) {
        batches.append(batch)
    }
}

@Test func previewBookReadsChatsBeyondTheRecentPageOnlyWhenTheyChange() async throws {
    let names = try linkedNames()
    let other = "15550002222@s.whatsapp.net"
    let quiet = "15550003333@s.whatsapp.net"
    var chats = [chat(direct, lastMinute: 30), chat(group, kind: "group", lastMinute: 29), chat(other, lastMinute: 2), chat(quiet, lastMinute: 1)]
    let recent = try records([
        row("now", at: 30, text: "Here"),
        row("security", in: group, at: 29, fields: ["PayloadKind": "stub:E2E_ENCRYPTED"]),
    ])
    let history: [String: [WhatsAppText]] = [
        group: try records([row("security", in: group, at: 29, fields: ["PayloadKind": "stub:E2E_ENCRYPTED"]),
                            row("plan", in: group, at: 20, text: "Dinner at eight")]),
        other: try records([row("note", in: other, from: other, at: 2, text: "Thanks!")]),
        quiet: try records([row("created", in: quiet, from: quiet, at: 1, fields: ["PayloadKind": "stub:GROUP_CREATE"])]),
    ]
    let reads = ReadRecorder()
    var book = WhatsAppPreviewBook()
    book.absorb(recent: recent, complete: false, chats: chats, names: names)
    #expect(book.unresolved(chats, names: names).map(\.jid) == [group, other, quiet])
    book.absorb(await book.histories(chats, names: names) { chat in
        await reads.record(chat.jid)
        return history[chat.jid] ?? []
    }, names: names)
    let firstReads = await reads.jids
    #expect(firstReads.count == 3)
    #expect(Set(firstReads) == Set([group, other, quiet]))
    let shown = book.previews(chats, names: names)
    #expect(shown[direct]?.text == "Here")
    #expect(shown[group] == WhatsAppChatPreview(text: "Noor Haddad: Dinner at eight", date: start.addingTimeInterval(20 * 60)))
    #expect(shown[other]?.text == "Thanks!")
    #expect(shown[quiet] == nil)

    for _ in 0..<6 {
        book.absorb(recent: recent, complete: false, chats: chats, names: names)
        book.absorb(await book.histories(chats, names: names) { chat in
            await reads.record(chat.jid)
            return []
        }, names: names)
    }
    #expect(await reads.jids.count == 3)

    chats[1] = chat(group, kind: "group", lastMinute: 31)
    struct Offline: Error {}
    book.absorb(await book.histories(chats, names: names) { chat in
        await reads.record(chat.jid)
        throw Offline()
    }, names: names)
    #expect((await reads.jids).suffix(1) == [group])
    #expect(book.previews(chats, names: names)[group]?.text == "Noor Haddad: Dinner at eight")
    #expect(book.unresolved(chats, names: names).map(\.jid) == [group])

    let everything = try records([row("now", at: 30, text: "Here")])
    var settled = WhatsAppPreviewBook()
    settled.absorb(recent: everything, complete: true, chats: chats, names: names)
    #expect(settled.unresolved(chats, names: names).isEmpty)
    #expect(settled.previews(chats, names: names).keys.sorted() == [direct])
}

@Test func previewBookHydratesHistoriesConcurrentlyWithinBoundAndMatchesSerialOutput() async throws {
    let names = try linkedNames()
    let total = 12
    let limit = 4
    var chats: [WhatsAppChat] = []
    var history: [String: [WhatsAppText]] = [:]
    for index in 0..<total {
        let jid = String(format: "1555001%04d@s.whatsapp.net", index)
        let minute = Double(total - index)
        chats.append(chat(jid, lastMinute: minute))
        history[jid] = try records([row("msg-\(index)", in: jid, from: jid, at: minute, text: "Preview \(index)")])
    }
    let fixture = history

    var serialBook = WhatsAppPreviewBook()
    serialBook.absorb(await serialBook.histories(chats, names: names, concurrency: 1) { chat in
        fixture[chat.jid] ?? []
    }, names: names)

    let tracker = ConcurrencyTracker(releaseThreshold: limit)
    var concurrentBook = WhatsAppPreviewBook()
    concurrentBook.absorb(await concurrentBook.histories(chats, names: names, concurrency: limit) { chat in
        await tracker.enter()
        await Task.yield()
        await tracker.exit()
        return fixture[chat.jid] ?? []
    }, names: names)

    #expect(await tracker.peak == limit)
    #expect(await tracker.started == total)
    #expect(concurrentBook == serialBook)
    #expect(concurrentBook.previews(chats, names: names) == serialBook.previews(chats, names: names))

    let collector = BatchCollector()
    var batchedBook = WhatsAppPreviewBook()
    await batchedBook.histories(chats, names: names, concurrency: limit, batchSize: 3) { chat in
        fixture[chat.jid] ?? []
    } onBatch: { batch in
        await collector.append(batch)
    }
    let batches = await collector.batches
    #expect(batches.count == 4)
    for batch in batches {
        batchedBook.absorb(batch, names: names)
    }
    #expect(batchedBook == serialBook)
    #expect(batchedBook.previews(chats, names: names) == serialBook.previews(chats, names: names))
}

@Test func previewHistoryCollectionPreservesInputOrderAndBoundsOversizedBatches() async throws {
    let names = try linkedNames()
    let chats = [chat(direct, lastMinute: 20), chat(group, kind: "group", lastMinute: 10)]
    let first = chats[0].jid
    let gate = CancellationGate(target: 1)
    let book = WhatsAppPreviewBook()
    let results = await book.histories(chats, names: names, concurrency: 2) { chat in
        if chat.jid == first {
            await gate.enterAndHold()
        } else {
            await gate.waitUntilStarted()
            await gate.releaseAll()
        }
        return []
    }
    #expect(results.map { $0.chat.jid } == chats.map { $0.jid })
    let collector = BatchCollector()
    await book.histories(chats, names: names, batchSize: .max) { _ in [] } onBatch: { batch in
        await collector.append(batch)
    }
    #expect(await collector.batches.map { $0.count } == [2])
}

@Test func previewBookStopsSchedulingHistoryReadsWhenCancelled() async throws {
    let names = try linkedNames()
    let total = 20
    let limit = 4
    let chats = (0..<total).map { index in
        chat(String(format: "1555002%04d@s.whatsapp.net", index), lastMinute: Double(total - index))
    }
    let gate = CancellationGate(target: limit)
    let book = WhatsAppPreviewBook()
    let task = Task {
        await book.histories(chats, names: names, concurrency: limit) { _ in
            await gate.enterAndHold()
            try Task.checkCancellation()
            return []
        }
    }
    await gate.waitUntilStarted()
    task.cancel()
    await gate.releaseAll()
    let results = await task.value
    #expect(await gate.started == limit)
    #expect(results.isEmpty)
}

@Test func aSentMessagePreviewsAtOnceAndGivesWayToTheStoredEchoOrAFailure() throws {
    let names = try linkedNames()
    let stored = WhatsAppChatPreview(text: "Where are you?", date: start)
    var sending = WhatsAppPendingMessage(account: "acct", chatJID: direct, text: "On my way", createdAt: start.addingTimeInterval(60))
    #expect(WhatsAppChatPreview.latest(stored, pending: [sending]) == WhatsAppChatPreview(text: "You: On my way", date: sending.createdAt))
    #expect(WhatsAppChatPreview.latest(nil, pending: [sending])?.text == "You: On my way")
    let echo = WhatsAppChatPreview(text: "You: On my way", date: start.addingTimeInterval(61))
    #expect(WhatsAppChatPreview.latest(echo, pending: [sending]) == echo)
    sending.status = .failed
    #expect(WhatsAppChatPreview.latest(stored, pending: [sending]) == stored)

    var book = WhatsAppPreviewBook()
    let chatAtSend = chat(direct, lastMinute: 1)
    book.absorb(history: try records([row("echo", from: me, at: 1, text: "On my way")]), for: chatAtSend, names: names)
    book.absorb(history: try records([row("older", at: 0, text: "Where are you?")]), for: chat(direct, lastMinute: 0), names: names)
    #expect(book.preview(for: chatAtSend, names: names)?.text == "You: On my way")
}

@Test func anInFlightMessageShowsOnceWhenItsEchoArrivesBeforeTheSendReturns() throws {
    let names = try linkedNames()
    let tapped = start.addingTimeInterval(600)
    let sending = WhatsAppPendingMessage(id: "pending:a", account: "acct", chatJID: direct, text: "On my way", createdAt: tapped)
    let earlier = try records([row("a-minute-before", from: me, at: 9, text: "On my way")])
    let echo = try records([row("echo", from: me, at: 10.02, text: "On my way")])
    let history = WhatsAppInbox.timeline(records: echo + earlier, cursor: nil, in: direct, names: names).messages
    #expect(WhatsAppOutbox.unechoed([sending], in: history, names: names).isEmpty)
    #expect(WhatsAppOutbox.unechoed([sending], in: earlier, names: names) == [sending])

    let repeated = WhatsAppPendingMessage(id: "pending:b", account: "acct", chatJID: direct, text: "On my way", createdAt: tapped.addingTimeInterval(2))
    #expect(WhatsAppOutbox.unechoed([sending, repeated], in: history, names: names).map(\.id) == ["pending:b"])

    var failed = sending
    failed.status = .failed
    #expect(WhatsAppOutbox.unechoed([failed], in: history, names: names) == [failed])

    var acknowledged = sending
    acknowledged.status = .sent
    acknowledged.serverID = "echo"
    #expect(WhatsAppOutbox.unechoed([acknowledged], in: history, names: names).isEmpty)
    acknowledged.serverID = "elsewhere"
    #expect(WhatsAppOutbox.unechoed([acknowledged], in: history, names: names) == [acknowledged])

    var outbox = WhatsAppOutbox(items: [sending])
    let whileSending = outbox.reconcile(with: history, in: direct, account: "acct", names: names)
    #expect(!whileSending)
    outbox.markSent(id: sending.id, serverID: nil)
    let beforeTheEcho = outbox.reconcile(with: earlier, in: direct, account: "acct", names: names)
    #expect(!beforeTheEcho)
    let afterTheEcho = outbox.reconcile(with: history, in: direct, account: "acct", names: names)
    #expect(afterTheEcho)
    #expect(outbox.items.isEmpty)
}

@Test func anHDCopyOfAPhotoShowsAsOneBubbleAndStillMarksTheChatRead() throws {
    let names = try linkedNames()
    let photo: [String: Any] = ["MediaType": "image", "DisplayText": "Sent image", "MediaCaption": "Garden at noon"]
    let page = try records([
        row("hd", at: 2, fields: photo.merging(["PayloadKind": "dualUpload:sd"]) { _, new in new }),
        row("sd", at: 1.9, fields: photo),
        row("before", at: 1, text: "Look"),
    ])
    let messages = WhatsAppInbox.timeline(records: page, cursor: nil, in: direct, names: names).messages
    #expect(WhatsAppInbox.chatItems(messages, names: names).map(\.id) == ["before", "sd"])
    #expect(messages.last(where: \.isInboundReadBoundary)?.id == "hd")
    #expect(WhatsAppInbox.previews(page, names: names)[direct] == WhatsAppChatPreview(text: "Garden at noon", date: start.addingTimeInterval(1.9 * 60)))

    let orphan = try records([row("hd", at: 2, fields: photo.merging(["PayloadKind": "dualUpload:sd"]) { _, new in new })])
    let alone = WhatsAppInbox.timeline(records: orphan, cursor: nil, in: direct, names: names).messages
    #expect(WhatsAppInbox.chatItems(alone, names: names).map(\.id) == ["hd"])
    #expect(WhatsAppInbox.previews(orphan, names: names)[direct]?.text == "Garden at noon")
}

@Test func cancelledPreviewReadsDoNotPublishCompletedBatches() async throws {
    let names = try linkedNames()
    let chats = [chat(direct, lastMinute: 1)]
    let gate = CancellationGate(target: 1)
    let collector = BatchCollector()
    let task = Task {
        await WhatsAppPreviewBook().histories(chats, names: names, batchSize: 1) { _ in
            await gate.enterAndHold()
            return []
        } onBatch: { batch in
            await collector.append(batch)
        }
    }
    await gate.waitUntilStarted()
    task.cancel()
    await gate.releaseAll()
    await task.value
    #expect(await collector.batches.isEmpty)
}
