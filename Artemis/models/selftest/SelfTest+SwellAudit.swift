// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Swell profile written from its Rust core's store: two identities, one shared by two spaces, pinned and today
    /// trees with a folder, favourites per identity, and cookies only in the identities' user contexts
    static func testSwellAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970)
        let root = "Library/Application Support/Swell"
        let main = "\(root)/Profiles/s1.default"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default
            IsRelative=1
            Path=Profiles/s1.default
            Default=1

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // core/core-store/src/store.rs MIGRATIONS 1-4; kind and icon are serde's externally tagged JSON (entities.rs)
        func node(_ id: String, _ parent: String?, _ position: Int, _ kind: String) -> String {
            "('\(id)', \(parent.map { "'\($0)'" } ?? "NULL"), \(position), \(now * 1000), \(now * 1000), 'd1', '\(kind)')"
        }
        func tab(_ host: String, named: String? = nil) -> String {
            #"{"Tab":{"url":"https://\#(host)/","title":"\#(host)","custom_title":\#(named.map { "\"\($0)\"" } ?? "null"),"#
                + #""icon":null,"last_active_at":\#(now * 1000),"muted":false}}"#
        }
        let folder = { (title: String) in #"{"Folder":{"title":"\#(title)","collapsed":false}}"# }
        let nodes = [
            node("p1", nil, 0, #"{"Root":{"Pinned":"s1"}}"#), node("t1", nil, 0, #"{"Root":{"Today":"s1"}}"#),
            node("p2", nil, 0, #"{"Root":{"Pinned":"s2"}}"#), node("t2", nil, 0, #"{"Root":{"Today":"s2"}}"#),
            node("p3", nil, 0, #"{"Root":{"Pinned":"s3"}}"#), node("t3", nil, 0, #"{"Root":{"Today":"s3"}}"#),
            node("f1", nil, 0, #"{"Root":{"Favorites":"i1"}}"#), node("f2", nil, 0, #"{"Root":{"Favorites":"i2"}}"#),
            node("n1", "p1", 1, folder("Docs")), node("n2", "p1", 0, tab("pin.example", named: "My pin")),
            node("n3", "n1", 0, tab("d1.example")), node("n4", "n1", 1, tab("d2.example")),
            node("n5", "t1", 0, tab("today.example")), node("n6", "t2", 0, tab("read.example")),
            node("n7", "f1", 0, tab("fav.example")), node("n8", "f1", 1, folder("More")), node("n9", "n8", 0, tab("fav2.example")),
            node("n10", "p3", 0, tab("wpin.example")), node("n11", "t3", 0, tab("work.example")),
        ]
        lab.sql(
            "\(main)/swell/sidebar.db",
            """
            CREATE TABLE identities (id TEXT PRIMARY KEY, name TEXT NOT NULL, gecko_user_context_id INTEGER NOT NULL UNIQUE,
              profile_dir_key TEXT NOT NULL);
            CREATE TABLE spaces (id TEXT PRIMARY KEY, title TEXT NOT NULL, icon TEXT NOT NULL, identity_id TEXT NOT NULL REFERENCES identities(id),
              pinned_root TEXT NOT NULL, today_root TEXT NOT NULL, position INTEGER NOT NULL);
            CREATE TABLE nodes (id TEXT PRIMARY KEY, parent_id TEXT REFERENCES nodes(id) ON DELETE CASCADE, position INTEGER NOT NULL,
              created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, updated_by_device TEXT NOT NULL, kind TEXT NOT NULL);
            CREATE INDEX nodes_by_parent ON nodes(parent_id, position);
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE site_zoom (identity_id TEXT NOT NULL REFERENCES identities(id) ON DELETE CASCADE, host TEXT NOT NULL,
              factor REAL NOT NULL, PRIMARY KEY (identity_id, host));
            ALTER TABLE spaces ADD COLUMN tint TEXT;
            ALTER TABLE spaces ADD COLUMN pinned_collapsed INTEGER NOT NULL DEFAULT 0;
            PRAGMA user_version = 4;
            INSERT INTO identities VALUES ('i1', 'Personal', 1, 'identity-i1'), ('i2', 'Work', 2, 'identity-i2');
            INSERT INTO spaces (id, title, icon, identity_id, pinned_root, today_root, position, tint) VALUES
              ('s3', 'Work', '{"Symbol":"suitcase"}', 'i2', 'p3', 't3', 2, NULL),
              ('s1', 'Personal', '{"Emoji":"🏠"}', 'i1', 'p1', 't1', 0, '#ff8800'),
              ('s2', 'Reading', '{"Symbol":"book"}', 'i1', 'p2', 't2', 1, NULL);
            INSERT INTO nodes VALUES \(nodes.joined(separator: ",\n  "));
            """)
        // netwerk/cookie/CookiePersistentStorage.cpp; Swell keeps web content out of context 0 (docs/ARCHITECTURE.md)
        let later = (now + 86_400 * 30) * 1000
        lab.sql(
            "\(main)/cookies.sqlite",
            """
            PRAGMA user_version = 16;
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
              isHttpOnly, sameSite) VALUES
              ('^userContextId=1', 'pc', '1', '.p.example', '/', \(later), 0, 0, 1, 0, 0),
              ('^userContextId=2', 'wc', '1', '.w.example', '/', \(later), 0, 0, 1, 0, 0);
            """)

        let manifest = ImportManifest(
            browser: "Swell",
            truth: .writerCode(
                link: "github.com/ivantacca/swell@cc3e9134 (MPL-2.0): core/core-store/src/store.rs, core/core-model/src/entities.rs"),
            profiles: [
                .init(name: "default", spaces: [], favourites: [], cookies: [], notImported: ["saved passwords"]),
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Personal", pinned: "pin.example [Docs* d1.example d2.example]", today: "today.example"),
                        .init(name: "Reading", today: "read.example"),
                    ], favourites: ["fav.example", "fav2.example"], cookies: ["p.example pc=1"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", pinned: "wpin.example", today: "work.example")], favourites: [],
                    cookies: ["w.example wc=1"]),
            ],
            order: ["Personal", "Reading", "Work"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name.hasPrefix("Swell") }) else {
            record("swell audit: a Swell data folder is found", false, "nothing detected")
            return
        }
        record(
            "swell audit: Swell is named as its app", browser.name == "Swell" && browser.bundleID == "dev.swell.browser",
            "\(browser.name) \(browser.bundleID)")
        let personal = browser.profiles.first { $0.name == "Personal" }?.spaces.first
        let pin = personal?.pinned.first.flatMap { if case .tab(let tab) = $0 { tab.name } else { nil } }
        let tint = personal?.colors.first
        record(
            "swell audit: a space keeps its emoji, tint and the tab names given",
            personal?.icon == "🏠" && pin == "My pin" && tint.map { abs($0.r - 1) < 0.01 && abs($0.g - 0x88 / 255.0) < 0.01 } == true,
            "\(personal?.icon ?? "nil") \(pin ?? "nil") \(tint.map { "\($0)" } ?? "nil")")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
