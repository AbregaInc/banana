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
        capture(app, "Keyboard")
        tap("voice.dictate", in: app)
        XCTAssertTrue(app.staticTexts["voice.listening"].waitForExistence(timeout: 5))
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
        tap("Start", in: conversation)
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
        app.launchArguments = ["--settings", "--settings-page", "permissions", "--disable-icloud",
                               "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let remove = app.buttons["Remove dictation model"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 20), app.debugDescription)
        if !remove.isHittable { app.swipeUp() }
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
}
