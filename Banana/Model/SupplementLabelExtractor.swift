#if BANANA_MODULE_FOOD
#if os(iOS)
import Foundation
import UIKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

struct RecognizedLabelLine: Equatable, Sendable {
    var text: String
    var confidence: Double
    var box: CGRect = .zero
}

struct SupplementLabelField: Equatable, Sendable {
    var value: String
    var confidence: Double
    var isConfident: Bool { confidence >= 0.9 }
}

struct SupplementLabelRecord: Equatable, Sendable {
    var name: SupplementLabelField?
    var dose: SupplementLabelField?
}

enum SupplementLabelExtractor {
    enum Outcome {
        case record(SupplementLabelRecord)
        case noText
        case permanentlyUnavailable
    }

    static var modelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static func extract(from image: UIImage) async -> Outcome {
        let lines: [RecognizedLabelLine]
        do {
            lines = try await recognizeText(in: image)
        } catch {
            return .noText
        }
        guard !lines.isEmpty else { return .noText }

        if let record = await visionRecord(from: image, printed: lines) { return .record(record) }

        guard modelAvailable else { return .record(deterministicRecord(from: lines)) }

        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: promptPayload(from: lines),
                                                         generating: GeneratedSupplementLabel.self)
                return .record(structuredRecord(from: response.content, lines: lines))
            } catch {
                if isContextOverflow(error) { return .permanentlyUnavailable }
                return .record(deterministicRecord(from: lines))
            }
        }
        #endif
        return .record(deterministicRecord(from: lines))
    }

    static func visionRecord(from image: UIImage, printed lines: [RecognizedLabelLine]) async -> SupplementLabelRecord? {
        #if canImport(FoundationModels)
        guard #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) else { return nil }
        guard !lines.isEmpty else { return nil }
        guard let cgImage = image.cgImage else { return nil }
        guard let (session, route) = Intelligence.session(for: .vision,
                                                      instructions: visionInstructions) else { return nil }
        do {
            let response = try await Intelligence.withTimeout(seconds: 25, route: route) {
                try await session.respond(generating: GeneratedSupplementLabel.self,
                                          options: .init(temperature: 0.2)) {
                    "Read this Supplement Facts label."
                    Attachment(cgImage).label("supplement label photograph")
                }
            }
            let generated = response.content
            func trimmed(_ value: String?) -> String? {
                guard let value else { return nil }
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            let product = trimmed(generated.productName).flatMap { printed($0, in: lines) ? $0 : nil }
            let brand = trimmed(generated.brand).flatMap { printed($0, in: lines) ? $0 : nil }
            let name: SupplementLabelField? = {
                switch (product, brand) {
                case (nil, nil): return nil
                case (let product?, nil): return .init(value: product, confidence: visionConfidence)
                case (nil, let brand?): return .init(value: brand, confidence: visionConfidence)
                case (let product?, let brand?):
                    return .init(value: BarcodeProductLookup.combinedName(brand: brand, product: product),
                                 confidence: visionConfidence)
                }
            }()
            let dose = trimmed(generated.servingAndDose)
                .flatMap { printed($0, in: lines) ? $0 : nil }
                .map { SupplementLabelField(value: $0, confidence: visionConfidence) }
            guard name != nil || dose != nil else { return nil }
            return SupplementLabelRecord(name: name, dose: dose)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    static let visionConfidence = 0.6

    static func printed(_ value: String, in lines: [RecognizedLabelLine]) -> Bool {
        let words = wordSet(value)
        guard !words.isEmpty else { return false }
        let seen = lines.reduce(into: Set<String>()) { $0.formUnion(wordSet($1.text)) }
        return words.intersection(seen).count * 2 >= words.count
    }

    private static func recognizeText(in image: UIImage) async throws -> [RecognizedLabelLine] {
        guard let cgImage = image.cgImage else { throw ExtractionError.invalidImage }
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let lines = observations.compactMap { observation -> RecognizedLabelLine? in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    return RecognizedLabelLine(text: candidate.string,
                                               confidence: Double(candidate.confidence),
                                               box: observation.boundingBox)
                }
                continuation.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    enum ExtractionError: Error { case invalidImage }

    static func isContextOverflow(_ error: Error) -> Bool {
        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            if let modelError = error as? LanguageModelError,
               case .contextSizeExceeded = modelError { return true }
        }
        if #available(iOS 26, macOS 26, *) {
            if let generationError = error as? LanguageModelSession.GenerationError,
               case .exceededContextWindowSize = generationError { return true }
        }
        #endif
        return false
    }

    static func inReadingOrder(_ lines: [RecognizedLabelLine]) -> [RecognizedLabelLine] {
        let byHeight = lines.enumerated().sorted { lhs, rhs in
            if lhs.element.box.midY != rhs.element.box.midY { return lhs.element.box.midY > rhs.element.box.midY }
            return lhs.offset < rhs.offset
        }
        var rows: [[(offset: Int, element: RecognizedLabelLine)]] = []
        for entry in byHeight {
            if let anchor = rows.last?.first {
                let tolerance = max(anchor.element.box.height, entry.element.box.height) * 0.5
                if abs(anchor.element.box.midY - entry.element.box.midY) < tolerance {
                    rows[rows.count - 1].append(entry)
                    continue
                }
            }
            rows.append([entry])
        }
        return rows.flatMap { row in
            row.sorted { lhs, rhs in
                if lhs.element.box.minX != rhs.element.box.minX { return lhs.element.box.minX < rhs.element.box.minX }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    static func sizeRank(_ line: RecognizedLabelLine, in lines: [RecognizedLabelLine]) -> Int {
        let heights = lines.map(\.box.height).filter { $0 > 0 }
        guard let largest = heights.max(), let smallest = heights.min(), line.box.height > 0 else { return 0 }
        guard largest > smallest else { return 9 }
        let position = (line.box.height - smallest) / (largest - smallest)
        return min(9, max(1, Int((position * 8).rounded()) + 1))
    }

    static func promptPayload(from lines: [RecognizedLabelLine],
                              characterBudget: Int = defaultPromptBudget) -> String {
        let ordered = inReadingOrder(lines)
        let ranks = ordered.map { sizeRank($0, in: ordered) }
        func render(_ index: Int) -> String {
            ranks[index] > 0 ? "\(ranks[index])| \(ordered[index].text)" : ordered[index].text
        }
        var kept = Set(ordered.indices)
        var length = ordered.indices.reduce(0) { $0 + render($1).count + 1 }
        let droppingOrder = ordered.indices.sorted { lhs, rhs in
            let lhsDose = looksLikeDose(ordered[lhs].text), rhsDose = looksLikeDose(ordered[rhs].text)
            if lhsDose != rhsDose { return !lhsDose }
            if ranks[lhs] != ranks[rhs] { return ranks[lhs] < ranks[rhs] }
            return ordered[lhs].text.count > ordered[rhs].text.count
        }
        for index in droppingOrder where length > characterBudget && kept.count > 1 {
            kept.remove(index)
            length -= render(index).count + 1
        }
        return ordered.indices.filter(kept.contains).map(render).joined(separator: "\n")
    }

    static var defaultPromptBudget: Int {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            return Intelligence.promptCharacterBudget(for: .device)
        }
        #endif
        return 3_600
    }

    static func looksLikeDose(_ text: String) -> Bool {
        doseLikePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func deterministicRecord(from lines: [RecognizedLabelLine]) -> SupplementLabelRecord {
        let ordered = inReadingOrder(lines)
        let largest = ordered.max { lhs, rhs in
            lhs.box.height == rhs.box.height ? lhs.text.count < rhs.text.count : lhs.box.height < rhs.box.height
        }
        let name = largest.map { SupplementLabelField(value: $0.text, confidence: $0.confidence) }
        let dose = ordered.first { looksLikeDose($0.text) }
            .map { SupplementLabelField(value: $0.text, confidence: $0.confidence) }
        return SupplementLabelRecord(name: name, dose: dose)
    }

    private static let doseLikePattern = try! NSRegularExpression(
        pattern: #"\d+\s*(mg|mcg|iu|billion|cfu|capsule|tablet|softgel|serving)"#, options: [.caseInsensitive])

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private static func structuredRecord(from generated: GeneratedSupplementLabel, lines: [RecognizedLabelLine]) -> SupplementLabelRecord {
        func trimmed(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }

        let productName = trimmed(generated.productName)
        let brand = trimmed(generated.brand)
        let name: SupplementLabelField? = {
            switch (productName, brand) {
            case (nil, nil): return nil
            case (let name?, nil): return .init(value: name, confidence: confidence(forValue: name, in: lines))
            case (nil, let brand?): return .init(value: brand, confidence: confidence(forValue: brand, in: lines))
            case (let name?, let brand?):
                let combined = BarcodeProductLookup.combinedName(brand: brand, product: name)
                let nameConfidence = confidence(forValue: name, in: lines)
                let brandConfidence = confidence(forValue: brand, in: lines)
                return .init(value: combined, confidence: min(nameConfidence, brandConfidence))
            }
        }()

        let dose = trimmed(generated.servingAndDose).map {
            SupplementLabelField(value: $0, confidence: confidence(forValue: $0, in: lines))
        }

        return SupplementLabelRecord(name: name, dose: dose)
    }
    #endif

    static func confidence(forValue value: String, in lines: [RecognizedLabelLine]) -> Double {
        guard !value.isEmpty, !lines.isEmpty else { return 0 }
        if let exact = lines.first(where: {
            $0.text.range(of: value, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }) {
            return exact.confidence
        }
        let valueWords = wordSet(value)
        guard !valueWords.isEmpty else { return lines.map(\.confidence).min() ?? 0 }
        let scored = lines.map { (line: $0, covered: wordSet($0.text).intersection(valueWords)) }
            .filter { !$0.covered.isEmpty }
            .sorted { $0.covered.count > $1.covered.count }
        guard !scored.isEmpty else { return lines.map(\.confidence).min() ?? 0 }
        var accounted: Set<String> = []
        var contributors: [Double] = []
        for entry in scored {
            guard !entry.covered.isSubset(of: accounted) else { continue }
            accounted.formUnion(entry.covered)
            contributors.append(entry.line.confidence)
            if Double(accounted.count) / Double(valueWords.count) >= 0.8 { break }
        }
        return contributors.min() ?? scored[0].line.confidence
    }

    private static func wordSet(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    private static let visionInstructions = """
    You are looking at a photograph of a dietary supplement bottle. Read what is printed on it. \
    Extract only text that is actually visible — never invent, calculate, or guess a dose, count, \
    or percentage that is not printed, and leave a field blank rather than guessing at it. The \
    label may be printed in more than one language; pick whichever language's text is clearest for \
    each field and never merge words from two languages into one field. Combine the serving size \
    and its active dose into one short phrase, e.g. '2 capsules — 1000 mg'.
    """

    private static let instructions = """
    You read a dietary supplement's label from OCR text captured off a bottle photo, one \
    recognized line per line of input. The lines are in reading order, top of the label first. \
    Each line is prefixed with "N| " where N is how large that text is printed, 9 being the \
    largest type on the label and 1 the smallest. Use that: on a supplement bottle the brand and \
    product name are set in the largest type, the Supplement Facts panel in small type, and the \
    disclaimer and ingredient list smallest of all. The longest line is almost never the product \
    name. Do not include the "N| " prefix in any value you return. The panel may be printed in \
    more than one \
    language on the same label — European packaging routinely repeats every line in two or three \
    languages; pick whichever single language's line is clearest for each field and never merge \
    words from two languages into one field. Extract only text that is actually present in the \
    lines below — never invent, calculate, or guess a dose, count, or percentage that is not \
    printed. If a field isn't legible or present, leave it blank rather than guessing. Combine \
    the serving size and its active dose into one short phrase, e.g. '2 capsules — 1000 mg'.
    """
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
private struct GeneratedSupplementLabel {
    @Guide(description: "The product name as printed, without the brand name and without pack size or count — normally among the largest type on the label (a high size prefix), near the top. E.g. 'Zinc Picolinate'. Blank if not legible.")
    var productName: String?
    @Guide(description: "The brand name as printed — normally the largest type of all, at the very top. E.g. 'NOW Foods'. Blank if not legible.")
    var brand: String?
    @Guide(description: "The serving size and active dose combined into one short phrase exactly as printed, e.g. '2 capsules — 1000 mg'. Both normally come from the small-type Supplement Facts panel, not from the large-type front of the bottle. Blank if not legible.")
    var servingAndDose: String?
}
#endif
#endif
#endif
