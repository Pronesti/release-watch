import ReleaseWatchCore
import SwiftUI

struct FrequencyPicker: View {
    @Binding var frequency: Frequency

    private enum Kind: Hashable { case hours(Int), daily, manual }

    var body: some View {
        HStack {
            Picker("Check", selection: kind) {
                ForEach(Frequency.hourChoices, id: \.self) { Text(Frequency.hours($0).name).tag(Kind.hours($0)) }
                Text("Every day at a set time").tag(Kind.daily)
                Text(Frequency.manual.name).tag(Kind.manual)
            }
            if case .daily = frequency {
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).labelsHidden()
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            switch frequency {
            case .hours(let hours): .hours(hours)
            case .daily: .daily
            case .manual: .manual
            }
        } set: {
            switch $0 {
            case .hours(let hours): frequency = .hours(hours)
            case .daily: frequency = .standard
            case .manual: frequency = .manual
            }
        }
    }

    private var time: Binding<Date> {
        Binding {
            if case .daily(let minutes) = frequency { Frequency.time(minutes) } else { Date() }
        } set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            frequency = .daily((parts.hour ?? 9) * 60 + (parts.minute ?? 0))
        }
    }
}

struct QualityPicker: View {
    @Binding var qualities: Set<Quality>
    @Binding var source: Source?

    var body: some View {
        LabeledContent("Quality") {
            VStack(alignment: .leading) {
                ForEach(Quality.allCases) { quality in
                    Toggle(quality.name, isOn: Binding { qualities.contains(quality) } set: {
                        if $0 { qualities.insert(quality) } else { qualities.remove(quality) }
                    })
                    .toggleStyle(.checkbox)
                }
                Text(qualities.isEmpty ? "None checked: any quality matches." : "Any of the checked qualities matches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Picker("Source", selection: $source) {
            Text("WEB or BluRay").tag(Source?.none)
            ForEach(Source.allCases) { Text("Only \($0.name)").tag(Source?.some($0)) }
        }
    }
}

struct RatingPicker: View {
    @Binding var rating: Int

    var body: some View {
        Picker("Minimum IMDb rating", selection: $rating) {
            Text("Any").tag(0)
            ForEach((1...9).reversed(), id: \.self) { Text("\($0) or higher").tag($0) }
        }
    }
}

/// The buttons and error line shared by the forms.
struct FormFooter: View {
    let action: String
    let isDisabled: Bool
    let error: String?
    var isBusy = false
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout) }
            Spacer()
            if isBusy { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(action, action: save).keyboardShortcut(.defaultAction).disabled(isDisabled)
        }
        .padding()
    }
}

struct FilterForm: View {
    let model: AppModel
    let watch: Watch?
    @State private var name = ""
    @State private var filter = Filter(qualities: [.p2160])
    @State private var year = ""
    @State private var frequency = Frequency.standard
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, watch: Watch?) {
        self.model = model
        self.watch = watch
        guard let watch, case .filter(let filter) = watch.target else { return }
        _name = State(initialValue: watch.name)
        _filter = State(initialValue: filter)
        _year = State(initialValue: filter.fromYear.map { String($0) } ?? "")
        _frequency = State(initialValue: watch.frequency)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { TextField("Name", text: $name, prompt: Text(edited.summary)) }
                Section {
                    QualityPicker(qualities: $filter.qualities, source: $filter.source)
                    Picker("Genre", selection: $filter.genre) {
                        Text("Any").tag(String?.none)
                        Divider()
                        ForEach(Filter.genres, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    RatingPicker(rating: $filter.minimumRating)
                    Picker("Language", selection: $filter.language) {
                        Text("Any").tag(String?.none)
                        Text("English").tag(String?.some("en"))
                        Text(Filter.languageName(Filter.foreign)).tag(String?.some(Filter.foreign))
                        Divider()
                        ForEach(languages, id: \.self) { Text(Filter.languageName($0)).tag(String?.some($0)) }
                    }
                    TextField("Released in or after", text: $year, prompt: Text("Any year"))
                    TextField("Title, actor or director", text: $filter.keyword, prompt: Text("Any"))
                } footer: {
                    if filter.minimumRating > 0 || filter.language != nil {
                        Text("New movies often have no rating or language at first. You’ll hear about them once they do and match.")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Section { FrequencyPicker(frequency: $frequency) }
            }
            .formStyle(.grouped)
            FormFooter(action: watch == nil ? "Add" : "Save", isDisabled: !yearIsValid, error: yearIsValid ? error : "Enter the year as four digits.", save: save)
        }
        .frame(width: 480, height: 640)
    }

    private var languages: [String] {
        Filter.languages.filter { $0 != "en" }.sorted { Filter.languageName($0) < Filter.languageName($1) }
    }

    private var yearIsValid: Bool { year.isEmpty || (Int(year).map { (1880...2100).contains($0) } ?? false) }

    private var edited: Filter {
        var filter = filter
        filter.fromYear = Int(year)
        filter.keyword = filter.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter
    }

    private func save() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.isEmpty ? edited.summary : typed
        do {
            if let watch {
                try model.update(watch, name: name, target: .filter(edited), frequency: frequency)
            } else {
                try model.add(name: name, target: .filter(edited), frequency: frequency)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct MovieForm: View {
    let model: AppModel
    let watch: Watch?

    /// The movie to watch, which the site may not have yet.
    private struct Choice: Equatable {
        var imdb: String
        var movie: Movie?
    }

    private enum Search { case idle, searching, results(Results), unknownLink, failed(String) }

    private struct Results {
        let text: String
        /// The same for every page, or movies would be skipped.
        let pageSize = Site.freshPageSize()
        var movies: [Movie] = []
        var page = 0
        var isLast = false
        /// Why the next page couldn't be loaded.
        var error: String?

        mutating func add(_ found: (movies: [Movie], isLast: Bool)) {
            // Pages can overlap when a movie's popularity changes in between.
            let known = Set(movies.map(\.slug))
            movies += found.movies.filter { $0.imdb != nil && !known.contains($0.slug) }
            page += 1
            isLast = found.isLast
            error = nil
        }
    }

    @State private var text = ""
    @State private var search = Search.idle
    @State private var choice: Choice?
    @State private var name = ""
    @State private var qualities: Set<Quality> = [.p2160]
    @State private var source: Source?
    @State private var frequency = Frequency.standard
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, watch: Watch?) {
        self.model = model
        self.watch = watch
        guard let watch, case .movie(let wanted) = watch.target else { return }
        _choice = State(initialValue: Choice(imdb: wanted.imdb))
        _name = State(initialValue: watch.name)
        _qualities = State(initialValue: wanted.qualities)
        _source = State(initialValue: wanted.source)
        _frequency = State(initialValue: watch.frequency)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let choice { options(choice) } else { finder }
            FormFooter(action: watch == nil ? "Add" : "Save", isDisabled: choice == nil || trimmedName.isEmpty, error: error, save: save)
        }
        .frame(width: 480, height: 560)
        // Waits for a pause in typing. A new text cancels the search in progress.
        .task(id: text) {
            guard watch == nil, choice == nil else { return }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count > 1 else { return search = .idle }
            search = .searching
            do {
                try await Task.sleep(for: .milliseconds(500))
                if let imdb = imdbID(in: text) {
                    let movie = try await model.site.movie(imdb: imdb)
                    try Task.checkCancellation()
                    choose(Choice(imdb: imdb, movie: movie))
                } else if let slug = movieSlug(in: text) {
                    let movie = try await model.site.movie(slug: slug)
                    try Task.checkCancellation()
                    if let movie, let imdb = movie.imdb { choose(Choice(imdb: imdb, movie: movie)) } else { search = .unknownLink }
                } else {
                    var results = Results(text: text)
                    results.add(try await model.site.search(text, pageSize: results.pageSize))
                    try Task.checkCancellation()
                    search = .results(results)
                }
            } catch {
                if !Task.isCancelled { search = .failed(error.localizedDescription) }
            }
        }
    }

    private var finder: some View {
        VStack(spacing: 0) {
            TextField("Movie", text: $text, prompt: Text("Title, YTS link or IMDb link"))
                .textFieldStyle(.roundedBorder).labelsHidden().padding()
            Divider()
            switch search {
            case .idle:
                ContentUnavailableView("Find a Movie", systemImage: "magnifyingglass", description: Text("Add the year to narrow down a search, such as “love 2026”. If the movie isn’t on YTS yet, paste the link to its IMDb page."))
            case .searching:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let reason):
                ContentUnavailableView("Couldn’t Search", systemImage: "exclamationmark.triangle", description: Text(reason))
            case .unknownLink:
                ContentUnavailableView("Couldn’t Find This Movie", systemImage: "link", description: Text("Check the YTS link, or paste the link to the movie’s IMDb page instead."))
            case .results(let results) where results.movies.isEmpty:
                ContentUnavailableView("Not on YTS Yet", systemImage: "film", description: Text("To hear when it’s added, paste the link to its IMDb page above."))
            case .results(let results):
                List {
                    ForEach(results.movies, id: \.slug) { movie in
                        Button { choose(Choice(imdb: movie.imdb ?? "", movie: movie)) } label: {
                            HStack(spacing: 12) {
                                Poster(url: movie.cover, width: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(movie.titleAndYear).fontWeight(.medium)
                                    Text(available(movie)).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if let error = results.error {
                        HStack {
                            Label(error, systemImage: "exclamationmark.triangle")
                            Button("Try Again") {
                                var results = results
                                results.error = nil
                                search = .results(results)
                            }
                        }
                    } else if !results.isLast {
                        // The list only creates this row when it's scrolled to.
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                            .id(results.page)
                            .task { await loadMore(results) }
                    }
                }
            }
        }
    }

    private func loadMore(_ results: Results) async {
        var results = results
        do {
            let found = try await model.site.search(results.text, page: results.page + 1, pageSize: results.pageSize)
            results.add(found)
        } catch { results.error = error.localizedDescription }
        // Cancelled when the row goes away, such as by typing something else.
        if !Task.isCancelled { search = .results(results) }
    }

    private func options(_ choice: Choice) -> some View {
        Form {
            Section {
                if let movie = choice.movie {
                    HStack(spacing: 12) {
                        Poster(url: movie.cover, width: 50)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(movie.titleAndYear).font(.headline)
                            Text(available(movie)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    TextField("Name", text: $name, prompt: Text("Such as the movie’s title"))
                    LabeledContent("IMDb ID", value: choice.imdb)
                }
                if watch == nil { Button("Choose Another Movie") { self.choice = nil; text = ""; error = nil } }
            } footer: {
                if watch == nil, choice.movie == nil {
                    Text("YTS doesn’t have this movie yet, so give it a name you’ll recognize.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Section {
                QualityPicker(qualities: $qualities, source: $source)
            } footer: {
                if let movie = choice.movie, let release = movie.releases.first(where: wanted(choice).accepts) {
                    Text("Already available in \(release.label), so it will be marked as found right away.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Section { FrequencyPicker(frequency: $frequency) }
        }
        .formStyle(.grouped)
    }

    private func choose(_ choice: Choice) {
        self.choice = choice
        name = choice.movie?.titleAndYear ?? ""
    }

    private func available(_ movie: Movie) -> String {
        let labels = Quality.allCases.filter { quality in movie.releases.contains { $0.quality == quality } }.map(\.shortName)
        return labels.isEmpty ? "No releases yet" : "Available in " + labels.formatted(.list(type: .and))
    }

    private func wanted(_ choice: Choice) -> WantedMovie { WantedMovie(imdb: choice.imdb, qualities: qualities, source: source) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard let choice else { return }
        do {
            if let watch {
                try model.update(watch, name: trimmedName, target: .movie(wanted(choice)), frequency: frequency)
            } else {
                try model.add(name: trimmedName, target: .movie(wanted(choice)), frequency: frequency, cover: choice.movie?.cover)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
