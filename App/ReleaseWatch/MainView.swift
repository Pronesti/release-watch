import ReleaseWatchCore
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    @State private var removing: Watch?

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                section("Filter Sets", model.watches.filter { !$0.isMovie && !$0.isList })
                section("Lists", model.watches.filter(\.isList))
                section("Movies", model.watches.filter { $0.isMovie && $0.foundAt == nil })
                section("Found", model.watches.filter { $0.isMovie && $0.foundAt != nil })
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .onDeleteCommand { removing = selected }
            .safeAreaInset(edge: .bottom) {
                if model.notificationsAreOff {
                    Button("Notifications Are Off…", systemImage: "bell.slash") { model.turnOnNotifications() }
                        .help("Turn on notifications to hear about new releases").padding()
                }
            }
        } detail: {
            if let selected {
                WatchDetail(model: model, watch: selected, edit: { model.form = .edit(selected) }, remove: { removing = selected })
                    .id(selected.id)
            } else if model.watches.isEmpty {
                ContentUnavailableView {
                    Label("Nothing to Watch Yet", systemImage: "film")
                } description: {
                    Text("Add a filter set to hear about every new release that matches, a list to follow movies such as Hallmark’s, or a movie to hear when it arrives in the quality you want.")
                } actions: {
                    Button("New Filter Set…") { model.form = .newFilter }
                    Button("New List…") { model.form = .newList }
                    Button("Add Movie…") { model.form = .newMovie }
                }
            } else {
                ContentUnavailableView("Nothing Selected", systemImage: "film", description: Text("Choose a filter set, list or movie to see its releases."))
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .toolbar {
            Menu("Add", systemImage: "plus") {
                Button("New Filter Set…") { model.form = .newFilter }
                Button("New List…") { model.form = .newList }
                Button("Add Movie…") { model.form = .newMovie }
            }
            .help("Add a filter set, list or movie")
            Button("Check All Now", systemImage: "arrow.clockwise") { model.checkNow(model.watches) }
                .disabled(!model.watches.contains { $0.foundAt == nil })
                .help("Check everything now")
        }
        .sheet(item: $model.form) { form in
            switch form {
            case .newFilter: FilterForm(model: model, watch: nil)
            case .newList: ListForm(model: model, watch: nil)
            case .newMovie: MovieForm(model: model, watch: nil)
            case .edit(let watch):
                if watch.isMovie {
                    MovieForm(model: model, watch: watch)
                } else if watch.isList {
                    ListForm(model: model, watch: watch)
                } else {
                    FilterForm(model: model, watch: watch)
                }
            }
        }
        .confirmationDialog(
            "Remove “\(removing?.name ?? "")”?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
            presenting: removing
        ) { watch in
            Button("Remove", role: .destructive) { model.remove(watch) }
        } message: { _ in
            Text("Its list of releases and check history are deleted too.")
        }
        .alert("Something Went Wrong", isPresented: Binding { model.error != nil } set: { if !$0 { model.error = nil } }) {
        } message: { Text(model.error ?? "") }
    }

    private var selected: Watch? { model.watches.first { $0.id == model.selection } }

    @ViewBuilder
    private func section(_ title: String, _ watches: [Watch]) -> some View {
        if !watches.isEmpty {
            Section(title) {
                ForEach(watches) { watch in
                    WatchRow(model: model, watch: watch)
                        .badge(model.unviewed[watch.id] ?? 0)
                        .contextMenu {
                            if watch.foundAt == nil { Button("Check Now") { model.checkNow([watch]) } }
                            Button("Edit…") { model.form = .edit(watch) }
                            Button("Remove…", role: .destructive) { removing = watch }
                        }
                }
            }
        }
    }
}

enum WatchForm: Identifiable {
    case newFilter, newList, newMovie, edit(Watch)
    var id: Int64 {
        switch self {
        case .newFilter: -1
        case .newMovie: -2
        case .newList: -3
        case .edit(let watch): watch.id
        }
    }
}

private struct WatchRow: View {
    let model: AppModel
    let watch: Watch

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(watch.name).lineLimit(1)
                Text(watch.target.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.isChecking(watch) {
                ProgressView().controlSize(.small).accessibilityLabel("Checking")
            } else if watch.isFailing {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .help(watch.note ?? "").accessibilityLabel("The last check failed")
            }
        }
        .help(watch.name)
    }
}
