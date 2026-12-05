import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
enum PlaceHintModel {
    private static let defaultsKey = "placeHintCache"
    private static var cache: [String: [String]] =
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]]) ?? [:]
    private static var inFlight: [String: Task<[String]?, Never>] = [:]

    private static func key(_ title: String, _ location: String) -> String {
        SavedPlace.key(title) + "|" + SavedPlace.key(location)
    }

    static func cachedTerms(title: String, location: String) -> [String]? {
        cache[key(title, location)]
    }

    static func prefetch(title: String, location: String) {
        guard cache[key(title, location)] == nil else { return }
        Task { _ = await terms(title: title, location: location) }
    }

    static func terms(title: String, location: String, timeout: Duration = .seconds(30)) async -> [String]? {
        let key = key(title, location)
        if let cached = cache[key] { return cached }
        if let running = inFlight[key] { return await running.value }
        let task = Task { @MainActor () -> [String]? in
            defer { Self.inFlight[key] = nil }
            let found = await Self.askWithTimeout(title: title, location: location, timeout: timeout)
            if let found {
                Self.cache[key] = found
                if Self.cache.count > 300 { Self.cache.removeAll() }
                UserDefaults.standard.set(Self.cache, forKey: Self.defaultsKey)
            }
            return found
        }
        inFlight[key] = task
        return await task.value
    }

    private static func askWithTimeout(title: String, location: String, timeout: Duration) async -> [String]? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *) else { return nil }
        let work = Task { await ask(title: title, location: location) }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            work.cancel()
        }
        let found = await work.value
        timer.cancel()
        return found
        #else
        return nil
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static func ask(title: String, location: String) async -> [String]? {
        guard let (session, route) = Intelligence.session(for: .knowledge, instructions: instructions) else {
            return nil
        }
        let prompt = """
        Event: \(title.prefix(200))
        Location: \(location.prefix(200))
        """
        do {
            let response = try await Intelligence.guardingCloud(route) {
                try await session.respond(to: prompt, generating: GeneratedPlaceTypes.self)
            }
            return PlaceSearchHints.sanitize(response.content.placeTypes, location: location)
        } catch {
            Log.travel.notice("[travel] place hint unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static let instructions = """
    You help find where a calendar event takes place. Given the event's title and its location \
    text, name the TYPE of place it happens at, as short phrases someone would type into a map \
    search: for example "swimming pool", "recreation center", "yoga studio", "barber shop", \
    "coffee shop". Never repeat the location, and never invent a business name. If the title \
    only names a person, a meeting or a doctor without saying what kind of place, return an \
    empty list rather than guessing.
    """
    #endif
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable
private struct GeneratedPlaceTypes {
    @Guide(description: "Up to three short map-search phrases for the kind of place, most likely first. Empty if unknown.",
           .maximumCount(3))
    var placeTypes: [String]
}
#endif
