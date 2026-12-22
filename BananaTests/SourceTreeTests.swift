import XCTest

final class SourceTreeTests: XCTestCase {
    func testOnlySourceTreeTurnsFilePathIntoAPath() throws {
        let folder = SourceTree.root.appending(path: "BananaTests")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty)
        let pattern = try NSRegularExpression(pattern: #"URL\(\s*fileURLWithPath:\s*#file(Path)?\b"#)
        var offenders: [String] = []
        for name in files where name != "SourceTree.swift" && name != "SourceTreeTests.swift" {
            let text = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { offenders.append(name) }
        }
        XCTAssertEqual(offenders, [], "use SourceTree.root instead of #filePath")
    }
}
