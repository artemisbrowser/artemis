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
    /// importing from Chromium, Firefox, Zen and Safari profiles this test writes itself,
    /// into a throwaway profile; detection is pointed at a fixture home, never ~/Library
    static func testBrowserImport(manager: TabManager) async {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "browserimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        func put(_ data: Data, _ path: String) {
            let url = root.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        func put(_ text: String, _ path: String) { put(Data(text.utf8), path) }
        /// built with the C API; a WAL database is handed back still open, so its rows sit only in the -wal
        func database(_ path: String, _ sql: String, wal: Bool = false) -> OpaquePointer? {
            let url = root.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { return nil }
            if wal { sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil) }
            sqlite3_exec(db, sql, nil, nil, nil)
            if wal { return db }
            sqlite3_close(db)
            return nil
        }
        func mozLz4(_ text: String) -> Data {
            let source = [UInt8](text.utf8)
            var encoded = [UInt8](repeating: 0, count: source.count + 1024)
            let n = compression_encode_buffer(&encoded, encoded.count, source, source.count, nil, COMPRESSION_LZ4_RAW)
            var out = Data("mozLz40\0".utf8)
            withUnsafeBytes(of: UInt32(source.count).littleEndian) { out.append(contentsOf: $0) }
            return out + encoded[0..<n]
        }
        let t0 = 1_790_000_000.0
        let chromeTime = Int64((t0 + 11_644_473_600) * 1_000_000)
        let foxTime = Int64(t0 * 1_000_000)

        // Chrome: two named profiles, one with a corrupt Bookmarks file
        let chrome = "Library/Application Support/Google/Chrome"
        put(#"{"profile":{"info_cache":{"Default":{"name":"Work"},"Profile 1":{"name":"Home"}}}}"#, "\(chrome)/Local State")
        let chromeMarks = """
            {"roots":{"bookmark_bar":{"type":"folder","children":[
              {"type":"folder","name":"Reading","children":[
                {"type":"url","name":"Essay","url":"https://essay.example/"},
                {"type":"folder","name":"Deeper","children":[{"type":"url","name":"Paper","url":"https://paper.example/"}]}]},
              {"type":"url","name":"Bar","url":"https://chrome-bar.example/"}]},
             "other":{"type":"folder","children":[{"type":"url","name":"Other","url":"https://chrome-other.example/"}]}}}
            """
        put(chromeMarks, "\(chrome)/Default/Bookmarks")
        put("{ not json", "\(chrome)/Profile 1/Bookmarks")
        let chromeHistory = database(
            "\(chrome)/Default/History",
            """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
              typed_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES (1, 'https://often.example/', 'Often', 42, 5, \(chromeTime), 0),
              (2, 'https://hidden.example/', 'Hidden', 9, 0, \(chromeTime), 1),
              (3, 'chrome://settings/', 'Settings', 9, 0, \(chromeTime), 0),
              (4, 'https://once.example/', '', 1, 0, \(chromeTime - 86_400_000_000), 0);
            """, wal: true)
        // Brave with a corrupt Local State still has its Default profile
        put("garbage", "Library/Application Support/BraveSoftware/Brave-Browser/Local State")
        put(chromeMarks, "Library/Application Support/BraveSoftware/Brave-Browser/Default/Bookmarks")

        // Firefox whose places.sqlite isn't a database; LibreWolf with a profiles.ini that isn't one
        put("[Profile0]\nName=default\nIsRelative=1\nPath=Profiles/broken\n", "Library/Application Support/Firefox/profiles.ini")
        put("not a database", "Library/Application Support/Firefox/Profiles/broken/places.sqlite")
        put("%%% nonsense", "Library/Application Support/librewolf/profiles.ini")

        // Zen: a current profile with a session file, and an old one keeping workspaces in places.sqlite
        let zen = "Library/Application Support/zen"
        put(
            "[Profile1]\nName=Old\nIsRelative=1\nPath=Profiles/old\n\n[Profile0]\nName=Default (release)\n"
                + "IsRelative=1\nPath=Profiles/main\nDefault=1\n\n[General]\nStartWithLastProfile=1\n",
            "\(zen)/profiles.ini")
        _ = database(
            "\(zen)/Profiles/main/places.sqlite",
            """
            CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
              last_visit_date INTEGER, hidden INTEGER, typed INTEGER);
            CREATE TABLE moz_historyvisits(id INTEGER PRIMARY KEY, place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
            CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER,
              position INTEGER, title TEXT, guid TEXT);
            INSERT INTO moz_places VALUES (1, 'https://fox.example/', 'Fox', 7, \(foxTime), 0, 1),
              (2, 'https://den.example/', 'Den', 0, 0, 0, 0),
              (3, 'https://fox-menu.example/', 'Menu link', 3, \(foxTime - 60_000_000), 0, 0),
              (4, 'place:sort=8', 'Recent', 0, 0, 0, 0), (5, 'https://wiki.example/?search=%s', 'Wiki', 0, 0, 0, 0),
              (6, 'https://posted.example/', 'Posted', 0, 0, 0, 0);
            CREATE TABLE moz_keywords(id INTEGER PRIMARY KEY, keyword TEXT UNIQUE, place_id INTEGER, post_data TEXT);
            INSERT INTO moz_keywords VALUES (1, 'wk', 5, NULL), (2, 'pk', 6, 'q=%s'), (3, 'fox', 1, NULL);
            INSERT INTO moz_historyvisits VALUES (1, 1, \(foxTime), 2), (2, 1, \(foxTime - 1), 1);
            INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, 0, '', 'root________'),
              (2, 2, NULL, 1, 0, 'menu', 'menu________'), (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____'),
              (4, 2, NULL, 1, 2, 'tags', 'tags________'), (5, 2, NULL, 3, 0, 'Foxes', 'folder000001'),
              (6, 1, 1, 5, 0, 'Fox', 'bookmark0001'), (7, 2, NULL, 5, 1, 'Deeper', 'folder000002'),
              (8, 1, 2, 7, 0, 'Den', 'bookmark0002'), (9, 1, 3, 2, 0, 'Menu link', 'bookmark0003'),
              (10, 1, 4, 3, 1, 'Recent', 'bookmark0004'), (11, 1, 1, 4, 0, 'a tag', 'bookmark0005');
            """)
        let session = """
            {"spaces":[{"uuid":"{w1}","name":"Work","icon":"💼"},
                       {"uuid":"{w2}","name":"Play","icon":"chrome://browser/skin/zen-icons/selectable/star.svg",
                        "theme":{"gradientColors":[{"c":"rgb)("},{"c":"rgb(1, 2, 3)"}]}}],
             "tabs":[
               {"pinned":true,"zenWorkspace":"{w1}","zenSyncId":"t1","index":2,"entries":[
                 {"url":"https://docs.example/","title":"Docs"},{"url":"https://docs.example/page","title":"Docs page"}]},
               {"pinned":true,"zenEssential":true,"zenSyncId":"e1","index":1,"entries":[{"url":"https://mail.example/","title":"Mail"}]},
               {"pinned":false,"zenWorkspace":"{w1}","zenSyncId":"u1","index":1,"lastAccessed":1000,"entries":[{"url":"https://today.example/","title":"Today"}]},
               {"pinned":true,"zenWorkspace":"{w2}","zenSyncId":"t2","index":1,"entries":[{"url":"javascript:void(0)","title":"Bad"}]},
               {"pinned":true,"zenWorkspace":"{w2}","zenSyncId":"t3","index":1,"entries":[{"url":"https://game.example/","title":"Game"}]}],
             "folders":[],"splitViewData":[],"groups":[]}
            """
        put(mozLz4(session), "\(zen)/Profiles/main/zen-sessions.jsonlz4")
        put(
            mozLz4(
                #"{"version":12,"engines":[{"_name":"Fox Search","_loadPath":"[user]","_metaData":{"alias":"fx"},"#
                    + #""_urls":[{"params":[],"rels":[],"template":"https://fox-search.example/find?q=%s"}]},"#
                    + #"{"_name":"Param Search","_metaData":{"alias":"ps"},"_urls":[{"params":[],"rels":[],"#
                    + #""template":"https://param.example/suggest?q={searchTerms}","type":"application/x-suggestions+json"},"#
                    + #"{"params":[{"name":"q","value":"{searchTerms}"}],"rels":[],"template":"https://param.example/s"}]},"#
                    + #"{"_name":"No Keyword","_metaData":{},"#
                    + #""_urls":[{"params":[],"rels":[],"template":"https://none.example/?q={searchTerms}"}]},"#
                    + #"{"_name":"Posted","_metaData":{"alias":"po"},"_urls":[{"params":[{"name":"q","value":"{searchTerms}"}],"#
                    + #""rels":[],"template":"https://post.example/","method":"POST"}]}]}"#),
            "\(zen)/Profiles/main/search.json.mozlz4")
        put(
            #"{"version":1,"addresses":[{"guid":"a1","given-name":"Fox","additional-name":"Q","family-name":"Person","#
                + #""organization":"Den Co","street-address":"1 Den Lane\nFlat 3","address-level2":"Foxton","#
                + #""address-level1":"Foxshire","postal-code":"FX1 1DN","country":"gb","#
                + #""tel":"+441234567890","email":"fox@example.com"},"#
                + #"{"guid":"a2","deleted":true},{"guid":"a3","name":"Only Name","street-address":"2 Lane","country":"US"}],"#
                + #""creditCards":[{"guid":"c1","cc-name":"Fox Person","cc-number-encrypted":"sealed","#
                + #""cc-exp-month":4,"cc-exp-year":2031}]}"#,
            "\(zen)/Profiles/main/autofill-profiles.json")

        // a Zen profile whose session file lost its spaces, read from its newest dated backup
        let rescue = "zen-rescue"
        put(mozLz4(#"{"spaces":[],"tabs":[],"folders":[]}"#), "\(rescue)/zen-sessions.jsonlz4")
        put(mozLz4(#"{"spaces":[{"uuid":"{x}","name":"Old"}],"tabs":[]}"#), "\(rescue)/zen-sessions-backup/zen-sessions-2026-11-01-10.jsonlz4")
        put(
            mozLz4(
                #"{"spaces":[{"uuid":"{b1}","name":"Work"},{"uuid":"{b2}","name":"Play"}],"tabs":["#
                    + #"{"pinned":true,"zenWorkspace":"{b1}","zenSyncId":"p1","index":1,"entries":[{"url":"https://one.example/","title":"One"}]},"#
                    + #"{"pinned":true,"zenWorkspace":"{b2}","zenSyncId":"p2","index":1,"entries":[{"url":"https://two.example/","title":"Two"}]},"#
                    + #"{"pinned":true,"zenEssential":true,"groupId":"ef","zenSyncId":"e1","index":1,"entries":[{"url":"https://mail.example/"}]}],"#
                    + #""folders":[{"id":"ef","name":"Mail","essential":true,"pinned":true,"workspaceId":"{b1}"}],"splitViewData":[]}"#),
            "\(rescue)/zen-sessions-backup/zen-sessions-2026-12-01-10.jsonlz4")
        put(
            #"{"identities":[{"userContextId":5,"public":true,"name":"Private","icon":"fingerprint"},"#
                + #"{"userContextId":6,"public":true,"name":"Work","icon":"briefcase"}]}"#,
            "\(rescue)/containers.json")
        let rescued = GeckoSession.layout(.zen, folder: root.appending(path: rescue), name: "Zen", namespace: "lab/", theme: nil)
        let rescuedSpaces = rescued.spaces[0] ?? []
        record(
            "import flow: an empty Zen session falls back to its newest backup; essential folders stay out; a Zen container named Private stays",
            rescuedSpaces.map(\.name) == ["Work", "Play"] && rescuedSpaces.allSatisfy { $0.pinned.count == 1 }
                && rescued.favourites.values.joined().count == 1 && rescued.containers.values.map(\.name).sorted() == ["Private", "Work"],
            "\(rescuedSpaces.map { "\($0.name) \($0.pinned.count)" }) favourites \(rescued.favourites.values.joined().count) "
                + "containers \(rescued.containers.values.map(\.name))")
        _ = database(
            "\(zen)/Profiles/old/places.sqlite",
            """
            CREATE TABLE zen_workspaces(id INTEGER PRIMARY KEY, uuid TEXT, name TEXT, icon TEXT, position INTEGER);
            INSERT INTO zen_workspaces VALUES (1, '{o1}', 'Studio', '🎨', 0);
            CREATE TABLE zen_pins(id INTEGER PRIMARY KEY, uuid TEXT, title TEXT, url TEXT, workspace_uuid TEXT,
              position INTEGER, is_essential INTEGER, is_group INTEGER);
            INSERT INTO zen_pins VALUES (1, 'p1', 'Canvas', 'https://canvas.example/', '{o1}', 0, 0, 0),
              (2, 'p3', 'Chat', 'https://chat.example/?room=a|b', NULL, 2, 1, 0);
            CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
              last_visit_date INTEGER, hidden INTEGER, typed INTEGER);
            CREATE TABLE moz_historyvisits(id INTEGER PRIMARY KEY, place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
            INSERT INTO moz_places VALUES (1, 'https://old.example/', 'Old', 3, \(foxTime), 0, 0);
            """)
        _ = database(
            "\(zen)/Profiles/old/cookies.sqlite",
            """
            CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT,
              value TEXT, host TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER);
            INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, isSecure, isHttpOnly)
              VALUES ('^firstPartyDomain=news.example', 'sid', 'embedded', '.old.example', '/', \(Int(t0) + 86_400 * 3650), 1, 0),
                ('^firstPartyDomain=old.example', 'sid', 'old-zen', '.old.example', '/', \(Int(t0) + 86_400 * 3650), 1, 0),
                ('^firstPartyDomain=%28https%2Cwww.old.example%29', 'site', 'use-site', '.old.example', '/', \(Int(t0) + 86_400 * 3650), 1, 0);
            """)
        put(
            mozLz4(
                #"{"windows":[],"cookies":[{"host":"old.example","name":"live","value":"session-old","path":"/","httponly":true,"#
                    + #""sameSite":1,"originAttributes":{"userContextId":0,"partitionKey":"","#
                    + #""privateBrowsingId":0,"firstPartyDomain":""}},"#
                    + #"{"host":"old.example","name":"boxed","value":"in-box","path":"/","originAttributes":{"userContextId":2}},"#
                    + #"{"host":"old.example","name":"third","value":"partitioned","path":"/","#
                    + #""originAttributes":{"userContextId":0,"partitionKey":"(https,news.example)"}}]}"#),
            "\(zen)/Profiles/old/sessionstore.jsonlz4")

        // Safari
        func leaf(_ url: String, _ title: String) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": url, "URIDictionary": ["title": title]]
        }
        let plist: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                ["Title": "History", "WebBookmarkType": "WebBookmarkTypeProxy"],
                [
                    "Title": "BookmarksBar", "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [
                        [
                            "Title": "Recipes", "WebBookmarkType": "WebBookmarkTypeList",
                            "Children": [
                                leaf("https://soup.example/", "Soup"),
                                [
                                    "Title": "Sweet", "WebBookmarkType": "WebBookmarkTypeList",
                                    "Children": [leaf("https://cake.example/", "Cake")],
                                ],
                            ],
                        ],
                        leaf("https://safari-bar.example/", "Bar"),
                    ],
                ],
                [
                    "Title": "BookmarksMenu", "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [leaf("https://safari-menu.example/", "Menu")],
                ],
                [
                    "Title": "com.apple.ReadingList", "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [leaf("https://later.example/", "Later")],
                ],
                [
                    "Title": "Travel", "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [leaf("https://trip.example/", "Trip")],
                ],
            ],
        ]
        put(
            (try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)) ?? Data(),
            "Library/Safari/Bookmarks.plist")
        let safariTime = t0 - Date.timeIntervalBetween1970AndReferenceDate
        _ = database(
            "Library/Safari/History.db",
            """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
            CREATE TABLE history_visits(id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);
            INSERT INTO history_items VALUES (1, 'https://apple.example/', 12);
            INSERT INTO history_visits VALUES (1, 1, \(safariTime - 100), 'Old title'), (2, 1, \(safariTime), 'Apple');
            """)

        // mozLz4, both ways and refused when damaged
        let repeated = String(repeating: #"{"url":"https://example.com/","title":"hello"},"#, count: 50)
        let packed = mozLz4(repeated)
        record(
            "browser import: mozLz4 decodes a block with back-references",
            SQLiteCopy.mozLz4(packed) == Data(repeated.utf8) && packed.count < repeated.utf8.count / 4,
            "\(packed.count) of \(repeated.utf8.count) bytes")
        var oversized = packed
        oversized[11] = 0x7F
        record(
            "browser import: mozLz4 refuses a wrong magic, a truncated block and a lying size",
            SQLiteCopy.mozLz4(Data("mozLz41\0".utf8) + packed.dropFirst(8)) == nil
                && SQLiteCopy.mozLz4(packed.dropLast(6)) == nil && SQLiteCopy.mozLz4(oversized) == nil
                && SQLiteCopy.mozLz4(Data("mozLz40\0".utf8)) == nil)

        // Yab's Chromium engine is a user-data dir that belongs to Yab, not the Chromium scan
        let yabEngine = "Library/Application Support/Yab/Chromium"
        put("{}", "\(yabEngine)/Local State")
        put("{}", "\(yabEngine)/Default/Preferences")
        put(
            #"[{"url": "https://yab.example/", "title": "Yab", "last": 800000000, "count": 3, "key": "yab.example"}]"#,
            "Library/Application Support/Yab/history.json")

        // closed cleanly, a write-ahead database has no -wal or -shm beside it
        sqlite3_close(database("wal/History", "CREATE TABLE t(x); INSERT INTO t VALUES (1);", wal: true))
        for side in ["-wal", "-shm"] { try? files.removeItem(at: root.appending(path: "wal/History\(side)")) }
        try? files.createSymbolicLink(atPath: root.appending(path: "wal/Link").path, withDestinationPath: "History")
        let walRows = ["History", "Link"].map { name in
            SQLiteCopy.withDatabase(at: root.appending(path: "wal/\(name)")) { SQLiteCopy.scalar($0, "SELECT count(*) FROM t;") } ?? -1
        }
        record("browser import: a write-ahead database with no -shm reads, through a symlink too", walRows == [1, 1], "\(walRows)")

        let browsers = Importers.detect(home: root)
        func browser(_ name: String) -> ImportedBrowser? { browsers.first { $0.name == name } }
        let yab = browser("Yab")?.profiles.first
        let yabVisits = yab?.history.map(Importers.history) ?? []
        record(
            "browser import: Yab's history comes from its history.json, with no key",
            yab?.historyCount == 1 && yabVisits.first?.visitCount == 3 && browser("Yab")?.keychain.isEmpty == true,
            "\(yabVisits.count) pages")
        record(
            "browser import: finds each browser, and its profiles by Local State and profiles.ini names",
            browsers.map(\.name) == ["Chrome", "Brave", "Firefox", "Zen", "Safari", "Yab"]
                && browser("Chrome")?.profiles.map(\.name) == ["Work", "Home"]
                && browser("Zen")?.profiles.map(\.name) == ["Old", "Default (release)"],
            browsers.map { "\($0.name) \($0.profiles.map(\.name))" }.joined(separator: "; "))
        guard let chrome = browser("Chrome"), let zen = browser("Zen"), let safari = browser("Safari"),
            let zenOld = zen.profiles.first, let zenMain = zen.profiles.last, zen.profiles.count == 2
        else {
            sqlite3_close(chromeHistory)
            return
        }
        func links(_ items: [ImportedItem]) -> Int {
            items.reduce(0) { total, item in
                switch item {
                case .tab: total + 1
                case .folder(_, _, let inner): total + links(inner)
                case .split(let panes, _): total + panes.count
                }
            }
        }
        func offers(_ profile: ImportedProfile?) -> [ImportCategory] {
            guard let profile else { return [] }
            return ImportCategory.allCases.filter { ImportModel.has(profile, $0) }
        }
        let firefox = browser("Firefox")?.profiles.first
        record(
            "browser import: malformed files are refused cleanly",
            offers(chrome.profiles.last).isEmpty && offers(firefox) == [.passwords]
                && links(browser("Brave")?.profiles.first?.bookmarks ?? []) == 4,
            "Home \(offers(chrome.profiles.last)), Firefox \(offers(firefox))")
        record(
            "browser import: history still only in a write-ahead log is offered",
            offers(chrome.profiles.first) == [.bookmarks, .history],
            "\(offers(chrome.profiles.first)), \(chrome.profiles.first?.historyCount ?? -1) pages")
        record(
            "browser import: older Zen's workspaces and pins come from places.sqlite",
            zenOld.spaces.map(\.name) == ["Studio"] && zenOld.spaces.first?.icon == "🎨"
                && links(zenOld.spaces.first?.pinned ?? []) == 1
                && zenOld.favourites.map(\.url) == ["https://chat.example/?room=a|b"],
            zenOld.spaces.map { "\($0.name) \(links($0.pinned))" }.joined(separator: ", "))

        record(
            "browser import: Firefox's site searches (engines with a keyword, then bookmark keywords) and addresses come along; "
                + "POST searches, deleted addresses and cards stay out",
            zenMain.searches.map { "\($0.keyword) \($0.template)" }
                == [
                    "fx https://fox-search.example/find?q={q}", "ps https://param.example/s?q={q}",
                    "wk https://wiki.example/?search={q}",
                ]
                && zenMain.addresses.map {
                    [$0.givenName, $0.familyName, $0.street, $0.city, $0.region, $0.country, $0.phone].joined(separator: "|")
                } == ["Fox Q|Person|1 Den Lane\nFlat 3|Foxton|Foxshire|GB|+441234567890", "Only Name||2 Lane|||US|"]
                && zenMain.addresses.first?.email == "fox@example.com" && zenMain.addresses.first?.postalCode == "FX1 1DN",
            "\(zenMain.searches.map { "\($0.keyword) \($0.template)" }) \(zenMain.addresses.map { "\($0.givenName) \($0.city)" })")

        let oldJar = GeckoImport.cookies(zenOld.folder.appending(path: "cookies.sqlite"), container: 0).cookies
        record(
            "browser import: Firefox's session cookies come from its session file and stay session-only; "
                + "another container's and partitioned ones stay out",
            oldJar.first { $0.name == "live" }.map { $0.isSessionOnly && $0.value == "session-old" && $0.isHTTPOnly } == true
                && !oldJar.contains { ["in-box", "partitioned"].contains($0.value) },
            "\(oldJar.map { "\($0.name)=\($0.value) session \($0.isSessionOnly)" })")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let previous = manager.currentSpace.id
        let csv = root.appending(path: "Passwords.csv")
        try? Data(
            "name,url,username,password,note\nA,https://a.example/login,ann,pw1,\nB,https://b.example/,bob,pw2,\n".utf8
        ).write(to: csv)
        func land(
            _ pick: ImportedBrowser, into target: UUID? = nil, _ setup: (ImportModel) -> Void = { _ in }
        ) async -> ImportModel {
            let model = ImportModel(browsers: browsers)
            model.choose(pick)
            if let target { for source in pick.profiles { model.destinations[source.id] = target } }
            setup(model)
            model.run(into: manager)
            await settle(.seconds(10)) {
                if case .working = model.phase { return false }
                return true
            }
            return model
        }

        // Zen's default profile into Artemis' default, its other one into a new profile. Nothing that
        // would outlive the test lands in the default profile: no favourites, history or passwords.
        let home = manager.core.defaultProfile
        let (homeName, homeIcon) = (home.name, home.icon)
        let profilesBefore = manager.profiles.count
        let spacesBefore = Set(manager.spaces.map(\.id))
        func made() -> [Space] { manager.spaces.filter { !spacesBefore.contains($0.id) } }
        // a browser's bookmarks folder, pinned at the top of whichever space it landed in
        func mark(_ browser: String, in list: [Space]) -> (space: Space, folder: TabFolder)? {
            for space in list {
                for case .folder(let id) in space.pinnedEntries {
                    if let folder = space.folder(id), folder.name.hasPrefix("Imported bookmarks from \(browser)") {
                        return (space, folder)
                    }
                }
            }
            return nil
        }
        func roots(_ mark: (space: Space, folder: TabFolder)?) -> [TabFolder] {
            mark.map { mark in mark.folder.children.compactMap { if case .folder(let id) = $0 { mark.space.folder(id) } else { nil } } } ?? []
        }
        func hosts(_ mark: (space: Space, folder: TabFolder)?) -> [String] {
            guard let mark else { return [] }
            func walk(_ entries: [SidebarEntry]) -> [String] {
                entries.flatMap { entry -> [String] in
                    switch entry {
                    case .tab(let id): [mark.space.tabs.first { $0.id == id }?.pinnedURL?.host()].compactMap { $0 }
                    case .folder(let id): mark.space.folder(id).map { walk($0.children) } ?? []
                    }
                }
            }
            return walk(mark.folder.children)
        }
        let marksOnly = await land(zen) { $0.selection = [.bookmarks] }
        let zenMarks = mark("Zen", in: manager.spaces)
        record(
            "browser import: bookmarks alone make no profile or space, only a collapsed folder in the profile's first space",
            manager.profiles.count == profilesBefore && made().isEmpty
                && zenMarks?.folder.name == "Imported bookmarks from Zen" && zenMarks?.folder.isExpanded == false
                && zenMarks?.space === manager.spaces.first { $0.profileID == Profile.defaultID },
            "\(manager.profiles.count - profilesBefore) new profiles, \(made().map(\.name)), "
                + "\(zenMarks.map { "\($0.folder.name) in \($0.space.name)" } ?? "no folder"), \(marksOnly.phase)")
        if let zenMarks { manager.closeFolder(zenMarks.folder) }
        let routed = await land(zen) { $0.selection = [.spaces, .cookies] }
        let old = manager.profiles.first { $0.id == zenOld.id }
        let owners = Dictionary(made().map { ($0.name, $0.profileID) }, uniquingKeysWith: { first, _ in first })
        record(
            "browser import: the default source profile lands in the default profile, the other in a new one",
            routed.destinations[zenMain.id] == Profile.defaultID && routed.destinations[zenOld.id] == zenOld.id
                && owners == ["Work": Profile.defaultID, "Play": Profile.defaultID, "Studio": zenOld.id]
                && old?.name == "Old" && manager.profiles.count == profilesBefore + 1
                && home.name == homeName && home.icon == homeIcon,
            "\(owners), \(manager.profiles.count - profilesBefore) new profiles, \(routed.phase)")
        let clocks = made().flatMap(\.tabs).map(\.lastAccessed)
        record(
            "browser import: an imported tab's archive clock starts at import",
            !clocks.isEmpty && clocks.allSatisfy { $0.timeIntervalSinceNow > -600 },
            "oldest \(String(describing: clocks.min()))")
        let oldCookies = await old?.dataStore.httpCookieStore.allCookies() ?? []
        let homeCookies = await home.dataStore.httpCookieStore.allCookies()
        record(
            "browser import: a profile's cookies land in its own profile's jar",
            oldCookies.contains { $0.name == "sid" && $0.value == "old-zen" }
                && !homeCookies.contains { $0.name == "sid" && $0.domain.hasSuffix("old.example") },
            "\(oldCookies.count) in Old")
        record(
            "browser import: under first-party isolation a cookie's copy from its own site wins",
            oldCookies.filter { $0.name == "sid" }.map(\.value) == ["old-zen"]
                && oldCookies.contains { $0.name == "site" },
            "\(oldCookies.map(\.value))")
        let rerouted = await land(zen) { $0.selection = [.spaces, .cookies] }
        record(
            "browser import: importing again adds no space and no profile",
            made().count == 3 && manager.profiles.count == profilesBefore + 1
                && "\(rerouted.phase)".contains("already here"),
            "\(made().count) spaces, \(rerouted.phase)")
        let homeLogins = PasswordStore.shared.logins(in: Profile.defaultID).count
        let oldOnly = await land(zen) { model in
            model.included = [zenOld.id]
            model.selection = [.history, .passwords]
            model.passwordFile = csv
        }
        record(
            "browser import: a profile's history and its browser's password CSV land in its own profile",
            old?.history.entries.contains { $0.url.host() == "old.example" && $0.visitCount == 3 } == true
                && PasswordStore.shared.logins(in: zenOld.id).count == 2
                && PasswordStore.shared.logins(in: Profile.defaultID).count == homeLogins,
            "\(oldOnly.phase)")
        for space in made() { manager.deleteSpace(space) }
        if let old { manager.deleteProfile(old) }
        let ghost = ImportBuilder.haul(zen, into: [zenOld.id: UUID()], taking: [.spaces], names: [])
        let orphans = manager.importBrowser(ghost).spaces
        record(
            "browser import: a space bound for a profile deleted mid-import lands in the default profile",
            !orphans.isEmpty && orphans.allSatisfy { $0.profileID == Profile.defaultID }, "\(orphans.map(\.profileID))")
        for space in orphans { manager.deleteSpace(space) }

        let profile = manager.createProfile(name: "Import Self-Test", icon: "person")
        defer {
            for space in manager.spaces where space.profileID == profile.id {
                manager.deleteSpace(space)
            }
            manager.deleteProfile(profile)
            if let space = manager.spaces.first(where: { $0.id == previous }) { manager.selectSpace(space) }
        }
        func mine() -> [Space] { manager.spaces.filter { $0.profileID == profile.id } }
        func pins(_ name: String) -> [String] {
            mine().first { $0.name == name }?.pinnedTabs.compactMap { $0.pinnedURL?.host() } ?? []
        }
        func visits(_ url: String) -> HistoryEntry? { profile.history.entries.first { $0.url.absoluteString == url } }

        let shelf = manager.createSpace(
            name: "Shelf", icon: "tray", appearance: SpacePreset.all[1].appearance, profileID: profile.id)
        let chromeRun = await land(chrome, into: profile.id)
        let chromeFolder = mark("Chrome", in: mine())
        record(
            "browser import: Chrome's bookmarks become one folder of collapsed roots in the profile's space, nesting kept",
            mine().map(\.name) == ["Shelf"] && chromeFolder?.space === shelf
                && chromeFolder?.folder.name == "Imported bookmarks from Chrome"
                && roots(chromeFolder).map(\.name) == ["Bookmarks Bar", "Other Bookmarks"]
                && roots(chromeFolder).allSatisfy { !$0.isExpanded }
                && hosts(chromeFolder) == ["essay.example", "paper.example", "chrome-bar.example", "chrome-other.example"],
            "\(mine().map(\.name)), \(roots(chromeFolder).map(\.name)), \(hosts(chromeFolder)), \(chromeRun.phase)")
        let often = visits("https://often.example/")
        record(
            "browser import: history keeps visit and typed counts and the real visit time, web pages only",
            often?.visitCount == 42 && often?.typedCount == 5
                && abs((often?.lastVisited.timeIntervalSince1970 ?? 0) - t0) < 1
                && visits("https://once.example/") != nil && visits("https://hidden.example/") == nil
                && visits("chrome://settings/") == nil,
            "\(often?.visitCount ?? -1) visits, \(often?.typedCount ?? -1) typed")

        let pinsBefore = mine().reduce(0) { $0 + $1.pinnedTabs.count }
        let foldersBefore = shelf.folders.count
        let historyBefore = profile.history.entries.count
        let again = await land(chrome, into: profile.id)
        record(
            "browser import: importing again adds no space, folder, pin or history row",
            mine().count == 1 && shelf.folders.count == foldersBefore && mine().reduce(0) { $0 + $1.pinnedTabs.count } == pinsBefore
                && profile.history.entries.count == historyBefore && visits("https://often.example/")?.visitCount == 42
                && "\(again.phase)".contains("already here"),
            "\(again.phase)")
        if let bar = roots(chromeFolder).first { manager.closeFolder(bar) }
        let back = await land(chrome, into: profile.id)
        record(
            "browser import: importing again brings a closed bookmarks folder back, with the folders inside it",
            Set(hosts(chromeFolder)) == ["essay.example", "paper.example", "chrome-bar.example", "chrome-other.example"]
                && Set(roots(chromeFolder).map(\.name)) == ["Bookmarks Bar", "Other Bookmarks"] && shelf.folders.count == foldersBefore,
            "\(hosts(chromeFolder)), \(shelf.folders.count) folders, \(back.phase)")

        let zenRun = await land(zen, into: profile.id) { model in
            model.passwordFile = csv
            model.selection.insert(.passwords)
        }
        let workSpace = mine().first { $0.name == "Work" }
        record(
            "browser import: Zen workspaces become spaces with their icons, pins and today tabs",
            workSpace?.icon == "💼" && pins("Work") == ["docs.example"]
                && workSpace?.pinnedTabs.first?.pinnedURL?.path() == "/page"
                && workSpace?.tabs.contains { !$0.isPinned && ($0.url ?? $0.pendingURL)?.host() == "today.example" } == true
                && mine().first { $0.name == "Play" }?.icon == "star.fill" && pins("Play") == ["game.example"],
            mine().map { "\($0.name) \($0.icon): \(pins($0.name))" }.joined(separator: "; ") + ", \(zenRun.phase)")
        record("browser import: a Zen theme colour with its brackets reversed is skipped", mine().contains { $0.name == "Play" })
        record(
            "browser import: Zen essentials become favourites",
            Set(profile.essentials.compactMap { ($0.url ?? $0.pendingURL)?.host() }) == ["mail.example", "chat.example"])
        record(
            "browser import: Firefox bookmarks skip tags and place: queries",
            hosts(mark("Zen", in: mine())) == ["fox.example", "den.example", "fox-menu.example"]
                && roots(mark("Zen", in: mine())).map(\.name) == ["Bookmarks Toolbar", "Bookmarks Menu"]
                && mark("Zen", in: mine())?.space.name != "Shelf",
            "\(hosts(mark("Zen", in: mine()))) in \(mark("Zen", in: mine())?.space.name ?? "nothing")")
        let fox = visits("https://fox.example/")
        record(
            "browser import: Firefox history keeps its counts and times",
            fox?.visitCount == 7 && fox?.typedCount == 1 && abs((fox?.lastVisited.timeIntervalSince1970 ?? 0) - t0) < 1
                && visits("https://den.example/") == nil)
        let logins = PasswordStore.shared.logins(in: profile.id).count
        record(
            "browser import: a password CSV lands in the chosen profile",
            logins == 2, "\(logins) logins, \(zenRun.phase)")
        let mail = profile.essentials.first { $0.pinnedURL?.host() == "mail.example" }
        if let mail { await navigate(mail, to: URL(string: "https://mail.example/thread")!) }
        let zenAgain = await land(zen, into: profile.id)
        record(
            "browser import: importing Zen again while a favourite is off its home adds no second copy",
            mail?.isOffPinnedURL == true && profile.essentials.count == 2 && "\(zenAgain.phase)".contains("already here"),
            "\(profile.essentials.count) favourites, at \(mail?.url?.absoluteString ?? "nil"), \(zenAgain.phase)")

        let safariRun = await land(safari, into: profile.id)
        record(
            "browser import: Safari's favourites bar becomes favourites, its roots and Reading List folders",
            profile.essentials.contains { $0.pinnedURL?.host() == "safari-bar.example" }
                && roots(mark("Safari", in: mine())).map(\.name) == ["Favourites", "Bookmarks Menu", "Reading List", "Travel"]
                && Set(hosts(mark("Safari", in: mine()))) == [
                    "soup.example", "cake.example", "safari-bar.example", "safari-menu.example", "later.example",
                    "trip.example",
                ],
            "\(roots(mark("Safari", in: mine())).map(\.name)), \(safariRun.phase)")
        let apple = visits("https://apple.example/")
        record(
            "browser import: Safari history takes the newest visit's title and time",
            apple?.visitCount == 12 && apple?.title == "Apple"
                && abs((apple?.lastVisited.timeIntervalSince1970 ?? 0) - t0) < 1)

        let plistPath = root.appending(path: "Library/Safari/Bookmarks.plist").path
        try? files.setAttributes([.posixPermissions: 0], ofItemAtPath: plistPath)
        let blocked = SafariImport.detect(home: root).first
        try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistPath)
        record(
            "browser import: an unreadable Safari asks for Full Disk Access",
            blocked?.wall == .fullDiskAccess, "\(String(describing: blocked?.wall))")

        // the other exports people bring, each by its own header
        let store = PasswordStore.shared
        let exports = [
            "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\"\n"
                + "\"https://fox.example\",\"fern\",\"pw3\",,\"https://fox.example\",\"{x}\",\"1\"\n",
            "Title,URL,Username,Password,Notes,OTPAuth\nS,https://safari.example/,sam,pw4,,\n",
            "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\nO,https://one.example/,olive,pw5,,false,false,,\n",
            "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
                + ",,login,W,,,0,https://warden.example/,wes,pw6,\n",
        ]
        var first: [PasswordStore.ImportSummary?] = []
        for text in exports { first.append(await store.importCSV(text, into: profile.id)) }
        var repeats: [Int] = []
        for text in exports { repeats.append(await store.importCSV(text, into: profile.id)?.added ?? -1) }
        record(
            "browser import: Firefox, Safari, 1Password and Bitwarden CSVs are each read by header",
            first.allSatisfy { $0.map { $0.added + $0.skipped } == 1 },
            first.map { $0.map { "+\($0.added) skip \($0.skipped)" } ?? "refused" }.joined(separator: ", "))
        record(
            "browser import: and each imports once",
            first.map { $0?.added } == [1, 1, 1, 1] && repeats == [0, 0, 0, 0], "then \(repeats)")
        record(
            "browser import: a CSV with no url or password column is refused",
            await store.importCSV("a,b\n1,2\n", into: profile.id) == nil)
        sqlite3_close(chromeHistory)
    }
}
#endif
