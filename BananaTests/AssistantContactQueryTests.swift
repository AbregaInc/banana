import XCTest
import Foundation

final class AssistantContactQueryTests: XCTestCase {
    func testRequestParseAndEmailPlausibility() throws {
        let req = try AssistantContactQuery.Request.parse(["query": "  Sam Rivera ", "limit": 5])
        XCTAssertEqual(req.query, "Sam Rivera")
        XCTAssertEqual(req.limit, 5)

        let def = try AssistantContactQuery.Request.parse(["query": "Noor"])
        XCTAssertEqual(def.limit, 8)

        XCTAssertThrowsError(try AssistantContactQuery.Request.parse([:]))
        XCTAssertThrowsError(try AssistantContactQuery.Request.parse(["query": "   "]))
        XCTAssertThrowsError(try AssistantContactQuery.Request.parse(["query": String(repeating: "a", count: 101)]))
        XCTAssertThrowsError(try AssistantContactQuery.Request.parse(["query": "Sam", "limit": 0]))
        XCTAssertThrowsError(try AssistantContactQuery.Request.parse(["query": "Sam", "limit": 21]))
        XCTAssertThrowsError(try AssistantContactQuery.Request.parse(["query": "Sam", "limit": true]))

        XCTAssertTrue(AssistantContactQuery.isPlausibleEmail("noor@plan.example"))
        XCTAssertFalse(AssistantContactQuery.isPlausibleEmail(""))
        XCTAssertFalse(AssistantContactQuery.isPlausibleEmail("noor"))
        XCTAssertFalse(AssistantContactQuery.isPlausibleEmail("noor@localhost"))
        XCTAssertFalse(AssistantContactQuery.isPlausibleEmail("noor bad@plan.example"))
    }

    func testRankAndDedupeCombinesSourcesAndBoostsPreferredAndExactMatches() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_100_000)

        let candidates = [
            AssistantContactQuery.Candidate(name: nil, email: "SAM@PLAN.EXAMPLE", source: "mail", metCount: 1, lastSeen: newer, isPreferredPick: false),
            AssistantContactQuery.Candidate(name: "Sam Rivera", email: "sam@plan.example", source: "calendar", metCount: 4, lastSeen: older, isPreferredPick: false),
            AssistantContactQuery.Candidate(name: "Samira Cho", email: "samira@plan.example", source: "mail", metCount: 2, lastSeen: newer, isPreferredPick: true),
            AssistantContactQuery.Candidate(name: "Bad Entry", email: "invalid-address", source: "mail", metCount: 10),
            AssistantContactQuery.Candidate(name: "Kyle Patel", email: "kyle@plan.example", source: "contacts", metCount: 5),
        ]

        let ranked = AssistantContactQuery.rankAndDedupe(query: "Sam", candidates: candidates, limit: 10)
        XCTAssertEqual(ranked.count, 2)
        XCTAssertEqual(ranked[0].email, "samira@plan.example")
        XCTAssertEqual(ranked[1].email, "sam@plan.example")
        XCTAssertEqual(ranked[1].name, "Sam Rivera")
        XCTAssertEqual(ranked[1].source, "calendar+mail")
        XCTAssertEqual(ranked[1].metCount, 4)
        XCTAssertEqual(ranked[1].lastSeen, newer)

        let exactEmail = AssistantContactQuery.rankAndDedupe(query: "sam@plan.example", candidates: candidates, limit: 2)
        XCTAssertEqual(exactEmail.map(\.email), ["sam@plan.example"])
    }

    func testPhoneAndWhatsAppCandidatesRankAndDedupeCleanly() {
        let candidates = [
            AssistantContactQuery.Candidate(name: "Noor Haddad", email: "", phone: "+15550001111", whatsAppJID: "15550001111@s.whatsapp.net", source: "whatsapp", metCount: 2),
            AssistantContactQuery.Candidate(name: "Noor Haddad", email: "", phone: "+1 555-000-1111", whatsAppJID: nil, source: "contacts", metCount: 0),
            AssistantContactQuery.Candidate(name: "Noor Haddad", email: "noor@plan.example", phone: nil, whatsAppJID: nil, source: "calendar", metCount: 5),
        ]

        let ranked = AssistantContactQuery.rankAndDedupe(query: "Noor", candidates: candidates, limit: 8)
        XCTAssertTrue(ranked.contains(where: { $0.whatsAppJID == "15550001111@s.whatsapp.net" }))
        XCTAssertTrue(ranked.contains(where: { $0.email == "noor@plan.example" }))
    }
}
