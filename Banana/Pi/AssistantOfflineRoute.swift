import Foundation

enum AssistantOfflineChoice: String, Codable, Equatable, Sendable, CaseIterable {
    case answerOnDevice
    case sendWhenMacIsBack

    static let defaultsKey = "assistant.offlineChoice"
    static let initial: AssistantOfflineChoice = .answerOnDevice

    var other: AssistantOfflineChoice {
        self == .answerOnDevice ? .sendWhenMacIsBack : .answerOnDevice
    }

    var identifier: String {
        self == .answerOnDevice ? "assistant.offline.answerHere" : "assistant.offline.sendLater"
    }

    func title(deviceName: String) -> String {
        switch self {
        case .answerOnDevice: "Answer on this \(AssistantOfflineCopy.device(deviceName))"
        case .sendWhenMacIsBack: "Send when Mac is back"
        }
    }

    static func remembered(in defaults: UserDefaults, key: String = defaultsKey) -> AssistantOfflineChoice? {
        defaults.string(forKey: key).flatMap(AssistantOfflineChoice.init(rawValue:))
    }

    func remember(in defaults: UserDefaults, key: String = AssistantOfflineChoice.defaultsKey) {
        defaults.set(rawValue, forKey: key)
    }
}

enum AssistantOfflineCopy {
    static let waiting = "Waiting for Mac"
    static let cancel = "Cancel"
    static let redo = "Redo on Mac"
    static let unavailable = "Mac unavailable"

    static func device(_ deviceName: String) -> String {
        deviceName.caseInsensitiveCompare("iPhone") == .orderedSame ? "phone" : deviceName
    }

    static func answered(deviceName: String) -> String {
        "Answered on this \(device(deviceName))"
    }
}

enum AssistantPhoneAnswerFollowUp: Equatable, Sendable {
    case redoOnMac
    case macUnavailable
    case none

    static func of(_ answer: AssistantOfflineLedger.PhoneAnswer, macReachable: Bool) -> Self {
        guard !answer.redone else { return .none }
        return macReachable ? .redoOnMac : .macUnavailable
    }
}

enum AssistantRoute: Equatable, Sendable {
    case send
    case offer(primary: AssistantOfflineChoice, remembered: Bool)

    static func selectionUsesMac(isPaired: Bool, isDiagnostic: Bool, keptOnDevice: Bool) -> Bool {
        isPaired && !isDiagnostic && !keptOnDevice
    }

    static func resolve(selectionUsesMac: Bool, macReachable: Bool, remembered: AssistantOfflineChoice?) -> AssistantRoute {
        guard selectionUsesMac, !macReachable else { return .send }
        return .offer(primary: remembered ?? AssistantOfflineChoice.initial, remembered: remembered != nil)
    }

    var offersChoice: Bool { self != .send }

    var choices: [AssistantOfflineChoice] {
        guard case .offer(let primary, _) = self else { return [] }
        return [primary, primary.other]
    }

    var primary: AssistantOfflineChoice? {
        guard case .offer(let primary, _) = self else { return nil }
        return primary
    }

    var returnKeyChoice: AssistantOfflineChoice? {
        guard case .offer(let primary, true) = self else { return nil }
        return primary
    }
}

struct AssistantOfflineLedger: Codable, Equatable, Sendable {
    struct Waiting: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var conversation: String
        var text: String
    }

    struct PhoneAnswer: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var conversation: String
        var text: String
        var after: String?
        var message: String?
        var redone = false
    }

    struct Entry: Equatable, Sendable {
        var id: String
        var role: String
        var text: String
    }

    static let answerLimit = 200

    private(set) var waiting: [Waiting] = []
    private(set) var phoneAnswers: [PhoneAnswer] = []

    var isEmpty: Bool { waiting.isEmpty && phoneAnswers.isEmpty }

    func waiting(in conversation: String?) -> [Waiting] {
        guard let conversation else { return [] }
        return waiting.filter { $0.conversation == conversation }
    }

    func phoneAnswer(forMessage message: String, in conversation: String?) -> PhoneAnswer? {
        guard let conversation else { return nil }
        return phoneAnswers.last { $0.conversation == conversation && $0.message == message }
    }

    @discardableResult
    mutating func enqueue(id: String, conversation: String, text: String) -> Waiting? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !conversation.isEmpty, !words.isEmpty, !waiting.contains(where: { $0.id == id }) else { return nil }
        let item = Waiting(id: id, conversation: conversation, text: words)
        waiting.append(item)
        return item
    }

    @discardableResult
    mutating func cancel(_ id: String) -> Waiting? {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
        return waiting.remove(at: index)
    }

    func next(macReachable: Bool) -> Waiting? {
        macReachable ? waiting.first : nil
    }

    mutating func handedToMac(_ id: String) {
        waiting.removeAll { $0.id == id }
    }

    mutating func answeringOnDevice(id: String, conversation: String, text: String, after: String?) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !conversation.isEmpty, !words.isEmpty else { return }
        waiting.removeAll { $0.id == id }
        phoneAnswers.removeAll { $0.id == id || ($0.conversation == conversation && $0.message == nil) }
        phoneAnswers.append(PhoneAnswer(id: id, conversation: conversation, text: words, after: after))
        if phoneAnswers.count > Self.answerLimit { phoneAnswers.removeFirst(phoneAnswers.count - Self.answerLimit) }
    }

    mutating func settle(conversation: String, entries: [Entry]) {
        guard let index = phoneAnswers.lastIndex(where: { $0.conversation == conversation && $0.message == nil }) else { return }
        let pending = phoneAnswers[index]
        let known = pending.after.flatMap { mark in entries.firstIndex { $0.id == mark } }
        guard let asked = entries.lastIndex(where: { $0.role == "user" }),
              known.map({ asked > $0 }) ?? true,
              entries[asked].text.trimmingCharacters(in: .whitespacesAndNewlines) == pending.text else { return }
        let turn = entries[entries.index(after: asked)...]
        guard let reply = turn.last(where: { !Self.unlabelledRoles.contains($0.role) }) else {
            phoneAnswers.remove(at: index)
            return
        }
        phoneAnswers[index].message = reply.id
    }

    private static let unlabelledRoles: Set<String> = ["user", "activity", "error"]

    @discardableResult
    mutating func redoOnMac(_ answer: String, id: String) -> Waiting? {
        guard let index = phoneAnswers.firstIndex(where: { $0.id == answer }), !phoneAnswers[index].redone,
              let item = enqueue(id: id, conversation: phoneAnswers[index].conversation, text: phoneAnswers[index].text) else { return nil }
        phoneAnswers[index].redone = true
        return item
    }

    mutating func forget(conversation: String) {
        waiting.removeAll { $0.conversation == conversation }
        phoneAnswers.removeAll { $0.conversation == conversation }
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    static func decoded(_ data: Data?) -> AssistantOfflineLedger {
        guard let data, let ledger = try? JSONDecoder().decode(AssistantOfflineLedger.self, from: data) else { return AssistantOfflineLedger() }
        return ledger
    }
}
