import Combine
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class BookingCenter: ObservableObject {
    static let shared = BookingCenter()

    enum ClaimStatus: Equatable, Sendable {
        case idle
        case claiming(String)
        case refused(handle: String, problem: BookingHandle.Problem)
        case failed(String)
    }

    @Published private(set) var state: BananaService.BookingState
    @Published private(set) var pendingHandle: String?
    @Published private(set) var claimStatus: ClaimStatus = .idle
    @Published private(set) var upcoming: [BananaService.UpcomingBookings.Booking] = []
    private var lastUpcomingRefresh: Date?
    private var refreshingUpcoming: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?

    let isPreview: Bool
    private var previewFailsNextClaim = false
    private var previewAlwaysFailsClaim = false
    private let defaults: UserDefaults
    private let callService: @MainActor (BananaService.Call) async -> (data: Data, status: Int)?
    private var accountWatch: AnyCancellable?
    private static let stateKey = "booking.state.v1"
    private static let pendingKey = "booking.pendingHandle.v1"
    private static let accountKey = "booking.account.v1"

    init(
        defaults: UserDefaults = .standard,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        callService: (@MainActor (BananaService.Call) async -> (data: Data, status: Int)?)? = nil
    ) {
        self.defaults = defaults
        self.callService = callService ?? { await BananaAccount.shared.bookingCall($0) }
        #if DEBUG
        isPreview = (arguments.contains("--booking-preview") || arguments.contains("--booking-fixture"))
        #else
        isPreview = false
        #endif
        if isPreview {
            state = Self.previewState(linked: arguments.contains("--booking-linked"))
            pendingHandle = nil
            previewFailsNextClaim = arguments.contains("--booking-claim-fail-once")
            previewAlwaysFailsClaim = arguments.contains("--booking-claim-fail")
            return
        }
        state = defaults.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(BananaService.BookingState.self, from: $0) } ?? .init()
        pendingHandle = defaults.string(forKey: Self.pendingKey)
        if callService == nil {
            accountWatch = BananaAccount.shared.$account.dropFirst().sink { [weak self] account in
                guard let self else { return }
                self.objectWillChange.send()
                self.accountChanged(to: account?.id, signedIn: BananaAccount.shared.isSignedIn)
            }
        }
    }

    var refusal: (handle: String, problem: BookingHandle.Problem)? {
        if case let .refused(handle, problem) = claimStatus { return (handle, problem) }
        return nil
    }

    var isClaiming: Bool {
        if case .claiming = claimStatus { return true }
        return false
    }

    var failedHandle: String? {
        if case let .failed(handle) = claimStatus { return handle }
        return nil
    }

    var isAvailable: Bool { isPreview || (BananaService.isAvailable && BananaAccount.shared.isSignedIn) }

    var handle: String? { pendingHandle ?? state.handle }

    var site: String {
        state.site ?? (AppVariant.current == .beta ? "https://beta-book.bananatheapp.com" : "https://book.bananatheapp.com")
    }

    var sitePrefix: String { (URL(string: site).map(BookingHandle.display) ?? site) + "/" }

    var link: URL? { state.handle.flatMap { BookingHandle.link(base: site, handle: $0) } }

    var suggestion: String? {
        guard handle == nil else { return nil }
        return state.suggested.first
            ?? BookingHandle.ideas(name: state.name, email: GoogleCalendarService.shared.accounts.first?.email).first
    }

    var shareURL: URL? { link ?? sharedSuggestion.flatMap { BookingHandle.link(base: site, handle: $0) } }

    private var sharedSuggestion: String? { handle == nil ? state.suggested.first : nil }

    var canShare: Bool { isAvailable && shareURL != nil }

    private var hasAnswer: Bool { defaults.data(forKey: Self.stateKey) != nil }

    func refresh() async {
        guard !isPreview, isAvailable else { return }
        if let pendingHandle { await send(pendingHandle) }
        guard let answer = await callService(.booking), answer.status == 200,
              let fresh = try? JSONDecoder().decode(BananaService.BookingState.self, from: answer.data) else { return }
        keep(fresh)
    }

    func refreshUpcoming(force: Bool = false) async {
        guard !isPreview, isAvailable else { return }
        if let refreshingUpcoming {
            await refreshingUpcoming.value
            if !force { return }
        }
        if !force, let lastUpcomingRefresh, Date().timeIntervalSince(lastUpcomingRefresh) < 30 { return }
        let task = Task { @MainActor in
            defer { self.refreshingUpcoming = nil }
            guard let answer = await self.callService(.upcomingBookings),
                  answer.status == 200,
                  let decoded = try? BananaService.UpcomingBookings.decode(answer.data) else { return }
            self.upcoming = decoded.bookings
            self.lastUpcomingRefresh = Date()
        }
        refreshingUpcoming = task
        await task.value
    }

    func refreshIfUnknown() async {
        guard pendingHandle != nil || !hasAnswer else { return }
        await refresh()
    }

    @discardableResult
    func claim(_ typed: String) -> Bool {
        let handle = BookingHandle.normalised(typed)
        if let problem = BookingHandle.problem(handle) {
            claimStatus = .refused(handle: handle, problem: problem)
            return false
        }
        if handle == self.handle {
            if pendingHandle == handle, failedHandle == handle {
                retryClaim()
                return true
            }
            claimStatus = .idle
            return true
        }
        setPending(handle)
        claimStatus = .claiming(handle)
        claimTask = Task { await send(handle) }
        return true
    }

    @discardableResult
    func retryClaim() -> Bool {
        guard let handle = pendingHandle, !isClaiming else { return false }
        claimStatus = .claiming(handle)
        claimTask = Task { await send(handle) }
        return true
    }

    func waitForClaim() async {
        await claimTask?.value
    }

    func shared(_ url: URL) {
        guard link == nil, let suggestion = sharedSuggestion,
              BookingHandle.link(base: site, handle: suggestion) == url else { return }
        claim(suggestion)
    }

    @discardableResult
    func copyLink(confirm: Bool = true) -> URL? {
        guard isAvailable, let url = shareURL else { return nil }
        Self.copy(url.absoluteString)
        shared(url)
        if confirm { ToastCenter.shared.notify("Link copied") }
        return url
    }

    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private func send(_ handle: String) async {
        claimStatus = .claiming(handle)
        if isPreview { return previewAnswer(handle) }
        guard var answer = await callService(.claimHandle(handle: handle, timeZone: BookingType.deviceZone())) else {
            if pendingHandle == handle { claimStatus = .failed(handle) }
            return
        }
        if BananaService.zoneRefused(status: answer.status, data: answer.data) {
            guard let again = await callService(.claimHandle(handle: handle, timeZone: nil)) else {
                if pendingHandle == handle { claimStatus = .failed(handle) }
                return
            }
            answer = again
        }
        guard pendingHandle == handle else { return }
        if answer.status == 200, let claimed = try? JSONDecoder().decode(BananaService.ClaimedHandle.self, from: answer.data) {
            var next = state
            next.handle = claimed.handle
            next.link = claimed.link
            next.suggested = []
            setPending(nil)
            claimStatus = .idle
            keep(next)
        } else if let problem = BananaService.handleRefusal(status: answer.status, data: answer.data) {
            claimStatus = .refused(handle: handle, problem: problem)
            setPending(nil)
            if problem == .taken { await refreshSuggestions() }
        } else {
            claimStatus = .failed(handle)
        }
    }

    private func refreshSuggestions() async {
        guard let answer = await callService(.booking), answer.status == 200,
              let fresh = try? JSONDecoder().decode(BananaService.BookingState.self, from: answer.data) else { return }
        keep(fresh)
    }

    private func setPending(_ handle: String?) {
        pendingHandle = handle
        guard !isPreview else { return }
        if let handle { defaults.set(handle, forKey: Self.pendingKey) } else { defaults.removeObject(forKey: Self.pendingKey) }
    }

    private func keep(_ fresh: BananaService.BookingState) {
        state = fresh
        guard !isPreview, let data = try? JSONEncoder().encode(fresh) else { return }
        defaults.set(data, forKey: Self.stateKey)
    }

    func accountChanged(to id: String?, signedIn: Bool) {
        guard !isPreview else { return }
        let kept = defaults.string(forKey: Self.accountKey)
        if let id {
            if let kept, kept != id { forget() }
            defaults.set(id, forKey: Self.accountKey)
        } else if !signedIn {
            forget()
            defaults.removeObject(forKey: Self.accountKey)
        }
    }

    private func forget() {
        state = .init()
        claimStatus = .idle
        upcoming = []
        lastUpcomingRefresh = nil
        setPending(nil)
        defaults.removeObject(forKey: Self.stateKey)
    }

    private static func previewState(linked: Bool) -> BananaService.BookingState {
        let site = "https://book.bananatheapp.com"
        return BananaService.BookingState(
            handle: linked ? "noor" : nil, link: linked ? URL(string: "\(site)/noor") : nil,
            suggested: linked ? [] : ["noor", "noor-haddad", "noorh"], name: "Noor Haddad",
            timeZone: "America/New_York",
            types: [.init(slug: "meeting", title: "Meeting", active: true, link: URL(string: "\(site)/noor/meeting")!)])
    }

    private func previewAnswer(_ handle: String) {
        guard pendingHandle == handle else { return }
        if ["sam", "taken"].contains(handle) {
            claimStatus = .refused(handle: handle, problem: .taken)
            setPending(nil)
            return
        }
        if previewAlwaysFailsClaim || previewFailsNextClaim {
            previewFailsNextClaim = false
            claimStatus = .failed(handle)
            return
        }
        setPending(nil)
        claimStatus = .idle
        var next = state
        next.handle = handle
        next.link = BookingHandle.link(base: site, handle: handle)
        next.suggested = []
        keep(next)
    }
}
