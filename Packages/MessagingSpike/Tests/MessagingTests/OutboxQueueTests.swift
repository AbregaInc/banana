@testable import BananaWhatsApp
import Foundation
import Testing

@MainActor
private final class AsyncGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            waiting = continuation
        }
    }

    func open() {
        opened = true
        let continuation = waiting
        waiting = nil
        continuation?.resume()
    }
}

@Test @MainActor func outboxQueuePreservesFIFOOrderPerCanonicalChatAcrossSendsAndReactions() async throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"42@lid","jid":"15550001111@s.whatsapp.net","lid":"42@lid","name":"Noor","resolved":true}]}"#.utf8))
    let queue = WhatsAppOutboxQueue()
    var events: [String] = []
    let firstStarted = AsyncGate()
    let releaseFirst = AsyncGate()
    let reactionStarted = AsyncGate()
    let releaseReaction = AsyncGate()
    let secondFinished = AsyncGate()

    queue.scheduleSend(account: "acct-1", chatJID: "15550001111@s.whatsapp.net", names: names) {
        events.append("send1:start")
        firstStarted.open()
        await releaseFirst.wait()
        events.append("send1:end")
    }
    queue.scheduleReaction(id: "r-1", account: "acct-1", chatJID: "42@lid", names: names) {
        events.append("reaction1:start")
        reactionStarted.open()
        await releaseReaction.wait()
        events.append("reaction1:end")
    }
    queue.scheduleSend(account: "acct-1", chatJID: "15550001111@s.whatsapp.net", names: names) {
        events.append("send2:start")
        events.append("send2:end")
        secondFinished.open()
    }

    await firstStarted.wait()
    await Task.yield()
    #expect(events == ["send1:start"])

    releaseFirst.open()
    await reactionStarted.wait()
    await Task.yield()
    #expect(events == ["send1:start", "send1:end", "reaction1:start"])

    releaseReaction.open()
    await secondFinished.wait()
    #expect(events == ["send1:start", "send1:end", "reaction1:start", "reaction1:end", "send2:start", "send2:end"])
}

@Test @MainActor func outboxQueueRunsDifferentChatsAndAccountsConcurrently() async {
    let queue = WhatsAppOutboxQueue()
    let names = WhatsAppNames()
    var events: [String] = []
    let chatAStarted = AsyncGate()
    let releaseChatA = AsyncGate()
    let chatADone = AsyncGate()
    let chatBDone = AsyncGate()
    let otherAccountDone = AsyncGate()

    queue.scheduleSend(account: "acct-1", chatJID: "chat-a@g.us", names: names) {
        events.append("a:start")
        chatAStarted.open()
        await releaseChatA.wait()
        events.append("a:end")
        chatADone.open()
    }
    queue.scheduleSend(account: "acct-1", chatJID: "chat-b@g.us", names: names) {
        events.append("b:done")
        chatBDone.open()
    }
    queue.scheduleSend(account: "acct-2", chatJID: "chat-a@g.us", names: names) {
        events.append("acct2:done")
        otherAccountDone.open()
    }

    await chatAStarted.wait()
    await chatBDone.wait()
    await otherAccountDone.wait()
    #expect(events.contains("b:done"))
    #expect(events.contains("acct2:done"))
    #expect(!events.contains("a:end"))

    releaseChatA.open()
    await chatADone.wait()
    #expect(events.last == "a:end")
}

@Test @MainActor func resumeReactionsDeduplicatesInFlightDeliveriesAndFiltersByAccount() async {
    let queue = WhatsAppOutboxQueue()
    let names = WhatsAppNames()
    var outbox = WhatsAppOutbox()
    let active = outbox.react("👍", to: "m1", sender: "s1", in: "1@g.us", account: "acct-1", names: names)
    _ = outbox.react("❤️", to: "m2", sender: "s2", in: "1@g.us", account: "acct-2", names: names)
    let sent = outbox.react("😂", to: "m3", sender: "s3", in: "1@g.us", account: "acct-1", names: names)
    outbox.markReactionSent(id: sent.id)

    var delivered: [String] = []
    let firstStarted = AsyncGate()
    let releaseFirst = AsyncGate()
    let firstFinished = AsyncGate()

    queue.resumeReactions(in: outbox, account: "acct-1", names: names) { item in
        delivered.append(item.id)
        firstStarted.open()
        await releaseFirst.wait()
        firstFinished.open()
    }

    await firstStarted.wait()
    queue.resumeReactions(in: outbox, account: "acct-1", names: names) { item in
        delivered.append("duplicate:" + item.id)
    }
    await Task.yield()
    #expect(delivered == [active.id])

    releaseFirst.open()
    await firstFinished.wait()

    let flushed = AsyncGate()
    queue.scheduleSend(account: "acct-1", chatJID: "1@g.us", names: names) {
        flushed.open()
    }
    await flushed.wait()

    let secondFinished = AsyncGate()
    queue.resumeReactions(in: outbox, account: "acct-1", names: names) { item in
        delivered.append(item.id)
        secondFinished.open()
    }
    await secondFinished.wait()
    #expect(delivered == [active.id, active.id])
}

@Test @MainActor func cancelAllCancelsQueuedTasksAndClearsInFlightReactions() async {
    let queue = WhatsAppOutboxQueue()
    let names = WhatsAppNames()
    var outbox = WhatsAppOutbox()
    let reaction = outbox.react("🙏", to: "m9", sender: "s9", in: "9@g.us", account: "acct-1", names: names)

    let sendStarted = AsyncGate()
    let sendCancelled = AsyncGate()
    let queuedReactionSawCancel = AsyncGate()
    var sendWasCancelled = false
    var queuedReactionWasCancelled = false

    queue.scheduleSend(account: "acct-1", chatJID: "9@g.us", names: names) {
        sendStarted.open()
        try? await Task.sleep(for: .seconds(60))
        sendWasCancelled = Task.isCancelled
        sendCancelled.open()
    }
    queue.resumeReactions(in: outbox, account: "acct-1", names: names) { _ in
        queuedReactionWasCancelled = Task.isCancelled
        queuedReactionSawCancel.open()
    }

    await sendStarted.wait()
    queue.cancelAll()
    await sendCancelled.wait()
    await queuedReactionSawCancel.wait()
    #expect(sendWasCancelled)
    #expect(queuedReactionWasCancelled)

    let resumedAfterCancel = AsyncGate()
    var resumedIDs: [String] = []
    queue.resumeReactions(in: outbox, account: "acct-1", names: names) { item in
        resumedIDs.append(item.id)
        resumedAfterCancel.open()
    }
    await resumedAfterCancel.wait()
    #expect(resumedIDs == [reaction.id])
}

@Test @MainActor func duplicateReactionSchedulingSharesOneDeliveryUntilTheLaneDrains() async {
    let queue = WhatsAppOutboxQueue()
    let names = WhatsAppNames()
    let drained = AsyncGate()
    var deliveries = 0
    for _ in 0..<2 {
        queue.scheduleReaction(id: "pending", account: "account", chatJID: "group@g.us", names: names) {
            deliveries += 1
        }
    }
    queue.scheduleSend(account: "account", chatJID: "group@g.us", names: names) {
        drained.open()
    }
    await drained.wait()
    #expect(deliveries == 1)
}
