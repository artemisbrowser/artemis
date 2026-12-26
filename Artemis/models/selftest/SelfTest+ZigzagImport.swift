// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import SQLite3

extension SelfTest {
    /// a Zigzag data folder from its file format: a second profile (listed twice), the hidden AI apps profile's space and
    /// favourite, a space on a profile that is gone, nested, ranked, looping and live folders, a pinned split, tab
    /// groups across two windows, each profile's favourites, history and cookies; compared with the hand-written manifest
    static func testZigzagImport(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "zigzagimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let support = "Library/Application Support/Zigzag"
        func put(_ text: String, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        func visits(_ path: String, _ rows: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { return }
            sqlite3_exec(
                db,
                "CREATE TABLE visits (url TEXT PRIMARY KEY, host TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', "
                    + "visit_count INTEGER NOT NULL DEFAULT 1, last_visit REAL NOT NULL); INSERT INTO visits VALUES \(rows);", nil, nil, nil)
            sqlite3_close(db)
        }
        let work = "77777777-7777-4777-8777-777777777777", agents = "99999999-9999-4999-8999-999999999999", group = "60000000-0000-4000-8000-000000000001"
        var ids: [String: String] = [:]
        func id(_ name: String) -> String {
            if let known = ids[name] { return known }
            ids[name] = UUID().uuidString
            return ids[name]!
        }
        func page(_ host: String) -> String { "{\"id\":\"\(id(host))\",\"url\":\"https://\(host)/\",\"title\":\"\(host)\"}" }
        func folder(_ name: String, _ pages: [String], parent: String? = nil, open: Bool = true, rank: Double? = nil, posts: [String]? = nil) -> String {
            let items = (posts ?? []).map { "{\"key\":\"\($0)\",\"url\":\"https://\($0)/\",\"title\":\"\($0)\",\"bookmarkID\":\"\(id($0))\"}" }
            return "{\"id\":\"\(id(name))\",\"name\":\"\(name)\",\"isOpen\":\(open),\"bookmarkIDs\":[\(pages.map { "\"\(id($0))\"" }.joined(separator: ","))]"
                + (parent.map { ",\"parentID\":\"\(id($0))\"" } ?? "") + (rank.map { ",\"rank\":\($0)" } ?? "")
                + (posts == nil ? "" : ",\"live\":{\"source\":{\"feed\":{\"url\":\"https://news.example/feed\"}},\"items\":[\(items.joined(separator: ","))]}")
                + "}"
        }
        func tab(_ host: String, named: String? = nil, group: String? = nil, url: Bool = true) -> String {
            "{\"id\":\"\(UUID().uuidString)\"" + (url ? ",\"url\":\"https://\(host)/\"" : "") + ",\"title\":\"\(host)\",\"lastActivated\":787000000,"
                + "\"createdAt\":787000000" + (named.map { ",\"customTitle\":\"\($0)\"" } ?? "") + (group.map { ",\"groupID\":\"\($0)\"" } ?? "") + "}"
        }
        func window(_ spaces: [(String, [String])], groups: String = "") -> String {
            "{\"frame\":[0,0,800,600],\"sidebarVisible\":true,\"sidebarWidth\":240,\"currentSpaceID\":\"\(id(spaces[0].0))\",\"bookmarkTabs\":[],"
                + "\"spaces\":[\(spaces.map { "{\"spaceID\":\"\(id($0.0))\",\"tabs\":[\($0.1.joined(separator: ","))]}" }.joined(separator: ","))]"
                + (groups.isEmpty ? "" : ",\"tabGroups\":[\(groups)]") + "}"
        }
        let pages = ["p0.example", "p1.example", "p2.example", "p3.example", "post.example", "p4.example", "p5.example", "l1.example", "l2.example", "r1.example"]
        let folders = [
            folder("Docs", ["p2.example"]), folder("Deep", ["p3.example"], parent: "Docs", open: false),
            folder("News", ["post.example", "p4.example"], posts: ["post.example"]), folder("Ranked", ["r1.example"], rank: 5.5),
            folder("Loop1", ["l1.example"], parent: "Loop2"), folder("Loop2", ["l2.example"], parent: "Loop1"), "{\"id\":5}",
        ]
        put(
            """
            {"version":1,"searchEngine":"google","spaces":[
              {"id":"\(id("Home"))","name":"Home","color":"sky","paletteColor":"coral","tint":0,"icon":"house",
               "bookmarks":[\((pages.map(page) + [page("p1.example"), "{\"id\":\"\(UUID().uuidString)\"}"]).joined(separator: ","))],
               "folders":[\(folders.joined(separator: ","))],
               "pinnedSplits":[{"left":"\(id("p0.example"))","right":"\(id("p1.example"))","ratio":0.5,"vertical":false}]},
              {"id":"\(id("Work"))","name":"Work","color":"graphite","hue":0.5,"bookmarks":[\(page("w1.example"))]},
              {"id":"\(id("Orphan"))","name":"Orphan","color":"sunset","paletteColor":"nosuch","bookmarks":[]},
              {"id":"\(id("Agents"))","name":"AI Apps","color":"graphite","bookmarks":[\(page("agent.example"))]}],
             "favorites":[\(page("fav1.example")),\(page("favw.example")),\(page("favh.example"))],
             "siteRoutes":[{"id":"\(UUID().uuidString)","pattern":"mail.example"}]}
            """, "\(support)/Library.json")
        put(
            """
            {"first":{"id":"6F1E2D6A-5B0C-4C1B-9E1A-2A7B5D3C9E10"},
             "others":[{"id":"\(work)","name":"Work"},{"id":"\(work.lowercased())","name":"Work again"},
               {"id":"\(agents)","name":"Zigzag","role":"headless"}],
             "spaces":{"\(id("Work"))":"\(work)","\(id("Orphan"))":"88888888-8888-4888-8888-888888888888","\(id("Agents"))":"\(agents)"},
             "favorites":{"\(id("favw.example"))":"\(work)","\(id("favh.example"))":"\(agents)"},"deleting":[]}
            """, "\(support)/Profiles.json")
        let reading = "{\"id\":\"\(group)\",\"name\":\"Reading\",\"isOpen\":false}"
        let first = window(
            [("Home", [tab("t1.example", named: "Named"), tab("g1.example", group: group), tab("g2.example", group: group), tab("t2.example"),
                       tab("blank", url: false), tab("g3.example", group: group)]), ("Work", [tab("w2.example")])], groups: reading)
        put("{\"windows\":[\(first),\(window([("Home", [tab("t3.example")]), ("Orphan", [tab("o1.example")])]))]}", "\(support)/Session.json")
        visits("\(support)/History.sqlite", "('https://h1.example/','h1.example','H1',3,1700000100),('https://h2.example/','h2.example','H2',1,1700000200)")
        visits("\(support)/Profiles/\(work)/History.sqlite", "('https://wh.example/','wh.example','WH',2,1700000300)")
        put("", "Library/HTTPStorages/wang.zigao.zigzag.binarycookies")
        put("", "Library/WebKit/wang.zigao.zigzag/WebsiteDataStore/\(work)/Cookies/Cookies.binarycookies")

        let manifest = ImportManifest(
            browser: "Zigzag", truth: .writerCode(link: "github.com/ZigaoWang/zigzag Zigzag/App/Library.swift (Apache-2.0)"),
            profiles: [
                .init(
                    name: "Zigzag",
                    spaces: [
                        .init(
                            name: "Home",
                            pinned: "p0.example p1.example [Docs* p2.example [Deep p3.example]] [News* p4.example] [Ranked* r1.example] p5.example "
                                + "[Loop1* l1.example [Loop2* l2.example]]",
                            today: "t1.example [Reading g1.example g2.example g3.example] t2.example t3.example"),
                        .init(name: "Orphan", today: "o1.example"),
                    ],
                    favourites: ["fav1.example"], history: ["h2.example 1", "h1.example 3"], cookies: [],
                    notImported: ["live folders' posts", "split views (their pages come as tabs)", "site routes"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", pinned: "w1.example", today: "w2.example")], favourites: ["favw.example"],
                    history: ["wh.example 2"], cookies: [], notImported: []),
            ],
            order: ["Home", "Work", "Orphan"])

        guard let found = ZigzagImport.detect(home: home).first else {
            record("zigzag import: a Zigzag data folder is found", false, "nothing detected")
            return
        }
        let profiles = found.profiles
        let read = profiles.flatMap(\.spaces)
        let jars = profiles.map { $0.cookies.map { source -> String in if case .binary(let url) = source { url.pathComponents.dropLast(2).last ?? "?" } else { "?" } } }
        record("zigzag import: each profile's cookies come only from its own jar", jars == [["Library"], [work]], "\(jars)")
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "zigzag import: the reader gives Zigzag's space order", found.spaceOrder.compactMap { names[$0] } == manifest.order,
            "\(found.spaceOrder.compactMap { names[$0] })")
        let paint = { (name: String) in read.first { $0.name == name }?.colors.first }
        let near = { (a: RGBA?, hex: String) in
            guard let a, let b = RGBA(hex: hex) else { return false }
            return abs(a.r - b.r) < 0.01 && abs(a.g - b.g) < 0.01 && abs(a.b - b.b) < 0.01
        }
        record(
            "zigzag import: a space wears its own hue, else its first known palette colour's, and grey with its tint off",
            near(paint("Home"), "8E8E93") && near(paint("Work"), "4DCBCB") && near(paint("Orphan"), "CB7D4D"),
            "\(String(describing: paint("Home"))) \(String(describing: paint("Work"))) \(String(describing: paint("Orphan")))")
        record(
            "zigzag import: a renamed tab keeps its name, and a space keeps its icon",
            read.first { $0.name == "Home" }.map {
                $0.today.first == .tab(ImportedTab(url: "https://t1.example/", title: "t1.example", name: "Named")) && $0.icon == "house"
            } == true, "\(String(describing: read.first?.today.first))")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: found, manager: manager)
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "zigzag import: the first profile lands in Default, Work in a new profile, a space whose profile is gone in Default",
            owners == ["Default", "Default", "Work"] && landed.profiles.map(\.name) == ["Work"], "\(owners), \(landed.profiles.map(\.name))")
        // no undo bracket: deleteProfile clears undo, so a trailing enable would throw
        for tab in manager.core.defaultProfile.essentials where (tab.pinnedURL ?? tab.url ?? tab.pendingURL)?.host() == "fav1.example" {
            manager.removeEssential(tab)
        }
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
