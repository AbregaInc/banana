import XCTest

final class EmailLaunchMediaUITest: MailUITestCase {
    func testOpenEmailFromPlanAndWriteReply() {
        launch(landscape: isPad, extra: [
            "--store-capture", "--ui-preview", "--tab", "plan", "--plan",
            "-planMode", isPad ? "week" : "day",
            "-finishSetupDismissed", "YES", "-planNotificationsLater", "YES",
            "-planRemindersLater", "YES", "-planBusyCalendarsLater", "YES",
        ], waitForList: false)

        let mail = app.buttons["shell.page.mail"]
        let switcher = app.buttons["shell.switcher"]
        XCTAssertTrue(waitUntil(timeout: 20) { mail.isHittable || switcher.isHittable })
        Thread.sleep(forTimeInterval: 4)
        if switcher.isHittable { switcher.tap() }
        XCTAssertTrue(mail.waitForExistence(timeout: 5))
        mail.tap()
        let firstMessage = row("q3")
        XCTAssertTrue(firstMessage.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2.5)
        firstMessage.tap()

        let replyAction = app.buttons["mail.message.reply.q3~3"]
        XCTAssertTrue(replyAction.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2.5)
        replyAction.tap()
        let replyItem = menuItem("Reply")
        XCTAssertTrue(replyItem.waitForExistence(timeout: 5))
        replyItem.tap()
        typeIntoBody("Thanks, Sam. I'll take a look before 11.")
        Thread.sleep(forTimeInterval: 5)
    }
}
