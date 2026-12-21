#if !BANANA_PUBLIC
import Foundation

enum MailBadgeLaunchRead {
    @MainActor static func mirrored() -> Int? {
        MailBadgeCounts.mirrored(in: .standard)?.unreadInFirstSplit
    }

    @MainActor static func read() async -> Int? {
        guard BananaAccount.shared.account != nil else { return nil }
        let accounts = Set(MailCloudAccess().connectedAccountIDs)
        guard !accounts.isEmpty else { return 0 }
        let index = MailDirectories.indexDatabase(under: AppSupport.directory.appending(path: "BananaMail", directoryHint: .isDirectory))
        return try? await Task.detached(priority: .utility) {
            let queue = try MailStores.openIndexForCounting(at: index)
            let request = PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 1,
                                      allowedAccounts: accounts)
            let counts = try queue.read { try MailIndexReader.counts(request, in: $0) }
            return MailInboxCount.place(unread: counts.unread, total: counts.total).unread.value
        }.value
    }
}

#endif
