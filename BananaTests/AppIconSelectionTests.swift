import SwiftUI
import UIKit
import XCTest

final class AppIconSelectionTests: XCTestCase {
    func testPupilOffsetsUseTheSVGDisplacementAtEveryDisplaySize() {
        let gazes: [BananaGaze] = [.upLeft, .up, .upRight, .left, .center, .right, .downLeft, .down, .downRight]
        for size: CGFloat in [18, 22, 28, 256] {
            let step = 16 * size / 256
            let offsets = [-step, 0, step].flatMap { y in
                [-step, 0, step].map { x in CGSize(width: x, height: y) }
            }
            XCTAssertEqual(gazes.map { $0.pupilOffset(for: size) }, offsets)
        }
    }

    @MainActor
    func testNativeArtworkRendersNineDistinctPhysicalPosesWithAndWithoutMotion() throws {
        let bundle = Bundle(for: AppIconSelectionTests.self)
        for name in ["BananaGazeFace", "BananaGazePupils", "BananaGazeEyeMask"] {
            XCTAssertNotNil(UIImage(named: name, in: bundle, compatibleWith: nil))
        }
        func pixels(_ gaze: BananaGaze, direction: LayoutDirection, reduced: Bool) throws -> Data {
            let view = BananaGazeArtwork(gaze: gaze, size: 32, reduceMotion: reduced, bundle: bundle)
                .environment(\.layoutDirection, direction)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        var poses = Set<Data>()
        for gaze in BananaGaze.allCases {
            let expected = try pixels(gaze, direction: .leftToRight, reduced: false)
            poses.insert(expected)
            XCTAssertEqual(try pixels(gaze, direction: .rightToLeft, reduced: false), expected)
            XCTAssertEqual(try pixels(gaze, direction: .leftToRight, reduced: true), expected)
        }
        XCTAssertEqual(poses.count, 9)
    }

    func testEveryButtonLooksInwardInBothLayoutDirections() {
        let placements: [BananaControlPlacement] = [.topLeading, .top, .topTrailing, .leading, .trailing,
                                                    .bottomLeading, .bottom, .bottomTrailing]
        XCTAssertEqual(placements.map { $0.inwardGaze(in: .leftToRight) },
                       [.downRight, .down, .downLeft, .right, .left, .upRight, .up, .upLeft])
        XCTAssertEqual(placements.map { $0.inwardGaze(in: .rightToLeft) },
                       [.downLeft, .down, .downRight, .left, .right, .upLeft, .up, .upRight])
    }

    func testFooterGazeFollowsTheContentWhenTheToolsWrapOrMirror() {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for width: CGFloat in [180, 360, 960] {
                let bounds = CGRect(x: -72, y: 0, width: width, height: 44)
                let positions = [bounds.minX, bounds.minX + width / 3, bounds.midX, bounds.maxX - width / 3, bounds.maxX]
                XCTAssertEqual(positions.map {
                    BananaControlPlacement.bottomEdge(controlX: $0, contentBounds: bounds, in: direction).inwardGaze(in: direction)
                }, [.upRight, .up, .up, .up, .upLeft])
            }
            XCTAssertEqual(BananaControlPlacement.bottomEdge(controlX: 22, contentBounds: nil, in: direction), .bottom)
        }
    }

    func testPickerPlacesEachGazeInItsPhysicalDirectionInBothLayouts() {
        let physicalRows: [[BananaGaze]] = [
            [.upLeft, .up, .upRight], [.left, .center, .right], [.downLeft, .down, .downRight],
        ]
        XCTAssertEqual(BananaGaze.pickerRows(in: .leftToRight), physicalRows)
        XCTAssertEqual(BananaGaze.pickerRows(in: .rightToLeft).map { Array($0.reversed()) }, physicalRows)
        XCTAssertEqual(Set(physicalRows.flatMap { $0 }), Set(BananaGaze.allCases))
    }

    @MainActor
    func testTilePreservesFaceAreaAndRoundsAllFourCornersAtEveryControlSize() throws {
        let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)
        let image = Image(size: pixel.size, opaque: true) { $0.fill(Path(pixel), with: .color(.black)) }
        for size: CGFloat in [18, 22, 26, 28, 48] {
            let renderer = ImageRenderer(content: BananaIconTile(image: image, size: size))
            renderer.scale = 4
            let tile = try XCTUnwrap(renderer.cgImage)
            let width = tile.width
            XCTAssertEqual(width, Int(size * renderer.scale))
            XCTAssertEqual(tile.height, width)
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                                 bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                 bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let bounds = CGRect(x: 0, y: 0, width: width, height: width)
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(bounds)
            bitmap.draw(tile, in: bounds)
            let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
            let inset = Int(CGFloat(width) * 0.11)
            for x in [0, width - 1] {
                for y in [0, width - 1] { XCTAssertGreaterThan(pixels[y * width + x], 245) }
            }
            for x in [inset, width - 1 - inset] {
                for y in [inset, width - 1 - inset] { XCTAssertLessThan(pixels[y * width + x], 10) }
            }
        }
    }

    func testCenterIsThePrimaryAndEveryAlternateHasADistinctSystemName() {
        XCTAssertNil(BananaGaze.center.alternateIconName)
        XCTAssertEqual(Set(BananaGaze.allCases.compactMap(\.alternateIconName)), [
            "AppIconUpLeft", "AppIconUp", "AppIconUpRight", "AppIconLeft", "AppIconRight",
            "AppIconDownLeft", "AppIconDown", "AppIconDownRight",
        ])
        for gaze in BananaGaze.allCases {
            XCTAssertEqual(BananaGaze.installed(named: gaze.alternateIconName), gaze)
        }
        XCTAssertNil(BananaGaze.installed(named: "unrecognized"))
    }

    @MainActor
    func testExistingChoiceEverySwitchAndReturnToDefault() async {
        var installed: BananaGaze = .downRight
        var requests: [BananaGaze] = []
        let selection = AppIconSelection(current: { installed }, apply: {
            requests.append($0)
            installed = $0
        })
        XCTAssertEqual(selection.selected, .downRight)
        await selection.choose(.downRight)
        XCTAssertTrue(requests.isEmpty)
        for choice in BananaGaze.allCases + [.center] {
            await selection.choose(choice)
            XCTAssertEqual(selection.selected, choice)
            XCTAssertNil(selection.pending)
            XCTAssertNil(selection.errorMessage)
        }
        XCTAssertEqual(requests, BananaGaze.allCases + [.center])
        installed = .upRight
        selection.refresh()
        XCTAssertEqual(selection.selected, .upRight)
    }

    @MainActor
    func testFailingRequestKeepsInstalledChoiceAndCanBeRetried() async {
        var installed: BananaGaze = .upLeft
        var reject = true
        let selection = AppIconSelection(current: { installed }) { choice in
            if reject { throw CocoaError(.userCancelled) }
            installed = choice
        }
        await selection.choose(.downRight)
        XCTAssertNotNil(selection.errorMessage)
        XCTAssertNil(selection.pending)
        XCTAssertEqual(selection.selected, .upLeft)
        reject = false
        await selection.choose(.downRight)
        XCTAssertNil(selection.errorMessage)
        XCTAssertEqual(selection.selected, .downRight)
    }

    @MainActor
    func testPendingChoiceSerializesTapsAndWaitsForSystemConfirmation() async {
        let started = expectation(description: "Native icon change started")
        var resume: CheckedContinuation<Void, Never>?
        var installed: BananaGaze = .center
        var requests: [BananaGaze] = []
        let selection = AppIconSelection(current: { installed }) { choice in
            requests.append(choice)
            await withCheckedContinuation {
                resume = $0
                started.fulfill()
            }
            installed = choice
        }
        let change = Task { await selection.choose(.upRight) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(selection.pending, .upRight)
        XCTAssertEqual(selection.selected, .center)
        await selection.choose(.downLeft)
        XCTAssertEqual(requests, [.upRight])
        resume?.resume()
        await change.value
        XCTAssertEqual(selection.selected, .upRight)
        XCTAssertNil(selection.pending)
    }
}
