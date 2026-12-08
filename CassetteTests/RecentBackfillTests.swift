// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import XCTest
#if canImport(Cassette)
@testable import Cassette
#else
@testable import CassetteHealthBackfillCore
#endif

private nonisolated let backfillReferenceDate = Date(timeIntervalSince1970: 1_800_000_000)
private nonisolated let backfillEndpoint = "http://192.168.1.2:8787"
private nonisolated let backfillDays = ["2026-12-07", "2026-12-06", "2026-12-05"]

private nonisolated enum BackfillTestFailure: Error, Equatable {
    case offline, http500, invalidReceipt, unconfirmedReadback, queryIncomplete, diskFull
}

private nonisolated struct BackfillTestDirectory {
    let url: URL
    let store: RecentBackfillStore

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("cassette-backfill-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        store = RecentBackfillStore(fileURL: url.appendingPathComponent("checkpoint.json"))
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class RecentBackfillRunnerTests: XCTestCase {
    func testPersistsWholeQueueBeforeFirstReadAndEachAcknowledgedDay() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var observedPending: [[String]] = []
        let result = try await RecentBackfillRunner.run(checkpoint, now: { backfillReferenceDate }, save: {
            try directory.store.write($0, endpoint: backfillEndpoint)
        }, process: { _ in
            // This is the first code that would read HealthKit or issue a network request.
            let onDisk = try XCTUnwrap(directory.store.read(endpoint: backfillEndpoint))
            observedPending.append(onDisk.pendingDays)
            return .completed
        })
        XCTAssertEqual(observedPending, [backfillDays, Array(backfillDays.dropFirst()), [backfillDays[2]]])
        XCTAssertTrue(result.pendingDays.isEmpty)
        XCTAssertEqual(result.lastCompletedAt, backfillReferenceDate)
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), result)
    }

    func testFirstDayNetworkFailureRetainsEntireQueue() async throws {
        try await assertNetworkFailure(at: 0)
    }

    func testMiddleDayNetworkFailureRetainsFailedAndUnattemptedDates() async throws {
        try await assertNetworkFailure(at: 1)
    }

    func testLastDayNetworkFailureRemainsPendingWithoutCompletionTimestamp() async throws {
        try await assertNetworkFailure(at: 2)
    }

    private func assertNetworkFailure(at index: Int) async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let previousCompletion = backfillReferenceDate.addingTimeInterval(-60)
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays, lastCompletedAt: previousCompletion)
        var attempted: [String] = []
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, now: { backfillReferenceDate }, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { day in
                attempted.append(day)
                if day == backfillDays[index] { throw BackfillTestFailure.offline }
                return .completed
            })
            XCTFail("A network failure must not be reported as a completed run")
        } catch {
            XCTAssertEqual(error as? BackfillTestFailure, .offline)
        }
        let persisted = try XCTUnwrap(directory.store.read(endpoint: backfillEndpoint))
        XCTAssertEqual(attempted, Array(backfillDays.prefix(index + 1)))
        XCTAssertEqual(persisted.pendingDays, Array(backfillDays.dropFirst(index)))
        XCTAssertEqual(persisted.lastCompletedAt, previousCompletion)
    }

    func testRestartRetriesOnlyUnconfirmedDaysAndBypassesSixHourThrottle() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays, lastCompletedAt: backfillReferenceDate)
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { day in
                if day == backfillDays[1] { throw BackfillTestFailure.offline }
                return .completed
            })
            XCTFail("Expected interruption")
        } catch { XCTAssertEqual(error as? BackfillTestFailure, .offline) }

        // A new store models an app restart: no in-memory queue is reused.
        let restartedStore = RecentBackfillStore(fileURL: directory.store.fileURL)
        var resumed = try XCTUnwrap(restartedStore.read(endpoint: backfillEndpoint))
        let resumedAt = backfillReferenceDate.addingTimeInterval(1)
        XCTAssertTrue(resumed.prepare(recentDays: backfillDays, now: resumedAt, manual: false))
        var retried: [String] = []
        let result = try await RecentBackfillRunner.run(resumed, now: { resumedAt }, save: {
            try restartedStore.write($0, endpoint: backfillEndpoint)
        }, process: { day in
            retried.append(day)
            return .completed
        })
        XCTAssertEqual(retried, Array(backfillDays.dropFirst()))
        XCTAssertTrue(result.pendingDays.isEmpty)
        XCTAssertEqual(result.lastCompletedAt, resumedAt)
    }

    func testUnconfirmedServerAndHealthErrorsCannotRemoveTheLastDay() async throws {
        for failure in [BackfillTestFailure.http500, .invalidReceipt, .unconfirmedReadback, .queryIncomplete] {
            let directory = try BackfillTestDirectory()
            defer { directory.remove() }
            let checkpoint = RecentBackfillCheckpoint(pendingDays: [backfillDays[0]])
            do {
                _ = try await RecentBackfillRunner.run(checkpoint, save: {
                    try directory.store.write($0, endpoint: backfillEndpoint)
                }, process: { _ in throw failure })
                XCTFail("An unconfirmed result must remain pending: \(failure)")
            } catch { XCTAssertEqual(error as? BackfillTestFailure, failure) }
            let persisted = try XCTUnwrap(directory.store.read(endpoint: backfillEndpoint))
            XCTAssertEqual(persisted.pendingDays, [backfillDays[0]])
            XCTAssertNil(persisted.lastCompletedAt)
        }
    }

    func testUnconfirmedConflictRemainsPendingWhileLaterDatesCanComplete() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var attempted: [String] = []
        let result = try await RecentBackfillRunner.run(checkpoint, save: {
            try directory.store.write($0, endpoint: backfillEndpoint)
        }, process: { day in
            attempted.append(day)
            return day == backfillDays[0] ? .retryLater : .completed
        })
        XCTAssertEqual(attempted, backfillDays)
        XCTAssertEqual(result.pendingDays, [backfillDays[0]])
        XCTAssertNil(result.lastCompletedAt)
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), result)
    }

    func testCancellationBeforeFirstQueryStillPersistsQueue() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var requests = 0
        let task = Task { @MainActor in
            try await RecentBackfillRunner.run(checkpoint, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { _ in
                requests += 1
                return .completed
            })
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), checkpoint)
    }

    func testCancellationDuringRequestKeepsEvenAnUncertainAcknowledgementPending() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var attempted: [String] = []
        let task = Task { @MainActor in
            try await RecentBackfillRunner.run(checkpoint, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { day in
                attempted.append(day)
                withUnsafeCurrentTask { $0?.cancel() }
                // A late response after cancellation cannot erase the retry obligation.
                return .completed
            })
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(attempted, [backfillDays[0]])
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), checkpoint)
    }

    func testChangedServiceScopeBeforeRequestDoesNotUpload() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var requests = 0
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, isCurrent: { false }, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { _ in
                requests += 1
                return .completed
            })
            XCTFail("Expected scope cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), checkpoint)
    }

    func testChangedServiceScopeDuringRequestCannotAdvanceTheQueue() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var current = true
        var requests = 0
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, isCurrent: { current }, save: {
                try directory.store.write($0, endpoint: backfillEndpoint)
            }, process: { _ in
                requests += 1
                current = false
                return .completed
            })
            XCTFail("Expected scope cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(try directory.store.read(endpoint: backfillEndpoint), checkpoint)
    }

    func testInitialSaveFailurePreventsAllQueriesAndUploads() async throws {
        var requests = 0
        do {
            _ = try await RecentBackfillRunner.run(RecentBackfillCheckpoint(pendingDays: backfillDays), save: { _ in
                throw BackfillTestFailure.diskFull
            }, process: { _ in
                requests += 1
                return .completed
            })
            XCTFail("Expected persistence failure")
        } catch { XCTAssertEqual(error as? BackfillTestFailure, .diskFull) }
        XCTAssertEqual(requests, 0)
    }

    func testSaveFailureAfterAcknowledgementLeavesDurableRetryForRestart() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var writes = 0
        var requested: [String] = []
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, save: { next in
                writes += 1
                if writes == 2 { throw BackfillTestFailure.diskFull }
                try directory.store.write(next, endpoint: backfillEndpoint)
            }, process: { day in
                requested.append(day)
                return .completed
            })
            XCTFail("Expected acknowledgement persistence failure")
        } catch { XCTAssertEqual(error as? BackfillTestFailure, .diskFull) }
        XCTAssertEqual(requested, [backfillDays[0]])
        let restored = try XCTUnwrap(RecentBackfillStore(fileURL: directory.store.fileURL).read(endpoint: backfillEndpoint))
        XCTAssertEqual(restored.pendingDays, backfillDays)
        XCTAssertNil(restored.lastCompletedAt)
    }

    func testOnlyFullyAcknowledgedRunStartsSixHourThrottle() async throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let checkpoint = RecentBackfillCheckpoint(pendingDays: backfillDays)
        var completed = try await RecentBackfillRunner.run(checkpoint, now: { backfillReferenceDate }, save: {
            try directory.store.write($0, endpoint: backfillEndpoint)
        }, process: { _ in .completed })
        XCTAssertFalse(completed.prepare(recentDays: backfillDays, now: backfillReferenceDate.addingTimeInterval(21_599), manual: false))
        XCTAssertTrue(completed.pendingDays.isEmpty)
        XCTAssertTrue(completed.prepare(recentDays: backfillDays, now: backfillReferenceDate.addingTimeInterval(21_600), manual: false))
        XCTAssertEqual(completed.pendingDays, backfillDays)
    }
}

final class RecentBackfillCheckpointTests: XCTestCase {
    func testManualRunBypassesThrottleAndStartsFreshWindow() {
        var value = RecentBackfillCheckpoint(scheduledDays: ["2026-12-01"], lastCompletedAt: backfillReferenceDate)
        XCTAssertTrue(value.prepare(recentDays: backfillDays, now: backfillReferenceDate, manual: true))
        XCTAssertEqual(value.pendingDays, backfillDays)
        XCTAssertEqual(value.scheduledDays, backfillDays)
    }

    func testCrossDayResumeIncludesNewDaysAndKeepsOldPendingWithoutReaddingSuccesses() {
        var value = RecentBackfillCheckpoint(
            pendingDays: ["2026-11-20", "2026-12-05"],
            scheduledDays: ["2026-12-06", "2026-12-05", "2026-11-20"],
            lastCompletedAt: backfillReferenceDate
        )
        XCTAssertTrue(value.prepare(recentDays: backfillDays, now: backfillReferenceDate.addingTimeInterval(1), manual: false))
        XCTAssertEqual(value.pendingDays, ["2026-12-07", "2026-11-20", "2026-12-05"])
        XCTAssertFalse(value.pendingDays.contains("2026-12-06"))
        XCTAssertEqual(value.lastCompletedAt, backfillReferenceDate)
        // Another same-window resumption must not duplicate dates.
        XCTAssertTrue(value.prepare(recentDays: backfillDays, now: backfillReferenceDate.addingTimeInterval(2), manual: false))
        XCTAssertEqual(value.pendingDays, ["2026-12-07", "2026-11-20", "2026-12-05"])
    }

    func testDuplicateMigratedPendingDatesAreOnlyScheduledOnce() {
        var value = RecentBackfillCheckpoint(pendingDays: ["2026-12-06", "2026-12-06"])
        XCTAssertTrue(value.prepare(recentDays: ["2026-12-07", "2026-12-07", "2026-12-06"], now: backfillReferenceDate, manual: false))
        XCTAssertEqual(value.pendingDays, ["2026-12-07", "2026-12-06"])
        XCTAssertEqual(Set(value.scheduledDays), Set(["2026-12-07", "2026-12-06"]))
    }
}

final class RecentBackfillStoreTests: XCTestCase {
    func testDifferentEndpointsKeepIndependentQueuesAndCompletionTimes() throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let otherEndpoint = "http://192.168.1.3:8787"
        let first = RecentBackfillCheckpoint(pendingDays: backfillDays)
        let second = RecentBackfillCheckpoint(scheduledDays: backfillDays, lastCompletedAt: backfillReferenceDate)
        try directory.store.write(first, endpoint: backfillEndpoint)
        try directory.store.write(second, endpoint: otherEndpoint)
        let restarted = RecentBackfillStore(fileURL: directory.store.fileURL)
        XCTAssertEqual(try restarted.read(endpoint: backfillEndpoint), first)
        XCTAssertEqual(try restarted.read(endpoint: otherEndpoint), second)
        XCTAssertNil(try restarted.read(endpoint: "http://192.168.1.4:8787"))
    }

    func testMissingFileIsANewQueue() throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        XCTAssertNil(try directory.store.read(endpoint: backfillEndpoint))
    }

    func testCorruptFileIsNotAnEmptyCompletedQueueAndIsNotOverwritten() throws {
        let directory = try BackfillTestDirectory()
        defer { directory.remove() }
        let corrupt = Data("{\"endpoints\":{broken".utf8)
        try corrupt.write(to: directory.store.fileURL)
        XCTAssertThrowsError(try directory.store.read(endpoint: backfillEndpoint))
        XCTAssertThrowsError(try directory.store.write(RecentBackfillCheckpoint(), endpoint: backfillEndpoint))
        XCTAssertEqual(try Data(contentsOf: directory.store.fileURL), corrupt)
    }
}
