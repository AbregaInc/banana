#if BANANA_MODULE_WORKOUTS
import SwiftUI

enum Workout3DOrbit {
    enum DragLock: Equatable, Sendable { case none, horizontal, rejected }

    struct DragState: Equatable, Sendable {
        var lock: DragLock = .none
        var startAzimuth: Double?
        var startElevation: Double?
    }

    static let dragSensitivity = 0.012
    static let resetDuration = 0.25

    static func clampElevation(_ value: Double) -> Double { min(max(value, -1.45), 1.45) }

    static func orbitDrag(azimuth: Binding<Double>, elevation: Binding<Double>, state: Binding<DragState>) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                var current = state.wrappedValue
                if current.startAzimuth == nil {
                    current.startAzimuth = azimuth.wrappedValue
                    current.startElevation = elevation.wrappedValue
                }
                if current.lock == .none {
                    let width = abs(value.translation.width)
                    let height = abs(value.translation.height)
                    if width > height * 1.2 {
                        current.lock = .horizontal
                    } else if height > 6 {
                        current.lock = .rejected
                    } else {
                        state.wrappedValue = current
                        return
                    }
                }
                state.wrappedValue = current
                guard current.lock == .horizontal,
                      let startAzimuth = current.startAzimuth,
                      let startElevation = current.startElevation else { return }
                azimuth.wrappedValue = startAzimuth + Double(value.translation.width) * dragSensitivity
                elevation.wrappedValue = clampElevation(startElevation - Double(value.translation.height) * dragSensitivity)
            }
            .onEnded { _ in state.wrappedValue = DragState() }
    }

    static func resetCamera(reduceMotion: Bool, _ updates: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: resetDuration), updates)
    }

    struct FitTransform {
        var scale: Double, originX: Double, originY: Double, canvasCenter: CGPoint

        init(box: Workout3DSceneGeometry.BoundingBox?, size: CGSize, zoom: Double = 1.0) {
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            canvasCenter = center
            guard let box else { scale = 1; originX = 0; originY = 0; return }
            let spanX = max(box.maxX - box.minX, Workout3DSceneGeometry.minSpan)
            let spanY = max(box.maxY - box.minY, Workout3DSceneGeometry.minSpan)
            let fitScale = min(Double(size.width) / spanX, Double(size.height) / spanY) * 0.86
            scale = fitScale * max(zoom, 0.05)
            originX = (box.minX + box.maxX) / 2
            originY = (box.minY + box.maxY) / 2
        }

        func point(x: Double, y: Double) -> CGPoint {
            CGPoint(x: canvasCenter.x + CGFloat((x - originX) * scale),
                    y: canvasCenter.y - CGFloat((y - originY) * scale))
        }

        func point(_ p: HandPathScene.ProjectedPoint) -> CGPoint { point(x: p.x, y: p.y) }
        func point(_ p: MotionSignatureScene.ProjectedPoint) -> CGPoint { point(x: p.x, y: p.y) }
    }
}
#endif
