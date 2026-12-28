import Foundation

public enum FetchFailure: LocalizedError, Equatable {
    case busy(retryAfter: TimeInterval?), refused(Int), unexpectedAnswer

    public var errorDescription: String? {
        switch self {
        case .busy: "The service asked the app to slow down."
        case .refused(let status): "The service answered with an error (\(status))."
        case .unexpectedAnswer: "The service’s answer couldn’t be read. It may have changed."
        }
    }
}

/// The YTS API (https://yts.pw/api) and feed (https://yts.pw/rss-guide). Neither needs an account.
public struct Site: Sendable {
    public static let defaultAPI = URL(string: "https://movies-api.accel.li/api/v2/")!
    public static let defaultFeed = URL(string: "https://atlas.rssly.org/feed")!

    let api: URL
    let feed: URL
    let session: URLSession
    private let throttle: Throttle

    /// The site has changed domains before, so both addresses can be replaced.
    public init(api: URL = Self.defaultAPI, feed: URL = Self.defaultFeed, session: URLSession? = nil, spacing: Double = 1) {
        self.api = api
        self.feed = feed
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpAdditionalHeaders = ["User-Agent": "feed-reader/1.0"]
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            return URLSession(configuration: configuration)
        }()
        throttle = Throttle(spacing: spacing)
    }

    // MARK: - API

    public static let pageSize = 50

    /// The API repeats its last answer to the same query for a while, even if that was before a movie was added.
    /// Someone looking for a movie sees it on the site already, so they get a page size that was probably not
    /// asked for recently. Checks don't need this, because they look back a few days.
    public static func freshPageSize() -> Int { .random(in: 30..<pageSize) }

    /// Movies in the order they were first added, newest first. A new release doesn't move a movie up.
    func movies(quality: Quality? = nil, genre: String? = nil, minimumRating: Int = 0, keyword: String = "", page: Int = 1, pageSize: Int = Self.pageSize) async throws -> [Movie] {
        var query = ["limit": String(pageSize), "page": String(page)]
        if let quality { query["quality"] = quality.rawValue }
        if let genre { query["genre"] = genre.lowercased() }
        if minimumRating > 0 { query["minimum_rating"] = String(minimumRating) }
        if !keyword.isEmpty { query["query_term"] = keyword }
        return try await list(query)
    }

    /// Movies whose title, cast or director match, most popular first. A year in the text limits them to that year.
    /// The site's own count ignores the year, and a page can be a few movies short before the last one, so only
    /// a page that is far from full counts as the last.
    public func search(_ text: String, page: Int = 1, pageSize: Int = Self.pageSize) async throws -> (movies: [Movie], isLast: Bool) {
        let movies = try await list([
            "query_term": text, "sort_by": "download_count", "limit": String(pageSize), "page": String(page),
        ])
        return (movies, movies.count < pageSize / 2)
    }

    /// Finds a movie by the last part of its page's link, such as "les-miserables-2012". Nil if it can't be found.
    /// The site only searches titles, which can have accents and punctuation that the link leaves out. Then a single
    /// word with the year usually finds it.
    public func movie(slug: String) async throws -> Movie? {
        var words = slug.split(separator: "-").map(String.init)
        var searches = [words.joined(separator: " ")]
        if let year = words.popLast(), Int(year) != nil {
            searches += words.sorted { $0.count > $1.count }.prefix(4).map { "\($0) \(year)" }
        }
        for text in searches {
            if let movie = try await movies(keyword: text, pageSize: Self.freshPageSize()).first(where: { $0.slug == slug }) { return movie }
        }
        return nil
    }

    /// Nil if the site doesn't have the movie.
    public func movie(imdb: String) async throws -> Movie? {
        let answer: MovieAnswer = try await ask("movie_details.json", ["imdb_id": imdb])
        // An unknown movie is answered with "ok" and a movie whose ID is 0.
        guard answer.movie.id != 0 else { return nil }
        guard answer.movie.imdb_code == imdb, let movie = answer.movie.movie else { throw FetchFailure.unexpectedAnswer }
        return movie
    }

    private func list(_ query: [String: String]) async throws -> [Movie] {
        let answer: ListAnswer = try await ask("list_movies.json", query)
        // No results are answered without a "movies" key.
        return answer.movies?.compactMap(\.movie) ?? []
    }

    private func ask<Answer: Decodable>(_ path: String, _ query: [String: String]) async throws -> Answer {
        let url = api.appending(path: path)
            .appending(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        let data = try await load(url)
        guard let envelope = try? JSONDecoder().decode(Envelope<Answer>.self, from: data),
              envelope.status == "ok", let answer = envelope.data
        else { throw FetchFailure.unexpectedAnswer }
        return answer
    }

    // MARK: - Feed

    /// The 15 movies with the latest releases, whenever the movie itself was added.
    func latest(quality: Quality?, genre: String?, minimumRating: Int, language: String?) async throws -> [Movie] {
        var url = feed
        for part in ["0", quality?.rawValue ?? "all", genre?.lowercased() ?? "all", String(minimumRating), language ?? "all"] {
            url.append(path: part)
        }
        return try FeedParser.movies(in: try await load(url))
    }

    // MARK: -

    private func load(_ url: URL) async throws -> Data {
        try await throttle.wait()
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw FetchFailure.unexpectedAnswer }
        switch http.statusCode {
        case 200..<300: return data
        case 429, 503:
            throw FetchFailure.busy(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        default: throw FetchFailure.refused(http.statusCode)
        }
    }
}

/// Keeps requests at least `spacing` seconds apart.
private actor Throttle {
    let spacing: Double
    private var next = Date.distantPast

    init(spacing: Double) { self.spacing = spacing }

    func wait() async throws {
        let start = max(next, Date())
        next = start.addingTimeInterval(spacing)
        let delay = start.timeIntervalSinceNow
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    }
}

// MARK: - API answers

private struct Envelope<Answer: Decodable>: Decodable {
    let status: String
    let data: Answer?
}

private struct ListAnswer: Decodable {
    let movie_count: Int
    let movies: [RawMovie]?
}

private struct MovieAnswer: Decodable {
    let movie: RawMovie
}

private struct RawMovie: Decodable {
    let id: Int
    let url: String?
    let imdb_code: String?
    let title: String?
    let title_english: String?
    let year: Int?
    let rating: Double?
    let genres: [String]?
    let language: String?
    let medium_cover_image: String?
    let torrents: [RawRelease]?

    var movie: Movie? {
        guard id != 0, let title = title_english ?? title, let page = url.flatMap(URL.init(web:)) else { return nil }
        return Movie(
            imdb: imdb_code.flatMap(imdbID(in:)), title: title, year: year ?? 0, rating: rating ?? 0,
            language: language.flatMap(Self.language), genres: genres ?? [], page: page,
            cover: medium_cover_image.flatMap(URL.init(web:)), releases: torrents?.compactMap(\.release) ?? []
        )
    }

    /// A few movies use a three-letter code for a language that has a two-letter one.
    private static func language(_ code: String) -> String? {
        switch code {
        case "", "xx": nil
        case "eng": "en"
        case "fra": "fr"
        case "spa": "es"
        default: code
        }
    }
}

private struct RawRelease: Decodable {
    let hash: String?
    let quality: String?
    let type: String?
    let video_codec: String?
    let size: String?
    let date_uploaded_unix: Double?

    var release: Release? {
        guard let hash, !hash.isEmpty, let quality = Quality(label: quality ?? "", codec: video_codec) else { return nil }
        return Release(
            hash: hash, quality: quality, source: type.flatMap(Source.init), size: size ?? "",
            uploaded: date_uploaded_unix.map { Date(timeIntervalSince1970: $0) } ?? Date()
        )
    }
}

extension URL {
    /// Only web links, because the app opens them.
    init?(web string: String) {
        self.init(string: string)
        guard scheme == "https" || scheme == "http", host() != nil else { return nil }
    }
}
