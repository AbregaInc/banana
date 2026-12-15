import AppKit
import SwiftUI
import Vision
@testable import Banana_Local_Beta

@main struct Review {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(Bundle.main.bundleIdentifier == "org.example.banana-recovery-fixture")
        let environment = ProcessInfo.processInfo.environment
        let id = environment["FIXTURE_ACCOUNT"]!
        let folder = URL(filePath: environment["FIXTURE_STAGE"]!)
        UserDefaults.standard.set(id, forKey: "whatsAppAccount")
        let lane = MessagesInboxLane(rawValue: environment["FIXTURE_LANE"] ?? "secondary")!
        UserDefaults.standard.set(lane.rawValue, forKey: "messagesInboxLane")
        UserDefaults.standard.set(true, forKey: "messagesInboxUnreadWhatsApp")
        let account = MacWhatsAppAccount.shared
        account.scope = .whatsApp
        defer { account.cancelPairing() }
        func inbox(_ activity: ControlActiveState) -> some View {
            MacMessagesView().environment(\.controlActiveState, activity).background(Color(nsColor: .windowBackgroundColor))
        }
        let host = NSHostingView(rootView: inbox(.inactive))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 918, height: 728),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host

        func readerShows(_ expected: String, excluding: String, list: Bool = false) async throws -> Bool {
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(150))
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = list ? .accurate : .fast
                request.usesLanguageCorrection = false
                request.regionOfInterest = CGRect(x: list ? 0 : 0.5, y: 0, width: 0.5, height: 1)
                try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if list, let directory = environment["BANANA_MESSAGES_RENDER_DIR"] {
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: directory).appending(path: lane.rawValue + "-" + expected + ".png"))
                }
                if text.localizedCaseInsensitiveContains(expected) && !text.localizedCaseInsensitiveContains(excluding) { return true }
            }
            return false
        }

        MailApplication.shared.start()
        account.resume()
        await account.refresh(account: id, force: true)
        guard let chat = account.chats.first, account.recovery.notices.contains(where: { $0.id == "empty" }) else {
            fatalError("Missing fixture chat or pending delivery")
        }
        account.moveConversation(.whatsApp(account: id, chat: chat.jid), to: lane)
        account.selected = chat
        guard try await readerShows("Message still syncing", excluding: "Recovered text") else {
            fatalError("Pending message did not render")
        }

        try Data().write(to: folder.appending(path: "invalidate-checkpoint"))
        await account.refresh(account: id)
        precondition(account.readFailed)
        try Data().write(to: folder.appending(path: "delivered"))
        await account.refresh(account: id)
        precondition(!account.readFailed && account.recovery.notices.isEmpty)
        try FileManager.default.removeItem(at: folder.appending(path: "invalidate-checkpoint"))
        guard try await readerShows("Recovered text", excluding: "Message still syncing") else {
            fatalError("Recovered body did not replace the pending notice")
        }
        precondition(!FileManager.default.fileExists(atPath: folder.appending(path: "marked-read").path))
        host.rootView = inbox(.key)
        for _ in 0..<50 where account.readRevision == 0 {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(account.readRevision > 0, "The foreground reader must acknowledge its inbound message")
        await account.refresh(account: id, unreadOnly: true)
        precondition(account.unreadChats.isEmpty && account.chats.first?.unread == false)
        precondition(account.selected?.id == chat.id)
        guard try await readerShows("Recovered text", excluding: "Message still syncing") else {
            fatalError("Removing the read row closed its conversation")
        }
        host.rootView = inbox(.inactive)
        try FileManager.default.removeItem(at: folder.appending(path: "marked-read"))
        await account.refresh(account: id, unreadOnly: true)
        precondition(account.unreadChats.contains(where: { $0.id == chat.id }))
        try Data().write(to: folder.appending(path: "marked-read"))
        await account.refresh(account: id, unreadOnly: true)
        precondition(account.unreadChats.isEmpty && account.chats.first?.unread == false)
        guard try await readerShows("Design group", excluding: "No unread conversations", list: true) else {
            fatalError("The selected read row disappeared")
        }
        account.selected = nil
        guard try await readerShows("No unread conversations", excluding: "Design group", list: true) else {
            fatalError("The read row remained after deselection")
        }
        print("Selected read row retained until deselection in " + lane.rawValue)
    }
}
