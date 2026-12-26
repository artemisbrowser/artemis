// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// Crack's own store written from its writer code (SidebarModel.swift, Persistence.swift, SidebarStore.swift):
    /// favourites per profile, profile folders "Profile-<id>" that Local State may not list
    static func testCrackImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let support = "Library/Application Support/Crack", root = "\(support)/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let zero = "00000000-0000-0000-0000-000000000000"
        let workID = "5E1F0000-0000-4000-8000-0000000000C1", work = "Profile-\(workID)", ghostID = "6E000000-0000-4000-8000-0000000000C1"
        let gone = "Profile-7D000000-0000-4000-8000-0000000000C1"
        lab.put(#"{"profile":{"info_cache":{"Default":{"name":"Person 1","is_using_default_name":true},"\#(gone)":{"name":"Gone"}}}}"#, "\(root)/Local State")
        // a profile deleted in Crack leaves its folder, and Local State may still list it
        lab.chromiumHistory("\(root)/\(gone)/History", now: us, [("crack-gone.example", 1, 60, false)])
        lab.chromiumCookies("\(root)/\(gone)/Cookies", now: us, passphrase: Data("x".utf8), [(".crack-gone.example", "sid", "1", "", false)])
        for folder in ["Default", work, gone] {
            lab.put(#"{"profile":{"name":"x","using_default_name":false}}"#, "\(root)/\(folder)/Preferences")
        }
        lab.chromiumHistory("\(root)/Default/History", now: us, [("crack-news.example", 2, 60, false)])
        lab.chromiumHistory("\(root)/\(work)/History", now: us, [("crack-work.example", 1, 120, false)])
        // a node carrying Cra's tag stays: Crack writes no copy of its sidebar into the bookmarks bar
        lab.put(
            #"{"checksum":"0","roots":{"bookmark_bar":{"children":[{"date_added":"\#(us)","guid":"00000000-0000-4000-8000-000000000005","id":"5","#
                + #""meta_info":{"cra.sidebar":"x"},"name":"kept","type":"url","url":"https://crack-kept.example/"}],"date_added":"\#(us)","#
                + #""guid":"00000000-0000-4000-8000-000000000001","id":"1","name":"Bookmarks bar","type":"folder"}},"version":1}"#,
            "\(root)/Default/Bookmarks")

        var counter = 0
        func id() -> String {
            counter += 1
            return "1D000000-0000-4000-8000-\(String(format: "%012d", counter))"
        }
        var items: [String] = []
        func item(_ id: String, _ data: String, title: String? = nil, children: [String] = []) {
            let titleText = title.map { #""title":"\#($0)","# } ?? ""
            let list = children.map { "\"\($0)\"" }.joined(separator: ",")
            items.append(#"{"id":"\#(id)",\#(titleText)"children":[\#(list)],"isUnread":false,"createdAt":"2024-01-01T00:00:00Z","data":\#(data)}"#)
        }
        func tab(_ host: String, saved: String? = nil) -> String {
            #"{"tab":{"_0":{"url":"https://\#(host)/","savedURL":"https://\#(saved ?? host)/","savedTitle":"\#(host)","muted":false}}}"#
        }
        func box(_ kind: String, _ owner: String) -> String { #"{"container":{"_0":{"\#(kind)":{"spaceID":"\#(owner)"}}}}"# }
        let theme = ##""theme":{"colors":["#112233","#445566"],"intensity":0.8,"noise":0.15,"appearance":"auto"}"##
        func space(_ sid: String, _ title: String, profile: String, favs: String, pinned: [String], today: [String], icon: String) -> String {
            let (p, t) = (id(), id())
            item(p, box("pinned", sid), children: pinned)
            item(t, box("today", sid), children: today)
            return #"{"id":"\#(sid)","title":"\#(title)",\#(icon),\#(theme),"favoritesContainerID":"\#(favs)","pinnedContainerID":"\#(p)","#
                + #""todayContainerID":"\#(t)","createdAt":"2024-01-01T00:00:00Z","profileID":"\#(profile)"}"#
        }
        let (favMine, favWork, favOld, favGhost) = (id(), id(), id(), id())
        item(favGhost, box("favorites", ghostID))
        let (f1, wf, fo, p1, docs, d1, t1, split, s1, s2, w1) = (id(), id(), id(), id(), id(), id(), id(), id(), id(), id(), id())
        item(favMine, box("favorites", zero), children: [f1])
        item(favWork, box("favorites", workID), children: [wf])
        item(favOld, box("favorites", zero), children: [fo])
        item(f1, tab("f1.example"))
        item(wf, tab("wf.example"))
        item(fo, tab("f-old.example"))
        item(p1, tab("p1-now.example", saved: "p1.example"))
        item(docs, #"{"folder":{}}"#, title: "Docs", children: [d1])
        item(d1, tab("d1.example"))
        item(t1, tab("t1.example"), title: "My T1")
        item(split, #"{"split":{"_0":{"widthFactors":{},"orientation":"vertical"}}}"#, children: [s1, s2])
        item(s1, tab("s1.example"))
        item(s2, tab("s2.example"))
        item(w1, tab("w1.example"))
        let (g1, homeID, workSpace, sideID, oldID) = (id(), id(), id(), id(), id())
        item(g1, tab("g1.example"))
        let spaces = [
            space(homeID, "Home", profile: zero, favs: favOld, pinned: [p1, docs], today: [t1, split],
                icon: #""emoji":"","customIcon":{"symbol":{"_0":"house"}}"#),
            space(workSpace, "Work", profile: workID, favs: favWork, pinned: [], today: [w1], icon: #""emoji":"","customIcon":{"emoji":{"_0":"💼"}}"#),
            space(sideID, "Side", profile: ghostID, favs: favGhost, pinned: [], today: [g1], icon: #""emoji":"","customIcon":{"icon":{"_0":"star"}}"#),
        ]
        lab.put(
            #"{"version":2,"spaceOrder":["\#(workSpace)","\#(homeID)","\#(sideID)"],"spaces":[\#(spaces.joined(separator: ","))],"#
                + #""items":[\#(items.joined(separator: ","))],"profiles":[{"id":"\#(zero)","name":"Personal","favoritesContainerID":"\#(favMine)","#
                + #""searchEngine":"google"},{"id":"\#(workID)","name":"Work","favoritesContainerID":"\#(favWork)","searchEngine":"google"},"#
                + #"{"id":"\#(ghostID)","name":"Ghost","favoritesContainerID":"\#(favGhost)","searchEngine":"google"}]}"#,
            "\(support)/sidebar.json")
        func entry(_ host: String, _ at: String, space: String?) -> String {
            #"{"archivedAt":"\#(at)","reason":"manual","# + (space.map { #""sourceSpaceID":"\#($0)","# } ?? #""fromLittleWindow":true,"#)
                + #""item":{"id":"\#(id())","children":[],"isUnread":false,"createdAt":"2024-01-01T00:00:00Z","data":\#(tab(host))}}"#
        }
        lab.put("[\(entry("wa.example", "2023-11-14T22:13:20Z", space: workSpace)),\(entry("lw.example", "2023-11-14T22:15:00Z", space: nil)),"
                + "\(entry("old.example", "2023-11-14T22:16:40Z", space: oldID))]", "\(support)/archive.json")
        lab.put(
            #"[{"space":\#(space(oldID, "Old", profile: workID, favs: favWork, pinned: [], today: [], icon: #""emoji":"""#)),"#
                + #""archivedAt":"2024-01-01T00:00:00Z","originalIndex":2,"profileName":"Work","pinnedTabCount":0,"todayTabCount":0}]"#,
            "\(support)/archived-spaces.json")
        lab.put(#"{"boosts":[{"id":"B0000000-0000-4000-8000-000000000001"}]}"#, "\(support)/Boosts.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/April-June-August/Crack-Browser@56a67cb: SidebarModel.swift, Persistence.swift, SidebarStore.swift (MIT)")
        let manifest = ImportManifest(
            browser: "Crack", truth: truth,
            profiles: [
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Home", pinned: "p1.example [Docs d1.example]", today: "t1.example (s1.example|s2.example)"),
                        .init(name: "Side", today: "g1.example"),
                    ],
                    favourites: ["f1.example", "f-old.example"], bookmarks: "[Bookmarks bar crack-kept.example]", history: ["crack-news.example 2"],
                    notImported: ["spaces' picture icons", "boosts"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", today: "w1.example")], favourites: ["wf.example"], bookmarks: "",
                    history: ["crack-work.example 1"], notImported: ["archived spaces"]),
            ],
            order: ["Work", "Home", "Side"])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Crack" }) else {
            record("crack import: a Crack data folder is found", false, "nothing detected")
            return
        }
        record("crack import: found as Crack's own app, its keychain item named", browser.bundleID == "com.mayjunejuly.crack"
            && browser.keychain.first?.service == "Crack Safe Storage", "\(browser.bundleID) \(browser.keychain)")
        let names = browser.profiles.map { "\($0.key) \($0.name)" }
        record(
            "crack import: a profile folder Local State leaves out still comes, each under its Crack name; one with no folder renames nothing, "
                + "and a deleted profile's folder stays out",
            names == ["Default Personal", "\(work) Work"], "\(names)")
        let home = browser.profiles.first?.spaces.first, other = browser.profiles.last?.spaces.first
        let pin = home?.pinned.first.flatMap { if case .tab(let tab) = $0 { tab } else { nil } }
        let way = home?.today.last.flatMap { if case .split(_, let way) = $0 { way } else { nil } }
        record(
            "crack import: a pinned tab keeps its home, a stacked split stays stacked, a custom symbol or emoji is the icon",
            pin?.home == "https://p1.example/" && way == .rows && home?.icon == "house" && other?.icon == "💼",
            "\(String(describing: pin)) \(String(describing: way)) \(String(describing: home?.icon)) \(String(describing: other?.icon))")
        let archive = browser.profiles.flatMap { profile in profile.archive.map { "\(profile.name) \($0.spaceName) \($0.url)" } }
        record(
            "crack import: archived tabs come into their space's profile, an archived space's too, a Little Crack's page into Default",
            archive == ["Personal Crack https://lw.example/", "Work Work https://wa.example/", "Work Old https://old.example/"], "\(archive)")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .bookmarks, .history])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("crack import: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")

        let file = lab.home.appending(path: "\(support)/sidebar.json")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? text.replacingOccurrences(of: #""profiles":["#, with: #""profiles":[{"id":7},"#).write(to: file, atomically: true, encoding: .utf8)
        let kept = ChromiumImport.detect(home: lab.home).first { $0.name == "Crack" }?.profiles.map { "\($0.key) \($0.name)" } ?? []
        record(
            "crack import: with a profile row unreadable, every profile folder still comes and the rest still reads",
            kept == ["Default Personal", "\(gone) Gone", "\(work) Work"], "\(kept)")
    }
}
#endif
