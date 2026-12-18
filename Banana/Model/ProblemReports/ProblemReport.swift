import Foundation

struct ProblemReport: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case problem, spike, rating }

    enum Detector: String, Codable, Sendable, CaseIterable {
        case storm, cpu, power, memory, hang
        case metricKitCrash = "metrickit-crash", metricKitHang = "metrickit-hang"
        case metricKitCPU = "metrickit-cpu", metricKitDisk = "metrickit-disk"
    }

    enum Rating: String, Codable, Sendable { case up, down }

    enum Value: Codable, Equatable, Sendable {
        case number(Double), flag(Bool), text(String), list([String])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Bool.self) { self = .flag(v) }
            else if let v = try? c.decode(Double.self) { self = .number(v) }
            else if let v = try? c.decode(String.self) { self = .text(v) }
            else { self = .list(try c.decode([String].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .number(let v): try c.encode(v)
            case .flag(let v): try c.encode(v)
            case .text(let v): try c.encode(v)
            case .list(let v): try c.encode(v)
            }
        }

        var json: Any? {
            switch self {
            case .number(let v): return v.isFinite ? v : nil
            case .flag(let v): return v
            case .text(let v): return v
            case .list(let v): return v
            }
        }
    }

    struct Attachment: Codable, Equatable, Sendable {
        enum Name: String, Codable, Sendable, CaseIterable {
            case screenshot, log, stack, mailHTML = "mail-html", mailPrepared = "mail-prepared", mailPlain = "mail-plain", ai, metricKit = "metrickit"

            var most: Int {
                switch self {
                case .screenshot: 3 * 1024 * 1024
                case .log, .stack, .metricKit: 256 * 1024
                case .mailHTML, .mailPrepared, .mailPlain: 2560 * 1024
                case .ai: 512 * 1024
                }
            }

            var types: [String] {
                switch self {
                case .screenshot: ["image/jpeg", "image/png"]
                case .log, .mailPlain: ["text/plain"]
                case .stack: ["text/plain", "application/json"]
                case .mailHTML: ["text/html"]
                case .mailPrepared, .ai, .metricKit: ["application/json"]
                }
            }
        }
        var name: Name
        var type: String
        var data: Data

        var isAccepted: Bool { !data.isEmpty && data.count <= name.most && name.types.contains(type) }

        static func text(_ name: Name, _ text: String, type: String = "text/plain") -> Attachment? {
            let data = Data(text.utf8)
            guard !data.isEmpty else { return nil }
            return Attachment(name: name, type: type, data: data.count <= name.most ? data : Data(data.suffix(name.most)))
        }

        static func json(_ name: Name, _ value: some Encodable) -> Attachment? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(value), !data.isEmpty, data.count <= name.most else { return nil }
            return Attachment(name: name, type: "application/json", data: data)
        }
    }

    struct Device: Codable, Equatable, Sendable {
        var platform: String
        var channel: String
        var variant: String
        var version: String
        var os: String
        var model: String
    }

    var id: String = UUID().uuidString
    var createdAt = Date()
    var kind: Kind
    var detector: Detector? = nil
    var signature: String? = nil
    var rating: Rating? = nil
    var page: String
    var note: String? = nil
    var numbers: [String: Value] = [:]
    var context: [String: Value] = [:]
    var attachments: [Attachment] = []

    static let pages: Set<String> = ["plan", "mail", "workouts", "sleep", "trends", "nutrition", "notes", "routines",
                                     "library", "review", "assistant", "settings", "other"]

    static let withoutAttachments = "withoutAttachments"

    var sendable: (attachments: [Attachment], leftOut: [String]) {
        var kept: [Attachment] = []
        var leftOut: [String] = []
        for attachment in attachments {
            if attachment.isAccepted, !kept.contains(where: { $0.name == attachment.name }) {
                kept.append(attachment)
            } else {
                leftOut.append(attachment.name.rawValue)
            }
        }
        return (kept, leftOut)
    }

    func withoutAttachments(_ names: [String]) -> ProblemReport {
        guard !names.isEmpty else { return self }
        var report = self
        var listed: [String] = []
        if case .list(let earlier)? = context[Self.withoutAttachments] { listed = earlier }
        for name in names where !listed.contains(name) { listed.append(name) }
        report.context[Self.withoutAttachments] = .list(listed)
        return report
    }

    func body(device: Device) -> Data? {
        let sendable = sendable
        let report = withoutAttachments(sendable.leftOut)
        var json: [String: Any] = [
            "id": id, "kind": kind.rawValue, "page": Self.pages.contains(page) ? page : "other",
            "platform": device.platform, "channel": device.channel, "variant": device.variant,
            "version": device.version, "os": device.os, "device": String(device.model.prefix(80)),
            "numbers": numbers.compactMapValues(\.json), "context": report.context.compactMapValues(\.json),
        ]
        if let detector { json["detector"] = detector.rawValue }
        if let signature { json["signature"] = String(signature.prefix(300)) }
        if let rating { json["rating"] = rating.rawValue }
        if let note = note.map(Self.serviceNote), !note.isEmpty { json["note"] = note }
        if !sendable.attachments.isEmpty {
            json["attachments"] = sendable.attachments.map { ["name": $0.name.rawValue, "type": $0.type, "data": $0.data.base64EncodedString()] }
        }
        guard JSONSerialization.isValidJSONObject(json) else { return nil }
        return try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    static let mostNote = 4000

    static func serviceNote(_ note: String) -> String {
        let allowed = note.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !refusedByService($0) }
        let text = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines)
        var units = 0
        var end = text.startIndex
        for index in text.indices {
            units += text[index].utf16.count
            guard units <= mostNote else { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    private static func refusedByService(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: true
        default: false
        }
    }

    var size: Int { attachments.reduce(0) { $0 + $1.data.count } + (note?.utf8.count ?? 0) + 512 }
}

struct ProblemReportAllowance: Codable, Equatable, Sendable {
    static let perDay = 3
    private(set) var sent: [String: [String: Int]] = [:]

    mutating func take(_ key: String, now: Date, calendar: Calendar = .current, limit: Int = perDay) -> Bool {
        let day = Self.day(now, calendar: calendar)
        if sent.keys.contains(where: { $0 != day }) { sent = sent.filter { $0.key == day } }
        let count = sent[day]?[key] ?? 0
        guard count < limit else { return false }
        sent[day, default: [:]][key] = count + 1
        return true
    }

    static func day(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

extension ProblemReport {
    static func hangNumbers(seconds: Double, onScreen: Bool) -> [String: Value] {
        ["seconds": .number((seconds * 10).rounded() / 10), "foreground": .flag(onScreen)]
    }
}
