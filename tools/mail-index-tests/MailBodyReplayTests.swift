import CryptoKit
import GRDB
import XCTest

final class MailBodyReplayTests: XCTestCase {
    private struct Sample: Codable {
        let state: String
        let startUptimeNS: UInt64
        let endUptimeNS: UInt64
        let cacheReadyUptimeNS: UInt64
        let preparedHit: Bool
        let openingUptimeNS: UInt64?
    }

    @MainActor private final class OpeningReceipt {
        var time: UInt64?
        var body: MailBody?
        func record(_ opening: MailBody) {
            XCTAssertNil(time)
            time = DispatchTime.now().uptimeNanoseconds
            body = opening
        }
    }

    private struct Clock: Codable {
        let unixSeconds: Double
        let uptimeNS: UInt64
        let uncertaintyNS: UInt64

        init() {
            let before = DispatchTime.now().uptimeNanoseconds
            unixSeconds = Date().timeIntervalSince1970
            let after = DispatchTime.now().uptimeNanoseconds
            uncertaintyNS = after - before
            uptimeNS = before + uncertaintyNS / 2
        }
    }

    private struct Replay: Codable {
        let pid: Int32
        let inputSHA256: String
        let bodySHA256: String
        let paragraphs: Int
        let requestedOpening: Bool
        let startClock: Clock
        let endClock: Clock
        let samples: [Sample]
    }

    func testFixedDiskBodyReplay() async throws {
        let environment = ProcessInfo.processInfo.environment
        let output = URL(fileURLWithPath: try XCTUnwrap(environment["MAIL_BODY_REPLAY_OUTPUT"]))
        let cycles = try XCTUnwrap(Int(environment["MAIL_BODY_REPLAY_CYCLES"] ?? "12"))
        guard (1...100).contains(cycles) else { return XCTFail("Replay cycles must be in 1...100") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-body-replay-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = "noor@plan.example"
        let id = MailLongReaderFixture.messageID
        let html = MailLongReaderFixture.html
        let (message, extraction) = MailLongReaderFixture.message(html: html)
        func open() async throws -> MailBlobStore {
            try await Task.detached {
                MailBlobStore(stores: try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()))
            }.value
        }
        let reference: MailPreparedBody
        do {
            let seed = try await open()
            try await seed.put(message, account: account, extraction: extraction, ftsRowID: 1, at: 1)
            let prepared = try await seed.prepare(account: account, messageID: id, at: 2)
            reference = try XCTUnwrap(prepared)
        }
        XCTAssertEqual(reference.text.blocks.count, MailLongReaderFixture.paragraphs)
        for (index, block) in reference.text.blocks.enumerated() {
            XCTAssertEqual(block.runs.map(\.text).joined(),
                           "Section \(index + 1). The team reviewed the calendar and travel arrangements.")
            XCTAssertEqual(block.runs.filter { $0.style.contains(.bold) }.map(\.text).joined(), "reviewed")
            XCTAssertEqual(block.runs.filter { $0.link != nil }.map(\.text).joined(), "calendar")
            XCTAssertTrue(block.runs.compactMap(\.link).allSatisfy { $0.absoluteString == "https://plan.example/calendar" })
        }
        let store = try await open()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let inputSHA256 = digest(Data(html.utf8))
        let bodySHA256 = digest(try encoder.encode(reference))
        let requestOpening = environment["MAIL_BODY_REPLAY_COMPLETE_ONLY"] != "1"
        var prefix = reference
        prefix.text.blocks = Array(reference.text.blocks.prefix(MailTuning.readerOpeningBlocks))
        var samples: [Sample] = []
        let startClock = Clock()
        for _ in 0..<cycles {
            for rebuild in [true, false, false, true] {
                if rebuild {
                    let removed = try await store.stores.blobs.write { db in
                        try db.execute(sql: "DELETE FROM prepared WHERE account=? AND gmail_id=?", arguments: [account, id])
                        return db.changesCount
                    }
                    XCTAssertEqual(removed, 1)
                }
                let receipt = await MainActor.run { OpeningReceipt() }
                let receive: MailBodyOpening = { receipt.record($0) }
                let start = DispatchTime.now().uptimeNanoseconds
                let read = try await store.forDisplay(account: account, messageID: id, at: 3,
                                                      onOpening: requestOpening ? receive : nil)
                let end = DispatchTime.now().uptimeNanoseconds
                let value = read?.value, hit = try XCTUnwrap(read?.hit)
                var cacheReady = end
                if rebuild {
                    let write = try XCTUnwrap(read?.write)
                    let stored = try await write.value
                    cacheReady = DispatchTime.now().uptimeNanoseconds
                    XCTAssertTrue(stored)
                }
                let (openingTime, openingBody) = await MainActor.run { (receipt.time, receipt.body) }
                if requestOpening && !rebuild {
                    XCTAssertEqual(openingBody, prefix.body)
                    let time = try XCTUnwrap(openingTime)
                    XCTAssertGreaterThanOrEqual(time, start)
                    XCTAssertLessThanOrEqual(time, end)
                } else {
                    XCTAssertNil(openingBody)
                }
                XCTAssertEqual(hit, !rebuild)
                XCTAssertEqual(value, reference)
                samples.append(Sample(state: rebuild ? "rebuild" : "prepared", startUptimeNS: start,
                                      endUptimeNS: end, cacheReadyUptimeNS: cacheReady, preparedHit: hit, openingUptimeNS: openingTime))
            }
        }
        let replay = Replay(pid: ProcessInfo.processInfo.processIdentifier, inputSHA256: inputSHA256,
                            bodySHA256: bodySHA256, paragraphs: reference.text.blocks.count, requestedOpening: requestOpening,
                            startClock: startClock, endClock: Clock(), samples: samples)
        guard testRun?.failureCount == 0 else { return }
        try encoder.encode(replay).write(to: output, options: [.withoutOverwriting])
    }
}
