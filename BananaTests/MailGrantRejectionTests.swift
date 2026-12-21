import XCTest

final class MailGrantRejectionTests: XCTestCase {

    func testInvalidGrantReadsAsInvalidGrant() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "invalid_grant: Token has been expired or revoked."),
                       .invalidGrant)
    }

    func testInvalidClientReadsAsClientRejected() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "invalid_client: The OAuth client was not found."),
                       .clientRejected)
    }

    func testUnauthorizedClientReadsAsClientRejected() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "unauthorized_client: Client is unauthorized."),
                       .clientRejected)
    }

    func testNoSummaryReadsAsInvalidGrant() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: nil), .invalidGrant)
    }

    func testASummaryWeDoNotRecogniseReadsAsInvalidGrant() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "something_new: nobody has seen this"),
                       .invalidGrant)
        XCTAssertEqual(MailGrantRejection(oauthSummary: ""), .invalidGrant)
        XCTAssertEqual(MailGrantRejection(oauthSummary: ":"), .invalidGrant)
    }

    func testASummaryThatIsOnlyACodeIsReadAsThatCode() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "invalid_client"), .clientRejected)
        XCTAssertEqual(MailGrantRejection(oauthSummary: "invalid_grant"), .invalidGrant)
    }

    func testOnlyTheCodeBeforeTheFirstColonIsRead() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "invalid_grant: not an invalid_client: really"),
                       .invalidGrant)
        XCTAssertEqual(MailGrantRejection(oauthSummary: "you saw invalid_client: here"),
                       .invalidGrant)
    }

    func testTheRejectionKindIsNeverReadFromAnEmptyCredentialSummary() {
        XCTAssertEqual(MailGrantRejection(oauthSummary: "emptyCredential"), .invalidGrant,
                       "an empty credential is the access object's finding, not Google's")
    }

    func testTheStoredFormOfARejectionKind() throws {
        XCTAssertEqual(MailGrantRejection.invalidGrant.rawValue, "invalidGrant")
        XCTAssertEqual(MailGrantRejection.clientRejected.rawValue, "clientRejected")
        XCTAssertEqual(MailGrantRejection.emptyCredential.rawValue, "emptyCredential")
        let json = try JSONEncoder().encode([MailGrantRejection.clientRejected])
        XCTAssertEqual(String(decoding: json, as: UTF8.self), "[\"clientRejected\"]")
    }
}
