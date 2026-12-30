import XCTest
import os

final class WellnessPersistenceTests: XCTestCase {
    private func makeTempDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMeal(index: Int, date: Date = Date(timeIntervalSince1970: 1_792_700_000)) -> MealEntry {
        MealEntry(
            date: date.addingTimeInterval(Double(-index * 60)),
            items: [
                MealItem(
                    name: "Food \(index)",
                    serving: "1 serving",
                    macros: NutritionMacros(calories: 320, proteinGrams: 24, carbohydrateGrams: 35, fatGrams: 9),
                    confidence: 0.9,
                    grams: 180
                )
            ],
            source: .manual,
            name: "Meal \(index)"
        )
    }

    private func makeLargeSnapshot(mealCount: Int, logCount: Int) -> WellnessSnapshot {
        let baseDate = Date(timeIntervalSince1970: 1_792_700_000)
        let supplementID = UUID()
        var snapshot = WellnessSnapshot()
        snapshot.meals = (0..<mealCount).map { makeMeal(index: $0, date: baseDate) }
        snapshot.supplementLogs = (0..<logCount).map { index in
            SupplementLog(
                supplementID: supplementID,
                date: baseDate.addingTimeInterval(Double(-index * 3600)),
                status: index.isMultiple(of: 2) ? .taken : .skipped
            )
        }
        return snapshot
    }

    @MainActor
    func testScheduleSaveReturnsBeforeALargeDatasetIsWrittenOffTheMainThread() async throws {
        let dir = try makeTempDirectory("WellnessPersistenceBenchmark")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "wellness.json")
        let mayWrite = DispatchSemaphore(value: 0)
        let wroteOnMainThread = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let coordinator = WellnessPersistenceCoordinator(fileURL: fileURL, writeSnapshot: { snapshot, url in
            mayWrite.wait()
            let onMain = Thread.isMainThread
            wroteOnMainThread.withLock { $0 = onMain }
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        })
        let large = makeLargeSnapshot(mealCount: 1_000, logCount: 2_000)

        coordinator.scheduleSave(large, revision: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        mayWrite.signal()

        await coordinator.flush()
        XCTAssertEqual(wroteOnMainThread.withLock { $0 }, false)

        let decoded = try JSONDecoder().decode(WellnessSnapshot.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(decoded.meals.count, 1_000)
        XCTAssertEqual(decoded.supplementLogs.count, 2_000)
        XCTAssertEqual(decoded.meals.first?.id, large.meals.first?.id)
    }

    func testBurstOfFiveEditsFollowedByMealCoalescesToAtMostTwoWrites() async throws {
        let dir = try makeTempDirectory("WellnessPersistenceBurst")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "wellness.json")

        let writeCount = OSAllocatedUnfairLock(initialState: 0)
        let firstWriteStarted = DispatchSemaphore(value: 0)
        let allowFirstWriteToFinish = DispatchSemaphore(value: 0)

        let coordinator = WellnessPersistenceCoordinator(
            fileURL: fileURL,
            writeSnapshot: { snapshot, url in
                let count = writeCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 1 {
                    firstWriteStarted.signal()
                    allowFirstWriteToFinish.wait()
                }
                let data = try JSONEncoder().encode(snapshot)
                try HealthFileProtection.write(data, to: url)
            }
        )

        var snapshot = WellnessSnapshot()
        for editIndex in 1...5 {
            snapshot.foodCorrections["food-\(editIndex)"] = FoodCorrection(
                macros: NutritionMacros(calories: Double(100 * editIndex), proteinGrams: 10),
                serving: "1 cup",
                observedCount: editIndex
            )
            coordinator.scheduleSave(snapshot, revision: UInt64(editIndex))
            if editIndex == 1 {
                firstWriteStarted.wait()
            }
        }

        let finalMeal = makeMeal(index: 99)
        snapshot.meals.insert(finalMeal, at: 0)
        coordinator.scheduleSave(snapshot, revision: 6)

        allowFirstWriteToFinish.signal()
        await coordinator.flush()

        let totalWrites = writeCount.withLock { $0 }
        XCTAssertLessThanOrEqual(totalWrites, 2)
        XCTAssertLessThan(totalWrites, 6)

        let decoded = try JSONDecoder().decode(WellnessSnapshot.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(decoded.foodCorrections.count, 5)
        XCTAssertEqual(decoded.meals, [finalMeal])
    }

    func testInterleavedScheduleSaveCommitStagedAndWriteDurableConvergeToLatestRevision() async throws {
        let dir = try makeTempDirectory("WellnessPersistenceConcurrency")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "wellness.json")

        let coordinator = WellnessPersistenceCoordinator(fileURL: fileURL)
        let baseDate = Date(timeIntervalSince1970: 1_792_700_000)

        var state = WellnessSnapshot()
        var revision: UInt64 = 0

        for step in 1...10 {
            let meal = makeMeal(index: step, date: baseDate)
            state.meals.insert(meal, at: 0)
            revision += 1
            coordinator.scheduleSave(state, revision: revision)

            if step.isMultiple(of: 3) {
                let repeatedMeal = makeMeal(index: 100 + step, date: baseDate)
                state.meals.insert(repeatedMeal, at: 0)
                let staged = try MealRepeatPersistence.stage(state, beside: fileURL)
                revision += 1
                try await coordinator.commitStaged(staged, revision: revision)
            }

            if step.isMultiple(of: 4) {
                let assistantMeal = makeMeal(index: 200 + step, date: baseDate)
                state.meals.insert(assistantMeal, at: 0)
                revision += 1
                try await coordinator.writeDurable(state, revision: revision)
            }
        }

        let stale = WellnessSnapshot()
        coordinator.scheduleSave(stale, revision: 1)

        await coordinator.flush()

        let decoded = try JSONDecoder().decode(WellnessSnapshot.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(decoded.meals, state.meals)
        XCTAssertEqual(decoded.foodCorrections, state.foodCorrections)
        XCTAssertEqual(decoded.supplementLogs, state.supplementLogs)
    }

    func testFailedDurableWriteDoesNotDiscardEarlierPendingSave() async throws {
        let dir = try makeTempDirectory("WellnessPersistenceFailure")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "wellness.json")

        let failNext = OSAllocatedUnfairLock(initialState: false)
        let coordinator = WellnessPersistenceCoordinator(
            fileURL: fileURL,
            writeSnapshot: { snapshot, url in
                let shouldFail = failNext.withLock { flag -> Bool in
                    if flag {
                        flag = false
                        return true
                    }
                    return false
                }
                if shouldFail {
                    throw CocoaError(.fileWriteUnknown)
                }
                let data = try JSONEncoder().encode(snapshot)
                try HealthFileProtection.write(data, to: url)
            }
        )

        var first = WellnessSnapshot()
        first.meals = [makeMeal(index: 1)]
        coordinator.scheduleSave(first, revision: 1)
        await coordinator.flush()

        var second = first
        second.meals.insert(makeMeal(index: 2), at: 0)
        failNext.withLock { $0 = true }
        do {
            try await coordinator.writeDurable(second, revision: 2)
            XCTFail("Expected durable write to fail")
        } catch {
        }

        var third = first
        third.meals.insert(makeMeal(index: 3), at: 0)
        coordinator.scheduleSave(third, revision: 3)
        await coordinator.flush()

        let decoded = try JSONDecoder().decode(WellnessSnapshot.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(decoded.meals, third.meals)
    }

    func testFlushReturnsImmediatelyWhenIdle() async throws {
        let dir = try makeTempDirectory("WellnessPersistenceIdleFlush")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "wellness.json")
        let coordinator = WellnessPersistenceCoordinator(fileURL: fileURL)

        await coordinator.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
    }

    func testWellnessStoreDoesNotInvokeDiskWriteOrSnapshotEncodingOnMainActor() throws {
        let source = try String(
            contentsOf: SourceTree.root.appending(path: "Banana/Model/WellnessStore.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(source.contains("JSONEncoder().encode"))
        XCTAssertFalse(source.contains("HealthFileProtection.write"))
        XCTAssertFalse(source.contains("HealthFileProtection.replace"))
        XCTAssertFalse(source.contains("MealRepeatPersistence.commit"))
    }
}
