import XCTest

final class MailSourceTreeTests: XCTestCase {

    private static let wholeDirectories = ["Banana/Model/Mail", "Banana/Model/MailUI/Pure"]

    private func repositoryRoot() throws -> URL {
        let root = SourceTree.root
        let contract = root.appendingPathComponent("Banana/Model/Mail/MailContract.swift")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: contract.path),
                          "the source tree is not on this machine")
        return root
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: try repositoryRoot().appendingPathComponent(path), encoding: .utf8)
    }

    func testTheDirectoriesXcodeTakesWholeHoldOnlySwiftFiles() throws {
        let root = try repositoryRoot()
        for directory in Self.wholeDirectories {
            let folder = root.appendingPathComponent(directory)
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]))
            var swiftFiles = 0
            for case let file as URL in files {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { continue }
                XCTAssertEqual(file.pathExtension, "swift",
                               "\(file.lastPathComponent) in \(directory) would ship inside the app")
                swiftFiles += 1
            }
            XCTAssertGreaterThan(swiftFiles, 0, directory)
        }
    }

    func testTheContractFileImportsFoundationAndCombineAndNothingElse() throws {
        let imports = try source("Banana/Model/Mail/MailContract.swift")
            .split(separator: "\n")
            .filter { $0.hasPrefix("import ") || $0.hasPrefix("@testable import ") }
        XCTAssertEqual(imports, ["import Foundation", "import Combine"])
    }

    func testTheIdentifierFilesImportOnlyFoundation() throws {
        let folder = try repositoryRoot().appendingPathComponent("Banana/Model/MailUI/Pure")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("MailIdentifiers") && $0.hasSuffix(".swift") }
        XCTAssertTrue(files.contains("MailIdentifiers.swift"))
        for file in files {
            let imports = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
                .split(separator: "\n")
                .filter { $0.hasPrefix("import ") }
            XCTAssertEqual(imports, ["import Foundation"], file)
        }
    }

    func testTheProbeNamesEveryRequirementOfTheProtocol() throws {
        let contract = try source("Banana/Model/Mail/MailContract.swift")
        let start = try XCTUnwrap(contract.range(of: "@MainActor protocol MailSource: AnyObject {"))
        let rest = start.upperBound..<contract.endIndex
        let end = try XCTUnwrap(contract.range(of: "\n}\n", range: rest))
        let requirements = contract[start.upperBound..<end.lowerBound]
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                line.hasPrefix("func ") || line.hasPrefix("@discardableResult func ")
                    || line.hasPrefix("var ")
            }
        XCTAssertGreaterThan(requirements.count, 0, "the protocol's requirements, counted in its source")
        XCTAssertTrue(MailSourceProbe.everyMember.isDisjoint(with: MailSourceProbe.fallbackMembers))
        XCTAssertEqual(requirements.count, MailSourceProbe.everyMember.union(MailSourceProbe.fallbackMembers).count,
                       "the protocol's requirements, counted in its source, against the probe's names")
    }
}
