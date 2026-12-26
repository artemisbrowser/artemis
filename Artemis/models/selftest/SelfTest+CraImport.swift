// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// Cra's own sidebar store written from its writer code (SidebarModel.swift, TabContainer.swift, SidebarStore's
    /// document(withItems:)) beside a Chromium folder whose bookmarks bar holds Cra's tagged copy of the sidebar
    static func testCraImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let support = "Library/Application Support/Cra", root = "\(support)/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let workID = "5E1F0000-0000-4000-8000-000000000001", work = "Profile \(workID)"
        let bank = "CC000000-0000-4000-8000-000000000001", unused = "CC000000-0000-4000-8000-000000000002"
        lab.put(
            """
            {"profile":{"info_cache":{
             "Default":{"name":"Default","is_using_default_name":false},
             "\(work)":{"name":"Work","is_using_default_name":false},
             "Container \(bank)":{"name":"Person 3","is_using_default_name":true}}}}
            """, "\(root)/Local State")
        for folder in ["Default", work, "Container \(bank)"] {
            lab.put(#"{"profile":{"name":"x","using_default_name":false}}"#, "\(root)/\(folder)/Preferences")
        }
        lab.chromiumHistory("\(root)/Default/History", now: us, [("cra-news.example", 3, 60, false)])
        lab.chromiumHistory("\(root)/\(work)/History", now: us, [("cra-work.example", 1, 120, false)])

        // sidebar_bookmarks.mm: Cra's nodes carry meta info "cra.sidebar"; one made in Chrome can sit inside its folder
        func node(_ id: Int, _ tag: String?) -> String {
            #""date_added":"\#(us)","guid":"00000000-0000-4000-8000-\#(String(format: "%012d", id))","id":"\#(id)""#
                + (tag.map { #","meta_info":{"cra.sidebar":"\#($0)"}"# } ?? "")
        }
        func mark(_ id: Int, _ host: String, _ tag: String? = nil) -> String {
            #"{\#(node(id, tag)),"name":"\#(host)","type":"url","url":"https://\#(host)/"}"#
        }
        func shelf(_ id: Int, _ name: String, _ tag: String?, _ children: [String]) -> String {
            #"{"children":[\#(children.joined(separator: ","))],\#(node(id, tag)),"name":"\#(name)","type":"folder"}"#
        }
        let home = shelf(4, "Home", "5A000000-0000-4000-8000-000000000001", [mark(5, "p1.example", "P1"), mark(6, "mine-in-cra.example")])
        lab.put(
            #"{"checksum":"0","roots":{"bookmark_bar":\#(shelf(1, "Bookmarks bar", nil, [home, mark(7, "cra-made.example")])),"#
                + #""other":\#(shelf(2, "Other bookmarks", nil, [mark(8, "cra-other.example")])),"synced":\#(shelf(3, "Mobile", nil, []))},"version":1}"#,
            "\(root)/Default/Bookmarks")

        // SidebarModel.swift: ItemData in Swift's own coding, dates ISO 8601, spaces own three container items
        var counter = 0
        func id() -> String {
            counter += 1
            return "1D000000-0000-4000-8000-\(String(format: "%012d", counter))"
        }
        var items: [String] = []
        @discardableResult func item(_ id: String, _ parent: String?, _ data: String, title: String? = nil, children: [String] = [], extra: String = "") -> String {
            let parentText = parent.map { #""parentID":"\#($0)","# } ?? ""
            let titleText = title.map { #""title":"\#($0)","# } ?? ""
            let list = children.map { "\"\($0)\"" }.joined(separator: ",")
            items.append(#"{"id":"\#(id)",\#(parentText)\#(titleText)"children":[\#(list)],"isUnread":false,"createdAt":"2024-01-01T00:00:00Z","data":\#(data)\#(extra)}"#)
            return id
        }
        func tab(_ host: String, saved: String? = nil, container: String? = nil) -> String {
            let url = host.isEmpty ? "about:blank" : "https://\(host)/"
            let savedURL = saved.map { "https://\($0)/" } ?? url
            return #"{"tab":{"_0":{"url":"\#(url)","savedURL":"\#(savedURL)","savedTitle":"\#(host)","muted":false"#
                + (container.map { #","containerID":"\#($0)""# } ?? "") + "}}}"
        }
        let folder = #"{"folder":{}}"#
        func box(_ kind: String, _ space: String) -> String { #"{"container":{"_0":{"\#(kind)":{"spaceID":"\#(space)"}}}}"# }
        func space(_ sid: String, _ title: String, profile: String?, favs: [String], pinned: [String], today: [String], look: String) -> String {
            let (f, p, t) = (id(), id(), id())
            item(f, nil, box("favorites", sid), children: favs)
            item(p, nil, box("pinned", sid), children: pinned)
            item(t, nil, box("today", sid), children: today)
            return #"{"id":"\#(sid)","title":"\#(title)",\#(look),"favoritesContainerID":"\#(f)","pinnedContainerID":"\#(p)","todayContainerID":"\#(t)","createdAt":"2024-01-01T00:00:00Z""#
                + (profile.map { #","profileID":"\#($0)""# } ?? "") + "}"
        }
        let theme = ##""theme":{"colors":["#FF0000","#00FF00"],"intensity":1,"noise":0.25,"appearance":"auto"}"##
        let (homeID, workSpace, emptyID, blankID) = ("5A000000-0000-4000-8000-000000000001", id(), id(), id())
        let (f1, f1b, f2, wf) = (id(), id(), id(), id())
        item(f1, nil, tab("f1.example"))
        item(f1b, nil, tab("f1.example"))
        item(f2, nil, tab("f2.example"))
        item(wf, nil, tab("wf.example"))
        let (p1, docs, d1, feed, lf1) = (id(), id(), id(), id(), id())
        item(p1, nil, tab("p1-now.example", saved: "p1.example"))
        item(docs, nil, folder, title: "Docs", children: [d1, feed])
        item(d1, docs, tab("d1.example"))
        item(feed, docs, folder, title: "Feed", children: [lf1], extra: #","liveFolder":{"url":"https://feed.example/rss"}"#)
        item(lf1, feed, tab("lf1.example"))
        let (t1, split, s1, s2, blank, banked, w1, b1) = (id(), id(), id(), id(), id(), id(), id(), id())
        item(t1, nil, tab("t1.example"), title: "My T1")
        item(split, nil, #"{"split":{"_0":{"widthFactors":[],"orientation":"vertical"}}}"#, children: [s1, s2])
        item(s1, split, tab("s1.example"))
        item(s2, split, tab("s2.example"))
        item(blank, nil, tab(""))
        item(banked, nil, tab("bank.example", container: bank))
        item(w1, nil, tab("w1.example"))
        item(b1, nil, tab("blank-window.example"))
        let (ghostID, ghostSpace, loop, inner, lt, g1) = ("6E000000-0000-4000-8000-000000000001", id(), id(), id(), id(), id())
        item(loop, nil, folder, title: "Loop", children: [inner])
        item(inner, loop, folder, title: "Inner", children: [lt, loop])
        item(lt, inner, tab("lt.example"))
        item(g1, nil, tab("g1.example"))
        let spaces = [
            space(homeID, "Home", profile: nil, favs: [f1], pinned: [p1, docs], today: [t1, split, blank, banked], look: #""emoji":"🏠",\#(theme)"#),
            space(workSpace, "Work", profile: workID, favs: [wf], pinned: [], today: [w1],
                look: #""emoji":"","symbol":"briefcase","iconImage":"AA==","defaultContainerID":"\#(unused)",\#(theme)"#),
            space(emptyID, "Empty", profile: nil, favs: [f1b, f2], pinned: [], today: [], look: #""emoji":"",\#(theme)"#),
            space(blankID, "Blank", profile: nil, favs: [], pinned: [], today: [b1], look: #""emoji":"","standaloneWindowID":"\#(id())",\#(theme)"#),
            space(ghostSpace, "Ghost", profile: ghostID, favs: [], pinned: [loop], today: [g1], look: #""emoji":"",\#(theme)"#),
        ]
        items.append(#"{"id":"\#(id())","bogus":true}"#)
        lab.put(
            #"{"version":1,"spaceOrder":["\#(homeID)","\#(workSpace)","\#(emptyID)"],"spaces":[\#(spaces.joined(separator: ","))],"#
                + #""items":[\#(items.joined(separator: ","))],"profiles":[{"id":"\#(workID)","name":"Work"},{"id":"\#(ghostID)","name":"Ghost"}],"#
                + #""tabContainers":[{"id":"\#(bank)","name":"Bank","color":"green"},{"id":"\#(unused)","name":"Spare","color":"red"}]}"#,
            "\(support)/sidebar.json")
        lab.put(#"{"sharedFavorites":false}"#, "\(support)/settings.json")
        func archived(_ host: String, _ space: String, _ at: String) -> String {
            #"{"archivedAt":"\#(at)","reason":"manual","sourceSpaceID":"\#(space)","wasPinned":false,"#
                + #""item":{"id":"\#(id())","children":[],"isUnread":false,"createdAt":"2024-01-01T00:00:00Z","data":\#(tab(host))}}"#
        }
        lab.put(
            "[\(archived("a1.example", homeID, "2023-11-14T22:13:20Z")),\(archived("wa.example", workSpace, "2023-11-14T22:15:00Z")),"
                + #"{"archivedAt":"2023-11-14T22:16:40Z","reason":"manual","wasPinned":false,"sourceProfile":"\#(workID)","#
                + #""item":{"id":"\#(id())","children":[],"isUnread":false,"createdAt":"2024-01-01T00:00:00Z","data":\#(tab("lw.example"))}}]"#,
            "\(support)/archive.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/VictorKildahl/cra@8a1b537: SidebarModel.swift, TabContainer.swift, SidebarStore.swift, "
                + "Persistence.swift, sidebar_bookmarks.mm (MIT)")
        let manifest = ImportManifest(
            browser: "Cra", truth: truth,
            profiles: [
                .init(
                    name: "Default",
                    spaces: [
                        .init(name: "Home", pinned: "p1.example [Docs d1.example [Feed lf1.example]]", today: "t1.example (s1.example|s2.example)"),
                        .init(name: "Empty"),
                        .init(name: "Ghost", pinned: "[Loop [Inner lt.example]]", today: "g1.example"),
                    ],
                    favourites: ["f1.example", "f2.example"],
                    bookmarks: "[Bookmarks bar mine-in-cra.example cra-made.example] [Other bookmarks cra-other.example]",
                    history: ["cra-news.example 3"],
                    notImported: [
                        "live folders (their pages come as a plain folder)", "blank windows", "each space's own favourites (they come as one set)",
                    ]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", today: "w1.example")], favourites: ["wf.example"], bookmarks: "",
                    history: ["cra-work.example 1"], notImported: ["spaces' picture icons"]),
                .init(name: "Bank", spaces: [.init(name: "Home", today: "bank.example")], favourites: [], bookmarks: "", history: [], notImported: []),
            ],
            order: ["Home", "Home", "Work", "Empty", "Ghost"])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Cra" }) else {
            record("cra import: a Cra data folder is found", false, "nothing detected")
            return
        }
        let main = browser.profiles.first { $0.key == "Default" }, other = browser.profiles.first { $0.key == work }
        let homeSpace = main?.spaces.first
        let pin = homeSpace?.pinned.first.flatMap { if case .tab(let tab) = $0 { tab } else { nil } }
        let named = homeSpace?.today.first.flatMap { if case .tab(let tab) = $0 { tab.name } else { nil } }
        record(
            "cra import: a pinned tab keeps its saved page as home, a renamed tab its name",
            pin?.url == "https://p1-now.example/" && pin?.home == "https://p1.example/" && named == "My T1", "\(String(describing: pin)) \(String(describing: named))")
        record(
            "cra import: a space keeps its emoji or symbol, its theme's colours and grain",
            homeSpace?.icon == "🏠" && homeSpace?.colors.count == 2 && homeSpace?.grain == 0.25 && other?.spaces.first?.icon == "briefcase",
            "\(String(describing: homeSpace?.icon)) \(String(describing: homeSpace?.colors)) \(String(describing: other?.spaces.first?.icon))")
        let archive = browser.profiles.flatMap { profile in profile.archive.map { "\(profile.name) \($0.spaceName) \($0.url) \(Int($0.archivedAt.timeIntervalSince1970))" } }
        record(
            "cra import: archived tabs come into their space's profile, a Little Window's into its own; an unreadable row is counted",
            archive == [
                "Default Home https://a1.example/ 1700000000", "Work Work https://wa.example/ 1700000100", "Work Cra https://lw.example/ 1700000200",
            ] && main?.unreadable == ["1 of its tabs"],
            "\(archive) \(String(describing: main?.unreadable))")
        let supportURL = lab.url(support)
        let uses = CraSidebar.read(supportURL, bundleID: browser.bundleID)?.containers ?? [:]
        record(
            "cra import: the containers a tab or a space points at are named for the profile step",
            uses == ["Container \(bank)": "Bank", "Container \(unused)": "Spare"], "\(uses)")
        let apart = CraSidebar.read(supportURL, apart: ["Container \(bank)"], bundleID: browser.bundleID)?.layouts
        let lifted = apart?["Container \(bank)"]?.spaces.map { "\($0.name) \($0.today.count)" }
        let left = apart?["Default"]?.spaces.first?.today.count
        record(
            "cra import: a container that comes apart takes its tabs out of their space into its own copy of it",
            lifted == ["Home 1"] && left == 2, "\(String(describing: lifted)) \(String(describing: left))")

        let broken = LabHome()
        defer { broken.remove() }
        broken.put(#"{"profile":{"info_cache":{"Default":{"name":"Default"}}}}"#, "\(root)/Local State")
        broken.put(#"{"profile":{"name":"x"}}"#, "\(root)/Default/Preferences")
        broken.put(#"{"checksum":"0","roots":{"bookmark_bar":\#(shelf(1, "Bookmarks bar", nil, [home])),"other":\#(shelf(2, "Other", nil, []))},"version":1}"#, "\(root)/Default/Bookmarks")
        broken.put("{not json", "\(support)/sidebar.json")
        let fallback = ChromiumImport.detect(home: broken.home).first { $0.name == "Cra" }?.profiles.first
        let kept = fallback?.bookmarks.first.flatMap { if case .folder(_, _, let inside) = $0 { inside.first } else { nil } }
            .flatMap { if case .folder(let name, _, let inside) = $0 { "\(name) \(inside.count)" } else { nil } }
        record(
            "cra import: an unreadable sidebar.json is named and Cra's bookmarks copy stays the way its pins come",
            fallback?.unreadable == ["spaces and open tabs"] && kept == "Home 2", "\(String(describing: fallback?.unreadable)) \(String(describing: kept))")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .bookmarks, .history])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("cra import: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")
    }
}
#endif
