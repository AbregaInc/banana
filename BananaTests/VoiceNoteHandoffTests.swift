import XCTest

final class VoiceNoteHandoffTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var inbox: VoiceNoteHandoff { VoiceNoteHandoff(folder: root.appendingPathComponent("inbox", isDirectory: true)) }
    private var notes: URL { root.appendingPathComponent("notes", isDirectory: true) }

    private func received(_ bytes: String = "audio") throws -> URL {
        let file = root.appendingPathComponent("received-\(UUID().uuidString).m4a")
        try Data(bytes.utf8).write(to: file)
        return file
    }

    private let id = "6F1C2E0A-0000-4000-8000-0000000000AB"

    func testThePhoneMovesTheFileWhereARestartStillFindsIt() throws {
        let file = try received()
        let stored = try inbox.take(file, meta: ["type": "voiceNote", "id": id, "recordedAt": 1_800_000_000.0, "audioValid": true])
        XCTAssertEqual(stored, id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the received copy is moved, not left for the system to delete")
        let relaunched = VoiceNoteHandoff(folder: inbox.folder)
        let items = relaunched.items()
        XCTAssertEqual(items.map(\.id), [id])
        XCTAssertEqual(try String(contentsOf: items[0].audio, encoding: .utf8), "audio")
        XCTAssertEqual(items[0].meta["recordedAt"] as? Double, 1_800_000_000)
        XCTAssertEqual(items[0].meta["audioValid"] as? Bool, true)
        XCTAssertTrue(items[0].audio.path.hasPrefix(inbox.folder.path))
    }

    func testANoteFromAnOlderWatchWithoutAnIDGetsOne() throws {
        let stored = try inbox.take(try received(), meta: ["type": "voiceNote", "recordedAt": 1.0])
        XCTAssertNotNil(UUID(uuidString: stored))
        XCTAssertEqual(inbox.items().first?.meta["id"] as? String, stored)
        XCTAssertNil(VoiceNoteHandoff.id(in: ["type": "voiceNote"]), "no acknowledgement for a Watch that would not understand it")
    }

    func testAStoredNoteLeavesTheInboxAndOnlyThen() throws {
        try inbox.take(try received(), meta: ["id": id])
        var stored: [(UUID, URL)] = []
        let item = try XCTUnwrap(inbox.items().first)
        let refused = inbox.deliver(item, into: notes, known: { _ in false }) { _, _ in false }
        XCTAssertEqual(refused, .failed)
        XCTAssertEqual(inbox.items().map(\.id), [id], "a note that could not be saved stays for the next launch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.audio(id).path))
        let delivery = inbox.deliver(try XCTUnwrap(inbox.items().first), into: notes, known: { _ in false }) { id, audio in
            stored.append((id, audio))
            return true
        }
        XCTAssertEqual(delivery, .stored)
        XCTAssertEqual(stored.map(\.0), [UUID(uuidString: id)!])
        XCTAssertEqual(stored.first?.1.deletingLastPathComponent().standardizedFileURL, notes.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(stored.first?.1), encoding: .utf8), "audio")
        XCTAssertTrue(inbox.items().isEmpty)
    }

    func testAMoveCutShortByACrashIsFinishedOnTheNextLaunch() throws {
        try inbox.take(try received(), meta: ["id": id, "recordedAt": 5.0])
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: inbox.audio(id), to: notes.appendingPathComponent("\(id).m4a"))
        var stored: [URL] = []
        let delivery = inbox.deliver(try XCTUnwrap(inbox.items().first), into: notes, known: { _ in false }) { _, audio in
            stored.append(audio)
            return true
        }
        XCTAssertEqual(delivery, .stored)
        XCTAssertEqual(stored.map(\.lastPathComponent), ["\(id).m4a"])
        XCTAssertTrue(inbox.items().isEmpty)
    }

    func testANoteSentTwiceIsKeptOnce() throws {
        try inbox.take(try received(), meta: ["id": id])
        try inbox.take(try received("again"), meta: ["id": id])
        XCTAssertEqual(inbox.items().count, 1)
        let delivery = inbox.deliver(try XCTUnwrap(inbox.items().first), into: notes, known: { _ in true }) { _, _ in
            XCTFail("an ingested note is not stored again")
            return true
        }
        XCTAssertEqual(delivery, .duplicate)
        XCTAssertTrue(inbox.items().isEmpty)
    }

    func testANoteStillArrivingIsLeftAloneUntilItIsAbandoned() throws {
        try inbox.save(["id": id], for: id)
        let item = try XCTUnwrap(inbox.items().first)
        XCTAssertEqual(inbox.deliver(item, into: notes, known: { _ in false }) { _, _ in true }, .arriving)
        XCTAssertEqual(inbox.items().count, 1)
        let later = Date().addingTimeInterval(VoiceNoteHandoff.abandoned + 60)
        XCTAssertEqual(inbox.deliver(item, into: notes, known: { _ in false }, store: { _, _ in true }, now: later), .arriving)
        XCTAssertTrue(inbox.items().isEmpty)
    }

    func testTheWatchKeepsARecordingUntilThePhoneSaysItIsStored() throws {
        let watch = VoiceNoteHandoff(folder: root.appendingPathComponent("outbox", isDirectory: true))
        let recording = watch.newRecording()
        try Data("audio".utf8).write(to: recording.audio)
        try watch.save(["type": "voiceNote", "id": recording.id, "reportedDuration": Double.nan, "fileBytes": 5], for: recording.id)
        let items = watch.items()
        XCTAssertEqual(items.map(\.id), [recording.id])
        XCTAssertEqual(VoiceNoteHandoff.id(in: items[0].meta), recording.id)
        XCTAssertNil(items[0].meta["reportedDuration"], "a number JSON cannot hold is left out, not a crash")
        XCTAssertEqual(items[0].meta["fileBytes"] as? Int, 5)
        watch.remove(recording.id)
        XCTAssertTrue(watch.items().isEmpty)
    }
}
