import Combine
import XCTest

final class BananaServiceTests: XCTestCase {
    private let device = BananaService.Device(id: "6F1C2E0A-0000-4000-8000-000000000001", platform: "iphone",
                                              push: nil, pushEnv: "development", bundle: "com.boris.banana")

    private func json(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testOnlyRequestsReceivingAnAccountSummaryAdvertiseCloudCalendar() {
        let calls: [BananaService.Call] = [.signIn(code: "code", device: device), .identity(idToken: "token", device: device), .account]
        for call in calls {
            let request = BananaService.request(call, host: "service.example", session: nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Banana-Calendar-Transport"), "cloud")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        let unrelated = BananaService.request(.linkKey, host: "service.example", session: "session")
        XCTAssertNil(unrelated.value(forHTTPHeaderField: "X-Banana-Calendar-Transport"))
    }

    func testSigningInSendsTheCodeAndThisDeviceWithoutASessionUntilThereIsOne() throws {
        let request = BananaService.request(.signIn(code: "4/0Abc", device: device), host: "service.example", session: nil)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://service.example/v1/google")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try json(request)
        XCTAssertEqual(body["code"] as? String, "4/0Abc")
        let sent = try XCTUnwrap(body["device"] as? [String: Any])
        XCTAssertEqual(sent["id"] as? String, device.id)
        XCTAssertEqual(sent["platform"] as? String, "iphone")
        XCTAssertTrue(sent["push"] is NSNull, "no push token yet is said as null")
        XCTAssertEqual(sent["pushEnv"] as? String, "development")
    }

    func testTheMacHostsTheDesktopRelayOnTheConfiguredServiceHost() throws {
        let request = try XCTUnwrap(BananaService.desktopRelayRequest(host: "service.example", session: "abc",
                                                                      link: "link-1", hostChallenge: "n0nce"))
        XCTAssertEqual(request.url?.absoluteString, "wss://service.example/v1/desktop/link-1/host?nonce=n0nce")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
    }

    func testAPhoneJoinsTheDesktopRelayWithoutANonce() throws {
        let request = try XCTUnwrap(BananaService.desktopRelayRequest(host: "service.example", session: "abc",
                                                                      link: "link-1", hostChallenge: nil))
        XCTAssertEqual(request.url?.absoluteString, "wss://service.example/v1/desktop/link-1/client")
    }

    func testTheDesktopRelayReachesTheSameServiceAsEveryOtherCall() throws {
        let call = BananaService.request(.account, host: "service.example", session: "abc")
        let relay = try XCTUnwrap(BananaService.desktopRelayRequest(host: "service.example", session: "abc",
                                                                    link: "link-1", hostChallenge: nil))
        XCTAssertEqual(relay.url?.host, call.url?.host)
        XCTAssertEqual(call.url?.scheme, "https")
        XCTAssertEqual(relay.url?.scheme, "wss")
    }

    #if DEBUG
    func testALocalServiceRelaysOverPlainWebSockets() throws {
        let request = try XCTUnwrap(BananaService.desktopRelayRequest(host: "http://127.0.0.1:8787", session: "abc",
                                                                      link: "link-1", hostChallenge: nil))
        XCTAssertEqual(request.url?.absoluteString, "ws://127.0.0.1:8787/v1/desktop/link-1/client")
    }
    #endif

    func testSignedInCallsCarryTheSession() throws {
        let request = BananaService.request(.account, host: "service.example", session: "abc")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
        XCTAssertNil(request.httpBody)
    }

    func testADeviceIsPutAtItsOwnAddress() throws {
        var withPush = device
        withPush.push = "a1b2"
        let request = BananaService.request(.device(withPush), host: "service.example", session: "abc")
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/v1/devices/\(device.id)")
        let body = try json(request)
        XCTAssertNil(body["id"], "the id is the address, not the body")
        XCTAssertEqual(body["push"] as? String, "a1b2")
    }

    func testADeviceSaysWhatItTakesPushesAboutAtEveryRegistration() throws {
        for (capabilities, expected) in [(["mail"], ["mail"]), ([String](), [String]())] {
            var reporting = device
            reporting.capabilities = capabilities
            let put = try json(BananaService.request(.device(reporting), host: "service.example", session: "abc"))
            XCTAssertEqual(put["capabilities"] as? [String], expected)
            let signIn = try json(BananaService.request(.signIn(code: "c", device: reporting), host: "service.example", session: nil))
            XCTAssertEqual((signIn["device"] as? [String: Any])?["capabilities"] as? [String], expected)
            let identity = try json(BananaService.request(.identity(idToken: "t", device: reporting), host: "service.example", session: nil))
            XCTAssertEqual((identity["device"] as? [String: Any])?["capabilities"] as? [String], expected)
        }
    }

    func testMailIsReportedOnlyWhileTheEmailModuleIsOn() {
        XCTAssertTrue(AppModule.email.isAvailable)
        XCTAssertEqual(BananaService.deviceCapabilities(modules: .everything), ["mail", "mailAlerts"])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: .everything, mailAlerts: false), ["mail"])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: .only(["email", "notes"])), ["mail", "mailAlerts"])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: .only(["notes"])), [])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: .only([])), [])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: ModuleChoice.everything.resolved(emailAvailable: true, emailVisible: false)), [])
        XCTAssertEqual(BananaService.deviceCapabilities(modules: ModuleChoice.planOnly.resolved(emailAvailable: true, emailVisible: true)), ["mail", "mailAlerts"])
    }

    func testGoogleAccountsAreNamedByLowercasedEmail() throws {
        let open = BananaService.request(.openChannel(email: "Noor@Example.com", calendarID: "a"),
                                         host: "service.example", session: "abc")
        XCTAssertEqual(open.httpMethod, "POST")
        XCTAssertEqual(open.url?.path, "/v1/google/channels")
        XCTAssertEqual(try json(open)["email"] as? String, "noor@example.com")
        XCTAssertEqual(try json(open)["calendarId"] as? String, "a")
        let unlink = BananaService.request(.unlink(email: "Noor@Example.com"), host: "service.example", session: "abc")
        XCTAssertEqual(unlink.httpMethod, "DELETE")
        XCTAssertEqual(try json(unlink)["email"] as? String, "noor@example.com")
    }

    func testSigningInByIdentitySendsGoogleIdentityTokenAndTheDevice() throws {
        let request = BananaService.request(.identity(idToken: "eyJ.x.y", device: device), host: "service.example", session: nil)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/google/identity")
        let body = try json(request)
        XCTAssertEqual(body["idToken"] as? String, "eyJ.x.y")
        XCTAssertEqual((body["device"] as? [String: Any])?["id"] as? String, device.id)
    }

    func testTheDeviceCarriesThisInstallsSecretWhenItHasOne() throws {
        var withSecret = device
        withSecret.secret = String(repeating: "s", count: 43)
        let signIn = try json(BananaService.request(.identity(idToken: "eyJ.x.y", device: withSecret), host: "service.example", session: nil))
        XCTAssertEqual((signIn["device"] as? [String: Any])?["secret"] as? String, withSecret.secret)
        let put = try json(BananaService.request(.device(withSecret), host: "service.example", session: "abc"))
        XCTAssertEqual(put["secret"] as? String, withSecret.secret)
        let without = try json(BananaService.request(.device(device), host: "service.example", session: "abc"))
        XCTAssertNil(without["secret"])
    }

    func testAnEndedSessionIsToldApartFromADeletedAccount() {
        XCTAssertTrue(BananaService.reproves(in: Data(#"{"error":"signed_out","reprove":true}"#.utf8)))
        XCTAssertFalse(BananaService.reproves(in: Data(#"{"error":"signed_out"}"#.utf8)))
        XCTAssertFalse(BananaService.reproves(in: Data()))
        XCTAssertTrue(BananaService.wasDeleted(in: Data(#"{"error":"signed_out","deleted":true}"#.utf8)))
        XCTAssertFalse(BananaService.wasDeleted(in: Data(#"{"error":"signed_out","reprove":true}"#.utf8)))
    }

    func testAWatchIsConfirmedWithGooglesAnswerInMilliseconds() throws {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let request = BananaService.request(.confirmChannel(id: "c1", resourceID: "r1", expiration: when),
                                            host: "service.example", session: "abc")
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/v1/google/channels/c1")
        XCTAssertEqual(try json(request)["resourceId"] as? String, "r1")
        XCTAssertEqual(try json(request)["expiration"] as? Int, 1_800_000_000_000)
        XCTAssertEqual(BananaService.request(.closeChannel(id: "c1"), host: "service.example", session: "abc").httpMethod, "DELETE")
    }

    func testCalendarWatchChangesSkipTheStartupEchoAndRepeatedReloadsButPreserveRecovery() throws {
        let calendars = CurrentValueSubject<[GoogleCalendar], Never>([])
        let accounts = CurrentValueSubject<[GoogleAccountCredential], Never>([])
        let unreadable = CurrentValueSubject<Set<String>, Never>([])
        let excluded = CurrentValueSubject<Set<String>, Never>([])
        var passes = 0
        let watch = BananaService.calendarWatchChanges(calendars: calendars, accounts: accounts,
                                                       unreadable: unreadable, excluded: excluded)
            .sink { passes += 1 }
        defer { watch.cancel() }
        XCTAssertEqual(passes, 0)
        let email = "noor@plan.example"
        let account = GoogleAccountCredential(email: email, refreshToken: "", grantedScopes: [], cloudOnly: true)
        accounts.send([account])
        XCTAssertEqual(passes, 1, "an account arriving during startup needs another pass")
        var calendar = try JSONDecoder().decode(GoogleCalendar.self, from: Data(#"{"id":"work"}"#.utf8))
        calendar.accountEmail = email
        calendars.send([calendar])
        XCTAssertEqual(passes, 2)
        for _ in 0..<6 {
            accounts.send([account])
            unreadable.send([])
            calendars.send([calendar])
            excluded.send([])
        }
        XCTAssertEqual(passes, 2, "six unchanged calendar reloads add no requests")
        unreadable.send([email])
        calendars.send([calendar])
        unreadable.send([])
        XCTAssertEqual(passes, 4, "readability can return without a list change")
        excluded.send(["work"])
        excluded.send([])
        accounts.send([])
        XCTAssertEqual(passes, 7)
    }

    func testEveryWantedCalendarGetsOneWatchThatOutlastsTheDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ms = { (days: Double) in (now.timeIntervalSince1970 + days * 86_400) * 1000 }
        func ch(_ id: String, _ email: String, _ cal: String, _ days: Double?, status: String = "live") -> BananaService.Channel {
            .init(id: id, email: email, calendarId: cal, resourceId: status == "live" ? "r-\(id)" : nil, status: status,
                  expiresAt: days.map(ms))
        }
        let channels = [
            ch("fresh", "a@x.com", "primary", 5),
            ch("spare", "a@x.com", "primary", 3),
            ch("ending", "a@x.com", "family", 0.5),
            ch("gone", "a@x.com", "old", 5),
            ch("mid", "b@x.com", "work", nil, status: "pending"),
        ]
        let plan = BananaService.watchPlan(wanted: ["a@x.com": ["family", "primary"], "b@x.com": ["work"]],
                                           channels: channels, now: now)
        XCTAssertEqual(plan.open.map { "\($0.email)/\($0.calendarID)" }, ["a@x.com/family", "b@x.com/work"])
        XCTAssertEqual(Set(plan.close.map(\.id)), ["spare", "gone"])
        XCTAssertEqual(plan.replaced["a@x.com\nfamily"]?.map(\.id), ["ending"], "closed only once its new watch is open")
        let renewal = BananaService.watchPlan(wanted: ["a@x.com": ["primary"]], channels: channels,
                                              now: now.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(renewal.open.map(\.calendarID), ["primary"])
        XCTAssertEqual(Set(renewal.replaced["a@x.com\nprimary"]?.map(\.id) ?? []), ["fresh", "spare"])
    }

    func testOnlyGoogleAccountsNotYetInTheBananaAccountAreLinked() {
        XCTAssertEqual(BananaService.accountsToLink(connected: ["a@x.com", "B@x.com", "c@x.com"],
                                                    linked: ["b@x.com"], signedIn: true), ["a@x.com", "c@x.com"])
        XCTAssertEqual(BananaService.accountsToLink(connected: ["a@x.com"], linked: ["a@x.com"], signedIn: true), [])
        XCTAssertEqual(BananaService.accountsToLink(connected: ["a@x.com"], linked: ["a@x.com"], signedIn: false), ["a@x.com"],
                       "signed out, the first account signs in whatever the stale description says")
    }

    func testAccountsTheServiceHasNoAccessForAreToSignInAgain() throws {
        let account = BananaService.Account(id: "acc", google: [
            .init(email: "A@x.com", status: "ok", watching: 3, access: false),
            .init(email: "b@x.com", status: "ok", watching: 1, access: true),
            .init(email: "c@x.com", status: "refused", watching: 0, access: false),
            .init(email: "gone@x.com", status: "ok", watching: 0, access: false),
        ], devices: 1)
        XCTAssertEqual(BananaService.accountsToSignInAgain(connected: ["a@x.com", "b@x.com", "c@x.com"], account: account),
                       ["a@x.com", "c@x.com"])
        XCTAssertEqual(BananaService.accountsToSignInAgain(connected: ["a@x.com"], account: nil), [])
        let old = try JSONDecoder().decode(BananaService.Account.self,
                                           from: Data(#"{"id":"acc","google":[{"email":"a@x.com","status":"ok","watching":2}],"devices":1}"#.utf8))
        XCTAssertNil(old.google[0].access)
        XCTAssertEqual(BananaService.accountsToSignInAgain(connected: ["a@x.com"], account: old), [])
    }

    func testChangesAreInstantOnlyWithAPushTokenRegisteredAndALiveWatch() {
        let watching = BananaService.Account(id: "acc", google: [.init(email: "a@x.com", status: "ok", watching: 3)], devices: 2)
        let none = BananaService.Account(id: "acc", google: [.init(email: "a@x.com", status: "ok", watching: 0)], devices: 2)
        let refused = BananaService.Account(id: "acc", google: [.init(email: "a@x.com", status: "refused", watching: 3)], devices: 2)
        XCTAssertTrue(BananaService.updatesAreInstant(pushRegistered: true, account: watching))
        XCTAssertFalse(BananaService.updatesAreInstant(pushRegistered: false, account: watching), "no push token with the service")
        XCTAssertFalse(BananaService.updatesAreInstant(pushRegistered: true, account: none), "nothing watched at Google")
        XCTAssertFalse(BananaService.updatesAreInstant(pushRegistered: true, account: refused))
        XCTAssertFalse(BananaService.updatesAreInstant(pushRegistered: true, account: nil))
    }

    func testEventAlertCallsAndTheClearPush() throws {
        let held = BananaService.request(.heldAlerts(device: "dev-1", report: .init(ids: ["c|e|5", "c|e|0"], calendars: ["c"], quiet: [])),
                                         host: "h", session: "s")
        XCTAssertEqual([held.httpMethod, held.url?.path], ["PUT", "/v1/alerts/held"])
        XCTAssertEqual(try json(held)["ids"] as? [String], ["c|e|0", "c|e|5"])
        let clear = BananaService.request(.clearAlert(id: "c|e|5", device: "dev-1"), host: "h", session: "s")
        XCTAssertEqual([clear.httpMethod, clear.url?.path], ["POST", "/v1/alerts/clear"])
        XCTAssertEqual(try json(clear)["id"] as? String, "c|e|5")
        let settings = BananaService.request(.alertSettings(leads: [5, 0], timeZone: "America/New_York"), host: "h", session: "s")
        XCTAssertEqual(settings.url?.path, "/v1/account/alerts")
        XCTAssertEqual(try json(settings)["leads"] as? [Int], [5, 0])
        XCTAssertEqual(BananaService.alertClearID(["aps": ["content-available": 1], "b": ["k": "alert-clear", "id": "c|e|5"]]), "c|e|5")
        XCTAssertNil(BananaService.alertClearID(["b": ["k": "calendar"]]))
        XCTAssertFalse(BananaService.isCalendarPush(["b": ["k": "alert-clear", "id": "x"]]))
    }

    func testALocalAlertsIdIsTheOneTheServiceUses() {
        let infoID = GoogleCalendarIDs.eventInfoID(calendarID: "ann@example.com", eventID: "abc123")
        XCTAssertEqual(BananaService.alertID(planItemID: "\(infoID)#5"), "ann@example.com|abc123|5")
        XCTAssertEqual(BananaService.alertID(planItemID: "\(infoID)#now"), "ann@example.com|abc123|now")
        XCTAssertEqual(BananaService.alertRoute(of: "ann@example.com|abc123|5")?.eventID, "abc123")
        XCTAssertNil(BananaService.alertRoute(of: "ann@example.com|abc123"))
        XCTAssertEqual(BananaService.alertID(planItemID: "ek:1#5"), "ek:1#5")
    }

    func testDeletingSendsAFreshSignInsCode() throws {
        let request = BananaService.request(.deleteAccount(code: "4/0Fresh"), host: "service.example", session: "abc")
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/v1/account")
        XCTAssertEqual(try json(request)["code"] as? String, "4/0Fresh")
    }

    func testUsageGoesAsItIs() {
        let batch = Data(#"{"platform":"mac"}"#.utf8)
        let request = BananaService.request(.usage(batch), host: "service.example", session: nil)
        XCTAssertEqual(request.url?.path, "/v1/usage")
        XCTAssertEqual(request.httpBody, batch)
    }

    func testTheAccountAndAnswersRead() throws {
        let answer = try JSONDecoder().decode(BananaService.SignInAnswer.self, from: Data(#"""
        {"session":"s1","account":{"id":"acc","google":[{"email":"a@example.com","status":"ok","watching":3}],"devices":2}}
        """#.utf8))
        XCTAssertEqual(answer.session, "s1")
        XCTAssertEqual(answer.account.google, [.init(email: "a@example.com", status: "ok", watching: 3)])
        XCTAssertEqual(BananaService.failure(in: Data(#"{"error":"other_account"}"#.utf8)), "other_account")
        XCTAssertNil(BananaService.failure(in: Data()))
    }

    func testOnlyTheServicesCalendarPushIsOne() {
        XCTAssertTrue(BananaService.isCalendarPush(["aps": ["content-available": 1], "b": ["k": "calendar"]]))
        XCTAssertFalse(BananaService.isCalendarPush(["aps": ["content-available": 1], "ck": ["sid": "meals-zone-changes"]]))
        XCTAssertFalse(BananaService.isCalendarPush(["b": ["k": "mail"]]))
    }

    func testAPushTokenIsSentAsHex() {
        XCTAssertEqual(BananaService.hex(Data([0x00, 0xab, 0x10, 0xff])), "00ab10ff")
    }

    func testCalendarsToWatchArePerAccountLessTheOnesThatDontCount() {
        let lists = BananaService.watchLists(
            calendars: [("A@example.com", "work", false), ("a@example.com", "home", false), ("b@example.com", "holidays", false),
                        ("a@example.com", "work", false)],
            excluded: ["holidays"])
        XCTAssertEqual(lists, ["a@example.com": ["home", "work"]])
    }

    func testHiddenCalendarsAndOnesSetNotToCountByInfoIDAreNeitherWatchedNorRungFor() {
        let lists = BananaService.watchLists(
            calendars: [("a@example.com", "a@example.com", false), ("a@example.com", "launches@group", true),
                        ("a@example.com", "partner@example.com", false)],
            excluded: [GoogleCalendarIDs.calendarInfoID("partner@example.com")])
        XCTAssertEqual(lists, ["a@example.com": ["a@example.com"]])
    }

    func testADeviceWhoseCalendarListDidNotLoadKeepsRingingForTheCalendarsItLastRead() {
        let lastRead = ["home", "partner@example.com", "work"]
        XCTAssertEqual(BananaService.alertCalendars(read: ["work"], lastRead: lastRead, excluded: []), ["work"])
        XCTAssertEqual(BananaService.alertCalendars(read: nil, lastRead: lastRead, excluded: []), lastRead)
        XCTAssertEqual(BananaService.alertCalendars(read: nil, lastRead: lastRead,
                                                    excluded: ["home", GoogleCalendarIDs.calendarInfoID("partner@example.com")]),
                       ["work"])
        XCTAssertNil(BananaService.alertCalendars(read: nil, lastRead: nil, excluded: []))
        XCTAssertEqual(BananaService.alertCalendars(read: [], lastRead: lastRead, excluded: []), [])
    }

    func testTheHeldReportSaysWhatTheDeviceRingsForAndSkips() throws {
        let report = BananaService.HeldReport(ids: ["c|e|5", "c|e|5", "c|e|0"], calendars: ["c", "b"], quiet: ["c|skipped"])
        let request = BananaService.request(.heldAlerts(device: "d1", report: report), host: "h", session: "s")
        let body = try json(request)
        XCTAssertEqual(body["ids"] as? [String], ["c|e|0", "c|e|5"])
        XCTAssertEqual(body["calendars"] as? [String], ["b", "c"])
        XCTAssertEqual(body["quiet"] as? [String], ["c|skipped"])
        let partial = BananaService.request(.heldAlerts(device: "d1", report: .init(ids: [], calendars: nil, quiet: [])), host: "h", session: "s")
        XCTAssertNil(try json(partial)["calendars"])
        XCTAssertEqual(BananaService.alertEvent(infoID: GoogleCalendarIDs.eventInfoID(calendarID: "c@x", eventID: "e_1")), "c@x|e_1")
        XCTAssertNil(BananaService.alertEvent(infoID: "reminder:123"))
    }

    func testTheServerClientIdIsWholeWhicheverFormTheSettingHolds() {
        XCTAssertEqual(BananaService.fullClientID("123-abc"), "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(BananaService.fullClientID("123-abc.apps.googleusercontent.com"), "123-abc.apps.googleusercontent.com")
    }

    func testNothingIsConfiguredFromAnEmptyOrUnfilledSetting() {
        let bundle = Bundle(for: Self.self)
        XCTAssertNil(BananaService.configured("NoSuchKey", in: bundle))
    }

    func testDeviceRegistrationIsSentOnlyWhenSomethingChangedOrADayPassed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(BananaService.registrationDue(device, session: "s1", last: nil, now: now), "never told")
        let told = (device: device, session: "s1", at: now)
        XCTAssertFalse(BananaService.registrationDue(device, session: "s1", last: told, now: now.addingTimeInterval(5)),
                       "the same description a moment later")
        var withPush = device
        withPush.push = "abcd"
        XCTAssertTrue(BananaService.registrationDue(withPush, session: "s1", last: told, now: now.addingTimeInterval(5)),
                      "a push token arrived")
        XCTAssertTrue(BananaService.registrationDue(device, session: "s2", last: told, now: now.addingTimeInterval(5)),
                      "signed in again")
        XCTAssertTrue(BananaService.registrationDue(device, session: "s1", last: told,
                                                    now: now.addingTimeInterval(BananaService.registrationLasts)),
                      "a day later, well inside the service's 30 days")
    }

    func testARefusedSessionEndsOnlyItselfNeverAnotherStoredSignIn() {
        XCTAssertEqual(BananaService.afterRefusal(refused: "old", stored: "current"), .use("current"),
                       "another build or device holds a newer session: it stays and is used")
        XCTAssertEqual(BananaService.afterRefusal(refused: "current", stored: "current"), .signOut)
        XCTAssertEqual(BananaService.afterRefusal(refused: "current", stored: nil), .signOut)
        XCTAssertEqual(BananaService.afterRefusal(refused: "current", stored: ""), .signOut)
    }

    func testAnIncompleteReadStatesEachProblemOnceWithTheCalendarsItAffects() {
        let signedOut = "Signed out of Banana. Reconnect an account to sign in."
        XCTAssertEqual(CalendarReadProblems.summary([("Work", signedOut), ("Family", signedOut), ("Fitness", signedOut)], calendars: 3),
                       [signedOut], "every calendar: the message alone")
        XCTAssertEqual(CalendarReadProblems.summary([("Work", "Not found"), ("Family", signedOut), ("Fitness", signedOut)], calendars: 5),
                       ["Not found (Work)", signedOut + " (Family, Fitness)"])
    }

    @MainActor
    func testConcurrentDeviceRegistrationsShareOneInFlightRequestWithoutRecursing() async {
        let registrar = BananaService.DeviceRegistrar()
        var firstDevice = device
        firstDevice.push = "token-1"
        var continuations: [CheckedContinuation<BananaService.Registration, Never>] = []
        var sendStarted: CheckedContinuation<Void, Never>?
        var sent: [BananaService.Device] = []
        var registered: [BananaService.Device] = []

        let first = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", firstDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return await withCheckedContinuation { continuation in
                        continuations.append(continuation)
                        sendStarted?.resume()
                        sendStarted = nil
                    }
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        if continuations.isEmpty {
            await withCheckedContinuation { sendStarted = $0 }
        }
        XCTAssertEqual(sent.count, 1)

        let waiter = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", firstDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return .registered
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        await Task.yield()

        continuations.removeFirst().resume(returning: .registered)
        await first.value
        await waiter.value

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(registered, [firstDevice])
    }

    @MainActor
    func testDeviceChangeMidFlightTriggersFollowUpRegistrationAfterInFlightCompletes() async {
        let registrar = BananaService.DeviceRegistrar()
        var currentDevice = device
        var continuations: [CheckedContinuation<BananaService.Registration, Never>] = []
        var sendStarted: CheckedContinuation<Void, Never>?
        var sent: [BananaService.Device] = []
        var registered: [BananaService.Device] = []

        let first = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", currentDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return await withCheckedContinuation { continuation in
                        continuations.append(continuation)
                        sendStarted?.resume()
                        sendStarted = nil
                    }
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        if continuations.isEmpty {
            await withCheckedContinuation { sendStarted = $0 }
        }

        currentDevice.push = "abcd"
        let waiter = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", currentDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return .registered
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        await Task.yield()

        continuations.removeFirst().resume(returning: .registered)
        await first.value
        await waiter.value

        XCTAssertEqual(sent.map(\.push), [nil, "abcd"])
        XCTAssertEqual(registered.map(\.push), [nil, "abcd"])
    }

    @MainActor
    func testManyConcurrentDeviceRegistrationsCompleteWithOneRequest() async {
        let registrar = BananaService.DeviceRegistrar()
        var continuations: [CheckedContinuation<BananaService.Registration, Never>] = []
        var sendStarted: CheckedContinuation<Void, Never>?
        var sent: [BananaService.Device] = []
        var registered: [BananaService.Device] = []

        let first = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", self.device) },
                send: { candidate in
                    sent.append(candidate)
                    return await withCheckedContinuation { continuation in
                        continuations.append(continuation)
                        sendStarted?.resume()
                        sendStarted = nil
                    }
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        if continuations.isEmpty {
            await withCheckedContinuation { sendStarted = $0 }
        }

        let waiters = (0..<10).map { _ in
            Task { @MainActor in
                await registrar.registerIfDue(
                    current: { ("s1", self.device) },
                    send: { candidate in
                        sent.append(candidate)
                        return .registered
                    },
                    renew: {},
                onRegistered: { registered.append($0) }
                )
            }
        }
        await Task.yield()

        continuations.removeFirst().resume(returning: .registered)
        await first.value
        for waiter in waiters { await waiter.value }

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(registered.count, 1)
    }

    @MainActor
    func testSignOutMidFlightIgnoresLateRegistrationSuccess() async {
        let registrar = BananaService.DeviceRegistrar()
        var signedIn = true
        var continuations: [CheckedContinuation<BananaService.Registration, Never>] = []
        var sendStarted: CheckedContinuation<Void, Never>?
        var sent: [BananaService.Device] = []
        var registered: [BananaService.Device] = []

        let first = Task { @MainActor in
            await registrar.registerIfDue(
                current: { signedIn ? ("s1", self.device) : nil },
                send: { candidate in
                    sent.append(candidate)
                    return await withCheckedContinuation { continuation in
                        continuations.append(continuation)
                        sendStarted?.resume()
                        sendStarted = nil
                    }
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        if continuations.isEmpty {
            await withCheckedContinuation { sendStarted = $0 }
        }

        signedIn = false
        registrar.reset()
        continuations.removeFirst().resume(returning: .registered)
        await first.value

        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(registrar.last)
        XCTAssertTrue(registered.isEmpty)
    }

    @MainActor
    func testCancelledCreatorStillClearsInFlightForWaiters() async {
        let registrar = BananaService.DeviceRegistrar()
        var currentDevice = device
        var continuations: [CheckedContinuation<BananaService.Registration, Never>] = []
        var sendStarted: CheckedContinuation<Void, Never>?
        var sent: [BananaService.Device] = []
        var registered: [BananaService.Device] = []

        let first = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", currentDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return await withCheckedContinuation { continuation in
                        continuations.append(continuation)
                        sendStarted?.resume()
                        sendStarted = nil
                    }
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        if continuations.isEmpty {
            await withCheckedContinuation { sendStarted = $0 }
        }

        currentDevice.push = "new-token"
        let waiter = Task { @MainActor in
            await registrar.registerIfDue(
                current: { ("s1", currentDevice) },
                send: { candidate in
                    sent.append(candidate)
                    return .registered
                },
                renew: {},
                onRegistered: { registered.append($0) }
            )
        }
        await Task.yield()

        first.cancel()
        await Task.yield()

        continuations.removeFirst().resume(returning: .registered)
        await first.value
        await waiter.value

        XCTAssertEqual(sent.map(\.push), [nil, "new-token"])
        XCTAssertEqual(registered.map(\.push), [nil, "new-token"])
    }

    @MainActor
    func testATakenDeviceIDIsReplacedAndRegisteredAgainOnce() async {
        let registrar = BananaService.DeviceRegistrar()
        var current = device
        var sent: [String] = []
        var renewed = 0
        var registered: [BananaService.Device] = []
        await registrar.registerIfDue(
            current: { ("s1", current) },
            send: { candidate in
                sent.append(candidate.id)
                return candidate.id == self.device.id ? .taken : .registered
            },
            renew: {
                renewed += 1
                current.id = "6F1C2E0A-0000-4000-8000-000000000002"
                current.secret = "fresh-secret"
            },
            onRegistered: { registered.append($0) })
        XCTAssertEqual(sent, [device.id, "6F1C2E0A-0000-4000-8000-000000000002"])
        XCTAssertEqual(renewed, 1)
        XCTAssertEqual(registered.map(\.id), ["6F1C2E0A-0000-4000-8000-000000000002"])
        XCTAssertEqual(registrar.last?.device.secret, "fresh-secret")
    }

    @MainActor
    func testADeviceTakenAgainIsRenewedOncePerAttempt() async {
        let registrar = BananaService.DeviceRegistrar()
        var current = device
        var sent = 0
        var renewed = 0
        for _ in 0..<2 {
            await registrar.registerIfDue(
                current: { ("s1", current) },
                send: { _ in sent += 1; return .taken },
                renew: { renewed += 1; current.id = UUID().uuidString },
                onRegistered: { _ in XCTFail("nothing was registered") })
        }
        XCTAssertEqual(sent, 4)
        XCTAssertEqual(renewed, 2)
        XCTAssertNil(registrar.last)
    }

    func testOnlyADeviceTakenAnswerMintsANewIdentity() {
        XCTAssertEqual(BananaService.registration(status: 204, failure: nil), .registered)
        XCTAssertEqual(BananaService.registration(status: 409, failure: "device_taken"), .taken)
        XCTAssertEqual(BananaService.registration(status: 409, failure: "other_account"), .failed)
        XCTAssertEqual(BananaService.registration(status: 409, failure: "too_many_devices"), .failed)
        XCTAssertEqual(BananaService.registration(status: 500, failure: nil), .failed)
    }

    func testSessionKeychainAccountScopesByNormalizedHost() {
        XCTAssertEqual(BananaService.sessionKeychainAccount(for: "beta-api.bananatheapp.com"),
                       "banana-session:beta-api.bananatheapp.com")
        XCTAssertEqual(BananaService.sessionKeychainAccount(for: "  API.BananaTheApp.com \n"),
                       "banana-session:api.bananatheapp.com")
        XCTAssertNotEqual(BananaService.sessionKeychainAccount(for: "beta-api.bananatheapp.com"),
                          BananaService.sessionKeychainAccount(for: "api.bananatheapp.com"))
        XCTAssertEqual(BananaService.sessionKeychainAccount(for: nil), BananaService.legacySessionKeychainAccount)
        XCTAssertEqual(BananaService.sessionKeychainAccount(for: "   "), BananaService.legacySessionKeychainAccount)
    }

    func testAReadIsAskedAgainOnceWhenItsConnectionDropsAndAWriteNever() {
        let lost = URLError(.networkConnectionLost)
        let read = BananaService.Call.calendarSnapshot(from: 0, to: 1)

        XCTAssertTrue(BananaService.repeats(read, after: lost, attempt: 0))
        XCTAssertFalse(BananaService.repeats(read, after: lost, attempt: 1))
        XCTAssertFalse(BananaService.repeats(read, after: URLError(.timedOut), attempt: 0))
        XCTAssertFalse(BananaService.repeats(read, after: CancellationError(), attempt: 0))
        XCTAssertTrue(BananaService.repeats(.mailFeed(Data()), after: lost, attempt: 0))
        XCTAssertFalse(BananaService.repeats(.calendarOperation(Data()), after: lost, attempt: 0))
        XCTAssertFalse(BananaService.repeats(.mailOperation(Data()), after: lost, attempt: 0))
        XCTAssertFalse(BananaService.repeats(.sync(Data()), after: lost, attempt: 0))
    }

    func testResolveStoredSessionPrefersScopedSyncedFallsBackToLocalAndSurvivesTombstone() {
        let host = "beta-api.bananatheapp.com"
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: "synced-token",
                scopedLocal: "stale-local",
                legacySynced: "legacy-token",
                legacyLocal: nil,
                refusedKey: nil
            ),
            BananaService.StoredSessionResolution(session: "synced-token", source: .scopedSynced, needsKeychainRepair: true)
        )
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: "matching-token",
                scopedLocal: "matching-token",
                legacySynced: nil,
                legacyLocal: nil,
                refusedKey: nil
            ),
            BananaService.StoredSessionResolution(session: "matching-token", source: .scopedSynced, needsKeychainRepair: false)
        )
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: nil,
                scopedLocal: "local-token",
                legacySynced: "legacy-token",
                legacyLocal: nil,
                refusedKey: nil
            ),
            BananaService.StoredSessionResolution(session: "local-token", source: .scopedLocal, needsKeychainRepair: true),
            "if iCloud Keychain deletes the synced copy, the device stays signed in from its local copy and repairs synced"
        )
    }

    func testResolveStoredSessionSkipsRefusedTokenButAdoptsNewerSyncedToken() {
        let host = "beta-api.bananatheapp.com"
        let refusedKey = BananaService.sessionRefusalKey(host: host, session: "bad-token")

        XCTAssertNil(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: "bad-token",
                scopedLocal: "bad-token",
                legacySynced: "bad-token",
                legacyLocal: nil,
                refusedKey: refusedKey
            ),
            "a refused token in synced or legacy storage must not re-sign in into a 401 loop"
        )

        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: "fresh-token",
                scopedLocal: "bad-token",
                legacySynced: nil,
                legacyLocal: nil,
                refusedKey: refusedKey
            ),
            BananaService.StoredSessionResolution(session: "fresh-token", source: .scopedSynced, needsKeychainRepair: true)
        )

        let prodRefusedKey = BananaService.sessionRefusalKey(host: "api.bananatheapp.com", session: "shared-token")
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: "shared-token",
                scopedLocal: "shared-token",
                legacySynced: nil,
                legacyLocal: nil,
                refusedKey: prodRefusedKey
            ),
            BananaService.StoredSessionResolution(session: "shared-token", source: .scopedSynced, needsKeychainRepair: false),
            "a refusal recorded for another host must not reject this host's session"
        )
    }

    func testResolveStoredSessionMigratesLegacyKeyOnlyWhenScopedMissing() {
        let host = "beta-api.bananatheapp.com"
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: nil,
                scopedLocal: nil,
                legacySynced: "legacy-token",
                legacyLocal: nil,
                refusedKey: nil
            ),
            BananaService.StoredSessionResolution(session: "legacy-token", source: .legacy, needsKeychainRepair: true)
        )
        XCTAssertEqual(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: nil,
                scopedLocal: nil,
                legacySynced: nil,
                legacyLocal: "legacy-local",
                refusedKey: nil
            ),
            BananaService.StoredSessionResolution(session: "legacy-local", source: .legacy, needsKeychainRepair: true)
        )
        let refusedLegacy = BananaService.sessionRefusalKey(host: host, session: "legacy-token")
        XCTAssertNil(
            BananaService.resolveStoredSession(
                host: host,
                scopedSynced: nil,
                scopedLocal: nil,
                legacySynced: "legacy-token",
                legacyLocal: nil,
                refusedKey: refusedLegacy
            )
        )
    }

    func testGoogleAccountCredentialLocalRefreshTokenEligibility() {
        XCTAssertFalse(
            GoogleAccountCredential(email: "a@example.com", refreshToken: "rt-1", grantedScopes: [], cloudOnly: true).hasLocalRefreshToken
        )
        XCTAssertFalse(
            GoogleAccountCredential(email: "a@example.com", refreshToken: "", grantedScopes: [], cloudOnly: nil).hasLocalRefreshToken
        )
        XCTAssertFalse(
            GoogleAccountCredential(email: "a@example.com", refreshToken: "  \n ", grantedScopes: [], cloudOnly: false).hasLocalRefreshToken
        )
        XCTAssertTrue(
            GoogleAccountCredential(email: "a@example.com", refreshToken: "rt-1", grantedScopes: [], cloudOnly: nil).hasLocalRefreshToken
        )
        XCTAssertTrue(
            GoogleAccountCredential(email: "a@example.com", refreshToken: "rt-1", grantedScopes: [], cloudOnly: false).hasLocalRefreshToken
        )
    }
}
