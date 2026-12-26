import AppKit
import Network
import Observation
import ReleaseWatchCore
import ServiceManagement
import UserNotifications

@MainActor @Observable
final class AppModel {
    let runner = Runner<Int64>()
    @ObservationIgnored let site: Site
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let lists: ListMatcher
    @ObservationIgnored private let network = NWPathMonitor()
    /// Set when the service asks to slow down.
    @ObservationIgnored private var pausedUntil = Date.distantPast

    private(set) var watches: [Watch] = []
    private(set) var unviewed: [Int64: Int] = [:]
    /// The releases of the selected watch.
    private(set) var hits: [Hit] = []
    private(set) var windowRequests = 0
    private(set) var notificationsAreOff = false
    private(set) var hasTMDBKey = false
    /// True for long only while macOS asks the user whether the app may read the key.
    private(set) var isReadingKey = false
    var error: String?
    /// The form being shown.
    var form: WatchForm?
    var selection: Int64? { didSet { showSelection() } }

    init() throws {
        let defaults = UserDefaults.standard
        let folder = defaults.string(forKey: "dataFolder").map { URL(filePath: $0, directoryHint: .isDirectory) }
        store = try Store(folder: folder ?? Store.defaultFolder)
        lists = ListMatcher(store: store, tmdb: nil)
        site = Site(
            api: defaults.string(forKey: "apiAddress").flatMap(URL.init(string:)) ?? Site.defaultAPI,
            feed: defaults.string(forKey: "feedAddress").flatMap(URL.init(string:)) ?? Site.defaultFeed
        )
        watches = try store.watches()
        unviewed = try store.unviewedCounts()
    }

    func start() {
        // Follows a change made in System Settings while the app was closed.
        do { try CrashRecovery.setEnabled(SMAppService.mainApp.status == .enabled) } catch { self.error = error.localizedDescription }
        network.start(queue: .main)
        // On its own, because macOS may first ask the user for permission. Only lists wait for that.
        if watches.contains(where: \.isList) { Task { await loadTMDBKey() } }
        _ = Task {
            try await Task.sleep(for: .seconds(2))  // the network monitor's first answer
            while true {
                checkDue()
                await refreshNotificationStatus()
                try await Task.sleep(for: .seconds(60))
            }
        }
    }

    func showWindow(selecting id: Int64? = nil) {
        if let id, watches.contains(where: { $0.id == id }) { selection = id }
        windowRequests += 1
    }

    func showForm(_ form: WatchForm) {
        self.form = form
        showWindow()
    }

    // MARK: - Watches

    /// Runs a change to the store and shows the result. Returns false, with the reason in `error`, if it failed.
    @discardableResult
    private func change(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            watches = try store.watches()
            if let selection, !watches.contains(where: { $0.id == selection }) { self.selection = nil } else { showSelection() }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func showSelection() {
        do {
            if let selection {
                hits = try store.hits(of: selection)
                try store.markViewed(selection)
            } else {
                hits = []
            }
            unviewed = try store.unviewedCounts()
        } catch { self.error = error.localizedDescription }
    }

    /// Throws so that the form can show why, and stay open.
    func add(name: String, target: Target, frequency: Frequency, cover: URL? = nil) throws {
        let watch = try store.add(name: name, target: target, frequency: frequency, cover: cover)
        change {}
        selection = watch.id
        _ = Task { await requestNotifications() }
        checkNow([watch])
    }

    func update(_ watch: Watch, name: String, target: Target, frequency: Frequency) throws {
        try store.update(watch.id, name: name, target: target, frequency: frequency)
        change {}
        checkDue()
    }

    func setFrequency(_ frequency: Frequency, of watch: Watch) {
        change { try store.setFrequency(frequency, of: watch.id) }
        checkDue()
    }

    func watchAgain(_ watch: Watch) {
        if change({ try store.watchAgain(watch.id) }) { checkNow([watch]) }
    }

    func remove(_ watch: Watch) { change { try store.remove(watch.id) } }

    func history(of watch: Watch) -> [Store.Check] { (try? store.checks(of: watch.id)) ?? [] }

    // MARK: - Lists

    func loadTMDBKey() async {
        guard !hasTMDBKey, !isReadingKey else { return }
        isReadingKey = true
        defer { isReadingKey = false }
        // The user may have entered a new one in the meantime.
        if let key = await KeyStore.read(), !hasTMDBKey { useTMDBKey(key) }
    }

    /// Throws if TMDB doesn't accept the key, and then keeps the old one.
    func saveTMDBKey(_ key: String) async throws {
        try await TMDB(key: key).checkKey()
        try KeyStore.save(key)
        useTMDBKey(key)
    }

    private func useTMDBKey(_ key: String) {
        lists.tmdb = TMDB(key: key)
        hasTMDBKey = true
        checkNow(watches.filter { $0.isList && $0.isFailing })
    }

    func name(ofList id: Int) async throws -> String {
        guard let tmdb = lists.tmdb else { throw TMDBFailure.noKey }
        return try await tmdb.name(ofList: id)
    }

    // MARK: - Checking

    var nextCheck: Date? { watches.compactMap { $0.nextCheck() }.min().map { max($0, pausedUntil) } }

    func isChecking(_ watch: Watch) -> Bool { runner.current == watch.id }
    func isWaiting(_ watch: Watch) -> Bool { runner.queue.contains(watch.id) }

    /// For checks the user asks for, which run even if they aren't due.
    func checkNow(_ watches: [Watch]) {
        let ids = Set(watches.map(\.id))
        // Read again: a movie being watched again is still marked as found in the caller's copy.
        runner.enqueue(self.watches.filter { ids.contains($0.id) && $0.foundAt == nil }.map(\.id), first: true)
        run()
    }

    private func checkDue() {
        // Offline, everything would fail and then wait for its retry.
        guard network.currentPath.status == .satisfied, Date() >= pausedUntil else { return }
        runner.enqueue(watches.filter { $0.isDue() && !($0.isList && isReadingKey) }.map(\.id))
        run()
    }

    private func run() {
        _ = Task { try await runner.run(pause: 2) { await self.check($0) } }
    }

    private func check(_ id: Int64) async {
        do {
            guard let watch = try store.watch(id), watch.foundAt == nil else { return }
            do {
                let result = try await Checker(site: site, lists: lists).check(watch, known: store.knownHashes(of: id))
                var new: [Hit] = []
                change { new = try store.save(result, of: watch) }
                UserDefaults.standard.removeObject(forKey: "reportedOutage")
                notify(new, of: watch)
            } catch let failure as FetchFailure {
                if case .busy(let retryAfter) = failure {
                    pausedUntil = Date().addingTimeInterval(min(max(retryAfter ?? 1800, 60), 86400))
                    runner.clear()
                }
                change { try store.saveFailure(failure.localizedDescription, of: watch) }
                reportOutage()
            } catch let failure as TMDBFailure {
                change { try store.saveFailure(failure.localizedDescription, of: watch) }
            } catch let failure as URLError {
                change { try store.saveFailure(failure.localizedDescription, of: watch) }
                reportOutage()
            }
        } catch { self.error = error.localizedDescription }
    }

    /// Says once that nothing has worked for a day, so that silence isn't taken for "nothing new".
    private func reportOutage() {
        let waiting = watches.filter { $0.foundAt == nil }
        guard let last = waiting.map({ $0.lastSuccess ?? $0.createdAt }).max(), Date().timeIntervalSince(last) > 86400,
              waiting.contains(where: { $0.frequency != .manual }), !UserDefaults.standard.bool(forKey: "reportedOutage")
        else { return }
        UserDefaults.standard.set(true, forKey: "reportedOutage")
        notify("Checks aren’t working", body: "Nothing could be checked since \(last.formatted(date: .abbreviated, time: .shortened)).")
    }

    // MARK: - Notifications

    private func notify(_ hits: [Hit], of watch: Watch) {
        let movies = Dictionary(grouping: hits, by: \.movie.slug).values.sorted { $0[0].release.uploaded > $1[0].release.uploaded }
        guard movies.count <= 3 else {
            let titles = movies.prefix(3).map(\.[0].movie.title).joined(separator: ", ")
            return notify("\(movies.count) new movies", subtitle: watch.name, body: "\(titles) and \(movies.count - 3) more", watch: watch, poster: movies[0][0].movie.cover)
        }
        for releases in movies {
            let labels = releases.map { [$0.release.label, $0.release.size].filter { !$0.isEmpty }.joined(separator: ", ") }
            notify(
                releases[0].movie.titleAndYear, subtitle: watch.isMovie ? "The movie you’re waiting for is here" : watch.name,
                body: labels.joined(separator: "\n"), watch: watch, poster: releases[0].movie.cover
            )
        }
    }

    private func notify(_ title: String, subtitle: String = "", body: String, watch: Watch? = nil, poster: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        if let watch {
            content.userInfo = ["watch": watch.id]
            content.threadIdentifier = String(watch.id)
        }
        _ = Task {
            if let poster, let attachment = await Self.attachment(poster) { content.attachments = [attachment] }
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            )
        }
    }

    /// Nil if the poster can't be loaded quickly, because the notification matters more.
    private static func attachment(_ poster: URL) async -> UNNotificationAttachment? {
        let request = URLRequest(url: poster, timeoutInterval: 10)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "image/jpeg"
        else { return nil }
        // macOS moves the file into its own storage.
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "poster", url: file)
    }

    /// Asked when the first watch is added, when it's clear what notifications are for.
    private func requestNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refreshNotificationStatus()
    }

    private func refreshNotificationStatus() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        // A prompt that was never answered is as silent as a refusal. Before the first watch it wasn't shown yet.
        notificationsAreOff = status == .denied || (status == .notDetermined && !watches.isEmpty)
    }

    /// Asks again if the prompt was never answered. After a refusal, only System Settings can change it.
    func turnOnNotifications() {
        _ = Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            if status == .notDetermined { return await requestNotifications() }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        }
    }

    // MARK: - Start at login

    /// macOS owns this setting, so it is read from there and never stored.
    var startsAtLogin: Bool {
        get {
            access(keyPath: \.startsAtLogin)
            return SMAppService.mainApp.status == .enabled
        }
        set {
            withMutation(keyPath: \.startsAtLogin) {
                do {
                    if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    try CrashRecovery.setEnabled(newValue)
                } catch {
                    self.error = error.localizedDescription
                    showWindow()
                }
            }
            if newValue, SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }
}
