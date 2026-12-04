import XCTest

final class MailScopesTests: XCTestCase {

    private let gmail = "https://www.googleapis.com/auth/gmail.modify"

    func testGmailModifyIsGooglesOwnName() {
        XCTAssertEqual(MailScopes.gmailModify, "https://www.googleapis.com/auth/gmail.modify")
    }

    func testNoScopeFieldIsUnknown() {
        XCTAssertNil(MailScopes.parse(nil))
    }

    func testAnEmptyScopeFieldIsUnknownNeverTheEmptySet() {
        XCTAssertNil(MailScopes.parse(""),
                     "an empty `scope` must not read as a list that lacks Gmail")
    }

    func testAScopeFieldOfOnlyBlanksIsUnknownToo() {
        XCTAssertNil(MailScopes.parse("   "))
        XCTAssertNil(MailScopes.parse(" \t\n"))
    }

    func testASingleScopeIsASetOfOne() {
        XCTAssertEqual(MailScopes.parse(gmail), [gmail])
    }

    func testASpaceSeparatedListIsThatSet() {
        let field = "openid https://www.googleapis.com/auth/userinfo.email \(gmail)"
        XCTAssertEqual(MailScopes.parse(field),
                       ["openid", "https://www.googleapis.com/auth/userinfo.email", gmail])
    }

    func testExtraSpacesBetweenAndAroundScopesAreIgnored() {
        XCTAssertEqual(MailScopes.parse("  openid   \(gmail)  "), ["openid", gmail])
    }

    func testAScopeListedTwiceIsOneScope() {
        XCTAssertEqual(MailScopes.parse("\(gmail) \(gmail)"), [gmail])
    }

    func testAListWithoutGmailParsesToASetWithoutGmail() throws {
        let scopes = try XCTUnwrap(MailScopes.parse("openid https://www.googleapis.com/auth/calendar"))
        XCTAssertFalse(scopes.contains(MailScopes.gmailModify))
    }

    func testATerseTokenResponseDoesNotDisconnectAWorkingAccount() {
        for field in [nil, "", "  "] as [String?] {
            XCTAssertEqual(
                MailAccountRules.state(activatedOnThisDevice: true,
                                       grant: .granted, tokenScopes: MailScopes.parse(field),
                                       serverRefusedScope: false),
                .connected)
        }
    }

    func testAResponseThatNamesOnlyOtherScopesIsNotConnected() {
        XCTAssertEqual(
            MailAccountRules.state(activatedOnThisDevice: true,
                                   grant: .granted,
                                   tokenScopes: MailScopes.parse("openid email"),
                                   serverRefusedScope: false),
            .notConnected)
    }
}
