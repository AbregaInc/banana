import XCTest

final class CostBudget {
    static let unmeasured = "not measured in an unoptimized build"

    static var isOptimized: Bool { !_isDebugAssertConfiguration() }

    private var seen: [(key: String, worst: Double, count: Int)] = []
    private var finished = false

    init(_ test: XCTestCase, file: StaticString = #filePath, line: UInt = #line) {
        test.addTeardownBlock { [self, weak test] in
            guard test?.testRun?.hasSucceeded ?? true, test?.testRun?.hasBeenSkipped != true else { return }
            XCTAssertTrue(finished, "a CostBudget was made and never finished", file: file, line: line)
        }
    }

    func expect(_ milliseconds: Double, below limit: Double, orEqual: Bool = false, _ message: @autoclosure () -> String = "",
                file: StaticString = #filePath, line: UInt = #line) {
        expect([milliseconds], below: limit, orEqual: orEqual, message(), file: file, line: line)
    }

    func expect(_ samples: [Double], below limit: Double, orEqual: Bool = false, _ message: @autoclosure () -> String = "",
                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(samples.isEmpty, "no samples for a cost budget", file: file, line: line)
        guard Self.isOptimized else {
            let text = message()
            let key = (text.isEmpty ? "" : text + ": ") + String(format: "%.0f ms", limit)
            let worst = samples.max() ?? 0
            if let at = seen.firstIndex(where: { $0.key == key }) {
                seen[at].worst = max(seen[at].worst, worst); seen[at].count += samples.count
            } else {
                seen.append((key, worst, samples.count))
            }
            return
        }
        for sample in samples {
            if orEqual {
                XCTAssertLessThanOrEqual(sample, limit, message(), file: file, line: line)
            } else {
                XCTAssertLessThan(sample, limit, message(), file: file, line: line)
            }
        }
    }

    func finish() throws {
        finished = true
        guard !Self.isOptimized, !seen.isEmpty else { return }
        let report = seen.map { $0.key + " ceiling, worst " + String(format: "%.1f ms of %d", $0.worst, $0.count) }
        throw XCTSkip("\(Self.unmeasured) (Debug: \(report.joined(separator: "; ")))")
    }
}
