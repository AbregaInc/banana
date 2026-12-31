import Foundation

struct AssistantSandboxRequest: Equatable, Sendable {
    enum Language: String, Codable, Sendable {
        case python
        case sh

        var scriptFilename: String {
            switch self {
            case .python: "_banana_run.py"
            case .sh: "_banana_run.sh"
            }
        }
    }

    struct MailAttachmentSpec: Equatable, Sendable {
        let selectionKey: String?
        let query: String?
        let sender: String?
        let filename: String?

        var dictionary: [String: Any] {
            var dict: [String: Any] = [:]
            if let selectionKey { dict["selectionKey"] = selectionKey }
            if let query { dict["query"] = query }
            if let sender { dict["sender"] = sender }
            if let filename { dict["filename"] = filename }
            return dict
        }
    }

    struct InlineFile: Equatable, Sendable {
        let name: String
        let content: String
    }

    let language: Language
    let code: String
    let mailAttachments: [MailAttachmentSpec]
    let inlineFiles: [InlineFile]
    let timeoutSeconds: Int

    static let maxCodeLength = 65_536
    static let maxInlineFiles = 8
    static let maxInlineFileBytes = 262_144
    static let maxMailAttachmentSpecs = 4
    static let defaultTimeoutSeconds = 20
    static let maxTimeoutSeconds = 60

    static func parse(_ args: [String: Any]) throws -> AssistantSandboxRequest {
        let rawLanguage = (args["language"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "python"
        let language: Language
        switch rawLanguage {
        case "python", "python3", "py":
            language = .python
        case "sh", "shell", "bash":
            language = .sh
        default:
            throw AssistantFailure(message: "Unsupported sandbox language. Use python or sh.")
        }

        guard let rawCode = args["code"] as? String else {
            throw AssistantFailure(message: "Provide code to run in the sandbox.")
        }
        let trimmedCode = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw AssistantFailure(message: "Provide non-empty code to run in the sandbox.")
        }
        guard rawCode.utf8.count <= maxCodeLength else {
            throw AssistantFailure(message: "Sandbox code must be at most \(maxCodeLength) bytes.")
        }

        var specs: [MailAttachmentSpec] = []
        if let rawAttachments = args["mailAttachments"] {
            guard let list = rawAttachments as? [[String: Any]] else {
                throw AssistantFailure(message: "mailAttachments must be an array of objects.")
            }
            for item in list.prefix(maxMailAttachmentSpecs) {
                let selectionKey = cleanOptional(item["selectionKey"], maxLength: 128)
                let query = cleanOptional(item["query"], maxLength: 120)
                let sender = cleanOptional(item["sender"], maxLength: 120)
                let filename = cleanOptional(item["filename"], maxLength: 255)
                guard selectionKey != nil || query != nil || sender != nil || filename != nil else {
                    throw AssistantFailure(message: "Each mail attachment entry needs a selectionKey, query, sender, or filename.")
                }
                specs.append(MailAttachmentSpec(
                    selectionKey: selectionKey,
                    query: query,
                    sender: sender,
                    filename: filename
                ))
            }
        }

        var inlineFiles: [InlineFile] = []
        if let rawFiles = args["inlineFiles"] {
            guard let list = rawFiles as? [[String: Any]] else {
                throw AssistantFailure(message: "inlineFiles must be an array of objects.")
            }
            var seen = Set<String>()
            for item in list.prefix(maxInlineFiles) {
                guard let rawName = item["name"] as? String,
                      let content = item["content"] as? String else {
                    throw AssistantFailure(message: "Each inline file needs a name and string content.")
                }
                let safeName = try sanitizeFilename(rawName)
                guard content.utf8.count <= maxInlineFileBytes else {
                    throw AssistantFailure(message: "Inline file \(safeName) exceeds the 256 KB limit.")
                }
                guard seen.insert(safeName.lowercased()).inserted else { continue }
                inlineFiles.append(InlineFile(name: safeName, content: content))
            }
        }

        let rawTimeout: Int
        if let number = args["timeoutSeconds"] as? Int {
            rawTimeout = number
        } else if let number = args["timeoutSeconds"] as? NSNumber {
            rawTimeout = number.intValue
        } else {
            rawTimeout = defaultTimeoutSeconds
        }
        let timeoutSeconds = min(maxTimeoutSeconds, max(1, rawTimeout))

        return AssistantSandboxRequest(
            language: language,
            code: rawCode,
            mailAttachments: specs,
            inlineFiles: inlineFiles,
            timeoutSeconds: timeoutSeconds
        )
    }

    static func sanitizeFilename(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 180,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              trimmed != ".",
              trimmed != "..",
              !trimmed.hasPrefix("_banana_run") else {
            throw AssistantFailure(message: "Invalid sandbox filename: \(raw)")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- "))
        let scalars = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
            throw AssistantFailure(message: "Invalid sandbox filename: \(raw)")
        }
        return cleaned
    }

    private static func cleanOptional(_ raw: Any?, maxLength: Int) -> String? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxLength))
    }
}

struct AssistantSandboxResult: Codable, Equatable, Sendable {
    struct StagedFile: Codable, Equatable, Sendable {
        let path: String
        let filename: String
        let mimeType: String?
        let bytes: Int
        let source: String
    }

    struct OutputFile: Codable, Equatable, Sendable {
        let name: String
        let bytes: Int
        let textPreview: String?
    }

    let exitCode: Int
    let stdout: String
    let stderr: String
    let truncatedStdout: Bool
    let truncatedStderr: Bool
    let stagedFiles: [StagedFile]
    let outputFiles: [OutputFile]
    let durationMs: Int
    let backend: String
}

enum SmolVMCommandBuilder {
    static let machineName = "banana-sandbox"
    static let baseImage = "python:3.12-alpine"
    static let cpus = 2
    static let memoryMiB = 512

    static func offlineSmolfileContent(image: String = baseImage, cpus: Int = cpus, memoryMiB: Int = memoryMiB) -> String {
        """
        image = "\(image)"
        cpus = \(cpus)
        memory = \(memoryMiB)
        net = false
        """
    }

    static func packCreateArguments(stateDir: URL, smolfile: URL, outputStub: URL) -> [String] {
        [
            "pack", "create",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--smolfile", smolfile.path(percentEncoded: false),
            "-o", outputStub.path(percentEncoded: false),
        ]
    }

    static func machineCreateArguments(
        stateDir: URL,
        machineName: String = machineName,
        sidecarPath: URL,
        inputDir: URL,
        outputDir: URL,
        packagesDir: URL
    ) -> [String] {
        [
            "machine", "create",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--name", machineName,
            "--from", sidecarPath.path(percentEncoded: false),
            "--cpus", String(cpus),
            "--mem", String(memoryMiB),
            "-v", "\(inputDir.path(percentEncoded: false)):/input:ro",
            "-v", "\(outputDir.path(percentEncoded: false)):/output:rw",
            "-v", "\(packagesDir.path(percentEncoded: false)):/opt/banana-py:ro",
        ]
    }

    static func machineStartArguments(stateDir: URL, machineName: String = machineName) -> [String] {
        [
            "machine", "start",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--name", machineName,
        ]
    }

    static func machineStopArguments(stateDir: URL, machineName: String = machineName) -> [String] {
        [
            "machine", "stop",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--name", machineName,
        ]
    }

    static func machineDeleteArguments(stateDir: URL, machineName: String = machineName) -> [String] {
        [
            "machine", "delete",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--name", machineName,
            "--force",
        ]
    }

    static func machineExecArguments(
        stateDir: URL,
        machineName: String = machineName,
        language: AssistantSandboxRequest.Language
    ) -> [String] {
        let command: [String]
        switch language {
        case .python:
            command = ["python3", "/input/\(language.scriptFilename)"]
        case .sh:
            command = ["/bin/sh", "/input/\(language.scriptFilename)"]
        }
        return [
            "machine", "exec",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--name", machineName,
            "-w", "/output",
            "-e", "PYTHONPATH=/opt/banana-py",
            "-e", "PYTHONDONTWRITEBYTECODE=1",
            "-e", "HOME=/output",
            "-e", "TMPDIR=/output",
            "--",
        ] + command
    }

    static func packageProvisionArguments(
        stateDir: URL,
        packagesDir: URL,
        packages: [String] = ["pypdf", "openpyxl"]
    ) -> [String] {
        let installList = packages.joined(separator: " ")
        return [
            "machine", "run",
            "--state-dir", stateDir.path(percentEncoded: false),
            "--image", baseImage,
            "--net",
            "--cpus", String(cpus),
            "--mem", String(memoryMiB),
            "--timeout", "90s",
            "-v", "\(packagesDir.path(percentEncoded: false)):/pkg:rw",
            "--",
            "/bin/sh", "-c",
            "pip install --no-cache-dir --quiet --target /pkg \(installList)",
        ]
    }
}
