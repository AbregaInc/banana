import XCTest

final class MailFixtureInvitationTests: XCTestCase {
    func testTheSampleInvitationsEventIsTheMeetingItsMessageDescribes() throws {
        let sample = try XCTUnwrap(MailFixtureConversations.threads().first { $0.invite != nil })
        let meeting = MailFixtureConversations.invitedMeeting
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = MailFixtureConversations.calendar
        format.timeZone = MailFixtureConversations.calendar.timeZone
        func text(_ date: Date, _ pattern: String) -> String {
            format.dateFormat = pattern
            return format.string(from: date)
        }
        let described = "When: \(text(meeting.start, "EEEE d MMMM")), \(text(meeting.start, "h:mm")) to \(text(meeting.end, "h:mm a"))"
        XCTAssertTrue(sample.messages.flatMap(\.body).contains(described), described)
        XCTAssertGreaterThan(meeting.start, MailFixtureConversations.now)
    }
}
