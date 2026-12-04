#if !BANANA_PUBLIC
import Foundation

protocol MailClock: Sendable {
    var now: Date { get }
    func sleep(until deadline: Date) async throws
}

#endif
