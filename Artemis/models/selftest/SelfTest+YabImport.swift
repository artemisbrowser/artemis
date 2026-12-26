// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Yab data folder written from its file format: 3 profiles of 2 spaces each, folders 3 deep, a folder holding only a
    /// folder, empty folders, shared and own pins, a pair, a corrupt session, a later Yab's key and rows Yab skips; each result is
    /// compared with the hand-written manifest below, never with what the reader says
    static func testYabImport(manager: TabManager) async {
        await testImportAudit(manager: manager)
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "yabimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let yab = "Library/Application Support/Yab"
        func put(_ text: String, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let first = "00000000-0000-0000-0000-000000000001", work = "22222222-2222-4222-8222-222222222222"
        let reading = "11111111-1111-4111-8111-111111111111", workTwo = "33333333-3333-4333-8333-333333333333"
        let side = "44444444-4444-4444-8444-444444444444", sideTwo = "55555555-5555-4555-8555-555555555555"
        put(
            """
            [{"id":"\(first)","name":"Home","icon":"🏠","ownSignIns":false,"paint":{"swatch":"custom","color":"336699","colors":["AABBCC"]}},
             {"id":"\(work)","name":"Work","icon":"💼","ownSignIns":true,"paint":{"swatch":"coral","color":"80B8A3","grain":true}},
             {"id":"\(reading)","name":"Reading","icon":"📚","ownSignIns":false,"later":{"kind":1}},
             {"id":"\(side)","name":"Side","icon":"🧪","ownSignIns":true},
             {"id":"\(workTwo)","name":"Work Two","icon":"🚀","ownSignIns":true,"signInWith":"\(work)"},
             {"id":"\(sideTwo)","name":"Side Two","icon":"🎧","ownSignIns":true,"signInWith":"\(side)"},
             {"id":"00000000-0000-0000-0000-00000000A11E","name":"Mail","ownSignIns":false},
             {"id":"66666666-6666-4666-8666-666666666666","name":"Gone","ownSignIns":true}]
            """, "\(yab)/spaces.json")
        put(
            """
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>spaces.erasing-soon</key>
            <array><string>66666666-6666-4666-8666-666666666666:own</string></array></dict></plist>
            """, "Library/Preferences/dev.serafim.fast.plist")
        let docs = #"{"id":"F1","name":"Docs","open":true}"#, mid = #"{"id":"F2","name":"Mid","open":true}"#
        put(
            """
            {"active":0,"pairs":[{"first":5,"second":6,"share":0.5}],"tabs":[
             {"url":"https://a.example/","title":"A","kept":true,"id":"A"},
             {"url":"https://b.example/","title":"B","kept":true,"id":"B","folder":"F1","folderName":"Docs","folderOpen":true},
             {"url":"https://c.example/","title":"C","kept":true,"id":"C","folder":"F3","folderName":"Deep","folderOpen":false,
              "folderPath":[\(docs),\(mid)]},
             {"url":"https://d.example/","title":"D","kept":true,"id":"D","folder":"F1","folderName":"Docs","folderOpen":true},
             {"url":"https://e.example/","title":"E","kept":true,"id":"E","later":"ignored"},
             {"url":"https://t1.example/","title":"T1","id":"T1"},
             {"url":"https://t2.example/","title":"T2","id":"T2"},
             {"url":"https://t3.example/","title":"T3","id":"T3"},
             {"url":"https://pinself.example/","title":"Own pin","pin":"p"}]}
            """, "\(yab)/session.json")
        put(
            """
            {"active":0,"tabs":[{"url":"https://w1.example/","title":"W1","kept":true,"id":"W1"},
             {"url":"https://w2.example/","title":"W2","kept":true,"id":"W2","folder":"G","folderName":"Projects","folderOpen":true},
             {"url":"https://wpin.example/","title":"Work pin","pin":"w"}]}
            """, "\(yab)/session-\(work).json")
        put(
            """
            {"active":0,"tabs":[{"url":"https://w3.example/","title":"W3","kept":true},{"url":"https://w4.example/","title":"W4"}]}
            """, "\(yab)/session-\(workTwo).json")
        put(
            """
            {"active":0,"tabs":[{"url":"https://r1.example/","title":"R1","kept":true,"folder":"H","folderName":"Queue","folderPath":[]},
             {"url":"https://r2.example/","title":"R2"}]}
            """, "\(yab)/session-\(reading).json")
        put(
            """
            {"active":0,"tabs":[{"url":"https://s1.example/","title":"S1","kept":true},{"url":"https://spin.example/","title":"Side pin","pin":"s"}]}
            """, "\(yab)/session-\(side).json")
        put("{ not json", "\(yab)/session-\(sideTwo).json")
        put(
            """
            {"active":0,"tabs":[{"url":"https://fav1.example/","title":"Fav 1","pin":"a"},
             {"url":"https://fav2.example/","title":"Fav 2","pin":"b","name":"Mail"}]}
            """, "\(yab)/session-00000000-0000-0000-0000-000000000A11.json")
        put(
            """
            {"\(first)":[{"id":"E1","name":"Empty","open":false,"before":"E"},{"id":"E2","name":"Later","open":true,"path":[\(docs)]}],
             "\(work)":[{"id":"E3","name":"Inbox","open":false}]}
            """, "\(yab)/empty-folders.json")
        put(
            """
            [{"id":"B0000000-0000-4000-8000-000000000001","title":"Bar","url":"https://bm1.example/","added":787000000},
             {"id":"B0000000-0000-4000-8000-000000000002","title":"Stuff","added":787000001,"children":[
              {"id":"B0000000-0000-4000-8000-000000000003","title":"Inner","url":"https://bm2.example/","added":787000002},
              {"id":"B0000000-0000-4000-8000-000000000004","title":"Deeper","added":787000003,"children":[
               {"id":"B0000000-0000-4000-8000-000000000005","title":"My name for it","url":"https://bm4.example/page","added":787000004}]},
              {"id":"B0000000-0000-4000-8000-000000000006","title":"","url":"https://bm5.example/"}]},
             {"id":"B0000000-0000-4000-8000-000000000007","title":"Work mark","url":"https://bm3.example/","space":"\(workTwo)",
              "importKey":"chrome:Default","added":787000005}]
            """, "\(yab)/bookmarks.json")
        put(#"[{"url":"https://h.example/","key":"h","title":"H","last":700000000,"count":3}]"#, "\(yab)/history.json")
        put(
            """
            [{"url":"https://h.example/","key":"h","title":"H","last":700000100,"count":4}]
            [{"url":"https://j.example/","key":"j","title":"J","last":700000200,"count":1}]
            [{"url":"https://cut.exa
            """, "\(yab)/history.json.journal")
        put("", "Library/WebKit/dev.serafim.fast/WebsiteDataStore/\(work)/Cookies/Cookies.binarycookies")

        let manifest = ImportManifest(
            browser: "Yab", truth: .writerCode(link: "github.com/yetanotherbrowser/yab Sources/Fast (Apache-2.0)"),
            profiles: [
                .init(
                    name: "Yab",
                    spaces: [
                        .init(
                            name: "Home",
                            pinned: "a.example [Docs* b.example [Mid* [Deep c.example]] d.example [Later*]] [Empty] e.example",
                            today: "(t1.example|t2.example) t3.example"),
                        .init(name: "Reading", pinned: "[Queue r1.example]", today: "r2.example"),
                    ],
                    favourites: ["fav1.example", "fav2.example", "pinself.example"], bookmarks: "[Bookmarks bm1.example [Stuff bm2.example [Deeper bm4.example] bm5.example]]",
                    history: ["j.example 1", "h.example 4"], cookies: [], searches: [], permissions: []),
                .init(
                    name: "Work",
                    spaces: [.init(name: "Work", pinned: "w1.example [Projects* w2.example] [Inbox]"), .init(name: "Work Two", pinned: "w3.example", today: "w4.example")],
                    favourites: ["wpin.example"], bookmarks: "[Bookmarks bm3.example]", history: [], cookies: []),
                .init(
                    name: "Side", spaces: [.init(name: "Side", pinned: "s1.example"), .init(name: "Side Two")], favourites: ["spin.example"],
                    bookmarks: "", history: [], cookies: []),
            ],
            order: ["Home", "Work", "Reading", "Side", "Work Two", "Side Two"])
        let summaries = ["2 spaces · 10 tabs · 6 folders", "2 spaces · 4 tabs · 2 folders", "2 spaces · 1 tab · couldn't read the tabs of Side Two"]

        guard let browser = YabImport.detect(home: home).first else {
            record("yab import: a Yab data folder is found", false, "nothing detected")
            return
        }
        let profiles = browser.profiles
        let read = profiles.flatMap(\.spaces)
        let jars = profiles.map { profile in
            profile.cookies.map { source -> String in
                if case .binary(let url) = source { return url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent }
                return "?"
            }
        }
        record(
            "yab import: a profile's cookies come only from its own store", jars == [[], [work], []], "\(jars)")
        record(
            "yab import: a session file that won't read is named, the rest still comes in",
            profiles.last?.unreadable == ["the tabs of Side Two"] && profiles.dropLast().allSatisfy(\.unreadable.isEmpty)
                && profiles.last?.spaces.first?.pinned.isEmpty == false,
            "\(profiles.map(\.unreadable))")
        record(
            "yab import: a key from a later Yab is passed over, not a reason to drop the row or space",
            read.contains { $0.name == "Reading" } && ImportAudit.items(read.first?.pinned ?? []).hasSuffix("e.example"))
        record(
            "yab import: the first space's profile is the default, and pins shared in every space keep their own name",
            profiles.first?.isDefault == true && profiles.dropFirst().allSatisfy { !$0.isDefault }
                && profiles.first?.favourites.first { ImportAudit.host($0.url) == "fav2.example" }?.name == "Mail")
        func marks(_ items: [ImportedItem]) -> [String] {
            items.flatMap { item -> [String] in
                switch item {
                case .tab(let tab): ["\(ImportAudit.host(tab.url)) \(tab.name ?? "-")"]
                case .folder(_, _, let inner): marks(inner)
                case .split(let tabs, _): tabs.map { ImportAudit.host($0.url) }
                }
            }
        }
        let named = marks(profiles.first?.bookmarks ?? [])
        record(
            "yab import: a bookmark keeps the name it was filed under; one with no title comes by its address",
            named == ["bm1.example Bar", "bm2.example Inner", "bm4.example My name for it", "bm5.example -"], "\(named)")
        let sheet = profiles.map(ImportSheet.contents)
        record("yab import: the sheet counts what the files hold", sheet == summaries, "\(sheet)")
        let names = Dictionary(read.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        record(
            "yab import: the reader gives Yab's space order across profiles",
            browser.spaceOrder.compactMap { names[$0] } == manifest.order, "\(browser.spaceOrder.compactMap { names[$0] })")
        record("yab import: nothing waits on Yab running or answering", browser.wall == nil, "wall \(String(describing: browser.wall))")
        let paint = { (name: String) in read.first { $0.name == name }.map { ($0.colors, $0.grain) } }
        record(
            "yab import: a space wears its swatch, its own colour only when custom, and old grain switches",
            paint("Home")?.0 == ["336699", "AABBCC"].compactMap(RGBA.init(hex:)) && paint("Home")?.1 == 0
                && paint("Work")?.0 == ["F2837C"].compactMap(RGBA.init(hex:)) && paint("Work")?.1 == 0.35,
            "\(String(describing: paint("Home"))) \(String(describing: paint("Work")))")

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager)
        let owners = read.compactMap { source in landed.spaces.first { $0.id == source.id } }.map { space in
            space.profileID == Profile.defaultID ? "Default" : manager.core.profile(space.profileID)?.name ?? "?"
        }
        record(
            "yab import: the first space's profile lands in Default, each other one in a new profile of its name",
            owners == ["Default", "Default", "Work", "Work", "Side", "Side"] && landed.profiles.map(\.name) == ["Work", "Side"],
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
