#if !BANANA_PUBLIC
import Foundation

enum MailSearchMerge {
    struct Result: Equatable {
        var rows: [MailRow]
        var hasMore: Bool
        var added: Int
    }

    static func merge(local: [MailRow], localMore: Bool, remote: [MailRow], gmailMore: Bool,
                      frontier: MailOrderKey?, limit: Int) -> Result {
        var seen = Set<MailConversationID>()
        var all: [MailRow] = []
        all.reserveCapacity(local.count + remote.count)
        for row in local where seen.insert(row.id).inserted { all.append(row) }
        var oldestRemote: MailOrderKey?
        for var row in remote where seen.insert(row.id).inserted {
            row.fromGmailSearch = true
            oldestRemote = oldestRemote.map { min($0, row.key) } ?? row.key
            all.append(row)
        }
        all.sort { $0.key > $1.key }
        var bound: MailOrderKey?
        if localMore, let last = local.last { bound = last.key }
        if gmailMore, let oldestRemote { bound = bound.map { max($0, oldestRemote) } ?? oldestRemote }
        var held = false
        if let bound {
            let keepFrom = frontier.map { min($0, bound) } ?? bound
            let before = all.count
            all.removeAll { $0.key < keepFrom }
            held = all.count < before
        }
        let rows = Array(all.prefix(limit))
        return Result(rows: rows, hasMore: held || all.count > limit || localMore || gmailMore,
                      added: rows.reduce(0) { $0 + ($1.fromGmailSearch ? 1 : 0) })
    }
}

#endif
