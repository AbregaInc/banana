import XCTest

@MainActor
final class PermissionUpgradeTests: XCTestCase {
    private let account = "noor@plan.example"
    private let requirement = PermissionRequirement(id: "contacts", title: "Contacts", scopes: ["read-contacts", "read-other-contacts"])
    private func needs(granted: [String]? = []) -> [PermissionUpgradeNeed] {
        PermissionUpgradePolicy.missing(provider: "provider", account: account, granted: granted, requirements: [requirement])
    }
    private func model() -> PermissionUpgradePromptModel {
        let name = "PermissionUpgradeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return PermissionUpgradePromptModel(defaults: defaults)
    }

    func testUnknownMetadataDoesNotAssumeMissingAccess() {
        XCTAssertTrue(needs(granted: nil).isEmpty)
        XCTAssertTrue(needs(granted: ["read-contacts", "read-other-contacts"]).isEmpty)
        XCTAssertEqual(needs(granted: ["read-contacts"])[0].missing, ["read-other-contacts"])
    }

    func testDeferredRequirementSurvivesPartialGrantButNewRequirementsPrompt() {
        let prompt = model()
        prompt.offer(needs())
        prompt.deferUpgrade(prompt.presentation!)
        prompt.offer(needs(granted: ["read-contacts"]))
        XCTAssertNil(prompt.presentation)
        var expanded = requirement
        expanded.scopes.insert("new-permission")
        prompt.offer(PermissionUpgradePolicy.missing(provider: "provider", account: account, granted: [], requirements: [expanded]))
        XCTAssertNotNil(prompt.presentation)
    }

    func testDeferringOneAccountDoesNotSuppressAnother() {
        let prompt = model()
        prompt.offer(needs())
        prompt.deferUpgrade(prompt.presentation!)
        prompt.offer(PermissionUpgradePolicy.missing(provider: "provider", account: "team@plan.example", granted: [], requirements: [requirement]))
        XCTAssertEqual(prompt.presentation?.needs.first?.account, "team@plan.example")
    }

    func testFailedUpgradeRemainsRetryableAndSuccessDoesNotPromptAgain() async {
        let prompt = model(); prompt.offer(needs())
        await prompt.update(prompt.presentation!) { _ in .failed("Google sign-in timed out.") }
        XCTAssertEqual(prompt.presentation?.retry, true)
        XCTAssertEqual(prompt.presentation?.errorMessage, "Google sign-in timed out.")
        await prompt.update(prompt.presentation!) { _ in .updated }
        XCTAssertNil(prompt.presentation)
    }

    func testFailedUpgradeWithNilOrBlankErrorUsesNilFallbackMessage() async {
        let prompt = model(); prompt.offer(needs())
        await prompt.update(prompt.presentation!) { _ in .failed(nil) }
        XCTAssertEqual(prompt.presentation?.retry, true)
        XCTAssertNil(prompt.presentation?.errorMessage)
        await prompt.update(prompt.presentation!) { _ in .failed("   ") }
        XCTAssertEqual(prompt.presentation?.retry, true)
        XCTAssertNil(prompt.presentation?.errorMessage)
    }

    func testRetryPreservesErrorMessageAcrossOfferUpdates() async {
        let prompt = model(); prompt.offer(needs())
        await prompt.update(prompt.presentation!) { _ in .failed("Network unavailable") }
        prompt.offer(needs())
        XCTAssertEqual(prompt.presentation?.retry, true)
        XCTAssertEqual(prompt.presentation?.errorMessage, "Network unavailable")
    }

    func testCancelledUpgradeDefersWithoutClaimingNewGrants() async {
        let prompt = model(); prompt.offer(needs())
        await prompt.update(prompt.presentation!) { _ in .cancelled }
        prompt.offer(needs())
        XCTAssertNil(prompt.presentation)
    }

    func testUpdatingKeepsPresentationOpenAndBlocksDuplicateAttempts() async {
        let prompt = model(); prompt.offer(needs())
        let initial = prompt.presentation!
        var calls = 0
        var continuation: CheckedContinuation<PermissionUpgradeOutcome, Never>?
        let first = Task {
            await prompt.update(initial) { _ in
                calls += 1
                return await withCheckedContinuation { continuation = $0 }
            }
        }
        while continuation == nil { await Task.yield() }
        XCTAssertTrue(prompt.updating)
        XCTAssertNotNil(prompt.presentation)
        XCTAssertEqual(prompt.presentation?.id, initial.id)
        prompt.offer(needs())
        XCTAssertNotNil(prompt.presentation)
        await prompt.update(initial) { _ in calls += 1; return .updated }
        XCTAssertEqual(calls, 1)
        continuation?.resume(returning: .updated)
        await first.value
        XCTAssertFalse(prompt.updating)
        XCTAssertNil(prompt.presentation)
    }

    func testRemovedAccountIsNotReconnectedFromAStalePrompt() async {
        let prompt = model(); prompt.offer(needs())
        let presented = prompt.presentation!
        prompt.offer([])
        var called = false
        await prompt.update(presented) { _ in called = true; return .updated }
        XCTAssertFalse(called)
    }
}
