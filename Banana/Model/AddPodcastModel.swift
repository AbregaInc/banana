#if BANANA_MODULE_PODCASTS
import Combine
import Foundation

enum PodcastSubscriptionError: LocalizedError, Equatable, Sendable {
    case catalogUnavailable
    case emptyURL
    case invalidURL
    case alreadySubscribed

    var errorDescription: String? {
        switch self {
        case .catalogUnavailable:
            return "The podcast library isn't ready to save right now. Try reopening the app."
        case .emptyURL:
            return "Enter a podcast feed URL."
        case .invalidURL:
            return "That doesn't look like a valid URL."
        case .alreadySubscribed:
            return "You're already subscribed to that feed."
        }
    }

    var isRetryable: Bool {
        switch self {
        case .catalogUnavailable, .emptyURL, .invalidURL, .alreadySubscribed:
            return false
        }
    }
}

@MainActor
final class AddPodcastModel: ObservableObject {
    enum SearchState: Equatable {
        case idle
        case debouncing
        case searching
        case loaded
        case empty
        case failed(String)
    }

    struct SubscriptionError: Equatable {
        let message: String
        let retryURL: String?
    }

    typealias SearchAction = (String) async throws -> [PodcastSearchResult]
    typealias SubscribeAction = (String) async throws -> UUID

    @Published var query: String
    @Published private(set) var results: [PodcastSearchResult] = []
    @Published private(set) var searchState: SearchState = .idle
    @Published private(set) var isSubscribing = false
    @Published private(set) var subscriptionError: SubscriptionError?

    var looksLikeURL: Bool { query.contains("://") }

    private let debounceDuration: Duration
    private let searchAction: SearchAction
    private let subscribeAction: SubscribeAction?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0

    init(
        initialQuery: String = "",
        debounceDuration: Duration = .milliseconds(350),
        search: @escaping SearchAction = { try await PodcastSearch.search($0) },
        subscribe: SubscribeAction? = nil
    ) {
        self.query = initialQuery
        self.debounceDuration = debounceDuration
        self.searchAction = search
        self.subscribeAction = subscribe
    }

    func handleQueryChange(_ text: String) {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        if subscriptionError != nil { subscriptionError = nil }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://") else {
            if !results.isEmpty { results = [] }
            if searchState != .idle { searchState = .idle }
            return
        }

        if searchState != .debouncing { searchState = .debouncing }
        let debounce = debounceDuration
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.runSearch(trimmed, generation: generation)
        }
    }

    func retrySearch() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        if subscriptionError != nil { subscriptionError = nil }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://") else {
            if !results.isEmpty { results = [] }
            if searchState != .idle { searchState = .idle }
            return
        }

        searchTask = Task { [weak self] in
            await self?.runSearch(trimmed, generation: generation)
        }
    }

    @discardableResult
    func subscribe(to feedURL: String, using action: SubscribeAction? = nil) async -> UUID? {
        guard !isSubscribing else { return nil }
        guard let subscribe = action ?? subscribeAction else { return nil }
        if subscriptionError != nil { subscriptionError = nil }
        isSubscribing = true
        defer { isSubscribing = false }

        do {
            return try await subscribe(feedURL)
        } catch {
            if error is CancellationError { return nil }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let retryURL: String?
            if let subscriptionIssue = error as? PodcastSubscriptionError {
                retryURL = subscriptionIssue.isRetryable ? feedURL : nil
            } else {
                retryURL = feedURL
            }
            subscriptionError = SubscriptionError(message: message, retryURL: retryURL)
            return nil
        }
    }

    @discardableResult
    func retrySubscription(using action: SubscribeAction? = nil) async -> UUID? {
        guard let retryURL = subscriptionError?.retryURL else { return nil }
        return await subscribe(to: retryURL, using: action)
    }

    func dismissSubscriptionError() {
        if subscriptionError != nil { subscriptionError = nil }
    }

    func cancel() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
    }

    private func runSearch(_ trimmed: String, generation: UInt64) async {
        guard generation == searchGeneration else { return }
        if !results.isEmpty { results = [] }
        if searchState != .searching { searchState = .searching }

        do {
            let found = try await searchAction(trimmed)
            guard !Task.isCancelled, generation == searchGeneration else { return }
            results = found
            searchState = found.isEmpty ? .empty : .loaded
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            guard generation == searchGeneration else { return }
            if !results.isEmpty { results = [] }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            searchState = .failed(message)
        }
    }
}
#endif
