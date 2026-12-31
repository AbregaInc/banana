#if !BANANA_PUBLIC
import Foundation
import GRDB

actor MailCloudFeedSync {
    enum Failure: Error { case busy, invalidLimit }
    static let pageSize = 500
    static let sliceSize = 100
    private let stores: MailStores
    private let writer: MailWriter
    private let source: any MailCloudFeedSource
    private let recover: GmailHistorySync.Recover
    private var running = Set<String>()
    private var unavailableUntil: [String: Int64] = [:]
    private var headAsked = Set<String>()

    init(stores: MailStores, writer: MailWriter, source: any MailCloudFeedSource,
         recover: @escaping GmailHistorySync.Recover) {
        self.stores = stores; self.writer = writer; self.source = source; self.recover = recover
    }

    func pass(account rawAccount: String, nowMS: Int64, maximumPages: Int = 4) async throws -> GmailMailboxSync.Progress? {
        guard (1...100).contains(maximumPages), nowMS >= 0 else { throw Failure.invalidLimit }
        let account = rawAccount.lowercased()
        if let until = unavailableUntil[account], until > nowMS { return nil }
        guard running.insert(account).inserted else { throw Failure.busy }
        defer { running.remove(account) }
        var state = try await stores.index.read { try MailCloudFeedIndex.state(account: account, in: $0) }
        if state?.walked != true, headAsked.insert(account).inserted,
           let head = try? await source.head(account: account, limit: Self.pageSize), head.head == true, !head.entries.isEmpty {
            try Task.checkCancellation()
            if state?.epoch != head.epoch {
                state = try await writer.transactValue { db in
                    (try MailCloudFeedIndex.begin(account: account, epoch: head.epoch, in: db), MailStoreChange())
                }
            }
            _ = try await apply(head, account: account, expected: state!, nowMS: nowMS, advances: false)
            return GmailMailboxSync.Progress(hasMore: true, checkpoint: nil, enumerationComplete: false, downloadingOlderMail: true)
        }
        var downloadingOlderMail = state == nil
        var fresh = true
        for _ in 0..<maximumPages {
            try Task.checkCancellation()
            let page: MailCloudFeedPage
            do {
                page = try await source.page(account: account, after: state?.cursor, limit: Self.pageSize, fresh: fresh)
            } catch MailCloudFeedError.unavailable {
                unavailableUntil[account] = nowMS + 600_000
                return nil
            } catch MailCloudFeedError.expired {
                let epoch = state?.epoch ?? ""
                state = try await writer.transactValue { db in
                    (try MailCloudFeedIndex.begin(account: account, epoch: epoch, in: db), MailStoreChange())
                }
                continue
            }
            unavailableUntil[account] = nil
            downloadingOlderMail = !page.complete
            fresh = false
            if state?.epoch != page.epoch {
                let readFromZero = state?.cursor == nil
                state = try await writer.transactValue { db in
                    (try MailCloudFeedIndex.begin(account: account, epoch: page.epoch, in: db), MailStoreChange())
                }
                if !readFromZero { continue }
            }
            state = try await apply(page, account: account, expected: state!, nowMS: nowMS)
            if !page.more {
                if let reached = state, reached.walked != true {
                    state = try await writer.transactValue { db in
                        (try MailCloudFeedIndex.markWalked(account: account, expected: reached, in: db), MailStoreChange())
                    }
                }
                var catchingUp = state?.catchUpMaxPK != nil
                if catchingUp && page.complete { catchingUp = try await check(account: account, nowMS: nowMS) }
                return GmailMailboxSync.Progress(hasMore: catchingUp, checkpoint: nil,
                                                 enumerationComplete: page.complete && !catchingUp,
                                                 downloadingOlderMail: !page.complete,
                                                 waitingOnCloud: !page.complete && catchingUp)
            }
        }
        return GmailMailboxSync.Progress(hasMore: true, checkpoint: nil, enumerationComplete: false,
                                         downloadingOlderMail: downloadingOlderMail)
    }

    private func apply(_ page: MailCloudFeedPage, account: String, expected: MailCloudFeedIndex.State,
                       nowMS: Int64, advances: Bool = true) async throws -> MailCloudFeedIndex.State {
        if advances, page.entries.isEmpty, !page.more, !page.cursor.isEmpty, page.cursor == expected.cursor, page.epoch == expected.epoch {
            try Task.checkCancellation()
            let recent = try await stores.index.read { db in
                guard try MailCloudFeedIndex.state(account: account, in: db) == expected else {
                    throw MailCloudFeedIndex.Failure.changedCursor
                }
                let position = try MailSyncCheckpoint.position(account: account, in: db)
                return MailSyncCheckpoint.isRecent(position.synced, nowMS: nowMS)
            }
            if recent { return expected }
        }
        var state = expected
        for start in stride(from: 0, to: max(page.entries.count, 1), by: Self.sliceSize) {
            try Task.checkCancellation()
            let end = min(start + Self.sliceSize, page.entries.count)
            var part = page
            part.entries = Array(page.entries[start..<end])
            let last = end == page.entries.count, current = state
            let applied = try await writer.transactValue { db in
                let value = try MailCloudFeedIndex.apply(part, account: account, expected: current, nowMS: nowMS,
                                                         finishesPage: last && advances, in: db)
                return (value, value.change)
            }
            state = applied.state
            if !applied.deleted.isEmpty { try await recover(account) }
        }
        return state
    }

    private func check(account: String, nowMS: Int64) async throws -> Bool {
        for _ in 0..<5 {
            try Task.checkCancellation()
            guard let state = try await stores.index.read({ try MailCloudFeedIndex.state(account: account, in: $0) }) else { return false }
            let ids = try await stores.index.read { try MailCloudFeedIndex.unseen(account: account, state: state, limit: 100, in: $0) }
            if ids.isEmpty {
                _ = try await writer.transactValue { db in
                    (try MailCloudFeedIndex.finishCatchUp(account: account, expected: state, in: db), MailStoreChange())
                }
                return false
            }
            try await source.check(account: account, ids: ids)
            _ = try await writer.transact { db in
                try MailCloudFeedIndex.checked(account: account, ids: ids, in: db)
                return MailStoreChange()
            }
        }
        return true
    }
}

#endif
