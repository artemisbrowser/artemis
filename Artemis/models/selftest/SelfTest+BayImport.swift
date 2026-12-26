// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Bay data folder written from Bay's own writer code: session.json's spaces, tiles, Pinned rows in folders,
    /// groups, splits and cleaned-up tabs over "Default" and "Profile <space id>"
    static func testBayImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let support = "Library/Application Support/in.krishkalaria.bay", root = "\(support)/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let work = "Profile p-work-1", gone = "Profile p-gone-1"
        lab.put(
            #"{"profile":{"info_cache":{"Default":{"name":"Person 1"},"\#(work)":{"name":"Person 2"},"\#(gone)":{"name":"Person 3"}}}}"#,
            "\(root)/Local State")
        for folder in ["Default", work, gone] { lab.put("{}", "\(root)/\(folder)/Preferences") }
        lab.chromiumHistory("\(root)/Default/History", now: us, [("bay-home.example", 2, 60, false)])
        lab.chromiumHistory("\(root)/\(work)/History", now: us, [("bay-work.example", 1, 120, false)])
        // a deleted space leaves its folder until Bay's clean-up runs
        lab.chromiumHistory("\(root)/\(gone)/History", now: us, [("bay-gone.example", 1, 60, false)])
        lab.chromiumCookies("\(root)/\(gone)/Cookies", now: us, passphrase: Data("x".utf8), [(".bay-gone.example", "sid", "1", "", false)])

        func tab(_ id: String, _ space: String, _ host: String, _ extra: String = "", tile: Bool = false) -> String {
            #"{"id":"\#(id)","spaceId":"\#(space)","url":"https://\#(host)/","title":"\#(host)","pinned":\#(tile)\#(extra)}"#
        }
        let tabs = [
            tab("f1", "default", "f1-now.example", #","pinnedUrl":"https://f1-home.example/","favoriteOrder":1"#, tile: true),
            tab("d1", "default", "d1.example"),
            tab("f2", "p-side-1", "f2.example", #","favoriteOrder":0"#, tile: true),
            tab("s1", "p-side-1", "s1.example"),
            tab("o1", "p-solo-1", "o1.example"),
            tab("wf", "p-work-1", "wf.example", tile: true),
            tab("r1", "p-work-1", "r1.example", #","pinnedRow":true,"folderId":"pf-tools","customTitle":"Mine""#),
            tab("r2", "p-work-1", "r2.example", #","pinnedRow":true"#),
            tab("r3", "p-work-1", "r3.example", #","pinnedRow":true"#),
            // a live folder's item hides from Today only
            tab("r4", "p-work-1", "r4.example", #","pinnedRow":true,"liveItem":{"folderId":"lf","itemId":"y"}"#),
            tab("t5", "p-work-1", "t5.example"),
            tab("t1", "p-work-1", "t1.example", #","kept":true"#),
            tab("t2", "p-work-1", "t2.example", #","unloaded":true"#),
            tab("t3", "p-work-1", "t3.example"),
            tab("t4", "p-work-1", "t4.example"),
            tab("pk", "p-work-1", "pk.example", #","peekOf":"t3""#),
            tab("lv", "p-work-1", "lv.example", #","liveItem":{"folderId":"lf","itemId":"x"}"#),
            tab("in", "incognito:w9", "in.example"),
            tab("a1", "p-gone-1", "a1.example"),
            #"{"id":"bp","spaceId":"p-work-1","url":"bay://library","title":"Library","pinned":false}"#,
        ]
        func space(_ id: String, _ name: String, _ more: String) -> String {
            #""\#(id)":{"id":"\#(id)","name":"\#(name)","createdAt":0\#(more)}"#
        }
        let spaces = [
            space("default", "Personal", #","color":"purple","icon":"🏠","theme":null"#),
            space("p-work-1", "Work", ##","color":"blue","icon":"symbol:briefcase.fill","theme":{"colors":["#3A6073"],"intensity":0.5,"grain":0.25}"##),
            space("p-side-1", "Side", #","color":"green","icon":null,"profileId":"default","sharesSignIns":true"#),
            // without sharesSignIns, Bay gives it a profile of its own, whose folder isn't made yet
            space("p-solo-1", "Solo", #","color":"red","icon":null,"profileId":"default""#),
            // its own id is queued for deletion, so Bay gives it "p-gone-1-isolated", not the deleted space's folder
            space("p-gone-1", "Again", #","color":"red","icon":null,"profileId":"default""#),
        ]
        func cleaned(_ host: String, _ space: String) -> String {
            #"{"kind":"tab","id":"ct-\#(host)","windowId":"","index":0,"group":null,"closedAt":1700000000000,"#
                + #""tab":{"url":"https://\#(host)/","title":"\#(host)","pinned":false,"spaceId":"\#(space)"}}"#
        }
        let session =
            #"{"version":2,"spaces":{\#(spaces.joined(separator: ","))},"spaceOrder":["p-work-1","p-solo-1","p-side-1","default","p-gone-1"],"#
            + #""orphanedProfileData":["p-gone-1"],"settings":{"defaultSpaceId":"default"},"windows":[],"tabs":[\#(tabs.joined(separator: ","))],"#
            + #""tabLists":{"default":["f1","d1"],"p-side-1":["f2","s1"],"p-solo-1":["o1"],"p-gone-1":["a1"],"#
            + #""p-work-1":["wf","r1","r2","r3","r4","t5","t1","t2","t3","t4","pk","lv","bp"],"incognito:w9":["in"]},"#
            + #""groups":[{"id":"g-ref","spaceId":"p-work-1","name":"Ref","pinned":true,"tabIds":["t5"]},"#
            + #"{"id":"g-res","spaceId":"p-work-1","name":"Research","pinned":false,"tabIds":["t1","t2"]}],"#
            + #""pinnedFolders":[{"id":"pf-tools","spaceId":"p-work-1","name":"Tools","icon":null,"collapsed":false},"#
            + #"{"id":"pf-empty","parentId":"pf-tools","beforeId":"r1","spaceId":"p-work-1","name":"Empty","collapsed":true},"#
            // a loop: Bay cuts the first id's parent; a repeated id keeps its first entry
            + #"{"id":"pf-x","parentId":"pf-y","spaceId":"p-work-1","name":"X"},{"id":"pf-y","parentId":"pf-x","spaceId":"p-work-1","name":"Y"},"#
            + #"{"id":"pf-y","spaceId":"p-work-1","name":"Y2"}],"#
            + #""localFiles":[{"id":"file-1","spaceId":"default","path":"/tmp/x","name":"x","kind":"file"}],"#
            + #""splits":[{"id":"split-1","tabIds":["t4","t3"],"orientation":"horizontal","sizes":[0.5,0.5]},"#
            + #"{"id":"split-2","tabIds":["r3","r4"],"orientation":"vertical","sizes":[0.5,0.5]}],"closedTabs":[],"#
            + #""cleanedTabs":[\#(cleaned("c1.example", "p-work-1")),\#(cleaned("c2.example", "p-x")),\#(cleaned("c3.example", "incognito:w9"))]}"#
        lab.put(session, "\(support)/session.json")
        lab.put(#"{"folders":{"lf":{"id":"lf","spaceId":"p-work-1","kind":"github"}}}"#, "\(support)/live.json")
        lab.put(#"{"on":true,"boosts":{"b1":{"site":"example.com"}}}"#, "\(support)/boosts.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/krishkalaria12/bay@133ebba: bay-state model.rs, session.rs, store/spaces.rs, store/groups.rs, "
                + "store/sidebar.rs, store/model.rs (Apache-2.0)")
        let manifest = ImportManifest(
            browser: "Bay", truth: truth,
            profiles: [
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Solo", today: "o1.example"), .init(name: "Side", today: "s1.example"),
                        .init(name: "Personal", today: "d1.example"), .init(name: "Again", today: "a1.example"),
                    ],
                    favourites: ["f2.example", "f1-home.example"], bookmarks: "", history: ["bay-home.example 2"],
                    notImported: ["pinned Finder files and folders", "live folders", "boosts"]),
                .init(
                    name: "Work",
                    spaces: [
                        .init(
                            name: "Work", pinned: "[Tools [Empty] r1.example] r2.example (r3.example|r4.example) [X [Y]] [Ref t5.example]",
                            today: "[Research t1.example t2.example] (t4.example|t3.example)")
                    ],
                    favourites: ["wf.example"], bookmarks: "", history: ["bay-work.example 1"], notImported: []),
            ],
            order: ["Work", "Solo", "Side", "Personal", "Again"])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Bay" }) else {
            record("bay import: a Bay data folder is found", false, "nothing detected")
            return
        }
        let names = browser.profiles.map { "\($0.key) \($0.name)" }.sorted()
        record(
            "bay import: each profile under the space whose id it is, a deleted space's folder stays out though a space reuses its id",
            names == ["Default Personal", "\(work) Work"], "\(names)")
        let spaces2 = browser.profiles.flatMap(\.spaces)
        let personal = spaces2.first { $0.name == "Personal" }, workSpace = spaces2.first { $0.name == "Work" }
        let row = workSpace?.pinned.first.flatMap { if case .folder(_, _, let inside) = $0 { inside.last } else { nil } }
        let named = row.flatMap { if case .tab(let tab) = $0 { tab.name } else { nil } }
        let stacked = workSpace?.pinned.contains { if case .split(_, .rows) = $0 { true } else { false } } == true
        record(
            "bay import: a symbol or emoji icon, a theme's colour or the preset's, a row's own name, a vertical split stacked",
            personal?.icon == "🏠" && workSpace?.icon == "briefcase.fill" && personal?.colors == [RGBA(hex: "#7873AF")!]
                && workSpace?.colors == [RGBA(hex: "#3A6073")!] && workSpace?.grain == 0.25 && named == "Mine" && stacked,
            "\(String(describing: personal?.icon)) \(String(describing: workSpace?.icon)) \(String(describing: personal?.colors)) "
                + "\(String(describing: workSpace?.colors)) \(String(describing: named)) \(stacked)")
        let archive = browser.profiles.flatMap { profile in profile.archive.map { "\(profile.name) \($0.spaceName) \($0.url)" } }.sorted()
        record(
            "bay import: cleaned-up tabs come into their space's profile, a private window's stay out",
            archive == ["Personal Bay https://c2.example/", "Work Work https://c1.example/"], "\(archive)")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .history])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("bay import: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")

        let file = lab.home.appending(path: "\(support)/session.json")
        try? session.replacingOccurrences(of: #""spaces":{"#, with: #""spaces":{"p-bad":{"id":7},"#).write(to: file, atomically: true, encoding: .utf8)
        let kept = ChromiumImport.detect(home: lab.home).first { $0.name == "Bay" }?.profiles.map(\.key) ?? []
        record("bay import: with a space unreadable, every profile folder still comes", kept.contains(gone) && kept.contains(work), "\(kept)")
    }
}
#endif
