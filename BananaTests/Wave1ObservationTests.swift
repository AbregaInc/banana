import Foundation
import Observation
import XCTest

@MainActor
final class Wave1ObservationTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        var raised = false
    }

    func testAppSettingsUnrelatedMutationDoesNotNotifyReader() {
        let key = "appSettings"
        let saved = UserDefaults.standard.data(forKey: key)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let settings = AppSettings()
        let flag = Flag()

        withObservationTracking {
            _ = settings.distanceUnit
        } onChange: {
            flag.raised = true
        }

        settings.sleepTimerMinutes = settings.sleepTimerMinutes == 30 ? 45 : 30
        XCTAssertFalse(flag.raised)

        settings.distanceUnit = settings.distanceUnit == .miles ? .kilometers : .miles
        XCTAssertTrue(flag.raised)
    }

    func testAppSettingsIdenticalAssignmentSkipsOnChange() {
        let key = "appSettings"
        let saved = UserDefaults.standard.data(forKey: key)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let settings = AppSettings()
        var changes = 0
        settings.onChange = { changes += 1 }

        let current = settings.sleepTimerMinutes
        settings.sleepTimerMinutes = current
        XCTAssertEqual(changes, 0)

        settings.sleepTimerMinutes = current == 30 ? 45 : 30
        XCTAssertEqual(changes, 1)
    }

    #if BANANA_MODULE_PODCASTS
    func testPlaybackClockUnrelatedMutationDoesNotNotifyReader() {
        let clock = PlaybackClock()
        let flag = Flag()

        withObservationTracking {
            _ = clock.duration
        } onChange: {
            flag.raised = true
        }

        clock.time = 42
        XCTAssertFalse(flag.raised)

        clock.duration = 120
        XCTAssertTrue(flag.raised)
    }

    func testPlayerControllerUnrelatedMutationDoesNotNotifyReader() {
        let player = PlayerController()
        let flag = Flag()

        withObservationTracking {
            _ = player.isPlaying
        } onChange: {
            flag.raised = true
        }

        player.setSpeed(1.5)
        XCTAssertFalse(flag.raised)

        let speedFlag = Flag()
        withObservationTracking {
            _ = player.speed
        } onChange: {
            speedFlag.raised = true
        }

        player.startSleepTimer(minutes: 15)
        XCTAssertFalse(speedFlag.raised)
        player.cancelSleepTimer()
        XCTAssertFalse(speedFlag.raised)

        player.setSpeed(2.0)
        XCTAssertTrue(speedFlag.raised)
    }
    #endif
}
