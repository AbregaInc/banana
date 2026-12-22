import ImageIO
import UniformTypeIdentifiers
import XCTest

final class WhatsAppMediaFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "whatsapp-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testEveryFileOpensAsTheTypeItWasSentAs() {
        let saved = ["jfif", "jpe", "pjpeg", "jpg", "jpeg", "png", "webp", "m4v", "mp4", "oga", "ogg", "opus", "pdf", "bin", ""]
        let sent = ["image/jpeg", "image/png", "image/webp", "video/mp4", "audio/ogg; codecs=opus", "application/pdf"]
        for ext in saved {
            for mime in sent {
                let file = folder.appending(path: "message-1").appendingPathExtension(ext)
                let opened = WhatsAppMediaFile.openable(file, mimeType: mime)
                let wanted = UTType(mimeType: String(mime.prefix { $0 != ";" }))!
                XCTAssertTrue(UTType(filenameExtension: opened.pathExtension)?.conforms(to: wanted) == true, "\(ext) sent as \(mime) opens as \(opened.lastPathComponent)")
                if UTType(filenameExtension: ext)?.conforms(to: wanted) == true { XCTAssertEqual(opened, file, "\(ext) already reads as \(mime)") }
            }
        }
    }

    func testAPhotoWithAnUnknownExtensionAndNoStatedTypeIsReadFromItsBytes() throws {
        let file = folder.appending(path: "message-2.jfif")
        try jpeg().write(to: file)
        XCTAssertNil(UTType(filenameExtension: "jfif").flatMap { $0.isDeclared ? $0 : nil }, "the system doesn't know .jfif")
        XCTAssertEqual(WhatsAppMediaFile.openable(file, mimeType: nil).pathExtension, UTType.jpeg.preferredFilenameExtension)
        XCTAssertEqual(WhatsAppMediaFile.openable(file, mimeType: "application/octet-stream").pathExtension, UTType.jpeg.preferredFilenameExtension)
        let unknown = folder.appending(path: "message-3.bin")
        try Data("not a picture".utf8).write(to: unknown)
        XCTAssertEqual(WhatsAppMediaFile.openable(unknown, mimeType: nil), unknown)
    }

    func testALinkedCopyKeepsTheOriginalAndFollowsAReplacement() throws {
        let file = folder.appending(path: "message-4.jfif")
        try jpeg().write(to: file)
        let opened = WhatsAppMediaFile.linked(file, mimeType: "image/jpeg")
        XCTAssertNotEqual(opened, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "the helper's own file stays where it recorded it")
        XCTAssertEqual(try Data(contentsOf: opened), try Data(contentsOf: file))
        XCTAssertNotNil(CGImageSourceCreateWithURL(opened as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(WhatsAppMediaFile.linked(file, mimeType: "image/jpeg"), opened)
        try FileManager.default.removeItem(at: file)
        let replacement = try jpeg() + Data([0])
        try replacement.write(to: file)
        XCTAssertEqual(try Data(contentsOf: WhatsAppMediaFile.linked(file, mimeType: "image/jpeg")), replacement)
    }

    func testARenamedFileMovesOverAStaleCopyAndAFittingNameStays() throws {
        let file = folder.appending(path: "a1b2.jfif")
        let photo = try jpeg()
        try photo.write(to: file)
        try Data("stale".utf8).write(to: folder.appending(path: "a1b2.jpeg"))
        let renamed = WhatsAppMediaFile.renamed(file, mimeType: nil)
        XCTAssertEqual(renamed.lastPathComponent, "a1b2.jpeg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        XCTAssertEqual(try Data(contentsOf: renamed), photo)
        XCTAssertEqual(WhatsAppMediaFile.renamed(renamed, mimeType: nil), renamed)
        XCTAssertEqual(try Data(contentsOf: renamed), photo)
    }
}
