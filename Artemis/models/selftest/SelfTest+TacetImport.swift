// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import SQLite3

extension SelfTest {
    /// a Tacet data folder written with its own Codable shapes: spaces open in a window, saved, empty and on a gone
    /// profile, loose windows of two profiles, pins with a home, a tab group, a split, shared bookmarks and history,
    /// each profile's cookies; compared with the hand-written manifest
    static func testTacetImport(manager: TabManager) async {
        struct TabSnapshot: Codable {
            var url: URL?
            var title: String
            var pinned = false
            var state: Data? = nil
            var group: UUID? = nil
            var lastActive: Date? = Date(timeIntervalSince1970: 1_700_000_000)
            var home: URL? = nil
        }
        struct TabGroup: Codable {
            var id = UUID()
            var name: String
            var collapsed = false
            var color = 0
            var site: String? = nil
        }
        struct WindowSnapshot: Codable {
            var tabs: [TabSnapshot]
            var selected = 0
            var groups: [TabGroup]? = nil
            var profile: UUID? = nil
            var split: Int? = nil
            var space: UUID? = nil
        }
        struct Space: Codable {
            var id = UUID()
            var name: String
            var symbol = "square.stack"
            var color = 0
            var note = ""
            var profile: UUID? = nil
            var saved: WindowSnapshot? = nil
        }
        struct Bookmark: Codable {
            var id = UUID()
            var title: String
            var url: URL
            var added = Date(timeIntervalSince1970: 1_700_000_000)
        }
        struct SavedProfile: Codable {
            var id = UUID()
            var name: String
            var color = 0
        }

        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "tacetimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let support = home.appending(path: "Library/Application Support/Lumen")
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        func put(_ data: Data?, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (data ?? Data()).write(to: url)
        }
        func plist<T: Encodable>(_ value: T) -> Data? {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try? encoder.encode(value)
        }
        func tab(_ host: String, pinned: Bool = false, home: String? = nil, group: UUID? = nil) -> TabSnapshot {
            TabSnapshot(url: URL(string: "https://\(host)/"), title: host, pinned: pinned, group: group, home: home.flatMap { URL(string: "https://\($0)/") })
        }

        let work = SavedProfile(name: "Work", color: 2), gone = UUID()
        let reading = TabGroup(name: "Reading", collapsed: true)
        let homeSpace = Space(
            name: "Home", symbol: "house", color: 3, note: "pick up here", saved: WindowSnapshot(tabs: [tab("stale.example")]))
        let readSpace = Space(
            name: "Read", color: -1, saved: WindowSnapshot(tabs: [tab("rp.example", pinned: true), tab("r1.example")], split: 1))
        let workSpace = Space(name: "Work", symbol: "briefcase", color: 9, profile: work.id)
        let emptySpace = Space(name: "Empty")
        let ghostSpace = Space(name: "Ghost", profile: gone, saved: WindowSnapshot(tabs: [tab("gh.example")]))
        put(plist([homeSpace, readSpace, workSpace, emptySpace, ghostSpace, homeSpace]), "Library/Application Support/Lumen/spaces.plist")
        let windows = [
            WindowSnapshot(
                tabs: [
                    tab("p1.example", pinned: true, home: "p1-home.example"), tab("p2.example", pinned: true, home: "p2.example"), tab("t1.example"),
                    tab("g1.example", group: reading.id), tab("t2.example"), tab("g2.example", group: reading.id),
                    TabSnapshot(url: nil, title: "New Tab"), tab("o1.example", group: UUID()),
                ], groups: [reading], space: homeSpace.id),
            WindowSnapshot(tabs: [tab("lp.example", pinned: true), tab("l1.example")]),
            WindowSnapshot(tabs: [tab("w1.example")], profile: work.id, space: workSpace.id),
            WindowSnapshot(tabs: [tab("wl.example")], profile: work.id, space: homeSpace.id),
            WindowSnapshot(tabs: [tab("l2.example")], space: homeSpace.id),
            WindowSnapshot(tabs: [tab("rp.example", pinned: true), tab("rw.example")], profile: gone, split: 1, space: readSpace.id),
            WindowSnapshot(tabs: [tab("gw.example")], profile: gone, space: ghostSpace.id),
        ]
        put(plist(windows), "Library/Application Support/Lumen/session.plist")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let marks = (try? encoder.encode([Bookmark(title: "B1", url: URL(string: "https://b1.example/")!), Bookmark(title: "", url: URL(string: "https://b2.example/")!)]))
            .flatMap { String(data: $0, encoding: .utf8) }.map { $0.dropLast() + ",{\"title\":\"no address\"}]" }
        put(marks.map { Data($0.utf8) }, "Library/Application Support/Lumen/bookmarks.json")
        put(
            Data(
                """
                [{"id":"\(UUID().uuidString)","name":"Later","color":0,"date":1700000000,"tabs":[{"url":"https://sg.example/","title":"SG"},{"title":"no address"}]},
                 {"id":"\(UUID().uuidString)","name":"","color":1,"date":1700000000,"tabs":[{"title":"no address"}]}]
                """.utf8), "Library/Application Support/Lumen/savedGroups.json")
        put(
            Data("[{\"id\":\"\(UUID().uuidString)\",\"title\":\"RL\",\"site\":\"rl.example\",\"url\":\"https://rl.example/\",\"saved\":1700000000}]".utf8),
            "Library/Application Support/Lumen/Reading List/index.json")
        put(Data("[{\"url\":\"https://hl.example/\",\"title\":\"HL\"}]".utf8), "Library/Application Support/Lumen/highlights.json")
        let prefs: [String: Any] = [
            "lumen.profiles": (try? JSONEncoder().encode([work, work])) ?? Data(),
            "lumen.shortcuts": Data("[{\"id\":\"\(UUID().uuidString)\",\"keyword\":\"dd\",\"name\":\"Duck\",\"template\":\"https://duck.example/?q=%s\"}]".utf8),
            "lumen.allowlist": Data("[\"Ads.example\"]".utf8),
            "lumen.openingRules": Data("[{\"pattern\":\"mail.example\"}]".utf8),
        ]
        put(
            try? PropertyListSerialization.data(fromPropertyList: prefs, format: .binary, options: 0),
            "Library/Preferences/com.lumen.browser.plist")
        var db: OpaquePointer?
        if sqlite3_open(support.appending(path: "history.sqlite").path, &db) == SQLITE_OK {
            sqlite3_exec(
                db,
                "CREATE TABLE visits (id TEXT PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL, date REAL NOT NULL, visits INTEGER NOT NULL, "
                    + "typed INTEGER NOT NULL DEFAULT 0); INSERT INTO visits VALUES ('\(UUID().uuidString)','https://h1.example/','H1',1700000100,3,1),"
                    + "('\(UUID().uuidString)','https://h2.example/','H2',1700000200,1,0);", nil, nil, nil)
        }
        sqlite3_close(db)
        put(nil, "Library/HTTPStorages/com.lumen.browser.binarycookies")
        put(nil, "Library/WebKit/com.lumen.browser/WebsiteDataStore/\(work.id.uuidString)/Cookies/Cookies.binarycookies")

        let manifest = ImportManifest(
            browser: "Tacet", truth: .writerCode(link: "github.com/scadavide55/Tacet Sources/Core/Storage.swift, Spaces.swift (GPL-3.0)"),
            profiles: [
                .init(
                    name: "Tacet",
                    spaces: [
                        .init(name: "Home", pinned: "p1-home.example p2.example", today: "t1.example [Reading g1.example g2.example] t2.example o1.example"),
                        .init(name: "Read", pinned: "rp.example", today: "rw.example"), .init(name: "Empty"),
                        .init(name: "Main", pinned: "lp.example", today: "l1.example l2.example gw.example"),
                    ],
                    favourites: [], bookmarks: "[Bookmarks b1.example b2.example] [Reading List rl.example]", history: ["h2.example 1", "h1.example 3"],
                    cookies: [], searches: ["dd https://duck.example/?q=%s"],
                    notImported: ["spaces' notes", "split views (their pages come as tabs)", "opening rules", "highlights"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", today: "w1.example"), .init(name: "Main", today: "wl.example")], favourites: [],
                    history: [], cookies: [], notImported: []),
            ],
            order: ["Home", "Read", "Work", "Empty", "Main", "Main"])

        guard let found = TacetImport.detect(home: home).first else {
            record("tacet import: a Tacet data folder is found", false, "nothing detected")
            return
        }
        let read = found.profiles.flatMap(\.spaces)
        let jars = found.profiles.map { $0.cookies.map { source -> String in if case .binary(let url) = source { url.pathComponents.dropLast(2).last ?? "?" } else { "?" } } }
        record("tacet import: each profile's cookies come only from its own jar", jars == [["Library"], [work.id.uuidString]], "\(jars)")
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "tacet import: the reader gives Tacet's space order, loose windows last", found.spaceOrder.compactMap { names[$0] } == manifest.order,
            "\(found.spaceOrder.compactMap { names[$0] })")
        let paint = { (name: String) in read.first { $0.name == name }?.colors.first }
        let near = { (a: RGBA?, hex: String) in
            guard let a, let b = RGBA(hex: hex) else { return false }
            return abs(a.r - b.r) < 0.01 && abs(a.g - b.g) < 0.01 && abs(a.b - b.b) < 0.01
        }
        record(
            "tacet import: a space wears its colour from Tacet's eight, wrapping either way, and keeps its symbol",
            near(paint("Home"), "FF9500") && near(paint("Read"), "8E8E93") && near(paint("Work"), "AF52DE")
                && read.first { $0.name == "Home" }?.icon == "house",
            "\(String(describing: paint("Home"))) \(String(describing: paint("Read"))) \(String(describing: paint("Work")))")
        record(
            "tacet import: a pin keeps the page it is on and goes home to where it was pinned",
            read.first { $0.name == "Home" }?.pinned.first
                == .tab(ImportedTab(url: "https://p1.example/", title: "p1.example", home: "https://p1-home.example/")),
            "\(String(describing: read.first?.pinned.first))")
        record(
            "tacet import: rows without an address are passed over and counted once per kind, and only the first profile offers passwords",
            found.profiles[0].unreadable == ["1 of its bookmarks", "2 of its saved tab groups"] && found.profiles.map { $0.logins == nil } == [false, true],
            "\(found.profiles[0].unreadable)")
        let archive = found.profiles[0].archive.map { "\($0.spaceName) \($0.url)" }
        record(
            "tacet import: saved tab groups come as archived tabs, and the ad blocker's allowlist as unblocked sites",
            archive == ["Later https://sg.example/"] && found.profiles[0].unblocked == ["ads.example"], "\(archive) \(found.profiles[0].unblocked)")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: found, manager: manager, taking: [.spaces, .bookmarks, .history, .searches])
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "tacet import: the main profile lands in Default and Work in a new profile; a deleted profile's space stays behind",
            owners == ["Default", "Default", "Default", "Default", "Work", "Work"] && landed.profiles.map(\.name) == ["Work"],
            "\(owners), \(landed.profiles.map(\.name))")
        // no undo bracket: deleteProfile clears undo, so a trailing enable would throw
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
