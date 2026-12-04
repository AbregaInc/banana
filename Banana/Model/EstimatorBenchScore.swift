#if BANANA_MODULE_FOOD
import Foundation

enum EstimatorBench {
    struct Case: Codable, Hashable, Sendable {
        var id: String
        var predictedCalories: Double
        var trueCalories: Double
        var predictedGrams: Double?
        var trueGrams: Double?
    }

    struct Score: Equatable, Sendable {
        var cases = 0
        var calorieError: Double?
        var calorieBias: Double?
        var gramsError: Double?
    }

    static func score(_ cases: [Case]) -> Score {
        let counted = cases.filter { $0.trueCalories > 0 && $0.predictedCalories >= 0 }
        let errors = counted.map { ($0.predictedCalories - $0.trueCalories) / $0.trueCalories }
        let grams = counted.compactMap { c -> Double? in
            guard let predicted = c.predictedGrams, let truth = c.trueGrams, truth > 0 else { return nil }
            return abs(predicted - truth) / truth
        }
        return Score(cases: counted.count, calorieError: EstimateLedger.median(errors.map(abs)),
                     calorieBias: EstimateLedger.median(errors), gramsError: EstimateLedger.median(grams))
    }

    static func line(_ name: String, _ score: Score, estimator: Int = GroundedFoodEstimate.version) -> String {
        guard score.cases > 0, let error = score.calorieError else { return "\(name), estimator \(estimator): nothing to score" }
        var text = "\(name), estimator \(estimator): \(score.cases) meals, calories \(EstimateLedger.percent(error)) off in the middle"
        if let bias = score.calorieBias, abs(bias) >= 0.03 {
            text += ", \(EstimateLedger.percent(abs(bias))) \(bias < 0 ? "low" : "high")"
        }
        if let grams = score.gramsError { text += "; weight \(EstimateLedger.percent(grams)) off" }
        return text + "."
    }
}
#endif
