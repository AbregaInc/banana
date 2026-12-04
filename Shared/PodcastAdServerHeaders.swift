#if BANANA_MODULE_PODCASTS
import Foundation

enum PodcastAdServerHeaders {

    static let headerName = "x-megaphone-payload-2"

    struct Slot: Sendable, Equatable {
        var index: Int
        var position: String
        var startByte: Int
        var endByte: Int
        var creativeGUID: String?
        var flightGUID: String?
        var isInserted: Bool
        var isTracked: Bool

        var byteLength: Int { endByte - startByte + 1 }
    }

    struct Layout: Sendable, Equatable {
        var episodeGUID: String
        var bitsPerSecond: Int
        var audioStartByte: Int
        var slots: [Slot]

        var bytesPerSecond: Double { Double(bitsPerSecond) / 8.0 }

        func seconds(atByteOffset offset: Int) -> Double? {
            guard offset >= audioStartByte, bytesPerSecond > 0 else { return nil }
            return Double(offset - audioStartByte) / bytesPerSecond
        }

        var spans: [SkipSpan] {
            slots.compactMap { slot in
                guard let start = seconds(atByteOffset: slot.startByte),
                      let end = seconds(atByteOffset: slot.endByte + 1),
                      end > start else { return nil }
                return SkipSpan(start: start,
                                end: end,
                                kind: slot.isInserted ? .adPod : .networkPromo,
                                source: .declaredByHost,
                                confidence: .automatic,
                                sponsor: nil)
            }
        }

        var adSpans: [SkipSpan] { spans.filter { $0.kind == .adPod } }

        func agrees(with scan: PodcastAudioSeams.FrameScan) -> Bool? {
            guard let first = scan.firstFrame else { return nil }
            return scan.audioStartOffset == audioStartByte
                && first.bitrateKilobitsPerSecond * 1000 == bitsPerSecond
        }
    }

    static func layout(fromHeaderValue value: String) -> Layout? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let halves = trimmed.components(separatedBy: "@")
        guard halves.count == 2 else { return nil }

        let trailer = halves[1].components(separatedBy: "#")
        guard trailer.count == 3 else { return nil }
        let episodeGUID = trailer[0]
        guard !episodeGUID.isEmpty,
              let bitsPerSecond = positiveInt(trailer[1]),
              let audioStartByte = nonNegativeInt(trailer[2]) else { return nil }

        let segments = halves[0].components(separatedBy: ",")
        guard !segments.isEmpty else { return nil }

        var slots: [Slot] = []
        for segment in segments {
            let fields = segment.components(separatedBy: "#")
            guard fields.count == 8 else { return nil }
            guard let endByte = nonNegativeInt(fields[1]),
                  let index = positiveInt(fields[3]),
                  let startByte = nonNegativeInt(fields[4]),
                  let isInserted = boolean(fields[6]),
                  let isTracked = boolean(fields[7]) else { return nil }
            let position = fields[2]
            guard !position.isEmpty else { return nil }
            guard startByte >= audioStartByte, endByte >= startByte else { return nil }

            if let previous = slots.last {
                guard index > previous.index, startByte > previous.endByte else { return nil }
            }

            slots.append(Slot(index: index,
                              position: position,
                              startByte: startByte,
                              endByte: endByte,
                              creativeGUID: fields[0].isEmpty ? nil : fields[0],
                              flightGUID: fields[5].isEmpty ? nil : fields[5],
                              isInserted: isInserted,
                              isTracked: isTracked))
        }
        guard !slots.isEmpty else { return nil }

        return Layout(episodeGUID: episodeGUID,
                      bitsPerSecond: bitsPerSecond,
                      audioStartByte: audioStartByte,
                      slots: slots)
    }

    static func layout(fromHeaders headers: [String: String]) -> Layout? {
        guard let value = headers.first(where: {
            $0.key.caseInsensitiveCompare(headerName) == .orderedSame
        })?.value else { return nil }
        return layout(fromHeaderValue: value)
    }

    static func layout(from response: HTTPURLResponse) -> Layout? {
        guard let value = response.value(forHTTPHeaderField: headerName) else { return nil }
        return layout(fromHeaderValue: value)
    }

    static func spans(fromHeaders headers: [String: String]) -> [SkipSpan] {
        layout(fromHeaders: headers)?.spans ?? []
    }

    static func spans(from response: HTTPURLResponse) -> [SkipSpan] {
        layout(from: response)?.spans ?? []
    }

    private static func nonNegativeInt(_ field: String) -> Int? {
        guard !field.isEmpty, let value = Int(field), value >= 0 else { return nil }
        return value
    }

    private static func positiveInt(_ field: String) -> Int? {
        guard let value = nonNegativeInt(field), value > 0 else { return nil }
        return value
    }

    private static func boolean(_ field: String) -> Bool? {
        switch field {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }
}
#endif
