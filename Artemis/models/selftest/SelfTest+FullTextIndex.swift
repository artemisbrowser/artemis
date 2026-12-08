// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// the local page-text index (SQLite FTS5), against the real index file: what breaks
    /// lies between Swift and SQLite (escaping, re-visit duplicates, ranged clears)
    static func testFullTextIndex() async {
        let index = BrowserCore.shared.defaultProfile.pageIndex
        let before = await index.count()

        let alpha = URL(string: "https://fulltext.selftest.example/alpha")!
        let beta = URL(string: "https://fulltext.selftest.example/beta")!
        await index.record(
            url: alpha, title: "Sourdough Notes",
            // invented words: the index under test is the user's own, and a real word could
            // match something they have read
            body: "The starter wants a warm quillbright and a hydration of about seventy "
                + "percent. Rye flour makes it lively; a cold kitchen makes it sulk.")
        await index.record(
            url: beta, title: "Kettle Descaling",
            body: "Zalcitrine works faster than vinegar and leaves no smell behind, "
                + "which matters if you make tea straight afterwards.")
        record("fulltext: pages go in", await index.count() == before + 2)

        var hits = await index.search("quillbright")
        record(
            "fulltext: finds a page by a word in its body",
            hits.first?.url == alpha, hits.first?.url.absoluteString ?? "no hit")
        record(
            "fulltext: the hit carries the sentence that matched",
            hits.first?.snippet.localizedCaseInsensitiveContains("quillbright") == true,
            hits.first?.snippet ?? "")

        hits = await index.search("zalcitrine vinegar")
        record("fulltext: matches on several words", hits.first?.url == beta)

        hits = await index.search("zalcitrine")
        record("fulltext: a title match ranks", hits.first?.url == beta)

        // prefix matching, so results appear while you're still typing
        hits = await index.search("quillbrig")
        record("fulltext: matches a half-typed word", hits.first?.url == alpha)

        // punctuation is FTS5 syntax; it must not become a query error
        hits = await index.search("\"rye AND (flour")
        record("fulltext: survives punctuation in the query", hits.first?.url == alpha)
        record("fulltext: an empty query finds nothing", await index.search("  ").isEmpty)

        // re-reading a page replaces its row rather than adding another
        await index.record(url: alpha, title: "Sourdough Notes", body: "Zalquill rewritten entirely.")
        let after = await index.count()
        record("fulltext: a re-visit replaces, not duplicates", after == before + 2)
        record(
            "fulltext: and the old text is gone",
            await index.search("quillbright").isEmpty)

        // a ranged clear takes the recent rows and leaves the older ones; checked by entry,
        // not count, since other tests' late index writes (1.5s) can land mid-test
        await index.clear(since: Date(timeIntervalSinceNow: -60))
        let citric = await index.search("zalcitrine")
        let rewritten = await index.search("zalquill")
        record("fulltext: a ranged clear removes recent pages",
            citric.isEmpty && rewritten.isEmpty,
            "citric=\(citric.count) rewritten=\(rewritten.count)")
        let file = BrowserCore.shared.defaultProfile.file("pagetext.sqlite")
        let bytes = [file, URL(fileURLWithPath: file.path + "-wal")]
            .compactMap { try? Data(contentsOf: $0) }
        record(
            "fulltext: and leaves none of their text in the database or its log",
            !bytes.isEmpty && !bytes.contains { $0.range(of: Data("alcitrine".utf8)) != nil })

        // a failed open must not brick later opens once the directory exists
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-fts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratchRoot) }
        let scratchFile = scratchRoot.appendingPathComponent("index.sqlite")
        let scratch = FullTextIndex(fileURL: scratchFile)
        await scratch.record(url: alpha, title: "Too Early", body: "unwritable initial attempt")
        let earlyCount = await scratch.count()
        try? FileManager.default.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
        await scratch.record(url: alpha, title: "Initial", body: "recoverytext original entry")
        let recoveredCount = await scratch.count()
        let recoveredHits = await scratch.search("recoverytext")
        record(
            "fulltext: recovers after an initial failed open",
            earlyCount == 0 && recoveredCount == 1 && !recoveredHits.isEmpty)

        // a statement failing mid-record rolls the whole page back, so pages and urls stay in step
        var rawDB: OpaquePointer?
        var rolledBack = false
        if sqlite3_open_v2(scratchFile.path, &rawDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let rawDB {
            sqlite3_exec(rawDB, "PRAGMA busy_timeout = 3000;", nil, nil, nil)
            let triggerSQL = "CREATE TRIGGER fail_urls BEFORE INSERT ON urls BEGIN SELECT RAISE(ABORT, 'selftest'); END;"
            if sqlite3_exec(rawDB, triggerSQL, nil, nil, nil) == SQLITE_OK {
                await scratch.record(url: alpha, title: "Broken", body: "brokenreplacement should rollback")
                let keptOld = !(await scratch.search("recoverytext")).isEmpty
                let droppedNew = (await scratch.search("brokenreplacement")).isEmpty
                sqlite3_exec(rawDB, "DROP TRIGGER fail_urls;", nil, nil, nil)
                await scratch.record(url: beta, title: "After", body: "postrollback write succeeds")
                let wroteAfter = !(await scratch.search("postrollback")).isEmpty
                rolledBack = keptOld && droppedNew && wroteAfter
            }
            sqlite3_close_v2(rawDB)
        }
        await scratch.close()
        record("fulltext: a mid-transaction error rolls back cleanly", rolledBack)
    }
}
#endif
