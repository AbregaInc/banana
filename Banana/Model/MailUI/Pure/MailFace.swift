#if !BANANA_PUBLIC
import Foundation

struct MailFace: Equatable, Hashable, Sendable {
    var initial: String
    var hue: Int
    var address: String

    static let hueCount = 10

    init(_ person: MailPerson) {
        initial = Self.initial(name: person.name, address: person.address)
        hue = Self.hue(person.address)
        address = MailSenderImages.key(person.address)
    }

    init(initial: String, hue: Int, address: String = "") {
        self.initial = initial
        self.hue = hue
        self.address = address
    }

    static func initial(name: String?, address: String) -> String {
        for text in [name ?? "", address] {
            if let letter = text.first(where: \.isLetter) { return String(letter).uppercased() }
        }
        return "?"
    }

    static func hue(_ address: String) -> Int {
        var hash: UInt32 = 5381
        for byte in address.lowercased().utf8 { hash = (hash &* 33) ^ UInt32(byte) }
        return Int(hash % UInt32(hueCount))
    }

    static func participant(in people: [MailPerson]) -> MailPerson? {
        people.first(where: { !$0.isMe }) ?? people.first
    }

    static func of(_ people: [MailPerson]) -> MailFace? {
        participant(in: people).map(MailFace.init)
    }
}

#endif
