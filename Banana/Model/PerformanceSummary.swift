import Foundation

struct PerformanceSummary: Codable, Equatable, Sendable {
    var fields: [String: String]
    var count: Int = 1

    static let tools: Set<String> = ["check_reply", "read_thread", "read_attachments", "check_time", "prepare_event_rsvp", "app_workspace", "nutrition_view", "filter_nutrition", "prepare_meal", "prepare_event", "prepare_task", "prepare_mail_reply", "check_calendar_interval", "check_time_from_mail", "create_note", "day_plan", "find_free_time", "list_calendar_events", "list_notes", "list_tasks", "read_booking_link", "read_mail_attachments", "read_mail_inbox", "read_mail_thread", "read_note", "read_nutrients", "read_personal_context", "read_podcasts", "read_routines", "read_sleep_health", "read_weather", "read_workouts", "run_sandbox", "search_app", "search_contacts", "search_mail"]
    static let models: Set<String> = ["qwen3.5-4b-4bit", "gemma-4-26b-a4b-it-4bit", "nemotron-3.5-bolt-e4b-optiq-4bit", "qwen3.8-27b-4bit", "apple-foundation"]

    static func collectedFields(_ fields: [String: String]) -> [String: String] {
        let keys: Set<String> = ["schema", "operation", "name", "outcome", "memory", "thermal", "lowPower",
            "duration", "ttft", "prefill", "decode", "inputBytes", "outputBytes", "promptTokens", "outputTokens",
            "cachedTokens", "contextLimit", "outputLimit", "engine", "thinking", "adapter", "recovery", "runtime",
            "quantization", "chip", "chipClass", "hasInput", "hasOutput", "modelCalls", "toolCalls"]
        return fields.filter { keys.contains($0.key) }
    }

    static func chip(_ brand: String) -> (String, String) {
        let words = brand.split(separator: " ")
        guard words.first == "Apple", words.count >= 2 else { return ("other", "other") }
        let family = String(words[1])
        guard ["M1", "M2", "M3", "M4", "M5", "M6", "A15", "A16", "A17", "A18", "A19", "A20"].contains(family) else { return ("other", "other") }
        let variant = words.contains("Ultra") ? "ultra" : words.contains("Max") ? "max" : words.contains("Pro") ? "pro" : "base"
        return (family, variant)
    }

    static func size(_ value: Int?) -> String {
        guard let value, value >= 0 else { return "unknown" }
        switch value {
        case 0: return "0"
        case 1...256: return "1-256"
        case 257...1024: return "257-1024"
        case 1025...4096: return "1025-4096"
        case 4097...16384: return "4097-16384"
        case 16385...65536: return "16385-65536"
        default: return "65537+"
        }
    }

    static func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "unknown" }
        switch value {
        case ..<10: return "lt10"
        case ..<50: return "10-49"
        case ..<100: return "50-99"
        case ..<500: return "100-499"
        case ..<1000: return "500-999"
        case ..<5000: return "1000-4999"
        case ..<15000: return "5000-14999"
        case ..<60000: return "15000-59999"
        default: return "60000+"
        }
    }

    static func calls(_ value: Int) -> String {
        switch value {
        case ...0: return "0"
        case 1: return "1"
        case 2: return "2"
        case 3...5: return "3-5"
        case 6...10: return "6-10"
        default: return "11+"
        }
    }

    static func firstToken(_ milliseconds: Int?, streaming: Bool) -> String {
        guard streaming else { return "buffered" }
        return self.milliseconds(milliseconds.map(Double.init))
    }

    static func decodeRate(reported: Double?, completionTokens: Int?, totalMs: Int, firstTokenMs: Int?) -> Double? {
        if let reported, reported.isFinite, reported > 0 { return reported }
        guard let completionTokens, completionTokens > 1, let firstTokenMs, firstTokenMs >= 0,
              totalMs - firstTokenMs >= 15 else { return nil }
        return Double(completionTokens - 1) * 1000 / Double(totalMs - firstTokenMs)
    }

    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    static func model(_ value: String?) -> String {
        guard let value, models.contains(value) else { return "other" }
        return value
    }

    static func providerModel(_ raw: String) -> String {
        let input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        return input?["backend"] == nil ? "apple-foundation" : model(input?["modelId"] as? String)
    }

    static func tool(_ raw: String) -> String {
        let input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        guard let name = input?["name"] as? String, tools.contains(name) else { return "other" }
        return name
    }

    static let mostKinds = 128
    static let mostCount = 10000

    static func merged(_ pending: [PerformanceSummary], _ item: PerformanceSummary) -> (summaries: [PerformanceSummary], lost: Int) {
        var result = pending
        if let index = result.firstIndex(where: { $0.fields == item.fields }) {
            let total = result[index].count + item.count
            result[index].count = min(mostCount, total)
            return (result, total - result[index].count)
        }
        guard result.count < mostKinds else { return (result, item.count) }
        result.append(item)
        return (result, 0)
    }
}
