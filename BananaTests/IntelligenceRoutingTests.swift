import XCTest

final class IntelligenceRoutingTests: XCTestCase {
    private typealias A = Intelligence.Availability

    private let everything = A(deviceAvailable: true, deviceSupportsVision: true,
                               cloudAvailable: true, cloudQuotaReached: false)
    private let quotaGone = A(deviceAvailable: true, deviceSupportsVision: true,
                              cloudAvailable: true, cloudQuotaReached: true)

    func testKnowledgeGoesToTheCloudModelWhenThereIsOne() {
        XCTAssertEqual(Intelligence.route(.knowledge, given: everything), .cloud)
    }

    func testStructuringStaysOnDeviceEvenWithTheCloudModelSittingRightThere() {
        XCTAssertEqual(Intelligence.route(.structuring, given: everything), .device)
    }

    func testStructuringUsesTheCloudOnlyWhenThereIsNoDeviceModelAtAll() {
        let cloudOnly = A(deviceAvailable: false, cloudAvailable: true)
        XCTAssertEqual(Intelligence.route(.structuring, given: cloudOnly), .cloud)
    }

    func testOnIOS26EverythingRoutesToTheDeviceExceptVision() {
        XCTAssertEqual(Intelligence.route(.knowledge, given: .deviceOnly), .device)
        XCTAssertEqual(Intelligence.route(.structuring, given: .deviceOnly), .device)
        XCTAssertEqual(Intelligence.route(.vision, given: .deviceOnly), .none,
                       "an iOS 26 on-device model cannot take an image; the caller falls back to Vision OCR")
    }

    func testAnExhaustedQuotaFallsBackToTheDeviceRatherThanFailing() {
        XCTAssertEqual(Intelligence.route(.knowledge, given: quotaGone), .device)
        XCTAssertEqual(Intelligence.route(.structuring, given: quotaGone), .device)
    }

    func testWithNoModelsAtAllEveryNeedIsUnservable() {
        for need: Intelligence.Need in [.structuring, .knowledge, .vision] {
            XCTAssertEqual(Intelligence.route(need, given: .nothing), .none)
        }
    }

    func testVisionFallsToTheDeviceOnlyWhenTheDeviceModelCanActuallySee() {
        let seeingDevice = A(deviceAvailable: true, deviceSupportsVision: true,
                             cloudAvailable: true, cloudQuotaReached: true)
        XCTAssertEqual(Intelligence.route(.vision, given: seeingDevice), .device)

        let blindDevice = A(deviceAvailable: true, deviceSupportsVision: false,
                            cloudAvailable: true, cloudQuotaReached: true)
        XCTAssertEqual(Intelligence.route(.vision, given: blindDevice), .none,
                       "no tier can serve an image to a model without vision")
    }

    func testABiggerWindowBuysAProportionallyBiggerPrompt() {
        let device = Intelligence.promptCharacterBudget(forContextTokens: 4_096)
        let cloud = Intelligence.promptCharacterBudget(forContextTokens: 32_768)
        XCTAssertGreaterThan(cloud, device * 7, "a 32K window is 8x a 4K one; the budget should track it")
        XCTAssertEqual(Intelligence.promptCharacterBudget(for: .none), 0)
    }

    func testTheDeviceBudgetLeavesHalfTheWindowForEverythingElse() {
        let budget = Intelligence.promptCharacterBudget(forContextTokens: 4_096)
        XCTAssertEqual(budget, 7_168)
        XCTAssertLessThan(budget, 4_096 * 4, "must not exceed what the window can hold at all")
    }

    func testATinyReportedWindowStillYieldsAUsableFloor() {
        XCTAssertEqual(Intelligence.promptCharacterBudget(forContextTokens: 0), 1_000)
        XCTAssertEqual(Intelligence.promptCharacterBudget(forContextTokens: 128), 1_000)
    }

    func testTheOnDeviceOnlyPromiseIsOnlyMadeWhenItIsTrue() {
        XCTAssertEqual(Intelligence.privacyNote(for: .deviceOnly, device: "iPhone"), "Nothing leaves this iPhone.")
        XCTAssertEqual(Intelligence.privacyNote(for: .nothing, device: "iPhone"), "Nothing leaves this iPhone.")

        let note = Intelligence.privacyNote(for: everything)
        XCTAssertFalse(note.contains("Nothing leaves"), "the cloud model is reached over the network")
        XCTAssertTrue(note.contains("Private Cloud Compute"), "say where it actually goes")
    }

    func testTheStricterPromiseReturnsWhenTheQuotaIsGone() {
        XCTAssertEqual(Intelligence.privacyNote(for: quotaGone, device: "iPhone"), "Nothing leaves this iPhone.")
    }

    func testTheSpinnerSaysWhichModelIsWorking() {
        XCTAssertTrue(Intelligence.progressNote(for: .device, device: "iPhone").contains("this iPhone"))
        XCTAssertFalse(Intelligence.progressNote(for: .cloud, device: "iPhone").contains("this iPhone"))
    }
}

final class CloudModelGuardTests: XCTestCase {
    func testTheCloudModelNeedsItsEntitlementFlag() {
        XCTAssertTrue(CloudModelGuard.isEntitled(flag: true))
        XCTAssertFalse(CloudModelGuard.isEntitled(flag: false))
        XCTAssertFalse(CloudModelGuard.isEntitled(flag: nil), "no flag: built without the entitlement")
        XCTAssertFalse(CloudModelGuard.isEntitled(flag: "YES"), "only a real Boolean")
    }

    func testWithoutTheCloudModelEverythingRoutesToTheDevice() {
        let availability = Intelligence.Availability(deviceAvailable: true, deviceSupportsVision: true,
                                                     cloudAvailable: false)
        XCTAssertEqual(Intelligence.route(.knowledge, given: availability), .device)
        XCTAssertEqual(Intelligence.route(.vision, given: availability), .device)
    }

    func testTheNoteNamesTheDeviceItIsOn() {
        XCTAssertEqual(Intelligence.privacyNote(for: .deviceOnly, device: "Mac"), "Nothing leaves this Mac.")
        XCTAssertTrue(Intelligence.progressNote(for: .device, device: "iPad").hasSuffix("on this iPad…"))
    }
}
