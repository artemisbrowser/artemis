// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// Safari's files as observed (Safari 17+: profiles and tab groups in SafariTabs.db), through the audit
    static func testSafariAudit(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "safariaudit-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let container = home.appending(path: "Library/Containers/com.apple.Safari/Data/Library")
        let work = "AAAAAAAA-0000-4000-8000-000000000002", workFavs = "BBBBBBBB-0000-4000-8000-000000000003"

        func leaf(_ host: String) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://\(host).example/", "URIDictionary": ["title": host]]
        }
        func list(_ title: String, _ children: [[String: Any]], uuid: String? = nil) -> [String: Any] {
            var node: [String: Any] = ["Title": title, "WebBookmarkType": "WebBookmarkTypeList", "Children": children]
            node["WebBookmarkUUID"] = uuid
            return node
        }
        let tree = list(
            "", [
                ["Title": "History", "WebBookmarkType": "WebBookmarkTypeProxy"],
                list("BookmarksBar", [leaf("fav1"), list("Sub", [leaf("fav2")])]),
                list("BookmarksMenu", [leaf("menu1")]),
                list("com.apple.ReadingList", [leaf("later1")]),
                list("Travel", [leaf("trip1"), list("Deep", [leaf("deep1")])]),
                list("WorkFavs", [leaf("wfav")], uuid: workFavs),
                leaf("top1"),
            ])
        let marks = home.appending(path: "Library/Safari/Bookmarks.plist")
        try? files.createDirectory(at: marks.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: tree, format: .binary, options: 0).write(to: marks)

        func blob(_ attributes: [String: Any]) -> String {
            let data = (try? PropertyListSerialization.data(fromPropertyList: attributes, format: .binary, options: 0)) ?? Data()
            return "X'" + data.map { String(format: "%02X", $0) }.joined() + "'"
        }
        let pinned = blob(["IsPinned": true]), profile = blob(["SymbolImageName": "briefcase", "CustomFavoritesFolderServerID": workFavs])
        // id, parent, type (0 tab, 1 folder), subtype (0 group, 2 profile, 3 group folder), title, url, uuid, server, attributes
        let rows: [(Int, Int, Int, Int, String, String?, String?, String?, String)] = [
            (1, 0, 1, 2, "", nil, nil, "DefaultProfile", "NULL"),
            (2, 0, 1, 2, "Work", nil, work, nil, profile),
            (3, 1, 1, 0, "pinned", nil, nil, nil, "NULL"),
            (10, 3, 0, 0, "Pin", "pin1", nil, nil, "NULL"),
            (4, 1, 1, 0, "Trip", nil, nil, "G-TRIP", "NULL"),
            (5, 4, 1, 0, "TopScopedBookmarkList", nil, nil, nil, "NULL"),
            (13, 5, 0, 0, "Scoped", "scoped1", nil, nil, "NULL"),
            (11, 4, 0, 0, "T1", "t1", nil, nil, pinned),
            (12, 4, 0, 0, "T2", "t2", nil, nil, "NULL"),
            (6, 1, 1, 0, "", nil, nil, nil, "NULL"),
            (14, 6, 0, 0, "Loose", "loose1", nil, nil, "NULL"),
            (7, 1, 1, 0, "", nil, nil, nil, "NULL"),
            (15, 7, 0, 0, "Secret", "secret", nil, nil, "NULL"),
            (8, 1, 1, 0, "recentlyClosed", nil, nil, nil, "NULL"),
            (16, 8, 0, 0, "Closed", "closed", nil, nil, "NULL"),
            (30, 1, 1, 3, "Folder", nil, nil, nil, "NULL"),
            (31, 30, 1, 0, "Nested", nil, nil, "G-NEST", "NULL"),
            (32, 31, 0, 0, "Nest", "nest1", nil, nil, "NULL"),
            (22, 2, 1, 0, "pinned", nil, nil, nil, "NULL"),
            (23, 22, 0, 0, "WPin", "wpin", nil, nil, "NULL"),
            (20, 2, 1, 0, "Desk", nil, nil, "G-DESK", "NULL"),
            (21, 20, 0, 0, "Desk", "desk1", nil, nil, "NULL"),
        ]
        func text(_ value: String?) -> String { value.map { "'\($0)'" } ?? "NULL" }
        let values = rows.enumerated().map { order, row in
            "(\(row.0), \(row.1), \(row.2), \(row.3), \(text(row.4)), \(text(row.5.map { "https://\($0).example/" })), "
                + "\(text(row.6)), \(text(row.7)), 0, 0, \(row.8), NULL, \(order), 0)"
        }.joined(separator: ",\n")
        sqlite(
            container.appending(path: "Safari/SafariTabs.db"),
            """
            CREATE TABLE bookmarks(id INTEGER PRIMARY KEY, parent INTEGER, type INTEGER, subtype INTEGER, title TEXT, url TEXT,
              external_uuid TEXT, server_id TEXT, special_id INTEGER, hidden INTEGER, extra_attributes BLOB, local_attributes BLOB,
              order_index INTEGER, deleted INTEGER);
            INSERT INTO bookmarks VALUES \(values);
            CREATE TABLE windows(id TEXT, private_tab_group_id TEXT, local_tab_group_id TEXT, active_profile_id TEXT);
            INSERT INTO windows VALUES ('W1', NULL, '6', ''), ('W2', '7', NULL, '');
            CREATE TABLE windows_unnamed_tab_groups(window_id TEXT, tab_group_id TEXT);
            """)
        let now = Date().timeIntervalSinceReferenceDate
        let history = """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
            CREATE TABLE history_visits(id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);
            """
        sqlite(
            home.appending(path: "Library/Safari/History.db"),
            history + """
                INSERT INTO history_items VALUES (1, 'https://sh1.example/', 3), (2, 'https://sh2.example/', 1);
                INSERT INTO history_visits VALUES (1, 1, \(now - 300), 'Old'), (2, 1, \(now - 100), 'H1'), (3, 2, \(now - 200), 'H2');
                """)
        sqlite(
            container.appending(path: "Safari/Profiles/\(work)/History.db"),
            history + """
                INSERT INTO history_items VALUES (1, 'https://sw1.example/', 2);
                INSERT INTO history_visits VALUES (1, 1, \(now - 50), 'W1');
                """)

        guard let browser = SafariImport.detect(home: home).first else {
            record("safari audit: the fixture is found", false, "no Safari")
            return
        }
        // the shared bookmarks ride with the default profile when both are taken
        let manifest = ImportManifest(
            browser: "Safari", truth: .observedOnly,
            profiles: [
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Safari", pinned: "pin1.example", today: "loose1.example"),
                        .init(name: "Trip", pinned: "[Favourites scoped1.example] t1.example", today: "t2.example"),
                        .init(name: "Nested", today: "nest1.example"),
                    ],
                    favourites: ["fav1.example"],
                    bookmarks: "[Favourites fav1.example [Sub fav2.example]] [Bookmarks Menu menu1.example] [Reading List later1.example] "
                        + "[Travel trip1.example [Deep deep1.example]] [WorkFavs wfav.example] [Other Bookmarks top1.example]",
                    history: ["sh1.example 3", "sh2.example 1"],
                    notImported: ["passkeys (the Passwords app keeps them)"]),
                .init(
                    name: "Work",
                    spaces: [.init(name: "Safari", pinned: "wpin.example"), .init(name: "Desk", today: "desk1.example")],
                    favourites: ["wfav.example"], history: ["sw1.example 2"],
                    notImported: ["passkeys (the Passwords app keeps them)"]),
            ],
            order: ["Safari", "Trip", "Nested", "Safari", "Desk"])

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(
            manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .bookmarks, .history])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("safari audit: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")

        // the shared bookmarks land once: with the default profile, else with the first profile chosen
        func bookmarks(default chosen: Bool) async -> ImportModel {
            let model = ImportModel(browsers: [browser])
            model.choose(browser)
            model.included = Set(browser.profiles.filter { $0.isDefault == chosen }.map(\.id))
            model.selection = [.bookmarks]
            model.run(into: manager)
            await settle(.seconds(30)) {
                if case .working = model.phase { return false }
                return true
            }
            return model
        }
        func added(_ model: ImportModel) -> String {
            model.receipt.map { "\($0.folders.count) folders, \($0.tabs.count) tabs" } ?? "no receipt"
        }
        let mark = Importers.stableID("com.apple.Safari/DefaultProfile/bookmarks")
        let only = await bookmarks(default: false)
        let made = manager.profiles.first { only.receipt?.profiles.contains($0.id) == true }
        let holder = manager.spaces.first { $0.folder(mark) != nil }
        let shared = (holder?.folder(mark)?.children ?? []).compactMap { entry -> String? in
            guard case .folder(let id) = entry else { return nil }
            return holder?.folder(id)?.name
        }
        record(
            "safari audit: importing only a named profile brings the shared bookmarks once, into that new profile",
            only.taking == [.bookmarks] && made?.name == "Work" && holder?.profileID == made?.id
                && shared == ["Favourites", "Bookmarks Menu", "Reading List", "Travel", "WorkFavs", "Other Bookmarks"],
            "took \(only.taking.map { "\($0)" }), made \(made?.name ?? "no profile"), held by it: \(holder?.profileID == made?.id), \(shared)")
        let again = await bookmarks(default: false)
        record(
            "safari audit: importing the named profile again adds no bookmarks",
            again.receipt.map { $0.folders.isEmpty && $0.tabs.isEmpty } ?? true, added(again))
        let personal = await bookmarks(default: true)
        record(
            "safari audit: importing the default profile after the named one adds no second copy",
            personal.receipt.map { $0.folders.isEmpty && $0.tabs.isEmpty } ?? true, added(personal))
        for model in [personal, again, only] where model.receipt != nil {
            await model.reviewTakeBack(in: manager)
            await model.takeBack(in: manager)
        }
        let left = made.map { profile in manager.spaces.filter { $0.profileID == profile.id }.map(\.name) } ?? []
        record(
            "safari audit: taking back the bookmarks-only import removes the profile, space and folder it made",
            made != nil && left.isEmpty && made.flatMap { manager.core.profile($0.id) } == nil
                && !manager.spaces.contains { $0.folder(mark) != nil },
            "spaces left in Work: \(left), profile left: \(made.flatMap { manager.core.profile($0.id) } != nil)")
        unanchor()
    }
}
#endif
