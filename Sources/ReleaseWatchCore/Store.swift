import Foundation
import SQLite3

public struct StoreError: LocalizedError {
    public let errorDescription: String?
}

/// Watches, the releases they found and their check history, in SQLite.
@MainActor
public final class Store {
    public nonisolated static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "ReleaseWatch", directoryHint: .isDirectory)
    }

    static let historyDays = 30.0
    private var db: OpaquePointer?

    public init(folder: URL = Store.defaultFolder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard sqlite3_open(folder.appending(path: "releases.sqlite").path, &db) == SQLITE_OK else { throw error() }
        sqlite3_busy_timeout(db, 5_000)
        try run("PRAGMA foreign_keys = ON")
        try run("""
            CREATE TABLE IF NOT EXISTS watches (
                id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, target TEXT NOT NULL,
                frequency TEXT NOT NULL, cover TEXT, created_at REAL NOT NULL, baseline REAL,
                revision INTEGER NOT NULL DEFAULT 0, last_success REAL, last_failure REAL, note TEXT, found_at REAL
            )
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS hits (
                id INTEGER PRIMARY KEY, watch_id INTEGER NOT NULL REFERENCES watches(id) ON DELETE CASCADE,
                hash TEXT NOT NULL, quality TEXT NOT NULL, source TEXT, size TEXT NOT NULL, uploaded_at REAL NOT NULL,
                imdb TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, rating REAL NOT NULL, language TEXT,
                genres TEXT NOT NULL, page TEXT NOT NULL, cover TEXT,
                found_at REAL NOT NULL, is_new INTEGER NOT NULL, is_viewed INTEGER NOT NULL,
                UNIQUE (watch_id, hash)
            )
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS checks (
                id INTEGER PRIMARY KEY, watch_id INTEGER NOT NULL REFERENCES watches(id) ON DELETE CASCADE,
                checked_at REAL NOT NULL, new_count INTEGER, note TEXT
            )
            """)
        // What TMDB answered, for watches that follow a list.
        try run("CREATE TABLE IF NOT EXISTS tmdb_movies (imdb TEXT PRIMARY KEY, id INTEGER, homepage TEXT, checked_at REAL NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS tmdb_lists (id INTEGER PRIMARY KEY, checked_at REAL NOT NULL)")
        try run("""
            CREATE TABLE IF NOT EXISTS tmdb_list_movies (
                list_id INTEGER NOT NULL REFERENCES tmdb_lists(id) ON DELETE CASCADE, movie_id INTEGER NOT NULL,
                PRIMARY KEY (list_id, movie_id)
            ) WITHOUT ROWID
            """)
        // Added after the first version.
        let columns = Set(try query("PRAGMA table_info(watches)").compactMap { $0[1] as? String })
        if !columns.contains("needs_sweep") { try run("ALTER TABLE watches ADD COLUMN needs_sweep INTEGER NOT NULL DEFAULT 0") }
        if !columns.contains("last_sweep") { try run("ALTER TABLE watches ADD COLUMN last_sweep REAL") }
        try run("CREATE INDEX IF NOT EXISTS checks_by_watch ON checks (watch_id, checked_at)")
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: - Watches

    @discardableResult
    public func add(name: String, target: Target, frequency: Frequency, cover: URL? = nil, at now: Date = Date()) throws -> Watch {
        // A movie that is already there is what the user is waiting for, so it has no baseline.
        var baseline: Date? = now
        if case .movie(let wanted) = target {
            baseline = nil
            if let existing = try watches().first(where: { if case .movie(wanted) = $0.target { true } else { false } }) {
                throw StoreError(errorDescription: "“\(existing.name)” is already being watched in that quality.")
            }
        }
        try run(
            "INSERT INTO watches (name, target, frequency, cover, created_at, baseline) VALUES (?, ?, ?, ?, ?, ?)",
            [name, try json(target), try json(frequency), cover?.absoluteString, now, baseline]
        )
        guard let watch = try watch(sqlite3_last_insert_rowid(db)) else { throw StoreError(errorDescription: "The watch couldn’t be saved.") }
        return watch
    }

    public func watches() throws -> [Watch] { try watches("ORDER BY name COLLATE NOCASE, id") }
    public func watch(_ id: Int64) throws -> Watch? { try watches("WHERE id = ?", [id]).first }

    /// A new target starts over: what matches it now is listed as already there.
    public func update(_ id: Int64, name: String, target: Target, frequency: Frequency, at now: Date = Date()) throws {
        guard let old = try watch(id) else { return }
        try transaction {
            try run("UPDATE watches SET name = ?, frequency = ? WHERE id = ?", [name, try json(frequency), id])
            guard target != old.target else { return }
            // A filter keeps what it notified about. A movie forgets it, so that it can be found again.
            try run("DELETE FROM hits WHERE watch_id = ? AND (is_new = 0 OR ?)", [id, Int64(old.isMovie ? 1 : 0)])
            try run(
                """
                UPDATE watches SET target = ?, baseline = ?, revision = revision + 1,
                last_success = NULL, last_failure = NULL, note = NULL, found_at = NULL, needs_sweep = 0, last_sweep = NULL
                WHERE id = ?
                """,
                [try json(target), old.isMovie ? nil : now, id]
            )
        }
    }

    public func setFrequency(_ frequency: Frequency, of id: Int64) throws {
        try run("UPDATE watches SET frequency = ? WHERE id = ?", [try json(frequency), id])
    }

    /// Looks for the next release of a movie that was found.
    public func watchAgain(_ id: Int64, at now: Date = Date()) throws {
        try run("UPDATE watches SET found_at = NULL, baseline = ?, revision = revision + 1 WHERE id = ?", [now, id])
    }

    public func remove(_ id: Int64) throws { try run("DELETE FROM watches WHERE id = ?", [id]) }

    // MARK: - Checks

    public func knownHashes(of id: Int64) throws -> Set<String> {
        Set(try query("SELECT hash FROM hits WHERE watch_id = ?", [id]).compactMap { $0[0] as? String })
    }

    /// Saves a check and returns the releases to notify about. Does nothing if the watch was removed or
    /// edited while the check was running.
    public func save(_ result: CheckResult, of checked: Watch, at now: Date = Date()) throws -> [Hit] {
        guard let watch = try watch(checked.id), watch.revision == checked.revision, watch.foundAt == nil else { return [] }
        let isFirst = watch.lastSuccess == nil
        var new: [Int64] = []
        try transaction {
            for match in result.matches {
                let isNew = watch.baseline.map { baseline in
                    // The first check sees everything recent, so later ones allow for releases that show up late.
                    match.release.uploaded > (isFirst ? baseline : baseline.addingTimeInterval(-Checker.uploadDelay))
                } ?? true
                if watch.isMovie, !isNew { continue }
                if try insert(match, of: watch.id, isNew: isNew, at: now), isNew { new.append(sqlite3_last_insert_rowid(db)) }
            }
            try run(
                """
                UPDATE watches SET last_success = ?, last_failure = NULL, note = ?, found_at = ?, needs_sweep = ?,
                last_sweep = COALESCE(?, last_sweep) WHERE id = ?
                """,
                [
                    now, result.note, watch.isMovie && !new.isEmpty ? now : nil, Int64(result.needsSweep ? 1 : 0),
                    result.didSweep ? now : nil, watch.id,
                ]
            )
            if watch.isMovie, let movie = result.movie {
                try run("UPDATE watches SET name = ?, cover = ? WHERE id = ?", [movie.titleAndYear, movie.cover?.absoluteString, watch.id])
            }
            try addCheck(of: watch.id, newCount: new.count, note: result.note, at: now)
        }
        let ids = Set(new)
        return try hits(of: watch.id).filter { ids.contains($0.id) }
    }

    public func saveFailure(_ reason: String, of checked: Watch, at now: Date = Date()) throws {
        guard let watch = try watch(checked.id), watch.revision == checked.revision else { return }
        try transaction {
            try run("UPDATE watches SET last_failure = ?, note = ? WHERE id = ?", [now, reason, watch.id])
            try addCheck(of: watch.id, newCount: nil, note: reason, at: now)
        }
    }

    private func addCheck(of id: Int64, newCount: Int?, note: String?, at now: Date) throws {
        try run(
            "INSERT INTO checks (watch_id, checked_at, new_count, note) VALUES (?, ?, ?, ?)",
            [id, now, newCount.map { Int64($0) }, note]
        )
        try run("DELETE FROM checks WHERE checked_at < ?", [now.addingTimeInterval(-Self.historyDays * 86400)])
    }

    public struct Check: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let date: Date
        /// Nil if the check failed.
        public let newCount: Int?
        public let note: String?
    }

    public func checks(of id: Int64, limit: Int = 50) throws -> [Check] {
        try query(
            "SELECT id, checked_at, new_count, note FROM checks WHERE watch_id = ? ORDER BY id DESC LIMIT ?", [id, Int64(limit)]
        ).map { row in
            Check(id: row[0] as! Int64, date: date(row[1])!, newCount: (row[2] as? Int64).map { Int($0) }, note: row[3] as? String)
        }
    }

    // MARK: - Hits

    public func hits(of id: Int64) throws -> [Hit] {
        try query(
            """
            SELECT id, watch_id, hash, quality, source, size, uploaded_at, imdb, title, year, rating, language,
            genres, page, cover, found_at, is_new, is_viewed FROM hits WHERE watch_id = ? ORDER BY uploaded_at DESC, id
            """, [id]
        ).compactMap { row in
            guard let quality = Quality(rawValue: row[3] as! String), let page = URL(string: row[13] as! String) else { return nil }
            let release = Release(
                hash: row[2] as! String, quality: quality, source: (row[4] as? String).flatMap(Source.init),
                size: row[5] as! String, uploaded: date(row[6])!
            )
            let movie = Movie(
                imdb: row[7] as? String, title: row[8] as! String, year: Int(row[9] as! Int64), rating: row[10] as! Double,
                language: row[11] as? String, genres: (row[12] as! String).split(separator: "|").map(String.init),
                page: page, cover: (row[14] as? String).flatMap(URL.init(string:)), releases: [release]
            )
            return Hit(
                id: row[0] as! Int64, watchID: row[1] as! Int64, movie: movie, release: release,
                foundAt: date(row[15])!, isNew: row[16] as! Int64 == 1, isViewed: row[17] as! Int64 == 1
            )
        }
    }

    public func unviewedCounts() throws -> [Int64: Int] {
        let rows = try query("SELECT watch_id, COUNT(*) FROM hits WHERE is_viewed = 0 GROUP BY watch_id")
        return Dictionary(uniqueKeysWithValues: rows.map { ($0[0] as! Int64, Int($0[1] as! Int64)) })
    }

    public func markViewed(_ id: Int64) throws { try run("UPDATE hits SET is_viewed = 1 WHERE watch_id = ? AND is_viewed = 0", [id]) }

    /// False if the release was already saved.
    private func insert(_ match: CheckResult.Match, of id: Int64, isNew: Bool, at now: Date) throws -> Bool {
        let (movie, release) = (match.movie, match.release)
        try run(
            """
            INSERT OR IGNORE INTO hits (watch_id, hash, quality, source, size, uploaded_at, imdb, title, year, rating,
            language, genres, page, cover, found_at, is_new, is_viewed) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                id, release.hash, release.quality.rawValue, release.source?.rawValue, release.size, release.uploaded,
                movie.imdb, movie.title, Int64(movie.year), movie.rating, movie.language, movie.genres.joined(separator: "|"),
                movie.page.absoluteString, movie.cover?.absoluteString, now, Int64(isNew ? 1 : 0), Int64(isNew ? 0 : 1),
            ]
        )
        return sqlite3_changes(db) == 1
    }

    // MARK: - TMDB

    /// TMDB allows keeping its data for six months.
    private static let tmdbDays = 150.0

    func listDate(_ id: Int) throws -> Date? {
        date(try query("SELECT checked_at FROM tmdb_lists WHERE id = ?", [Int64(id)]).first?[0])
    }

    func listMovies(_ id: Int) throws -> Set<Int> {
        Set(try query("SELECT movie_id FROM tmdb_list_movies WHERE list_id = ?", [Int64(id)]).map { Int($0[0] as! Int64) })
    }

    func saveList(_ id: Int, movies: Set<Int>, at now: Date) throws {
        try transaction {
            try run("DELETE FROM tmdb_lists WHERE id = ? OR checked_at < ?", [Int64(id), now.addingTimeInterval(-Self.tmdbDays * 86400)])
            try run("DELETE FROM tmdb_movies WHERE checked_at < ?", [now.addingTimeInterval(-Self.tmdbDays * 86400)])
            try run("INSERT INTO tmdb_lists (id, checked_at) VALUES (?, ?)", [Int64(id), now])
            for movie in movies {
                try run("INSERT INTO tmdb_list_movies (list_id, movie_id) VALUES (?, ?)", [Int64(id), Int64(movie)])
            }
        }
    }

    func tmdbDetails() throws -> [String: (details: TMDB.Details, date: Date)] {
        let rows = try query("SELECT imdb, id, homepage, checked_at FROM tmdb_movies")
        return Dictionary(uniqueKeysWithValues: rows.map { row in
            (row[0] as! String, (TMDB.Details(id: (row[1] as? Int64).map { Int($0) }, homepage: row[2] as? String), date(row[3])!))
        })
    }

    func saveTMDB(_ details: TMDB.Details, imdb: String, at now: Date) throws {
        try run(
            "INSERT OR REPLACE INTO tmdb_movies (imdb, id, homepage, checked_at) VALUES (?, ?, ?, ?)",
            [imdb, details.id.map { Int64($0) }, details.homepage, now]
        )
    }

    // MARK: - SQLite

    private func watches(_ clause: String, _ values: [Any?] = []) throws -> [Watch] {
        try query(
            """
            SELECT id, name, target, frequency, cover, created_at, baseline, revision, last_success, last_failure,
            note, found_at, needs_sweep, last_sweep FROM watches \(clause)
            """, values
        ).map { row in
            let decoder = JSONDecoder()
            return Watch(
                id: row[0] as! Int64, name: row[1] as! String,
                target: try decoder.decode(Target.self, from: Data((row[2] as! String).utf8)),
                frequency: try decoder.decode(Frequency.self, from: Data((row[3] as! String).utf8)),
                cover: (row[4] as? String).flatMap(URL.init(string:)), createdAt: date(row[5])!, baseline: date(row[6]),
                revision: row[7] as! Int64, lastSuccess: date(row[8]), lastFailure: date(row[9]),
                note: row[10] as? String, foundAt: date(row[11]),
                needsSweep: row[12] as! Int64 == 1, lastSweep: date(row[13])
            )
        }
    }

    private func date(_ value: Any?) -> Date? { (value as? Double).map(Date.init(timeIntervalSince1970:)) }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [Any?] = []) throws { _ = try query(sql, values) }

    private func query(_ sql: String, _ values: [Any?] = []) throws -> [[Any?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw error() }
        defer { sqlite3_finalize(statement) }

        // Tells SQLite to copy the string, which Swift frees after the call.
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, index, text, -1, copy)
            case let date as Date: sqlite3_bind_double(statement, index, date.timeIntervalSince1970)
            case let number as Int64: sqlite3_bind_int64(statement, index, number)
            case let number as Double: sqlite3_bind_double(statement, index, number)
            case nil: sqlite3_bind_null(statement, index)
            default: preconditionFailure("Unsupported value for SQLite")
            }
        }

        var rows: [[Any?]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER: return sqlite3_column_int64(statement, column)
                    case SQLITE_FLOAT: return sqlite3_column_double(statement, column)
                    case SQLITE_TEXT: return String(cString: sqlite3_column_text(statement, column))
                    default: return nil
                    }
                })
            case SQLITE_DONE: return rows
            default: throw error()
            }
        }
    }

    private func error() -> StoreError { StoreError(errorDescription: String(cString: sqlite3_errmsg(db))) }
}
