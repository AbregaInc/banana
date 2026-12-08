#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct HandPathView: View {
    let analysis: WorkoutHandPath.Analysis
    var initialLapIndex: Int? = nil

    @State private var lapIndex = -1
    @State private var camera = HandPathScene.Camera.default
    @State private var dragLock: DragLock = .none
    @State private var dragStartCamera: HandPathScene.Camera?
    @State private var zoomAtGestureStart: Double = 1
    @State private var isPlaying = false

    #if os(iOS)
    @State private var showExpanded = false
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum DragLock: Equatable { case none, horizontal, rejected }

    private var lapCount: Int { analysis.laps.count }
    private var currentLapIndex: Int { max(lapIndex, 0) }

    private var lap: WorkoutHandPath.Lap? {
        guard analysis.laps.indices.contains(currentLapIndex) else { return nil }
        return analysis.laps[currentLapIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let lap {
                inlineCanvas(for: lap)
                statRow(lap)
                radiusControl
                #if os(macOS)
                zoomControl
                #endif
                colorKey
                captionBlock(lap)
            } else {
                WorkoutSectionNote(text: "No hand path for this workout.")
            }
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .onAppear {
            guard lapIndex < 0 else { return }
            if let initialLapIndex, analysis.laps.indices.contains(initialLapIndex) {
                lapIndex = initialLapIndex
            } else {
                lapIndex = Self.defaultLapIndex(analysis.laps)
            }
            #if DEBUG
            if let debugCamera = Self.debugInitialCamera() { camera = debugCamera }
            #endif
        }
        .onDisappear { isPlaying = false }
        .task(id: isPlaying) {
            guard isPlaying else { return }
            await LapPlayback.run {
                let next = currentLapIndex + 1
                guard next < lapCount else {
                    isPlaying = false
                    return false
                }
                withAnimation(reduceMotion ? nil : .default) { lapIndex = next }
                return true
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showExpanded) {
            if let lap { expandedCanvas(lap) }
        }
        #endif
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Hand path").font(WorkoutType.chartTitle)
            Spacer()
            if !analysis.laps.isEmpty {
                #if os(macOS)
                cameraMenu.iconButton()
                #endif
                pager
            }
        }
    }

    private var cameraMenu: some View {
        Menu {
            Button("Side-on") { setCameraPreset(.side) }
            Button("From above") { setCameraPreset(.above) }
            Button("Down the lane") { setCameraPreset(.downLane) }
        } label: {
            Image(systemName: "cube.transparent")
        }
        .accessibilityLabel("Camera angle")
    }

    private var pager: some View {
        HStack(spacing: 0) {
            playButton
            Button {
                isPlaying = false
                lapIndex = max(0, currentLapIndex - 1)
            } label: { Image(systemName: "chevron.left") }
                .iconButton()
                .disabled(currentLapIndex <= 0)
            Text("Lap \(currentLapIndex + 1) of \(max(lapCount, 1))")
                .font(.caption).monospacedDigit().frame(minWidth: 80)
            Button {
                isPlaying = false
                lapIndex = min(lapCount - 1, currentLapIndex + 1)
            } label: { Image(systemName: "chevron.right") }
                .iconButton()
                .disabled(currentLapIndex >= lapCount - 1)
        }
    }

    private var playButton: some View {
        Button {
            isPlaying.toggle()
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        }
        .iconButton()
        .disabled(lapCount <= 1)
        .accessibilityLabel(isPlaying ? "Pause lap playback" : "Play through every lap")
    }

    private var canvasHeight: CGFloat {
        #if os(iOS)
        300
        #else
        WorkoutMetrics.chartHeight
        #endif
    }

    private func canvas(for lap: WorkoutHandPath.Lap, drawing: HandPathScene.Drawing, zoom: Double,
                         identifier: String = "workout.handPathCanvas") -> some View {
        Canvas { context, size in
            let transform = Self.fitTransform(drawing: drawing, size: size, zoom: zoom)
            Self.draw(lane: drawing.laneBehind, context: &context, transform: transform)
            Self.draw(segments: drawing.segments, context: &context, transform: transform)
            Self.draw(lane: drawing.laneFront, context: &context, transform: transform)
            Self.draw(markers: drawing.markers, context: &context, transform: transform)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibilityLabel(for: lap))
    }

    private var inlineCamera: HandPathScene.Camera {
        #if os(macOS)
        camera
        #else
        var displayCamera = HandPathScene.Camera.default
        displayCamera.radiusExaggeration = camera.radiusExaggeration
        return displayCamera
        #endif
    }

    @ViewBuilder
    private func inlineCanvas(for lap: WorkoutHandPath.Lap) -> some View {
        let drawing = HandPathScene.build(lap: lap, radiusMeters: analysis.radiusMeters, camera: inlineCamera)
        let sized = canvas(for: lap, drawing: drawing, zoom: inlineCamera.zoom)
            .aspectRatio(CGFloat(HandPathScene.aspectRatio(for: drawing)), contentMode: .fit)
            .frame(maxHeight: canvasHeight)
        #if os(macOS)
        sized
            .contentShape(Rectangle())
            .simultaneousGesture(orbitDrag)
            .simultaneousGesture(magnifyGesture)
            .onTapGesture(count: 2) { resetCamera() }
        #else
        sized
            .contentShape(Rectangle())
            .onTapGesture { showExpanded = true }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(accessibilityLabel(for: lap)) Tap to explore in full screen.")
        #endif
    }

    #if os(iOS)
    private func expandedCanvas(_ lap: WorkoutHandPath.Lap) -> some View {
        let drawing = HandPathScene.build(lap: lap, radiusMeters: analysis.radiusMeters, camera: camera)
        return NavigationStack {
            VStack(spacing: 16) {
                canvas(for: lap, drawing: drawing, zoom: camera.zoom, identifier: "workout.handPathCanvas.expanded")
                    .aspectRatio(CGFloat(HandPathScene.aspectRatio(for: drawing)), contentMode: .fit)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(orbitDrag)
                    .simultaneousGesture(magnifyGesture)
                    .onTapGesture(count: 2) { resetCamera() }
                radiusControl
            }
            .padding()
            .navigationTitle("Hand path")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { showExpanded = false }
                ToolbarItem(placement: .primaryAction) { cameraMenu }
            }
        }
    }
    #endif

    private var orbitDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if dragStartCamera == nil { dragStartCamera = camera }
                if dragLock == .none {
                    let width = abs(value.translation.width)
                    let height = abs(value.translation.height)
                    if width > height * 1.2 {
                        dragLock = .horizontal
                    } else if height > 6 {
                        dragLock = .rejected
                    } else {
                        return
                    }
                }
                guard dragLock == .horizontal, let start = dragStartCamera else { return }
                let sensitivity = 0.012
                camera.azimuth = start.azimuth + Double(value.translation.width) * sensitivity
                camera.elevation = Self.clampElevation(start.elevation - Double(value.translation.height) * sensitivity)
            }
            .onEnded { _ in
                dragLock = .none
                dragStartCamera = nil
            }
    }

    private var magnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in camera.zoom = Self.clampZoom(zoomAtGestureStart * Double(value)) }
            .onEnded { _ in zoomAtGestureStart = camera.zoom }
    }

    private static func clampElevation(_ value: Double) -> Double { min(max(value, -1.45), 1.45) }
    private static func clampZoom(_ value: Double) -> Double { min(max(value, 0.4), 3.0) }

    private func resetCamera() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            camera.azimuth = HandPathScene.Camera.default.azimuth
            camera.elevation = HandPathScene.Camera.default.elevation
            camera.zoom = HandPathScene.Camera.default.zoom
        }
        zoomAtGestureStart = HandPathScene.Camera.default.zoom
    }

    private func setCameraPreset(_ preset: HandPathScene.Camera) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            camera.azimuth = preset.azimuth
            camera.elevation = preset.elevation
        }
    }

    private func statRow(_ lap: WorkoutHandPath.Lap) -> some View {
        HStack(spacing: 20) {
            WorkoutMetricTile(value: Self.formatMeters(lap.distancePerStroke), label: "Per stroke",
                               alignment: .leading)
            WorkoutMetricTile(value: "\(lap.strokeCount)", label: "Strokes", alignment: .leading)
            WorkoutMetricTile(value: WorkoutComparisons.durationText(lap.duration), label: "Lap time", alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    private var radiusControl: some View {
        HStack(spacing: 8) {
            Text("Radius ×\(camera.radiusExaggeration, specifier: "%.1f")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Slider(value: $camera.radiusExaggeration, in: 1...8)
                .accessibilityLabel("Radius exaggeration")
                .accessibilityValue(String(format: "%.1f times", camera.radiusExaggeration))
        }
    }

    #if os(macOS)
    private var zoomControl: some View {
        HStack(spacing: 8) {
            Text("Zoom ×\(camera.zoom, specifier: "%.1f")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Slider(value: zoomBinding, in: 0.4...3.0)
                .accessibilityLabel("Zoom")
                .accessibilityValue(String(format: "%.1f times", camera.zoom))
        }
    }

    private var zoomBinding: Binding<Double> {
        Binding(
            get: { camera.zoom },
            set: { newValue in
                camera.zoom = Self.clampZoom(newValue)
                zoomAtGestureStart = camera.zoom
            }
        )
    }
    #endif

    private var colorKey: some View {
        HStack(spacing: 6) {
            Text("Low")
                .font(.caption2)
                .foregroundStyle(.secondary)
            LinearGradient(colors: WorkoutPalette.handPathEffortGradient, startPoint: .leading, endPoint: .trailing)
                .frame(width: 70, height: 6)
                .clipShape(Capsule())
            Text("High acceleration")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colour key: dark and cool is low acceleration, bright and warm is high acceleration.")
    }

    private func captionBlock(_ lap: WorkoutHandPath.Lap) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(captionText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(readingHintText)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let caveat = caveatText(lap) {
                Text(caveat)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var captionText: String {
        "Turns and pitch come from measured stroke timing; radius is assumed at \(Self.formatMeters(analysis.radiusMeters))"
        + " and shown ×\(String(format: "%.1f", camera.radiusExaggeration)); the angle within each stroke is spread evenly."
        + " S marks the wall this lap started at, F the wall it finished at."
    }

    private var readingHintText: String {
        "Open coils mean more distance per stroke, tight coils mean more strokes for the same distance."
        + " A bright band that returns at the same point each turn means repeatable timing."
    }

    private func caveatText(_ lap: WorkoutHandPath.Lap) -> String? {
        guard !lap.points.isEmpty else { return "No stroke data detected for this lap." }
        guard !lap.warnings.isEmpty else { return nil }
        let joined = lap.warnings.joined(separator: " · ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    private func accessibilityLabel(for lap: WorkoutHandPath.Lap) -> String {
        "Hand path for lap \(lap.id + 1): \(lap.strokeCount) strokes, "
        + "\(Self.formatMeters(lap.distancePerStroke)) per stroke, radius exaggerated "
        + "\(String(format: "%.0f", camera.radiusExaggeration)) times. "
        + "Marked S at the start wall and F at the finish wall."
    }

    private static func formatMeters(_ value: Double) -> String { String(format: "%.2f m", value) }

    private static func defaultLapIndex(_ laps: [WorkoutHandPath.Lap]) -> Int {
        guard !laps.isEmpty else { return 0 }
        let mid = laps.count / 2
        for offset in 0..<laps.count {
            for candidate in [mid + offset, mid - offset] where laps.indices.contains(candidate) {
                if laps[candidate].strokeCount > 0, !laps[candidate].points.isEmpty {
                    return candidate
                }
            }
        }
        return mid
    }

    #if DEBUG
    private static func debugInitialCamera() -> HandPathScene.Camera? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--hand-path-camera"), i + 1 < args.count else { return nil }
        switch args[i + 1] {
        case "side": return .side
        case "above": return .above
        case "downLane": return .downLane
        default: return nil
        }
    }
    #endif

    private struct FitTransform {
        var scale: Double
        var originX: Double
        var originY: Double
        var canvasCenter: CGPoint

        func point(_ p: HandPathScene.ProjectedPoint) -> CGPoint {
            CGPoint(x: canvasCenter.x + CGFloat((p.x - originX) * scale),
                    y: canvasCenter.y - CGFloat((p.y - originY) * scale))
        }
    }

    private static func fitTransform(drawing: HandPathScene.Drawing, size: CGSize, zoom: Double) -> FitTransform {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let box = HandPathScene.boundingBox(drawing: drawing) else {
            return FitTransform(scale: 1, originX: 0, originY: 0, canvasCenter: center)
        }
        let spanX = max(box.maxX - box.minX, 0.001)
        let spanY = max(box.maxY - box.minY, 0.001)
        let margin = 0.86
        let fitScale = min(Double(size.width) / spanX, Double(size.height) / spanY) * margin
        return FitTransform(scale: fitScale * max(zoom, 0.05), originX: (box.minX + box.maxX) / 2, originY: (box.minY + box.maxY) / 2,
                             canvasCenter: center)
    }

    private static func draw(lane marks: [HandPathScene.LaneMark], context: inout GraphicsContext, transform: FitTransform) {
        for mark in marks {
            var path = Path()
            path.move(to: transform.point(mark.a))
            path.addLine(to: transform.point(mark.b))
            let (opacity, width): (Double, CGFloat)
            switch mark.kind {
            case .wallMarker: (opacity, width) = (0.55, 1.6)
            case .silhouette: (opacity, width) = (0.38, 1.1)
            case .ring: (opacity, width) = (0.28, 0.75)
            }
            context.stroke(path, with: .color(.secondary.opacity(opacity)), lineWidth: width)
        }
    }

    private static func draw(segments: [HandPathScene.Segment], context: inout GraphicsContext, transform: FitTransform) {
        for segment in segments {
            var path = Path()
            path.move(to: transform.point(segment.a))
            path.addLine(to: transform.point(segment.b))
            let width = CGFloat(max(segment.width * transform.scale, 1.2))
            context.stroke(path, with: .color(effortColor(segment.effort).opacity(segment.opacity)),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    private static let markerRadius: CGFloat = 8

    private static func draw(markers: [HandPathScene.CapMarker], context: inout GraphicsContext, transform: FitTransform) {
        for marker in markers {
            let center = transform.point(marker.point)
            let (fill, label): (Color, String) = marker.kind == .start ? (WorkoutPalette.good, "S") : (WorkoutPalette.bad, "F")
            var shape = Path()
            switch marker.kind {
            case .start:
                shape.addEllipse(in: CGRect(x: center.x - markerRadius, y: center.y - markerRadius,
                                             width: markerRadius * 2, height: markerRadius * 2))
            case .end:
                shape.move(to: CGPoint(x: center.x, y: center.y - markerRadius))
                shape.addLine(to: CGPoint(x: center.x + markerRadius, y: center.y))
                shape.addLine(to: CGPoint(x: center.x, y: center.y + markerRadius))
                shape.addLine(to: CGPoint(x: center.x - markerRadius, y: center.y))
                shape.closeSubpath()
            }
            context.fill(shape, with: .color(fill))
            context.stroke(shape, with: .color(.white), lineWidth: 1.5)
            context.draw(Text(label).font(.caption2.bold()).foregroundColor(.white), at: center)
        }
    }

    private static func effortColor(_ effort: Float) -> Color {
        let stops = WorkoutPalette.handPathEffortGradient
        guard let first = stops.first else { return WorkoutPalette.motionSignature }
        guard stops.count > 1 else { return first }
        let clamped = Double(min(max(effort, 0), 1))
        let scaled = clamped * Double(stops.count - 1)
        let low = Int(scaled)
        let high = min(low + 1, stops.count - 1)
        return stops[low].mix(with: stops[high], by: scaled - Double(low))
    }
}
#endif
