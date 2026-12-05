#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailPagingBenchmarkTests: XCTestCase {

    private struct Report: Encodable {
        var scope: String
        var rows: Int
        var appends: Int
        var samplesMS: [Double]
        var p50MS: Double
        var p95MS: Double
        var maxMS: Double
        var rowsAfter: [Int]
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return sorted[max(0, min(sorted.count - 1, rank))]
    }

    private func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func attach(_ name: String, _ report: Report) throws {
        let data = try JSONEncoder().encode(report)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("MAIL PAGING BENCH \(name): \(String(data: data, encoding: .utf8) ?? "")")
    }

    func testAppendingAPageBelowTheRowsOnScreen() throws {
        var samples: [Double] = []
        var counts: [Int] = []
        for _ in 0..<5 {
            let source = MailFixtureSource(samples: MailFixtureConversations.stress(days: 2), defaults: nil)
            let session = MailSession(source: source, now: source.now, deviceName: "Test",
                                      timers: MailTimers { _, _ in {} }, present: { _, _ in })
            session.enter()
            while session.model.rows.count < MailTuning.listCap {
                let rows = session.model.rows
                let anchor = rows[max(0, rows.count - 8)]
                let before = rows.count
                samples.append(milliseconds {
                    session.send(.scrolled(MailViewport(firstRow: anchor.id, key: anchor.key, offset: 0)))
                })
                counts.append(session.model.rows.count)
                XCTAssertGreaterThan(session.model.rows.count, before, "every step appends a page")
                if session.model.rows.count <= before { break }
            }
            session.leave()
        }
        let sorted = samples.sorted()
        try attach("mail-paging-append", Report(
            scope: "MailSession + MailListModel + MailFixtureSource, main thread, no list host",
            rows: 4_000, appends: samples.count, samplesMS: samples,
            p50MS: percentile(sorted, 0.5), p95MS: percentile(sorted, 0.95), maxMS: sorted.last ?? 0,
            rowsAfter: counts))
    }

    func testSlidingTheWindowBelowTheRowsOnScreen() throws {
        var samples: [Double] = []
        var counts: [Int] = []
        for _ in 0..<3 {
            let source = MailFixtureSource(samples: MailFixtureConversations.stress(days: 3), defaults: nil)
            let session = MailSession(source: source, now: source.now, deviceName: "Test",
                                      timers: MailTimers { _, _ in {} }, present: { _, _ in })
            session.enter()
            for _ in 0..<200 {
                let rows = session.model.rows
                let anchor = rows[max(0, rows.count - 12)]
                let window = session.model.windowBefore
                let time = milliseconds {
                    session.send(.scrolled(MailViewport(firstRow: anchor.id, key: anchor.key, offset: 0,
                                                        rowsOnScreen: 12)))
                }
                if session.model.windowBefore != window {
                    samples.append(time)
                    counts.append(session.model.rows.count)
                    XCTAssertLessThanOrEqual(session.model.rows.count, MailTuning.listCap)
                }
                if !session.feed.shown.hasMore, session.model.rows.last?.id == rows.last?.id { break }
            }
            session.leave()
        }
        XCTAssertGreaterThan(samples.count, 3)
        let sorted = samples.sorted()
        try attach("mail-paging-slide", Report(
            scope: "MailSession + MailListModel + MailFixtureSource, main thread, no list host",
            rows: 6_000, appends: samples.count, samplesMS: samples,
            p50MS: percentile(sorted, 0.5), p95MS: percentile(sorted, 0.95), maxMS: sorted.last ?? 0,
            rowsAfter: counts))
    }
}
#endif
