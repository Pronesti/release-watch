import Foundation

public struct CheckResult: Equatable, Sendable {
    public struct Match: Equatable, Sendable {
        public var movie: Movie
        public var release: Release
    }

    public var matches: [Match] = []
    /// What the check couldn't cover, in words for the user.
    public var note: String?
    /// The movie being watched, if the site has it.
    public var movie: Movie?
    /// New qualities of older movies may have been missed, and a sweep that finds them is still to come.
    var needsSweep = false
    var didSweep = false
}

/// Finds every release that matches a watch. What is new is decided by the store.
public struct Checker: Sendable {
    /// Releases can take a while to show up after their upload time.
    static let uploadDelay: TimeInterval = 6 * 3600
    /// A sweep reads the API's list far enough back to find new qualities of older movies without the feed.
    /// It can take 50 requests, so it only runs after a gap in the feed, and at most about once a day.
    static let sweepInterval: TimeInterval = 20 * 3600
    static let sweepReach: TimeInterval = 100 * 86400

    /// Lists are swept every day, because a movie can be put on its list weeks after its release.
    static let listSweepReach: TimeInterval = 45 * 86400

    let site: Site
    let lists: ListMatcher?

    public init(site: Site, lists: ListMatcher? = nil) {
        self.site = site
        self.lists = lists
    }

    /// `known` holds the hashes already saved for this watch.
    public func check(_ watch: Watch, known: Set<String>, now: Date = Date()) async throws -> CheckResult {
        switch watch.target {
        case .movie(let wanted):
            guard let movie = try await site.movie(imdb: wanted.imdb) else { return CheckResult() }
            let matches = movie.releases.filter(wanted.accepts).map { CheckResult.Match(movie: movie, release: $0) }
            return CheckResult(matches: matches, movie: movie)
        case .filter(let filter):
            guard let list = filter.list else { return try await check(filter, watch, known: known, now: now) }
            guard let lists, await lists.tmdb != nil else { throw TMDBFailure.noKey }
            var result = try await check(filter, watch, known: known, now: now)
            result.matches.removeAll { known.contains($0.release.hash) }
            let members = try await lists.members(of: list, among: result.matches.map(\.movie), now: now)
            result.matches.removeAll { !members.contains($0.movie.imdb ?? "") }
            return result
        }
    }

    private func check(_ filter: Filter, _ watch: Watch, known: Set<String>, now: Date) async throws -> CheckResult {
        var result = CheckResult(needsSweep: watch.needsSweep)
        var found: Set<String> = []
        func add(_ movie: Movie, trustingLanguage: Bool = false) {
            guard filter.accepts(movie, trustingLanguage: trustingLanguage) else { return }
            for release in movie.releases where filter.accepts(release) && found.insert(release.hash).inserted {
                result.matches.append(.init(movie: movie, release: release))
            }
        }

        // Back to movies that were already there at the last check.
        let cutoff = (watch.lastSuccess ?? watch.baseline ?? now).addingTimeInterval(-3 * 86400)
        for quality in filter.listQualities {
            let (movies, isComplete) = try await list(filter, quality, backTo: cutoff, maximumPages: 10)
            movies.forEach { add($0) }
            if !isComplete { result.needsSweep = true }
        }
        // The feed can't be searched reliably. A search has few results, so the list covers all of them.
        guard filter.keyword.isEmpty else {
            if result.needsSweep { result.note = "This search has too many results to check them all. Use a more specific one." }
            result.needsSweep = false
            return result
        }

        let recent = (watch.baseline ?? .distantPast).addingTimeInterval(-Self.uploadDelay)
        var feedIsBroken = false
        for quality in filter.feedQualities {
            let movies: [Movie]
            do {
                movies = try await site.latest(
                    quality: quality, genre: filter.genre, minimumRating: filter.minimumRating, language: filter.language
                )
            } catch let failure as FetchFailure {
                if case .busy = failure { throw failure }
                feedIsBroken = true
                continue
            }
            for movie in movies {
                let unknown = movie.releases.filter {
                    filter.accepts($0) && !found.contains($0.hash) && !known.contains($0.hash) && $0.uploaded >= recent
                }
                // The feed leaves out the language and IMDb ID, so new finds are looked up in the API.
                if watch.lastSuccess != nil, !unknown.isEmpty, filter.accepts(movie, trustingLanguage: true),
                   var full = await lookUp(movie, isForList: filter.list != nil) {
                    let listed = Set(full.releases.map(\.hash))
                    full.releases += movie.releases.filter { !listed.contains($0.hash) }
                    add(full, trustingLanguage: true)
                } else {
                    add(movie, trustingLanguage: true)
                }
            }
            if let last = watch.lastSuccess, Self.mayHaveGap(movies, quality, since: last, now: now) { result.needsSweep = true }
        }
        if feedIsBroken { result.needsSweep = true }

        // What is there on the first check is only listed, so nothing can be missed yet. A list still
        // looks back, because it would show next to nothing otherwise.
        guard watch.lastSuccess != nil || filter.list != nil else {
            result.needsSweep = false
            return result
        }
        if result.needsSweep || filter.list != nil, now.timeIntervalSince(watch.lastSweep ?? .distantPast) > Self.sweepInterval {
            let reach = result.needsSweep ? Self.sweepReach : Self.listSweepReach
            for quality in filter.sweepQualities {
                try await list(filter, quality, backTo: now.addingTimeInterval(-reach), maximumPages: 50).movies.forEach { add($0) }
            }
            result.needsSweep = false
            result.didSweep = true
        }
        if feedIsBroken {
            result.note = "The RSS feed couldn’t be read. New qualities of older movies are looked up in the API once a day instead."
        }
        return result
    }

    /// Finds a movie from the feed in the API, which knows more about it.
    private func lookUp(_ movie: Movie, isForList: Bool) async -> Movie? {
        if isForList, let saved = await lists?.lookedUp[movie.slug] { return saved }
        let found = try? await site.movies(keyword: movie.title).first { $0.slug == movie.slug }
        if isForList, let found { await MainActor.run { lists?.lookedUp[movie.slug] = found } }
        return found
    }

    /// Whether releases may have come and gone in the feed since the last check.
    private static func mayHaveGap(_ movies: [Movie], _ quality: Quality?, since last: Date, now: Date) -> Bool {
        guard movies.count >= 15 else { return false }
        // A feed of one quality doesn't say when a movie entered it. It reaches back a few days.
        guard quality == nil else { return now.timeIntervalSince(last) > 2 * 86400 }
        return movies.allSatisfy { ($0.releases.map(\.uploaded).max() ?? .distantPast) > last }
    }

    /// Pages back until every movie on a page was first added before `cutoff`.
    private func list(
        _ filter: Filter, _ quality: Quality?, backTo cutoff: Date, maximumPages: Int
    ) async throws -> (movies: [Movie], isComplete: Bool) {
        var movies: [Movie] = []
        for page in 1...maximumPages {
            let new = try await site.movies(
                quality: quality, genre: filter.genre, minimumRating: filter.minimumRating, keyword: filter.keyword, page: page
            )
            movies += new
            if new.count < Site.pageSize { return (movies, true) }
            let firstReleases = new.compactMap { $0.releases.map(\.uploaded).min() }
            if filter.keyword.isEmpty, firstReleases.allSatisfy({ $0 < cutoff }) { return (movies, true) }
        }
        return (movies, false)
    }
}

extension Filter {
    /// Qualities that arrive days after the movie get their own list, where they stay on the first page for weeks.
    var listQualities: [Quality?] {
        guard qualities.isEmpty else { return Quality.allCases.filter(qualities.contains) }
        return keyword.isEmpty ? [nil, .p1080x265, .p2160] : [nil]
    }

    /// The unfiltered feed shows every release of a movie, but for only a few hours. Rarer qualities
    /// get their own feed, which reaches further back. There is no such feed for 1080p x265.
    var feedQualities: [Quality?] {
        let wanted = qualities.isEmpty ? Set(Quality.allCases) : qualities
        let own = [Quality.p2160, .p480, .threeD].filter { qualities.isEmpty ? $0 == .p2160 : wanted.contains($0) }
        return (wanted.isDisjoint(with: [.p720, .p1080, .p1080x265]) ? [] : [nil]) + own
    }

    /// Without a quality, the list has every release, so one sweep covers several qualities.
    var sweepQualities: [Quality?] {
        qualities.isEmpty || qualities.isSuperset(of: [.p720, .p1080]) ? [nil] : Quality.allCases.filter(qualities.contains)
    }
}
