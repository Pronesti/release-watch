import Foundation

public enum Quality: String, CaseIterable, Codable, Identifiable, Sendable {
    case p480 = "480p"
    case p720 = "720p"
    case p1080 = "1080p"
    /// The site lists these releases as 1080p with the x265 codec, but filters them separately.
    case p1080x265 = "1080p.x265"
    case p2160 = "2160p"
    case threeD = "3D"

    public var id: Self { self }
    public var name: String {
        switch self {
        case .p1080x265: "1080p x265"
        case .p2160: "2160p (4K)"
        default: rawValue
        }
    }
    public var shortName: String { self == .p2160 ? "2160p" : name }

    init?(label: String, codec: String?) {
        if label == "1080p", codec == "x265" { self = .p1080x265 } else { self.init(rawValue: label) }
    }
}

public enum Source: String, CaseIterable, Codable, Identifiable, Sendable {
    case web, bluray
    public var id: Self { self }
    public var name: String { self == .web ? "WEB" : "BluRay" }
}

public struct Release: Codable, Equatable, Sendable {
    public var hash: String
    public var quality: Quality
    public var source: Source?
    public var size: String
    public var uploaded: Date

    public init(hash: String, quality: Quality, source: Source?, size: String, uploaded: Date) {
        self.hash = hash.uppercased()
        self.quality = quality
        self.source = source
        self.size = size
        self.uploaded = uploaded
    }

    /// Such as "2160p WEB".
    public var label: String { [quality.shortName, source?.name].compactMap { $0 }.joined(separator: " ") }
}

public struct Movie: Equatable, Sendable {
    public var imdb: String?
    public var title: String
    public var year: Int
    public var rating: Double
    /// Nil when the site doesn't know it yet, which is common in a movie's first hours.
    public var language: String?
    public var genres: [String]
    public var page: URL
    public var cover: URL?
    public var releases: [Release]

    public init(
        imdb: String? = nil, title: String, year: Int, rating: Double = 0, language: String? = nil,
        genres: [String] = [], page: URL, cover: URL? = nil, releases: [Release] = []
    ) {
        self.imdb = imdb
        self.title = title
        self.year = year
        self.rating = rating
        self.language = language
        self.genres = genres
        self.page = page
        self.cover = cover
        self.releases = releases
    }

    /// The same in the API and the feed, and stays the same when the site moves to another domain.
    public var slug: String { page.lastPathComponent }
    public var titleAndYear: String { year > 0 ? "\(title) (\(String(year)))" : title }
}

/// Reads the last part of a link to a movie's page on YTS, on any of its domains.
public func movieSlug(in text: String) -> String? {
    guard let range = text.range(of: "yts[^/\\s]*/movies/[a-z0-9-]+", options: [.regularExpression, .caseInsensitive]) else { return nil }
    return text[range].split(separator: "/").last?.lowercased()
}

/// Finds an IMDb ID in pasted text, such as a link to the movie's page.
public func imdbID(in text: String) -> String? {
    guard let range = text.range(of: "tt[0-9]{7,10}", options: .regularExpression) else { return nil }
    return String(text[range])
}
