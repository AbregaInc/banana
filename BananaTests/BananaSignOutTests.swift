import XCTest

/// Signing out (CASA 2.2.1, `BananaAccount.signOut`): the service is asked to end the session,
/// and what this device holds goes whatever the service answers.
@MainActor
final class BananaSignOutTests: XCTestCase {
    private final class ResponseProtocol: URLProtocol {
        /// The status to answer with; nil fails the request as if the service were unreachable.
        static var respond: (URLRequest) -> Int? = { _ in nil }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let status = Self.respond(request) else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let token = "fixture-session-token-0123456789"

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    func testEndSessionRequest() throws {
        let everywhere = BananaService.request(.endSession(everywhere: true), host: "service.example", session: token)
        XCTAssertEqual(everywhere.httpMethod, "DELETE")
        XCTAssertEqual(everywhere.url?.path, "/v1/session")
        XCTAssertEqual(everywhere.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(everywhere.httpBody)) as? [String: Bool])
        XCTAssertEqual(json, ["everywhere": true])
        let here = BananaService.request(.endSession(everywhere: false), host: "service.example", session: token)
        XCTAssertEqual(here.httpMethod, "DELETE")
        XCTAssertNil(here.httpBody, "this session only: no body")
    }

    func testSignOutSendsDeleteWithTheBearerAndForgetsTheTokenWhateverTheServiceAnswers() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResponseProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }

        for answer in [204, 500, nil] as [Int?] {
            // What the device holds: `clearLocal` is where `BananaAccount` forgets its keychain items.
            var stored: String? = token
            var sent: [URLRequest] = []
            var storedWhenSent: String?
            ResponseProtocol.respond = { request in
                var request = request
                request.httpBody = Self.body(of: request)
                sent.append(request)
                storedWhenSent = stored
                return answer
            }
            let status = await BananaService.signOut(session: token, host: "service.example", everywhere: true,
                                                     transport: transport) { stored = nil }
            XCTAssertEqual(status, answer)
            XCTAssertEqual(sent.count, 1)
            let request = try XCTUnwrap(sent.first)
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/v1/session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Bool])
            XCTAssertEqual(json, ["everywhere": true])
            XCTAssertNil(storedWhenSent, "the token is gone here before the service is asked")
            XCTAssertNil(stored, "answered \(answer.map(String.init) ?? "nothing"): the token stays gone")
        }
    }
}
