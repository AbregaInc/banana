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

    @Published private(set) var state: BananaService.BookingState
    @Published private(set) var pendingHandle: String?
    @Published private(set) var refusal: (handle: String, problem: BookingHandle.Problem)?
    @Published private(set) var upcoming: [BananaService.UpcomingBookings.Booking] = []
    private var lastUpcomingRefresh: Date?
    private var refreshingUpcoming: Task<Void, Never>?

    let isPreview: Bool
    private let defaults: UserDefaults
    private var accountWatch: AnyCancellable?
    private static let stateKey = "booking.state.v1"
    private static let pendingKey = "booking.pendingHandle.v1"
    private static let accountKey = "booking.account.v1"

    init(defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.defaults = defaults
        #if DEBUG
        isPreview = (arguments.contains("--booking-preview") || arguments.contains("--booking-fixture"))
        #else
        isPreview = false
        #endif
        if isPreview {
            state = Self.previewState(linked: arguments.contains("--booking-linked"))
            pendingHandle = nil
            return
        }
        state = defaults.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(BananaService.BookingState.self, from: $0) } ?? .init()
        pendingHandle = defaults.string(forKey: Self.pendingKey)
        accountWatch = BananaAccount.shared.$account.dropFirst().sink { [weak self] account in
            guard let self else { return }
            self.objectWillChange.send()
            self.accountChanged(to: account?.id, signedIn: BananaAccount.shared.isSignedIn)
        }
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
        guard let answer = await BananaAccount.shared.bookingCall(.booking), answer.status == 200,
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
            guard let answer = await BananaAccount.shared.bookingCall(.upcomingBookings),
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
            refusal = (handle, problem)
            return false
        }
        refusal = nil
        guard handle != self.handle else { return true }
        setPending(handle)
        Task { await send(handle) }
        return true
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
        if isPreview { return previewAnswer(handle) }
        guard var answer = await BananaAccount.shared.bookingCall(.claimHandle(handle: handle, timeZone: BookingType.deviceZone())) else {
            return
        }
        if BananaService.zoneRefused(status: answer.status, data: answer.data) {
            guard let again = await BananaAccount.shared.bookingCall(.claimHandle(handle: handle, timeZone: nil)) else { return }
            answer = again
        }
        guard pendingHandle == handle else { return }
        if answer.status == 200, let claimed = try? JSONDecoder().decode(BananaService.ClaimedHandle.self, from: answer.data) {
            var next = state
            next.handle = claimed.handle
            next.link = claimed.link
            next.suggested = []
            setPending(nil)
            keep(next)
        } else if let problem = BananaService.handleRefusal(status: answer.status, data: answer.data) {
            refusal = (handle, problem)
            setPending(nil)
            if problem == .taken { await refreshSuggestions() }
        }
    }

    private func refreshSuggestions() async {
        guard let answer = await BananaAccount.shared.bookingCall(.booking), answer.status == 200,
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
        refusal = nil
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
            refusal = (handle, .taken)
            setPending(nil)
            return
        }
        setPending(nil)
        var next = state
        next.handle = handle
        next.link = BookingHandle.link(base: site, handle: handle)
        next.suggested = []
        keep(next)
    }
}
