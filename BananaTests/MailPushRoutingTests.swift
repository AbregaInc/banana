import XCTest
import UserNotifications

final class MailPushRoutingTests: XCTestCase {
    func testIncomingMailAlertRoutesInFrontAndMapsActions() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Noor Haddad", "body": "Lunch?"], "category": NotificationRoute.mailCategory],
            "b": ["k": "mail-alert", "a": "noor@plan.example", "t": "t-1", "m": "m-1"],
        ]
        let route = NotificationRoute.of(identifier: "notif-1", category: NotificationRoute.mailCategory, userInfo: userInfo)
        XCTAssertEqual(route, .mail)
        XCTAssertTrue(route.showsInFront)
        XCTAssertEqual(route.action(NotificationRoute.tap), .openMail)
        XCTAssertEqual(route.action(NotificationRoute.mailDoneAction), .markMailDone)
        XCTAssertEqual(route.action(NotificationRoute.mailReadAction), .markMailRead)
        XCTAssertEqual(route.action(UNNotificationDismissActionIdentifier), .dismissMail)
    }

    func testMailAlertByPayloadWithoutCategoryStillRoutesToMail() {
        let route = NotificationRoute.of(
            identifier: "notif-2",
            category: "",
            userInfo: ["b": ["k": "mail-alert", "a": "noor@plan.example"]]
        )
        XCTAssertEqual(route, .mail)
    }

    func testMailAlertAndClearTargetsNormalizeAccountAndOptionalIDs() {
        let alertInfo: [AnyHashable: Any] = ["b": ["k": "mail-alert", "a": " Noor@Plan.Example ", "t": "thr-9", "m": "msg-9"]]
        XCTAssertTrue(BananaService.isMailAlertPush(alertInfo))
        XCTAssertEqual(
            BananaService.mailAlertTarget(alertInfo),
            BananaService.MailPushTarget(account: "noor@plan.example", thread: "thr-9", message: "msg-9")
        )
        XCTAssertNil(BananaService.mailClearTarget(alertInfo))

        let clearInfo: [AnyHashable: Any] = ["b": ["k": "mail-clear", "a": "NOOR@plan.example", "t": "thr-9"]]
        XCTAssertFalse(BananaService.isMailAlertPush(clearInfo))
        XCTAssertEqual(
            BananaService.mailClearTarget(clearInfo),
            BananaService.MailPushTarget(account: "noor@plan.example", thread: "thr-9", message: nil)
        )
    }

    func testClearMailAlertRequestUsesExpectedEndpointAndBody() throws {
        let request = BananaService.request(
            .clearMailAlert(account: "Noor@Plan.Example", thread: "thr-1", message: "msg-1", device: "dev-1"),
            host: "service.example",
            session: "tok-1"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/mail/alerts/clear")
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["account": "noor@plan.example", "device": "dev-1", "message": "msg-1", "thread": "thr-1"])
    }
}
