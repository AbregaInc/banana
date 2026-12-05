#if BANANA_MODULE_WORKOUTS
import SwiftUI
import Charts

struct WorkoutMotionSection: View {
    let workout: FitnessSessionSummary

    @EnvironmentObject private var fitness: FitnessStore

    @State private var result: WorkoutMotionAnalysis.Result?
    @State private var hasLoaded = false
    @State private var handPath: WorkoutHandPath.Analysis?
    @State private var mode: MotionMode?

    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    private enum MotionMode: Hashable, CaseIterable, Identifiable {
        case handPath, signature, frequency
        var id: Self { self }
        var label: String {
            switch self {
            case .handPath: return "Hand path"
            case .signature: return "Stroke signature"
            case .frequency: return "Frequency"
            }
        }
    }

    var body: some View {
        let _ = RenderStats.note("WorkoutMotionSection")
        if fitness.hasLocalSamples(workout.id) {
            section
        }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkoutSectionLabel(title: "Motion")
            if mode != nil {
                modePicker
            }
            content
        }
        .task(id: workout.id) {
            hasLoaded = false
            result = nil
            handPath = nil
            mode = nil
            guard fitness.hasLocalSamples(workout.id) else { return }
            result = await WorkoutMotionCache.shared.result(for: workout, fitness: fitness)
            if activityKind.usesLaps {
                let path = await WorkoutMotionCache.shared.handPath(for: workout, fitness: fitness)
                if let path, !path.laps.isEmpty {
                    handPath = path
                    #if DEBUG
                    mode = Self.debugMotionMode() ?? .handPath
                    #else
                    mode = .handPath
                    #endif
                }
            }
            hasLoaded = true
        }
        .onDisappear {
            if workout.duration > 60 * 60 {
                WorkoutMotionCache.shared.evict(workout.id)
            }
        }
    }

    private var modeBinding: Binding<MotionMode> {
        Binding(get: { mode ?? .handPath }, set: { mode = $0 })
    }

    private var modePicker: some View {
        PageSwitch(label: "Motion view", selection: modeBinding, choices: Array(MotionMode.allCases),
                   title: { $0.label }, fills: true)
    }

    @ViewBuilder
    private var content: some View {
        if !hasLoaded {
            noteCard {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let mode {
            modeContent(mode)
        } else if let result, !(result.cycles.isEmpty && result.spectrogram == nil) {
            VStack(alignment: .leading, spacing: 12) {
                MotionSpectrogramCard(result: result)
                if !result.cycles.isEmpty {
                    MotionSignatureCard(workout: workout, activityKind: activityKind, cycles: result.cycles,
                                         pageConsistency: result.pageConsistency, warnings: result.warnings)
                } else {
                    noteCard(text: "No repeating motion detected in this recording.")
                }
            }
        } else {
            noteCard(text: "Not enough motion data to analyze.")
        }
    }

    @ViewBuilder
    private func modeContent(_ mode: MotionMode) -> some View {
        switch mode {
        case .handPath:
            if let handPath {
                #if DEBUG
                HandPathView(analysis: handPath, initialLapIndex: Self.debugHandPathLapIndex())
                #else
                HandPathView(analysis: handPath)
                #endif
            } else {
                noteCard(text: "Not enough motion data to analyze.")
            }
        case .signature:
            if let result, !result.cycles.isEmpty {
                MotionSignatureCard(workout: workout, activityKind: activityKind, cycles: result.cycles,
                                     pageConsistency: result.pageConsistency, warnings: result.warnings)
            } else {
                noteCard(text: "Not enough motion data to analyze.")
            }
        case .frequency:
            if let result {
                MotionSpectrogramCard(result: result)
            } else {
                noteCard(text: "Not enough motion data to analyze.")
            }
        }
    }

    #if DEBUG
    private static func debugMotionMode() -> MotionMode? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--motion-mode"), i + 1 < args.count else { return nil }
        switch args[i + 1] {
        case "handpath": return .handPath
        case "signature": return .signature
        case "frequency": return .frequency
        default: return nil
        }
    }

    private static func debugHandPathLapIndex() -> Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--hand-path-lap"), i + 1 < args.count,
              let lap = Int(args[i + 1]) else { return nil }
        return lap - 1
    }
    #endif

    private func noteCard(text: String) -> some View {
        noteCard { WorkoutSectionNote(text: text) }
    }

    private func noteCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(WorkoutMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()
    }
}

private struct MotionSpectrogramCard: View {
    let result: WorkoutMotionAnalysis.Result

    private struct Column { var tStart: Float; var tEnd: Float; var bins: [Float] }

    private static let maxColumns = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Motion spectrogram").font(WorkoutType.chartTitle)
            if let spectrogram = result.spectrogram, !spectrogram.frames.isEmpty {
                chart(spectrogram)
                    .frame(height: WorkoutMetrics.chartHeight)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Frequency content of wrist motion over time — brighter means a stronger rhythm at that rate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("A clean, level band means a steady rhythm; a smeared or drifting one means it's ragged or changing. Dark gaps are where the motion paused.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }

    private func chart(_ spectrogram: WorkoutMotionAnalysis.Spectrogram) -> some View {
        let columns = Self.decimate(spectrogram.frames)
        let trace = Self.decimatedTrace(result.cadenceHzTrace, maxCount: Self.maxColumns)
        return Chart {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                ForEach(Array(column.bins.enumerated()), id: \.offset) { bin, magnitude in
                    RectangleMark(
                        xStart: .value("Start", Double(column.tStart) / 60),
                        xEnd: .value("End", Double(max(column.tEnd, column.tStart + 0.001)) / 60),
                        yStart: .value("Low", Double(bin) * Double(spectrogram.binHz)),
                        yEnd: .value("High", Double(bin + 1) * Double(spectrogram.binHz))
                    )
                    .foregroundStyle(by: .value("Magnitude", Double(magnitude)))
                }
            }
            ForEach(trace, id: \.t) { point in
                LineMark(x: .value("Time", point.t / 60), y: .value("Hz", point.value))
                    .foregroundStyle(.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartForegroundStyleScale(range: Gradient(colors: [WorkoutPalette.spectrogramLow, WorkoutPalette.spectrogramHigh]))
        .chartXAxisLabel("minutes")
        .chartYAxisLabel("frequency (Hz)")
        .chartLegend(.hidden)
    }

    private static func decimate(_ frames: [WorkoutMotionAnalysis.SpectrogramFrame]) -> [Column] {
        guard !frames.isEmpty else { return [] }
        guard frames.count > maxColumns else {
            let halfStep = frames.count > 1 ? (frames[1].t - frames[0].t) / 2 : 0.5
            return frames.map { Column(tStart: $0.t - halfStep, tEnd: $0.t + halfStep, bins: $0.bins) }
        }
        let bucketSize = Int((Double(frames.count) / Double(maxColumns)).rounded(.up))
        var columns: [Column] = []
        columns.reserveCapacity(maxColumns)
        var i = 0
        while i < frames.count {
            let end = min(i + bucketSize, frames.count)
            let slice = frames[i..<end]
            let binCount = slice.map(\.bins.count).max() ?? 0
            var averaged = [Float](repeating: 0, count: binCount)
            for frame in slice {
                for b in 0..<frame.bins.count { averaged[b] += frame.bins[b] }
            }
            let count = Float(slice.count)
            if count > 0 { for b in 0..<binCount { averaged[b] /= count } }
            columns.append(Column(tStart: slice.first!.t, tEnd: slice.last!.t, bins: averaged))
            i = end
        }
        return columns
    }

    private static func decimatedTrace(_ points: [WorkoutMetricPoint], maxCount: Int) -> [WorkoutMetricPoint] {
        guard points.count > maxCount else { return points }
        let step = max(Int((Double(points.count) / Double(maxCount)).rounded(.up)), 1)
        return stride(from: 0, to: points.count, by: step).map { points[$0] }
    }
}

private struct MotionSignatureCard: View {
    let workout: FitnessSessionSummary
    let activityKind: WorkoutActivityKind
    let cycles: [WorkoutMotionAnalysis.Cycle]
    let pageConsistency: [Int: Float]
    let warnings: [String]

    @State private var camera: MotionSignatureScene.Camera = .default
    @State private var page: Int = -1
    @State private var isPlaying = false
    private enum DragLock: Equatable { case none, horizontal, rejected }
    @State private var dragLock: DragLock = .none
    @State private var dragStartCamera: MotionSignatureScene.Camera?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(iOS)
    @State private var showExpanded = false
    #endif

    private var usesLapPaging: Bool { activityKind.usesLaps }

    private var cycleNoun: String? {
        switch activityKind {
        case .running, .walking, .hiking: return "step"
        case .poolSwim, .openWaterSwim, .rowing: return "stroke"
        case .cycling, .strength, .yoga, .other: return nil
        }
    }

    private var captionText: String {
        let base = "Not a path — every cycle is overlaid here in acceleration (g, gravity included), not traced through space."
        guard let cycleNoun else { return base }
        return base + " Each cycle is one \(cycleNoun)."
    }

    private var consistencyText: String? {
        guard let ratio = pageConsistency[max(page, 0)] else { return nil }
        let percent = Int((ratio * 100).rounded())
        return "Consistency: \(percent)% spread relative to the loop's own size — lower means the cycles overlay " +
        "more tightly (more repeatable), higher means they vary more from one cycle to the next. Most informative " +
        "compared lap to lap, not read alone."
    }

    private var readingHintText: String {
        let page = usesLapPaging ? "lap" : "window"
        return "Read this by how well the cycles line up with each other, not by how big or small the cloud looks — size mostly reflects how hard he moved, not how consistent his technique was. Compare an early \(page) with a later one to see drift."
    }

    private var lapCount: Int { max(workout.laps.count, 1) }
    private var windowCount: Int { max(Int((workout.duration / 60).rounded(.up)), 1) }
    private var pageCount: Int { usesLapPaging ? lapCount : windowCount }

    private var cyclesForPage: [WorkoutMotionAnalysis.Cycle] {
        let p = max(page, 0)
        if usesLapPaging {
            return cycles.filter { $0.lap == p + 1 }
        }
        let windowStart = Float(p * 60)
        let windowEnd = windowStart + 60
        return cycles.filter { $0.startT >= windowStart && $0.startT < windowEnd }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("3D acceleration signature").font(WorkoutType.chartTitle)
                Spacer()
                pager
            }
            signature
                .frame(maxHeight: signatureHeight)
            VStack(alignment: .leading, spacing: 2) {
                if let consistencyText {
                    Text(consistencyText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                Text(captionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(readingHintText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !warnings.isEmpty {
                    Text(warnings.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .onAppear { if page < 0 { page = defaultPage } }
        .onDisappear { isPlaying = false }
        .task(id: isPlaying) {
            guard isPlaying else { return }
            await LapPlayback.run {
                let next = page + 1
                guard next < pageCount else {
                    isPlaying = false
                    return false
                }
                withAnimation(reduceMotion ? nil : .default) { page = next }
                return true
            }
        }
    }

    private var defaultPage: Int {
        guard usesLapPaging else { return 0 }
        var counts: [Int: Int] = [:]
        for cycle in cycles { if let lap = cycle.lap { counts[lap, default: 0] += 1 } }
        let bestLap = counts.max(by: { $0.value < $1.value })?.key ?? 1
        return max(0, min(bestLap - 1, lapCount - 1))
    }

    private var pager: some View {
        HStack(spacing: 0) {
            playButton
            Button {
                isPlaying = false
                page = max(0, page - 1)
            } label: { Image(systemName: "chevron.left") }
                .iconButton()
                .disabled(page <= 0)
            Text(pageLabel).font(.caption).monospacedDigit().frame(minWidth: 70)
            Button {
                isPlaying = false
                page = min(pageCount - 1, page + 1)
            } label: { Image(systemName: "chevron.right") }
                .iconButton()
                .disabled(page >= pageCount - 1)
        }
    }

    private var playButton: some View {
        Button {
            isPlaying.toggle()
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        }
        .iconButton()
        .disabled(pageCount <= 1)
        .accessibilityLabel(isPlaying ? "Pause playback" : "Play through every \(usesLapPaging ? "lap" : "window")")
    }

    private var pageLabel: String {
        let p = max(page, 0)
        return usesLapPaging ? "Lap \(p + 1) of \(lapCount)" : "\(p)–\(p + 1) min"
    }

    private var signatureHeight: CGFloat {
        #if os(iOS)
        300
        #else
        WorkoutMetrics.chartHeight
        #endif
    }

    @ViewBuilder
    private var signature: some View {
        let pageCycles = cyclesForPage
        if pageCycles.isEmpty {
            WorkoutSectionNote(text: "No cycles detected in this \(usesLapPaging ? "lap" : "window").")
                .frame(maxHeight: .infinity, alignment: .center)
        } else {
            let points = Self.decimatedPoints(pageCycles)
            #if os(macOS)
            let drawing = MotionSignatureScene.build(points: points, camera: camera)
            canvas(for: drawing, identifier: "workout.motionSignatureChart")
                .aspectRatio(CGFloat(MotionSignatureScene.aspectRatio(for: drawing)), contentMode: .fit)
                .contentShape(Rectangle())
                .simultaneousGesture(orbitDrag)
                .onTapGesture(count: 2) { resetCamera() }
            #else
            let drawing = MotionSignatureScene.build(points: points, camera: .default)
            canvas(for: drawing, identifier: "workout.motionSignatureChart")
                .aspectRatio(CGFloat(MotionSignatureScene.aspectRatio(for: drawing)), contentMode: .fit)
                .contentShape(Rectangle())
                .onTapGesture { showExpanded = true }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
                .accessibilityAddTraits(.isButton)
                .sheet(isPresented: $showExpanded) { expandedSignature(points) }
            #endif
        }
    }

    #if os(iOS)
    private func expandedSignature(_ points: [MotionSignatureScene.Point]) -> some View {
        let drawing = MotionSignatureScene.build(points: points, camera: camera)
        return NavigationStack {
            canvas(for: drawing, identifier: "workout.motionSignatureChart.expanded")
                .aspectRatio(CGFloat(MotionSignatureScene.aspectRatio(for: drawing)), contentMode: .fit)
                .padding()
                .contentShape(Rectangle())
                .simultaneousGesture(orbitDrag)
                .onTapGesture(count: 2) { resetCamera() }
                .navigationTitle("3D acceleration signature")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetClose { showExpanded = false } }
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

    private static func clampElevation(_ value: Double) -> Double { min(max(value, -1.45), 1.45) }

    private func resetCamera() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            camera = .default
        }
    }

    private static let maxSignaturePoints = 20_000

    private static func decimatedPoints(_ pageCycles: [WorkoutMotionAnalysis.Cycle]) -> [MotionSignatureScene.Point] {
        var raw: [MotionSignatureScene.Point] = []
        raw.reserveCapacity(pageCycles.count * 100)
        for cycle in pageCycles {
            let count = min(cycle.phaseX.count, cycle.phaseY.count, cycle.phaseZ.count)
            for i in 0..<count {
                raw.append(MotionSignatureScene.Point(x: cycle.phaseX[i], y: cycle.phaseY[i], z: cycle.phaseZ[i],
                                                        phase: i, dim: cycle.offBaseline))
            }
        }
        guard raw.count > maxSignaturePoints else { return raw }
        let step = max(Int((Double(raw.count) / Double(maxSignaturePoints)).rounded(.up)), 1)
        return stride(from: 0, to: raw.count, by: step).map { raw[$0] }
    }

    private struct FitTransform {
        var scale: Double
        var originX: Double
        var originY: Double
        var canvasCenter: CGPoint

        func point(_ p: MotionSignatureScene.ProjectedPoint) -> CGPoint {
            CGPoint(x: canvasCenter.x + CGFloat((p.x - originX) * scale),
                    y: canvasCenter.y - CGFloat((p.y - originY) * scale))
        }
    }

    private static func fitTransform(drawing: MotionSignatureScene.Drawing, size: CGSize) -> FitTransform {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let box = MotionSignatureScene.boundingBox(drawing: drawing) else {
            return FitTransform(scale: 1, originX: 0, originY: 0, canvasCenter: center)
        }
        let spanX = max(box.maxX - box.minX, 0.001)
        let spanY = max(box.maxY - box.minY, 0.001)
        let margin = 0.86
        let fitScale = min(Double(size.width) / spanX, Double(size.height) / spanY) * margin
        return FitTransform(scale: fitScale, originX: (box.minX + box.maxX) / 2, originY: (box.minY + box.maxY) / 2,
                             canvasCenter: center)
    }

    private func canvas(for drawing: MotionSignatureScene.Drawing, identifier: String) -> some View {
        Canvas { context, size in
            let transform = Self.fitTransform(drawing: drawing, size: size)
            for point in drawing.points {
                let center = transform.point(point)
                let radius = max(2.4 * point.falloff, 1.0)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let color: Color = point.dim
                    ? WorkoutPalette.motionSignature.opacity(0.22 * point.falloff)
                    : Self.phaseColor(point.phase).opacity(0.55 + 0.45 * point.falloff)
                context.fill(Path(ellipseIn: rect), with: .color(color))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel("3D acceleration signature. Double tap to rotate.")
    }

    private static func phaseColor(_ phase: Int) -> Color {
        let stops = WorkoutPalette.handPathEffortGradient
        guard let first = stops.first else { return WorkoutPalette.motionSignature }
        guard stops.count > 1 else { return first }
        let clamped = Double(min(max(phase, 0), 99)) / 99
        let scaled = clamped * Double(stops.count - 1)
        let low = Int(scaled)
        let high = min(low + 1, stops.count - 1)
        return stops[low].mix(with: stops[high], by: scaled - Double(low))
    }
}
#endif
