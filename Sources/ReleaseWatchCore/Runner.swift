import Foundation
import Observation

/// Runs queued jobs one at a time, spaced apart.
@MainActor @Observable
public final class Runner<Job: Hashable> {
    public private(set) var queue: [Job] = []
    public private(set) var current: Job?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var lastStart = Date.distantPast

    public init() {}

    /// `first` is for jobs the user asked for: they go ahead of scheduled ones.
    public func enqueue(_ jobs: [Job], first: Bool = false) {
        let new = jobs.filter { $0 != current }
        let taken = Set(first ? new : queue)
        queue = first ? new + queue.filter { !taken.contains($0) } : queue + new.filter { !taken.contains($0) }
    }

    /// Drops what is waiting, for when the service asks to slow down.
    public func clear() { queue = [] }

    /// Returns at once if a run is already draining the queue.
    public func run(pause: Double, work: (Job) async -> Void) async throws {
        guard !isRunning else { return }
        isRunning = true
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Checking for new releases"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            current = nil
            isRunning = false
        }
        while !queue.isEmpty {
            let wait = pause - Date().timeIntervalSince(lastStart)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            guard !queue.isEmpty else { break }
            let job = queue.removeFirst()
            current = job
            lastStart = Date()
            await work(job)
            current = nil
        }
    }
}
