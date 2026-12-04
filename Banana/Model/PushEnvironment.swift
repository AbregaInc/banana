import Foundation
#if os(macOS)
import Security
#endif

enum PushEnvironment {
    private static let signedEntitlement: String? = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.aps-environment" as CFString, nil) as? String
        #else
        return nil
        #endif
    }()

    static func current(isDevelopmentInstall: Bool) -> String {
        resolve(signedEntitlement: signedEntitlement, isDevelopmentInstall: isDevelopmentInstall)
    }

    static func resolve(signedEntitlement: String?, isDevelopmentInstall: Bool) -> String {
        if let signedEntitlement, ["development", "production"].contains(signedEntitlement) {
            return signedEntitlement
        }
        return isDevelopmentInstall ? "development" : "production"
    }
}
