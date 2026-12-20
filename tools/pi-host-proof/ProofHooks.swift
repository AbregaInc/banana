import Foundation
import JavaScriptCore

private func proofEnvelope(_ operation: () throws -> Any) -> String {
    let result: [String: Any]
    do { result = ["ok": true, "value": try operation()] }
    catch { result = ["ok": false, "error": ["code": 0, "message": String(describing: error)]] }
    return String(decoding: (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8), as: UTF8.self)
}

private func installProofHooks(host: AppleRuntimeHost, mode: String, databasePath: String) async throws {
    let lifecycleSnapshot: @convention(block) (String) -> String = { [weak host] json in
        guard let host else { return "{}" }
        return host.assumeIsolated { isolatedHost in
            proofEnvelope {
                guard var snapshot = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                    throw NSError(domain: "PiProof", code: 1)
                }
                let resources = isolatedHost.resources
                snapshot["nativeDatabases"] = resources["databases"]!
                snapshot["nativeTimers"] = resources["timers"]!
                snapshot["nativeModelRequests"] = resources["modelRequests"]!
                snapshot["recordedAt"] = Date().timeIntervalSince1970 * 1000
                try JSONSerialization.data(withJSONObject: snapshot).write(to: URL(fileURLWithPath: databasePath + ".lifecycle.json"), options: .atomic)
                return true
            }
        }
    }
    let probe: @convention(block) (Double) -> Double = { value in
        if mode == "crash-first" || mode == "foundation-crash-first" {
            do { try Data("native tool effect happened\n".utf8).write(to: URL(fileURLWithPath: databasePath + ".effect")) }
            catch { print("Cannot record effect: \(error)"); exit(1) }
            print("Exiting process during native tool, after Pi committed execution intent")
            fflush(stdout)
            exit(42)
        }
        return value * 2
    }
    try await host.installGlobal("nativeDouble", value: probe)
    try await host.installGlobal("nativeLifecycleSnapshot", value: lifecycleSnapshot)
    try await host.installGlobal("nativeMode", value: mode)
}

func startPiProof(mode: String, databasePath: String, sourceDirectory: URL, bundleURL: URL,
                  completion: @escaping AppleRuntimeHost.CompletionHandler) async throws -> AppleRuntimeHost {
    let host = AppleRuntimeHost(databasePath: databasePath, completion: completion)
    try await installProofHooks(host: host, mode: mode, databasePath: databasePath)
    try await host.start(sourceDirectory: sourceDirectory, bundleURL: bundleURL)
    return host
}
