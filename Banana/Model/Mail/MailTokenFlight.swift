#if !BANANA_PUBLIC
import Foundation

actor MailTokenFlight {

    typealias Minted = (value: String, expiresAt: Date, scopes: Set<String>?)

    typealias Mint = @Sendable (String) async throws -> Minted

    static let renewalMargin: TimeInterval = 60

    private struct Cached {
        var token: MailAccessToken
        var expiresAt: Date
    }

    private struct Flight {
        let id: Int
        let task: Task<MailAccessToken, Error>
    }

    private let mint: Mint
    private let clock: MailClock

    private var cached: [String: Cached] = [:]
    private var flights: [String: Flight] = [:]
    private var rejected: Set<String> = []
    private var waiting: [String: Int] = [:]
    private var flightsStarted = 0

    init(clock: MailClock, mint: @escaping Mint) {
        self.clock = clock
        self.mint = mint
    }

    func token(for account: String) async throws -> MailAccessToken {
        if rejected.contains(account) { throw MailAccessError.rejected }
        if let hit = cached[account], hit.expiresAt.timeIntervalSince(clock.now) > Self.renewalMargin {
            return hit.token
        }

        let flight = flights[account] ?? startFlight(for: account)
        waiting[account, default: 0] += 1
        defer { waiting[account, default: 0] -= 1 }
        return try await flight.task.value
    }

    func drop(account: String) {
        cached[account] = nil
    }

    func forget(account: String) {
        cached[account] = nil
        rejected.remove(account)
        flights[account] = nil
    }

    func cancelMint(account: String) {
        flights[account]?.task.cancel()
    }

    func waitingCallers(for account: String) -> Int {
        waiting[account] ?? 0
    }

    private func startFlight(for account: String) -> Flight {
        flightsStarted += 1
        let id = flightsStarted
        let mint = self.mint
        let task = Task<MailAccessToken, Error> {
            do {
                let minted = try await mint(account)
                return self.finished(account, flight: id, minted)
            } catch {
                self.failed(account, flight: id, error)
                throw error
            }
        }
        let flight = Flight(id: id, task: task)
        flights[account] = flight
        return flight
    }

    private func finished(_ account: String, flight id: Int, _ minted: Minted) -> MailAccessToken {
        let token = MailAccessToken(value: minted.value, scopes: minted.scopes)
        if flights[account]?.id == id {
            flights[account] = nil
            cached[account] = Cached(token: token, expiresAt: minted.expiresAt)
        }
        return token
    }

    private func failed(_ account: String, flight id: Int, _ error: Error) {
        guard flights[account]?.id == id else { return }
        flights[account] = nil
        if (error as? MailAccessError) == .rejected { rejected.insert(account) }
    }
}

#endif
