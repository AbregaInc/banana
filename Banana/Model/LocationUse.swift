import Foundation

enum LocationUse {
    enum Standing: Equatable {
        case unknown
        case notAsked
        case allowed
        case refused
    }

    enum Step: Equatable {
        case fetch
        case nothing
    }

    static func unprompted(_ standing: Standing) -> Step {
        standing == .allowed ? .fetch : .nothing
    }
}
