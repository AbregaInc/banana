#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import SwiftUI

@MainActor
final class MobileWhatsAppPortraits: ObservableObject, WhatsAppPhotoDirectory {
    static let shared = MobileWhatsAppPortraits()

    @Published private(set) var session: String?
    private let store: WhatsAppPortraitStore
    private let account = MobileWhatsApp.shared
    private var reachesMac = false
    private var listed: [String] = []
    private var sweep: Task<Void, Never>?
    private var sweeps = 0
    private static let sweepRounds = 4
    private var owner: String?
    private var names = WhatsAppNames()
    private var observations: Set<AnyCancellable> = []

    var portraitSessionID: String? { session }

    private init() {
        #if DEBUG
        if Self.usesSamples {
            store = WhatsAppPortraitStore(directory: URL.temporaryDirectory.appending(path: "WhatsAppSamplePortraits", directoryHint: .isDirectory)) {
                try await Self.sample($0)
            }
        } else {
            store = WhatsAppPortraitStore(directory: Self.directory, report: Self.journal, fetchMany: { try await Self.askMacForMany($0) }) { try await Self.askMac($0) }
        }
        #else
        store = WhatsAppPortraitStore(directory: Self.directory, report: Self.journal, fetchMany: { try await Self.askMacForMany($0) }) { try await Self.askMac($0) }
        #endif
        var changes: [AnyPublisher<Void, Never>] = [
            account.objectWillChange.eraseToAnyPublisher(),
            account.relayClient.objectWillChange.eraseToAnyPublisher()
        ]
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        changes.append(NotificationCenter.default.publisher(for: DesktopAssistantLink.didChangeNotification).map { _ in }.eraseToAnyPublisher())
        #endif
        Publishers.MergeMany(changes)
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.settle() }
            .store(in: &observations)
        settle()
    }

    func profilePhoto(for jid: String, full: Bool) async -> CGImage? {
        guard let owner else { return nil }
        return await store.image(owner: owner, identities: names.portraitIdentities(for: jid), full: full, savedOnly: !reachesMac)
    }

    func savedProfilePhoto(for jid: String, full: Bool) async -> CGImage? {
        guard let owner else { return nil }
        return await store.image(owner: owner, identities: names.portraitIdentities(for: jid), full: full, savedOnly: true)
    }

    func cachedProfilePhoto(for jid: String, full: Bool) -> CGImage? {
        guard let owner else { return nil }
        return store.cached(owner: owner, identities: names.portraitIdentities(for: jid), full: full)
    }

    func clear() {
        sweep?.cancel()
        sweep = nil
        listed = []
        Task { await store.reset() }
    }

    private func prefetch(owner: String, chats: [String]) {
        let people = chats.map { names.portraitIdentities(for: $0) }
        sweep?.cancel()
        sweep = Task { [weak self, store] in
            for _ in 0..<Self.sweepRounds {
                let outcome = await store.prefetch(owner: owner, people: people)
                guard let self, !Task.isCancelled, self.owner == owner else { return }
                if outcome.saved > 0 {
                    self.sweeps += 1
                    self.settle()
                }
                guard outcome.pending > 0 else { return }
                do { try await Task.sleep(for: .seconds(65)) } catch { return }
            }
        }
    }

    private func settle() {
        let owner = account.ownerAccount
        self.owner = owner
        names = account.names
        let reaches = owner != nil && Self.macAnswers(hub: account.isUsingMacHub, reachable: account.relayClient.macReachable)
        let returned = reaches && !reachesMac
        if returned { Task { await store.resume() } }
        reachesMac = reaches
        let chats = reaches ? account.chats.map(\.jid) : []
        if let owner, reaches, !chats.isEmpty, returned || chats != listed {
            prefetch(owner: owner, chats: chats)
        }
        listed = chats
        let next = owner.map { $0 + (reaches ? ":mac" : ":saved") + (sweeps > 0 ? ":\(sweeps)" : "") }
        if session != next { session = next }
    }

    private static func macAnswers(hub: Bool, reachable: Bool) -> Bool {
        #if DEBUG
        if usesSamples { return true }
        #endif
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return DesktopAssistantLink.shared.isPaired && (reachable || !hub)
        #else
        return false
        #endif
    }

    private static let journal: WhatsAppPortraitStore.Report = { PlaybackDiagnostics.shared.log("💬 portraits", $0) }

    private static func askMac(_ request: WhatsAppPortrait.Request) async throws -> WhatsAppPortrait.Reply {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return try await DesktopAssistantLink.shared.fetchWhatsAppPortrait(request)
        #else
        throw WhatsAppPortrait.Failure.declined
        #endif
    }

    private static func askMacForMany(_ request: WhatsAppPortraitBatch.Request) async throws -> WhatsAppPortraitBatch.Reply {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return try await DesktopAssistantLink.shared.fetchWhatsAppPortraits(request)
        #else
        throw WhatsAppPortrait.Failure.declined
        #endif
    }

    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "WhatsAppHub", directoryHint: .isDirectory)
            .appending(path: "portraits", directoryHint: .isDirectory)
    }

    #if DEBUG
    private static let usesSamples = ["--ui-preview", "--mail-fixtures"].allSatisfy(ProcessInfo.processInfo.arguments.contains)

    private static func sample(_ request: WhatsAppPortrait.Request) async throws -> WhatsAppPortrait.Reply {
        let owner = shared.owner ?? ""
        let side: CGFloat = request.full ? 640 : 96
        let hue = CGFloat(request.jid.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) } % 360) / 360
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let symbol = UIImage(systemName: request.jid.hasSuffix("@g.us") ? "person.2.fill" : "person.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.45, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            if let symbol {
                symbol.draw(at: CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2))
            }
        }
        return WhatsAppPortrait.reply(saved: bytes, identity: request.jid, modified: Date(), full: request.full, owner: owner, known: request.known)
    }
    #endif
}

struct MobileWhatsAppPhotos: ViewModifier {
    @ObservedObject private var portraits = MobileWhatsAppPortraits.shared

    func body(content: Content) -> some View {
        content
            .environment(\.whatsAppDirectory, portraits)
            .environment(\.whatsAppPhotoSession, portraits.session)
    }
}

struct MobileWhatsAppPortrait<Placeholder: View>: View {
    let jid: String
    let size: CGFloat
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        WhatsAppProfilePhoto(jid: jid, thumbnailSize: size, placeholder: placeholder)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .modifier(MobileWhatsAppPhotos())
    }
}
#endif
