import Foundation

enum SpaceSyncFlag {
    static let offArgument = "--no-space-sync"

    static var override: Bool?

    static var isOn: Bool { override ?? !ProcessInfo.processInfo.arguments.contains(offArgument) }
}
