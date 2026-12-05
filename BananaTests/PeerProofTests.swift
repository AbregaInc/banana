import XCTest

final class PeerProofTests: XCTestCase {
    private let nonce = Data(repeating: 7, count: 16)

    func testTheTwoDirectionsNeverSignTheSameBytes() {
        let answered = PeerProof.message(nonce: nonce, challenger: "Mallory", responder: "Noor's iPhone")
        let checked = PeerProof.message(nonce: nonce, challenger: "Noor's iPhone", responder: "Mallory")
        XCTAssertNotEqual(answered, checked)
    }

    func testNamesCannotBeSplitDifferentlyIntoTheSameBytes() {
        XCTAssertNotEqual(PeerProof.message(nonce: nonce, challenger: "a|b", responder: "c"),
                          PeerProof.message(nonce: nonce, challenger: "a", responder: "b|c"))
    }
}
