import os

enum Log {
    static let wake = Logger(subsystem: "com.boris.banana", category: "wake")
    static let sync = Logger(subsystem: "com.boris.banana", category: "sync")
    static let travel = Logger(subsystem: "com.boris.banana", category: "travel")
    static let writeBack = Logger(subsystem: "com.boris.banana", category: "writeback")
}
