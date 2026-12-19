import XCTest

final class WhatsAppRelayUploadTests: XCTestCase {
    private let owner = "15550001111@s.whatsapp.net"
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "whatsapp-upload-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func source(bytes: Int, name: String = "video-1.mp4") throws -> URL {
        let file = folder.appending(path: "phone").appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: file)
        return file
    }

    private var mac: WhatsAppRelayUploads { WhatsAppRelayUploads(directory: folder.appending(path: "mac")) }

    private func overTheLink(_ chunk: MessagingRelayUploadChunk) throws -> MessagingRelayUploadChunk {
        let request = DesktopPeerLink.Request(MessagingRelayUploadChunk.operation, payload: String(decoding: try JSONEncoder().encode(chunk), as: UTF8.self))
        let frame = try JSONEncoder().encode(request)
        XCTAssertLessThan(frame.count, DesktopCloudRelay.maximumFrame - 64 * 1024)
        let received = try JSONDecoder().decode(DesktopPeerLink.Request.self, from: frame)
        return try JSONDecoder().decode(MessagingRelayUploadChunk.self, from: Data(try XCTUnwrap(received.payload).utf8))
    }

    func testAVideoLargerThanOneFrameArrivesWholeOnTheMacInChunks() async throws {
        let file = try source(bytes: 2 * MessagingRelayUploadChunk.largestChunk + 12_345)
        let attachment = MessagingRelayAttachment(uploadID: "pending:noor-1", filename: file.lastPathComponent, bytes: 2 * MessagingRelayUploadChunk.largestChunk + 12_345)
        var offsets: [Int] = []
        let mac = mac
        try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) { chunk in
            offsets.append(chunk.offset)
            XCTAssertEqual(chunk.ownerJID, self.owner)
            let receipt = try mac.receive(try self.overTheLink(chunk))
            return try JSONDecoder().decode(MessagingRelayUploadReceipt.self, from: JSONEncoder().encode(receipt))
        }
        XCTAssertEqual(offsets, [0, MessagingRelayUploadChunk.largestChunk, 2 * MessagingRelayUploadChunk.largestChunk])
        let arrived = try XCTUnwrap(mac.file(for: attachment))
        XCTAssertEqual(arrived.lastPathComponent, "video-1.mp4")
        XCTAssertEqual(try Data(contentsOf: arrived), try Data(contentsOf: file))

        mac.remove(attachment.uploadID)
        XCTAssertNil(mac.file(for: attachment))
    }

    func testARetriedUploadContinuesWhereTheMacStoppedAndAFinishedOneSendsNothingMore() async throws {
        let total = 3 * MessagingRelayUploadChunk.largestChunk
        let file = try source(bytes: total)
        let attachment = MessagingRelayAttachment(uploadID: "pending:noor-2", filename: file.lastPathComponent, bytes: total)
        let mac = mac
        struct Dropped: Error {}
        var delivered = 0
        do {
            try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) { chunk in
                guard delivered < 1 else { throw Dropped() }
                delivered += 1
                return try mac.receive(chunk)
            }
            XCTFail("The dropped link should fail the upload")
        } catch is Dropped {}
        XCTAssertNil(mac.file(for: attachment))

        let partial = folder.appending(path: "mac/pending:noor-2/video-1.mp4").path
        func onMac() -> Int { (try? FileManager.default.attributesOfItem(atPath: partial)[.size] as? Int) ?? 0 }
        var exchanges: [(offset: Int, wrote: Int)] = []
        try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) { chunk in
            let before = onMac()
            let receipt = try mac.receive(chunk)
            exchanges.append((chunk.offset, onMac() - before))
            return receipt
        }
        let chunk = MessagingRelayUploadChunk.largestChunk
        XCTAssertEqual(exchanges.map(\.offset), [0, chunk, 2 * chunk])
        XCTAssertEqual(exchanges.map(\.wrote), [0, chunk, chunk])
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(mac.file(for: attachment))), try Data(contentsOf: file))

        var again = 0
        try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) { chunk in
            again += 1
            return try mac.receive(chunk)
        }
        XCTAssertEqual(again, 1)
    }

    func testAMacThatStopsAcceptingFailsTheUploadInsteadOfLooping() async throws {
        let file = try source(bytes: 10)
        let attachment = MessagingRelayAttachment(uploadID: "pending:noor-3", filename: file.lastPathComponent, bytes: 10)
        var asked = 0
        do {
            try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) { chunk in
                asked += 1
                return MessagingRelayUploadReceipt(uploadID: chunk.uploadID, received: 0)
            }
            XCTFail("A stalled upload should fail")
        } catch let failure as WhatsAppRelayUploadFailure {
            XCTAssertEqual(failure, .stalled)
        }
        XCTAssertEqual(asked, 2)
    }

    func testTheMacRefusesUnsafeOrOversizedUploadsAndRestartsForAnotherFile() throws {
        let data = Data(repeating: 7, count: 8).base64EncodedString()
        func chunk(_ id: String, _ name: String, total: Int = 8, offset: Int = 0) -> MessagingRelayUploadChunk {
            MessagingRelayUploadChunk(ownerJID: owner, uploadID: id, filename: name, total: total, offset: offset, dataBase64: data)
        }
        XCTAssertThrowsError(try mac.receive(chunk("..", "photo.jpg")))
        XCTAssertThrowsError(try mac.receive(chunk("pending:a/b", "photo.jpg")))
        XCTAssertThrowsError(try mac.receive(chunk("pending:a", "../photo.jpg")))
        XCTAssertThrowsError(try mac.receive(chunk("pending:a", ".hidden")))
        XCTAssertThrowsError(try mac.receive(chunk("pending:a", "photo.jpg", total: WhatsAppRelayUploads.largest + 1)))
        XCTAssertThrowsError(try mac.receive(chunk("pending:a", "photo.jpg", total: 4)))

        XCTAssertEqual(try mac.receive(chunk("pending:a", "photo.jpg", total: 16)).received, 8)
        XCTAssertNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:a", filename: "photo.jpg", bytes: 16)))
        XCTAssertEqual(try mac.receive(chunk("pending:a", "photo.jpg", total: 16, offset: 0)).received, 8)
        XCTAssertEqual(try mac.receive(chunk("pending:a", "other.jpg", total: 16)).received, 8)
        XCTAssertNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:a", filename: "photo.jpg", bytes: 8)))
        XCTAssertEqual(try mac.receive(chunk("pending:a", "other.jpg", total: 16, offset: 8)).received, 16)
        XCTAssertNotNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:a", filename: "other.jpg", bytes: 16)))
    }

    func testUploadsTheMacNeverSentAreRemovedAfterADay() throws {
        let mac = mac
        let data = Data(repeating: 1, count: 4).base64EncodedString()
        _ = try mac.receive(MessagingRelayUploadChunk(ownerJID: owner, uploadID: "pending:old", filename: "photo.jpg", total: 4, offset: 0, dataBase64: data))
        _ = try mac.receive(MessagingRelayUploadChunk(ownerJID: owner, uploadID: "pending:new", filename: "photo.jpg", total: 4, offset: 0, dataBase64: data))
        mac.sweep(now: Date().addingTimeInterval(WhatsAppRelayUploads.retained / 2))
        XCTAssertNotNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:old", filename: "photo.jpg", bytes: 4)))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-WhatsAppRelayUploads.retained - 60)],
                                              ofItemAtPath: folder.appending(path: "mac/pending:old").path)
        mac.sweep()
        XCTAssertNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:old", filename: "photo.jpg", bytes: 4)))
        XCTAssertNotNil(mac.file(for: MessagingRelayAttachment(uploadID: "pending:new", filename: "photo.jpg", bytes: 4)))
    }

    func testASendCarriesItsAttachmentAndOlderPeersStillReadIt() throws {
        let attachment = MessagingRelayAttachment(uploadID: "pending:noor-4", filename: "photo-1.jpg", bytes: 52_000)
        let action = MessagingRelayAction(id: "send-4", ownerJID: owner, kind: .send, chatJID: "120363000000000001@g.us",
                                          text: "Trail map", createdAtMS: 1, updatedAtMS: 1, status: .pending, attachment: attachment)
        let encoded = try JSONEncoder().encode(action)
        XCTAssertEqual(try JSONDecoder().decode(MessagingRelayAction.self, from: encoded), action)
        let fromOlderPhone = Data(#"{"id":"send-5","ownerJID":"15550001111@s.whatsapp.net","kind":"send","chatJID":"1@g.us","text":"Hi","createdAtMS":1,"updatedAtMS":1,"status":"pending"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(MessagingRelayAction.self, from: fromOlderPhone).attachment)
        XCTAssertNil(action.claim(by: "mac-2", at: 2).attachment)
    }

    func testStagedMediaLivesExactlyAsLongAsItsPendingMessage() throws {
        let root = folder.appending(path: "outbox")
        let staging = WhatsAppStagedMedia(root: root)
        let photo = try staging.stage(Data([1, 2, 3]), named: "photo-1.jpg")
        let video = try staging.stage(Data([4, 5, 6]), named: "video-1.mp4")
        XCTAssertEqual(staging.current(photo.path), photo)

        let movedContainer = "/var/mobile/Containers/Data/Application/OLD/Library/Application Support/WhatsApp/outbox/"
            + photo.deletingLastPathComponent().lastPathComponent + "/photo-1.jpg"
        XCTAssertEqual(staging.current(movedContainer)?.standardizedFileURL, photo.standardizedFileURL)
        XCTAssertNil(staging.current("/tmp/elsewhere/../photo-1.jpg"))

        staging.release(before: [photo.path, video.path, nil], after: [video.path, nil])
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))

        let orphan = try staging.stage(Data([7]), named: "photo-2.jpg")
        let launched = Date().addingTimeInterval(60)
        let pickedAfterLaunch = try staging.stage(Data([8]), named: "photo-3.jpg")
        try FileManager.default.setAttributes([.creationDate: launched.addingTimeInterval(5)], ofItemAtPath: pickedAfterLaunch.deletingLastPathComponent().path)
        staging.sweep(keeping: [video.path], stagedBefore: launched)
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pickedAfterLaunch.path))
    }
}
