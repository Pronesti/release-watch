import Foundation

/// A public TMDB list that a filter set can be limited to.
public struct MovieList: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
    /// Also counts movies whose official homepage has this word in its domain, whether or not they are on the list.
    public var homepage: String?

    public init(id: Int, name: String, homepage: String? = nil) {
        self.id = id
        self.name = name
        self.homepage = homepage
    }

    /// One person keeps this list, so the homepage covers for them. Few movies have the "hallmark" keyword.
    public static let hallmark = MovieList(id: 124970, name: "Hallmark", homepage: "hallmark")

    /// Reads the ID from a list's link, such as https://www.themoviedb.org/list/124970-hallmark-movies.
    public static func id(in text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int(text) { return id > 0 ? id : nil }
        guard let range = text.range(of: "themoviedb.org/list/[0-9]+", options: .regularExpression) else { return nil }
        return Int(text[range].split(separator: "/").last ?? "")
    }

    func matches(homepage url: String?) -> Bool {
        guard let homepage, let host = url.flatMap(URL.init(string:))?.host()?.lowercased() else { return false }
        return host.contains(homepage)
    }
}

public enum TMDBFailure: LocalizedError, Equatable {
    case noKey, badKey, noList, other(Int), unexpectedAnswer

    public var errorDescription: String? {
        switch self {
        case .noKey: "Lists need your TMDB key. Choose Edit… to enter it."
        case .badKey: "TMDB didn’t accept the key. Choose Edit… to enter it again."
        case .noList: "TMDB doesn’t have this list, or it isn’t public."
        case .other(429): "TMDB asked the app to slow down."
        case .other(let status): "TMDB answered with an error (\(status))."
        case .unexpectedAnswer: "TMDB’s answer couldn’t be read. It may have changed."
        }
    }
}

/// The TMDB API (https://developer.themoviedb.org). It needs a free key.
public struct TMDB: Sendable {
    public static let defaultAPI = URL(string: "https://api.themoviedb.org/3/")!

    struct Details: Equatable, Sendable {
        /// Nil if TMDB doesn't have the movie.
        var id: Int?
        var homepage: String?
    }

    let key: String
    let api: URL
    let session: URLSession

    /// `key` is either of the two that TMDB gives: the API key or the longer read access token.
    public init(key: String, api: URL = Self.defaultAPI, session: URLSession? = nil) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.api = api
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            return URLSession(configuration: configuration)
        }()
    }

    public func checkKey() async throws {
        struct Answer: Decodable { let success: Bool }
        guard try await ask(Answer.self, "authentication")?.success == true else { throw TMDBFailure.badKey }
    }

    public func name(ofList id: Int) async throws -> String {
        guard let page = try await ask(ListPage.self, "list/\(id)") else { throw TMDBFailure.noList }
        return page.name ?? "TMDB list \(id)"
    }

    func movies(inList id: Int) async throws -> Set<Int> {
        var ids: Set<Int> = []
        for page in 1...500 {
            guard let answer = try await ask(ListPage.self, "list/\(id)", ["page": String(page)]) else { throw TMDBFailure.noList }
            let new = Set(answer.items.filter { $0.media_type != "tv" }.map(\.id))
            let isLast = answer.items.isEmpty || page >= answer.total_pages ?? .max || new.isSubset(of: ids)
            ids.formUnion(new)
            if isLast { break }
        }
        return ids
    }

    func details(imdb: String) async throws -> Details {
        struct Answer: Decodable { let id: Int; let homepage: String? }
        guard let answer = try await ask(Answer.self, "movie/\(imdb)") else { return Details() }
        return Details(id: answer.id, homepage: answer.homepage.flatMap { $0.isEmpty ? nil : $0 })
    }

    private struct ListPage: Decodable {
        struct Item: Decodable { let id: Int; let media_type: String? }
        let name: String?
        let items: [Item]
        let total_pages: Int?
    }

    /// Nil if there is no such thing.
    private func ask<Answer: Decodable>(_ type: Answer.Type, _ path: String, _ query: [String: String] = [:]) async throws -> Answer? {
        guard !key.isEmpty else { throw TMDBFailure.noKey }
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let isToken = key.contains(".")
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        var request = URLRequest(url: api.appending(path: path).appending(queryItems: items))
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw URLError(error.code)  // without the address, which can hold the key
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401: throw TMDBFailure.badKey
        case 404: return nil
        case let status: throw TMDBFailure.other(status)
        }
        guard let answer = try? JSONDecoder().decode(type, from: data) else { throw TMDBFailure.unexpectedAnswer }
        return answer
    }
}

/// Tells which movies are on a list. What TMDB answered is kept in the store, so each movie is looked up only once
/// or, while it is recent and TMDB may still be missing details, every few days.
@MainActor
public final class ListMatcher {
    static let listAge: TimeInterval = 20 * 3600
    static let retryAge: TimeInterval = 3 * 86400
    static let recent: TimeInterval = 45 * 86400

    public var tmdb: TMDB?
    private let store: Store
    /// Movies the feed mentioned, looked up in the API. Most aren't on the list, so nothing else remembers them.
    var lookedUp: [String: Movie] = [:]

    public init(store: Store, tmdb: TMDB?) {
        self.store = store
        self.tmdb = tmdb
    }

    /// The IMDb IDs of the movies that are on the list.
    func members(of list: MovieList, among movies: [Movie], now: Date) async throws -> Set<String> {
        guard let tmdb else { throw TMDBFailure.noKey }
        if now.timeIntervalSince(try store.listDate(list.id) ?? .distantPast) > Self.listAge {
            try store.saveList(list.id, movies: try await tmdb.movies(inList: list.id), at: now)
        }
        let listed = try store.listMovies(list.id)
        func isMember(_ details: TMDB.Details) -> Bool {
            details.id.map(listed.contains) ?? false || list.matches(homepage: details.homepage)
        }

        var details = try store.tmdbDetails()
        let missing = Set(movies.filter { movie in
            guard let imdb = movie.imdb else { return false }
            guard let (saved, date) = details[imdb] else { return true }
            let isRecent = movie.releases.map(\.uploaded).min().map { now.timeIntervalSince($0) < Self.recent } ?? false
            return !isMember(saved) && saved.homepage == nil && isRecent && now.timeIntervalSince(date) > Self.retryAge
        }.compactMap(\.imdb))

        // A few at a time. Each answer is saved at once, so a check that fails halfway continues where it stopped.
        try await withThrowingTaskGroup(of: (String, TMDB.Details).self) { group in
            var waiting = missing.makeIterator()
            for _ in 0..<4 { if let imdb = waiting.next() { group.addTask { (imdb, try await tmdb.details(imdb: imdb)) } } }
            while let (imdb, answer) = try await group.next() {
                try store.saveTMDB(answer, imdb: imdb, at: now)
                details[imdb] = (answer, now)
                if let imdb = waiting.next() { group.addTask { (imdb, try await tmdb.details(imdb: imdb)) } }
            }
        }
        return Set(movies.compactMap(\.imdb).filter { imdb in details[imdb].map { isMember($0.details) } ?? false })
    }
}
