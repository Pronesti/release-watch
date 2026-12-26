import Foundation

/// Reads the feed, where each item is one release and a movie's releases share a link.
final class FeedParser: NSObject, XMLParserDelegate {
    static func movies(in data: Data) throws -> [Movie] {
        let reader = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isFeed else { throw FetchFailure.unexpectedAnswer }
        // Items that can't be read mean that the format changed, which must not pass as "nothing new".
        guard reader.itemCount == 0 || !reader.movies.isEmpty else { throw FetchFailure.unexpectedAnswer }
        return reader.movies
    }

    private var movies: [Movie] = []
    private var itemCount = 0
    private var isFeed = false
    private var item: [String: String]?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        switch name {
        case "rss": isFeed = true
        case "item": item = [:]
        case "enclosure": item?["enclosure"] = attributes["url"]
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard item != nil else { return }
        if name != "item" {
            if name != "enclosure" { item?[name] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return
        }
        itemCount += 1
        defer { item = nil }
        guard let item, let (movie, release) = Self.read(item) else { return }
        if let index = movies.firstIndex(where: { $0.slug == movie.slug }) {
            movies[index].releases.append(release)
        } else {
            var movie = movie
            movie.releases = [release]
            movies.append(movie)
        }
    }

    private static func read(_ item: [String: String]) -> (Movie, Release)? {
        guard let title = item["title"]?.firstMatch(#"^(.*) \((\d{4})\) \["#), let page = item["link"].flatMap(URL.init(web:)),
              let hash = item["enclosure"].flatMap(URL.init(string:))?.lastPathComponent, hash.count == 40,
              // Such as "2160p.web.x265", "1080p.blu" or "1080p 3D.blu".
              let parts = item["guid"]?.split(separator: "#").last?.firstMatch(#"^(.+?)\.(web|blu)[^.]*(?:\.(x26\d))?$"#),
              let quality = parts[1].hasSuffix("3D") ? .threeD : Quality(label: parts[1], codec: parts[3])
        else { return nil }
        let details = item["description"] ?? ""
        let genres = details.firstMatch("Genre: ([^<]*)")?[1].components(separatedBy: " / ") ?? []
        return (
            Movie(
                title: title[1], year: Int(title[2]) ?? 0,
                rating: details.firstMatch(#"IMDB Rating: ([\d.]+)"#).flatMap { Double($0[1]) } ?? 0,
                genres: genres, page: page,
                cover: details.firstMatch(#"<img src="([^"]+)""#).flatMap { URL(web: $0[1]) }
            ),
            Release(
                hash: hash, quality: quality, source: parts[2] == "web" ? .web : .bluray,
                size: details.firstMatch("Size: ([^<]*)")?[1] ?? "",
                uploaded: item["pubDate"].flatMap(dates.date(from:)) ?? Date()
            )
        )
    }

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()
}

private extension StringProtocol {
    /// The whole match and its groups, with an empty string for a group that is absent.
    func firstMatch(_ pattern: String) -> [String]? {
        let text = String(self)
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}
