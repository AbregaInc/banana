import Foundation

@main
struct MacProof {
    private actor Outcome {
        private var continuation: CheckedContinuation<(String, Bool), Never>?
        private var stored: (String, Bool)?

        func resolve(_ result: String, passed: Bool) {
            if let continuation {
                self.continuation = nil
                continuation.resume(returning: (result, passed))
            } else if stored == nil {
                stored = (result, passed)
            }
        }

        func wait() async -> (String, Bool) {
            if let stored { return stored }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let mode = CommandLine.arguments[2]
        let databasePath = CommandLine.arguments[3]
        let outcome = Outcome()
        let host = try await startPiProof(mode: mode, databasePath: databasePath, sourceDirectory: directory,
                                          bundleURL: directory.appendingPathComponent("pi.js")) { result, success in
            Task { await outcome.resolve(result, passed: success) }
        }
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(90))
            await outcome.resolve("Host proof timed out", passed: false)
        }
        let (result, passed) = await outcome.wait()
        timeoutTask.cancel()
        print(result)
        await host.stop()
        exit(passed ? 0 : 1)
    }
}
