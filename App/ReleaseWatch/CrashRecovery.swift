import AppKit
import ServiceManagement

/// Reopens the app after a crash. macOS starts login items only once, so launchd runs this same
/// program every few minutes with an argument that makes it look for a crash and exit.
enum CrashRecovery {
    static let argument = "--reopen-if-crashed"
    private static let interval = 300
    /// Set while the app runs and cleared when it quits, so after a crash it is still set.
    private static let runningKey = "isRunning"

    static func markRunning(_ isRunning: Bool) { UserDefaults.standard.set(isRunning, forKey: runningKey) }

    /// What launchd runs.
    static func reopenIfCrashed() {
        guard let id = Bundle.main.bundleIdentifier, UserDefaults.standard.bool(forKey: runningKey),
              SMAppService.mainApp.status == .enabled,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).allSatisfy({ $0.processIdentifier == getpid() })
        else { return }
        _ = try? run("/usr/bin/open", "-g", Bundle.main.bundlePath, "--args", "-reopenedAfterCrash", "YES")
    }

    static var reopenedAfterCrash: Bool { UserDefaults.standard.bool(forKey: "reopenedAfterCrash") }

    /// Installs or removes the launchd job. Does nothing if it is already as it should be.
    static func setEnabled(_ isEnabled: Bool) throws {
        guard let id = Bundle.main.bundleIdentifier, let program = Bundle.main.executablePath else { return }
        let label = id + ".reopen", domain = "gui/\(getuid())"
        let file = URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
        let isLoaded = try run("/bin/launchctl", "print", "\(domain)/\(label)") == 0
        let old = NSDictionary(contentsOf: file)

        guard isEnabled else {
            if old != nil { try FileManager.default.removeItem(at: file) }
            if isLoaded { try run("/bin/launchctl", "bootout", "\(domain)/\(label)") }
            return
        }
        let job: NSDictionary = [
            "Label": label, "ProgramArguments": [program, argument], "StartInterval": interval,
            "ProcessType": "Background", "AssociatedBundleIdentifiers": id,
        ]
        if isLoaded, old == job { return }
        if isLoaded { try run("/bin/launchctl", "bootout", "\(domain)/\(label)") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try job.write(to: file)
        guard try run("/bin/launchctl", "bootstrap", domain, file.path) == 0 else { throw CrashRecoveryError() }
    }

    @discardableResult
    private static func run(_ program: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

private struct CrashRecoveryError: LocalizedError {
    var errorDescription: String? { "ReleaseWatch will start at login, but reopening it after a crash couldn’t be set up." }
}
