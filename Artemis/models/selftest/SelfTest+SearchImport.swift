// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Search data folder from its file format: 2 profiles, 5 spaces (home off the front, two own stores), pin squares,
    /// rows, folders (one its own parent), a pair, groups, splits (one old-style) and session sign-ins; compared with
    /// the hand-written manifest, never with what the reader says
    static func testSearchImport(manager: TabManager) async {
        await testImportAudit(manager: manager)
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "searchimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let search = "Library/Application Support/Search"
        func put(_ text: String, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let first = "00000000-0000-0000-0000-000000000001", personal = "00000000-0000-0000-0000-0000000000A1"
        let reading = "11111111-1111-4111-8111-111111111111", work = "22222222-2222-4222-8222-222222222222"
        let workTwo = "33333333-3333-4333-8333-333333333333", lab = "44444444-4444-4444-8444-444444444444"
        let workProfile = "77777777-7777-4777-8777-777777777777"
        let docs = "D0000000-0000-4000-8000-000000000001", deep = "D0000000-0000-4000-8000-000000000002"
        let news = "D0000000-0000-4000-8000-000000000003", pair = "E0000000-0000-4000-8000-000000000001"
        let trip = "F0000000-0000-4000-8000-000000000001", loop = "D0000000-0000-4000-8000-000000000004"
        func pin(_ letter: String, _ url: String, name: String? = nil, listed: Bool = false, folder: String? = nil, pair: String? = nil)
            -> String
        {
            "{\"id\":\"\(UUID().uuidString)\",\"letter\":\"\(letter)\",\"home\":\"https://\(url)/\",\"title\":\"\(url)\""
                + (name.map { ",\"name\":\"\($0)\"" } ?? "") + (listed ? ",\"listed\":true" : "")
                + (folder.map { ",\"folder\":\"\($0)\"" } ?? "") + (pair.map { ",\"pair\":\"\($0)\"" } ?? "") + ",\"titled\":true}"
        }
        func tab(_ url: String, group: String? = nil, pin: String? = nil) -> String {
            "{\"url\":\"https://\(url)/\",\"title\":\"\(url)\",\"muted\":false,\"touched\":787000000"
                + (group.map { ",\"groupID\":\"\($0)\"" } ?? "") + (pin.map { ",\"pin\":\"\($0)\",\"home\":\"https://\(url)/\"" } ?? "") + "}"
        }
        put(
            """
            [{"id":"\(personal)","name":"Personal","home":"\(first)"},{"id":"\(workProfile)","name":"Work","home":"\(work)"}]
            """, "\(search)/profiles.json")
        put(
            """
            [{"id":"\(reading)","name":"Reading","colour":0,"icon":"book","sharesSignIns":true,
              "gradient":{"colours":["#AABBCC","#336699"],"angle":135,"grain":true}},
             {"id":"\(first)","name":"Home","colour":1,"icon":"house"},
             {"id":"\(work)","name":"Work","colour":3,"icon":"briefcase","profile":"\(workProfile)"},
             {"id":"\(workTwo)","name":"Work Two","colour":0,"icon":"terminal","sharesSignIns":false,"profile":"\(workProfile)"},
             {"id":"\(lab)","name":"Lab","colour":5,"icon":"leaf"}]
            """, "\(search)/spaces.json")
        put(
            """
            {"\(first)":[\(pin("A", "a.example", name: "Mail")),\(pin("B", "b.example")),
               \(pin("C", "c.example", listed: true, folder: docs)),\(pin("D", "d.example", listed: true, folder: deep)),
               \(pin("E", "e.example", listed: true)),\(pin("F", "f1.example", listed: true, pair: pair)),
               \(pin("G", "f2.example", listed: true, pair: pair))],
             "\(work)":[\(pin("W", "w1.example", listed: true))],
             "\(lab)":[\(pin("L", "l1.example")),\(pin("M", "l2.example", listed: true, folder: loop)),
               \(pin("N", "l3.example", listed: true, folder: news))],
             "shared":[\(pin("1", "fav1.example", name: "Inbox")),\(pin("2", "fav2.example"))],
             "shared:\(workProfile)":[\(pin("3", "wfav.example"))]}
            """, "\(search)/pins.json")
        put(
            """
            {"\(first)":[{"id":"\(docs)","name":"Docs","collapsed":false},{"id":"\(deep)","name":"Deep","parent":"\(docs)","collapsed":true}],
             "\(lab)":[{"id":"\(news)","name":"News","collapsed":false,"feed":"https://news.example/feed","items":[]},
               {"id":"\(loop)","name":"Loop","parent":"\(loop)"}]}
            """, "\(search)/pin-folders.json")
        put(
            """
            {"tabs":[\(tab("a.example", pin: "A")),\(tab("t1.example", group: trip)),\(tab("t2.example", group: trip)),\(tab("t3.example")),
              \(tab("t4.example")),\(tab("t5.example"))],"active":3,
             "groups":[{"id":"\(trip)","name":"Trip","collapsed":false}],
             "splits":[{"tabs":[4,5],"axis":"horizontal","sizes":[0.5,0.5],"focused":4}]}
            """, "\(search)/session.json")
        put("{\"tabs\":[\(tab("r1.example"))],\"active\":0,\"splits\":[]}", "\(search)/session-\(reading).json")
        put(
            "{\"tabs\":[\(tab("w1.example", pin: "W")),\(tab("w2.example"))],\"active\":1,\"splits\":[{\"tabs\":[0,1]}]}",
            "\(search)/session-\(work).json")
        put("{\"tabs\":[\(tab("w3.example"))],\"active\":0,\"splits\":[]}", "\(search)/session-\(workTwo).json")
        put(
            "{\"tabs\":[\(tab("x1.example")),\(tab("x2.example")),\(tab("x3.example"))],\"active\":0,\"groups\":[{\"id\":5}],"
                + "\"splits\":[{\"left\":1,\"right\":2,\"fraction\":0.5}]}", "\(search)/session-\(lab).json")
        let now = Int(Date().timeIntervalSinceReferenceDate)
        put(
            "{\"saved\":\(now),\"cookies\":[{\"name\":\"sid\",\"value\":\"1\",\"domain\":\"sess.example\",\"path\":\"/\",\"secure\":true,\"httpOnly\":true}]}",
            "\(search)/session-cookies-\(workTwo.lowercased()).json")
        put(
            "{\"saved\":\(now - 15 * 86400),\"cookies\":[{\"name\":\"old\",\"value\":\"1\",\"domain\":\"old.example\",\"path\":\"/\",\"secure\":false,\"httpOnly\":false}]}",
            "\(search)/session-cookies-\(lab.lowercased()).json")
        put(
            """
            [{"url":"https://h1.example/","key":"h1.example","title":"H1","count":3,"last":787000100},
             {"url":"https://h2.example/","key":"h2.example","title":"H2","count":1,"last":787000200}]
            """, "\(search)/history.json")
        put("[{\"id\":\"C0000000-0000-4000-8000-000000000001\",\"url\":\"https://gone.example/\",\"title\":\"Gone\"}]", "\(search)/archive.json")
        put("[]", "\(search)/archive-\(workProfile).json")
        put(
            "[{\"url\":\"https://hw.example/\",\"key\":\"hw.example\",\"title\":\"HW\",\"count\":2,\"last\":787000300}]",
            "\(search)/history-\(workProfile).json")
        put(
            "[{\"url\":\"https://hw2.example/\",\"key\":\"hw2.example\",\"title\":\"HW2\",\"count\":5,\"last\":787000400}]",
            "\(search)/history-space-\(workTwo).json")
        put(
            """
            [{"id":"B0000000-0000-4000-8000-000000000001","title":"Bar","url":"https://bm1.example/"},
             {"id":"B0000000-0000-4000-8000-000000000002","title":"Stuff","children":[
              {"id":"B0000000-0000-4000-8000-000000000003","title":"Inner","url":"https://bm2.example/"},
              {"id":"B0000000-0000-4000-8000-000000000004","title":"","url":"https://bm5.example/"}]}]
            """, "\(search)/bookmarks.json")
        put(
            "[{\"id\":\"B0000000-0000-4000-8000-000000000005\",\"title\":\"Work mark\",\"url\":\"https://bmw.example/\"}]",
            "\(search)/bookmarks-\(workProfile).json")
        put("", "Library/HTTPStorages/com.officecommun.search.binarycookies")
        put("", "Library/WebKit/com.officecommun.search/WebsiteDataStore/\(workProfile)/Cookies/Cookies.binarycookies")
        put("", "Library/WebKit/com.officecommun.search/WebsiteDataStore/\(workTwo)/Cookies/Cookies.binarycookies")

        let manifest = ImportManifest(
            browser: "Search", truth: .writerCode(link: "github.com/driceroland/Search Sources/Search (MIT)"),
            profiles: [
                .init(
                    name: "Search",
                    spaces: [
                        .init(name: "Reading", today: "r1.example"),
                        .init(
                            name: "Home", pinned: "a.example b.example [Docs* [Deep d.example] c.example] e.example (f1.example|f2.example)",
                            today: "[Trip* t1.example t2.example] t3.example (t4.example|t5.example)"),
                    ],
                    favourites: ["fav1.example", "fav2.example"], bookmarks: "[Bookmarks bm1.example [Stuff bm2.example bm5.example]]",
                    history: ["h2.example 1", "h1.example 3"], cookies: [], searches: [], permissions: [], notImported: ["archived tabs"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", pinned: "w1.example", today: "w2.example")], favourites: ["wfav.example"],
                    bookmarks: "[Bookmarks bmw.example]", history: ["hw.example 2"], cookies: [], notImported: []),
                .init(
                    name: "Work Two", spaces: [.init(name: "Work Two", today: "w3.example")], history: ["hw2.example 5"],
                    cookies: ["sess.example sid=1"], notImported: []),
                .init(
                    name: "Lab", spaces: [.init(name: "Lab", pinned: "l1.example [News*] [Loop* l2.example] l3.example", today: "x1.example (x2.example|x3.example)")],
                    history: [], cookies: [], notImported: ["live folders' posts"]),
            ],
            order: ["Reading", "Home", "Work", "Work Two", "Lab"])

        guard let browser = SearchImport.detect(home: home).first else {
            record("search import: a Search data folder is found", false, "nothing detected")
            return
        }
        let profiles = browser.profiles
        let read = profiles.flatMap(\.spaces)
        let jars = profiles.map { profile in
            profile.cookies.map { source -> String in
                switch source {
                case .binary(let url): url.pathComponents.dropLast(2).last ?? "?"
                case .searchSession: "session"
                default: "?"
                }
            }
        }
        record(
            "search import: each store's cookies come only from its own jar", jars == [["Library"], [workProfile], [workTwo, "session"], []],
            "\(jars)")
        record(
            "search import: Personal is the default, and a pin keeps the name given to it",
            profiles.first?.isDefault == true && profiles.dropFirst().allSatisfy { !$0.isDefault }
                && profiles.first?.favourites.first { ImportAudit.host($0.url) == "fav1.example" }?.name == "Inbox"
                && read.first { $0.name == "Home" }.map { ImportAudit.items($0.pinned).hasPrefix("a.example") } == true)
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "search import: the reader gives Search's space order, the home where it was moved",
            browser.spaceOrder.compactMap { names[$0] } == manifest.order, "\(browser.spaceOrder.compactMap { names[$0] })")
        let paint = { (name: String) in read.first { $0.name == name }.map { ($0.colors, $0.grain) } }
        record(
            "search import: a space wears its gradient, else its colour; None takes a preset",
            paint("Reading")?.0 == ["AABBCC", "336699"].compactMap(RGBA.init(hex:)) && paint("Reading")?.1 == 0.35
                && paint("Home")?.0 == ["4285F5"].compactMap(RGBA.init(hex:)) && paint("Work Two")?.0 == [],
            "\(String(describing: paint("Reading"))) \(String(describing: paint("Home")))")

        let renamed = files.temporaryDirectory.appending(path: "searchimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: renamed) }
        for path in ["Library/Application Support/Office Browser/spaces.json", "Library/HTTPStorages/com.driceroland.officebrowser.binarycookies"] {
            let url = renamed.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data((path.hasSuffix("json") ? "[]" : "").utf8).write(to: url)
        }
        let old = SearchImport.detect(home: renamed).first
        record(
            "search import: the folder from before the rename is read with that app's own cookies",
            old?.name == "Search" && old?.profiles.first?.cookies.count == 1
                && "\(old?.profiles.first?.cookies ?? [])".contains("com.driceroland.officebrowser"),
            "\(String(describing: old?.profiles.first?.cookies))")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager)
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "search import: Personal lands in Default, each other profile and each space with its own store in a new profile",
            owners == ["Default", "Default", "Work", "Work Two", "Lab"] && landed.profiles.map(\.name) == ["Work", "Work Two", "Lab"],
            "\(owners), \(landed.profiles.map(\.name))")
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
