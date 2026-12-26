// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Compression
import Foundation
import SQLite3

/// a temporary home to write a browser's data folder into
struct LabHome {
    let home = FileManager.default.temporaryDirectory.appending(path: "labhome-\(UUID().uuidString)")
    func remove() { try? FileManager.default.removeItem(at: home) }
    func url(_ path: String) -> URL {
        let url = home.appending(path: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }
    func put(_ text: String, _ path: String) { try? Data(text.utf8).write(to: url(path)) }
    /// Mozilla's mozLz4 framing: magic, little-endian decoded size, one raw LZ4 block
    func lz4(_ text: String, _ path: String) {
        let source = [UInt8](text.utf8)
        var encoded = [UInt8](repeating: 0, count: source.count + 1024)
        let n = compression_encode_buffer(&encoded, encoded.count, source, source.count, nil, COMPRESSION_LZ4_RAW)
        var out = Data("mozLz40\0".utf8)
        withUnsafeBytes(of: UInt32(source.count).littleEndian) { out.append(contentsOf: $0) }
        try? (out + encoded[0..<n]).write(to: url(path))
    }
    func sql(_ path: String, _ statements: String) {
        var db: OpaquePointer?
        guard sqlite3_open(url(path).path, &db) == SQLITE_OK else { return }
        sqlite3_exec(db, statements, nil, nil, nil)
        sqlite3_close(db)
    }
}

extension SelfTest {
    /// a Firefox data folder written from mozilla-central's own schemas: two profiles, four public containers (one holding
    /// only cookies, one only expired ones) and a private one, a first-party-isolated permission, permissions with a keyless attribute, pinned tabs, a tab group, a private window, nested bookmarks with a tag, a separator
    /// and keywords, history, cookies per jar, permissions per container, and the kinds Artemis has no place for
    static func testFirefoxAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Firefox"
        let main = "\(root)/Profiles/m1.default-release", second = "\(root)/Profiles/s2.second"
        let now = Int64(Date().timeIntervalSince1970)
        let us = now * 1_000_000, later = (now + 86_400 * 30) * 1000, gone = (now - 86_400) * 1000

        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Install4F96D1932A9F858E]
            Default=Profiles/m1.default-release
            Locked=1

            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/m1.default-release
            Default=1

            [Profile1]
            Name=Second
            IsRelative=1
            Path=Profiles/s2.second

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // toolkit/components/contextualidentity/ContextualIdentityService.sys.mjs
        lab.put(
            """
            {"version":5,"lastUserContextId":6,"identities":[
             {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal","accessKey":""},
             {"userContextId":2,"public":true,"icon":"cart","color":"pink","l10nId":"user-context-shopping","accessKey":""},
             {"userContextId":3,"public":true,"icon":"dollar","color":"green","l10nId":"user-context-banking","accessKey":""},
             {"userContextId":4,"public":true,"icon":"tree","color":"turquoise","name":"Travel","accessKey":""},
             {"userContextId":5,"public":false,"icon":"","color":"","name":"userContextIdInternal.thumbnail","accessKey":""},
             {"userContextId":6,"public":true,"icon":"fingerprint","color":"purple","name":"Private","accessKey":""}]}
            """, "\(main)/containers.json")
        // browser/components/sessionstore/SessionStore.sys.mjs; tab groups from tabbrowser/content/tabgroup.js
        func tab(_ host: String, pinned: Bool = false, group: String? = nil, container: Int = 0) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":\#(container)"#
                + (group.map { #","groupId":"\#($0)""# } ?? "") + "}"
        }
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tab("a.example", pinned: true)),\(tab("b.example", group: "g1")),\(tab("c.example", group: "g1")),
               \(tab("d.example")),\(tab("p1.example", container: 1)),\(tab("w1.example", container: 2)),\(tab("fp.example", container: 6))],
              "groups":[{"id":"g1","name":"Reading","color":"blue","collapsed":false}],"selected":2,"_closedTabs":[]},
             {"tabs":[\(tab("e.example"))],"selected":1,"_closedTabs":[]},
             {"tabs":[\(tab("x.example"))],"isPrivate":true,"selected":1}],
             "_closedWindows":[],"savedGroups":[],"session":{"lastUpdate":\(now * 1000)},"global":{},
             "cookies":[{"host":"s.example","value":"1","path":"/","name":"sess","secure":true,"httponly":false,
               "originAttributes":{"userContextId":0,"privateBrowsingId":0,"firstPartyDomain":"","partitionKey":""}}]}
            """, "\(main)/sessionstore.jsonlz4")
        lab.lz4(
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("s2.example"))],"selected":1}],"_closedWindows":[]}"#,
            "\(second)/sessionstore.jsonlz4")
        // toolkit/components/places/nsPlacesTables.h; root guids from Bookmarks.sys.mjs
        let placesSchema = """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, rev_host LONGVARCHAR,
              visit_count INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0 NOT NULL, typed INTEGER DEFAULT 0 NOT NULL,
              frecency INTEGER DEFAULT -1 NOT NULL, last_visit_date INTEGER, guid TEXT, foreign_count INTEGER DEFAULT 0 NOT NULL,
              url_hash INTEGER DEFAULT 0 NOT NULL, description TEXT, preview_image_url TEXT, site_name TEXT, origin_id INTEGER,
              recalc_frecency INTEGER NOT NULL DEFAULT 0, alt_frecency INTEGER, recalc_alt_frecency INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, from_visit INTEGER, place_id INTEGER, visit_date INTEGER,
              visit_type INTEGER, session INTEGER, source INTEGER DEFAULT 0 NOT NULL, triggeringPlaceId INTEGER);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER,
              position INTEGER, title LONGVARCHAR, keyword_id INTEGER, folder_type TEXT, dateAdded INTEGER, lastModified INTEGER,
              guid TEXT, syncStatus INTEGER NOT NULL DEFAULT 0, syncChangeCounter INTEGER NOT NULL DEFAULT 1);
            CREATE TABLE moz_keywords (id INTEGER PRIMARY KEY AUTOINCREMENT, keyword TEXT UNIQUE, place_id INTEGER, post_data TEXT);
            CREATE TABLE moz_anno_attributes (id INTEGER PRIMARY KEY, name VARCHAR(32) UNIQUE NOT NULL);
            CREATE TABLE moz_annos (id INTEGER PRIMARY KEY, place_id INTEGER NOT NULL, anno_attribute_id INTEGER,
              content LONGVARCHAR, flags INTEGER DEFAULT 0, expiration INTEGER DEFAULT 0, type INTEGER DEFAULT 0,
              dateAdded INTEGER DEFAULT 0, lastModified INTEGER DEFAULT 0);
            INSERT INTO moz_bookmarks (id, type, parent, position, title, guid) VALUES
              (1, 2, 0, 0, '', 'root________'), (2, 2, 1, 0, 'menu', 'menu________'), (3, 2, 1, 1, 'toolbar', 'toolbar_____'),
              (4, 2, 1, 2, 'tags', 'tags________'), (5, 2, 1, 3, 'unfiled', 'unfiled_____'), (6, 2, 1, 4, 'mobile', 'mobile______');
            """
        lab.sql(
            "\(main)/places.sqlite",
            placesSchema + """
                INSERT INTO moz_places (id, url, title, visit_count, hidden, last_visit_date, guid) VALUES
                  (1, 'https://bm1.example/', 'BM1', 0, 0, NULL, 'p1'), (2, 'https://bm2.example/', 'BM2', 0, 0, NULL, 'p2'),
                  (3, 'https://bm3.example/', 'BM3', 0, 0, NULL, 'p3'), (4, 'https://bm4.example/', 'BM4', 0, 0, NULL, 'p4'),
                  (5, 'https://bm5.example/', 'BM5', 0, 0, NULL, 'p5'),
                  (6, 'https://wiki.example/w?search=%s', 'Wiki', 0, 0, NULL, 'p6'),
                  (7, 'https://post.example/find', 'Post', 0, 0, NULL, 'p7'),
                  (8, 'https://h1.example/', 'H1', 3, 0, \(us - 1_000_000), 'p8'),
                  (9, 'https://h2.example/', 'H2', 1, 0, \(us - 60_000_000), 'p9'),
                  (10, 'https://redirect.example/', 'R', 1, 1, \(us - 2_000_000), 'pa'),
                  (11, 'https://dl.example/file.zip', 'file.zip', 1, 0, \(us - 120_000_000), 'pb');
                INSERT INTO moz_historyvisits (from_visit, place_id, visit_date, visit_type) VALUES
                  (0, 8, \(us - 3_000_000), 2), (0, 8, \(us - 2_000_000), 1), (0, 8, \(us - 1_000_000), 1),
                  (0, 9, \(us - 60_000_000), 1), (0, 10, \(us - 2_000_000), 5), (0, 11, \(us - 120_000_000), 7);
                INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, keyword_id, dateAdded, lastModified, guid) VALUES
                  (10, 1, 1, 3, 0, 'BM1', NULL, \(us), \(us), 'b1'), (11, 2, NULL, 3, 1, 'Stuff', NULL, \(us), \(us), 'f1'),
                  (12, 1, 2, 11, 0, 'BM2', NULL, \(us), \(us), 'b2'), (13, 3, NULL, 11, 1, '', NULL, \(us), \(us), 's1'),
                  (14, 2, NULL, 11, 2, 'Deep', NULL, \(us), \(us), 'f2'), (15, 1, 3, 14, 0, 'BM3', NULL, \(us), \(us), 'b3'),
                  (16, 1, 4, 2, 0, 'BM4', NULL, \(us), \(us), 'b4'), (17, 1, 5, 5, 0, 'BM5', NULL, \(us), \(us), 'b5'),
                  (18, 2, NULL, 4, 0, 'news', NULL, \(us), \(us), 't1'), (19, 1, 1, 18, 0, NULL, NULL, \(us), \(us), 't2'),
                  (20, 1, 6, 5, 1, 'Wiki', NULL, \(us), \(us), 'b6'), (21, 1, 7, 5, 2, 'Post', NULL, \(us), \(us), 'b7');
                INSERT INTO moz_keywords (keyword, place_id, post_data) VALUES ('w', 6, NULL), ('p', 7, 'q=%s');
                INSERT INTO moz_anno_attributes VALUES (1, 'downloads/destinationFileURI'), (2, 'downloads/metaData');
                INSERT INTO moz_annos (place_id, anno_attribute_id, content, dateAdded, lastModified) VALUES
                  (11, 1, 'file:///tmp/file.zip', \(us), \(us)),
                  (11, 2, '{"state":1,"endTime":\(now * 1000),"fileSize":10}', \(us), \(us));
                """)
        lab.sql("\(second)/places.sqlite", placesSchema)
        // netwerk/cookie/CookiePersistentStorage.cpp: schema 16, expiry in milliseconds
        let cookieSchema = """
            PRAGMA user_version = 16;
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            """
        lab.sql(
            "\(main)/cookies.sqlite",
            cookieSchema + """
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
                  isHttpOnly, sameSite) VALUES
                  ('', 'sid', '1', '.a.example', '/', \(later), \(us), \(us), 1, 1, 1),
                  ('', 'old', '1', '.a.example', '/', \((now - 60) * 1000), \(us), \(us), 0, 0, 0),
                  ('^userContextId=1', 'pc', '1', '.p1.example', '/', \(later), \(us), \(us), 1, 0, 0),
                  ('^userContextId=2', 'wc', '1', '.w1.example', '/', \(later), \(us), \(us), 1, 0, 0),
                  ('^userContextId=3', 'bc', '1', '.bank.example', '/', \(later), \(us), \(us), 1, 1, 2),
                  ('^userContextId=4', 'tc', '1', '.t.example', '/', \(gone), \(us), \(us), 1, 0, 0);
                """)
        lab.sql(
            "\(second)/cookies.sqlite",
            cookieSchema + """
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
                  isHttpOnly, sameSite) VALUES ('', 'sc', '1', '.s2.example', '/', \(later), \(us), \(us), 1, 0, 0);
                """)
        // extensions/permissions/PermissionManager.cpp: 1 allow, 2 deny; expireType 0 never, 1 session
        lab.sql(
            "\(main)/permissions.sqlite",
            """
            CREATE TABLE moz_perms (id INTEGER PRIMARY KEY, origin TEXT, type TEXT, permission INTEGER, expireType INTEGER,
              expireTime INTEGER, modificationTime INTEGER);
            INSERT INTO moz_perms (origin, type, permission, expireType, expireTime, modificationTime) VALUES
              ('https://cam.example', 'camera', 1, 0, 0, \(now * 1000)),
              ('https://note.example', 'desktop-notification', 2, 0, 0, \(now * 1000)),
              ('https://geo.example', 'geo', 1, 1, 0, \(now * 1000)),
              ('https://w1.example^userContextId=2', 'camera', 1, 0, 0, \(now * 1000)),
              ('https://fpi.example^firstPartyDomain=fpi.example', 'microphone', 2, 0, 0, \(now * 1000)),
              ('https://pop.example', 'popup', 1, 0, 0, \(now * 1000)),
              ('https://auto.example', 'autoplay-media', 1, 0, 0, \(now * 1000)),
              ('https://keep.example', 'cookie', 1, 0, 0, \(now * 1000)),
              ('https://bad.example^=', 'camera', 1, 0, 0, \(now * 1000)),
              ('https://bad.example^userContextId=2&=1', 'camera', 1, 0, 0, \(now * 1000));
            """)
        // toolkit/components/search/SearchSettings.sys.mjs
        lab.lz4(
            """
            {"version":12,"engines":[
             {"id":"duck","_name":"Duck","_loadPath":"[user]","_metaData":{"alias":"d","order":1},
              "_urls":[{"template":"https://duck.example/","params":[{"name":"q","value":"{searchTerms}"}],"rels":[]}]},
             {"id":"plain","_name":"Plain","_metaData":{"order":2},"_urls":[{"template":"https://plain.example/?q={searchTerms}"}]}],
             "metaData":{"defaultEngineId":"duck"}}
            """, "\(main)/search.json.mozlz4")
        // toolkit/mozapps/extensions/internal/XPIDatabase.sys.mjs
        lab.put(
            """
            {"schemaVersion":36,"addons":[
             {"id":"uBlock0@raymondhill.net","type":"extension","location":"app-profile","active":true,"visible":true,
              "defaultLocale":{"name":"uBlock Origin"},"sourceURI":"https://addons.mozilla.org/firefox/downloads/file/1/ublock.xpi"},
             {"id":"formautofill@mozilla.org","type":"extension","location":"app-builtin","active":true,"visible":true,
              "defaultLocale":{"name":"Form Autofill"}}]}
            """, "\(main)/extensions.json")
        // toolkit/components/contentprefs/ContentPrefService2.sys.mjs
        lab.sql(
            "\(main)/content-prefs.sqlite",
            """
            CREATE TABLE groups (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE settings (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE prefs (id INTEGER PRIMARY KEY, groupID INTEGER REFERENCES groups(id),
              settingID INTEGER NOT NULL REFERENCES settings(id), value BLOB, timestamp INTEGER NOT NULL DEFAULT 0);
            INSERT INTO groups VALUES (1, 'zoom.example');
            INSERT INTO settings VALUES (1, 'browser.content.full-zoom');
            INSERT INTO prefs (groupID, settingID, value, timestamp) VALUES (1, 1, 1.5, \(now));
            """)
        // toolkit/components/satchel/FormHistory.sys.mjs
        lab.sql(
            "\(main)/formhistory.sqlite",
            """
            CREATE TABLE moz_formhistory (id INTEGER PRIMARY KEY, fieldname TEXT NOT NULL, value TEXT NOT NULL,
              timesUsed INTEGER, firstUsed INTEGER, lastUsed INTEGER, guid TEXT);
            INSERT INTO moz_formhistory (fieldname, value, timesUsed, firstUsed, lastUsed, guid) VALUES
              ('email', 'lab@example.com', 2, \(us), \(us), 'fh1');
            """)
        // toolkit/components/formautofill/FormAutofillStorageBase.sys.mjs; card numbers sealed by OSKeyStore
        lab.put(
            """
            {"version":1,"addresses":[],"creditCards":[{"guid":"c1","version":3,"cc-name":"Lab Card","cc-number-encrypted":"sealed",
             "cc-exp-month":1,"cc-exp-year":2031,"cc-type":"visa","timeCreated":\(now * 1000),"timesUsed":0}]}
            """, "\(main)/autofill-profiles.json")

        let stays = [
            "bookmark tags", "keyword searches that post a form", "extensions", "zoom levels per site", "form history",
            "saved cards", "the downloads list", "pop-up exceptions", "autoplay exceptions", "cookie exceptions",
        ]
        let manifest = ImportManifest(
            browser: "Firefox",
            truth: .writerCode(link: "searchfox.org/mozilla-central (MPL-2.0): nsPlacesTables.h, SessionStore.sys.mjs, CookiePersistentStorage.cpp"),
            profiles: [
                .init(
                    name: "default-release",
                    spaces: [.init(name: "default-release", pinned: "a.example", today: "[Reading* b.example c.example] d.example e.example")],
                    favourites: [],
                    bookmarks: "[Bookmarks Toolbar bm1.example [Stuff bm2.example [Deep bm3.example]]] [Bookmarks Menu bm4.example] "
                        + "[Other Bookmarks bm5.example wiki.example post.example]",
                    history: ["h1.example 3", "h2.example 1", "dl.example 1"],
                    cookies: ["a.example sid=1", "s.example sess=1"],
                    searches: ["d https://duck.example/?q=%s", "w https://wiki.example/w?search=%s"],
                    permissions: ["https://cam.example camera true", "https://fpi.example microphone false", "https://note.example notifications false"],
                    notImported: stays),
                .init(name: "Personal", spaces: [.init(name: "Personal", today: "p1.example")], favourites: [], cookies: ["p1.example pc=1"], permissions: []),
                .init(
                    name: "Shopping", spaces: [.init(name: "Shopping", today: "w1.example")], favourites: [], cookies: ["w1.example wc=1"],
                    permissions: ["https://w1.example camera true"]),
                .init(name: "Banking", spaces: [], favourites: [], cookies: ["bank.example bc=1"], permissions: []),
                .init(name: "Private", spaces: [.init(name: "Private", today: "fp.example")], favourites: [], cookies: [], permissions: []),
                .init(
                    name: "Second", spaces: [.init(name: "Second", today: "s2.example")], favourites: [], bookmarks: "", history: [],
                    cookies: ["s2.example sc=1"], searches: [], permissions: [], notImported: []),
            ],
            order: ["default-release", "Personal", "Shopping", "Private", "Second"])

        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Firefox" }) else {
            record("firefox audit: a Firefox data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(
            manifest, browser: browser, manager: manager,
            taking: [.spaces, .bookmarks, .history, .cookies, .searches, .permissions])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }

    /// containers.json as Firefox 162.0.1 wrote it: the four defaults carry no name; their id says which they are
    static func testFirefoxCurrentAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Firefox", main = "\(root)/Profiles/c1.default-release"
        let now = Int64(Date().timeIntervalSince1970)
        let us = now * 1_000_000, later = (now + 86_400 * 30) * 1000
        lab.put("[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/c1.default-release\nDefault=1\n", "\(root)/profiles.ini")
        lab.put(
            #"{"version":9,"lastUserContextId":5,"identities":[{"userContextId":1,"public":true,"icon":"fingerprint","color":"blue"},"#
                + #"{"userContextId":2,"public":true,"icon":"briefcase","color":"orange"},{"userContextId":3,"public":true,"icon":"dollar","color":"green"},"#
                + #"{"userContextId":4,"public":true,"icon":"cart","color":"pink"},"#
                + #"{"userContextId":5,"public":false,"icon":"","color":"","name":"userContextIdInternal.thumbnail"}],"siteAssociations":{}}"#,
            "\(main)/containers.json")
        func tab(_ host: String, pinned: Bool = false, container: Int = 0) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":\#(container)}"#
        }
        lab.lz4(
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("ff.example", pinned: true)),\#(tab("p.example", container: 1)),"#
                + #"\#(tab("w.example", container: 2))],"selected":1}],"_closedWindows":[]}"#,
            "\(main)/sessionstore.jsonlz4")
        lab.sql(
            "\(main)/cookies.sqlite",
            """
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure, isHttpOnly, sameSite)
              VALUES ('^userContextId=3', 'bc', '1', '.b.example', '/', \(later), \(us), \(us), 1, 0, 0),
              ('^userContextId=4', 'sc', '1', '.s.example', '/', \(later), \(us), \(us), 1, 0, 0);
            """)
        let manifest = ImportManifest(
            browser: "Firefox",
            truth: .writerCode(
                link: "github.com/mozilla-firefox/firefox@ac8fd43f (MPL-2.0): application-services fxcontainers defaults.rs default_label, "
                    + "format/migrations.rs migrate_7_to_8; file as Firefox 162.0.1 wrote it"),
            profiles: [
                .init(name: "default-release", spaces: [.init(name: "default-release", pinned: "ff.example")], favourites: [], cookies: [], permissions: []),
                .init(name: "Personal", spaces: [.init(name: "Personal", today: "p.example")], favourites: [], cookies: [], permissions: []),
                .init(name: "Work", spaces: [.init(name: "Work", today: "w.example")], favourites: [], cookies: [], permissions: []),
                .init(name: "Banking", spaces: [], favourites: [], cookies: ["b.example bc=1"], permissions: []),
                .init(name: "Shopping", spaces: [], favourites: [], cookies: ["s.example sc=1"], permissions: []),
            ],
            order: ["default-release", "Personal", "Work"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Firefox" }) else {
            record("firefox current audit: a Firefox data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
