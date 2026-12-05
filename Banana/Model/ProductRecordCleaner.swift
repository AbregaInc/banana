#if BANANA_MODULE_FOOD
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum ProductRecordCleaner {
    struct CleanedFields: Equatable, Sendable {
        var name: String
        var brand: String
        var serving: String
        var usedModel: Bool
    }

    static var modelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static func clean(name: String, brand: String, serving: String) async -> CleanedFields {
        guard modelAvailable else {
            return deterministicClean(name: name, brand: brand, serving: serving)
        }

        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                let prompt = """
                Raw name: \(name.prefix(300))
                Raw brand: \(brand.prefix(150))
                Raw serving: \(serving.prefix(150))
                """
                let response = try await session.respond(to: prompt, generating: GeneratedCleanRecord.self)
                return response.content.asCleanedFields(fallbackName: name, fallbackBrand: brand, fallbackServing: serving)
            } catch {
                return deterministicClean(name: name, brand: brand, serving: serving)
            }
        }
        #endif
        return deterministicClean(name: name, brand: brand, serving: serving)
    }

    static func deterministicClean(name: String, brand: String, serving: String) -> CleanedFields {
        let cleanedBrand = BarcodeProductLookup.displayText(brand)

        var cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanedName = strippingLeadingBrand(cleanedName, brand: cleanedBrand)
        cleanedName = strippingPackSizeAndCount(cleanedName)
        cleanedName = collapsingWhitespace(cleanedName)
        cleanedName = BarcodeProductLookup.displayText(cleanedName)
        if cleanedName.isEmpty { cleanedName = BarcodeProductLookup.displayText(name) }

        return CleanedFields(name: cleanedName, brand: cleanedBrand,
                             serving: serving.trimmingCharacters(in: .whitespacesAndNewlines), usedModel: false)
    }

    private static func strippingLeadingBrand(_ name: String, brand: String) -> String {
        guard !brand.isEmpty,
              let range = name.range(of: brand, options: [.caseInsensitive, .diacriticInsensitive, .anchored])
        else { return name }
        let rest = name[range.upperBound...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "-:|,·—").union(.whitespaces))
        return rest.isEmpty ? name : rest
    }

    private static func strippingPackSizeAndCount(_ name: String) -> String {
        let cleaned = packSizePattern.stringByReplacingMatches(
            in: name, options: [], range: NSRange(name.startIndex..., in: name), withTemplate: "")
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-:|,()").union(.whitespaces))
    }

    private static let packSizePattern = try! NSRegularExpression(
        pattern: #"[\s,;:\-–\(]*\b\d+(\.\d+)?\s*-?\s*(ct|count|tabs?|tablets?|capsules?|caps?|vcaps?|softgels?|gummy|gummies|lozenges?|servings?|packs?)\.?\)?\b"#,
        options: [.caseInsensitive])

    private static func collapsingWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static let instructions = """
    You clean up a dietary supplement's name, brand, and serving text pulled from a product \
    database. Fix these exact problems, and nothing else: if the name repeats the brand (the \
    brand will be shown separately, right next to the name), remove that repeated part from the \
    name. Remove pack size and unit counts from the name (e.g. "- 250ct", "150 Tablets 50 \
    Servings") — but never remove a dose amount like "5000 IU" or "400 mg", that is part of the \
    product's identity. If a field is written in ALL CAPITALS, fix its capitalization to normal \
    title case. If the name is already short and generic (e.g. "Fish oil"), leave it exactly as \
    is — do not invent extra detail, a category, or a flavor that wasn't in the source text. \
    Never invent, calculate, or guess a number, dose, or fact that is not already present in the \
    raw text you were given. Keep the serving text as given, just trimmed and formatted.
    """
}

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
@Generable
private struct GeneratedCleanRecord {
    @Guide(description: "The cleaned product name: brand removed if it was repeated, pack size/count removed, capitalization fixed. Never invented or embellished.")
    var name: String
    @Guide(description: "The cleaned brand name, capitalization fixed.")
    var brand: String
    @Guide(description: "The serving text, trimmed and formatted, unchanged in meaning.")
    var serving: String?

    func asCleanedFields(fallbackName: String, fallbackBrand: String, fallbackServing: String) -> ProductRecordCleaner.CleanedFields {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedBrand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedServing = (serving ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(
            name: cleanedName.isEmpty ? fallbackName : cleanedName,
            brand: cleanedBrand.isEmpty ? fallbackBrand : cleanedBrand,
            serving: cleanedServing.isEmpty ? fallbackServing : cleanedServing,
            usedModel: true)
    }
}
#endif
#endif
