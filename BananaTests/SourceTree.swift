import Foundation

enum SourceTree {
    static let root: URL = {
        let written = Bundle(for: Marker.self).object(forInfoDictionaryKey: "BananaSourceRoot") as? String
        if let written, !written.isEmpty, !written.hasPrefix("$(") {
            return URL(filePath: written, directoryHint: .isDirectory)
        }
        let compiled = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        precondition(!compiled.path(percentEncoded: false).hasPrefix("/^"),
                     "BananaTests was compiled with a mapped source path and has no BananaSourceRoot")
        return compiled
    }()

    private final class Marker {}
}
