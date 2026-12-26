import Foundation
@testable import ReleaseWatchCore

let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + ":00Z")! }

func fixture(_ name: String) -> Data {
    try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil)!)
}

/// Answers requests without the network. Each site has its own answers, so tests can run at the same time.
final class Stub: URLProtocol {
    typealias Answer = (status: Int, headers: [String: String], body: Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: (URL) -> Answer] = [:]
    nonisolated(unsafe) private static var log: [String: [URL]] = [:]

    static func site(_ handler: @escaping (URL) -> Answer) -> (site: Site, requests: () -> [URL]) {
        let host = UUID().uuidString.lowercased() + ".test"
        lock.withLock { handlers[host] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let site = Site(
            api: URL(string: "https://\(host)/api/")!, feed: URL(string: "https://\(host)/feed")!,
            session: URLSession(configuration: configuration), spacing: 0
        )
        return (site, { lock.withLock { log[host] ?? [] } })
    }

    static func tmdb(key: String = "key", _ handler: @escaping (URL) -> Answer) -> (tmdb: TMDB, requests: () -> [URL]) {
        let (site, requests) = Stub.site(handler)
        return (TMDB(key: key, api: site.api, session: site.session), requests)
    }

    static func json(_ object: Any) -> Answer { ok(try! JSONSerialization.data(withJSONObject: object)) }

    static func ok(_ body: Data) -> Answer { (200, [:], body) }
    static func status(_ status: Int, _ headers: [String: String] = [:]) -> Answer { (status, headers, Data()) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let handler = Self.lock.withLock {
            Self.log[url.host()!, default: []].append(url)
            return Self.handlers[url.host()!]!
        }
        let answer = handler(url)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension URL {
    var isFeed: Bool { path().hasPrefix("/feed") }
    func value(_ name: String) -> String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

// MARK: - Made-up answers

struct FakeRelease {
    var hash: Character
    var quality = "2160p"
    var type = "web"
    var codec = "x265"
    var at: String
    var id: String { String(repeating: hash, count: 40) }
}

func apiMovie(_ slug: String, imdb: String = "tt1234567", rating: Double = 7, language: String = "en", genres: [String] = ["Drama"], year: Int = 2026, _ releases: [FakeRelease]) -> [String: Any] {
    [
        "id": 1, "url": "https://yts.test/movies/\(slug)", "imdb_code": imdb, "title": slug, "title_english": slug,
        "year": year, "rating": rating, "genres": genres, "language": language,
        "torrents": releases.map {
            ["hash": $0.id, "quality": $0.quality, "type": $0.type, "video_codec": $0.codec, "size": "1 GB",
             "date_uploaded_unix": date($0.at).timeIntervalSince1970] as [String: Any]
        },
    ]
}

func apiList(_ movies: [[String: Any]]) -> Data {
    var data: [String: Any] = ["movie_count": movies.count]
    if !movies.isEmpty { data["movies"] = movies }
    return try! JSONSerialization.data(withJSONObject: ["status": "ok", "data": data])
}

func feed(_ items: [(slug: String, release: FakeRelease)] = []) -> Data {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    let xml = items.map { slug, release in
        """
        <item><title><![CDATA[\(slug) (2026) [\(release.quality)] [WEBRip]]]></title>
        <description><![CDATA[<br />IMDB Rating: 7.0/10<br />Genre: Drama<br />Size: 1 GB<br />]]></description>
        <link>https://yts.test/movies/\(slug)</link><guid>https://yts.test/movies/\(slug)#\(release.quality).web.\(release.codec)</guid>
        <pubDate>\(format.string(from: date(release.at)))</pubDate>
        <enclosure url="https://yts.test/torrent/download/\(release.id)" /></item>
        """
    }
    return Data("<rss><channel>\(xml.joined())</channel></rss>".utf8)
}

func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "ReleaseWatchTests-" + UUID().uuidString) }
