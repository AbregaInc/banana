#if BANANA_FEATURE_VOICE
import XCTest

final class VoiceUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ fixture: String? = "Show my day plan", audio: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--assistant-test", "--assistant-reset", "--ui-preview", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launchEnvironment["BANANA_TEST_DICTATION"] = fixture
        app.launchEnvironment["BANANA_TEST_AUDIO"] = audio
        app.launch()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 25), app.debugDescription)
        input.tap()
        return app
    }

    private func tap(_ id: String, in app: XCUIApplication) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(button.isHittable, app.debugDescription)
        button.tap()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = name
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testDictationKeepsDraftAndNeverSends() {
        let app = launch()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        input.typeText("Please")
        let mic = app.buttons["voice.dictate"].firstMatch
        let dismiss = app.buttons["voice.dismiss"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        let startFrame = mic.frame
        let dismissFrame = dismiss.frame
        XCTAssertFalse(startFrame.intersects(dismissFrame))
        XCTAssertGreaterThanOrEqual(startFrame.height, 44)
        XCTAssertGreaterThanOrEqual(dismissFrame.width, 44)
        capture(app, "Keyboard")
        tap("voice.dictate", in: app)
        XCTAssertTrue(app.staticTexts["voice.listening"].waitForExistence(timeout: 5))
        let finish = app.buttons["voice.finish"].firstMatch.frame
        let cancel = app.buttons["voice.cancel"].firstMatch.frame
        XCTAssertGreaterThanOrEqual(finish.width, 44)
        XCTAssertGreaterThanOrEqual(cancel.height, 44)
        XCTAssertFalse(finish.intersects(cancel))
        XCTAssertEqual(dismissFrame.midX, cancel.midX, accuracy: 2)
        if startFrame.midX > dismissFrame.midX {
            XCTAssertEqual(startFrame.maxX, finish.maxX, accuracy: 2)
        } else {
            XCTAssertEqual(startFrame.minX, finish.minX, accuracy: 2)
        }
        capture(app, "Recording")
        tap("voice.cancel", in: app)
        XCTAssertEqual(input.value as? String, "Please")
        tap("voice.dictate", in: app)
        tap("voice.finish", in: app)
        XCTAssertTrue(waitUntil { input.value as? String == "Please Show my day plan" }, app.debugDescription)
        XCTAssertFalse(app.staticTexts["assistant.message.user"].exists)
        XCTAssertTrue(app.buttons["assistant.send"].isEnabled)
        capture(app, "Editable dictation")
    }

    func testFirstUseOffersOfflineModelWithoutRecording() {
        let app = launch("missing")
        tap("voice.dictate", in: app)
        XCTAssertTrue(app.buttons["voice.download"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["voice.download"].label.contains("Download and dictate"))
        XCTAssertFalse(app.staticTexts["voice.listening"].exists)
        capture(app, "Model offer")
        tap("voice.cancel", in: app)
        XCTAssertTrue(app.buttons["voice.dictate"].waitForExistence(timeout: 5))
    }

    func testEventTitleAcceptsDictation() {
        let app = XCUIApplication()
        app.launchArguments = ["--new-calendar-event", "--ui-audit", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launchEnvironment["BANANA_TEST_DICTATION"] = "Project review"
        app.launch()
        let title = app.textFields["event.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        title.tap()
        tap("voice.dictate", in: app)
        tap("voice.finish", in: app)
        XCTAssertTrue(waitUntil { title.value as? String == "Project review" }, app.debugDescription)
        capture(app, "Calendar title")
    }

    func testDownloadedModelDecodesAfterRelaunch() throws {
        guard let audio = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO"] else {
            throw XCTSkip("Supply a base64 WAV of Show my day plan to exercise the full download and decoder")
        }
        let app = launch(nil, audio: audio)
        tap("voice.dictate", in: app)
        if app.buttons["voice.download"].waitForExistence(timeout: 5) {
            tap("voice.download", in: app)
            XCTAssertTrue(app.staticTexts["Ready offline"].waitForExistence(timeout: 240), app.debugDescription)
        }
        app.terminate()
        let reopened = launch(nil, audio: audio)
        tap("voice.dictate", in: reopened)
        tap("voice.finish", in: reopened)
        let input = reopened.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 45) {
            (input.value as? String)?.lowercased().contains("show my day plan") == true
        }, reopened.debugDescription)
        capture(reopened, "On-device recognition")
        reopened.terminate()
        let conversation = launch(nil, audio: audio)
        tap("assistant.voice", in: conversation)
        if conversation.buttons["Start"].waitForExistence(timeout: 5) {
            tap("Start", in: conversation)
        }
        tap("voice.finish", in: conversation)
        XCTAssertTrue(conversation.staticTexts["assistant.message.user"].waitForExistence(timeout: 45))
        XCTAssertTrue(conversation.staticTexts["voice.speaking"].waitForExistence(timeout: 10), conversation.debugDescription)
        tap("voice.cancel", in: conversation)
        XCTAssertTrue(conversation.buttons["assistant.voice"].waitForExistence(timeout: 5))
    }

    func testRemoveTestModelInSettings() throws {
        guard ProcessInfo.processInfo.environment["BANANA_REMOVE_TEST_MODEL"] == "1" else {
            throw XCTSkip("Only remove a model explicitly installed for this simulator test")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--settings", "--settings-page", "dictation", "--disable-icloud",
                               "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let remove = app.buttons["Remove dictation model"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        capture(app, "Dictation settings")
        remove.tap()
        tap("Remove", in: app)
        XCTAssertTrue(app.buttons["voice.settings.download"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testPermissionRecovery() {
        let app = launch("denied")
        tap("voice.dictate", in: app)
        XCTAssertTrue(app.staticTexts["Microphone off"].waitForExistence(timeout: 5))
        tap("voice.cancel", in: app)
        XCTAssertTrue(app.buttons["voice.dictate"].waitForExistence(timeout: 5))
    }

    func testVoiceConversationReadsAgendaThenListensAgain() {
        let app = launch()
        tap("assistant.voice", in: app)
        tap("Start", in: app)
        tap("voice.finish", in: app)
        XCTAssertTrue(app.buttons["Open Plan"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["voice.speaking"].waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "Spoken agenda")
        tap("voice.interrupt", in: app)
        XCTAssertTrue(app.staticTexts["voice.listening"].waitForExistence(timeout: 5))
        tap("voice.finish", in: app)
        XCTAssertTrue(waitUntil { app.staticTexts.matching(identifier: "assistant.message.user").count == 2 })
        XCTAssertTrue(app.staticTexts["voice.speaking"].waitForExistence(timeout: 5), app.debugDescription)
        tap("voice.cancel", in: app)
        XCTAssertTrue(app.buttons["assistant.voice"].waitForExistence(timeout: 5))
    }

    func testPersonalVocabularyAddAndRemoveInSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["--settings", "--settings-page", "dictation", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let field = app.textFields["voice.vocab.input"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<4 where !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText("Noor Haddad")

        let add = app.buttons["voice.vocab.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        if !add.isHittable, app.buttons["voice.dismiss"].exists {
            app.buttons["voice.dismiss"].tap()
        }
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        tap("voice.vocab.add", in: app)
        XCTAssertTrue(app.staticTexts["Noor Haddad"].waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "Personal vocabulary added")

        let remove = app.buttons["voice.vocab.remove.Noor Haddad"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        tap("voice.vocab.remove.Noor Haddad", in: app)
        XCTAssertTrue(app.staticTexts["Noor Haddad"].waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testMultiTurnAudioQueueConversationAndInterrupt() throws {
        guard let queue = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO_QUEUE"] else {
            throw XCTSkip("Supply BANANA_TEST_AUDIO_QUEUE JSON array of base64 WAV clips")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--assistant-test", "--assistant-reset", "--ui-preview", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launchEnvironment["BANANA_TEST_AUDIO_QUEUE"] = queue
        app.launch()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 25), app.debugDescription)
        input.tap()

        tap("assistant.voice", in: app)
        if app.buttons["Start"].waitForExistence(timeout: 5) {
            tap("Start", in: app)
        }
        if app.buttons["voice.download"].waitForExistence(timeout: 5) {
            tap("voice.download", in: app)
            XCTAssertTrue(app.staticTexts["Ready offline"].waitForExistence(timeout: 240), app.debugDescription)
            tap("assistant.voice", in: app)
        }

        tap("voice.finish", in: app)
        XCTAssertTrue(app.staticTexts["voice.speaking"].waitForExistence(timeout: 45), app.debugDescription)
        tap("voice.interrupt", in: app)
        XCTAssertTrue(app.staticTexts["voice.listening"].waitForExistence(timeout: 10), app.debugDescription)

        tap("voice.finish", in: app)
        XCTAssertTrue(waitUntil(timeout: 45) { app.staticTexts.matching(identifier: "assistant.message.user").count == 2 }, app.debugDescription)
        XCTAssertTrue(app.staticTexts["voice.speaking"].waitForExistence(timeout: 15), app.debugDescription)
        capture(app, "Multi-turn audio queue")
        tap("voice.cancel", in: app)
        XCTAssertTrue(app.buttons["assistant.voice"].waitForExistence(timeout: 5))
    }

    func testMeetingNoteDetailShowsPersonalNotesSummaryAndAskBanana() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "notes", "--notes", "--modules", "notes", "--assistant-test-navigation", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        if app.alerts.firstMatch.waitForExistence(timeout: 2),
           app.alerts.buttons["Don’t Allow"].exists {
            app.alerts.buttons["Don’t Allow"].tap()
        }

        let targetID = "99A5F6E1-9D7D-4D98-A8EA-610EF6E13B02"
        let detail = app.descendants(matching: .any)["notes.detail.\(targetID)"].firstMatch
        if !detail.waitForExistence(timeout: 5) {
            let row = app.descendants(matching: .any)["notes.row.\(targetID)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
            row.tap()
            XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        }

        XCTAssertTrue(app.textViews["note.userNotes"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["note.summarize"].waitForExistence(timeout: 5), app.debugDescription)
        let ask = app.buttons["note.askBanana"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !ask.isHittable { app.swipeUp() }
        tap("note.askBanana", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.noteContext"].waitForExistence(timeout: 15), app.debugDescription)
        capture(app, "Note Ask Banana sheet")
    }
}
#endif
