import Foundation
import Testing
@testable import ReleaseWatchCore

struct SiteTests {
    @Test func readsARealList() async throws {
        let (site, requests) = Stub.site { _ in Stub.ok(fixture("list.json")) }
        let movies = try await site.movies(quality: .p1080x265, genre: "Sci-Fi", minimumRating: 6)
        #expect(movies.count == 3)
        #expect(movies[0].titleAndYear == "Untitled Cliff Booth Movie (2026)")
        #expect(movies[0].slug == "untitled-cliff-booth-movie-2026")
        #expect(movies[0].releases.map(\.quality) == [.p720, .p1080, .p1080x265, .p2160])
        #expect(movies[0].releases.allSatisfy { $0.source == .web && $0.hash.count == 40 })
        let url = requests()[0]
        #expect(url.value("quality") == "1080p.x265" && url.value("genre") == "sci-fi" && url.value("minimum_rating") == "6")
    }

    @Test func readsNoResults() async throws {
        #expect(try await Stub.site { _ in Stub.ok(fixture("list-empty.json")) }.site.search("zzz") == ([], true))
    }

    @Test(arguments: [(50, false), (47, false), (3, true)])
    func searchesPageByPage(count: Int, isLast: Bool) async throws {
        let (site, requests) = Stub.site { _ in Stub.ok(apiList((0..<count).map { apiMovie("m\($0)-2026", []) })) }
        let found = try await site.search("love 2026", page: 2)
        #expect(found.movies.count == count && found.isLast == isLast)
        #expect(requests()[0].value("page") == "2" && requests()[0].value("query_term") == "love 2026")
    }

    @Test func findsAMovieByItsLink() async throws {
        // The title has an accent, so searching for every word of the link finds nothing.
        let (site, requests) = Stub.site {
            Stub.ok(apiList($0.value("query_term") == "deux 1948" ? [apiMovie("deux-1948", []), apiMovie("laigle-a-deux-tetes-1948", [])] : []))
        }
        #expect(try await site.movie(slug: "laigle-a-deux-tetes-1948")?.slug == "laigle-a-deux-tetes-1948")
        #expect(requests().first?.value("query_term") == "laigle a deux tetes 1948")
        // 50 is what everyone asks for, so its answer can be an old one.
        #expect(requests().allSatisfy { $0.value("limit") != "50" })
        #expect(try await site.movie(slug: "no-such-movie-2031") == nil)
    }

    @Test func readsMovieLinks() {
        #expect(movieSlug(in: " https://yts.pw/movies/wall-e-2008?x=1 ") == "wall-e-2008")
        #expect(movieSlug(in: "https://www.yts.mx/movies/WALL-E-2008/") == "wall-e-2008")
        #expect(movieSlug(in: "https://yts.pw/browse-movies") == nil)
        #expect(movieSlug(in: "https://example.com/movies/wall-e-2008") == nil)
    }

    @Test func readsAMovie() async throws {
        let movie = try await Stub.site { _ in Stub.ok(fixture("movie.json")) }.site.movie(imdb: "tt0111161")
        #expect(movie?.title == "The Shawshank Redemption")
        #expect(movie?.releases.map(\.label) == ["720p BluRay", "1080p BluRay", "2160p BluRay"])
    }

    @Test func anUnknownMovieIsNotAMovie() async throws {
        #expect(try await Stub.site { _ in Stub.ok(fixture("movie-unknown.json")) }.site.movie(imdb: "tt9999999999") == nil)
    }

    @Test func aDifferentMovieIsAnError() async {
        await #expect(throws: FetchFailure.unexpectedAnswer) {
            try await Stub.site { _ in Stub.ok(fixture("movie.json")) }.site.movie(imdb: "tt0000001")
        }
    }

    @Test(arguments: [
        (Stub.status(429, ["Retry-After": "120"]), FetchFailure.busy(retryAfter: 120)),
        (Stub.status(503), .busy(retryAfter: nil)), (Stub.status(404), .refused(404)), (Stub.status(500), .refused(500)),
        (Stub.ok(fixture("not-found.html")), .unexpectedAnswer), (Stub.ok(Data(#"{"other": 1}"#.utf8)), .unexpectedAnswer),
        (Stub.ok(Data(#"{"status": "error", "status_message": "No"}"#.utf8)), .unexpectedAnswer),
    ]) func failures(answer: Stub.Answer, failure: FetchFailure) async {
        await #expect(throws: failure) { try await Stub.site { _ in answer }.site.search("x") }
    }

    @Test func readsTheRealFeed() async throws {
        let (site, requests) = Stub.site { _ in Stub.ok(fixture("feed-all.xml")) }
        let movies = try await site.latest(quality: nil, genre: nil, minimumRating: 0, language: nil)
        #expect(movies.count == 15)
        #expect(movies.flatMap(\.releases).count == 31)
        let confinement = try #require(movies.first { $0.title == "Confinement" })
        #expect(confinement.year == 2026 && !confinement.genres.isEmpty)
        #expect(confinement.releases.map(\.quality) == [.p720, .p1080, .p2160])
        #expect(confinement.releases[2].uploaded == date("2026-12-26T16:25").addingTimeInterval(26))
        #expect(requests()[0].path() == "/feed/0/all/all/0/all")
    }

    @Test func readsTheRealFeedOfOneQuality() throws {
        let releases = try FeedParser.movies(in: fixture("feed-2160p.xml")).flatMap(\.releases)
        #expect(releases.count == 15 && releases.allSatisfy { $0.quality == .p2160 })
    }

    @Test func aFeedInAnotherFormatIsAnError() throws {
        #expect(throws: FetchFailure.unexpectedAnswer) { try FeedParser.movies(in: fixture("not-found.html")) }
        #expect(throws: FetchFailure.unexpectedAnswer) {
            try FeedParser.movies(in: Data("<rss><channel><item><title>New</title></item></channel></rss>".utf8))
        }
        #expect(try FeedParser.movies(in: feed()).isEmpty)
    }

    @Test func findsIMDbIDs() {
        #expect(imdbID(in: "https://www.imdb.com/title/tt0111161/?ref_=x") == "tt0111161")
        #expect(imdbID(in: "https://m.imdb.com/es/title/tt43634438") == "tt43634438")
        #expect(imdbID(in: "Attack 2020") == nil)
    }
}
