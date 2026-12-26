// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import SQLite3

extension SelfTest {
    /// a Zephium data folder in its own shapes: a session snapshot of three profiles (one incognito) with spaces wearing
    /// symbols, emoji, hues and a theme, Essentials, nested folders, a split, a closed tab and spaces of a gone profile;
    /// each profile's database with history, bookmarks and things left behind; each profile's cookie store
    static func testZephiumImport(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "zephiumimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let support = home.appending(path: "Library/Application Support/app.zephium")
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        func sql(_ name: String, _ statements: String) {
            var db: OpaquePointer?
            if sqlite3_open(support.appending(path: name).path, &db) == SQLITE_OK { sqlite3_exec(db, statements, nil, nil, nil) }
            sqlite3_close(db)
        }
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

        let personal = "01HZX3K9Q4T7V2B8N6M5C1D0EF", work = "01HZX3K9Q4T7V2B8N6M5C1D0EG"
        let hidden = "01HZX3K9Q4T7V2B8N6M5C1D0EH", gone = "01HZX3K9Q4T7V2B8N6M5C1D0EJ"
        var serial = 0
        func ulid() -> String {
            serial += 1
            return "01J0000000000000000000" + String(format: "%04d", serial)
        }
        let homeID = ulid(), funID = ulid(), workID = ulid(), orphanID = ulid(), secretID = ulid()
        func tab(_ host: String) -> [String: Any] { ["Tab": ["url": "https://\(host)/", "title": host, "zoom": 1.0, "last_active_ms": 1_700_000_000_000]] }
        func item(_ id: String, parent: String? = nil, _ placement: [String: Any], _ kind: [String: Any]) -> [String: Any] {
            ["id": id, "parent": parent ?? NSNull(), "placement": placement, "kind": kind]
        }
        func section(_ space: String, _ name: String) -> [String: Any] { ["Space": ["space": space, "section": name]] }
        func essentials(_ space: String) -> [String: Any] { ["Favorites": ["space": space]] }
        let faves = ulid(), docs = ulid(), inner = ulid()
        let snapshot: [String: Any] = [
            "profiles": [
                ["id": personal, "name": "Personal", "kind": "Default"], ["id": work, "name": "Work", "kind": "Named"],
                ["id": hidden, "name": "Private", "kind": "Incognito"], ["id": personal, "name": "Again", "kind": "Named"],
            ],
            "spaces": [
                ["id": workID, "profile": work, "name": "Work", "look": ["icon": ["symbol": 1], "color": 1]],
                ["id": homeID, "profile": personal, "name": "Home", "look": ["icon": ["symbol": 2], "color": 5]],
                ["id": funID, "profile": personal, "name": "Fun", "look": ["icon": ["emoji": "🎮"], "theme": ["preset": "dusk"]]],
                ["id": orphanID, "profile": gone, "name": "Orphan"], ["id": secretID, "profile": hidden, "name": "Secret"],
                ["id": homeID, "profile": personal, "name": "Home again"],
            ],
            "items": [
                item(ulid(), essentials(homeID), tab("f1.example")),
                item(faves, essentials(homeID), ["Folder": ["name": "Faves"]]),
                item(ulid(), parent: faves, essentials(homeID), tab("f2.example")),
                item(ulid(), parent: faves, essentials(homeID), tab("f1.example")),
                item(ulid(), section(homeID, "Pinned"), tab("p1.example")),
                item(docs, section(homeID, "Pinned"), ["Folder": ["name": "Docs"]]),
                item(ulid(), parent: docs, section(homeID, "Pinned"), tab("d1.example")),
                item(inner, parent: docs, section(homeID, "Pinned"), ["Folder": ["name": ""]]),
                item(ulid(), parent: inner, section(homeID, "Pinned"), tab("d2.example")),
                item(ulid(), section(homeID, "Today"), tab("t1.example")),
                item(ulid(), section(homeID, "Today"), ["BrowserTab": ["page": "Settings"]]),
                ["id": ulid(), "kind": tab("broken.example")],
                item(ulid(), section(funID, "Today"), tab("t3.example")),
                item(ulid(), essentials(funID), tab("f3.example")),
                item(ulid(), section(workID, "Today"), tab("w1.example")),
                item(ulid(), essentials(workID), tab("wf.example")),
                item(ulid(), section(orphanID, "Today"), tab("o1.example")),
                item(ulid(), section(secretID, "Today"), tab("s1.example")),
            ],
            "active_space": homeID, "active_item": NSNull(), "splits": ["Split": ["axis": "Row"]],
            "recently_closed": [
                ["profile": personal, "space": homeID, "url": "https://rc.example/", "title": "RC", "zoom": 1.0, "session_id": ulid(),
                 "closed_at_ms": 1_700_000_000_000]
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: snapshot)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        sql(
            "meta.sqlite",
            "CREATE TABLE profiles (id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, position INTEGER NOT NULL) STRICT;"
                + "CREATE TABLE session_snapshot (id INTEGER PRIMARY KEY CHECK (id = 1), schema_version INTEGER NOT NULL, data TEXT NOT NULL) STRICT;"
                + "INSERT INTO session_snapshot VALUES (1, 2, \(quoted(data)));"
                + "CREATE TABLE profile_blocker_sites (profile_id TEXT PRIMARY KEY, revision INTEGER NOT NULL, payload TEXT NOT NULL) STRICT;"
                + "INSERT INTO profile_blocker_sites VALUES ('\(personal)', 1, '{\"version\":1,\"revision\":1,\"next_hide_id\":1,\"paused\":[\"Ads.example\"],"
                + "\"hides\":[{\"id\":1,\"site\":\"news.example\",\"selector\":\".promo\",\"label\":\"\",\"enabled\":true}]}');"
                + "INSERT INTO profiles VALUES ('\(personal)','Personal','default',0),('\(work)','Work','named',1);")
        let history = "CREATE TABLE history (id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL, title TEXT NOT NULL, visited_at INTEGER NOT NULL) STRICT;"
        sql(
            "profile-\(personal).sqlite",
            history + "INSERT INTO history(url, title, visited_at) VALUES ('https://h1.example/','H1',1700000100),('https://h2.example/','H2',1700000200),"
                + "('https://h1.example/','H1 again',1700000300);"
                + "CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES bookmarks(id) ON DELETE CASCADE, position INTEGER NOT NULL,"
                + " title TEXT NOT NULL, url TEXT, added_at INTEGER NOT NULL) STRICT;"
                + "INSERT INTO bookmarks VALUES (2,NULL,1,'Stuff',NULL,0),(1,NULL,0,'B1','https://b1.example/',0),(3,2,0,'','https://b2.example/',0),"
                + "(5,2,1,'','https://b4.example/',0),(4,2,1,'','https://b3.example/',0);"
                + "CREATE TABLE user_resources (id TEXT PRIMARY KEY, kind TEXT NOT NULL) STRICT; INSERT INTO user_resources VALUES ('\(ulid())','note'),('\(ulid())','object');"
                + "CREATE TABLE userscripts (id TEXT PRIMARY KEY) STRICT;")
        sql(
            "profile-\(work).sqlite",
            history + "INSERT INTO history(url, title, visited_at) VALUES ('https://wh.example/','WH',1700000400);"
                + "CREATE TABLE page_permission_grants (id TEXT PRIMARY KEY, origin TEXT NOT NULL, kind TEXT NOT NULL, decision TEXT NOT NULL) STRICT;"
                + "INSERT INTO page_permission_grants VALUES ('\(ulid())','https://cam.example','camera','allow'),"
                + "('\(ulid())','https://cam.example','clipboard_read','deny'),('\(ulid())','https://mic.example','microphone','deny'),"
                + "('\(ulid())','https://geo.example','geolocation','ask');")
        let manifestFile = support.appending(path: "webext/ext-1/manifest.json")
        try? files.createDirectory(at: manifestFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: manifestFile)
        let stores = ["018FFA39-A6E4-D1F6-25A2-A6A1581681CF", "018FFA39-A6E4-D1F6-25A2-A6A1581681D0"]
        for store in stores {
            let jar = home.appending(path: "Library/WebKit/app.zephium/WebsiteDataStore/\(store)/Cookies/Cookies.binarycookies")
            try? files.createDirectory(at: jar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data().write(to: jar)
        }

        let manifest = ImportManifest(
            browser: "Zephium",
            truth: .writerCode(link: "github.com/zephium-browser/Zephium crates/zephium-store/src/hub/session.rs, migrations.rs (MPL-2.0)"),
            profiles: [
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Home", pinned: "p1.example [Docs d1.example [Folder d2.example]]", today: "t1.example"),
                        .init(name: "Fun", today: "t3.example"),
                    ],
                    favourites: ["f1.example", "f2.example", "f3.example"], bookmarks: "[Bookmarks b1.example [Stuff b2.example b3.example b4.example]]",
                    history: ["h1.example 2", "h2.example 1"], cookies: [], permissions: [],
                    notImported: [
                        "spaces' themes", "each space's own Essentials (they come as one set of favourites)", "split views (their pages come as tabs)",
                        "hidden page elements", "notes and tasks", "objects and media from Work", "extensions",
                    ]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", today: "w1.example")], favourites: ["wf.example"], history: ["wh.example 1"],
                    cookies: [], permissions: ["https://cam.example camera true", "https://mic.example microphone false"], notImported: ["clipboard permissions"]),
            ],
            order: ["Work", "Home", "Fun"])

        guard let found = ZephiumImport.detect(home: home).first else {
            record("zephium import: a Zephium data folder is found", false, "nothing detected")
            return
        }
        let read = found.profiles.flatMap(\.spaces)
        let jars = found.profiles.map { $0.cookies.map { source -> String in if case .binary(let url) = source { url.pathComponents.dropLast(2).last ?? "?" } else { "?" } } }
        record("zephium import: each profile's cookies come from the WebKit store its ULID names", jars == stores.map { [$0] }, "\(jars)")
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "zephium import: incognito, gone-profile and repeated spaces stay behind",
            found.spaceOrder.compactMap { names[$0] } == manifest.order && found.profiles.map(\.name) == ["Personal", "Work"],
            "\(found.spaceOrder.compactMap { names[$0] }) \(found.profiles.map(\.name))")
        let home0 = read.first { $0.name == "Home" }, fun = read.first { $0.name == "Fun" }, work0 = read.first { $0.name == "Work" }
        let near = { (a: RGBA?, hex: String) in
            guard let a, let b = RGBA(hex: hex) else { return false }
            return abs(a.r - b.r) < 0.01 && abs(a.g - b.g) < 0.01 && abs(a.b - b.b) < 0.01
        }
        record(
            "zephium import: a space keeps its symbol or emoji and its hue; hue 0 wears none",
            home0?.icon == "house" && work0?.icon == "briefcase" && fun?.icon == "🎮" && near(home0?.colors.first, "ED756E")
                && near(work0?.colors.first, "5EACEB") && fun?.colors.isEmpty == true,
            "\(String(describing: home0?.icon)) \(String(describing: home0?.colors)) \(String(describing: fun?.colors))")
        let archive = found.profiles[0].archive.map { "\($0.spaceName) \($0.url) \(Int($0.archivedAt.timeIntervalSince1970))" }
        record(
            "zephium import: a closed tab comes as archived, the blocker's paused sites as unblocked, a row without a place is counted",
            archive == ["Home https://rc.example/ 1700000000"] && found.profiles[0].unblocked == ["ads.example"]
                && found.profiles[0].unreadable == ["1 of its tabs"] && found.profiles[1].unblocked.isEmpty,
            "\(archive) \(found.profiles[0].unblocked) \(found.profiles[0].unreadable)")

        let bare = home.appending(path: "bare")
        try? files.createDirectory(at: bare.appending(path: "Library/Application Support/app.zephium"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        if sqlite3_open(bare.appending(path: "Library/Application Support/app.zephium/meta.sqlite").path, &db) == SQLITE_OK {
            sqlite3_exec(db, "CREATE TABLE profiles (id TEXT PRIMARY KEY, name TEXT, kind TEXT, position INTEGER); INSERT INTO profiles VALUES ('\(personal)','Personal','default',0);", nil, nil, nil)
        }
        sqlite3_close(db)
        let lone = ZephiumImport.detect(home: bare).first?.profiles
        record(
            "zephium import: with no session saved yet, the profile list still gives the profiles and the sheet says what wouldn't read",
            lone?.map(\.name) == ["Personal"] && lone?.first?.unreadable == ["spaces and open tabs"], "\(String(describing: lone?.map { ($0.name, $0.unreadable) }))")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: found, manager: manager, taking: [.spaces, .favourites, .bookmarks, .history, .permissions])
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "zephium import: the default profile lands in Default and Work in a new profile",
            owners == ["Default", "Default", "Work"] && landed.profiles.map(\.name) == ["Work"], "\(owners), \(landed.profiles.map(\.name))")
        // no undo bracket: deleteProfile clears undo, so a trailing enable would throw
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
