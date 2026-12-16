#if DEBUG
import Combine
import CoreLocation
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum CalendarRig {
    private static let arguments = ProcessInfo.processInfo.arguments

    static let outputURL: URL? = {
        guard let flag = arguments.firstIndex(of: "--calendar-rig"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
    }()

    static var isRequested: Bool { outputURL != nil }

    static let accounts = [GoogleAccountCredential(email: CalendarRigServer.personal, refreshToken: "rig", grantedScopes: [
        GoogleScopes.calendarList, "https://www.googleapis.com/auth/calendar.events"])]

    static func prepareIfRequested() {
        guard let outputURL else { return }
        try? FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        URLProtocol.registerClass(CalendarRigProtocol.self)
        let defaults = UserDefaults.standard
        let personal = GoogleCalendarIDs.calendarInfoID(CalendarRigServer.personal)
        var settings = SmartScheduleSettings()
        settings.homeLatitude = 37.77
        settings.homeLongitude = -122.42
        settings.homeLabel = "Home"
        settings.accountForTravel = true
        settings.writeBackEnabled = true
        settings.writeBackCalendarID = personal
        let stored = defaults.data(forKey: "smartScheduleSettings")
            .flatMap { try? JSONDecoder().decode(SmartScheduleSettings.self, from: $0) }
        if stored?.hasHome != true {
            defaults.set(try? JSONEncoder().encode(settings), forKey: "smartScheduleSettings")
        }
        for key in ["calendarWriteBack.enabled", "calendarWriteBack.goLive", "calendarWriteBack.userConfigured",
                    "calendarWriteBack.questionAnswered", "onboardingCompleted", "planNotificationsLater",
                    "planRemindersLater", "planBusyCalendarsLater"] {
            defaults.set(true, forKey: key)
        }
        defaults.set(personal, forKey: "calendarWriteBack.calendarID")
        CalendarRigServer.shared.open(AppSupport.directory.appendingPathComponent("calendar-rig-google.json"))
        CalendarRigRecorder.shared.start()
        #if os(macOS)
        MainActor.assumeIsolated { _ = NSApplication.shared.setActivationPolicy(.accessory) }
        #endif
    }

    static func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> TimeInterval {
        try? await Task.sleep(for: .milliseconds(120))
        return 1_260
    }

    static let place = CLLocationCoordinate2D(latitude: 37.79, longitude: -122.40)
}

final class CalendarRigRecorder: @unchecked Sendable {
    struct Event: Codable {
        let at: Double
        let name: String
    }

    static let shared = CalendarRigRecorder()
    private let lock = NSLock()
    private var events: [Event] = []

    func start() {
        RenderStats.observer = { name in CalendarRigRecorder.shared.note(name) }
        CalendarRigServer.shared.onRequest = { kind in CalendarRigRecorder.shared.note("request." + kind) }
    }

    func note(_ name: String) {
        lock.lock()
        events.append(Event(at: Date().timeIntervalSinceReferenceDate, name: name))
        lock.unlock()
    }

    var all: [Event] { lock.lock(); defer { lock.unlock() }; return events }
}

@MainActor
final class CalendarRigDriver {
    private struct Phase: Codable {
        let name: String
        let milliseconds: Int
        let counts: [String: Int]
        let frames: [String]
        var values: [String: Int] = [:]
    }

    private struct Report: Codable {
        var phases: [Phase] = []
        var timeline: [CalendarRigRecorder.Event] = []
        var blocksAgree = false
        var problems: [String] = []
    }

    private static var driver: CalendarRigDriver?
    private var report = Report()
    private var sinks: Set<AnyCancellable> = []
    private let occurrences = OccurrenceStore.shared
    private let server = CalendarRigServer.shared
    private let recorder = CalendarRigRecorder.shared
    private let began = Date()
    private let processStart = Date(timeIntervalSinceReferenceDate: CalendarRigDriver.processStart())

    static func startIfRequested() {
        guard CalendarRig.isRequested, driver == nil else { return }
        let next = CalendarRigDriver()
        driver = next
        if !SmartScheduleStore.shared.settings.hasHome {
            next.recorder.note("rig.homeMissingAtStart")
            SmartScheduleStore.shared.setHome(latitude: 37.77, longitude: -122.42, label: "Home")
        }
        next.sinks.insert(next.occurrences.$occurrences.dropFirst().sink { _ in CalendarRigRecorder.shared.note("published.occurrences") })
        next.sinks.insert(next.occurrences.$planningWindowRevision.dropFirst().sink { _ in CalendarRigRecorder.shared.note("published.window") })
        Task { @MainActor in await next.run() }
    }

    private static func processStart() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date().timeIntervalSinceReferenceDate }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000).timeIntervalSinceReferenceDate
    }

    private func run() async {
        await wait(60) { self.recorder.all.contains { $0.name == "Grid.resize" } }
        let firstFrame = recorder.all.firstIndex { $0.name == "Grid.resize" } ?? 0
        await pause(0.1)
        capture("first")
        await wait(150) { self.occurrences.lastComputed != nil }
        await settle(quietFor: 5, atLeast: 10)
        capture("settled")
        let planAfterFirstFrame = recorder.all[firstFrame...].filter { Self.planViews.contains($0.name) }.count
        await close("launch", since: processStart, values: ["planAfterFirstFrame": planAfterFirstFrame])

        var from = Date()
        await occurrences.recompute(reason: "rig unchanged")
        let returned = since(from)
        await settle()
        await close("unchanged", since: from, values: ["callerWaited": returned])

        from = Date()
        await occurrences.recompute(reason: "rig unchanged again")
        await settle()
        await close("unchangedAgain", since: from)

        await publishWhatThePlanDoesNotShow()
        await changeWhileBusy()
        await changeOnAnotherDevice()
        await replaceWhatWasCarried()
        await letLeftoversGo()

        report.blocksAgree = blocksAgree()
        if !SmartScheduleStore.shared.settings.hasHome { report.problems.append("the home place was lost") }
        if !occurrences.occurrences.contains(where: { $0.travel != nil }) { report.problems.append("no travel time was worked out") }
        report.timeline = recorder.all.map { .init(at: ($0.at - processStart.timeIntervalSinceReferenceDate) * 1000, name: $0.name) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(report).write(to: CalendarRig.outputURL!.appendingPathComponent("report.json"), options: .atomic)
        exit(0)
    }

    private static let planViews: Set<String> = ["PlannerTab", "WeekView", "MacWeekView"]

    private func publishWhatThePlanDoesNotShow() async {
        let from = Date()
        AppVisibility.shared.set(active: false)
        for _ in 0..<5 {
            WeatherStore.shared.objectWillChange.send()
            await pause(0.1)
        }
        AppVisibility.shared.set(active: true)
        await pause(1)
        await close("unseen", since: from)
    }

    private func changeWhileBusy() async {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: Date())) ?? Date()
        let offset = recorder.all.filter { $0.name == "request.write" }.count
        let from = Date()
        server.move("focus3", in: CalendarRigServer.side, to: elsewhere("focus3", in: CalendarRigServer.side, from: day.addingTimeInterval(16.5 * 3600)), minutes: 90)
        GoogleCalendarService.shared.invalidateEventCache()
        occurrences.requestRecompute(reason: "rig first change")
        await wait(20) { self.recorder.all.filter { $0.name == "request.write" }.count > offset }
        let changed = Date()
        let target = elsewhere("review3", in: CalendarRigServer.work, from: day.addingTimeInterval(12.1 * 3600))
        server.move("review3", in: CalendarRigServer.work, to: target, minutes: 45)
        GoogleCalendarService.shared.invalidateEventCache()
        let caller = Task { @MainActor in
            await self.occurrences.recompute(reason: "rig second change")
            return self.since(changed)
        }
        await wait(30) { self.shows("review3", at: target) }
        let shown = since(changed)
        let returned = await caller.value
        await settle()
        await close("changeWhileBusy", since: from, values: ["shownAfter": shown, "callerWaited": returned])
    }

    private func elsewhere(_ id: String, in calendar: String, from first: Date) -> Date {
        let current = ((server.liveEvents(calendar).first { $0["id"] as? String == id }?["start"] as? [String: Any])?["dateTime"] as? String)
            .flatMap(GoogleCalendarDates.parseRFC3339)
        let step = current.map { Int(($0.timeIntervalSince(first) / 300).rounded()) } ?? -1
        return first.addingTimeInterval(Double((0..<8).contains(step) ? (step + 1) % 8 : 0) * 300)
    }

    private func changeOnAnotherDevice() async {
        let mirror = server.liveEvents(CalendarRigServer.work).first {
            (($0["extendedProperties"] as? [String: Any])?["private"] as? [String: String])?[GoogleBusyBlocks.itemIDKey] != nil
        }
        guard let id = mirror?["id"] as? String else { report.problems.append("no busy block to disturb"); return }
        let from = Date()
        server.move(id, in: CalendarRigServer.work, to: Date().addingTimeInterval(30 * 86_400), minutes: 15)
        GoogleCalendarService.shared.invalidateEventCache()
        await occurrences.recompute(reason: "rig other device")
        await settle()
        await close("otherDevice", since: from)
    }

    private func replaceWhatWasCarried() async {
        let place = "48 Mill Lane"
        let names: Set<String> = [place, "Studio"]
        let smart = SmartScheduleStore.shared
        let from = Date()
        let visit = Self.laterToday(from)
        if let visit {
            server.add("visit", "Studio visit", in: CalendarRigServer.personal, at: visit, minutes: 45, place: place)
            GoogleCalendarService.shared.invalidateEventCache()
            await occurrences.recompute(reason: "rig visit")
            await settle()
        }
        let onScreen = drawnMode(to: names) != nil
        let changed = Date()
        smart.setMode(.walk, forPlace: place, fallbackName: "Studio", coordinate: CalendarRig.place)
        await wait(30) { self.travel(to: place, other: .walk) == 0 }
        let shown = since(changed)
        await settle()
        capture("recheck")
        var carriedLeft = carried(to: place, other: .walk)
        var drawnCarried = onScreen && drawnMode(to: names) != .walk ? 1 : 0
        smart.settings.savedPlaces.removeAll { $0.query == SavedPlace.key(place) }
        await wait(30) { self.travel(to: place, other: .drive) == 0 }
        await settle()
        carriedLeft += carried(to: place, other: .drive)
        drawnCarried += onScreen && drawnMode(to: names) != .drive ? 1 : 0
        if visit != nil {
            server.cancel("visit", in: CalendarRigServer.personal)
            GoogleCalendarService.shared.invalidateEventCache()
            await occurrences.recompute(reason: "rig visit gone")
            await settle()
        }
        await close("recheck", since: from, values: ["shownAfter": shown, "carriedLeft": carriedLeft,
                                                    "drawnCarried": drawnCarried, "bandOnScreen": onScreen ? 1 : 0])
    }

    private static func laterToday(_ now: Date) -> Date? {
        let calendar = Calendar.current
        let soon = now.addingTimeInterval(2 * 3600)
        let start = Date(timeIntervalSinceReferenceDate: (soon.timeIntervalSinceReferenceDate / 300).rounded(.up) * 300)
        guard let latest = calendar.date(bySettingHour: 23, minute: 0, second: 0, of: now), start <= latest else { return nil }
        return start
    }

    private func drawnMode(to places: Set<String>) -> TransitMode? {
        for event in recorder.all.reversed() where event.name.hasPrefix("TravelBand.there.") {
            let parts = event.name.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, places.contains(String(parts[3])) else { continue }
            return TransitMode(rawValue: String(parts[2]))
        }
        return nil
    }

    private func travel(to place: String, other mode: TransitMode) -> Int? {
        let rows = occurrences.occurrences.filter { $0.travel?.query == place && $0.resolvedEnd > Date() }
        return rows.isEmpty ? nil : rows.filter { $0.travel?.mode != mode }.count
    }

    private func carried(to place: String, other mode: TransitMode) -> Int {
        guard let count = travel(to: place, other: mode) else {
            report.problems.append("no travel to \(place) is shown")
            return 0
        }
        return count
    }

    private func letLeftoversGo() async {
        let from = Date()
        await pause(BlockRemovalGate.confirmationDelay + 2)
        for _ in 0..<2 {
            GoogleCalendarService.shared.invalidateEventCache()
            await occurrences.recompute(reason: "rig leftovers")
            await settle()
        }
        await close("leftovers", since: from)
    }

    private func shows(_ id: String, at date: Date) -> Bool {
        occurrences.occurrences.contains {
            $0.meeting?.eventID?.hasSuffix(Data(id.utf8).base64EncodedString()) == true && abs($0.start.timeIntervalSince(date)) < 1
                || $0.title == "Design review" && abs($0.start.timeIntervalSince(date)) < 1
        }
    }

    private func blocksAgree() -> Bool {
        let now = Date()
        func parsed(_ calendar: String) -> [(event: GoogleEvent, span: (start: Date, end: Date))] {
            server.liveEvents(calendar).compactMap { raw in
                guard let data = try? JSONSerialization.data(withJSONObject: raw),
                      let event = try? JSONDecoder().decode(GoogleEvent.self, from: data),
                      let span = GoogleCalendarDates.range(of: event) else { return nil }
                return (event, (span.start, span.end))
            }
        }
        let calendars = [CalendarRigServer.personal, CalendarRigServer.work, CalendarRigServer.side]
        let contents = Dictionary(uniqueKeysWithValues: calendars.map { ($0, parsed($0)) })
        var agrees = true
        for source in calendars {
            for item in contents[source] ?? [] where item.event.start?.dateTime != nil && item.span.start > now
                && GoogleEventWindowBuilder.ownership(of: item.event) == nil {
                for target in calendars where target != source {
                    let copies = (contents[target] ?? []).filter {
                        GoogleEventWindowBuilder.ownership(of: $0.event) != nil
                            && abs($0.span.start.timeIntervalSince(item.span.start)) < 1
                            && abs($0.span.end.timeIntervalSince(item.span.end)) < 1
                    }
                    if copies.count != 1 {
                        agrees = false
                        report.problems.append("\(copies.count) copies of \(item.event.id ?? "?") on \(target)")
                    }
                }
            }
        }
        let wanted = contents.mapValues { items in
            Set(items.filter { GoogleEventWindowBuilder.ownership(of: $0.event) == nil }.map { DateInterval(start: $0.span.start, end: $0.span.end) })
        }
        for (calendar, items) in contents {
            let elsewhere = wanted.filter { $0.key != calendar }.values.reduce(into: Set<DateInterval>()) { $0.formUnion($1) }
            for item in items where item.span.start > now {
                guard let copy = GoogleEventWindowBuilder.ownership(of: item.event), copy.appItemID.hasPrefix("mirror-"),
                      !elsewhere.contains(DateInterval(start: item.span.start, end: item.span.end)) else { continue }
                agrees = false
                report.problems.append("a copy on \(calendar) belongs to no event")
            }
        }
        return agrees
    }

    private var closedAt = 0
    private func close(_ name: String, since start: Date, values: [String: Int] = [:]) async {
        let all = recorder.all
        let slice = all[closedAt...]
        closedAt = all.count
        report.phases.append(Phase(
            name: name, milliseconds: slice.last { !$0.name.hasPrefix("rig.") && !$0.name.hasPrefix("TravelBand.") }.map { Int(($0.at - start.timeIntervalSinceReferenceDate) * 1000) } ?? 0,
            counts: Dictionary(slice.filter { !$0.name.hasPrefix("Grid.frame") }.map { ($0.name, 1) }, uniquingKeysWith: +),
            frames: slice.filter { $0.name.hasPrefix("Grid.frame") }.map(\.name), values: values))
    }

    private func settle(quietFor quiet: TimeInterval = 4, atLeast: TimeInterval = 0) async {
        await wait(90) {
            let last = self.recorder.all.last(where: { $0.name.hasPrefix("request.") || $0.name.hasPrefix("published.") })?.at ?? 0
            let now = Date()
            return now.timeIntervalSinceReferenceDate - last > quiet && now.timeIntervalSince(self.began) > atLeast
        }
    }

    private func wait(_ limit: TimeInterval, until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(limit)
        while !done() {
            guard Date() < deadline else { report.problems.append("timed out after \(Int(limit)) s"); return }
            await pause(0.02)
        }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func since(_ date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    private func capture(_ name: String) {
        recorder.note("rig.capture." + name)
        let url = CalendarRig.outputURL!.appendingPathComponent(name + ".png")
        #if os(macOS)
        guard let view = Self.window?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        #else
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        try? image.pngData()?.write(to: url)
        #endif
    }

    #if os(macOS)
    private static var window: NSWindow?

    static func host(_ makeRoot: () -> NSView) {
        guard CalendarRig.isRequested, window == nil else { return }
        let root = makeRoot()
        let size = CGSize(width: 1120, height: 780)
        let next = MailKeyDriverWindow(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        next.isReleasedWhenClosed = false
        root.frame = NSRect(origin: .zero, size: size)
        next.contentView = root
        next.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        next.alphaValue = 0
        next.orderBack(nil)
        window = next
        startIfRequested()
    }
    #endif
}
#endif
