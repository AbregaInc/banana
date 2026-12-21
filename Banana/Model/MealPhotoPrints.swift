#if BANANA_MODULE_FOOD
import CoreGraphics
import Foundation
import Vision

actor MealPhotoPrints {
    static let shared = MealPhotoPrints()

    static let revision = VNGenerateImageFeaturePrintRequestRevision2

    let directory: URL
    private var memory: [UUID: [Float]] = [:]
    private var unreadable: Set<UUID> = []

    init(directory: URL = AppSupport.directory.appending(path: "MealPhotoPrints", directoryHint: .isDirectory)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try? url.setResourceValues(values)
    }

    nonisolated func url(_ id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).r\(Self.revision).print")
    }

    func prints(_ photos: [UUID: URL]) -> [UUID: [Float]] {
        var out: [UUID: [Float]] = [:]
        for (id, file) in photos {
            if let known = memory[id] ?? stored(id) {
                memory[id] = known
                out[id] = known
                continue
            }
            guard !unreadable.contains(id), let data = try? Data(contentsOf: file) else { continue }
            guard let image = MealPhotoImage.downscaled(data, maxPixels: MealPhotoImage.keptPixels),
                  let print = Self.make(image) else {
                unreadable.insert(id)
                continue
            }
            store(print, id)
            out[id] = print
        }
        return out
    }

    func prune(keeping referenced: Set<UUID>) {
        memory = memory.filter { referenced.contains($0.key) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in files {
            let parts = name.split(separator: ".")
            let id = parts.first.flatMap { UUID(uuidString: String($0)) }
            let current = parts.count == 3 && parts[1] == "r\(Self.revision)" && parts[2] == "print"
            if let id, current, referenced.contains(id) { continue }
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    func stored(_ id: UUID) -> [Float]? {
        guard let data = try? Data(contentsOf: url(id)), !data.isEmpty,
              data.count % MemoryLayout<Float>.size == 0 else { return nil }
        var print = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = print.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return print.allSatisfy(\.isFinite) ? print : nil
    }

    func store(_ print: [Float], _ id: UUID) {
        memory[id] = print
        let data = print.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: url(id), options: .atomic)
    }

    static func make(_ image: CGImage) -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = revision
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        let print = floats(observation)
        return print.isEmpty ? nil : print
    }

    static func floats(_ observation: VNFeaturePrintObservation) -> [Float] {
        let count = observation.elementCount
        switch observation.elementType {
        case .float:
            var out = [Float](repeating: 0, count: count)
            _ = out.withUnsafeMutableBytes { observation.data.copyBytes(to: $0) }
            return out
        case .double:
            var out = [Double](repeating: 0, count: count)
            _ = out.withUnsafeMutableBytes { observation.data.copyBytes(to: $0) }
            return out.map { Float($0) }
        default:
            return []
        }
    }
}
#endif
