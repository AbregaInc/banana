import XCTest

final class AssistantHistoryFilesTests: XCTestCase {
    func testErasingConversationDraftsDoesNotAffectAnotherOwnersDraft() throws {
        let suite = "assistant-history-drafts-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let files = AssistantHistoryFiles(root: FileManager.default.temporaryDirectory, defaults: defaults, previouslyBound: "first")
        let first = files.key("assistant.draft", for: "first")
        let second = files.key("assistant.draft", for: "second")
        let firstDraft = AssistantHistoryFiles.draftKey(first, conversation: "1")
        let secondDraft = AssistantHistoryFiles.draftKey(second, conversation: "1")
        defaults.set("legacy", forKey: first)
        defaults.set("first draft", forKey: firstDraft)
        defaults.set("second draft", forKey: secondDraft)

        AssistantHistoryFiles.eraseDrafts(first, defaults: defaults)

        XCTAssertNil(defaults.string(forKey: first))
        XCTAssertNil(defaults.string(forKey: firstDraft))
        XCTAssertEqual(defaults.string(forKey: secondDraft), "second draft")
    }

    func testClearingThePreviousAccountRetiresItsDatabasePendingInputAndPreferencesAcrossRelaunch() throws {
        let suite = "assistant-history-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let files = AssistantHistoryFiles(root: root, defaults: defaults, previouslyBound: "first")
        XCTAssertEqual(files.directory(for: "first").lastPathComponent, "PiAssistant")
        for owner in ["first", "second"] {
            let directory = files.directory(for: owner)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for item in ["conversation.sqlite", "pending-input.json"] {
                try Data(owner.utf8).write(to: directory.appendingPathComponent(item))
            }
            for setting in ["assistant.selection", "assistant.savedNotes", "assistant.draft"] {
                defaults.set(owner, forKey: files.key(setting, for: owner))
            }
        }
        files.bind("second")
        try files.erase("first")
        let reopened = AssistantHistoryFiles(root: root, defaults: defaults, previouslyBound: "second")
        XCTAssertEqual(reopened.lastOwner, "second")
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.directory(for: "first").path))
        for item in ["conversation.sqlite", "pending-input.json"] {
            XCTAssertEqual(try Data(contentsOf: reopened.directory(for: "second").appendingPathComponent(item)), Data("second".utf8))
        }
        for setting in ["assistant.selection", "assistant.savedNotes", "assistant.draft"] {
            XCTAssertNil(defaults.object(forKey: reopened.key(setting, for: "first")))
            XCTAssertEqual(defaults.string(forKey: reopened.key(setting, for: "second")), "second")
        }
    }
}
