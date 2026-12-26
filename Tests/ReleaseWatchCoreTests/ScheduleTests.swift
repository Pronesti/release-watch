import Foundation
import Testing
@testable import ReleaseWatchCore

struct FrequencyTests {
    func due(_ frequency: Frequency, success: String?, failure: String? = nil, now: String) -> Bool {
        frequency.nextCheck(lastSuccess: success.map(date), lastFailure: failure.map(date), now: date(now), calendar: utc)
            .map { $0 <= date(now) } ?? false
    }

    @Test func hourly() {
        #expect(!due(.hours(3), success: "2026-01-05T09:00", now: "2026-01-05T11:59"))
        #expect(due(.hours(3), success: "2026-01-05T09:00", now: "2026-01-05T12:00"))
    }

    @Test func dailyRunsAtItsTimeAndCatchesUpAfterDaysAsleep() {
        #expect(!due(.daily(570), success: "2026-01-04T09:31", now: "2026-01-05T09:29"))
        #expect(due(.daily(570), success: "2026-01-04T09:31", now: "2026-01-05T09:30"))
        #expect(!due(.daily(570), success: "2026-01-05T09:30", now: "2026-01-05T23:00"))
        #expect(due(.daily(570), success: "2026-01-05T08:00", now: "2026-01-05T09:30"))
        #expect(due(.daily(570), success: "2026-01-01T09:31", now: "2026-01-05T03:00"))
    }

    @Test func manualRunsOnlyTheFirstCheck() {
        #expect(due(.manual, success: nil, now: "2026-01-05T09:00"))
        #expect(!due(.manual, success: "2025-01-05T09:00", now: "2026-01-05T09:00"))
    }

    @Test func failuresWaitBeforeARetry() {
        #expect(!due(.hours(6), success: "2026-01-05T00:00", failure: "2026-01-05T08:30", now: "2026-01-05T09:00"))
        #expect(due(.hours(6), success: "2026-01-05T00:00", failure: "2026-01-05T08:00", now: "2026-01-05T09:00"))
        #expect(!due(.manual, success: nil, failure: "2026-01-05T08:30", now: "2026-01-05T09:00"))
        #expect(due(.manual, success: nil, failure: "2026-01-05T08:00", now: "2026-01-05T09:00"))
        // An early failure doesn't bring the next check forward.
        #expect(!due(.hours(12), success: "2026-01-05T00:00", failure: "2026-01-05T01:00", now: "2026-01-05T09:00"))
    }

    @Test func survivesDaylightSaving() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        // 2:30 doesn't exist on this day.
        let next = Frequency.daily(150).nextCheck(
            lastSuccess: date("2026-03-07T12:00"), lastFailure: nil, now: date("2026-03-08T12:00"), calendar: calendar
        )
        #expect(next != nil && next! <= date("2026-03-08T08:00"))
    }
}

@MainActor
struct RunnerTests {
    @Test func queuesEachJobOnceAndUserRequestsFirst() {
        let runner = Runner<Int>()
        runner.enqueue([1, 2, 3])
        runner.enqueue([2, 4])
        #expect(runner.queue == [1, 2, 3, 4])
        runner.enqueue([3], first: true)
        #expect(runner.queue == [3, 1, 2, 4])
    }

    @Test func runsJobsAddedDuringARunAndIgnoresASecondRun() async throws {
        let runner = Runner<Int>()
        runner.enqueue([1, 2])
        var done: [Int] = []
        try await runner.run(pause: 0) { job in
            #expect(runner.current == job)
            if job == 1 {
                runner.enqueue([1, 3])  // 1 is running, so it isn't added again
                try? await runner.run(pause: 0) { _ in Issue.record("A second run started") }
            }
            done.append(job)
        }
        #expect(done == [1, 2, 3])
        #expect(runner.current == nil)
    }

    @Test func clearingStopsTheRun() async throws {
        let runner = Runner<Int>()
        runner.enqueue([1, 2, 3])
        var done: [Int] = []
        try await runner.run(pause: 0) { done.append($0); runner.clear() }
        #expect(done == [1])
    }
}
