import XCTest
import UserNotifications

final class MailPushRoutingTests: XCTestCase {
    func testNotificationCategoriesKeepCoreActionsAndOfferOpenOnlyForMailSummaries() throws {
        let core = NotificationRoute.categories(food: false, mail: false)
        XCTAssertEqual(Set(core.map(\.identifier)), [NotificationRoute.eventAlertCategory, NotificationRoute.eventInviteCategory])
        let withMail = NotificationRoute.categories(food: false)
        let summary = try XCTUnwrap(withMail.first { $0.identifier == "MAIL_SUMMARY" })
        XCTAssertTrue(summary.actions.isEmpty)
        let route = NotificationRoute.of(identifier: "summary", category: summary.identifier, userInfo: [:])
        XCTAssertTrue(route.showsInFront)
        XCTAssertEqual(route.action(NotificationRoute.tap), .openMail)
        XCTAssertEqual(route.action(NotificationRoute.mailDoneAction), .nothing)
        XCTAssertEqual(route.action(NotificationRoute.mailReadAction), .nothing)
        let individual = try XCTUnwrap(withMail.first { $0.identifier == NotificationRoute.mailCategory })
        XCTAssertEqual(individual.actions.map(\.identifier), [NotificationRoute.mailDoneAction, NotificationRoute.mailReadAction])
        #if BANANA_MODULE_FOOD && os(iOS)
        XCTAssertEqual(Set(NotificationRoute.categories().map(\.identifier)),
                       Set(withMail.map(\.identifier)).union([NotificationRoute.doseCategory, NotificationRoute.mealPhotoCategory]))
        #endif
    }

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

    func testClearingMailIsLimitedToTheSummaryThreadOrMessageRequested() {
        let summary = BananaService.MailPushTarget(account: "noor@plan.example")
        let thread = BananaService.MailPushTarget(account: summary.account, thread: "thr-1")
        let first = BananaService.MailPushTarget(account: summary.account, thread: thread.thread, message: "msg-1")
        let second = BananaService.MailPushTarget(account: summary.account, thread: thread.thread, message: "msg-2")
        let other = BananaService.MailPushTarget(account: "other@plan.example", thread: thread.thread, message: first.message)
        let delivered = [summary, first, second, other]
        XCTAssertEqual(delivered.filter(summary.clears), [summary])
        XCTAssertEqual(delivered.filter(thread.clears), [first, second])
        XCTAssertEqual(delivered.filter(first.clears), [first])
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

    func testThreadOnlyMailAlertStillOffersAndMapsArchiveAction() throws {
        let categories = NotificationRoute.categories(food: false)
        let mailCategory = try XCTUnwrap(categories.first { $0.identifier == NotificationRoute.mailCategory })
        let archiveAction = try XCTUnwrap(mailCategory.actions.first { $0.identifier == NotificationRoute.mailDoneAction })
        XCTAssertFalse(archiveAction.options.contains(.foreground))

        let route = NotificationRoute.of(
            identifier: "thread-notif",
            category: NotificationRoute.mailCategory,
            userInfo: ["b": ["k": "mail-alert", "a": "noor@plan.example", "t": "thr-77"]]
        )
        XCTAssertEqual(route, .mail)
        XCTAssertEqual(route.action(NotificationRoute.mailDoneAction), .markMailDone)
    }
}
