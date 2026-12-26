import ReleaseWatchCore
import SwiftUI

struct WatchDetail: View {
    let model: AppModel
    let watch: Watch
    let edit: () -> Void
    let remove: () -> Void
    @State private var showsHistory = false

    var body: some View {
        VStack(spacing: 0) {
            header.padding()
            Divider()
            if model.hits.isEmpty { empty.frame(maxWidth: .infinity, maxHeight: .infinity) } else { releases }
        }
        .navigationTitle(watch.name)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            if watch.isMovie { Poster(url: watch.cover, width: 74) }
            VStack(alignment: .leading, spacing: 8) {
                Text(watch.target.summary).font(.headline)
                if let foundAt = watch.foundAt {
                    Label("Found \(foundAt.formatted(date: .abbreviated, time: .shortened)). Checks have stopped.", systemImage: "checkmark.circle")
                    Button("Watch Again") { model.watchAgain(watch) }
                        .help("Look for the next release that matches")
                } else {
                    FrequencyPicker(frequency: Binding { watch.frequency } set: { model.setFrequency($0, of: watch) })
                        .fixedSize()
                    HStack {
                        TimelineView(.everyMinute) { _ in Text(status).foregroundStyle(.secondary) }
                        Button("Check Now") { model.checkNow([watch]) }
                            .disabled(model.isChecking(watch) || model.isWaiting(watch))
                        Button("History") { showsHistory = true }
                            .popover(isPresented: $showsHistory, arrowEdge: .bottom) { CheckHistory(checks: model.history(of: watch)) }
                    }
                    if let note = watch.note {
                        Label(note, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            Button("Edit…", action: edit)
            Button("Remove…", action: remove)
        }
    }

    private var status: String {
        if model.isChecking(watch) { return "Checking…" }
        if model.isWaiting(watch) { return "Waiting to be checked…" }
        if watch.isList, model.isReadingKey { return "Waiting for macOS to allow reading the TMDB key…" }
        var parts = [watch.lastSuccess.map { "Checked \(relative($0))" } ?? "Not checked yet"]
        if let next = watch.nextCheck() { parts.append(next <= Date() ? "next check soon" : "next \(relative(next))") }
        return parts.joined(separator: ", ")
    }

    private func relative(_ date: Date) -> String {
        abs(date.timeIntervalSinceNow) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
    }

    @ViewBuilder
    private var empty: some View {
        if watch.lastSuccess == nil {
            if watch.isFailing {
                ContentUnavailableView("Couldn’t Check", systemImage: "wifi.exclamationmark", description: Text("It will be tried again within the hour."))
            } else {
                ContentUnavailableView("Checking for the First Time", systemImage: "magnifyingglass", description: Text(watch.isList ? "Looking through the last few weeks. This can take a few minutes." : ""))
            }
        } else if watch.isMovie {
            ContentUnavailableView("Not There Yet", systemImage: "hourglass", description: Text("You’ll get a notification when it arrives."))
        } else {
            ContentUnavailableView("No Recent Matches", systemImage: "film", description: Text("You’ll get a notification when something matches. If this stays empty, try wider filters."))
        }
    }

    private var releases: some View {
        List {
            let new = model.hits.filter(\.isNew), old = model.hits.filter { !$0.isNew }
            if !new.isEmpty {
                Section(watch.isMovie ? "Found" : "New (\(new.count))") { ForEach(new) { HitRow(hit: $0) } }
            } else if !watch.isMovie {
                Section("New") { Text("Nothing new yet. You’ll get a notification.").foregroundStyle(.secondary) }
            }
            if !old.isEmpty {
                Section("Already there when you set this up (\(old.count))") { ForEach(old) { HitRow(hit: $0) } }
            }
        }
    }
}

private struct HitRow: View {
    let hit: Hit

    var body: some View {
        HStack(spacing: 12) {
            Poster(url: hit.movie.cover, width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.movie.titleAndYear).fontWeight(.medium)
                Text(facts).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(hit.release.label)
                Text([hit.release.size, hit.release.uploaded.formatted(date: .abbreviated, time: .shortened)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Link(destination: hit.movie.page) { Image(systemName: "arrow.up.right.square") }
                .help("Open the movie’s page")
                .accessibilityLabel("Open the page of \(hit.movie.title)")
        }
        .padding(.vertical, 2)
    }

    private var facts: String {
        let rating = hit.movie.rating > 0 ? "★ \(hit.movie.rating.formatted(.number.precision(.fractionLength(1))))" : "Not rated"
        return ([rating] + [hit.movie.language.map(Filter.languageName)].compactMap { $0 } + hit.movie.genres.prefix(3)).joined(separator: " · ")
    }
}

private struct CheckHistory: View {
    let checks: [Store.Check]

    var body: some View {
        if checks.isEmpty {
            Text("No checks yet").foregroundStyle(.secondary).padding()
        } else {
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(checks) { check in
                        GridRow {
                            Text(check.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(check.newCount.map { $0 == 0 ? "Nothing new" : "\($0) new" } ?? "Failed")
                                if let note = check.note {
                                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .frame(width: 380).frame(maxHeight: 320)
        }
    }
}
