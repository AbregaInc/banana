import Foundation

enum LocalHostName {
    static var withoutLookup: String {
        var name = [CChar](repeating: 0, count: 256)
        guard gethostname(&name, name.count - 1) == 0 else { return "Banana" }
        let text = String(cString: name)
        return text.isEmpty ? "Banana" : text
    }
}
