import Foundation
#if os(macOS)
import Security
#endif

enum AppCloud {
    static let containerID = BuildConfig.value("BananaCloudContainer") ?? ""
    static let legacyContainerID: String? = BuildConfig.value("BananaLegacyCloudContainer")

    static func isSetUp(container: String, team: String?) -> Bool {
        !container.isEmpty && !(team ?? "").isEmpty
    }

    static func mayUseCloud(arguments: [String], entitled: Bool) -> Bool {
        entitled && !arguments.contains("--disable-icloud")
    }

    static var hasContainerEntitlement: Bool {
        #if STRESS_DEVICE_AUDIT || PI_DEVELOPMENT || BANANA_DEVELOPMENT
        return false
        #elseif os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-container-identifiers" as CFString, nil
              ) as? [String] else { return false }
        return value.contains(containerID)
        #else
        return isSetUp(container: containerID, team: BuildConfig.value("BananaTeamID"))
        #endif
    }
}

enum BuildConfig {
    static func value(_ key: String, in info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        let text = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    static func googleClientID(in info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        value("GIDClientID", in: info).flatMap { $0.hasPrefix(".") ? nil : $0 }
    }
}

enum AppSupport {
    static var isPiHeadlessVerification: Bool {
        #if os(macOS)
        isPiVerification && ProcessInfo.processInfo.arguments.contains("--assistant-headless")
        #else
        false
        #endif
    }
    static var isPiVerification: Bool {
        #if DEBUG && PI_DEVELOPMENT
        ProcessInfo.processInfo.arguments.contains("--assistant-verify")
        #else
        false
        #endif
    }
    static var isDesignCapture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--design-capture")
        #else
        false
        #endif
    }
    static var isPiUITest: Bool {
        #if DEBUG && PI_DEVELOPMENT
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--assistant-test") || args.contains("--assistant-test-navigation")
        #else
        false
        #endif
    }

    static let isPiSampleWorkspace: Bool = {
        #if DEBUG && PI_DEVELOPMENT
        return !isPiVerification && !isPiUITest
            && ProcessInfo.processInfo.arguments.contains("--pi-sample-check")
        #else
        return false
        #endif
    }()

    static let directory: URL = {
        HealthFileProtection.protectApplicationPreferences()
        #if STRESS_DEVICE_AUDIT
        PhysicalStressReview.requireValidLaunch()
        #endif
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        if ProcessInfo.processInfo.arguments.contains("--stress-days") {
            return ScaleStressFixtureDirectory.make(in: FileManager.default.temporaryDirectory)
        }
        #endif
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if PI_DEVELOPMENT
        let dir = base.appending(path: isPiVerification ? "Banana Pi Verification" : isPiUITest ? "Banana Pi UI Tests" : isPiSampleWorkspace ? "Banana Pi Sample Verification" : "Banana Pi", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
        #elseif BANANA_DEVELOPMENT
        let dir = base.appending(path: "Banana Dev", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        HealthFileProtection.protectLegacyFiles(in: dir)
        return dir
        #elseif BANANA_BETA
        let dir = base.appending(path: "Banana Beta", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        HealthFileProtection.protectLegacyFiles(in: dir)
        return dir
        #else
        HealthFileProtection.protectLegacyFiles(in: base)
        return base
        #endif
    }()
}

enum ScaleStressFixtureDirectory {
    static let prefix = "ScaleStress-"

    static func make(in temporary: URL, fileManager: FileManager = .default) -> URL {
        removeStale(in: temporary, fileManager: fileManager)
        let isolated = temporary.appending(path: prefix + UUID().uuidString, directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: isolated, withIntermediateDirectories: true)
        return isolated
    }

    @discardableResult
    static func removeStale(in temporary: URL, fileManager: FileManager = .default) -> [URL] {
        let entries = (try? fileManager.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return entries.filter { $0.lastPathComponent.hasPrefix(prefix) }
            .filter { (try? fileManager.removeItem(at: $0)) != nil }
    }
}

enum AppVariant: Equatable {
    case production
    case beta

    static let current: AppVariant = {
        #if BANANA_BETA
        .beta
        #else
        .production
        #endif
    }()

    var peerServiceType: String {
        #if BANANA_DEVELOPMENT
        return "banana-dev"
        #endif
        #if PI_DEVELOPMENT
        if self == .beta { return "banana-pi" }
        #endif
        return self == .beta ? "banana-beta" : "banana-audio"
    }

    var googleKeychainService: String {
        #if BANANA_DEVELOPMENT
        return "banana.dev.google-accounts"
        #endif
        #if PI_DEVELOPMENT
        if self == .beta { return "com.boris.banana.pi-development.google-accounts" }
        #endif
        return self == .beta ? "com.boris.banana.beta.google-accounts" : "com.boris.banana.google-accounts"
    }

    static var mayMigrateGoogleSDKSession: Bool {
        #if PI_DEVELOPMENT || BANANA_DEVELOPMENT
        false
        #else
        true
        #endif
    }

    static func legacyMacBundleID(_ bundleID: String?) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if bundleID.hasSuffix(".beta") { return bundleID.dropLast(".beta".count) + ".mac.beta" }
        return bundleID + ".mac"
    }

    var mailKeychainService: String {
        #if BANANA_DEVELOPMENT
        return "banana.dev.google-mail"
        #elseif PI_DEVELOPMENT
        return "banana.pi.google-mail"
        #else
        return self == .beta ? "com.boris.banana.beta.google-mail" : "com.boris.banana.google-mail"
        #endif
    }

    #if BANANA_DEVELOPMENT
    static let betaRemindersList = "Banana Dev"
    #elseif PI_DEVELOPMENT
    static let betaRemindersList = "Banana Pi"
    #else
    static let betaRemindersList = "Banana Beta"
    #endif

    var fencedRemindersList: String? {
        #if BANANA_DEVELOPMENT || PI_DEVELOPMENT
        self == .beta ? Self.betaRemindersList : nil
        #else
        nil
        #endif
    }

    func mayChangeReminder(inListTitled list: String?) -> Bool {
        guard let fenced = fencedRemindersList else { return true }
        return list == fenced
    }

    func permitsHealthWrite(granted: Bool) -> Bool {
        self == .production || granted
    }

    var mayWriteHealth: Bool {
        #if BANANA_BETA && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        permitsHealthWrite(granted: FeatureAccessStore.fitnessAllowed)
        #else
        permitsHealthWrite(granted: false)
        #endif
    }
}
