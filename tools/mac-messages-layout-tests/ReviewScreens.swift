import AppKit
import Vision

@main struct ReviewScreens {
    struct Screen {
        let lines: [(String, CGRect)]
        init(_ folder: URL, _ name: String) throws {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(url: folder.appending(path: name + ".png")).perform([request])
            lines = (request.results ?? []).compactMap { result in result.topCandidates(1).first.map { ($0.string, result.boundingBox) } }
        }

        func matching(_ word: String) -> [CGRect] {
            lines.filter { $0.0.localizedCaseInsensitiveContains(word) }.map(\.1)
        }
    }

    static func main() throws {
        let before = URL(filePath: CommandLine.arguments[1])
        let after = URL(filePath: CommandLine.arguments[2])
        for suffix in ["-dark","-wide-dark","-light","-compact-light"] {
            let old = try Screen(before,"conversation" + suffix)
            let new = try Screen(after,"conversation" + suffix)
            precondition(old.matching("Draft reply").count == 1 && new.matching("Draft reply").isEmpty)
            precondition(old.matching("Noor").count == 2 && new.matching("Noor").count == 1, "\(suffix) old \(old.lines.map(\.0)) new \(new.lines.map(\.0))")
            let sender = try required(new.matching("screens are ready").first)
            let outgoing = try required(new.matching("review them today").first)
            precondition(outgoing.maxX > sender.maxX)
            let earlier = try Screen(after,"history-page" + suffix)
            precondition(!earlier.matching("Earlier review notes").isEmpty && !earlier.matching("review them today").isEmpty)
            let draft = try Screen(after,"quoted-draft" + suffix)
            precondition(!draft.matching("Friday works for me").isEmpty)
        }
        for suffix in ["-dark","-light"] {
            let audio = try Screen(after,"audio-controls" + suffix)
            let clock = try required(audio.matching("0:00").first)
            precondition(clock.minX > 0.7, "Audio clock overlaps playback controls")
            let shared = try Screen(after,"contact" + suffix)
            precondition(!shared.matching("Noor Haddad").isEmpty && !shared.matching("plan.example").isEmpty)
            let mention = try Screen(after,"mention" + suffix)
            precondition(!mention.matching("Noor Haddad").isEmpty)
        }
        print("Composer, sender runs, bubble alignment, combined history, reply drafts, shared contacts and mention results passed optical checks.")
    }

    static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.validationMissingMandatoryProperty) }
        return value
    }
}
