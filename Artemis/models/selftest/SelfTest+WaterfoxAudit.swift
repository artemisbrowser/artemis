// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Waterfox data folder written from BrowserWorks/Waterfox's own writers: tree tabs, two live bookmarks, a blocker
    /// exception, and a tab in the Private container that reached the file, which Gecko's PrivacyFilter normally strips
    static func testWaterfoxAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970)
        let root = "Library/Application Support/Waterfox"
        let main = "\(root)/Profiles/w1.default-release"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/w1.default-release
            Default=1

            [Profile1]
            Name=Stale
            IsRelative=1
            Path=Profiles/w2.stale

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // privatetab/PrivateTab.sys.mjs creates "Private" with the fingerprint icon and empties it at every start
        lab.put(
            """
            {"version":5,"lastUserContextId":2,"identities":[
             {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal","accessKey":""},
             {"userContextId":2,"public":true,"icon":"fingerprint","color":"purple","name":"Private","accessKey":""}]}
            """, "\(main)/containers.json")
        // SessionStore.sys.mjs; PrivateTab.sys.mjs marks its tabs isPrivate;
        // TreeTabsStore.sys.mjs writes treeTabs:tree-structure, parents as tab indices
        func tab(_ host: String, pinned: Bool = false, container: Int = 0, flagged: Bool = false) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":\#(container)"#
                + (flagged ? #","isPrivate":true}"# : "}")
        }
        let tree = #"[{"id":"t0","parent":null,"collapsed":false},{"id":"t1","parent":null,"collapsed":false},"#
            + #"{"id":"t2","parent":1,"collapsed":false},{"id":"t3","parent":null,"collapsed":false},{"id":"t4","parent":null,"collapsed":false}]"#
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tab("pin.example", pinned: true)),\(tab("a.example")),\(tab("a-child.example")),
               \(tab("priv.example", container: 2)),\(tab("p.example", container: 1)),\(tab("flagged.example", container: 2, flagged: true))],
              "selected":1,"_closedTabs":[],"extData":{"treeTabs:tree-structure":\(String(reflecting: tree))}}],
             "_closedWindows":[]}
            """, "\(main)/sessionstore.jsonlz4")
        // feeds/LiveBookmarks.sys.mjs: each feed an empty places folder, its subscription in waterfox-live-bookmarks.json
        lab.sql(
            "\(main)/places.sqlite",
            """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, rev_host LONGVARCHAR,
              visit_count INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0 NOT NULL, typed INTEGER DEFAULT 0 NOT NULL,
              frecency INTEGER DEFAULT -1 NOT NULL, last_visit_date INTEGER, guid TEXT, foreign_count INTEGER DEFAULT 0 NOT NULL);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER,
              position INTEGER, title LONGVARCHAR, keyword_id INTEGER, folder_type TEXT, dateAdded INTEGER, lastModified INTEGER,
              guid TEXT, syncStatus INTEGER NOT NULL DEFAULT 0, syncChangeCounter INTEGER NOT NULL DEFAULT 1);
            INSERT INTO moz_places (id, url, title, guid) VALUES (1, 'https://x.example/', 'X', 'px'), (2, 'https://y.example/', 'Y', 'py');
            INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES
              (1, 2, NULL, 0, 0, '', 'root________'), (2, 2, NULL, 1, 0, 'menu', 'menu________'),
              (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____'), (4, 2, NULL, 1, 2, 'tags', 'tags________'),
              (5, 2, NULL, 1, 3, 'unfiled', 'unfiled_____'), (6, 2, NULL, 1, 4, 'mobile', 'mobile______'),
              (7, 1, 1, 3, 0, 'X', 'bookmarkx001'), (8, 2, NULL, 3, 1, 'News Feed', 'feedfolder01'),
              (9, 2, NULL, 3, 2, 'Bare Feed', 'feedfolder02'), (10, 2, NULL, 3, 3, 'Mixed Feed', 'feedfolder03'),
              (11, 1, 2, 10, 0, 'Y', 'bookmarky001');
            """)
        lab.put(
            """
            {"version":1,"subscriptions":[
             {"guid":"feedfolder01","feedURL":"https://news.example/rss","title":"News Feed","siteURL":"https://news.example/"},
             {"guid":"feedfolder02","feedURL":"https://bare.example/atom","title":"Bare Feed","siteURL":null},
             {"guid":"feedfolder03","feedURL":"https://mixed.example/rss","title":"Mixed Feed","siteURL":"https://mixed.example/"}]}
            """, "\(main)/waterfox-live-bookmarks.json")
        // a subscription whose folder was deleted, which Waterfox prunes at its next start
        let stale = "\(root)/Profiles/w2.stale"
        lab.lz4(
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("pin.example", pinned: true)),\#(tab("stale.example"))],"selected":1}]}"#,
            "\(stale)/sessionstore.jsonlz4")
        lab.sql(
            "\(stale)/places.sqlite",
            """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0,
              hidden INTEGER DEFAULT 0 NOT NULL, last_visit_date INTEGER, guid TEXT);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER,
              position INTEGER, title LONGVARCHAR, guid TEXT);
            INSERT INTO moz_bookmarks (id, type, parent, position, title, guid) VALUES
              (1, 2, 0, 0, '', 'root________'), (2, 2, 1, 0, 'toolbar', 'toolbar_____');
            """)
        lab.put(
            #"{"version":1,"subscriptions":[{"guid":"gonefeed0001","feedURL":"https://gone.example/rss","title":"Gone","siteURL":null}]}"#,
            "\(stale)/waterfox-live-bookmarks.json")
        // blocker/WaterfoxBlockerService.sys.mjs reads site exceptions as moz_perms type waterfox-blocker
        lab.sql(
            "\(main)/permissions.sqlite",
            """
            CREATE TABLE moz_perms (id INTEGER PRIMARY KEY, origin TEXT, type TEXT, permission INTEGER, expireType INTEGER,
              expireTime INTEGER, modificationTime INTEGER);
            INSERT INTO moz_perms (origin, type, permission, expireType, expireTime, modificationTime)
              VALUES ('https://shop.example', 'waterfox-blocker', 1, 0, 0, \(now * 1000));
            """)

        let manifest = ImportManifest(
            browser: "Waterfox",
            truth: .writerCode(
                link: "github.com/BrowserWorks/Waterfox@86a2dcd9 (MPL-2.0): TreeTabsStore.sys.mjs, LiveBookmarks.sys.mjs, "
                    + "PrivateTab.sys.mjs, WaterfoxBlockerService.sys.mjs"),
            profiles: [
                .init(
                    name: "default-release",
                    spaces: [.init(name: "default-release", pinned: "pin.example", today: "a.example a-child.example")],
                    favourites: [], bookmarks: "[Bookmarks Toolbar x.example news.example [Mixed Feed mixed.example y.example]]",
                    notImported: ["blocker exceptions", "live bookmark feeds", "tab trees"]),
                .init(name: "Personal", spaces: [.init(name: "Personal", today: "p.example")], favourites: []),
                .init(
                    name: "Stale", spaces: [.init(name: "Stale", pinned: "pin.example", today: "stale.example")], favourites: [],
                    bookmarks: "", notImported: []),
            ],
            order: ["default-release", "Personal", "Stale"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Waterfox" }) else {
            record("waterfox audit: a Waterfox data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .bookmarks])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
