import UIKit
import XCTest

@MainActor
final class AppSwitcherPreviewTests: XCTestCase {
    func testBackgroundUsesFrameCapturedBeforeDeactivation() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let frame = UIView()
        var captures = 0
        let preview = AppSwitcherPreviewView { _ in
            captures += 1
            return frame
        }

        preview.captureFrame(in: window)
        XCTAssertEqual(captures, 1)
        XCTAssertNil(frame.superview)

        preview.showFrame(in: window)
        preview.showFrame(in: window)
        XCTAssertEqual(captures, 1)
        XCTAssertTrue(frame.superview === window)
        XCTAssertEqual(frame.frame, window.bounds)
        XCTAssertFalse(frame.isUserInteractionEnabled)
        XCTAssertTrue(frame.accessibilityElementsHidden)
    }

    func testReturnDiscardsFrameAndNextBackgroundUsesFreshContent() {
        let window = UIWindow()
        let firstFrame = UIView()
        let secondFrame = UIView()
        var captures = 0
        let preview = AppSwitcherPreviewView { _ in
            captures += 1
            return captures == 1 ? firstFrame : secondFrame
        }

        preview.captureFrame(in: window)
        preview.showFrame(in: window)
        preview.discardFrame()
        XCTAssertNil(firstFrame.superview)

        preview.captureFrame(in: window)
        preview.showFrame(in: window)
        XCTAssertEqual(captures, 2)
        XCTAssertTrue(secondFrame.superview === window)
    }

    func testBackgroundCanCaptureWhenDeactivationWasMissed() {
        let window = UIWindow()
        let frame = UIView()
        let preview = AppSwitcherPreviewView { _ in frame }

        preview.showFrame(in: window)

        XCTAssertTrue(frame.superview === window)
    }
}
