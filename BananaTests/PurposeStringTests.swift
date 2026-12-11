import XCTest

final class PurposeStringTests: XCTestCase {
    private static let needs: [(marker: String, key: String)] = [
        ("CMMotionActivityManager(", "NSMotionUsageDescription"),
        ("CMPedometer(", "NSMotionUsageDescription"),
        ("requestAlwaysAuthorization(", "NSLocationAlwaysAndWhenInUseUsageDescription"),
        ("requestWhenInUseAuthorization(", "NSLocationWhenInUseUsageDescription"),
        ("CNContactStore(", "NSContactsUsageDescription"),
        ("PHPhotoLibrary.requestAuthorization", "NSPhotoLibraryUsageDescription"),
        ("SFSpeechRecognizer.requestAuthorization", "NSSpeechRecognitionUsageDescription"),
        ("AVCaptureDevice.requestAccess", "NSCameraUsageDescription"),
        ("NWBrowser(", "NSLocalNetworkUsageDescription"),
    ]

    private static let root = SourceTree.root

    private func keysTheSourcesNeed() throws -> [String: String] {
        var needed: [String: String] = [:]
        for folder in ["Banana", "Shared"] {
            let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder),
                                                       includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift" else { continue }
                let source = try String(contentsOf: file, encoding: .utf8)
                for need in Self.needs where needed[need.key] == nil && source.contains(need.marker) {
                    needed[need.key] = file.lastPathComponent
                }
            }
        }
        return needed
    }

    private func block(_ name: String, inSection section: String, of project: String) throws -> String {
        let sectionHeader = try XCTUnwrap(project.range(of: "\n\(section):\n"), "project.yml has no \(section)")
        let afterHeader = project[sectionHeader.upperBound...]
        let sectionEnd = afterHeader.range(of: #"\n[A-Za-z][A-Za-z0-9_]*:\n"#, options: .regularExpression)?.lowerBound ?? afterHeader.endIndex
        let rest = afterHeader[..<sectionEnd]
        let start = try XCTUnwrap(rest.range(of: "  \(name):\n"), "no \(section) entry \(name)")
        let body = rest[start.upperBound...]
        let end = body.range(of: #"\n  [A-Za-z][A-Za-z0-9_]*:\n"#, options: .regularExpression)?.lowerBound ?? body.endIndex
        return String(body[..<end])
    }

    private func target(_ name: String) throws -> String {
        let project = try String(contentsOf: Self.root.appendingPathComponent("project.yml"), encoding: .utf8)
        var combined = try block(name, inSection: "targets", of: project)
        if let line = combined.split(separator: "\n", omittingEmptySubsequences: false).first(where: { $0.hasPrefix("    templates:") }),
           let open = line.firstIndex(of: "["), let close = line.lastIndex(of: "]"), open < close {
            let names = line[line.index(after: open)..<close]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for template in names {
                combined += "\n" + (try block(template, inSection: "targetTemplates", of: project))
            }
        }
        return combined
    }

    func testTheSourcesAreReadAndTripLearningIsAmongThem() throws {
        let needed = try keysTheSourcesNeed()
        XCTAssertEqual(needed["NSMotionUsageDescription"], "TripLearningService.swift")
        XCTAssertNotNil(needed["NSLocationAlwaysAndWhenInUseUsageDescription"])
        XCTAssertNotNil(needed["NSLocationWhenInUseUsageDescription"])
    }

    func testTheiPhoneAppDeclaresEveryPurposeItsCodeAsksFor() throws {
        let needed = try keysTheSourcesNeed()
        for name in ["Banana", "BananaBeta"] {
            let plist = try target(name)
            XCTAssertTrue(plist.contains("PRODUCT_BUNDLE_IDENTIFIER"), "\(name) isn't an app target's block")
            for (key, file) in needed.sorted(by: { $0.key < $1.key }) {
                XCTAssertTrue(plist.contains("        \(key): \""),
                              "\(name) has no \(key), which \(file) needs")
            }
        }
    }
}
