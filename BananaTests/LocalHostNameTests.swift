import XCTest

final class LocalHostNameTests: XCTestCase {
    func testTheNameIsTheKernelsOwnAndNeedsNoNetworkLookup() {
        var system = utsname()
        uname(&system)
        let node = withUnsafeBytes(of: &system.nodename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        XCTAssertFalse(LocalHostName.withoutLookup.isEmpty)
        if !node.isEmpty { XCTAssertEqual(LocalHostName.withoutLookup, node) }
    }
}
