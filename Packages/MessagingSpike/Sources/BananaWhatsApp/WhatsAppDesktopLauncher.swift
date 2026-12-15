#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
#if os(macOS)
import AppKit

public enum WhatsAppDesktopLauncher {
    public enum Outcome: Sendable, Equatable {
        case unavailable
        case openedChat
        case openedApp
        case failedChat
        case failedApp
    }

    public static func openNativeChat(jid: String, completion: @escaping @Sendable (Outcome) -> Void) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") else {
            completion(.unavailable)
            return
        }
        if let url = WhatsAppChat.nativeChatURL(jid: jid) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                completion(error == nil ? .openedChat : .failedChat)
            }
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
                completion(error == nil ? .openedApp : .failedApp)
            }
        }
    }
}
#endif
#endif
