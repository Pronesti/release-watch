import Foundation
import SQLite3
import Testing
@testable import ReleaseWatchCore

/// Checks as the app runs them: fetch, then save.
@MainActor
struct CheckTests {
    let store = try! Store(folder: temporaryFolder())
    let created = date("2026-01-05T12:00")

    /// The titles and qualities a check would notify about.
    func check(_ id: Int64, _ now: String, list: [[String: Any]] = [], feed items: [(String, FakeRelease)] = [], search: [[String: Any]] = []) async throws -> [String] {
        let site = Stub.site { url in
            Stub.ok(url.isFeed ? feed(items) : apiList(url.value("query_term") == nil ? list : search))
        }.site
        let watch = try #require(try store.watch(id))
        let result = try await Checker(site: site).check(watch, known: store.knownHashes(of: id), now: date(now))
        return try store.save(result, of: watch, at: date(now)).map { "\($0.movie.title) \($0.release.label)" }
    }

    func addFilter(_ filter: Filter = Filter(qualities: [.p2160])) throws -> Int64 {
        try store.add(name: "Test", target: .filter(filter), frequency: .hours(1), at: created).id
    }

    @Test func listsWhatIsThereAndNotifiesAboutWhatComesLaterOnce() async throws {
        let id = try addFilter()
        let old = apiMovie("Old", [FakeRelease(hash: "a", at: "2026-01-04T10:00")])
        let new = apiMovie("New", [FakeRelease(hash: "b", at: "2026-01-05T13:00")])
        #expect(try await check(id, "2026-01-05T12:01", list: [old]) == [])
        #expect(try store.hits(of: id).map(\.isNew) == [false])
        #expect(try await check(id, "2026-01-05T14:00", list: [new, old]) == ["New 2160p WEB"])
        #expect(try await check(id, "2026-01-05T15:00", list: [new, old]) == [])
        #expect(try store.unviewedCounts() == [id: 1])
        try store.markViewed(id)
        #expect(try store.unviewedCounts().isEmpty)
    }

    @Test func notifiesAboutEveryMatchingRelease() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01")
        let web = FakeRelease(hash: "a", at: "2026-01-06T10:00"), bluray = FakeRelease(hash: "b", type: "bluray", at: "2026-01-20T10:00")
        #expect(try await check(id, "2026-01-06T11:00", list: [apiMovie("Movie", [web])]) == ["Movie 2160p WEB"])
        #expect(try await check(id, "2026-01-20T11:00", list: [apiMovie("Movie", [web, bluray])]) == ["Movie 2160p BluRay"])
    }

    @Test func findsALateReleaseThroughTheFeed() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01")
        let late = FakeRelease(hash: "a", at: "2026-01-06T10:00")
        let full = apiMovie("September", [FakeRelease(hash: "b", quality: "720p", codec: "x264", at: "2025-09-01T10:00"), late])
        #expect(try await check(id, "2026-01-06T11:00", feed: [("September", late)], search: [full]) == ["September 2160p WEB"])
        #expect(try store.hits(of: id)[0].movie.imdb == "tt1234567")
        // It is in both sources from now on, and still counts once.
        #expect(try await check(id, "2026-01-06T12:00", list: [full], feed: [("September", late)], search: [full]) == [])
    }

    @Test func aFeedReleaseTheAPIDoesNotKnowStillCounts() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01")
        #expect(try await check(id, "2026-01-06T11:00", feed: [("Movie", FakeRelease(hash: "a", at: "2026-01-06T10:00"))]) == ["Movie 2160p WEB"])
    }

    @Test func aReleaseThatShowsUpLateIsNotLost() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01")
        let hidden = apiMovie("Hidden", [FakeRelease(hash: "a", at: "2026-01-05T11:00")])
        let ancient = apiMovie("Ancient", [FakeRelease(hash: "b", at: "2020-01-05T11:00")])
        #expect(try await check(id, "2026-01-05T13:00", list: [hidden, ancient]) == ["Hidden 2160p WEB"])
    }

    @Test func aRatingThatRisesLaterCounts() async throws {
        let id = try addFilter(Filter(minimumRating: 6))
        _ = try await check(id, "2026-01-05T12:01")
        let release = FakeRelease(hash: "a", at: "2026-01-06T10:00")
        #expect(try await check(id, "2026-01-06T11:00", list: [apiMovie("Movie", rating: 0, [release])]) == [])
        #expect(try await check(id, "2026-01-08T11:00", list: [apiMovie("Movie", rating: 6.4, [release])]) == ["Movie 2160p WEB"])
    }

    @Test func checksEveryFilterItself() async throws {
        // The API ignores a value it doesn't know, and would return everything.
        let id = try addFilter(Filter(qualities: [.p1080], source: .bluray, genre: "Horror", minimumRating: 5, language: "es", fromYear: 2020))
        _ = try await check(id, "2026-01-05T12:01")
        func release(_ hash: Character, _ quality: String = "1080p", _ type: String = "bluray", _ codec: String = "x264") -> [FakeRelease] {
            [FakeRelease(hash: hash, quality: quality, type: type, codec: codec, at: "2026-01-06T10:00")]
        }
        #expect(try await check(id, "2026-01-06T11:00", list: [
            apiMovie("Right", language: "es", genres: ["Horror"], release("a")),
            apiMovie("Quality", language: "es", genres: ["Horror"], release("b", "720p")),
            apiMovie("Codec", language: "es", genres: ["Horror"], release("c", "1080p", "bluray", "x265")),
            apiMovie("Source", language: "es", genres: ["Horror"], release("d", "1080p", "web")),
            apiMovie("Genre", language: "es", release("e")),
            apiMovie("Rating", rating: 4.9, language: "es", genres: ["Horror"], release("f")),
            apiMovie("Language", genres: ["Horror"], release("1")),
            apiMovie("Unknown language", language: "", genres: ["Horror"], release("2")),
            apiMovie("Year", language: "es", genres: ["Horror"], year: 2019, release("3")),
        ]) == ["Right 1080p BluRay"])
    }

    @Test func editingAFilterStartsOverQuietly() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01")
        let release = FakeRelease(hash: "a", quality: "720p", codec: "x264", at: "2026-01-06T10:00")
        try store.update(id, name: "Test", target: .filter(Filter(qualities: [.p720])), frequency: .manual, at: date("2026-01-07T10:00"))
        #expect(try store.watch(id)!.isDue(now: date("2026-01-07T10:00")))
        #expect(try await check(id, "2026-01-07T10:01", list: [apiMovie("Movie", [release])]) == [])
        #expect(try store.hits(of: id).count == 1)
    }

    @Test func aResultIsDroppedIfTheWatchWasRemovedOrEditedMeanwhile() async throws {
        let removed = try store.watch(try addFilter())!, edited = try store.watch(try addFilter())!
        let movie = Movie(title: "Movie", year: 2026, page: URL(string: "https://yts.test/movies/movie")!)
        let result = CheckResult(matches: [.init(movie: movie, release: Release(hash: "a", quality: .p2160, source: .web, size: "", uploaded: date("2026-02-01T10:00")))])
        try store.remove(removed.id)
        try store.update(edited.id, name: "Test", target: .filter(Filter(genre: "War")), frequency: .manual)
        #expect(try store.save(result, of: removed).isEmpty && store.save(result, of: edited).isEmpty)
        try store.saveFailure("No", of: removed)
        #expect(try store.hits(of: edited.id).isEmpty && store.watch(edited.id)!.lastSuccess == nil)
    }

    @Test func aFailureKeepsTheResults() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01", list: [apiMovie("Old", [FakeRelease(hash: "a", at: "2026-01-04T10:00")])])
        try store.saveFailure("No connection", of: store.watch(id)!, at: date("2026-01-05T13:01"))
        let watch = try store.watch(id)!
        #expect(watch.isFailing && watch.note == "No connection" && watch.lastSuccess == date("2026-01-05T12:01"))
        #expect(try store.hits(of: id).count == 1)
        _ = try await check(id, "2026-01-05T14:01")
        #expect(try !store.watch(id)!.isFailing && store.watch(id)!.note == nil)
        #expect(try store.checks(of: id).map(\.newCount) == [0, nil, 0])
    }

    /// 40 pages in which page 30 has a new release of an older movie.
    func deepList(_ url: URL) -> Data {
        let page = Int(url.value("page")!)!
        let day = date("2026-01-20T10:00").addingTimeInterval(Double(-2 * page) * 86400)
        let first = String(ISO8601DateFormatter().string(from: day).prefix(16))
        var movies = (0..<49).map { _ in apiMovie("M", [FakeRelease(hash: "a", quality: "720p", codec: "x264", at: first)]) }
        let late = page == 30 ? [FakeRelease(hash: "b", quality: "1080p", type: "bluray", codec: "x264", at: "2026-01-19T10:00")] : []
        movies.append(apiMovie("Late", [FakeRelease(hash: "c", quality: "720p", codec: "x264", at: first)] + late))
        return apiList(page <= 40 ? movies : [])
    }

    /// A full feed in which everything is newer than January 19, 12:00.
    var busyFeed: Data {
        feed((0..<15).map { ("F\($0)", FakeRelease(hash: Character(String($0, radix: 16)), quality: "720p", codec: "x264", at: "2026-01-20T09:00")) })
    }

    @Test(arguments: [true, false]) func aGapOrABrokenFeedIsFilledFromTheAPIOnceADay(feedWorks: Bool) async throws {
        let id = try addFilter(Filter(qualities: [.p1080]))
        _ = try await check(id, "2026-01-19T08:00")
        let (site, requests) = Stub.site { url in
            url.isFeed ? (feedWorks ? Stub.ok(busyFeed) : Stub.status(500)) : Stub.ok(deepList(url))
        }
        func recheck(_ now: String) async throws -> [String] {
            let watch = try store.watch(id)!
            let result = try await Checker(site: site).check(watch, known: store.knownHashes(of: id), now: date(now))
            return try store.save(result, of: watch, at: date(now)).map { "\($0.movie.title) \($0.release.label)" }
        }
        #expect(try await recheck("2026-01-20T12:00") == ["Late 1080p BluRay"])
        #expect(try store.watch(id)!.lastSweep == date("2026-01-20T12:00") && !store.watch(id)!.needsSweep)
        #expect((try store.watch(id)!.note == nil) == feedWorks)
        guard !feedWorks else { return }

        // Still broken: it waits a day, and remembers that a sweep is needed.
        let count = requests().count
        #expect(try await recheck("2026-01-20T13:00") == [])
        #expect(requests().count - count < 6)
        #expect(try store.watch(id)!.needsSweep)
        _ = try await recheck("2026-01-21T09:00")
        #expect(try store.watch(id)!.lastSweep == date("2026-01-21T09:00"))
    }

    @Test func aFeedWithoutAGapNeedsNoSweep() async throws {
        let id = try addFilter(Filter(qualities: [.p1080]))
        _ = try await check(id, "2026-01-20T08:59")
        var watch = try store.watch(id)!
        let (site, requests) = Stub.site { $0.isFeed ? Stub.ok(busyFeed) : Stub.ok(apiList([])) }
        watch.lastSuccess = date("2026-01-20T09:00")
        let result = try await Checker(site: site).check(watch, known: [], now: date("2026-01-20T12:00"))
        #expect(!result.needsSweep && !result.didSweep && requests().count == 2)
    }

    @Test func opensAStoreFromTheFirstVersion() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(folder.appending(path: "releases.sqlite").path, &db)
        let sql = """
            CREATE TABLE watches (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, target TEXT NOT NULL,
            frequency TEXT NOT NULL, cover TEXT, created_at REAL NOT NULL, baseline REAL, revision INTEGER NOT NULL DEFAULT 0,
            last_success REAL, last_failure REAL, note TEXT, found_at REAL);
            INSERT INTO watches (name, target, frequency, created_at) VALUES ('Old',
            '{"movie":{"_0":{"imdb":"tt1234567","qualities":["2160p"]}}}', '{"hours":{"_0":6}}', 1);
            """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        for _ in 1...2 { #expect(try Store(folder: folder).watches().map(\.name) == ["Old"]) }
    }

    @Test func aBusyFeedStopsTheCheck() async throws {
        let watch = try store.watch(try addFilter())!
        let busy = Stub.site { $0.isFeed ? Stub.status(429) : Stub.ok(apiList([])) }.site
        await #expect(throws: FetchFailure.busy(retryAfter: nil)) { try await Checker(site: busy).check(watch, known: []) }
    }

    @Test func pagesBackToTheLastCheckAndNoFurther() async throws {
        var watch = try store.watch(try addFilter())!
        watch.lastSuccess = date("2026-01-10T12:00")
        let (site, requests) = Stub.site { url in
            guard !url.isFeed else { return Stub.ok(feed()) }
            // Page 1 is January 14, page 2 is January 10, page 3 is January 6.
            let day = 18 - 4 * Int(url.value("page")!)!
            return Stub.ok(apiList((0..<50).map { _ in apiMovie("M", [FakeRelease(hash: "a", at: String(format: "2026-01-%02dT10:00", day))]) }))
        }
        _ = try await Checker(site: site).check(watch, known: [])
        #expect(requests().compactMap { $0.value("page") } == ["1", "2", "3"])
    }

    // MARK: - Movies

    func checkMovie(_ id: Int64, _ now: String, _ releases: [FakeRelease]?) async throws -> [String] {
        let site = Stub.site { _ in
            guard let releases else { return Stub.ok(fixture("movie-unknown.json")) }
            return Stub.ok(try! JSONSerialization.data(withJSONObject: ["status": "ok", "data": ["movie": apiMovie("Movie", releases)]]))
        }.site
        let watch = try store.watch(id)!
        let result = try await Checker(site: site).check(watch, known: [], now: date(now))
        return try store.save(result, of: watch, at: date(now)).map(\.release.label)
    }

    @Test func aMovieIsFoundOnceTheQualityArrives() async throws {
        let id = try store.add(name: "My movie", target: .movie(WantedMovie(imdb: "tt1234567", qualities: [.p2160])), frequency: .hours(1), at: created).id
        #expect(try await checkMovie(id, "2026-01-05T12:01", nil) == [])
        #expect(try store.watch(id)!.name == "My movie")
        let hd = FakeRelease(hash: "a", quality: "720p", codec: "x264", at: "2026-01-06T10:00"), uhd = FakeRelease(hash: "b", at: "2026-01-08T10:00")
        #expect(try await checkMovie(id, "2026-01-06T12:00", [hd]) == [])
        #expect(try store.watch(id)!.name == "Movie (2026)" && store.watch(id)!.isDue(now: date("2026-01-06T13:00")))
        #expect(try await checkMovie(id, "2026-01-08T12:00", [hd, uhd]) == ["2160p WEB"])
        #expect(try store.watch(id)!.foundAt != nil && !store.watch(id)!.isDue(now: date("2026-02-08T12:00")))

        try store.watchAgain(id, at: date("2026-01-09T10:00"))
        #expect(try await checkMovie(id, "2026-01-09T12:00", [hd, uhd]) == [])
        let bluray = FakeRelease(hash: "c", type: "bluray", at: "2026-02-01T10:00")
        #expect(try await checkMovie(id, "2026-02-01T12:00", [hd, uhd, bluray]) == ["2160p BluRay"])
    }

    @Test func aMovieThatIsAlreadyThereIsFoundAtOnce() async throws {
        let id = try store.add(name: "Movie", target: .movie(WantedMovie(imdb: "tt1234567", qualities: [.p2160])), frequency: .manual, at: created).id
        #expect(try await checkMovie(id, "2026-01-05T12:01", [FakeRelease(hash: "a", at: "2020-01-01T10:00")]) == ["2160p WEB"])
    }

    @Test func aFoundMovieCanBeFoundAgainAfterAnEdit() async throws {
        let id = try store.add(name: "Movie", target: .movie(WantedMovie(imdb: "tt1234567", qualities: [.p2160])), frequency: .manual, at: created).id
        let release = FakeRelease(hash: "a", at: "2020-01-01T10:00")
        _ = try await checkMovie(id, "2026-01-05T12:01", [release])
        try store.update(id, name: "Movie", target: .movie(WantedMovie(imdb: "tt1234567", qualities: [])), frequency: .manual)
        #expect(try await checkMovie(id, "2026-01-05T13:01", [release]) == ["2160p WEB"])
    }

    @Test func theSameMovieAndQualityIsWatchedOnce() throws {
        let target = Target.movie(WantedMovie(imdb: "tt1234567", qualities: [.p2160, .p1080]))
        try store.add(name: "Movie", target: target, frequency: .manual)
        #expect(throws: StoreError.self) { try store.add(name: "Movie", target: target, frequency: .hours(1)) }
        #expect(try store.watches().count == 1)
    }

    @Test func removingDeletesTheHistory() async throws {
        let id = try addFilter()
        _ = try await check(id, "2026-01-05T12:01", list: [apiMovie("Old", [FakeRelease(hash: "a", at: "2026-01-04T10:00")])])
        try store.remove(id)
        #expect(try store.hits(of: id).isEmpty && store.checks(of: id).isEmpty)
    }
}

/// Real requests. Run with LIVE=1 swift test --filter Live
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE"] != nil))
@MainActor
struct LiveTests {
    /// Takes about a minute.
    @Test func sweep() async throws {
        let store = try Store(folder: temporaryFolder()), now = Date()
        let filter = Filter(qualities: [.p1080], source: .bluray)
        var watch = try store.add(name: "Live", target: .filter(filter), frequency: .daily(540), at: now.addingTimeInterval(-14 * 86400))
        let recent = { (result: CheckResult) in result.matches.filter { $0.release.uploaded > now.addingTimeInterval(-14 * 86400) }.count }
        watch.lastSuccess = now.addingTimeInterval(-86400)
        watch.lastSweep = now
        let without = try await Checker(site: Site()).check(watch, known: [])
        watch.lastSweep = nil
        let with = try await Checker(site: Site()).check(watch, known: [])
        print("BluRay releases of the last 14 days: \(recent(without)) without a sweep, \(recent(with)) with one. Swept: \(with.didSweep)")
        #expect(without.needsSweep && with.didSweep && recent(with) > recent(without))
    }

    @Test(arguments: [
        Filter(qualities: [.p2160], minimumRating: 6), Filter(), Filter(qualities: [.p1080], genre: "Horror", language: "foreign"),
        Filter(qualities: [.p1080x265], fromYear: 2020), Filter(keyword: "avatar"),
    ]) func filter(_ filter: Filter) async throws {
        let store = try Store(folder: temporaryFolder())
        let watch = try store.add(name: "Live", target: .filter(filter), frequency: .hours(1), at: Date().addingTimeInterval(-2 * 86400))
        let result = try await Checker(site: Site()).check(watch, known: [])
        let new = try store.save(result, of: watch)
        print("\(filter.summary): \(result.matches.count) matches, \(new.count) from the last two days, note: \(result.note ?? "none")")
        for hit in new.prefix(4) { print("   \(hit.movie.titleAndYear) \(hit.release.label) \(hit.movie.rating) \(hit.movie.language ?? "?") \(hit.release.uploaded)") }
        #expect(!result.matches.isEmpty)
    }
}
