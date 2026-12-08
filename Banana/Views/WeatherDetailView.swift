import SwiftUI

struct WeatherFocus: Identifiable, Hashable {
    let id: Date
    var date: Date { id }
}

struct WeatherDetailView: View {
    let focus: Date

    @EnvironmentObject var weather: WeatherStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selected: Date

    private let resolvedDays: [DayForecast]
    private let resolvedPlace: String?

    init(focus: Date) {
        self.focus = focus
        _selected = State(initialValue: focus)
        let r = WeatherStore.shared.located(at: focus)
        resolvedDays = r.days
        resolvedPlace = r.placeName
    }

    private var day: DayForecast? {
        resolvedDays.first { Calendar.current.isDate($0.date, inSameDayAs: selected) }
    }
    private var hour: HourlyWeather? { day?.hour(at: selected) }

    private static var startsAtBottom: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--scroll-bottom")
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if let day, let hour {
                    ScrollView {
                        VStack(spacing: 22) {
                            hero(hour, in: day)
                            hourStrip(day)
                            details(hour, in: day)
                            week
                            footer
                        }
                        .padding(.vertical, DS.Space.s)
                    }
                    .defaultScrollAnchor(Self.startsAtBottom ? .bottom : nil)
                } else {
                    ContentUnavailableView("No forecast",
                                           systemImage: "cloud.slash",
                                           description: Text("There's no forecast for this day yet."))
                }
            }
            .navigationTitle(resolvedPlace ?? "Weather")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { dismiss() }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
    }

    private func hero(_ hour: HourlyWeather, in day: DayForecast) -> some View {
        VStack(spacing: 6) {
            Text(label(selected, "EEEE MMM d", day.timeZone))
                .font(.subheadline).foregroundStyle(.secondary)

            WeatherSymbol(hour.symbol)
                .font(.system(size: 54))
                .padding(.vertical, 2)

            Text("\(Int(hour.tempF.rounded()))°")
                .font(.system(size: 64, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)

            Text(hour.condition).font(.headline)

            Text("\(label(hour.date, "jmm", day.timeZone)) · Feels like \(Int(hour.feelsF.rounded()))°")
                .font(.subheadline).foregroundStyle(.secondary)

            Text("High \(Int(day.highF.rounded()))°  ·  Low \(Int(day.lowF.rounded()))°")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    private func hourStrip(_ day: DayForecast) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(day.hours) { h in
                        let isSelected = h.hour == day.calendar.component(.hour, from: selected)
                        Button { selected = h.date } label: { VStack(spacing: 6) {
                            Text(label(h.date, "ha", day.timeZone)).font(.caption2)
                                .foregroundStyle(isSelected ? AnyShapeStyle(DS.Palette.accent) : AnyShapeStyle(.secondary))
                            WeatherSymbol(h.symbol)
                                .font(.system(size: 17))
                                .frame(height: 20)
                            Text("\(Int(h.tempF.rounded()))°")
                                .font(.footnote.weight(isSelected ? .bold : .regular))
                                .foregroundStyle(isSelected ? DS.Palette.accent : Color.primary)
                            if h.precip > 0.05 {
                                Text("\(Int((h.precip * 100).rounded()))%")
                                    .font(DS.Typeface.small()).foregroundStyle(DS.Palette.info)
                            } else {
                                Text(" ").font(DS.Typeface.small())
                            }
                        }
                        .frame(width: 46)
                        .padding(.vertical, DS.Space.s)
                        .background(isSelected ? DS.Palette.accent.opacity(DS.Tint.soft) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(hourSpoken(h, in: day))
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityIdentifier("weather.hour")
                        .id(h.hour)
                    }
                }
                .padding(.horizontal, DS.Space.l)
            }
            .onAppear { proxy.scrollTo(day.calendar.component(.hour, from: selected), anchor: .center) }
        }
    }

    private func details(_ hour: HourlyWeather, in day: DayForecast) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DS.Space.m) {
            tile("Chance of rain", "\(Int((hour.precip * 100).rounded()))%", "umbrella.fill")
            tile("Wind", "\(Int(hour.windMph.rounded())) mph", "wind")
            tile("Humidity", "\(Int((hour.humidity * 100).rounded()))%", "humidity.fill")
            tile("Feels like", "\(Int(hour.feelsF.rounded()))°", "thermometer.medium")
            if let sunrise = day.sunrise { tile("Sunrise", label(sunrise, "jmm", day.timeZone), "sunrise.fill") }
            if let sunset = day.sunset { tile("Sunset", label(sunset, "jmm", day.timeZone), "sunset.fill") }
        }
        .padding(.horizontal, DS.Space.l)
    }

    private func tile(_ label: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: symbol)
                .font(.caption).foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            Text(value).font(.title3.weight(.medium))
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }

    private var week: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("The week").font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.l + DS.Space.l).padding(.bottom, DS.Space.s)

            VStack(spacing: 0) {
                ForEach(Array(resolvedDays.enumerated()), id: \.element.id) { i, d in
                    if i > 0 { Divider().padding(.leading, DS.Space.l) }
                    Button {
                        selected = sameHour(as: selected, on: d)
                    } label: {
                        weekRow(d)
                    }
                    .buttonStyle(.plain)
                }
            }
            .dsCard()
            .padding(.horizontal, DS.Space.l)
        }
    }

    private func weekRow(_ d: DayForecast) -> some View {
        let isSelected = d.calendar.isDate(d.date, inSameDayAs: selected)
        return HStack(spacing: 12) {
            Text(d.calendar.isDateInToday(d.date) ? "Today" : label(d.date, "EEE", d.timeZone))
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .frame(width: 54, alignment: .leading)

            WeatherSymbol(d.symbol)
                .frame(width: 24)

            if let wettest = d.hours.max(by: { $0.precip < $1.precip }), wettest.precip >= 0.2 {
                Text("\(Int((wettest.precip * 100).rounded()))%")
                    .font(.caption).foregroundStyle(DS.Palette.info).frame(width: 36, alignment: .leading)
            } else {
                Spacer().frame(width: 36)
            }

            Spacer(minLength: 0)

            Text("\(Int(d.lowF.rounded()))°").foregroundStyle(.secondary)
            tempBar(d)
            Text("\(Int(d.highF.rounded()))°")
        }
        .font(.subheadline)
        .padding(.horizontal, DS.Space.l).padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func tempBar(_ d: DayForecast) -> some View {
        LinearGradient(colors: [weatherTempColor(d.lowF), weatherTempColor(d.highF)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: 64, height: 4)
            .clipShape(Capsule())
    }

    @ViewBuilder private var footer: some View {
        let a = weather.attribution
        let footer = WeatherAttributionFooter.resolve(markLight: a?.markLight, markDark: a?.markDark,
                                                      legalPage: a?.legalPage, name: a?.serviceName)
        VStack(spacing: 6) {
            switch footer {
            case let .mark(light, dark, _, name):
                AsyncImage(url: colorScheme == .dark ? dark : light) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Text(WeatherAttributionFooter.markText).font(.caption2.weight(.semibold))
                }
                .frame(height: 14)
                .accessibilityLabel(name)
            case let .text(mark, _):
                Text(mark).font(.caption2.weight(.semibold))
                    .accessibilityLabel("Apple Weather")
            }
            Link("Other data sources", destination: footer.legalPage)
                .font(.caption2)
        }
        .padding(.top, 4).padding(.bottom, 16)
        .accessibilityIdentifier("weather.attribution")
    }

    private func hourSpoken(_ h: HourlyWeather, in day: DayForecast) -> String {
        var parts = [label(h.date, "ha", day.timeZone), "\(Int(h.tempF.rounded()))°", h.condition]
        if h.precip > 0.05 { parts.append("\(Int((h.precip * 100).rounded()))% rain") }
        return parts.joined(separator: ", ")
    }

    private func sameHour(as date: Date, on day: DayForecast) -> Date {
        let hour = day.calendar.component(.hour, from: date)
        return day.hours.first { $0.hour == hour }?.date ?? day.hours.first?.date ?? day.date
    }

    private static let labelFormatters = NSCache<NSString, DateFormatter>()

    private func label(_ date: Date, _ template: String, _ zone: TimeZone) -> String {
        let key = "\(template)|\(zone.identifier)" as NSString
        if let cached = Self.labelFormatters.object(forKey: key) { return cached.string(from: date) }
        let f = DateFormatter()
        f.timeZone = zone
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate(template)
        Self.labelFormatters.setObject(f, forKey: key)
        return f.string(from: date)
    }
}
