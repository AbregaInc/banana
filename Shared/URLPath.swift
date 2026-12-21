import Foundation

extension URL {
    var decodedPathWithoutTrailingSlashes: String {
        let decoded = path(percentEncoded: false)
        guard decoded.last == "/" else { return decoded }
        var result = decoded[...]
        while result.last == "/" {
            result.removeLast()
        }
        return result.isEmpty ? "/" : String(result)
    }
}
