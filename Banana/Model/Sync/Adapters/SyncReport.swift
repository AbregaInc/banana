import Foundation

enum SyncReport {
    static func changed(_ type: String, _ ids: [String]) {
        guard !ids.isEmpty else { return }
        onMain { MoveOver.changed(type: type, ids: ids) }
    }

    static func deleted(_ type: String, _ ids: [String]) {
        guard !ids.isEmpty else { return }
        onMain { MoveOver.deleted(type: type, ids: ids) }
    }

    static func arrived(_ type: String, _ ids: [String]) {
        guard !ids.isEmpty else { return }
        onMain { MoveOver.arrived(type: type, ids: ids) }
    }

    static func diff<Value: Equatable>(_ before: [String: Value], _ after: [String: Value]) -> (changed: [String], gone: [String]) {
        let changed = after.filter { before[$0.key] != $0.value }.map(\.key).sorted()
        let gone = before.keys.filter { after[$0] == nil }.sorted()
        return (changed, gone)
    }

    private static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            Task { @MainActor in body() }
        }
    }
}
