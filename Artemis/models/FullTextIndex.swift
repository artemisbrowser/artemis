// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation
import os
import SQLite3

/// one indexed page, as a search result
struct PageTextHit: Identifiable, Sendable {
    var url: URL
    var title: String
    var visited: Date
    /// the matching sentence or two, with an ellipsis where it was cut
    var snippet: String

    var id: String { url.absoluteString }
}

/// an on-device SQLite FTS5 index of the text of pages read, one row per url.
/// opt-in, off by default; the database opens lazily on first use
actor FullTextIndex {
    static let enabledKey = "indexPageText"
    /// the oldest pages beyond this are dropped
    private static let pageLimit = 20_000

    private var db: OpaquePointer?
    private var isOpen = false

    private static let transient = unsafeBitCast(
        -1, to: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)

    private let fileURL: URL

    /// urls and times whose text is still on disk after a failed erase: no search shows them
    private var owedURLs: Set<String> = []
    private var owedTimes: [Range<Date>] = []
    /// when `owedURLs` last grew
    private var owedSince = Date.distantPast
    /// rows are gone, but FTS5 may still hold their terms
    private var owesScrub = false
    private var retry: Task<Void, Never>?
    /// SQLite called the file corrupt, or no database
    private var isDamaged = false
    /// what an earlier run still owed, until `open` has matched it to the rows
    private var saved: OwedRecord?
    private let savedKey: String

    /// what is owed as the preferences keep it past a crash: a page by its address's salted hash
    private nonisolated struct OwedRecord: Codable {
        /// more pages than this are kept as all of the index
        static let limit = 1000

        var salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        var pages: Set<Data> = []
        var times: [Range<Date>] = []

        func mark(_ url: String) -> Data { Data(SHA256.hash(data: salt + Data(url.utf8)).prefix(8)) }
    }

    /// the indexes that owe an erase, for a quit
    private static let owing = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: FullTextIndex]())

    init(fileURL: URL) {
        self.fileURL = fileURL
        savedKey = "pageTextOwed." + fileURL.pathComponents.suffix(2).joined(separator: "/")
        if let kept = UserDefaults.standard.object(forKey: savedKey) {
            // one that can't be read owes all of the index
            saved = (kept as? Data).flatMap { try? JSONDecoder().decode(OwedRecord.self, from: $0) }
                ?? OwedRecord(times: [.distantPast..<Date()])
        }
    }

    // MARK: - Lifecycle

    private func open() -> OpaquePointer? {
        if isOpen { return db }
        #if ARTEMIS_LAB
            if Self.openFailures > 0 {
                Self.openFailures -= 1
                return nil
            }
        #endif
        isDamaged = false
        var handle: OpaquePointer?
        guard sqlite3_open_v2(
            fileURL.path, &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
        else {
            if let handle { sqlite3_close_v2(handle) }
            debugLog("fulltext: could not open the index")
            db = nil
            return nil
        }
        db = handle
        isOpen = true
        exec("PRAGMA busy_timeout = 3000;")
        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA synchronous = NORMAL;")
        exec("PRAGMA secure_delete = ON;")
        // `visited` is seconds since 1970, stored as text
        exec(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(
                url UNINDEXED, title, body, visited UNINDEXED,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            """)
        // each url's row, so a re-visit finds it without scanning every page's text;
        // an index from before the table maps its rows once
        exec("CREATE TABLE IF NOT EXISTS urls(url TEXT PRIMARY KEY, id INTEGER NOT NULL) WITHOUT ROWID;")
        let mapped = integer("PRAGMA user_version;") > 0 || exec(
            """
            BEGIN;
            INSERT OR REPLACE INTO urls SELECT url, rowid FROM pages WHERE url IS NOT NULL;
            PRAGMA user_version = 1;
            COMMIT;
            """)
        if !mapped { exec("ROLLBACK;") }
        // before any read: a search would find what is owed
        guard saved == nil || mapped && matchSaved() else {
            closeDatabase()
            return nil
        }
        return db
    }

    /// `saved` turned into the rows it names; false when they couldn't all be read
    private func matchSaved() -> Bool {
        guard let saved else { return true }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT url FROM urls;", -1, &statement, nil) == SQLITE_OK else { return failed() }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let url = sqlite3_column_text(statement, 0).map({ String(cString: $0) }), saved.pages.contains(saved.mark(url)) {
                owedURLs.insert(url)
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { return failed() }
        owedTimes += saved.times
        // a row already gone may have left its terms
        owesScrub = true
        self.saved = nil
        return true
    }

    /// false, for a statement that failed; notes a file that is damaged rather than refusing
    private func failed() -> Bool {
        debugLog("fulltext: \(String(cString: sqlite3_errmsg(db)))")
        if [SQLITE_CORRUPT, SQLITE_NOTADB].contains(sqlite3_errcode(db) & 0xff) { isDamaged = true }
        return false
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK || failed()
    }

    // MARK: - Writing

    /// replaces any earlier row for the same url
    func record(url: URL, title: String, body: String, visited: Date = Date()) {
        guard open() != nil else { return }
        let trimmed = String(body.prefix(200_000))
        guard !trimmed.isEmpty else { return }
        let key = url.absoluteString
        guard exec("BEGIN;") else { return }
        let ok = run("DELETE FROM pages WHERE rowid = (SELECT id FROM urls WHERE url = ?1);", key)
            && run(
                "INSERT INTO pages(url, title, body, visited) VALUES(?1, ?2, ?3, ?4);",
                key, title, trimmed, String(visited.timeIntervalSince1970))
            && run("INSERT OR REPLACE INTO urls(url, id) VALUES(?1, last_insert_rowid());", key)
            && exec("COMMIT;")
        if !ok {
            exec("ROLLBACK;")
            return
        }
        if owedURLs.remove(key) != nil {
            owesScrub = true
            saveOwed()
        }
        pruneIfNeeded()
    }

    /// past the limit, down to 95% of it in one go. a re-visit re-inserts its row,
    /// so rowids rise with each read and the lowest are the longest unread
    private func pruneIfNeeded() {
        let excess = count() - Self.pageLimit
        guard excess > 0 else { return }
        guard exec("BEGIN;") else { return }
        let ok = exec(
            """
            DELETE FROM pages WHERE rowid IN (
                SELECT id FROM pages_docsize ORDER BY id LIMIT \(excess + Self.pageLimit / 20)
            );
            DELETE FROM urls WHERE id NOT IN (SELECT id FROM pages_docsize);
            """) && exec("COMMIT;")
        if !ok { exec("ROLLBACK;") }
    }

    // MARK: - Reading

    func search(_ query: String, limit: Int = 5) -> [PageTextHit] {
        guard let db = open(), let match = Self.ftsQuery(for: query) else { return [] }
        var statement: OpaquePointer?
        // bm25 weights follow column order (url, title, body, visited)
        let sql = """
            SELECT url, title, visited, snippet(pages, 2, '', '', '…', 14)
            FROM pages WHERE pages MATCH ?
            ORDER BY bm25(pages, 0.0, 8.0, 1.0, 0.0)
            LIMIT ?;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, match)
        sqlite3_bind_int(statement, 2, Int32(limit))
        return hits(statement)
    }

    /// the opening `limit` characters of the text recorded for `url`
    func lead(of url: URL, limit: Int) -> String? {
        guard let db = open() else { return nil }
        var statement: OpaquePointer?
        let sql = "SELECT substr(body, 1, ?2), visited FROM pages WHERE rowid = (SELECT id FROM urls WHERE url = ?1);"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, url.absoluteString)
        sqlite3_bind_int(statement, 2, Int32(limit))
        guard sqlite3_step(statement) == SQLITE_ROW, !isOwed(url, visited: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)))
        else { return nil }
        return sqlite3_column_text(statement, 0).map { String(cString: $0) }
    }

    /// pages holding any of `words`, last read in `from..<to`, best first
    func search(anyOf words: [String], from: Date, to: Date, limit: Int) -> [PageTextHit] {
        let terms = words.flatMap { $0.components(separatedBy: CharacterSet.alphanumerics.inverted) }.filter { $0.count > 1 }
        guard let db = open(), !terms.isEmpty else { return [] }
        var statement: OpaquePointer?
        let sql = """
            SELECT url, title, visited, snippet(pages, 2, '', '', '…', 14)
            FROM pages WHERE pages MATCH ?1 AND CAST(visited AS REAL) >= ?2 AND CAST(visited AS REAL) < ?3
            ORDER BY bm25(pages, 0.0, 8.0, 1.0, 0.0)
            LIMIT ?4;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, terms.map { "\"\($0)\" *" }.joined(separator: " OR "))
        sqlite3_bind_double(statement, 2, max(from.timeIntervalSince1970, 0))
        sqlite3_bind_double(statement, 3, min(to.timeIntervalSince1970, 1e12))
        sqlite3_bind_int(statement, 4, Int32(limit))
        return hits(statement)
    }

    /// whether a page's text only waits to be erased
    private func isOwed(_ url: URL, visited: Date) -> Bool {
        owedURLs.contains(url.absoluteString) || owedTimes.contains { $0.contains(visited) }
    }

    private func hits(_ statement: OpaquePointer?) -> [PageTextHit] {
        var hits: [PageTextHit] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 0),
                let url = URL(string: String(cString: raw))
            else { continue }
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            let visited = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
            guard !isOwed(url, visited: visited) else { continue }
            let snippet = sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? ""
            hits.append(
                PageTextHit(
                    url: url, title: title.isEmpty ? (url.host() ?? url.absoluteString) : title,
                    visited: visited,
                    snippet: snippet.replacingOccurrences(of: "\n", with: " ")))
        }
        return hits
    }

    /// from the per-page size table: counting `pages` itself reads every page's text
    func count() -> Int {
        guard open() != nil else { return 0 }
        return integer("SELECT count(*) FROM pages_docsize;")
    }

    /// bytes on disk, database plus write-ahead log
    func sizeOnDisk() -> Int {
        let files = [fileURL, URL(fileURLWithPath: fileURL.path + "-wal")]
        return files.reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    // MARK: - Clearing

    /// let go of the database, before its profile's files are deleted
    func close() {
        closeDatabase()
        retry?.cancel()
        dropOwed()
        saveOwed()
        Self.owing.withLock { $0[ObjectIdentifier(self)] = nil }
    }

    private func dropOwed() { (owedURLs, owedTimes, owesScrub, saved) = ([], [], false, nil) }

    /// keeps what is owed for the next launch, or drops the record once nothing is
    private func saveOwed() {
        guard isOwing else { return UserDefaults.standard.removeObject(forKey: savedKey) }
        var record = saved ?? OwedRecord()
        if owedURLs.count > OwedRecord.limit {
            record.times.append(.distantPast..<owedSince)
        } else {
            record.pages.formUnion(owedURLs.map(record.mark))
        }
        record.times += owedTimes
        UserDefaults.standard.set(try? JSONEncoder().encode(record), forKey: savedKey)
    }

    /// at launch: erases what an earlier run still owed
    func eraseSaved() {
        if isOwing { settle() }
    }

    private func closeDatabase() {
        if let db { sqlite3_close_v2(db) }
        db = nil
        isOpen = false
    }

    // a clear leaves no text behind: secure_delete zeroes freed pages, 'optimize' merges
    // away a deleted page's terms, which FTS5 otherwise keeps, and the checkpoint empties the log
    @discardableResult
    func clear() -> Bool {
        guard clear(since: .distantPast) else { return false }
        exec("VACUUM;")
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
        return true
    }

    /// drops the rows for `urls`; no text of one stays in the index or its log. false when some may still be on
    /// disk, tried again until it isn't
    @discardableResult
    func forget(_ urls: [URL]) -> Bool {
        owedURLs.formUnion(urls.map(\.absoluteString))
        owedSince = Date()
        return settle()
    }

    private var isOwing: Bool { !owedURLs.isEmpty || !owedTimes.isEmpty || owesScrub || saved != nil }

    /// erases everything owed, or tries again later. a damaged file goes whole
    @discardableResult
    private func settle() -> Bool {
        saveOwed()
        forgetOwed()
        // over a copy: an erase that opens the file adds what `saved` owed
        let erased = owedTimes.filter(erase)
        owedTimes.removeAll(where: erased.contains)
        if isDamaged, isOwing, removeFiles() { dropOwed() }
        saveOwed()
        let isOwing = isOwing
        Self.owing.withLock { $0[ObjectIdentifier(self)] = isOwing ? self : nil }
        guard isOwing else { return true }
        if retry == nil {
            retry = Task {
                try? await Task.sleep(for: .seconds(30))
                retry = nil
                if !Task.isCancelled { settle() }
            }
        }
        return false
    }

    /// tries every owed erase again for a quit, waited on for at most 2 s
    nonisolated static func settleNow() {
        let indexes = owing.withLock { Array($0.values) }
        guard !indexes.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for index in indexes { await index.settle() }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private var hasFile: Bool { isOpen || FileManager.default.fileExists(atPath: fileURL.path) }

    private func forgetOwed() {
        guard hasFile else {
            dropOwed()
            return
        }
        guard !owedURLs.isEmpty || owesScrub || saved != nil, !Self.clearFails, let db = open(), exec("BEGIN;") else { return }
        let before = sqlite3_total_changes(db)
        let ok = owedURLs.allSatisfy {
            run("DELETE FROM pages WHERE rowid = (SELECT id FROM urls WHERE url = ?1);", $0) && run("DELETE FROM urls WHERE url = ?1;", $0)
        } && exec("COMMIT;")
        guard ok else {
            exec("ROLLBACK;")
            return
        }
        owedURLs = []
        if sqlite3_total_changes(db) > before { owesScrub = true }
        if owesScrub { owesScrub = !exec("INSERT INTO pages(pages) VALUES('optimize'); PRAGMA wal_checkpoint(TRUNCATE);") }
    }

    /// a self-test's stand-in for a full disk: every erase fails while it's set
    nonisolated(unsafe) static var clearFails = false
    #if ARTEMIS_LAB
        /// how many of the next opens fail
        nonisolated(unsafe) static var openFailures = 0
    #endif

    /// drops everything indexed since `date`; false when some of it may still be on disk, tried again until it isn't
    func clear(since date: Date) -> Bool {
        let times = date..<max(date, Date())
        owedTimes.append(times)
        saveOwed()
        // by value: opening the file may have added what `saved` owed after it
        if erase(date ..< .distantFuture), let index = owedTimes.firstIndex(of: times) { owedTimes.remove(at: index) }
        return settle()
    }

    /// for `.distantPast` a database that can't run the delete is removed instead
    private func erase(_ times: Range<Date>) -> Bool {
        guard hasFile else { return true }
        guard !Self.clearFails else { return false }
        if open() != nil, exec(
            """
            DELETE FROM pages WHERE CAST(visited AS REAL) >= \(times.lowerBound.timeIntervalSince1970)
                AND CAST(visited AS REAL) < \(times.upperBound.timeIntervalSince1970);
            DELETE FROM urls WHERE id NOT IN (SELECT id FROM pages_docsize);
            INSERT INTO pages(pages) VALUES('optimize');
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
        { return true }
        return times.lowerBound == .distantPast && removeFiles()
    }

    private func removeFiles() -> Bool {
        closeDatabase()
        let files = ["", "-wal", "-shm"].map { fileURL.path + $0 }
        for file in files { try? FileManager.default.removeItem(atPath: file) }
        return !files.contains(where: FileManager.default.fileExists)
    }

    // MARK: - Helpers

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, Self.transient)
    }

    /// one statement, its `?N` parameters bound in order
    @discardableResult
    private func run(_ sql: String, _ values: String...) -> Bool {
        guard let db else { return false }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return failed() }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { bind(statement, Int32(index + 1), value) }
        return sqlite3_step(statement) == SQLITE_DONE || failed()
    }

    /// the first column of a one-row query, or 0
    private func integer(_ sql: String) -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    /// each word of two or more alphanumerics quoted, the last as a prefix; raw input
    /// would be FTS5 syntax, where a stray quote or `NEAR` is an error
    private nonisolated static func ftsQuery(for input: String) -> String? {
        let words = input
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 }
        guard !words.isEmpty else { return nil }
        return words.enumerated()
            .map { index, word in
                let quoted = "\"\(word)\""
                return index == words.count - 1 ? quoted + " *" : quoted
            }
            .joined(separator: " ")
    }
}
