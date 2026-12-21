#if BANANA_MODULE_FOOD
import Foundation
import OSLog
import SQLite3

struct BarcodeProduct: Equatable, Codable, Sendable {
    var barcode: String
    var name: String
    var serving: String
    var macros: NutritionMacros?
    var nameSource: ProductDataSource?
    var servingSource: ProductDataSource?
    var nameCleanedByModel: Bool?
    var ingredients: [String]?
    var per100g: NutritionMacros?
    var packageGrams: Double?
    var servingStated: Bool?
}

enum ProductDataSource: String, Codable, Hashable, Sendable {
    case bundledCatalog
    case openFoodFacts
    case dsld
    case upcItemDB

    var displayName: String {
        switch self {
        case .bundledCatalog: return "Banana's bundled catalog"
        case .openFoodFacts: return "Open Food Facts"
        case .dsld: return "NIH's supplement label database"
        case .upcItemDB: return "UPCitemdb"
        }
    }
}

enum BarcodeLookupOutcome: Equatable, Sendable {
    case foundLocally(BarcodeProduct)
    case foundOnline(BarcodeProduct)
    case notFound
    case networkError
    case rateLimited
}

enum BarcodeProductLookup {
    enum LookupError: LocalizedError {
        case invalidBarcode
        case catalogUnavailable
        case queryFailed

        var errorDescription: String? {
            switch self {
            case .invalidBarcode: return "That code is not a supported product barcode."
            case .catalogUnavailable: return "The local product catalog is unavailable."
            case .queryFailed: return "The local product catalog could not be read."
            }
        }
    }

    private static let log = Logger(subsystem: "com.boris.banana", category: "barcode")

    static func lookup(_ rawBarcode: String) async throws -> BarcodeLookupOutcome {
        let barcode = try normalizedBarcode(rawBarcode)

        guard let databaseURL = Bundle.main.url(forResource: "BarcodeProducts", withExtension: "sqlite") else {
            log.error("barcode \(barcode, privacy: .public): bundled catalog missing from bundle")
            throw LookupError.catalogUnavailable
        }
        if let product = try await Task.detached(priority: .userInitiated, operation: {
            try lookup(barcode, databaseURL: databaseURL)
        }).value {
            log.notice("barcode \(barcode, privacy: .public): found locally")
            return .foundLocally(product)
        }

        if let cached = await Task.detached(priority: .userInitiated, operation: {
            BarcodeNetworkCache.product(for: barcode)
        }).value {
            log.notice("barcode \(barcode, privacy: .public): found online (cached)")
            return .foundOnline(cached)
        }

        async let offFetch = fetchFromOpenFoodFacts(barcode)
        async let dsldFetch = fetchFromDSLD(barcode)
        let (off, dsld) = await (offFetch, dsldFetch)

        var raw: [RawProductFields] = []
        var sawNetworkError = false
        for result in [off, dsld] {
            switch result {
            case .found(let fields): raw.append(fields)
            case .error: sawNetworkError = true
            case .notFound, .rateLimited: break
            }
        }

        if let merged = mergeFields(raw) {
            let product = await finishedProduct(barcode: barcode, merged: merged)
            await Task.detached(priority: .utility) { BarcodeNetworkCache.store(product) }.value
            log.notice("barcode \(barcode, privacy: .public): found online (\(merged.nameSource.rawValue, privacy: .public))")
            return .foundOnline(product)
        }

        switch await fetchFromUPCItemDB(barcode) {
        case .found(let fields):
            let merged = mergeFields([fields]) ?? MergedProductFields(
                name: fields.name, nameSource: .upcItemDB, brand: fields.brand,
                serving: fields.serving ?? "1 serving", servingSource: .upcItemDB, macros: nil)
            let product = await finishedProduct(barcode: barcode, merged: merged)
            await Task.detached(priority: .utility) { BarcodeNetworkCache.store(product) }.value
            log.notice("barcode \(barcode, privacy: .public): found online (upcItemDB)")
            return .foundOnline(product)
        case .rateLimited:
            log.notice("barcode \(barcode, privacy: .public): UPCitemdb rate-limited")
            return .rateLimited
        case .error:
            sawNetworkError = true
            return .networkError
        case .notFound:
            if sawNetworkError {
                log.error("barcode \(barcode, privacy: .public): lookup failed")
                return .networkError
            }
            log.notice("barcode \(barcode, privacy: .public): not found in any source")
            return .notFound
        }
    }

    private static func finishedProduct(barcode: String, merged: MergedProductFields) async -> BarcodeProduct {
        let cleaned = await ProductRecordCleaner.clean(name: merged.name, brand: merged.brand, serving: merged.serving)
        var serving = displayServing(cleaned.serving)
        var macros = merged.macros
        var servingStated: Bool?
        if let per100g = merged.per100g {
            let worked = servingAndMacros(per100g: per100g, serving: merged.servingStated ? serving : nil,
                                          servingGrams: merged.servingGrams)
            serving = worked.serving
            macros = worked.macros
            servingStated = worked.stated ? nil : false
        }
        return BarcodeProduct(
            barcode: barcode,
            name: combinedName(brand: cleaned.brand, product: cleaned.name),
            serving: serving,
            macros: macros,
            nameSource: merged.nameSource,
            servingSource: merged.servingSource,
            nameCleanedByModel: cleaned.usedModel,
            ingredients: merged.ingredients.isEmpty ? nil : merged.ingredients,
            per100g: merged.per100g,
            packageGrams: merged.packageGrams,
            servingStated: servingStated)
    }

    static func normalizedBarcode(_ raw: String) throws -> String {
        guard raw.allSatisfy(\.isNumber), raw.count >= 8, raw.count <= 14 else {
            log.notice("barcode scan: not a recognised product barcode format")
            throw LookupError.invalidBarcode
        }
        return raw
    }

    static func lookup(_ normalizedBarcode: String, databaseURL: URL) throws -> BarcodeProduct? {
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path(percentEncoded: false), &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let database else { throw LookupError.catalogUnavailable }
        defer { sqlite3_close(database) }

        let sql = "SELECT barcode, name, brand, serving, calories, protein, carbs, fat FROM products WHERE barcode = ? LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw LookupError.queryFailed }
        defer { sqlite3_finalize(statement) }

        for candidate in barcodeCandidates(normalizedBarcode) {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            guard sqlite3_bind_text(statement, 1, candidate, -1, SQLITE_TRANSIENT) == SQLITE_OK else {
                throw LookupError.queryFailed
            }
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                let barcode = text(statement, column: 0)
                let rawName = text(statement, column: 1)
                let brand = text(statement, column: 2)
                let serving = displayServing(text(statement, column: 3))
                return BarcodeProduct(
                    barcode: barcode,
                    name: combinedName(brand: brand, product: rawName),
                    serving: serving,
                    macros: .init(
                        calories: sqlite3_column_double(statement, 4),
                        proteinGrams: sqlite3_column_double(statement, 5),
                        carbohydrateGrams: sqlite3_column_double(statement, 6),
                        fatGrams: sqlite3_column_double(statement, 7)).sanitized,
                    nameSource: .bundledCatalog,
                    servingSource: .bundledCatalog,
                    nameCleanedByModel: nil)
            case SQLITE_DONE:
                continue
            default:
                throw LookupError.queryFailed
            }
        }
        return nil
    }

    struct RawProductFields: Equatable, Sendable {
        var source: ProductDataSource
        var name: String
        var brand: String
        var serving: String?
        var macros: NutritionMacros?
        var ingredients: [String] = []
        var per100g: NutritionMacros? = nil
        var servingGrams: Double? = nil
        var packageGrams: Double? = nil
    }

    struct MergedProductFields: Equatable, Sendable {
        var name: String
        var nameSource: ProductDataSource
        var brand: String
        var serving: String
        var servingSource: ProductDataSource
        var macros: NutritionMacros?
        var ingredients: [String] = []
        var per100g: NutritionMacros? = nil
        var servingGrams: Double? = nil
        var packageGrams: Double? = nil
        var servingStated = true
    }

    static func mergeFields(_ results: [RawProductFields]) -> MergedProductFields? {
        guard !results.isEmpty else { return nil }
        let dsldFirst = results.sorted { rank(dsldFirst: true, $0) < rank(dsldFirst: true, $1) }
        let offFirst = results.sorted { rank(dsldFirst: false, $0) < rank(dsldFirst: false, $1) }

        func firstNonEmpty(_ ordered: [RawProductFields], _ field: (RawProductFields) -> String?) -> (String, ProductDataSource)? {
            for candidate in ordered {
                if let value = field(candidate), !value.isEmpty { return (value, candidate.source) }
            }
            return nil
        }

        guard let (name, nameSource) = firstNonEmpty(dsldFirst, { $0.name }) else { return nil }
        let brand = firstNonEmpty(dsldFirst, { $0.brand })?.0 ?? ""
        let serving = firstNonEmpty(offFirst, { $0.serving })
        let macros = results.first { $0.macros != nil }?.macros
        let ingredients = results.first { !$0.ingredients.isEmpty }?.ingredients ?? []
        let nutrition = results.first { $0.per100g != nil }

        return MergedProductFields(
            name: name, nameSource: nameSource, brand: brand,
            serving: serving?.0 ?? "1 serving", servingSource: serving?.1 ?? nameSource,
            macros: macros, ingredients: ingredients,
            per100g: nutrition?.per100g, servingGrams: nutrition?.servingGrams,
            packageGrams: results.compactMap(\.packageGrams).first, servingStated: serving != nil)
    }

    static func servingAndMacros(per100g: NutritionMacros, serving: String?, servingGrams: Double?)
        -> (serving: String, macros: NutritionMacros, stated: Bool) {
        if let serving, !serving.isEmpty, let grams = grams(in: serving) ?? servingGrams, grams > 0 {
            let factor = grams / 100
            return (serving,
                    NutritionMacros(calories: per100g.calories * factor, proteinGrams: per100g.proteinGrams * factor,
                                    carbohydrateGrams: per100g.carbohydrateGrams * factor,
                                    fatGrams: per100g.fatGrams * factor),
                    true)
        }
        return ("100 g", per100g, false)
    }

    static func grams(in text: String) -> Double? {
        let lower = text.lowercased()
        guard let range = lower.range(of: #"(\d+(?:\.\d+)?)\s*(?:g|grams?)\b"#, options: .regularExpression) else { return nil }
        let digits = lower[range].prefix { $0.isNumber || $0 == "." }
        guard let grams = Double(digits), grams > 0 else { return nil }
        return grams
    }

    private static func rank(dsldFirst: Bool, _ fields: RawProductFields) -> Int {
        switch fields.source {
        case .dsld: return dsldFirst ? 0 : 1
        case .openFoodFacts: return dsldFirst ? 1 : 0
        case .bundledCatalog, .upcItemDB: return 2
        }
    }

    private enum NetworkFetchResult {
        case found(RawProductFields)
        case notFound
        case error
        case rateLimited
    }

    private static let requestTimeout: TimeInterval = 10

    private static let userAgent = "Banana/1.0 (+https://bananatheapp.com)"

    private static func fetchFromOpenFoodFacts(_ barcode: String) async -> NetworkFetchResult {
        guard let url = URL(string:
            "https://world.openfoodfacts.org/api/v2/product/\(barcode).json"
            + "?fields=code,product_name,brands,quantity,product_quantity,serving_size,serving_quantity,nutriments"
        ) else { return .error }

        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .error
        }

        guard let http = response as? HTTPURLResponse else { return .error }
        if http.statusCode == 404 { return .notFound }
        guard (200..<300).contains(http.statusCode) else { return .error }

        guard let fields = parseOpenFoodFactsRawFields(data) else { return .notFound }
        return .found(fields)
    }

    private struct OpenFoodFactsResponse: Decodable {
        let status: Int
        let product: Product?

        struct Product: Decodable {
            let productName: String?
            let brands: String?
            let quantity: String?
            let servingSize: String?
            let nutriments: Nutriments?
            let servingQuantity: Number?
            let productQuantity: Number?

            enum CodingKeys: String, CodingKey {
                case productName = "product_name"
                case brands, quantity
                case servingSize = "serving_size"
                case nutriments
                case servingQuantity = "serving_quantity"
                case productQuantity = "product_quantity"
            }

            var per100g: NutritionMacros? {
                nutriments.flatMap { nutriments -> NutritionMacros? in
                    guard let calories = nutriments.caloriesPer100g else { return nil }
                    return NutritionMacros(
                        calories: calories,
                        proteinGrams: nutriments.proteinPer100g ?? 0,
                        carbohydrateGrams: nutriments.carbohydratePer100g ?? 0,
                        fatGrams: nutriments.fatPer100g ?? 0
                    ).sanitized
                }
            }

            var statedServing: String? {
                let own = servingSize.flatMap { $0.isEmpty ? nil : $0 }
                if per100g != nil { return own }
                return own ?? quantity.flatMap { $0.isEmpty ? nil : $0 }
            }

            var packageGrams: Double? {
                if let grams = productQuantity?.value, grams > 0 { return grams }
                return quantity.flatMap(BarcodeProductLookup.grams(in:))
            }
        }

        struct Number: Decodable {
            let value: Double?

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Double.self) {
                    value = number
                } else if let text = try? container.decode(String.self) {
                    value = Double(text)
                } else {
                    value = nil
                }
            }
        }

        struct Nutriments: Decodable {
            let caloriesPer100g: Double?
            let proteinPer100g: Double?
            let carbohydratePer100g: Double?
            let fatPer100g: Double?

            enum CodingKeys: String, CodingKey {
                case caloriesPer100g = "energy-kcal_100g"
                case proteinPer100g = "proteins_100g"
                case carbohydratePer100g = "carbohydrates_100g"
                case fatPer100g = "fat_100g"
            }
        }
    }

    static func parseOpenFoodFactsResponse(_ data: Data, barcode: String) -> BarcodeProduct? {
        guard let response = try? JSONDecoder().decode(OpenFoodFactsResponse.self, from: data),
              response.status == 1,
              let product = response.product else { return nil }

        let name = combinedName(brand: product.brands ?? "", product: product.productName ?? "")
        guard !name.isEmpty else { return nil }

        var serving = displayServing(product.statedServing ?? "1 serving")
        var macros: NutritionMacros?
        var servingStated: Bool?
        if let per100g = product.per100g {
            let worked = servingAndMacros(per100g: per100g, serving: product.statedServing.map(displayServing),
                                          servingGrams: product.servingQuantity?.value)
            serving = worked.serving
            macros = worked.macros
            servingStated = worked.stated ? nil : false
        }

        return BarcodeProduct(barcode: barcode, name: name, serving: serving, macros: macros,
                              nameSource: .openFoodFacts, servingSource: .openFoodFacts, nameCleanedByModel: nil,
                              per100g: product.per100g, packageGrams: product.packageGrams, servingStated: servingStated)
    }

    static func parseOpenFoodFactsRawFields(_ data: Data) -> RawProductFields? {
        guard let response = try? JSONDecoder().decode(OpenFoodFactsResponse.self, from: data),
              response.status == 1, let product = response.product else { return nil }

        let name = displayText(product.productName ?? "")
        let brand = displayText(product.brands ?? "")
        guard !name.isEmpty || !brand.isEmpty else { return nil }

        return RawProductFields(source: .openFoodFacts, name: name, brand: brand, serving: product.statedServing,
                                macros: nil, per100g: product.per100g, servingGrams: product.servingQuantity?.value,
                                packageGrams: product.packageGrams)
    }

    static func dsldSearchQuery(forBarcode barcode: String) -> String? {
        guard let upcA12 = upcA12Digits(from: barcode) else { return nil }
        let digits = Array(upcA12)
        let grouped = "\(digits[0]) \(String(digits[1...5])) \(String(digits[6...10])) \(digits[11])"
        return "\"\(grouped)\""
    }

    static func dsldSearchURL(forBarcode barcode: String) -> URL? {
        guard let query = dsldSearchQuery(forBarcode: barcode) else { return nil }
        var components = URLComponents(string: "https://api.ods.od.nih.gov/dsld/v9/search-filter")
        components?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "status", value: "2")]
        return components?.url
    }

    private static func upcA12Digits(from barcode: String) -> String? {
        guard barcode.allSatisfy(\.isNumber) else { return nil }
        if barcode.count == 12 { return barcode }
        if barcode.count == 13, barcode.hasPrefix("0") { return String(barcode.dropFirst()) }
        return nil
    }

    static func matchesDSLDUpcSku(_ upcSku: String, barcode: String) -> Bool {
        let skuDigits = upcSku.filter(\.isNumber)
        guard !skuDigits.isEmpty else { return false }
        var acceptable: Set<String> = [barcode]
        if let a12 = upcA12Digits(from: barcode) { acceptable.insert(a12) }
        if barcode.count == 12 { acceptable.insert("0" + barcode) }
        return acceptable.contains(skuDigits)
    }

    private struct DSLDSearchResponse: Decodable {
        struct Hit: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "_id" }
        }
        let hits: [Hit]
    }

    struct DSLDLabelResponse: Decodable {
        let upcSku: String?
        let fullName: String?
        let brandName: String?
        let servingSizes: [ServingSize]?
        let ingredientRows: [IngredientRow]?

        struct IngredientRow: Decodable {
            let name: String?
            let ingredientGroup: String?
            let category: String?
            let nestedRows: [IngredientRow]?
        }

        struct ServingSize: Decodable {
            let minQuantity: Double?
            let maxQuantity: Double?
            let unit: String?
            let notes: String?
        }
    }

    static func parseDSLDLabelResponse(_ data: Data, barcode: String) -> RawProductFields? {
        guard let label = try? JSONDecoder().decode(DSLDLabelResponse.self, from: data),
              let upcSku = label.upcSku, matchesDSLDUpcSku(upcSku, barcode: barcode) else { return nil }

        let name = (label.fullName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let serving = label.servingSizes?.first.map(dsldServingDisplay)
        return RawProductFields(source: .dsld, name: name, brand: label.brandName ?? "",
                                serving: serving, macros: nil,
                                ingredients: dsldIngredients(label.ingredientRows))
    }

    static func dsldIngredients(_ rows: [DSLDLabelResponse.IngredientRow]?) -> [String] {
        guard let rows else { return [] }
        var found: [String] = []
        for row in rows {
            let label = (row.ingredientGroup?.isEmpty == false ? row.ingredientGroup : row.name) ?? ""
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !found.contains(trimmed) { found.append(trimmed) }
            for nested in dsldIngredients(row.nestedRows) where !found.contains(nested) {
                found.append(nested)
            }
        }
        return found
    }

    static func dsldServingPhrase(_ labelData: Data) -> String {
        guard let label = try? JSONDecoder().decode(DSLDLabelResponse.self, from: labelData),
              let serving = label.servingSizes?.first else { return "" }
        return dsldServingDisplay(serving)
    }

    private static func dsldServingDisplay(_ serving: DSLDLabelResponse.ServingSize) -> String {
        guard let minQuantity = serving.minQuantity else { return "" }
        let maxQuantity = serving.maxQuantity ?? minQuantity
        let quantityText = minQuantity == maxQuantity
            ? formattedQuantity(minQuantity)
            : "\(formattedQuantity(minQuantity))–\(formattedQuantity(maxQuantity))"
        let unit = serving.unit ?? ""
        var text = unit.isEmpty ? quantityText : "\(quantityText) \(unit)"
        if let notes = serving.notes, !notes.isEmpty { text += " (\(notes))" }
        return text
    }

    private static func formattedQuantity(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
    }

    private static func fetchFromDSLD(_ barcode: String) async -> NetworkFetchResult {
        guard let searchURL = dsldSearchURL(forBarcode: barcode) else { return .notFound }

        var searchRequest = URLRequest(url: searchURL, timeoutInterval: requestTimeout)
        searchRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let searchData: Data
        let searchResponse: URLResponse
        do {
            (searchData, searchResponse) = try await URLSession.shared.data(for: searchRequest)
        } catch { return .error }
        guard let searchHTTP = searchResponse as? HTTPURLResponse, (200..<300).contains(searchHTTP.statusCode) else { return .error }

        guard let decoded = try? JSONDecoder().decode(DSLDSearchResponse.self, from: searchData),
              let hitID = decoded.hits.first?.id else { return .notFound }

        guard let labelURL = URL(string: "https://api.ods.od.nih.gov/dsld/v9/label/\(hitID)") else { return .error }
        var labelRequest = URLRequest(url: labelURL, timeoutInterval: requestTimeout)
        labelRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let labelData: Data
        let labelResponse: URLResponse
        do {
            (labelData, labelResponse) = try await URLSession.shared.data(for: labelRequest)
        } catch { return .error }
        guard let labelHTTP = labelResponse as? HTTPURLResponse, (200..<300).contains(labelHTTP.statusCode) else { return .error }

        guard let fields = parseDSLDLabelResponse(labelData, barcode: barcode) else { return .notFound }
        return .found(fields)
    }

    struct UPCItemDBResponse: Decodable {
        let code: String
        let total: Int?
        let items: [Item]?

        struct Item: Decodable {
            let title: String?
            let brand: String?
            let size: String?
        }
    }

    enum UPCItemDBParseResult: Equatable {
        case found(RawProductFields)
        case notFound
        case rateLimited
    }

    static func parseUPCItemDBResponse(_ data: Data) -> UPCItemDBParseResult {
        guard let decoded = try? JSONDecoder().decode(UPCItemDBResponse.self, from: data) else { return .notFound }
        let upperCode = decoded.code.uppercased()
        if upperCode != "OK", upperCode.contains("LIMIT") || upperCode.contains("QUOTA") { return .rateLimited }
        guard decoded.code == "OK", (decoded.total ?? 0) > 0, let item = decoded.items?.first else { return .notFound }
        let name = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .notFound }
        return .found(RawProductFields(source: .upcItemDB, name: name, brand: item.brand ?? "", serving: item.size, macros: nil))
    }

    private static func fetchFromUPCItemDB(_ barcode: String) async -> NetworkFetchResult {
        guard await UPCItemDBRateLimiter.shared.tryAcquire() else { return .rateLimited }

        guard let url = URL(string: "https://api.upcitemdb.com/prod/trial/lookup?upc=\(barcode)") else { return .error }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch { return .error }

        guard let http = response as? HTTPURLResponse else { return .error }
        await UPCItemDBRateLimiter.shared.observe(response: http)
        if http.statusCode == 429 { return .rateLimited }
        guard (200..<300).contains(http.statusCode) else { return .error }

        switch parseUPCItemDBResponse(data) {
        case .found(let fields): return .found(fields)
        case .notFound: return .notFound
        case .rateLimited: return .rateLimited
        }
    }

    private static func barcodeCandidates(_ barcode: String) -> [String] {
        var candidates = [barcode]
        for length in [13, 14] where barcode.count < length {
            candidates.append(String(repeating: "0", count: length - barcode.count) + barcode)
        }
        return candidates
    }

    private static func text(_ statement: OpaquePointer, column: Int32) -> String {
        guard let value = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: value)
    }

    static func combinedName(brand: String, product: String) -> String {
        let brand = displayText(brand)
        let product = displayText(product)
        guard !brand.isEmpty,
              product.range(of: brand, options: [.caseInsensitive, .diacriticInsensitive]) == nil else {
            return product
        }
        return "\(brand) \(product)"
    }

    static func displayText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == text.uppercased() ? text.localizedCapitalized : text
    }

    private static func displayServing(_ raw: String) -> String {
        raw.replacingOccurrences(of: " GRM", with: " g", options: .caseInsensitive)
            .replacingOccurrences(of: " MLT", with: " mL", options: .caseInsensitive)
    }
}

private enum BarcodeNetworkCache {
    private static let maxEntries = 200
    private static let fileURL = AppSupport.directory.appending(path: "BarcodeNetworkCache-2.json")
    private static let supersededURL = AppSupport.directory.appending(path: "BarcodeNetworkCache.json")
    private static let lock = NSLock()
    private static var entries: [String: Entry]?

    private struct Entry: Codable {
        var product: BarcodeProduct
        var cachedAt: Date
    }

    static func product(for barcode: String) -> BarcodeProduct? {
        lock.lock(); defer { lock.unlock() }
        return loadIfNeeded()[barcode]?.product
    }

    static func store(_ product: BarcodeProduct) {
        lock.lock(); defer { lock.unlock() }
        var store = loadIfNeeded()
        store[product.barcode] = Entry(product: product, cachedAt: Date())
        if store.count > maxEntries {
            let oldest = store.sorted { $0.value.cachedAt < $1.value.cachedAt }
                .prefix(store.count - maxEntries)
                .map(\.key)
            for key in oldest { store.removeValue(forKey: key) }
        }
        entries = store
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func loadIfNeeded() -> [String: Entry] {
        if let entries { return entries }
        try? FileManager.default.removeItem(at: supersededURL)
        let loaded = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = loaded
        return loaded
    }
}

actor UPCItemDBRateLimiter {
    static let shared = UPCItemDBRateLimiter()

    static let minInterval: TimeInterval = 11

    private var remaining: Int
    private var resetAt: Date?
    private var lastRequestAt: Date?

    private static let fileURL = AppSupport.directory.appending(path: "UPCItemDBRateLimit.json")

    private struct State: Codable {
        var remaining: Int
        var resetAt: Date?
        var lastRequestAt: Date?
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let state = try? JSONDecoder().decode(State.self, from: data) {
            remaining = state.remaining
            resetAt = state.resetAt
            lastRequestAt = state.lastRequestAt
        } else {
            remaining = 100
            resetAt = nil
            lastRequestAt = nil
        }
    }

    static func canAcquire(remaining: Int, lastRequestAt: Date?, now: Date, minInterval: TimeInterval = UPCItemDBRateLimiter.minInterval) -> Bool {
        guard remaining > 0 else { return false }
        if let lastRequestAt, now.timeIntervalSince(lastRequestAt) < minInterval { return false }
        return true
    }

    func tryAcquire() -> Bool {
        let now = Date()
        if let resetAt, now >= resetAt {
            remaining = 100
            self.resetAt = nil
        }
        guard Self.canAcquire(remaining: remaining, lastRequestAt: lastRequestAt, now: now) else { return false }
        remaining -= 1
        lastRequestAt = now
        persist()
        return true
    }

    func observe(response: HTTPURLResponse) {
        if let remainingHeader = response.value(forHTTPHeaderField: "X-RateLimit-Remaining"),
           let value = Int(remainingHeader) {
            remaining = value
        }
        if let resetHeader = response.value(forHTTPHeaderField: "X-RateLimit-Reset"),
           let epoch = TimeInterval(resetHeader) {
            resetAt = Date(timeIntervalSince1970: epoch)
        }
        persist()
    }

    private func persist() {
        let state = State(remaining: remaining, resetAt: resetAt, lastRequestAt: lastRequestAt)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
#endif
