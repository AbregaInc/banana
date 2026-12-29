#if BANANA_MODULE_FOOD
#if BANANA_AI
import SwiftUI
import Charts

struct AssistantNutritionView: View {
    let surface: AssistantNutritionSurface
    @ObservedObject private var assistant = AssistantStore.shared
    @ObservedObject private var wellness = WellnessStore.shared
    var body: some View {
        let review = surface.mealReview(in: wellness.meals)
        let series = surface.hasMealReview ? [] : AssistantNutrition.timeline(surface, meals: wellness.meals)
        let days = series.filter(\.isVisible)
        let selectedMeals = days.filter { surface.selectedDay == nil || $0.id == surface.selectedDay }.flatMap(\.meals)
        VStack(alignment: .leading, spacing: 16) {
            #if PI_DEVELOPMENT
            if wellness.meals.contains(where: PiSampleMeals.contains) {
                Label("Sample meal history · fictional test data", systemImage: "flask")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("assistant.samples.badge")
            }
            #endif
            if surface.hasMealReview {
                VStack(alignment: .leading, spacing: 14) {
                    switch review {
                    case .saved(let saved):
                        WorkspaceObjectHeader(title: Self.title(saved), status: .saved, dismissID: "assistant.copy.dismiss", dismiss: closeReview)
                        SavedMealSummary(meal: saved) { AssistantWorkspace.open(.nutrition, itemID: "meal:\(saved.id)") }
                    case .draft(let meal, let date, let operation):
                        WorkspaceObjectHeader(title: Self.title(meal), status: .draft, request: "Logging again from \(Self.day(meal.date))",
                                              dismissID: "assistant.copy.dismiss", dismiss: closeReview)
                        FoodTextCaptureView(copying: meal, on: date, operationID: operation, embedded: true)
                            .environmentObject(wellness)
                            .id(operation)
                    case .unavailable:
                        Text("This meal is unavailable.")
                        Button("Close review", action: closeReview)
                            .accessibilityIdentifier("assistant.copy.dismiss")
                    case .chart:
                        EmptyView()
                    }
                }
                .padding(.bottom, 12)
                .id("assistant.copy.top")
            }
            if !surface.hasMealReview {
            Group {
            VStack(alignment: .leading, spacing: 2) {
                Menu {
                    Picker("Nutrient", selection: Binding(get: { surface.metric }, set: { change(["metric": $0.rawValue]) })) {
                        ForEach(AssistantNutritionSurface.Metric.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(surface.metric.title).font(.title3.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("assistant.nutrition.metric")
                Text(AssistantNutrition.summary(days, surface: surface)).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("assistant.nutrition.summary")
            }
            HStack {
                Toggle("Weekdays only", isOn: Binding(get: { surface.weekdaysOnly }, set: { change(["weekdaysOnly": $0]) }))
                    .accessibilityIdentifier("assistant.nutrition.weekdays")
                Toggle("Compare prior period", isOn: Binding(get: { surface.compare }, set: { change(["compare": $0]) }))
                    .accessibilityIdentifier("assistant.nutrition.compare")
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            if !surface.search.isEmpty {
                HStack {
                    Label("Meals matching “\(surface.search)”", systemImage: "magnifyingglass")
                    Button("Clear filter") { change(["search": ""]) }
                }.font(.caption)
            }
            Chart {
                ForEach(series) { day in
                    if let value = day.value {
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value(surface.metric.unit, value))
                            .foregroundStyle(Color.accentColor.opacity(surface.selectedDay == nil || surface.selectedDay == day.id ? 1 : 0.35))
                    }
                    if surface.compare, let previous = day.previous {
                        PointMark(x: .value("Day", day.date, unit: .day), y: .value(surface.metric.unit, previous))
                            .foregroundStyle(.secondary).symbol(.diamond)
                            .accessibilityLabel("Previous period, \(Self.day(day.previousDate))")
                            .accessibilityValue("\(previous.formatted()) \(surface.metric.unit)")
                    }
                }
            }
            .chartXScale(domain: chartDomain)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: max(1, days.count / 4))) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            #if os(iOS)
            .chartXSelection(value: Binding<Date?>(get: {
                surface.selectedDay.flatMap { try? AssistantNutrition.date($0) }
            }, set: { value in
                guard let value else { return }
                let key = AssistantNutrition.key(value)
                guard days.contains(where: { $0.id == key }), key != surface.selectedDay else { return }
                change(["selectedDay": key])
            }))
            #endif
            .frame(height: 180)
            .accessibilityLabel("\(surface.metric.title), \(days.filter { $0.value != nil }.count) logged days")
            .accessibilityIdentifier("assistant.nutrition.chart")
            if surface.compare {
                Label("Previous period", systemImage: "diamond").font(.caption).foregroundStyle(.secondary)
            }
            if let message = AssistantNutrition.comparisonMessage(series, surface: surface) {
                Text(message)
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(surface.selectedDay.flatMap { try? AssistantNutrition.date($0) }.map { "Meals on \(Self.day($0))" } ?? "Meals")
                    .font(.headline).accessibilityIdentifier("assistant.nutrition.selection")
                Spacer()
                Picker("Day", selection: Binding(get: { surface.selectedDay ?? "" }, set: {
                    change(["selectedDay": $0.isEmpty ? NSNull() : $0 as Any])
                })) {
                    Text("All days").tag("")
                    ForEach(days.filter { $0.value != nil }) { day in Text(Self.day(day.date)).tag(day.id) }
                }
                .accessibilityIdentifier("assistant.nutrition.day")
            }
            if selectedMeals.isEmpty {
                Text("No logged meals match this view.").foregroundStyle(.secondary)
            } else {
                ForEach(Array(selectedMeals.prefix(30))) { meal in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(meal.name.isEmpty ? meal.items.map(\.name).joined(separator: ", ") : meal.name)
                            Text("\(Self.day(meal.date)) · \(meal.isConfident ? "" : "~")\(surface.metric.value(meal.totals), specifier: "%.0f") \(surface.metric.unit)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use again") {
                            change(["draftMealID": meal.id.uuidString, "draftDate": AssistantNutrition.key(Date())])
                        }
                        .accessibilityIdentifier("assistant.nutrition.copy.\(meal.id)")
                    }
                    Divider()
                }
                if selectedMeals.count > 30 { Text("Showing 30 meals. Select a day or narrow your search.").font(.caption) }
            }
            }
            }
            #if DEBUG
            if assistant.isDiagnostic && !AppSupport.isDesignCapture {
                Text("\(wellness.meals.count) logged meals").font(.caption)
                    .accessibilityIdentifier("assistant.test.meals")
            }
            #endif
        }
        .disabled(assistant.updatingSurface)
        .task {
            await wellness.whenLoaded()
            #if DEBUG
            if AppSupport.isPiVerification && ProcessInfo.processInfo.arguments.contains("--assistant-nutrition-verify") {
                let state: [String: Any] = ["run": AssistantVerification.runIdentifier, "revision": surface.revision]
                if let url = try? AssistantVerification.reportURL("pi-nutrition-view-ready.json") {
                    try? JSONSerialization.data(withJSONObject: state).write(to: url, options: .atomic)
                }
            }
            #endif
        }
    }

    static func day(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }

    private var chartDomain: ClosedRange<Date> {
        let calendar = AssistantNutrition.calendar()
        let start = (try? AssistantNutrition.date(surface.start)) ?? Date()
        let end = max((try? AssistantNutrition.date(surface.end)) ?? start,
                      calendar.date(byAdding: .day, value: 6, to: start)!)
        return start...calendar.date(byAdding: .day, value: 1, to: end)!
    }
    private static func title(_ meal: MealEntry) -> String { meal.name.isEmpty ? meal.items.map(\.name).joined(separator: ", ") : meal.name }
    private func closeReview() { change(["draftMealID": NSNull(), "draftDate": NSNull()]) }
    private func change(_ patch: [String: Any]) {
        let displayed = surface
        Task { await assistant.updateSurface(patch, from: displayed) }
    }
}

#endif
#endif
