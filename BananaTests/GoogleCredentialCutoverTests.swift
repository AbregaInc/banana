import XCTest

final class GoogleCredentialCutoverTests: XCTestCase {
    func testCutoverPreservesIdentityAndOtherAccountsWhileRemovingOnlyMigratedCredential() {
        let original = [GoogleAccountCredential(email: "noor@plan.example", refreshToken: "native-noor", grantedScopes: ["calendar"]),
                        GoogleAccountCredential(email: "other@plan.example", refreshToken: "native-other", grantedScopes: ["calendar"])]
        let retired = GoogleAccountStore.retiringDirectAccess(original, email: "Noor@plan.example")
        XCTAssertEqual(retired[0].id, original[0].id)
        XCTAssertEqual(retired[0].refreshToken, "")
        XCTAssertEqual(retired[0].cloudOnly, true)
        XCTAssertEqual(retired[1], original[1])
        XCTAssertEqual(GoogleAccountStore.retiringDirectAccess(retired, email: "noor@plan.example"), retired)
    }
    func testExistingCredentialDocumentsRemainReadableAndUnmigrated() throws {
        let data = Data(#"{"email":"noor@plan.example","refreshToken":"existing","grantedScopes":["calendar"]}"#.utf8)
        let credential = try JSONDecoder().decode(GoogleAccountCredential.self, from: data)
        XCTAssertNil(credential.cloudOnly)
        XCTAssertEqual(credential.refreshToken, "existing")
    }
    func testDeviceDeclaresProviderProtocolWithoutChangingLegacyRequestShape() throws {
        var device = BananaService.Device(id: "test-device", platform: "iphone", push: nil, pushEnv: "production", bundle: "app.example")
        let before = BananaService.request(.device(device), host: "service.example", session: "session")
        let oldJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(before.httpBody)) as? [String: Any])
        XCTAssertNil(oldJSON["providerProtocol"])
        device.providerProtocol = 1
        let after = BananaService.request(.device(device), host: "service.example", session: "session")
        let newJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(after.httpBody)) as? [String: Any])
        XCTAssertEqual(newJSON["providerProtocol"] as? Int, 1)
    }
}

final class LinkedGoogleAccountsTests: XCTestCase {
    private let calendarScopes = GoogleScopes.Permission.calendar.scopes

    private func link(_ email: String, access: Bool = true, calendar: Bool = true) -> BananaService.Account.Google {
        let reads = access && calendar
        return .init(email: email, status: access ? "ok" : "refused", watching: 0, access: access,
                     capabilities: GoogleAccountCapabilities(calendarRead: reads, calendarWrite: reads, calendarList: reads,
                                                             mailRead: false, mailModify: false, mailSend: false),
                     permissionScopes: ["calendar": calendar ? calendarScopes : []])
    }

    private func account(_ links: [BananaService.Account.Google]) -> BananaService.Account {
        .init(id: "acc", google: links, devices: 2)
    }

    func testOneSignInBringsEveryCalendarAccountTheServiceHolds() {
        let linked = LinkedGoogleAccounts.credentials(from: account([link("noor@plan.example"), link("Work@plan.example")]),
                                                      calendarThroughService: true)
        XCTAssertEqual(linked.map(\.id), ["noor@plan.example", "work@plan.example"])
        XCTAssertTrue(linked.allSatisfy { $0.cloudOnly == true && !$0.hasLocalRefreshToken })
        let held = [GoogleAccountCredential(email: "noor@plan.example", refreshToken: "native", grantedScopes: calendarScopes)]
        let joined = LinkedGoogleAccounts.joined(held: held, linked: linked)
        XCTAssertEqual(joined.map(\.id), ["noor@plan.example", "work@plan.example"])
        XCTAssertEqual(joined[0], held[0], "the device's own sign-in is kept")
    }

    func testAnAccountWhoseAccessLapsedIsListedSoItCanSignInAgain() {
        let answer = account([link("noor@plan.example", access: false)])
        let linked = LinkedGoogleAccounts.credentials(from: answer, calendarThroughService: true)
        XCTAssertEqual(linked.map(\.id), ["noor@plan.example"])
        XCTAssertEqual(BananaService.accountsToSignInAgain(connected: linked.map(\.id), account: answer), ["noor@plan.example"])
    }

    func testAccountsTheServiceCannotReadCalendarsForAreNotListed() {
        XCTAssertTrue(LinkedGoogleAccounts.credentials(from: account([link("noor@plan.example", calendar: false)]),
                                                       calendarThroughService: true).isEmpty)
        XCTAssertTrue(LinkedGoogleAccounts.credentials(from: account([link("noor@plan.example")]), calendarThroughService: false).isEmpty)
        XCTAssertTrue(LinkedGoogleAccounts.credentials(from: nil, calendarThroughService: true).isEmpty)
    }
}

final class SettingsAdoptionTests: XCTestCase {
    private let edited = Date(timeIntervalSince1970: 1_760_000_000)

    func testADeviceNobodyHasEditedTakesTheAccountsSettings() {
        XCTAssertTrue(SettingsAdoption.takes(edited, over: .distantPast, fromAccount: true))
        XCTAssertTrue(SettingsAdoption.takes(.distantPast, over: .distantPast, fromAccount: true))
    }

    func testAnUneditedDeviceNeverReplacesAnEditedOne() {
        XCTAssertFalse(SettingsAdoption.takes(.distantPast, over: edited, fromAccount: true))
        XCTAssertFalse(SettingsAdoption.takes(.distantPast, over: .distantPast, fromAccount: false))
    }

    func testTheLaterEditWins() {
        XCTAssertTrue(SettingsAdoption.takes(edited.addingTimeInterval(1), over: edited, fromAccount: false))
        XCTAssertFalse(SettingsAdoption.takes(edited, over: edited.addingTimeInterval(1), fromAccount: true))
    }

    func testAnAnswerGivenSignedOutCarriesNoEditTime() {
        XCTAssertFalse(SettingsAdoption.dates(answerSignedIn: false, over: .distantPast))
        XCTAssertTrue(SettingsAdoption.dates(answerSignedIn: true, over: .distantPast))
        XCTAssertTrue(SettingsAdoption.dates(answerSignedIn: false, over: edited))
    }
}
