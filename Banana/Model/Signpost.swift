import Foundation
import os.signpost

enum Signpost {
    static let log = OSLog(subsystem: "com.boris.banana", category: "perf")

    struct Token {
        let id: OSSignpostID
        let name: StaticString
        let power: PowerTrace.Token
    }

    static func begin(_ name: StaticString) -> Token {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id)
        return Token(id: id, name: name, power: PowerTrace.begin(String(describing: name)))
    }

    static func end(_ token: Token) {
        os_signpost(.end, log: log, name: token.name, signpostID: token.id)
        PowerTrace.end(token.power)
    }
}
