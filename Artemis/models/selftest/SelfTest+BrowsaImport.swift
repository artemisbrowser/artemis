// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Browsa data folder from its file format: a second profile (listed twice), a space naming a profile that is gone,
    /// nested and live pinned folders, a layout missing pins, naming unpinned ones and holding a row that won't read, a
    /// favourite's own tab and its unvisited history row, saved sites and the archive; compared with the hand-written manifest
    static func testBrowsaImport(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "browsaimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let browser = "Library/Application Support/com.orriginal.browsa/Browser"
        func put(_ text: String, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let work = "77777777-7777-4777-8777-777777777777", favourite = "F0000000-0000-4000-8000-000000000001"
        var ids: [String: String] = [:]
        func id(_ name: String) -> String {
            if let known = ids[name] { return known }
            ids[name] = UUID().uuidString
            return ids[name]!
        }
        func tab(_ host: String, pinned: Bool = false, named: String? = nil, favourite: String? = nil, url: Bool = true) -> String {
            "{\"id\":\"\(id(host))\"" + (url ? ",\"url\":\"https://\(host)/\"" : "") + ",\"title\":\"\(host)\",\"isPinned\":\(pinned),"
                + "\"lastActive\":787000000" + (named.map { ",\"customTitle\":\"\($0)\"" } ?? "")
                + (favourite.map { ",\"favoriteID\":\"\($0)\"" } ?? "") + "}"
        }
        func node(_ host: String) -> String { "{\"tab\":\"\(id(host))\"}" }
        func folder(_ name: String, open: Bool, _ children: [String], posts: [String]? = nil) -> String {
            let items = (posts ?? []).map { "{\"key\":\"\($0)\",\"tabID\":\"\(id($0))\",\"title\":\"\($0)\",\"url\":\"https://\($0)/\"}" }
            return "{\"folder\":{\"id\":\"\(id(name))\",\"name\":\"\(name)\",\"isOpen\":\(open),\"children\":[\(children.joined(separator: ","))]"
                + (posts == nil ? "" : ",\"live\":{\"kind\":{\"feed\":{\"url\":\"https://news.example/feed\"}},\"items\":[\(items.joined(separator: ","))],\"dismissed\":[]}")
                + "}}"
        }
        let pins = ["p0.example", "p1.example", "p2.example", "p3.example", "post.example", "p4.example", "p5.example"].map { tab($0, pinned: true) }
        let layout = [
            folder("Docs", open: true, [node("p2.example"), folder("Deep", open: false, [node("p3.example")])]), node("p1.example"),
            folder("News", open: true, [node("post.example"), node("p4.example")], posts: ["post.example"]), node("ghost.example"),
            node("p1.example"), "{\"separator\":{}}", "{\"tab\":5}",
        ]
        put(
            """
            {"spaces":[
              {"id":"\(id("Home"))","name":"Home","symbol":"house","colorIndex":1,"isSidebarOpen":true,"selectedTabID":null,
               "pinned":[\(pins.joined(separator: ","))],"pinnedLayout":[\(layout.joined(separator: ","))],
               "today":[\(tab("t1.example", named: "Named")),\(tab("t2.example")),\(tab("fav1.example", favourite: favourite)),\(tab("blank", url: false))]},
              {"id":"\(id("Work"))","name":"Work","symbol":"briefcase","colorIndex":0,"themeHue":208,"themeShade":0.6,"isSidebarOpen":true,
               "profileID":"\(work)","pinned":[\(tab("w1.example", pinned: true))],"today":[\(tab("w2.example"))]},
              {"id":"\(id("Orphan"))","name":"Orphan","symbol":"leaf","colorIndex":7,"isSidebarOpen":true,
               "profileID":"88888888-8888-4888-8888-888888888888","pinned":[],"today":[\(tab("o1.example"))]}],
             "selectedSpaceID":"\(id("Home"))",
             "favorites":[{"id":"\(UUID().uuidString)","url":"https://fav2.example/","title":"Two","order":1},
               {"id":"\(favourite)","url":"https://fav1.example/","title":"One","customName":"Inbox","order":0}],
             "archive":[\(tab("gone.example"))],
             "settings":{"profiles":[{"id":"\(work)","name":"Work"},{"id":"\(work.lowercased())","name":"Work again"}]},
             "saved":[{"id":"\(UUID().uuidString)","url":"https://s1.example/","title":"S1","savedAt":787000000}]}
            """, "\(browser)/state.json")
        put(
            """
            {"h1.example":{"url":"https://h1.example/","title":"H1","frecency":1.5,"lastUpdate":787000100,"visitCount":3,"isBookmark":false},
             "h2.example":{"url":"https://h2.example/","title":"H2","frecency":0.5,"lastUpdate":787000200,"visitCount":1,"isBookmark":false},
             "fav1.example":{"url":"https://fav1.example/","title":"","frecency":0,"lastUpdate":787000300,"visitCount":0,"isBookmark":true}}
            """, "\(browser)/history.json")
        put("", "Library/HTTPStorages/com.orriginal.browsa.binarycookies")
        put("", "Library/WebKit/com.orriginal.browsa/WebsiteDataStore/\(work.lowercased())/Cookies/Cookies.binarycookies")

        let manifest = ImportManifest(
            browser: "Browsa", truth: .writerCode(link: "github.com/jmaorr/Browsa Packages/BrowserKit/Sources/BrowserCore (MIT)"),
            profiles: [
                .init(
                    name: "Browsa",
                    spaces: [
                        .init(name: "Home", pinned: "[Docs* p2.example [Deep p3.example]] p0.example p1.example [News* p4.example] p5.example", today: "t1.example t2.example"),
                        .init(name: "Orphan", today: "o1.example"),
                    ],
                    favourites: ["fav1.example", "fav2.example"], bookmarks: "[Saved s1.example]", history: ["h2.example 1", "h1.example 3"],
                    cookies: [], notImported: ["live folders' posts"]),
                .init(name: "Work", spaces: [.init(name: "Work", pinned: "w1.example", today: "w2.example")], cookies: [], notImported: []),
            ],
            order: ["Home", "Work", "Orphan"])

        guard let found = BrowsaImport.detect(home: home).first else {
            record("browsa import: a Browsa data folder is found", false, "nothing detected")
            return
        }
        let profiles = found.profiles
        let read = profiles.flatMap(\.spaces)
        let jars = profiles.map { $0.cookies.map { source -> String in if case .binary(let url) = source { url.pathComponents.dropLast(2).last ?? "?" } else { "?" } } }
        record("browsa import: each profile's cookies come only from its own jar", jars == [["Library"], [work.lowercased()]], "\(jars)")
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "browsa import: the reader gives Browsa's space order", found.spaceOrder.compactMap { names[$0] } == manifest.order,
            "\(found.spaceOrder.compactMap { names[$0] })")
        let paint = { (name: String) in read.first { $0.name == name }?.colors.first }
        let near = { (a: RGBA?, hex: String) in
            guard let a, let b = RGBA(hex: hex) else { return false }
            return abs(a.r - b.r) < 0.01 && abs(a.g - b.g) < 0.01 && abs(a.b - b.b) < 0.01
        }
        record(
            "browsa import: a themed space wears its picked hue, an untouched one its system colour",
            near(paint("Home"), "FF9500") && near(paint("Work"), "4D90CB") && near(paint("Orphan"), "FF9500"),
            "\(String(describing: paint("Home"))) \(String(describing: paint("Work")))")
        let first = profiles.first
        record(
            "browsa import: a renamed tab and a favourite keep their names, and the archive comes with them",
            first?.favourites.first?.name == "Inbox"
                && read.first { $0.name == "Home" }.map { $0.today.first == .tab(ImportedTab(url: "https://t1.example/", title: "t1.example", name: "Named")) } == true
                && first?.archive.map(\.url) == ["https://gone.example/"],
            "\(String(describing: first?.archive))")

        let sandboxed = files.temporaryDirectory.appending(path: "browsaimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: sandboxed) }
        let container = "Library/Containers/com.orriginal.browsa/Data/Library"
        for (path, text) in [
            ("\(container)/Application Support/Browser/state.json", "{\"spaces\":[{\"id\":\"\(id("Old"))\",\"name\":\"Old\",\"profileID\":\"\(work)\"}],"
                + "\"settings\":{\"profiles\":[{\"id\":\"\(work)\",\"name\":\"Work\"}]}}"),
            ("\(container)/WebKit/WebsiteDataStore/\(work)/Cookies/Cookies.binarycookies", ""),
        ] {
            let url = sandboxed.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let old = BrowsaImport.detect(home: sandboxed).first
        record(
            "browsa import: data a sandboxed Browsa left in its container is read with the container's cookies",
            old?.profiles.map { $0.spaces.map(\.name) } == [[], ["Old"]] && "\(old?.profiles.last?.cookies ?? [])".contains("Containers"),
            "\(String(describing: old?.profiles.map(\.cookies)))")

        let torn = files.temporaryDirectory.appending(path: "browsaimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: torn) }
        let page = "{\"id\":\"\(id("whole"))\",\"url\":\"https://whole.example/\",\"title\":\"Whole\"}"
        for (name, text) in [
            ("state.json", "{\"spaces\":[{\"id\":\"\(id("Torn"))\",\"name\":\"Torn\"},5],\"favorites\":[\(page),5],\"saved\":[\(page),5,6],\"archive\":[\(page),5]}"),
            ("history.json", "["),
        ] {
            let url = torn.appending(path: "\(browser)/\(name)")
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let partial = BrowsaImport.detect(home: torn).first?.profiles.first
        record(
            "browsa import: spaces, favourites, saved sites and archived tabs that won't read are each counted, and unreadable history named",
            partial?.unreadable == ["1 of its spaces", "1 of its favourites", "2 of its saved sites", "1 of its archived tabs", "history"]
                && partial?.favourites.count == 1 && partial?.archive.count == 1,
            "\(partial?.unreadable ?? [])")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: found, manager: manager)
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "browsa import: the default profile lands in Default, Work in a new profile, a space whose profile is gone in Default",
            owners == ["Default", "Default", "Work"] && landed.profiles.map(\.name) == ["Work"], "\(owners), \(landed.profiles.map(\.name))")
        // no undo bracket: deleteProfile clears undo, so a trailing enable would throw
        let ours = Set(manifest.profiles[0].favourites ?? [])
        for tab in manager.core.defaultProfile.essentials where ours.contains((tab.pinnedURL ?? tab.url ?? tab.pendingURL)?.host() ?? "") {
            manager.removeEssential(tab)
        }
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
