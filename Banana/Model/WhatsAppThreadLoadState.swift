import Foundation

struct WhatsAppThreadLoadState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case loading
        case loaded
        case empty
        case failed(String)
    }

    enum LoadKind: Equatable, Sendable {
        case initial
        case refresh
        case earlierPage
    }

    private(set) var phase: Phase = .loading
    private(set) var refreshError: String?

    var isInitialLoading: Bool {
        phase == .loading
    }

    var isEmpty: Bool {
        phase == .empty
    }

    var initialFailureMessage: String? {
        if case let .failed(message) = phase { return message }
        return nil
    }

    var activeErrorMessage: String? {
        initialFailureMessage ?? refreshError
    }

    var hasLoadedHistory: Bool {
        switch phase {
        case .loaded, .empty:
            return true
        case .loading, .failed:
            return false
        }
    }

    mutating func beginLoad(hasExistingMessages: Bool) {
        if hasExistingMessages {
            phase = .loaded
            refreshError = nil
        } else if !hasLoadedHistory {
            phase = .loading
            refreshError = nil
        } else {
            refreshError = nil
        }
    }

    mutating func finishLoad(hasMessages: Bool) {
        phase = hasMessages ? .loaded : .empty
        refreshError = nil
    }

    mutating func failLoad(_ error: Error, kind: LoadKind, hasExistingMessages: Bool, isCancelled: Bool = false) {
        if isCancelled || Self.isCancellation(error) { return }
        let message = Self.userMessage(for: error, kind: kind)
        if hasExistingMessages || hasLoadedHistory || kind == .earlierPage {
            if hasExistingMessages {
                phase = .loaded
            }
            refreshError = message
        } else {
            phase = .failed(message)
            refreshError = nil
        }
    }

    mutating func retry(hasExistingMessages: Bool) {
        if hasExistingMessages {
            phase = .loaded
            refreshError = nil
        } else {
            phase = .loading
            refreshError = nil
        }
    }

    mutating func dismissError(hasExistingMessages: Bool) {
        refreshError = nil
        if case .failed = phase {
            phase = hasExistingMessages ? .loaded : .empty
        }
    }

    mutating func reset() {
        phase = .loading
        refreshError = nil
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled { return true }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return true }
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return true }
        return false
    }

    static func userMessage(for error: Error, kind: LoadKind) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return "You\u{2019}re offline. Check your connection and try again."
            case .timedOut:
                return "Loading took too long. Try again."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .badServerResponse, .cannotLoadFromNetwork:
                return "Couldn\u{2019}t reach WhatsApp right now. Try again."
            default:
                return fallbackMessage(for: kind)
            }
        }
        if error is DecodingError || error is CocoaError || error is POSIXError {
            return fallbackMessage(for: kind)
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           let sanitized = sanitizedUserCopy(description) {
            return sanitized
        }
        return fallbackMessage(for: kind)
    }

    static func fallbackMessage(for kind: LoadKind) -> String {
        switch kind {
        case .initial:
            return "Couldn\u{2019}t load this conversation."
        case .refresh:
            return "Couldn\u{2019}t refresh this conversation."
        case .earlierPage:
            return "History changed. Reopen the latest messages to continue."
        }
    }

    static func sanitizedUserCopy(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 140, !trimmed.contains("\n"), !trimmed.contains("\r") else {
            return nil
        }
        let lowered = trimmed.lowercased()
        let technicalMarkers = [
            "the operation couldn",
            "error domain=",
            "nsurlerror",
            "nscocoaerror",
            "nsposixerror",
            "sqlite",
            "json",
            "status code",
            "http ",
            "@s.whatsapp.net",
            "@lid",
            "@g.us",
            "/users/",
            "/var/",
            "/tmp/",
            "error 0",
            "error 1"
        ]
        if technicalMarkers.contains(where: { lowered.contains($0) }) {
            return nil
        }
        return trimmed
    }
}
