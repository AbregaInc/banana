#if BANANA_MODULE_PODCASTS
#if os(iOS) || os(macOS)
import Foundation
import AVFoundation
import CoreML
import Accelerate
import os

@MainActor
final class VoiceGenderClassifier {
    static let shared = VoiceGenderClassifier()
    private static let log = Logger(subsystem: "com.boris.banana", category: "voice")

    static let sampleRate: Double = 16_000
    static let windowSamples = 16_000 * 20

    static let sampleOffsets: [TimeInterval] = [10 * 60, 15 * 60, 20 * 60]

    private var model: MLModel?

    private func loadedModel() throws -> MLModel {
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "NarratorVoiceModel", withExtension: "mlmodelc") else {
            throw ClassifierError.modelMissing
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let loaded = try MLModel(contentsOf: url, configuration: configuration)
        model = loaded
        return loaded
    }

    enum ClassifierError: Error { case modelMissing, badAudio }

    func classify(samples: [Float]) throws -> (gender: VoiceGender, confidence: Double) {
        let model = try loadedModel()
        let input = try MLMultiArray(shape: [1, NSNumber(value: Self.windowSamples)], dataType: .float32)
        let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: Self.windowSamples)
        for index in 0..<Self.windowSamples {
            pointer[index] = index < samples.count ? samples[index] : 0
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: input)])
        let output = try model.prediction(from: provider)
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue else {
            throw ClassifierError.badAudio
        }
        let male = logits[[0, 0] as [NSNumber]].doubleValue
        let female = logits[[0, 1] as [NSNumber]].doubleValue
        let top = max(male, female)
        let expMale = exp(male - top), expFemale = exp(female - top)
        let sum = expMale + expFemale
        return female > male
            ? (.female, expFemale / sum)
            : (.male, expMale / sum)
    }
}
#endif
#endif
