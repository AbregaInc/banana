import CryptoKit
import Foundation

@MainActor
final class MacLocalInference {
    static let shared = MacLocalInference()
    static var supportsMlxServe: Bool { true }
    func clearConfiguration() {}
}

final class Downloads: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func record(_ url: URL) { lock.withLock { urls.append(url) } }
    var count: Int { lock.withLock { urls.count } }
}

@main
@MainActor
enum LocalModelChecks {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition { print("ok    \(message)") } else { failures += 1; print("FAIL  \(message)") }
    }

    static func manifest(_ files: [String: Data]) throws -> PinnedModelFiles.Manifest {
        let entries = files.mapValues { data in
            ["bytes": data.count, "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()] as [String: Any]
        }
        let json: [String: Any] = [
            "repo": "org/Tiny-Model", "revision": "0123456789abcdef0123456789abcdef01234567", "files": entries,
            "profile": ["modelId": "tiny", "serverModel": "locals/tiny", "name": "Tiny", "port": 41789,
                        "contextWindow": 4096, "maxTokens": 256, "thinkingLevel": "off"],
        ]
        return try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static func model(_ files: [String: Data], written: [String: Data], downloads: Downloads) throws -> (LocalModel, URL, PinnedModelFiles.Manifest) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("local-model-\(UUID().uuidString)", isDirectory: true)
        let pin = try manifest(files)
        let folder = PinnedModelFiles.folder(for: pin, base: base)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in written { try data.write(to: folder.appendingPathComponent(name)) }
        let suite = "local-model-checks-\(UUID().uuidString)"
        let model = LocalModel(tier: .compact, manifest: pin, defaults: UserDefaults(suiteName: suite)!, baseDirectory: base,
            downloadFile: { url, _ in downloads.record(url); throw URLError(.notConnectedToInternet) },
            availableCapacity: { _ in 1 << 40 })
        return (model, folder, pin)
    }

    static func settle(_ model: LocalModel) async {
        for _ in 0..<500 where model.isActive { try? await Task.sleep(for: .milliseconds(10)) }
    }

    static func main() async throws {
        let files = ["config.json": Data("{}".utf8), "weights.bin": Data(repeating: 7, count: 4096)]

        let complete = Downloads()
        let (finished, folder, pin) = try model(files, written: files, downloads: complete)
        await settle(finished)
        expect(finished.state == .ready, "a complete download that was never checked becomes ready")
        expect(PinnedModelFiles.isChecked(pin, in: folder), "and is stamped so the next launch skips the check")
        expect(complete.count == 0, "without fetching anything")

        let partial = Downloads()
        let (unfinished, _, _) = try model(files, written: ["config.json": files["config.json"]!], downloads: partial)
        await settle(unfinished)
        expect(unfinished.state == .missing, "a partial download waits for the person to resume it")
        expect(partial.count == 0, "and nothing is fetched on its own")

        let corrupt = Downloads()
        var damaged = files
        damaged["weights.bin"] = Data(repeating: 9, count: 4096)
        let (rejected, rejectedFolder, rejectedPin) = try model(files, written: damaged, downloads: corrupt)
        await settle(rejected)
        if case .failed = rejected.state { expect(true, "a complete download with a bad file fails its check") }
        else { expect(false, "a complete download with a bad file fails its check (was \(rejected.state))") }
        expect(!PinnedModelFiles.isChecked(rejectedPin, in: rejectedFolder), "and is not stamped")
        rejected.refreshStatus()
        await settle(rejected)
        expect(corrupt.count == 0, "and refreshing does not start fetching on its own")

        exit(failures == 0 ? 0 : 1)
    }
}
