import Foundation

@main
struct Playback: Decodable {
    let words: [TranscriptWord]
    let speakers: [TranscriptWord]
    let checkpoints: [Double]

    struct Output: Encodable {
        let positions: [Int?]
        let labels: [Int?]
    }

    static func main() throws {
        let data = (try FileHandle.standardInput.readToEnd()) ?? Data()
        let input = try JSONDecoder().decode(Playback.self, from: data)
        let turns = Diarization.turns(input.speakers.map { ($0.text, $0.start, $0.end) })
        let labeled = Diarization.label(input.words, with: turns)
        let transcript = Transcript(episodeID: "call", source: .onDevice, words: labeled)
        let output = Output(positions: input.checkpoints.map { transcript.index(at: $0) },
                            labels: labeled.map(\.speaker))
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(output))
    }
}
