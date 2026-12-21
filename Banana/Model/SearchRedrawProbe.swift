#if DEBUG && os(iOS) && BANANA_AI
import Combine
import SwiftUI

@MainActor
final class SearchRedrawProbe: ObservableObject {
    static let shared = SearchRedrawProbe()

    @Published private(set) var summary: String?
    private var started = false

    static var requestedUpdates: Int? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--search-redraw-probe"), arguments.indices.contains(flag + 1),
              let count = Int(arguments[flag + 1]), (1...200).contains(count) else { return nil }
        return count
    }

    func runWhileConversationShows() async {
        guard let updates = Self.requestedUpdates, !started else { return }
        started = true
        try? await Task.sleep(for: .seconds(3))
        let store = OccurrenceStore.shared
        let search = ShellSearch.shared
        var calendarPublications = 0
        var searchPublications = 0
        let counting = [
            store.objectWillChange.sink { _ in calendarPublications += 1 },
            search.objectWillChange.sink { _ in searchPublications += 1 },
        ]
        let before = RenderStats.lifetimeSnapshot()
        let searchMode = String(describing: search.mode)
        for step in 0..<updates {
            store.publishProbeCalendarChange(step)
            refreshMailResults(search, more: step % 4 >= 2)
            try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: .seconds(1))
        counting.forEach { $0.cancel() }
        let after = RenderStats.lifetimeSnapshot()
        let renders = after.reduce(into: [String: Int]()) { result, entry in
            let delta = entry.value - before[entry.key, default: 0]
            if delta > 0 { result[entry.key] = delta }
        }
        let report: [String: Any] = [
            "calendarUpdates": updates, "calendarPublications": calendarPublications, "searchPublications": searchPublications,
            "searchMode": searchMode, "conversationShowing": PageChrome.shared.showAssistant, "renders": renders,
        ]
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "search-redraw-probe.json")
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        print("SEARCH_REDRAW_PROBE \(url.path(percentEncoded: false))")
        summary = "searchMode=\(searchMode) updates=\(updates) searchPublications=\(searchPublications) " +
            "ShellSearchResults=\(renders["ShellSearchResults", default: 0])"
    }

    private func refreshMailResults(_ search: ShellSearch, more: Bool) {
        #if BANANA_UNRELEASED
        let snapshot = MailListSnapshot(scope: MailScope(place: .search(search.text)), rows: [],
                                        total: MailCount(value: more ? 40 : 0, isAtLeast: more), hasMore: more,
                                        stillLoading: 0, isRebuilding: false, remote: nil, coverage: nil, appliedThrough: 0)
        search.show(mail: snapshot, searched: search.text)
        #endif
    }
}

struct SearchRedrawProbeLabel: View {
    @ObservedObject private var probe = SearchRedrawProbe.shared

    var body: some View {
        if let summary = probe.summary {
            Text(summary).font(.caption).accessibilityIdentifier("assistant.test.redraws")
        }
    }
}
#endif
