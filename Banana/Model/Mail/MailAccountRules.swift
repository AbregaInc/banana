#if !BANANA_PUBLIC
import Foundation

enum MailAccountRules {

    static func state(activatedOnThisDevice: Bool,
                      grant: MailGrant,
                      tokenScopes: Set<String>?,
                      serverRefusedScope: Bool) -> MailAccountState {
        guard grant == .granted, !serverRefusedScope else { return .notConnected }
        if let tokenScopes, !tokenScopes.contains(MailScopes.gmailModify) { return .notConnected }
        return activatedOnThisDevice ? .connected : .waitingForFirstOpen
    }
}

#endif
