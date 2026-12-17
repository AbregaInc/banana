import Foundation

enum Credits {
    struct Entry: Identifiable {
        let title: String
        let url: URL
        var id: URL { url }

        init(_ title: String, _ url: String) {
            self.title = title
            self.url = URL(string: url)!
        }
    }

    struct Group: Identifiable {
        let title: String
        let entries: [Entry]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: "Storage and HTML", entries: [
            Entry("GRDB.swift · Gwendal Roué · MIT", "https://github.com/groue/GRDB.swift"),
            Entry("tantivy.swift · MIT", "https://github.com/botisan-ai/tantivy.swift/tree/0.3.4"),
            Entry("Tantivy · Quickwit · MIT", "https://github.com/quickwit-oss/tantivy"),
            Entry("SwiftSoup · Jonathan Hedley and Nabil Chatbi · MIT", "https://github.com/scinfu/SwiftSoup"),
        ]),
        Group(title: "Assistant", entries: [
            Entry("Pi · MIT", "https://github.com/earendil-works/pi"),
            Entry("core-js · MIT", "https://github.com/zloirock/core-js"),
            Entry("Text Encoding · MIT", "https://github.com/kayahr/text-encoding"),
            Entry("Abort Controller · MIT", "https://github.com/mysticatea/abort-controller"),
            Entry("Event Target Shim · MIT", "https://github.com/mysticatea/event-target-shim"),
            Entry("TypeBox · MIT", "https://github.com/sinclairzx81/typebox"),
            Entry("mlx-serve · MIT", "https://github.com/ddalcu/mlx-serve"),
        ]),
        Group(title: "Transcription", entries: {
            var entries: [Entry] = [
                Entry("Parakeet TDT v3 · NVIDIA · CC BY 4.0", "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3"),
                Entry("FluidAudio · Apache 2.0", "https://github.com/FluidInference/FluidAudio"),
            ]
            #if BANANA_FEATURE_VOICE
            entries.insert(contentsOf: [
                Entry("Cohere Transcribe 2 Nano · Apache 2.0", "https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano"),
                Entry("Cohere Transcribe 2 Nano Core ML · FluidInference · Apache 2.0", "https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml"),
            ], at: 0)
            entries.append(Entry("DTLN-aec CoreML · MIT", "https://github.com/MimicScribe/dtln-aec-coreml"))
            #endif
            return entries
        }()),
        Group(title: "Narrator voices", entries: [
            Entry("voice-gender-classifier · Jaesung Huh · MIT", "https://huggingface.co/JaesungHuh/voice-gender-classifier"),
        ]),
        Group(title: "Food and supplements", entries: [
            Entry("USDA FoodData Central · public domain", "https://fdc.nal.usda.gov/download-datasets/"),
            Entry("© Open Food Facts contributors · ODbL", "https://openfoodfacts.org"),
            Entry("Dietary Supplement Label Database · NIH · public domain", "https://dsld.od.nih.gov"),
            Entry("RxNorm · NLM · public domain", "https://www.nlm.nih.gov/research/umls/rxnorm/"),
        ]),
        Group(title: "Airports", entries: [
            Entry("OurAirports · public domain", "https://ourairports.com/data/"),
            Entry("mwgg/Airports · MIT", "https://github.com/mwgg/Airports"),
        ]),
        Group(title: "Weather", entries: [
            Entry("Apple Weather · data sources", "https://developer.apple.com/weatherkit/data-source-attribution/"),
        ]),
        Group(title: "Google sign-in", entries: [
            Entry("GoogleSignIn · Apache 2.0", "https://github.com/google/GoogleSignIn-iOS"),
            Entry("AppAuth · Apache 2.0", "https://github.com/openid/AppAuth-iOS"),
            Entry("GTMAppAuth · Apache 2.0", "https://github.com/google/GTMAppAuth"),
            Entry("gtm-session-fetcher · Apache 2.0", "https://github.com/google/gtm-session-fetcher"),
            Entry("GoogleUtilities · Apache 2.0", "https://github.com/google/GoogleUtilities"),
            Entry("app-check · Apache 2.0", "https://github.com/google/app-check"),
            Entry("interop-ios-for-google-sdks · Apache 2.0", "https://github.com/google/interop-ios-for-google-sdks"),
            Entry("promises · Apache 2.0", "https://github.com/google/promises"),
        ]),
    ]
}
