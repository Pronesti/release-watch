import Foundation
import Testing
@testable import ReleaseWatchCore

@MainActor
struct ListTests {
    let store = try! Store(folder: temporaryFolder())
    let created = date("2026-01-05T12:00")
    let filter = Filter(qualities: [.p1080], list: .hallmark)

    /// Two pages of a list with the movies 1 and 2, and what TMDB knows about each IMDb ID.
    func tmdb(_ movies: [String: [String: Any]]) -> (tmdb: TMDB, requests: () -> [URL]) {
        Stub.tmdb { url in
            if url.path().contains("/list/") {
                let page = Int(url.value("page") ?? "1")!
                return Stub.json(["name": "Hallmark", "items": page <= 2 ? [["id": page]] : [], "total_pages": 2])
            }
            return movies[url.lastPathComponent].map(Stub.json) ?? Stub.status(404)
        }
    }

    func release(_ hash: Character, _ at: String) -> [FakeRelease] { [FakeRelease(hash: hash, quality: "1080p", codec: "x264", at: at)] }

    func check(_ id: Int64, _ lists: ListMatcher, _ now: String, _ movies: [[String: Any]]) async throws -> [String] {
        let site = Stub.site { $0.isFeed ? Stub.ok(feed()) : Stub.ok(apiList(movies)) }.site
        let watch = try store.watch(id)!
        let result = try await Checker(site: site, lists: lists).check(watch, known: store.knownHashes(of: id), now: date(now))
        return try store.save(result, of: watch, at: date(now)).map(\.movie.title)
    }

    @Test func notifiesOnlyAboutMoviesOnTheListOrWithItsHomepage() async throws {
        let (tmdb, requests) = tmdb([
            "tt0000001": ["id": 2, "homepage": ""], "tt0000002": ["id": 8, "homepage": "https://www.hallmarkmystery.com/movie"],
            "tt0000003": ["id": 9, "homepage": "https://example.com/hallmark"],
        ])
        let lists = ListMatcher(store: store, tmdb: tmdb)
        let id = try store.add(name: "Hallmark", target: .filter(filter), frequency: .hours(1), at: created).id
        #expect(try store.watch(id)!.isList)
        #expect(try await check(id, lists, "2026-01-05T12:01", []) == [])
        let movies = [
            apiMovie("Listed", imdb: "tt0000001", release("a", "2026-01-06T10:00")),
            apiMovie("Homepage", imdb: "tt0000002", release("b", "2026-01-06T09:00")),
            apiMovie("Other", imdb: "tt0000003", release("c", "2026-01-06T10:00")),
            apiMovie("Unknown", imdb: "tt0000004", release("d", "2026-01-06T10:00")),
        ]
        #expect(try await check(id, lists, "2026-01-06T11:00", movies) == ["Listed", "Homepage"])
        // Everything is remembered: nothing new is asked, and nothing notifies twice.
        let count = requests().count
        #expect(try await check(id, lists, "2026-01-06T12:00", movies) == [])
        #expect(requests().count == count)
    }

    @Test func findsAMovieThatGetsItsHomepageLater() async throws {
        let id = try store.add(name: "Hallmark", target: .filter(filter), frequency: .hours(1), at: created).id
        let movie = [apiMovie("Late", imdb: "tt0000005", release("a", "2026-01-06T10:00"))]
        #expect(try await check(id, ListMatcher(store: store, tmdb: tmdb([:]).tmdb), "2026-01-06T11:00", movie) == [])
        let later = tmdb(["tt0000005": ["id": 5, "homepage": "https://www.hallmarkchannel.com/late"]]).tmdb
        #expect(try await check(id, ListMatcher(store: store, tmdb: later), "2026-01-07T11:00", movie) == [])
        #expect(try await check(id, ListMatcher(store: store, tmdb: later), "2026-01-10T11:00", movie) == ["Late"])
    }

    @Test func listsWhatIsAlreadyThere() async throws {
        let id = try store.add(name: "Hallmark", target: .filter(filter), frequency: .hours(1), at: created).id
        let lists = ListMatcher(store: store, tmdb: tmdb(["tt0000001": ["id": 1]]).tmdb)
        #expect(try await check(id, lists, "2026-01-05T12:01", [apiMovie("Old", imdb: "tt0000001", release("a", "2025-12-20T10:00"))]) == [])
        #expect(try store.hits(of: id).map(\.isNew) == [false])
        #expect(try store.watch(id)!.lastSweep == date("2026-01-05T12:01"))
    }

    @Test func failsWithoutAWorkingKey() async throws {
        let id = try store.add(name: "Hallmark", target: .filter(filter), frequency: .hours(1), at: created).id
        await #expect(throws: TMDBFailure.noKey) { try await check(id, ListMatcher(store: store, tmdb: nil), "2026-01-05T12:01", []) }
        let refused = Stub.tmdb { _ in Stub.status(401) }.tmdb
        await #expect(throws: TMDBFailure.badKey) { try await check(id, ListMatcher(store: store, tmdb: refused), "2026-01-05T12:01", []) }
        await #expect(throws: TMDBFailure.badKey) { try await refused.checkKey() }
        await #expect(throws: TMDBFailure.noList) { try await Stub.tmdb { _ in Stub.status(404) }.tmdb.name(ofList: 1) }
    }

    @Test func sendsEitherKindOfKey() async throws {
        let (short, shortRequests) = Stub.tmdb(key: " abc ") { _ in Stub.json(["success": true]) }
        try await short.checkKey()
        #expect(shortRequests()[0].value("api_key") == "abc")
        let (token, tokenRequests) = Stub.tmdb(key: "a.b.c") { _ in Stub.json(["success": true]) }
        try await token.checkKey()
        #expect(tokenRequests()[0].value("api_key") == nil)
    }

    @Test func readsListLinks() {
        #expect(MovieList.id(in: "https://www.themoviedb.org/list/124970-hallmark-movies?language=en") == 124970)
        #expect(MovieList.id(in: " 6252 ") == 6252)
        #expect(MovieList.id(in: "https://www.themoviedb.org/movie/278") == nil)
    }

    @Test func readsFiltersSavedBeforeLists() throws {
        let old = #"{"qualities":["2160p"],"minimumRating":6,"keyword":""}"#
        #expect(try JSONDecoder().decode(Filter.self, from: Data(old.utf8)) == Filter(qualities: [.p2160], minimumRating: 6))
    }
}
