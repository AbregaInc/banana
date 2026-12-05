import SwiftUI
import XCTest

final class AppIconSelectionTests: XCTestCase {
    func testEveryButtonLooksInwardInBothLayoutDirections() {
        let corners: [BananaControlCorner] = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
        XCTAssertEqual(corners.map { $0.inwardGaze(in: .leftToRight) }, [.downRight, .downLeft, .upRight, .upLeft])
        XCTAssertEqual(corners.map { $0.inwardGaze(in: .rightToLeft) }, [.downLeft, .downRight, .upLeft, .upRight])
    }

    func testFooterGazeFollowsTheContentWhenTheToolsWrapOrMirror() {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let onLeft = BananaControlCorner.bottomEdge(controlX: 20, contentX: 90, in: direction)
            let onRight = BananaControlCorner.bottomEdge(controlX: 20, contentX: -50, in: direction)
            XCTAssertEqual(onLeft.inwardGaze(in: direction), .upRight)
            XCTAssertEqual(onRight.inwardGaze(in: direction), .upLeft)
        }
    }

    func testCenterIsThePrimaryAndEveryAlternateHasADistinctSystemName() {
        XCTAssertNil(BananaGaze.center.alternateIconName)
        XCTAssertEqual(Set(BananaGaze.allCases.compactMap(\.alternateIconName)), [
            "AppIconUpLeft", "AppIconUpRight", "AppIconDownLeft", "AppIconDownRight",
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
