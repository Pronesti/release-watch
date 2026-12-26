import ReleaseWatchCore
import SwiftUI

/// Adds or edits a filter set that follows a TMDB list.
struct ListForm: View {
    let model: AppModel
    let watch: Watch?

    @State private var isHallmark = true
    @State private var link = ""
    @State private var name = ""
    @State private var filter = Filter(qualities: [.p1080])
    @State private var frequency = Frequency.hours(6)
    @State private var key = ""
    @State private var isChangingKey = false
    @State private var isSaving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, watch: Watch?) {
        self.model = model
        self.watch = watch
        guard let watch, case .filter(let filter) = watch.target, let list = filter.list else { return }
        _isHallmark = State(initialValue: list == .hallmark)
        _link = State(initialValue: list == .hallmark ? "" : String(list.id))
        _name = State(initialValue: watch.name)
        _filter = State(initialValue: filter)
        _frequency = State(initialValue: watch.frequency)
    }

    private var needsKey: Bool { !model.hasTMDBKey || isChangingKey }
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("List", selection: $isHallmark) {
                        Text("Hallmark").tag(true)
                        Text("Another TMDB list").tag(false)
                    }
                    if !isHallmark { TextField("Link", text: $link, prompt: Text("https://www.themoviedb.org/list/…")) }
                    TextField("Name", text: $name, prompt: Text(isHallmark ? "Hallmark" : "The list’s name"))
                } footer: {
                    if isHallmark { caption("Movies on TMDB’s Hallmark list, and any whose official website is Hallmark’s.") }
                }
                Section {
                    QualityPicker(qualities: $filter.qualities, source: $filter.source)
                    RatingPicker(rating: $filter.minimumRating)
                }
                Section { FrequencyPicker(frequency: $frequency) }
                Section {
                    if needsKey {
                        SecureField("TMDB key", text: $key, prompt: Text("API key or read access token"))
                        Link("Get a free key…", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                    } else {
                        LabeledContent("TMDB key") {
                            Text("Saved in your keychain")
                            Button("Change…") { isChangingKey = true }
                        }
                    }
                } footer: {
                    HStack {
                        Image(.TMDB).resizable().scaledToFit().frame(height: 10).accessibilityLabel("TMDB")
                        caption("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            FormFooter(
                action: watch == nil ? "Add" : "Save",
                isDisabled: isSaving || (needsKey && trimmedKey.isEmpty) || (!isHallmark && MovieList.id(in: link) == nil),
                error: error, isBusy: isSaving, save: { Task { await save() } }
            )
        }
        .frame(width: 480, height: 640)
        .task { await model.loadTMDBKey() }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            if needsKey { try await model.saveTMDBKey(trimmedKey) }
            var filter = filter
            if isHallmark {
                filter.list = .hallmark
            } else if let id = MovieList.id(in: link), filter.list?.id != id {
                filter.list = MovieList(id: id, name: try await model.name(ofList: id))
            }
            let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = typed.isEmpty ? filter.list?.name ?? "" : typed
            if let watch {
                try model.update(watch, name: name, target: .filter(filter), frequency: frequency)
            } else {
                try model.add(name: name, target: .filter(filter), frequency: frequency)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
