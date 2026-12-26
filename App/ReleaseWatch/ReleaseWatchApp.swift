import ReleaseWatchCore
import SwiftUI
import UserNotifications

@main
enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains(CrashRecovery.argument) {
            CrashRecovery.reopenIfCrashed()
        } else {
            ReleaseWatchApp.main()
        }
    }
}

struct ReleaseWatchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra { MenuContent(model: delegate.model) } label: { MenuBarIcon(model: delegate.model) }
        Window("ReleaseWatch", id: "main") { MainView(model: delegate.model) }
            .defaultSize(width: 900, height: 620)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("New Filter Set…") { delegate.model.showForm(.newFilter) }.keyboardShortcut("n")
                    Button("New List…") { delegate.model.showForm(.newList) }.keyboardShortcut("n", modifiers: [.command, .option])
                    Button("Add Movie…") { delegate.model.showForm(.newMovie) }.keyboardShortcut("n", modifiers: [.command, .shift])
                }
            }
    }
}

/// The only view that always exists, so it is what opens the window for the rest of the app.
private struct MenuBarIcon: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.runner.current == nil ? "film" : "film.fill")
            .accessibilityLabel("ReleaseWatch")
            .onChange(of: model.windowRequests, initial: true) { _, requests in
                guard requests > 0 else { return }
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model: AppModel

    override init() {
        do {
            model = try AppModel()
        } catch {
            CrashRecovery.markRunning(false)  // or this alert would come back every few minutes
            // Continuing with an empty store would look like everything was lost.
            let alert = NSAlert()
            alert.messageText = "ReleaseWatch can’t open its data"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            exit(1)
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        CrashRecovery.markRunning(true)
        if !Self.launchedAtLogin, !CrashRecovery.reopenedAfterCrash { model.showWindow() }
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) { CrashRecovery.markRunning(false) }

    /// Opened again from Finder or Spotlight while running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        model.showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private static var launchedAtLogin: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // Without this, macOS shows no banner while the app is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.content.userInfo["watch"] as? Int64
        await MainActor.run { model.showWindow(selecting: id) }
    }
}

private struct MenuContent: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.runner.current != nil {
            Text("Checking, \(model.runner.queue.count + 1) left")
        } else if let last = model.watches.compactMap(\.lastSuccess).max() {
            Text("Last check: \(last.formatted(.relative(presentation: .named)))")
        } else {
            Text("Nothing checked yet")
        }
        if let next = model.nextCheck {
            Text(next <= Date() ? "Next check: soon" : "Next check: \(next.formatted(.relative(presentation: .named)))")
        }
        let failing = model.watches.filter(\.isFailing).count
        if failing > 0 { Text("\(failing) couldn’t be checked") }
        Divider()
        Button("Open ReleaseWatch") { model.showWindow() }
        Button("Check All Now") { model.checkNow(model.watches) }
            .disabled(!model.watches.contains { $0.foundAt == nil })
        Divider()
        if model.notificationsAreOff { Button("Notifications Are Off…") { model.turnOnNotifications() } }
        Toggle("Start at Login and After a Crash", isOn: $model.startsAtLogin)
        Button("Quit ReleaseWatch") { NSApp.terminate(nil) }
    }
}
