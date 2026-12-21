import CryptoKit
import Foundation
import PerfControlCore
import PerformanceContracts

private let defaultBundleIdentifier = "com.boris.banana"

private enum PerfCLIError: LocalizedError {
    case usage(String)
    case commandFailed(command: String, status: Int32, log: URL?)
    case missingFile(URL)
    case runDirectoryExists(URL)
    case resultTimedOut
    case collectedBundleMissing(String)
    case preparationMismatch
    case traceMetadataMissing(URL)

    var errorDescription: String? {
        switch self {
        case .usage(let detail): return detail
        case .commandFailed(let command, let status, let log):
            return "\(command) failed with status \(status)"
                + (log.map { "; log: \($0.path(percentEncoded: false))" } ?? "")
        case .missingFile(let url): return "Required file is missing: \(url.path(percentEncoded: false))"
        case .runDirectoryExists(let url): return "Run directory already exists: \(url.path(percentEncoded: false))"
        case .resultTimedOut: return "Timed out waiting for the app's result.json."
        case .collectedBundleMissing(let runID):
            return "The copied app container did not contain run \(runID)."
        case .preparationMismatch:
            return "The requested device does not match the prepared run."
        case .traceMetadataMissing(let url):
            return "Trace metadata is missing or invalid: \(url.path(percentEncoded: false))"
        }
    }
}

private struct HostPreparation: Codable {
    var schemaVersion = 1
    var createdAt: Date
    var deviceID: String
    var bundleIdentifier: String?
    var fixtureFilename: String
    var fixtureBytes: UInt64
    var request: PerformanceScenarioRequest
}

private struct CommandResult: Codable {
    var runDirectory: String
    var summary: PerformanceRunSummary
}

private func usage() -> Never {
    let text = """
    usage:
      perfctl validate <run-directory>
      perfctl devices [--output <raw-json-path>]
      perfctl run-simulator --device <UDID> [--scenario playback.local|planner.refresh|planner.dense|artwork.decode|control.idle]
          [--audio <path>] [--duration <seconds>]
          [--sample-interval <seconds>] [--settle <seconds>] [--output <directory>]
      perfctl prepare-device --device <ID> (--dedicated-device | --personal-device)
          [--scenario playback.local|planner.refresh|planner.dense|artwork.decode|control.idle] [--audio <path>]
          [--duration <seconds>] [--sample-interval <seconds>] [--settle <seconds>]
          [--variant <name>] [--bundle-id <installed-app-identity>]
          [--entitlements <path>] [--strip-extensions --signing-identity <SHA-1>]
          [--derived-data <persistent-directory>]
          [--output <directory>]
      perfctl launch-device --run-dir <prepared-run-directory>
      perfctl collect-device --run-dir <prepared-run-directory>
      perfctl import-trace --run-dir <prepared-run-directory> --trace <power-trace.aar>
      perfctl analyze-trace --run-dir <prepared-run-directory>
    """
    fputs("\(text)\n", stderr)
    exit(64)
}

private func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name),
          arguments.indices.contains(index + 1),
          !arguments[index + 1].hasPrefix("--")
    else { return nil }
    return arguments[index + 1]
}

private func requiredOption(_ name: String, in arguments: [String]) throws -> String {
    guard let value = option(name, in: arguments) else {
        throw PerfCLIError.usage("Missing required option \(name).")
    }
    return value
}

private func numberOption(
    _ name: String,
    default defaultValue: Double,
    allowZero: Bool = false,
    in arguments: [String]
) throws -> Double {
    guard let raw = option(name, in: arguments) else { return defaultValue }
    guard let value = Double(raw),
          value.isFinite,
          allowZero ? value >= 0 : value > 0 else {
        throw PerfCLIError.usage(
            "\(name) must be a finite \(allowZero ? "non-negative" : "positive") number.")
    }
    return value
}

private func scenarioOption(in arguments: [String]) throws -> String {
    let scenario = option("--scenario", in: arguments) ?? "playback.local"
    guard PerformanceScenarioRequest.supportedScenarioIDs.contains(scenario) else {
        throw PerfCLIError.usage(
            "--scenario must be one of: \(PerformanceScenarioRequest.supportedScenarioIDs.joined(separator: ", ")).")
    }
    return scenario
}

@discardableResult
private func run(
    _ executable: String,
    _ arguments: [String],
    log: URL? = nil,
    allowFailure: Bool = false
) throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments

    let pipe: Pipe?
    var logHandle: FileHandle?
    if let log {
        try FileManager.default.createDirectory(
            at: log.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        process.standardOutput = handle
        process.standardError = handle
        logHandle = handle
        pipe = nil
    } else {
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        pipe = output
    }

    try process.run()
    process.waitUntilExit()
    try? logHandle?.close()
    let data = (try pipe?.fileHandleForReading.readToEnd()) ?? Data()
    let output = String(decoding: data, as: UTF8.self)
    guard allowFailure || process.terminationStatus == 0 else {
        throw PerfCLIError.commandFailed(
            command: ([executable] + arguments).joined(separator: " "),
            status: process.terminationStatus,
            log: log)
    }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func repositoryRoot() throws -> URL {
    let current = URL(
        filePath: FileManager.default.currentDirectoryPath,
        directoryHint: .isDirectory)
    guard FileManager.default.fileExists(
        atPath: current.appending(path: "Banana.xcodeproj").path(percentEncoded: false))
    else {
        throw PerfCLIError.usage(
            "Run perfctl from the repository root containing Banana.xcodeproj.")
    }
    return current
}

private func absoluteURL(_ path: String, relativeTo root: URL) -> URL {
    if path.hasPrefix("/") {
        return URL(filePath: path).standardizedFileURL
    }
    return root.appending(path: path).standardizedFileURL
}

private func gitCommit(root: URL) throws -> String {
    let commit = try run(
        "/usr/bin/git",
        ["-C", root.path(percentEncoded: false), "rev-parse", "HEAD"])
    let dirty = try run(
        "/usr/bin/git",
        ["-C", root.path(percentEncoded: false), "status", "--porcelain", "--untracked-files=no"])
    return dirty.isEmpty ? commit : "\(commit)-dirty"
}

private func digestAndSize(_ url: URL) throws -> (digest: String, bytes: UInt64) {
    guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
        throw PerfCLIError.missingFile(url)
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var digest = SHA256()
    var bytes: UInt64 = 0
    while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
        digest.update(data: data)
        bytes += UInt64(data.count)
    }
    return (
        "sha256:" + digest.finalize().map { String(format: "%02x", $0) }.joined(),
        bytes)
}

private func makePreparation(
    deviceID: String,
    bundleIdentifier: String?,
    scenarioID: String,
    audio: URL?,
    duration: Double,
    sampleInterval: Double,
    settle: Double,
    variant: String,
    root: URL
) throws -> HostPreparation {
    let fixture: (digest: String, bytes: UInt64)
    if let audio {
        fixture = try digestAndSize(audio)
    } else {
        fixture = (
            PerformanceScenarioRequest.builtinFixtureDigest(for: scenarioID)
                ?? "unverified",
            0
        )
    }
    return HostPreparation(
        createdAt: Date(),
        deviceID: deviceID,
        bundleIdentifier: bundleIdentifier,
        fixtureFilename: audio?.lastPathComponent ?? "",
        fixtureBytes: fixture.bytes,
        request: PerformanceScenarioRequest(
            scenarioID: scenarioID,
            runID: UUID().uuidString,
            durationSeconds: duration,
            sampleIntervalSeconds: sampleInterval,
            settleSeconds: settle,
            variant: variant,
            gitCommit: try gitCommit(root: root),
            fixtureDigest: fixture.digest))
}

private func runRoot(
    output: URL,
    runID: String
) throws -> URL {
    let directory = output.appending(path: runID, directoryHint: .isDirectory)
    guard !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else {
        throw PerfCLIError.runDirectoryExists(directory)
    }
    try FileManager.default.createDirectory(
        at: directory.appending(path: "host", directoryHint: .isDirectory),
        withIntermediateDirectories: true)
    return directory
}

private func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return encoder
}

private func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}

private func writePreparation(_ preparation: HostPreparation, to directory: URL) throws {
    let data = try encoder().encode(preparation)
    try data.write(
        to: directory
            .appending(path: "host", directoryHint: .isDirectory)
            .appending(path: "preparation.json"),
        options: .atomic)
}

private func readPreparation(from directory: URL) throws -> HostPreparation {
    let url = directory
        .appending(path: "host", directoryHint: .isDirectory)
        .appending(path: "preparation.json")
    guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
        throw PerfCLIError.missingFile(url)
    }
    return try decoder().decode(HostPreparation.self, from: Data(contentsOf: url))
}

private func build(
    root: URL,
    derivedData: URL,
    destination: String,
    signed: Bool,
    bundleIdentifier: String?,
    entitlements: String?,
    stripEmbeddedExtensions: Bool,
    signingIdentity: String?,
    log: URL
) throws -> URL {
    var arguments = [
        "xcodebuild", "-quiet",
        "-project", root.appending(path: "Banana.xcodeproj").path(percentEncoded: false),
        "-scheme", "Banana",
        "-configuration", "Release",
        "-destination", destination,
        "-derivedDataPath", derivedData.path(percentEncoded: false),
        "OTHER_SWIFT_FLAGS=$(inherited) -DPERFORMANCE_TESTING",
    ]
    if !signed {
        arguments.append("CODE_SIGNING_ALLOWED=NO")
    }
    if let bundleIdentifier {
        arguments.append("PRODUCT_BUNDLE_IDENTIFIER=\(bundleIdentifier)")
    }
    if let entitlements {
        arguments.append("CODE_SIGN_ENTITLEMENTS=\(entitlements)")
    }
    arguments.append("build")
    try run("/usr/bin/xcrun", arguments, log: log)
    let platform = signed ? "Release-iphoneos" : "Release-iphonesimulator"
    let app = derivedData
        .appending(path: "Build/Products")
        .appending(path: platform)
        .appending(path: "Banana.app")
    guard FileManager.default.fileExists(atPath: app.path(percentEncoded: false)) else {
        throw PerfCLIError.missingFile(app)
    }
    if stripEmbeddedExtensions {
        guard let entitlements, let signingIdentity else {
            throw PerfCLIError.usage(
                "--strip-extensions requires --entitlements and --signing-identity.")
        }
        for embeddedDirectory in ["PlugIns", "Watch"] {
            let url = app.appending(path: embeddedDirectory, directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: url)
            }
        }
        try run(
            "/usr/bin/codesign",
            [
                "--force",
                "--sign", signingIdentity,
                "--entitlements", root.appending(path: entitlements).path(percentEncoded: false),
                "--generate-entitlement-der",
                "--timestamp=none",
                app.path(percentEncoded: false),
            ],
            log: log)
    }
    return app
}

private func copyRunBundle(
    from source: URL,
    to runRoot: URL,
    runID: String
) throws -> URL {
    var bundle: URL?
    if FileManager.default.fileExists(
        atPath: source.appending(path: "manifest.json").path(percentEncoded: false)) {
        bundle = source
    } else if let enumerator = FileManager.default.enumerator(
        at: source,
        includingPropertiesForKeys: [.isRegularFileKey]) {
        for case let file as URL in enumerator where file.lastPathComponent == "manifest.json" {
            if let manifest = try? decoder().decode(
                PerformanceRunManifest.self,
                from: Data(contentsOf: file)),
               manifest.runID == runID {
                bundle = file.deletingLastPathComponent()
                break
            }
        }
    }
    guard let bundle else {
        throw PerfCLIError.collectedBundleMissing(runID)
    }
    let destination = runRoot.appending(path: "run", directoryHint: .isDirectory)
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.copyItem(at: bundle, to: destination)
    return destination
}

private func printSummary(runDirectory: URL) throws {
    let summary = try PerformanceBundleValidator.validate(directory: runDirectory)
    let result = CommandResult(runDirectory: runDirectory.path(percentEncoded: false), summary: summary)
    try FileHandle.standardOutput.write(contentsOf: encoder().encode(result))
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
}

private func runSimulator(arguments: [String]) throws {
    let root = try repositoryRoot()
    let device = try requiredOption("--device", in: arguments)
    let scenario = try scenarioOption(in: arguments)
    let audio: URL?
    if scenario == "playback.local" {
        audio = absoluteURL(try requiredOption("--audio", in: arguments), relativeTo: root)
    } else {
        audio = option("--audio", in: arguments).map { absoluteURL($0, relativeTo: root) }
    }
    let duration = try numberOption("--duration", default: 10, in: arguments)
    let sampleInterval = try numberOption(
        "--sample-interval", default: 2, in: arguments)
    let settle = try numberOption(
        "--settle", default: 0, allowZero: true, in: arguments)
    let output = absoluteURL(
        option("--output", in: arguments) ?? "PerformanceRuns",
        relativeTo: root)
    let preparation = try makePreparation(
        deviceID: device,
        bundleIdentifier: nil,
        scenarioID: scenario,
        audio: audio,
        duration: duration,
        sampleInterval: sampleInterval,
        settle: settle,
        variant: option("--variant", in: arguments) ?? "baseline",
        root: root)
    let directory = try runRoot(output: output, runID: preparation.request.runID)
    try writePreparation(preparation, to: directory)
    let host = directory.appending(path: "host", directoryHint: .isDirectory)
    let persistentDerived = option("--derived-data", in: arguments)
        .map { absoluteURL($0, relativeTo: root) }
    let derived = persistentDerived
        ?? FileManager.default.temporaryDirectory
            .appending(path: "BananaPerformance-\(preparation.request.runID)")
    defer {
        if persistentDerived == nil {
            try? FileManager.default.removeItem(at: derived)
        }
    }
    let app = try build(
        root: root,
        derivedData: derived,
        destination: "platform=iOS Simulator,id=\(device)",
        signed: false,
        bundleIdentifier: nil,
        entitlements: nil,
        stripEmbeddedExtensions: false,
        signingIdentity: nil,
        log: host.appending(path: "build.log"))

    _ = try run(
        "/usr/bin/xcrun",
        ["simctl", "uninstall", device, defaultBundleIdentifier],
        allowFailure: true)
    try run("/usr/bin/xcrun", ["simctl", "install", device, app.path(percentEncoded: false)])
    let container = URL(filePath: try run(
        "/usr/bin/xcrun",
        ["simctl", "get_app_container", device, defaultBundleIdentifier, "data"]),
        directoryHint: .isDirectory)
    if let audio {
        let fixtureDirectory = container
            .appending(path: "Documents/PerformanceFixtures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: fixtureDirectory,
            withIntermediateDirectories: true)
        let seededAudio = fixtureDirectory.appending(
            path: "audio." + (audio.pathExtension.isEmpty ? "m4a" : audio.pathExtension))
        try FileManager.default.copyItem(at: audio, to: seededAudio)
    }

    let stdout = host.appending(path: "app.stdout.log")
    let stderr = host.appending(path: "app.stderr.log")
    try run(
        "/usr/bin/xcrun",
        [
            "simctl", "launch", "--terminate-running-process",
            "--stdout=\(stdout.path(percentEncoded: false))", "--stderr=\(stderr.path(percentEncoded: false))",
            device, defaultBundleIdentifier,
        ] + PerformanceLaunchArguments.make(for: preparation.request))

    let source = container
        .appending(path: "Documents/PerformanceRuns", directoryHint: .isDirectory)
        .appending(path: preparation.request.runID, directoryHint: .isDirectory)
    let timeout = Date().addingTimeInterval(
        preparation.request.durationSeconds
            + preparation.request.settleSeconds
            + 90)
    while !FileManager.default.fileExists(
        atPath: source.appending(path: "result.json").path(percentEncoded: false)) {
        guard Date() < timeout else { throw PerfCLIError.resultTimedOut }
        Thread.sleep(forTimeInterval: 0.25)
    }
    let normalized = try copyRunBundle(
        from: source,
        to: directory,
        runID: preparation.request.runID)
    try printSummary(runDirectory: normalized)
}

private func prepareDevice(arguments: [String]) throws {
    let root = try repositoryRoot()
    let device = try requiredOption("--device", in: arguments)
    let scenario = try scenarioOption(in: arguments)
    let audio: URL?
    if scenario == "playback.local" {
        audio = absoluteURL(try requiredOption("--audio", in: arguments), relativeTo: root)
    } else {
        audio = option("--audio", in: arguments).map { absoluteURL($0, relativeTo: root) }
    }
    do {
        _ = try PerformanceDevicePreparationPolicy.validate(
            scenarioID: scenario,
            hasAudioFixture: audio != nil,
            dedicatedDevice: arguments.contains("--dedicated-device"),
            personalDevice: arguments.contains("--personal-device"))
    } catch let error as PerformanceDevicePreparationPolicyError {
        let message: String
        switch error {
        case .missingDeviceUseAcknowledgement:
            message = "prepare-device requires exactly one of --dedicated-device or --personal-device."
        case .conflictingDeviceUseAcknowledgements:
            message = "Use only one of --dedicated-device or --personal-device."
        case .audibleScenarioRequiresDedicatedDevice:
            message = "playback.local is audible and is refused on --personal-device; use planner.refresh or control.idle."
        case .personalDeviceCannotSeedAudio:
            message = "--personal-device refuses audio fixtures; remove --audio for a silent run."
        }
        throw PerfCLIError.usage(message)
    }
    let duration = try numberOption("--duration", default: 28_800, in: arguments)
    let sampleInterval = try numberOption(
        "--sample-interval", default: 60, in: arguments)
    let settle = try numberOption(
        "--settle", default: 60, allowZero: true, in: arguments)
    let bundleIdentifier = option("--bundle-id", in: arguments) ?? defaultBundleIdentifier
    let entitlements = option("--entitlements", in: arguments)
    let stripEmbeddedExtensions = arguments.contains("--strip-extensions")
    let signingIdentity = option("--signing-identity", in: arguments)
    let variant = option("--variant", in: arguments) ?? "baseline"
    let output = absoluteURL(
        option("--output", in: arguments) ?? "PerformanceRuns",
        relativeTo: root)
    let preparation = try makePreparation(
        deviceID: device,
        bundleIdentifier: bundleIdentifier,
        scenarioID: scenario,
        audio: audio,
        duration: duration,
        sampleInterval: sampleInterval,
        settle: settle,
        variant: variant,
        root: root)
    let directory = try runRoot(output: output, runID: preparation.request.runID)
    try writePreparation(preparation, to: directory)
    let host = directory.appending(path: "host", directoryHint: .isDirectory)
    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "info", "details",
            "--device", device,
            "--json-output", host.appending(path: "device-before.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "device-before.log").path(percentEncoded: false),
        ])
    let persistentDerived = option("--derived-data", in: arguments)
        .map { absoluteURL($0, relativeTo: root) }
    let derived = persistentDerived
        ?? FileManager.default.temporaryDirectory
            .appending(path: "BananaPerformance-\(preparation.request.runID)")
    defer {
        if persistentDerived == nil {
            try? FileManager.default.removeItem(at: derived)
        }
    }
    let app = try build(
        root: root,
        derivedData: derived,
        destination: "generic/platform=iOS",
        signed: true,
        bundleIdentifier: bundleIdentifier,
        entitlements: entitlements,
        stripEmbeddedExtensions: stripEmbeddedExtensions,
        signingIdentity: signingIdentity,
        log: host.appending(path: "build.log"))

    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "install", "app",
            "--device", device, app.path(percentEncoded: false),
            "--json-output", host.appending(path: "install.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "install.log").path(percentEncoded: false),
        ])
    if let audio {
        try run(
            "/usr/bin/xcrun",
            [
                "devicectl", "device", "copy", "to",
                "--device", device,
                "--source", audio.path(percentEncoded: false),
                "--destination", "Documents/PerformanceFixtures/\(audio.lastPathComponent)",
                "--domain-type", "appDataContainer",
                "--domain-identifier", bundleIdentifier,
                "--json-output", host.appending(path: "seed.json").path(percentEncoded: false),
                "--log-output", host.appending(path: "seed.log").path(percentEncoded: false),
            ])
    }
    let response: [String: Any] = [
        "runDirectory": directory.path(percentEncoded: false),
        "runID": preparation.request.runID,
        "next": ".build/debug/perfctl launch-device --run-dir \(directory.path(percentEncoded: false))",
    ]
    let data = try JSONSerialization.data(
        withJSONObject: response,
        options: [.prettyPrinted, .sortedKeys])
    try FileHandle.standardOutput.write(contentsOf: data)
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
}

private func launchDevice(arguments: [String]) throws {
    let root = try repositoryRoot()
    let directory = absoluteURL(
        try requiredOption("--run-dir", in: arguments),
        relativeTo: root)
    let preparation = try readPreparation(from: directory)
    let bundleIdentifier = preparation.bundleIdentifier ?? defaultBundleIdentifier
    let host = directory.appending(path: "host", directoryHint: .isDirectory)
    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "info", "details",
            "--device", preparation.deviceID,
            "--json-output", host.appending(path: "device-at-launch.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "device-at-launch.log").path(percentEncoded: false),
        ])
    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "process", "launch",
            "--device", preparation.deviceID,
            "--terminate-existing",
            "--json-output", host.appending(path: "launch.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "launch.log").path(percentEncoded: false),
            bundleIdentifier,
        ] + PerformanceLaunchArguments.make(for: preparation.request))
    let action: String
    if preparation.request.isTetheredMeasurement {
        action = "Leave the phone connected and untouched. This tethered scenario never starts audio."
    } else if preparation.request.scenarioID == "planner.refresh" {
        action = "Disconnect USB, but keep the phone unlocked. Wait for Banana to say Planner refresh complete, then lock it. This scenario never starts audio."
    } else if preparation.request.scenarioID == "playback.local" {
        action = "Disconnect USB now. Keep Airplane Mode on, lock the phone, and leave the on-device Power Profiler recording."
    } else {
        action = "Disconnect USB now, lock the phone, and leave the on-device Power Profiler recording. This scenario never starts audio."
    }
    let response: [String: Any] = [
        "runDirectory": directory.path(percentEncoded: false),
        "runID": preparation.request.runID,
        "settleSeconds": preparation.request.settleSeconds,
        "action": action,
    ]
    let data = try JSONSerialization.data(
        withJSONObject: response,
        options: [.prettyPrinted, .sortedKeys])
    try FileHandle.standardOutput.write(contentsOf: data)
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
}

private func collectDevice(arguments: [String]) throws {
    let root = try repositoryRoot()
    let directory = absoluteURL(
        try requiredOption("--run-dir", in: arguments),
        relativeTo: root)
    let preparation = try readPreparation(from: directory)
    let bundleIdentifier = preparation.bundleIdentifier ?? defaultBundleIdentifier
    let host = directory.appending(path: "host", directoryHint: .isDirectory)
    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "info", "details",
            "--device", preparation.deviceID,
            "--json-output", host.appending(path: "device-at-collection.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "device-at-collection.log").path(percentEncoded: false),
        ])
    let incoming = directory.appending(path: "incoming", directoryHint: .isDirectory)
    try? FileManager.default.removeItem(at: incoming)
    try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
    try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "copy", "from",
            "--device", preparation.deviceID,
            "--source", "Documents/PerformanceRuns/\(preparation.request.runID)",
            "--destination", incoming.path(percentEncoded: false),
            "--domain-type", "appDataContainer",
            "--domain-identifier", bundleIdentifier,
            "--json-output", host.appending(path: "collect.json").path(percentEncoded: false),
            "--log-output", host.appending(path: "collect.log").path(percentEncoded: false),
        ])
    let normalized = try copyRunBundle(
        from: incoming,
        to: directory,
        runID: preparation.request.runID)
    try? FileManager.default.removeItem(at: incoming)
    try printSummary(runDirectory: normalized)
}

private func importTrace(arguments: [String]) throws {
    let root = try repositoryRoot()
    let directory = absoluteURL(
        try requiredOption("--run-dir", in: arguments),
        relativeTo: root)
    _ = try readPreparation(from: directory)
    let source = absoluteURL(
        try requiredOption("--trace", in: arguments),
        relativeTo: root)
    let trace = try digestAndSize(source)
    let traces = directory.appending(path: "traces", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: traces, withIntermediateDirectories: true)
    let destination = traces.appending(path: source.lastPathComponent)
    guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
        throw PerfCLIError.runDirectoryExists(destination)
    }
    try FileManager.default.copyItem(at: source, to: destination)
    let metadata: [String: Any] = [
        "filename": destination.lastPathComponent,
        "bytes": trace.bytes,
        "digest": trace.digest,
    ]
    let data = try JSONSerialization.data(
        withJSONObject: metadata,
        options: [.prettyPrinted, .sortedKeys])
    try data.write(to: traces.appending(path: "trace.json"), options: .atomic)
    try FileHandle.standardOutput.write(contentsOf: data)
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
}

private func firstFile(withExtension pathExtension: String, under directory: URL) -> URL? {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { return nil }
    for case let file as URL in enumerator
        where file.pathExtension.lowercased() == pathExtension.lowercased() {
        return file
    }
    return nil
}

private func analyzeTrace(arguments: [String]) throws {
    let root = try repositoryRoot()
    let directory = absoluteURL(
        try requiredOption("--run-dir", in: arguments),
        relativeTo: root)
    _ = try readPreparation(from: directory)
    let traces = directory.appending(path: "traces", directoryHint: .isDirectory)
    let metadataURL = traces.appending(path: "trace.json")
    guard let metadata = try? JSONSerialization.jsonObject(
              with: Data(contentsOf: metadataURL)) as? [String: Any],
          let filename = metadata["filename"] as? String else {
        throw PerfCLIError.traceMetadataMissing(metadataURL)
    }
    let archive = traces.appending(path: filename)
    guard FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)) else {
        throw PerfCLIError.missingFile(archive)
    }

    let analysisDirectory = traces.appending(path: "PowerProfilerAnalysis", directoryHint: .isDirectory)
    try? FileManager.default.removeItem(at: analysisDirectory)
    try FileManager.default.createDirectory(at: analysisDirectory, withIntermediateDirectories: true)
    try run("/usr/bin/aa", ["extract", "-i", archive.path(percentEncoded: false), "-d", analysisDirectory.path(percentEncoded: false)])
    guard let atrc = firstFile(withExtension: "atrc", under: analysisDirectory) else {
        throw PerfCLIError.missingFile(analysisDirectory.appending(path: "*.atrc"))
    }

    let normalizedTrace = analysisDirectory.appending(path: "PowerProfiler.trace")
    _ = try run(
        "/usr/bin/xcrun",
        [
            "xctrace", "import",
            "--input", atrc.path(percentEncoded: false),
            "--template", "Power Profiler",
            "--output", normalizedTrace.path(percentEncoded: false),
        ],
        log: analysisDirectory.appending(path: "import.log"))

    let schemas = [
        "ProcessLifecycleChange",
        "ProcessSubsystemPowerImpact",
        "SystemPowerLevel",
        "DeviceChargingState",
        "device-thermal-state-intervals",
        "network-connection-stat",
    ]
    for schema in schemas {
        _ = try run(
            "/usr/bin/xcrun",
            [
                "xctrace", "export",
                "--input", normalizedTrace.path(percentEncoded: false),
                "--xpath", "/trace-toc/run[@number=\"1\"]/data/table[@schema=\"\(schema)\"]",
                "--output", analysisDirectory.appending(path: "\(schema).xml").path(percentEncoded: false),
            ],
            log: analysisDirectory.appending(path: "export-\(schema).log"))
    }

    let output = analysisDirectory.appending(path: "analysis.json")
    _ = try run(
        "/usr/bin/python3",
        [
            root.appending(path: "tools/analyze_power_trace.py").path(percentEncoded: false),
            "--tables", analysisDirectory.path(percentEncoded: false),
            "--run", directory.appending(path: "run", directoryHint: .isDirectory).path(percentEncoded: false),
            "--output", output.path(percentEncoded: false),
        ],
        log: analysisDirectory.appending(path: "analyze.log"))
    try FileHandle.standardOutput.write(contentsOf: Data(contentsOf: output))
}

private func listDevices(arguments: [String]) throws {
    let output: URL
    if let path = option("--output", in: arguments) {
        output = URL(filePath: path)
    } else {
        output = FileManager.default.temporaryDirectory
            .appending(path: "perfctl-devices-\(UUID().uuidString).json")
    }
    defer {
        if option("--output", in: arguments) == nil {
            try? FileManager.default.removeItem(at: output)
        }
    }
    try run(
        "/usr/bin/xcrun",
        ["devicectl", "list", "devices", "--json-output", output.path(percentEncoded: false)])
    try FileHandle.standardOutput.write(contentsOf: Data(contentsOf: output))
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { usage() }

do {
    switch command {
    case "validate":
        guard arguments.count == 2 else { usage() }
        try printSummary(
            runDirectory: URL(
                filePath: arguments[1],
                directoryHint: .isDirectory))
    case "devices":
        try listDevices(arguments: Array(arguments.dropFirst()))
    case "run-simulator":
        try runSimulator(arguments: Array(arguments.dropFirst()))
    case "prepare-device":
        try prepareDevice(arguments: Array(arguments.dropFirst()))
    case "launch-device":
        try launchDevice(arguments: Array(arguments.dropFirst()))
    case "collect-device":
        try collectDevice(arguments: Array(arguments.dropFirst()))
    case "import-trace":
        try importTrace(arguments: Array(arguments.dropFirst()))
    case "analyze-trace":
        try analyzeTrace(arguments: Array(arguments.dropFirst()))
    default:
        usage()
    }
} catch {
    fputs("perfctl: \(error.localizedDescription)\n", stderr)
    exit(1)
}
