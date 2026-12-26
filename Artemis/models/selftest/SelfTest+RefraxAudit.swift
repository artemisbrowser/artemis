// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// Refrax's SwiftData store as its writer code builds it, through the audit
    static func testRefraxAudit(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "refraxaudit-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let store = home.appending(path: "Library/Application Support/website.refrax.browser/default.store")
        let now = Date().timeIntervalSinceReferenceDate
        let homeSpace = "x'11111111000040008000000000000001'", labSpace = "x'11111111000040008000000000000002'"
        let reading = "x'F0000000000040008000000000000001'", news = "x'F0000000000040008000000000000002'"
        let deep = "x'F0000000000040008000000000000003'"
        // a pinned tab has a home (ZORIGINURL) and heads its island; migration unpins a pinned group, homing its tabs ("Work");
        // a deleted space's history lands in the shared profile, a private space's never; app-wide there: bookmarks (folders by
        // ZPOSITION, links newest first, root favourites out) and site searches (`%@`, `%%`); every non-private space shares answers
        sqlite(
            store,
            """
            CREATE TABLE ZSPACE (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZNAME TEXT, ZICONNAME TEXT, ZCOLORHEX TEXT,
                ZDATASTOREMODE TEXT, ZPOSITION INTEGER, ZCREATEDAT TIMESTAMP);
            CREATE TABLE ZTABGROUP (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZSPACE INTEGER, ZPARENTGROUPID BLOB, ZNAME TEXT,
                ZPOSITION INTEGER, ZISPINNED INTEGER, ZISCOLLAPSED INTEGER, ZISARCHIVE INTEGER);
            CREATE TABLE ZTAB (Z_PK INTEGER PRIMARY KEY, ZSPACE INTEGER, ZSTATUS TEXT, ZCUSTOMNAME TEXT, ZGROUP INTEGER,
                ZGROUPID BLOB, ZPOSITION INTEGER, ZLASTACCESSED TIMESTAMP, ZARCHIVEDAT TIMESTAMP, ZLINKEDBOOKMARK INTEGER,
                ZORIGINURL TEXT);
            CREATE TABLE ZTABPAGE (Z_PK INTEGER PRIMARY KEY, ZTAB INTEGER, ZURL TEXT, ZTITLE TEXT, ZLAYOUTPOSITION TEXT,
                ZCREATEDAT TIMESTAMP);
            CREATE TABLE ZBOOKMARK (Z_PK INTEGER PRIMARY KEY, ZURL TEXT, ZTITLE TEXT, ZISFAVORITE INTEGER,
                ZFAVORITEPOSITIONVALUE REAL, ZID BLOB, ZFOLDERID BLOB, ZCREATEDAT TIMESTAMP);
            CREATE TABLE ZBOOKMARKFOLDER (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZNAME TEXT, ZPARENTFOLDERID BLOB,
                ZPOSITION INTEGER, ZISFAVORITE INTEGER, ZFAVORITEPOSITIONVALUE INTEGER);
            CREATE TABLE ZHISTORYENTRY (Z_PK INTEGER PRIMARY KEY, ZURL TEXT, ZTITLE TEXT, ZVISITEDAT TIMESTAMP,
                ZSPACEID BLOB, ZFAILEDTOLOAD INTEGER);
            INSERT INTO ZSPACE VALUES (1, \(homeSpace), 'Home', NULL, NULL, 'global', 0, \(now - 900));
            INSERT INTO ZSPACE VALUES (2, \(labSpace), 'Lab', NULL, NULL, 'separate', 1, \(now - 800));
            INSERT INTO ZSPACE VALUES (3, x'11111111000040008000000000000003', 'Secret', NULL, NULL, 'private', 2, \(now - 700));
            INSERT INTO ZTABGROUP VALUES (1, x'22222222000040008000000000000001', 1, NULL, 'Reading', 2, 0, 0, 0);
            INSERT INTO ZTABGROUP VALUES (2, x'22222222000040008000000000000002', 1, NULL, 'Work', 4, 0, 0, 0);
            INSERT INTO ZTAB VALUES (1, 1, 'regular', NULL, NULL, NULL, 0, \(now - 10), NULL, NULL, 'https://home1.example/');
            INSERT INTO ZTAB VALUES (2, 1, 'regular', NULL, NULL, NULL, 1, \(now - 20), NULL, NULL, NULL);
            INSERT INTO ZTAB VALUES (3, 1, 'regular', NULL, 1, NULL, 0, \(now - 30), NULL, NULL, 'https://gpin.example/');
            INSERT INTO ZTAB VALUES (4, 1, 'regular', NULL, 1, NULL, 1, \(now - 40), NULL, NULL, NULL);
            INSERT INTO ZTAB VALUES (5, 1, 'favorite', NULL, NULL, NULL, 0, \(now - 50), NULL, 1, NULL);
            INSERT INTO ZTAB VALUES (6, 1, 'regular', NULL, NULL, NULL, 3, \(now - 60), \(now - 5), NULL, 'https://gone.example/');
            INSERT INTO ZTAB VALUES (9, 1, 'regular', NULL, 2, NULL, 0, \(now - 90), NULL, NULL, 'https://w1.example/');
            INSERT INTO ZTAB VALUES (10, 1, 'regular', NULL, 2, NULL, 1, \(now - 95), NULL, NULL, 'https://w2.example/');
            INSERT INTO ZTAB VALUES (7, 2, 'regular', NULL, NULL, NULL, 0, \(now - 70), NULL, NULL, 'https://lpin.example/');
            INSERT INTO ZTAB VALUES (8, 2, 'regular', NULL, NULL, NULL, 1, \(now - 80), NULL, NULL, NULL);
            INSERT INTO ZTABPAGE VALUES (1, 1, 'https://away.example/deep', 'away', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (2, 2, 'https://loose1.example/', 'loose1', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (3, 3, 'https://gpin.example/', 'gpin', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (4, 4, 'https://gplain.example/', 'gplain', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (5, 5, 'https://fav1.example/', 'fav1', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (6, 6, 'https://gone.example/', 'gone', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (7, 7, 'https://lpin.example/', 'lpin', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (9, 9, 'https://w1.example/', 'w1', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (10, 10, 'https://w2.example/', 'w2', 'single', \(now - 900));
            INSERT INTO ZTABPAGE VALUES (8, 8, 'https://ltoday.example/', 'ltoday', 'single', \(now - 900));
            INSERT INTO ZBOOKMARK VALUES (1, 'https://fav1.example/', 'fav1', 1, 0, x'B0000000000040008000000000000001', NULL, \(now - 900));
            INSERT INTO ZBOOKMARKFOLDER VALUES (1, \(reading), 'Reading', NULL, 1, 1, 1);
            INSERT INTO ZBOOKMARKFOLDER VALUES (2, \(news), 'News', NULL, 0, 0, 0);
            INSERT INTO ZBOOKMARKFOLDER VALUES (3, \(deep), 'Deep', \(reading), 0, 0, 0);
            INSERT INTO ZBOOKMARK VALUES (2, 'https://n1.example/', 'n1', 0, 0, x'B0000000000040008000000000000002', \(news), \(now - 500));
            INSERT INTO ZBOOKMARK VALUES (3, 'https://n2.example/', 'n2', 0, 0, x'B0000000000040008000000000000003', \(news), \(now - 400));
            INSERT INTO ZBOOKMARK VALUES (4, 'https://r1.example/', 'r1', 0, 0, x'B0000000000040008000000000000004', \(reading), \(now - 300));
            INSERT INTO ZBOOKMARK VALUES (5, 'https://d1.example/', 'd1', 0, 0, x'B0000000000040008000000000000005', \(deep), \(now - 300));
            INSERT INTO ZBOOKMARK VALUES (6, 'https://root1.example/', 'root1', 0, 0, x'B0000000000040008000000000000006', NULL, \(now - 300));
            INSERT INTO ZBOOKMARK VALUES (7, 'https://fn.example/', 'fn', 1, 1, x'B0000000000040008000000000000007', \(news), \(now - 450));
            INSERT INTO ZBOOKMARKFOLDER VALUES (4, x'F0000000000040008000000000000004', 'Lost', x'F0000000000040008000000000000009', 2, 0, 0);
            INSERT INTO ZBOOKMARKFOLDER VALUES (5, x'F0000000000040008000000000000005', 'Loop', x'F0000000000040008000000000000005', 3, 0, 0);
            INSERT INTO ZBOOKMARK VALUES (8, 'https://l1.example/', 'l1', 0, 0, x'B0000000000040008000000000000008', x'F0000000000040008000000000000004', \(now - 300));
            INSERT INTO ZBOOKMARK VALUES (9, 'https://loop1.example/', 'loop1', 0, 0, x'B0000000000040008000000000000009', x'F0000000000040008000000000000005', \(now - 300));
            INSERT INTO ZHISTORYENTRY VALUES (1, 'https://h1.example/', 'h1', \(now - 100), \(homeSpace), 0);
            INSERT INTO ZHISTORYENTRY VALUES (2, 'https://h1.example/', 'h1', \(now - 200), \(homeSpace), 0);
            INSERT INTO ZHISTORYENTRY VALUES (3, 'https://h2.example/', 'h2', \(now - 300), \(labSpace), 0);
            INSERT INTO ZHISTORYENTRY VALUES (4, 'https://h0.example/', 'h0', \(now - 400), NULL, 0);
            INSERT INTO ZHISTORYENTRY VALUES (5, 'https://h9.example/', 'h9', \(now - 500), x'11111111000040008000000000000009', 0);
            INSERT INTO ZHISTORYENTRY VALUES (6, 'https://hp.example/', 'hp', \(now - 600), x'11111111000040008000000000000003', 0);
            CREATE TABLE ZCUSTOMSEARCHENGINE (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZNAME TEXT, ZALIAS TEXT, ZSEARCHURLTEMPLATE TEXT,
                ZSUGGESTIONURLTEMPLATE TEXT, ZSORTORDER INTEGER, ZISAUTODETECTED INTEGER, ZCREATEDAT TIMESTAMP);
            INSERT INTO ZCUSTOMSEARCHENGINE VALUES (1, NULL, 'Wiki', 'wk', 'https://wiki.example/s?q=%@', NULL, 1, 1, \(now - 50));
            INSERT INTO ZCUSTOMSEARCHENGINE VALUES (2, NULL, 'Docs', 'dx', 'https://docs.example/find/%@?x=%%20', NULL, 0, 0, \(now - 60));
            INSERT INTO ZCUSTOMSEARCHENGINE VALUES (3, NULL, 'Bad', 'bd', 'https://bad.example/', NULL, 2, 0, \(now - 70));
            CREATE TABLE ZWEBNOTIFICATIONPERMISSION (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZORIGIN TEXT, ZSTATERAW TEXT,
                ZREQUESTEDAT TIMESTAMP, ZDECIDEDAT TIMESTAMP, ZLASTNOTIFICATIONAT TIMESTAMP, ZNOTIFICATIONCOUNT INTEGER);
            INSERT INTO ZWEBNOTIFICATIONPERMISSION VALUES (1, NULL, 'https://ping.example', 'granted', \(now), \(now), NULL, 0);
            INSERT INTO ZWEBNOTIFICATIONPERMISSION VALUES (2, NULL, 'https://mute.example', 'denied', \(now), \(now), NULL, 0);
            INSERT INTO ZWEBNOTIFICATIONPERMISSION VALUES (3, NULL, 'file://', 'granted', \(now), \(now), NULL, 0);
            INSERT INTO ZWEBNOTIFICATIONPERMISSION VALUES (4, NULL, 'http://port.example:8080', 'granted', \(now), \(now), NULL, 0);
            INSERT INTO ZWEBNOTIFICATIONPERMISSION VALUES (5, NULL, 'https://odd.example', 'unknown', \(now), \(now), NULL, 0);
            CREATE TABLE ZSITESETTINGS (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZDOMAIN TEXT, ZCAMERAPERMISSIONRAW TEXT,
                ZMICROPHONEPERMISSIONRAW TEXT, ZSCREENSHARINGPERMISSIONRAW TEXT, ZLOCATIONPERMISSIONRAW TEXT,
                ZDEVICESENSORPERMISSIONRAW TEXT);
            INSERT INTO ZSITESETTINGS VALUES (1, NULL, 'cam.example', 'deny', 'allow', 'deny', 'ask', 'deny');
            INSERT INTO ZSITESETTINGS VALUES (2, NULL, 'Map.Example', 'ask', 'ask', 'ask', 'allow', 'ask');
            """)

        // Extensions/state.json as ExtensionManager's JSONEncoder writes it; a store page only for a Chrome Web Store id
        let state = store.deletingLastPathComponent().appending(path: "Extensions/state.json")
        try? files.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        func installed(_ source: String, _ name: String, enabled: Bool = true, verified: String? = nil) -> String {
            let chrome = verified.map { #","verifiedChromeID":"\#($0)""# } ?? ""
            return #"{"id":"\#(UUID().uuidString)","uniqueIdentifier":"\#(name)","source":\#(source),"installedAt":\#(now),"#
                + #""lastUpdated":\#(now),"isEnabled":\#(enabled),"allowedInPrivateMode":false,"updateBehavior":"auto","#
                + #""displayName":"\#(name)","version":"1.0","manifestVersion":3,"grantedPermissions":{},"deniedPermissions":{},"#
                + #""grantedMatchPatterns":{},"deniedMatchPatterns":{},"disabledOnDomains":[]\#(chrome)}"#
        }
        let extensions = [
            installed(#"{"chromeWebStore":{"extensionID":"abcdefghijklmnopabcdefghijklmnop"}}"#, "Lab Store"),
            installed(#"{"crxFile":{"_0":"file:\/\/\/tmp\/lab.crx"}}"#, "Lab Crx", enabled: false, verified: "ponmlkjihgfedcbaponmlkjihgfedcba"),
            installed(#"{"localFolder":{"_0":"file:\/\/\/tmp\/lab"}}"#, "Lab Folder"),
            installed(#"{"firefoxAddons":{"extensionID":"lab@example"}}"#, "Lab Fox"),
            installed(#"{"bundled":{"name":"lab"}}"#, "Lab Bundled"),
        ]
        try? Data(#"{"installedExtensions":[\#(extensions.joined(separator: ","))],"globalSettings":{}}"#.utf8).write(to: state)

        guard let browser = RefraxImport.detect(home: home).first else {
            record("refrax audit: the fixture is found", false, "no Refrax")
            return
        }
        let answers = [
            "http://port.example:8080 notifications true", "https://cam.example camera false", "https://cam.example microphone true",
            "https://map.example location true", "https://mute.example notifications false", "https://odd.example notifications false",
            "https://ping.example notifications true",
        ]
        let manifest = ImportManifest(
            browser: "Refrax",
            truth: .writerCode(link: "github.com/kageroumado/refrax-browser Tab.swift isPinned, TabManager+Pinning.swift, CustomSearchEngine.swift, SiteSettings.swift"),
            profiles: [
                .init(
                    name: "Refrax",
                    spaces: [.init(name: "Home", pinned: "home1.example [Work* w1.example w2.example]", today: "loose1.example [Reading* gpin.example gplain.example]")],
                    favourites: ["fav1.example", "fn.example"],
                    bookmarks: "[News n2.example fn.example n1.example] [Reading [Deep d1.example] r1.example] [Lost l1.example] [Loop loop1.example] root1.example",
                    history: ["h1.example 2", "h0.example 1", "h9.example 1"],
                    searches: ["dx https://docs.example/find/%s?x=%20", "wk https://wiki.example/s?q=%s"],
                    permissions: answers),
                .init(
                    name: "Lab", spaces: [.init(name: "Lab", pinned: "lpin.example", today: "ltoday.example")], bookmarks: "",
                    history: ["h2.example 1"], searches: [], permissions: answers),
            ],
            order: ["Home", "Lab"])

        let webStore = "https://chromewebstore.google.com/detail/"
        let brought = browser.profiles.map { $0.extensions.map { "\($0.title ?? "") \($0.url)" } }
        record(
            "refrax audit: its store extensions come as store pages, with the shared profile",
            brought == [["Lab Store \(webStore)abcdefghijklmnopabcdefghijklmnop", "Lab Crx \(webStore)ponmlkjihgfedcbaponmlkjihgfedcba"], []],
            "\(brought)")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .history, .bookmarks, .searches, .permissions])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("refrax audit: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")
        unanchor()
    }
}
#endif
