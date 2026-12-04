import XCTest

#if DEBUG
final class PackagePhotoTests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("the Simulator has no barcode detector")
        #endif
    }

    func testTheBarcodeInAPhotoIsRead() async throws {
        let data = try XCTUnwrap(PackagePhoto.barcodePicture("00772914"))
        let image = try XCTUnwrap(PackagePhoto.image(data))
        let codes = await PackagePhoto.barcodes(in: image)
        XCTAssertEqual(codes, ["00772914"])
    }

    func testAPhotoWithNoBarcodeHasNone() async throws {
        let data = try XCTUnwrap(PackagePhoto.barcodePicture(nil))
        let image = try XCTUnwrap(PackagePhoto.image(data))
        let codes = await PackagePhoto.barcodes(in: image)
        XCTAssertEqual(codes, [])
    }

    func testOnlyProductBarcodesCount() async throws {
        let data = try XCTUnwrap(PackagePhoto.barcodePicture("BANANA"))
        let image = try XCTUnwrap(PackagePhoto.image(data))
        let codes = await PackagePhoto.barcodes(in: image)
        XCTAssertEqual(codes, [])
    }
}
#endif
