import AppKit
import WebKit

@main
@MainActor
struct ProfileProbe {
    enum Failure: Error {
        case unexpectedCookie
    }

    static func expect(_ value: String?, in store: WKWebsiteDataStore) async throws {
        let cookies = await store.httpCookieStore.allCookies()
        guard cookies.map(\.value) == (value.map { [$0] } ?? []) else { throw Failure.unexpectedCookie }
    }

    static func set(_ value: String, in store: WKWebsiteDataStore) async {
        let cookie = HTTPCookie(properties: [
            .domain: "profile.example", .path: "/", .name: "session", .value: value,
            .expires: Date().addingTimeInterval(600)
        ])!
        await store.httpCookieStore.setCookie(cookie)
    }

    static func check(_ first: UUID, _ second: UUID) async throws {
        let a = WKWebsiteDataStore(forIdentifier: first)
        let b = WKWebsiteDataStore(forIdentifier: second)
        let temporary = WKWebsiteDataStore.nonPersistent()
        try await expect(nil, in: a)
        await set("one", in: a)
        try await expect("one", in: WKWebsiteDataStore(forIdentifier: first))
        try await expect(nil, in: b)
        try await expect(nil, in: temporary)
        await set("two", in: b)
        await set("temporary", in: temporary)
        try await expect("temporary", in: temporary)
        try await expect(nil, in: .nonPersistent())
        try await expect("one", in: a)
        try await expect("two", in: b)
        await a.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        try await expect(nil, in: a)
        try await expect("two", in: b)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let first = UUID(), second = UUID()
        let result: Result<Void, Error>
        do {
            try await check(first, second)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        var cleanupError: Error?
        for id in [first, second] {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
            } catch {
                cleanupError = error
            }
        }
        if let cleanupError { throw cleanupError }
        try result.get()
        print("PASS profile reuse, separation, temporary sessions, selective clearing and removal")
    }
}
