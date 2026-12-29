import XCTest

final class AppVariantTests: XCTestCase {
    func testTheTwoNeverShareANameOutsideTheirOwnStorage() {
        XCTAssertNotEqual(AppVariant.beta.peerServiceType, AppVariant.production.peerServiceType)
        XCTAssertNotEqual(AppVariant.beta.googleKeychainService, AppVariant.production.googleKeychainService)
        XCTAssertNotEqual(CalendarWriteBackVariant.beta.markerScheme, CalendarWriteBackVariant.production.markerScheme)
    }

    func testStableKeepsTheNamesItHasAlwaysUsed() {
        XCTAssertEqual(AppVariant.production.peerServiceType, "banana-audio")
        XCTAssertEqual(AppVariant.production.googleKeychainService, "com.boris.banana.google-accounts")
    }

    func testTheMacCarriesSettingsOverFromTheIdItUsedBefore() {
        XCTAssertEqual(AppVariant.legacyMacBundleID("com.boris.banana"), "com.boris.banana.mac")
        XCTAssertEqual(AppVariant.legacyMacBundleID("com.boris.banana.beta"), "com.boris.banana.mac.beta")
        XCTAssertNil(AppVariant.legacyMacBundleID(nil))
        XCTAssertNil(AppVariant.legacyMacBundleID(""))
    }

    func testAPeerServiceNameIsOneMultipeerAccepts() {
        for variant in [AppVariant.production, .beta] {
            let name = variant.peerServiceType
            XCTAssertTrue((1...15).contains(name.count), name)
            XCTAssertTrue(name.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "-" }, name)
        }
    }

    func testBetaAndStableMayChangeAllReminderLists() {
        XCTAssertNil(AppVariant.beta.fencedRemindersList)
        XCTAssertNil(AppVariant.production.fencedRemindersList)
        XCTAssertTrue(AppVariant.beta.mayChangeReminder(inListTitled: "Banana Beta"))
        XCTAssertTrue(AppVariant.beta.mayChangeReminder(inListTitled: "Reminders"))
        XCTAssertTrue(AppVariant.beta.mayChangeReminder(inListTitled: nil))
        XCTAssertTrue(AppVariant.production.mayChangeReminder(inListTitled: "Reminders"))
        XCTAssertTrue(AppVariant.production.mayChangeReminder(inListTitled: nil))
    }

    func testBetaHealthWritingRequiresFitnessAccess() {
        XCTAssertFalse(AppVariant.beta.permitsHealthWrite(granted: false))
        XCTAssertTrue(AppVariant.beta.permitsHealthWrite(granted: true))
        XCTAssertTrue(AppVariant.production.mayWriteHealth)
    }

    func testThisBuildIsStable() {
        XCTAssertEqual(AppVariant.current, .production)
    }

    func testBetaIsBuiltWithNothingOfStables() throws {
        let project = try Self.text("project.yml")
        let betas = ["BananaBeta": "Banana/BananaBeta.entitlements",
                     "BananaMacBeta": "BananaMac/BananaMacBeta.entitlements",
                     "BananaMacBetaDirect": "BananaMac/BananaMacBetaDirect.entitlements"]
        for (name, entitlementPath) in betas.sorted(by: { $0.key < $1.key }) {
            let target = try XCTUnwrap(Self.target(name, in: project), name)
            XCTAssertTrue(target.contains("BANANA_BETA"), name)
            XCTAssertTrue(target.contains("CODE_SIGN_ENTITLEMENTS: \(entitlementPath)"), name)
            let entitlementData = Data(try Self.text(entitlementPath).utf8)
            let entitlements = try XCTUnwrap(PropertyListSerialization.propertyList(from: entitlementData, format: nil) as? [String: Any])
            XCTAssertEqual(entitlements["com.apple.developer.icloud-container-identifiers"] as? [String], ["$(BANANA_ICLOUD_CONTAINER_BETA)"], name)
            XCTAssertEqual(entitlements["com.apple.developer.ubiquity-container-identifiers"] as? [String], ["$(BANANA_ICLOUD_CONTAINER_BETA)"], name)
            XCTAssertFalse(target.contains("$(BANANA_ICLOUD_CONTAINER)"), "\(name) is entitled to Stable's iCloud")
            XCTAssertFalse(target.contains("_banana-audio._tcp"), "\(name) announces Stable's network service")
            XCTAssertTrue(target.contains("_$(BANANA_PEER_SERVICE)._tcp"), name)
            XCTAssertTrue(target.contains("BANANA_PEER_SERVICE: banana-beta"), name)
            XCTAssertFalse(target.contains("$(BANANA_GOOGLE_CLIENT)"), "\(name) signs in with Stable's Google client")
        }
        for name in ["Banana", "BananaMac"] {
            let target = try XCTUnwrap(Self.target(name, in: project), name)
            XCTAssertFalse(target.contains("BANANA_BETA"), name)
            XCTAssertFalse(target.contains("banana.beta"), "\(name) names something of Beta's")
            XCTAssertTrue(target.contains("_banana-audio._tcp"), name)
        }
    }

    func testOnlyTheDirectPhoneBuildIsCalledNext() throws {
        let project = try Self.text("project.yml")
        let beta = try XCTUnwrap(Self.block("BananaBeta", in: project))
        let parts = beta.components(separatedBy: "        TestFlight:\n")
        XCTAssertEqual(parts.count, 2)
        let direct = try XCTUnwrap(parts.first), testFlight = try XCTUnwrap(parts.last)
        XCTAssertTrue(direct.contains("BANANA_BETA_DISPLAY_NAME: Banana Next"))
        XCTAssertTrue(direct.contains("ASSETCATALOG_COMPILER_APPICON_NAME: AppIconNext"))
        XCTAssertFalse(testFlight.contains("Next"))
        for name in ["Banana", "BananaMac", "BananaMacBeta", "BananaMacBetaDirect"] {
            XCTAssertFalse(try XCTUnwrap(Self.target(name, in: project), name).contains("Banana Next"), name)
        }
    }

    func testPermissionQuestionsNameTheInstalledApp() throws {
        let data = Data(try Self.text("Banana/InfoBeta.plist").utf8)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let reasons = plist.filter { $0.key.hasSuffix("UsageDescription") }
        XCTAssertFalse(reasons.isEmpty)
        for (key, reason) in reasons {
            XCTAssertTrue(try XCTUnwrap(reason as? String).hasPrefix("$(BANANA_BETA_DISPLAY_NAME) "), key)
        }
    }

    func testThePlistsOnDiskMatch() throws {
        for path in ["Banana/InfoBeta.plist", "BananaMac/InfoBeta.plist", "BananaMac/InfoBetaDirect.plist"] {
            let plist = try Self.text(path)
            XCTAssertTrue(plist.contains("_$(BANANA_PEER_SERVICE)._tcp"), path)
            XCTAssertFalse(plist.contains("_banana-audio._tcp"), path)
        }
        for path in ["Banana/BananaBeta.entitlements", "BananaMac/BananaMacBeta.entitlements", "BananaMac/BananaMacBetaDirect.entitlements"] {
            XCTAssertFalse(try Self.text(path).contains("<string>$(BANANA_ICLOUD_CONTAINER)</string>"), path)
        }
    }

    private static func text(_ path: String) throws -> String {
        let root = SourceTree.root
        return try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    private static func target(_ name: String, in project: String) -> String? {
        guard var built = block(name, in: project) else { return nil }
        var pending = templates(in: built), seen: Set<String> = [name]
        while let template = pending.first {
            pending.removeFirst()
            guard seen.insert(template).inserted, let body = block(template, in: project) else { continue }
            built += "\n" + body
            pending += templates(in: body)
        }
        return built
    }

    private static func templates(in block: String) -> [String] {
        block.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("templates:") }
            .flatMap { $0.dropFirst("templates:".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " []"))
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            .filter { !$0.isEmpty }
    }

    private static func block(_ name: String, in project: String) -> String? {
        let lines = project.components(separatedBy: "\n")
        guard let start = lines.lastIndex(of: "  \(name):") else { return nil }
        let rest = lines[(start + 1)...]
        let end = rest.firstIndex { $0.hasPrefix("  ") && !$0.hasPrefix("   ") && !$0.hasPrefix("  #") && $0.hasSuffix(":") } ?? lines.endIndex
        return lines[start..<end].filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: "\n")
    }
}
