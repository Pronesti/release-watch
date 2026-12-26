import Foundation

/// What a filter set looks for. A release matches when it passes every part.
public struct Filter: Codable, Equatable, Sendable {
    /// Empty means any quality.
    public var qualities: Set<Quality> = []
    public var source: Source?
    /// One of `Filter.genres`.
    public var genre: String?
    public var minimumRating = 0
    public var language: String?
    public var fromYear: Int?
    public var keyword = ""
    /// Only movies on this list. Such a filter set is shown as a list.
    public var list: MovieList?

    public init(
        qualities: Set<Quality> = [], source: Source? = nil, genre: String? = nil, minimumRating: Int = 0,
        language: String? = nil, fromYear: Int? = nil, keyword: String = "", list: MovieList? = nil
    ) {
        self.qualities = qualities
        self.source = source
        self.genre = genre
        self.minimumRating = minimumRating
        self.language = language
        self.fromYear = fromYear
        self.keyword = keyword
        self.list = list
    }

    public static let genres = [
        "Action", "Adventure", "Animation", "Biography", "Comedy", "Crime", "Documentary", "Drama", "Family",
        "Fantasy", "Film-Noir", "Game-Show", "History", "Horror", "Music", "Musical", "Mystery", "News",
        "Reality-TV", "Romance", "Sci-Fi", "Sport", "Talk-Show", "Thriller", "War", "Western",
    ]
    /// Matches every language except English.
    public static let foreign = "foreign"
    /// The site's codes, which are mostly ISO 639-1.
    public static let languages = [
        "en", "ar", "bn", "cn", "cs", "da", "de", "el", "es", "et", "fa", "fi", "fr", "he", "hi", "hu", "id",
        "is", "it", "ja", "kn", "ko", "ml", "mr", "ms", "nl", "no", "pa", "pl", "pt", "ro", "ru", "sv", "ta",
        "te", "th", "tl", "tr", "uk", "ur", "vi", "zh",
    ]

    public static func languageName(_ code: String) -> String {
        switch code {
        case foreign: "Any except English"
        case "cn": "Cantonese"
        default: Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        }
    }

    /// `trustingLanguage` is for feeds the server already filtered by language, which don't state it.
    func accepts(_ movie: Movie, trustingLanguage: Bool = false) -> Bool {
        if movie.rating < Double(minimumRating) { return false }
        if let genre, !movie.genres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) { return false }
        if let fromYear, movie.year < fromYear { return false }
        if let language, !trustingLanguage {
            guard let spoken = movie.language else { return false }
            if language == Self.foreign ? spoken == "en" : spoken != language { return false }
        }
        return true
    }

    func accepts(_ release: Release) -> Bool {
        (qualities.isEmpty || qualities.contains(release.quality)) && (source == nil || release.source == source)
    }

    /// Such as "2160p (4K), BluRay, Horror, rated 6+".
    public var summary: String {
        var parts = qualities.isEmpty ? ["Any quality"] : Quality.allCases.filter(qualities.contains).map(\.name)
        if let list { parts.insert(list.name, at: 0) }
        if let source { parts.append(source.name) }
        if let genre { parts.append(genre) }
        if minimumRating > 0 { parts.append("rated \(minimumRating)+") }
        if let language { parts.append(Self.languageName(language)) }
        if let fromYear { parts.append("from \(String(fromYear))") }
        if !keyword.isEmpty { parts.append("“\(keyword)”") }
        return parts.joined(separator: ", ")
    }
}

/// One movie, found once any of the wanted qualities is available.
public struct WantedMovie: Codable, Equatable, Sendable {
    public var imdb: String
    public var qualities: Set<Quality>
    public var source: Source?

    public init(imdb: String, qualities: Set<Quality>, source: Source? = nil) {
        self.imdb = imdb
        self.qualities = qualities
        self.source = source
    }

    public func accepts(_ release: Release) -> Bool {
        Filter(qualities: qualities, source: source).accepts(release)
    }

    public var summary: String { Filter(qualities: qualities, source: source).summary }
}

public enum Target: Codable, Equatable, Sendable {
    case filter(Filter)
    case movie(WantedMovie)

    public var summary: String {
        switch self {
        case .filter(let filter): filter.summary
        case .movie(let movie): movie.summary
        }
    }
}

public struct Watch: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var target: Target
    public var frequency: Frequency
    public var cover: URL?
    public var createdAt: Date
    /// Releases uploaded before this were already there, so they are listed without a notification.
    /// Nil for a movie that counts as found even if it was there before.
    public var baseline: Date?
    /// Changes with the target, so a check that started before an edit can't save its result after it.
    public var revision: Int64
    public var lastSuccess: Date?
    public var lastFailure: Date?
    /// Why the last check failed, or what it couldn't cover. Nil when all is well.
    public var note: String?
    public var foundAt: Date?
    var needsSweep = false
    var lastSweep: Date?

    public var isMovie: Bool { if case .movie = target { true } else { false } }
    public var isList: Bool { if case .filter(let filter) = target { filter.list != nil } else { false } }
    public var isFailing: Bool { lastFailure != nil }
}

/// A release that matched a watch.
public struct Hit: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var watchID: Int64
    public var movie: Movie
    public var release: Release
    public var foundAt: Date
    /// False for releases that were already there when the watch was created.
    public var isNew: Bool
    public var isViewed: Bool
}
