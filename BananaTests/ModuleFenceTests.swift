import XCTest

final class ModuleFenceTests: XCTestCase {

    private struct Module {
        var name: String
        var condition: String
        var frameworks: [String]
        var info: [String]
        var markers: [String]
        var isFeature = false
    }

    private func modules() throws -> [Module] {
        let url = SourceTree.root.appending(path: "Config/Modules.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), "the source tree is not on this machine")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(json["modules"] as? [String: [String: Any]])
        let features = (json["features"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        func module(_ name: String, _ entry: [String: Any], feature: Bool) -> Module {
            Module(name: name, condition: entry["condition"] as? String ?? "",
                   frameworks: entry["frameworks"] as? [String] ?? [],
                   info: entry["info"] as? [String] ?? [],
                   markers: entry["markers"] as? [String] ?? [], isFeature: feature)
        }
        return (entries.map { module($0, $1, feature: false) } + features.map { module($0, $1, feature: true) })
            .sorted { $0.name < $1.name }
    }

    private func appSources() throws -> [(path: String, text: String)] {
        try swiftSources(in: ["Banana", "Shared", "BananaMac", "BananaWidget"])
    }

    private func packageModuleSources() throws -> [(path: String, text: String)] {
        try swiftSources(in: [
            "Packages/MessagingSpike/Sources/BananaWhatsApp",
            "Packages/MessagingSpike/Sources/BananaIMessage",
            "Packages/MessagingSpike/Sources/LocalMessageDraft"
        ])
    }

    private func swiftSources(in folders: [String]) throws -> [(path: String, text: String)] {
        var files: [(String, String)] = []
        for folder in folders {
            let root = SourceTree.root.appending(path: folder)
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where url.pathExtension == "swift" {
                files.append((folder + url.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count), try String(contentsOf: url, encoding: .utf8)))
            }
        }
        return files
    }

    func testEveryModuleHasItsConditionAndCapabilities() throws {
        let listed = try modules().filter { !$0.isFeature }
        XCTAssertEqual(Set(listed.map(\.name)), Set(AppModule.allCases.map(\.rawValue)))
        for module in AppModule.allCases {
            XCTAssertEqual(listed.first { $0.name == module.rawValue }?.condition, module.compileCondition)
        }
    }

    func testAModuleWrapperHoldsItsWholeFile() throws {
        let conditions = try modules().map(\.condition) + ["!BANANA_PUBLIC"]
        var problems: [String] = []
        for (path, text) in try appSources() {
            guard let first = text.split(separator: "\n", maxSplits: 1).first.map(String.init),
                  first.hasPrefix("#if ") else { continue }
            var rest = String(first.dropFirst(4))
            for condition in conditions { rest = rest.replacingOccurrences(of: condition, with: "") }
            guard rest.allSatisfy({ " |&()".contains($0) }) else { continue }
            if let problem = Self.wrapperProblem(text) { problems.append("\(path): \(problem)") }
        }
        XCTAssertEqual(problems, [])
    }

    static func wrapperProblem(_ text: String) -> String? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard lines.last == "#endif" else { return "the last line is not `#endif`" }
        var depth = 0
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if") { depth += 1 }
            else if trimmed.hasPrefix("#endif") { depth -= 1 }
            else if (trimmed.hasPrefix("#else") || trimmed.hasPrefix("#elseif")) && depth == 1 {
                return "another branch on line \(index + 1)"
            }
            if depth == 0 && index < lines.count - 1 { return "the wrapper closes on line \(index + 1)" }
        }
        return depth == 0 ? nil : "an `#if` is never closed"
    }

    func testTheWrapperRuleRefusesAPartialWrapper() {
        XCTAssertNil(Self.wrapperProblem("#if BANANA_MODULE_FOOD\nimport Foundation\n#endif\n"))
        XCTAssertNotNil(Self.wrapperProblem("#if BANANA_MODULE_FOOD\nlet a = 1\n#else\nlet a = 2\n#endif\n"))
        XCTAssertNotNil(Self.wrapperProblem("#if BANANA_MODULE_FOOD\nlet a = 1\n#endif\nlet b = 2\n"))
    }

    private func compiles(_ text: String, without owners: Set<String>, conditions: [String: String]) -> Bool {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var off: Set<String> = ["SWIFT_PACKAGE"]
        for owner in owners { if let condition = conditions[owner] { off.insert(condition) } }
        while let first = lines.first, first.hasPrefix("#if "), Self.wrapperProblem(lines.joined(separator: "\n")) == nil {
            let condition = String(first.dropFirst(4)).replacingOccurrences(of: "!BANANA_PUBLIC", with: "BANANA_MODULE_EMAIL")
            if !ConditionEvaluator.holds(condition, off: off) { return false }
            lines = Array(lines.dropFirst())
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            lines.removeLast()
        }
        return true
    }

    func testAModulesFrameworksAreImportedOnlyByItsCode() throws {
        let all = try modules()
        let conditions = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.condition) })
        var owners: [String: Set<String>] = [:]
        for module in all { for framework in module.frameworks { owners[framework, default: []].insert(module.name) } }
        var problems: [String] = []
        for (path, text) in try appSources() {
            for (framework, names) in owners where text.contains("import \(framework)\n") {
                if compiles(text, without: names, conditions: conditions) {
                    problems.append("\(path) imports \(framework) outside \(names.sorted())")
                }
            }
        }
        XCTAssertEqual(problems, [])
    }

    func testNoBuildAsksForAPermissionItHasNoStringFor() throws {
        let all = try modules()
        let conditions = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.condition) })
        var owners: [String: Set<String>] = [:]
        for module in all { for key in module.info { owners[key, default: []].insert(module.name) } }
        let asks: [(call: String, key: String)] = [
            ("HKHealthStore()", "NSHealthShareUsageDescription"),
            ("requestAuthorization(toShare", "NSHealthShareUsageDescription"),
            ("PHPhotoLibrary.requestAuthorization", "NSPhotoLibraryUsageDescription"),
            ("AVCaptureDevice.requestAccess", "NSCameraUsageDescription"),
            ("DataScannerViewController", "NSCameraUsageDescription"),
            ("SFSpeechRecognizer.requestAuthorization", "NSSpeechRecognitionUsageDescription"),
            ("requestRecordPermission", "NSMicrophoneUsageDescription"),
            ("MusicAuthorization.request", "NSAppleMusicUsageDescription"),
            ("MPMediaLibrary.requestAuthorization", "NSAppleMusicUsageDescription"),
            ("NWBrowser(", "NSLocalNetworkUsageDescription"),
        ]
        var problems: [String] = []
        for (path, text) in try appSources() {
            for ask in asks where text.contains(ask.call) {
                guard let names = owners[ask.key] else { continue }
                if compiles(text, without: names, conditions: conditions) {
                    problems.append("\(path) calls \(ask.call), which needs \(ask.key) (\(names.sorted()))")
                }
            }
        }
        XCTAssertEqual(problems, [])
    }

    func testTheReleaseCheckMarkersAreTheModulesOwn() throws {
        let all = try modules()
        let conditions = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.condition) })
        let sources = try appSources() + packageModuleSources()
        var problems: [String] = []
        for module in all {
            for marker in module.markers where marker.allSatisfy({ $0.isLetter || $0.isNumber }) {
                let mentions = sources.filter { _, text in text.contains(marker) }
                let declarations = mentions.filter { _, text in
                    ["class", "struct", "enum", "actor"].contains { text.contains("\($0) \(marker) ") || text.contains("\($0) \(marker):") || text.contains("\($0) \(marker){") }
                }
                if !declarations.isEmpty {
                    for (path, text) in declarations where compiles(text, without: [module.name], conditions: conditions) {
                        problems.append("\(marker) is declared in \(path), outside \(module.name)")
                    }
                } else {
                    let references = mentions.filter { _, text in
                        text.contains("\(marker).") || text.contains("\(marker)(")
                    }
                    if references.isEmpty {
                        problems.append("\(marker) (\(module.name)) is declared nowhere")
                    }
                    for (path, text) in references where compiles(text, without: [module.name], conditions: conditions) {
                        problems.append("\(marker) is used in \(path), outside \(module.name)")
                    }
                }
            }
        }
        XCTAssertEqual(problems, [])
    }
}

enum ConditionEvaluator {
    static func holds(_ condition: String, off: Set<String>) -> Bool {
        var parser = Parser(tokens: tokens(condition), off: off)
        return parser.or() != .no
    }

    private enum Truth { case yes, no, maybe }

    private static func tokens(_ text: String) -> [String] {
        var out: [String] = [], word = ""
        var chars = Array(text)
        var index = 0
        func flush() { if !word.isEmpty { out.append(word); word = "" } }
        while index < chars.count {
            let c = chars[index]
            if c == "(" && !word.isEmpty {
                var depth = 0
                while index < chars.count {
                    word.append(chars[index])
                    if chars[index] == "(" { depth += 1 } else if chars[index] == ")" { depth -= 1; if depth == 0 { break } }
                    index += 1
                }
                out.append("?"); word = ""
            } else if c == "&" || c == "|" {
                flush()
                if index + 1 < chars.count, chars[index + 1] == c { out.append(String([c, c])); index += 1 }
            } else if c == "!" || c == "(" || c == ")" {
                flush(); out.append(String(c))
            } else if c.isWhitespace {
                flush()
            } else {
                word.append(c)
            }
            index += 1
        }
        flush()
        chars = []
        return out
    }

    private struct Parser {
        var tokens: [String]
        let off: Set<String>
        var position = 0

        mutating func next() -> String? { position < tokens.count ? tokens[position] : nil }

        mutating func or() -> Truth {
            var left = and()
            while next() == "||" { position += 1; let right = and(); left = left == .yes || right == .yes ? .yes : (left == .no && right == .no ? .no : .maybe) }
            return left
        }
        mutating func and() -> Truth {
            var left = unary()
            while next() == "&&" { position += 1; let right = unary(); left = left == .no || right == .no ? .no : (left == .yes && right == .yes ? .yes : .maybe) }
            return left
        }
        mutating func unary() -> Truth {
            if next() == "!" {
                position += 1
                switch unary() { case .yes: return .no; case .no: return .yes; case .maybe: return .maybe }
            }
            if next() == "(" {
                position += 1
                let value = or()
                if next() == ")" { position += 1 }
                return value
            }
            let word = next() ?? "?"
            position += 1
            return off.contains(word) ? .no : .maybe
        }
    }
}
