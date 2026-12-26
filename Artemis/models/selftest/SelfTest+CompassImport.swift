// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Compass data folder written from Compass's own writer code: each profile's "Compass Sidebar.json" (version 2 and
    /// the older single-space version 1) with Pinned, Today, favourites and archive, and the switcher's order across profiles
    static func testCompassImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Compass"
        let (home, side, work) = ("5a000000-0000-4000-8000-00000000000a", "5a000000-0000-4000-8000-00000000000b", "5a000000-0000-4000-8000-00000000000c")
        lab.put(#"{"profile":{"info_cache":{"Default":{"name":"Me"},"Profile 1":{"name":"Work"}}}}"#, "\(root)/Local State")
        lab.put(#"{"version":1,"profiles":["Default","Profile 1"],"order":["\#(work)","\#(side)","\#(home)"]}"#, "\(root)/Compass Spaces.json")
        for folder in ["Default", "Profile 1"] { lab.put("{}", "\(root)/\(folder)/Preferences") }
        // never read: rooms and sync state
        lab.put(#"{"rooms":[{"url":"https://rooms.example/"}]}"#, "\(root)/Default/Compass Rooms.json")
        lab.put(#"{"tabs":[{"url":"https://sync.example/"}]}"#, "\(root)/Default/Compass Sync/state.json")

        func tab(_ host: String, _ extra: String = "") -> String { #"{"type":"tab","title":"\#(host)","url":"https://\#(host)/"\#(extra)}"# }
        // sidebar_serializer.cc SerializeSpaceList / SerializeSpace / SerializeNode / SerializeArchive
        let homeSpace =
            #"{"id":"\#(home)","name":"Home","color":"purple","icon":{"emoji":"🏠"},"archive_after_hours":12,"pinned":["#
            + #"{"type":"folder","title":"Tools","collapsed":false,"children":["#
            + tab("r1-now.example", #","custom_title":"Mine","saved_url":"https://r1-home.example/","saved_title":"R1""#)
            + #",{"type":"folder","title":"Empty","collapsed":true,"children":[]}]},"#
            + #"{"type":"tab","title":"New Tab","url":"chrome://newtab/"},"#
            + #"{"type":"split","layout":"stacked","shares":[0.5,0.5],"children":[\#(tab("p1.example")),\#(tab("p2.example"))]},"#
            + #"{"type":"folder","title":"Inbox","live":{"plugin":"rss","config":{},"source":"x","sha256":"y"},"#
            + #""children":[\#(tab("lv.example", #","live_item":"k1""#))]}],"today":["#
            + tab("t1.example") + #",{"type":"folder","title":"Group","tab_tree":true,"children":[\#(tab("t2.example"))]},"#
            + #"{"type":"split","children":[\#(tab("t3.example"))]},"#
            + #"{"type":"split","layout":"grid","children":[\#(["t4", "t5", "t6", "t7", "t8"].map { tab("\($0).example") }.joined(separator: ","))]}],"#
            + #""archive":[{"id":"ar-1","archived_at":"13350000000000000","tabs":[{"title":"c1","url":"https://c1.example/"}]}]}"#
        let sideSpace =
            ##"{"id":"\##(side)","name":"Side","color":"blue","gradient":["#3a6073","green"],"grain":0.25,"icon":{"symbol":"home-2"},"##
            + #""local_only":true,"pinned":[],"today":[],"archive":[]}"#
        let sidebar =
            #"{"version":2,"active":"\#(home)","spaces":[\#(homeSpace),\#(sideSpace)],"favorites":["#
            + tab("f1-now.example", #","saved_url":"https://f1-home.example/""#) + #",{"type":"folder","title":"x","children":[]}],"#
            + #""link_rules":[{"domain":"news.example","space":"\#(side)"}]}"#
        lab.put(sidebar, "\(root)/Default/Compass Sidebar.json")
        lab.put(
            #"{"version":1,"id":"\#(work)","name":"Work","pinned":[\#(tab("wp.example"))],"today":[\#(tab("w1.example"))],"favorites":[\#(tab("wf.example"))]}"#,
            "\(root)/Profile 1/Compass Sidebar.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/Compass-Browser/Compass@d04e289: browser/sidebar/sidebar_serializer.cc, space_model.h, "
                + "browser/window_sync/space_service.cc, space_directory.cc (BSD-3-Clause)")
        let manifest = ImportManifest(
            browser: "Compass", truth: truth,
            profiles: [
                .init(
                    name: "Me",
                    spaces: [
                        .init(name: "Side"),
                        .init(
                            name: "Home", pinned: "[Tools* r1-home.example [Empty]] (p1.example|p2.example)",
                            today: "t1.example [Group* t2.example] t3.example (t4.example|t5.example|t6.example|t7.example)"),
                    ],
                    favourites: ["f1-home.example"],
                    notImported: ["spaces' icons from Compass's own set", "live folders", "sites set to open in a space"]),
                .init(name: "Work", spaces: [.init(name: "Work", pinned: "wp.example", today: "w1.example")], favourites: ["wf.example"], notImported: []),
            ],
            order: ["Work", "Side", "Home"])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Compass" }) else {
            record("compass import: a Compass data folder is found", false, "nothing detected")
            return
        }
        let spaces = browser.profiles.flatMap(\.spaces)
        let homeRead = spaces.first { $0.name == "Home" }, sideRead = spaces.first { $0.name == "Side" }
        let row = homeRead?.pinned.first.flatMap { if case .folder(_, _, let inside) = $0 { inside.first } else { nil } }
        let named = row.flatMap { if case .tab(let tab) = $0 { tab.name } else { nil } }
        let stacked = homeRead?.pinned.contains { if case .split(_, .rows) = $0 { true } else { false } } == true
        record(
            "compass import: an emoji icon, a palette colour, a gradient going on from it, grain, a row's own name, a stacked split",
            homeRead?.icon == "🏠" && sideRead?.icon == nil && homeRead?.colors == [RGBA(hex: "#8B5CF6")!]
                && sideRead?.colors == [RGBA(hex: "#3B82F6")!, RGBA(hex: "#3A6073")!, RGBA(hex: "#22C55E")!] && sideRead?.grain == 0.25 && named == "Mine" && stacked,
            "\(String(describing: homeRead?.icon)) \(String(describing: sideRead?.icon)) \(String(describing: homeRead?.colors)) "
                + "\(String(describing: sideRead?.colors)) \(String(describing: sideRead?.grain)) \(String(describing: named)) \(stacked)")
        let archive = browser.profiles.flatMap { profile in profile.archive.map { "\(profile.name) \($0.spaceName) \($0.url) \(Int($0.archivedAt.timeIntervalSince1970))" } }
        record(
            "compass import: an archived tab comes into its space's profile with its time",
            archive == ["Me Home https://c1.example/ 1705526400"], "\(archive)")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("compass import: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")

        let file = lab.home.appending(path: "\(root)/Default/Compass Sidebar.json")
        try? sidebar.replacingOccurrences(of: #""today":[{"type":"tab","title":"t1"#, with: #""today":[{"type":"tab","url":7},{"type":"tab","title":"t1"#)
            .write(to: file, atomically: true, encoding: .utf8)
        let lost = ChromiumImport.detect(home: lab.home).first { $0.name == "Compass" }?.profiles.first { $0.key == "Default" }
        record(
            "compass import: a row that can't be read is counted, the rest still comes",
            lost?.unreadable == ["1 of its tabs"] && lost?.spaces.first { $0.name == "Home" }?.today.count == 4,
            "\(String(describing: lost?.unreadable)) \(String(describing: lost?.spaces.first { $0.name == "Home" }?.today.count))")

        try? "{\"version\":2,".write(to: file, atomically: true, encoding: .utf8)
        let broken = ChromiumImport.detect(home: lab.home).first { $0.name == "Compass" }?.profiles
        let me = broken?.first { $0.key == "Default" }, other = broken?.first { $0.key == "Profile 1" }
        record(
            "compass import: an unreadable sidebar file is said, its notes go, another profile still reads",
            me?.unreadable == ["spaces and open tabs"] && me?.notImported.isEmpty == true && me?.spaces.isEmpty == true
                && other?.spaces.map(\.name) == ["Work"],
            "\(String(describing: me?.unreadable)) \(String(describing: me?.notImported)) \(String(describing: other?.spaces.map(\.name)))")
    }
}
#endif
