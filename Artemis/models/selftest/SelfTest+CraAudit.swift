// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Cra data folder written from Cra's and chromium/chromium's own writers: Default and a space profile beside a tab
    /// container and an agent's throwaway profile, all four in Chromium's profile list; the bookmarks bar holds Cra's
    /// copy of its sidebar (meta info "cra.sidebar") next to a bookmark made in Chrome
    static func testCraAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Cra/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let work = "Profile 5E1F0000-0000-4000-8000-000000000001"
        let container = "Container C0A7A1E5-0000-4000-8000-000000000003"
        let agent = "Agent Clean 0A9E0000-0000-4000-8000-000000000001"

        // profile_manager.cc AddProfileToStorage lists every profile Cra loads; Cra names only Default and its profiles
        lab.put(
            """
            {"profile":{"info_cache":{
             "Default":{"name":"Default","is_using_default_name":false,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
             "\(work)":{"name":"Work","is_using_default_name":false,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
             "\(container)":{"name":"Person 3","is_using_default_name":true,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
             "\(agent)":{"name":"Person 4","is_using_default_name":true,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"}}}}
            """, "\(root)/Local State")
        // present once Cra seals with its own Keychain item rather than the mock keychain
        lab.put("", "\(root)/Cra Safe Storage")
        for folder in ["Default", work, container, agent] {
            lab.put(#"{"profile":{"name":"x","using_default_name":false}}"#, "\(root)/\(folder)/Preferences")
        }

        // bookmark_codec.cc; Cra's tree is a folder per space, its Favorites folder first, then the pinned tabs
        func node(_ id: Int, _ tag: String?) -> String {
            #""date_added":"\#(us)","date_last_used":"0","guid":"00000000-0000-4000-8000-\#(String(format: "%012d", id))","id":"\#(id)""#
                + (tag.map { #","meta_info":{"cra.sidebar":"\#($0)"}"# } ?? "")
        }
        func mark(_ id: Int, _ host: String, _ tag: String? = nil) -> String {
            #"{\#(node(id, tag)),"name":"\#(host)","type":"url","url":"https://\#(host)/"}"#
        }
        func folder(_ id: Int, _ name: String, _ tag: String?, _ children: [String]) -> String {
            #"{"children":[\#(children.joined(separator: ","))],\#(node(id, tag)),"date_modified":"\#(us)","name":"\#(name)","type":"folder"}"#
        }
        let space = folder(
            4, "Personal", "5A000000-0000-4000-8000-000000000001",
            [
                folder(5, "Favorites", "favorites:FA000000-0000-4000-8000-000000000001", [mark(6, "cra-fav.example", "F1")]),
                mark(7, "cra-pin.example", "P1"),
            ])
        lab.put(
            #"{"checksum":"0","roots":{"bookmark_bar":\#(folder(1, "Bookmarks bar", nil, [space, mark(8, "cra-made.example")])),"#
                + #""other":\#(folder(2, "Other bookmarks", nil, [mark(9, "cra-other.example")])),"synced":\#(folder(3, "Mobile bookmarks", nil, []))},"version":1}"#,
            "\(root)/Default/Bookmarks")

        let passphrase = Data("lab fixture passphrase".utf8)
        lab.chromiumHistory("\(root)/Default/History", now: us, [("cra-news.example", 3, 60, false)])
        lab.chromiumCookies("\(root)/Default/Cookies", now: us, passphrase: passphrase, [(".cra-app.example", "sess", "1", "", false)])
        lab.chromiumHistory("\(root)/\(work)/History", now: us, [("cra-work.example", 1, 120, false)])
        lab.chromiumHistory("\(root)/\(container)/History", now: us, [("cra-bank.example", 2, 30, false)])
        lab.chromiumCookies("\(root)/\(container)/Cookies", now: us, passphrase: passphrase, [(".cra-bank.example", "sid", "b", "", false)])
        lab.chromiumHistory("\(root)/\(agent)/History", now: us, [("cra-agent.example", 1, 30, false)])

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/VictorKildahl/cra@main: TabContainer.swift, MCPCleanProfile.swift, ProfileNames.swift, "
                + "SafeStorage.swift, sidebar_bookmarks.mm; github.com/chromium/chromium@main: profile_manager.cc, "
                + "bookmark_codec.cc, url_database.cc, sqlite_persistent_cookie_store.cc")
        let manifest = ImportManifest(
            browser: "Cra", truth: truth,
            profiles: [
                .init(
                    name: "Default",
                    bookmarks: "[Bookmarks bar [Personal [Favorites cra-fav.example] cra-pin.example] cra-made.example] "
                        + "[Other bookmarks cra-other.example]",
                    history: ["cra-news.example 3"], cookies: ["cra-app.example sess=1"], notImported: ["tab containers"]),
                .init(name: "Work", bookmarks: "", history: ["cra-work.example 1"], cookies: []),
            ])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Cra" }) else {
            record("cra audit: a Cra data folder is found", false, "nothing detected")
            return
        }
        record("cra audit: found as Cra's own app", browser.bundleID == "dk.kildahl.cra", browser.bundleID)
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager, taking: [.bookmarks, .history, .cookies])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("cra audit: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")
        await testCraContainers(manager: manager)
    }

    /// Cra's tab containers beside its sidebar.json: one a tab points at, one holding only cookies, a starter left
    /// unused, and an agent's throwaway profile
    private static func testCraContainers(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let support = "Library/Application Support/Cra", root = "\(support)/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let (bank, shop) = ("C0A7A1E5-0000-4000-8000-000000000003", "C0A7A1E5-0000-4000-8000-000000000004")
        let trip = "7A000000-0000-4000-8000-000000000001"
        let agent = "Agent Clean 0A9E0000-0000-4000-8000-000000000002"
        let folders = ["Default", "Container \(bank)", "Container \(shop)", "Container \(trip)", agent]
        let cards = folders.enumerated().map { n, folder in
            n == 0 ? #""Default":{"name":"Default","is_using_default_name":false}"# : #""\#(folder)":{"name":"Person \#(n + 1)","is_using_default_name":true}"#
        }
        lab.put(#"{"profile":{"info_cache":{\#(cards.joined(separator: ","))}}}"#, "\(root)/Local State")
        lab.put("", "\(root)/Cra Safe Storage")
        for folder in folders { lab.put(#"{"profile":{"name":"x","using_default_name":false}}"#, "\(root)/\(folder)/Preferences") }

        let passphrase = Data("lab fixture passphrase".utf8)
        for (folder, host, visits, cookie) in [
            ("Default", "cra2-home.example", 1, "a"), ("Container \(bank)", "cra2-bank.example", 2, "sid"), (agent, "cra2-agent.example", 1, "x"),
        ] {
            lab.chromiumHistory("\(root)/\(folder)/History", now: us, [(host, visits, 60, false)])
            lab.chromiumCookies("\(root)/\(folder)/Cookies", now: us, passphrase: passphrase, [(".\(host)", cookie, "1", "", false)])
        }
        lab.chromiumCookies("\(root)/Container \(trip)/Cookies", now: us, passphrase: passphrase, [(".cra2-trip.example", "t", "1", "", false)])

        // SidebarModel.swift: ItemData in Swift's own coding; a tab names its container by id
        func item(_ id: Int, _ data: String, _ children: [Int] = []) -> String {
            let list = children.map { #""1D000000-0000-4000-8000-\#(String(format: "%012d", $0))""# }.joined(separator: ",")
            return #"{"id":"1D000000-0000-4000-8000-\#(String(format: "%012d", id))","children":[\#(list)],"createdAt":"2024-01-01T00:00:00Z","data":\#(data)}"#
        }
        func tab(_ host: String, _ container: String? = nil) -> String {
            #"{"tab":{"_0":{"url":"https://\#(host)/","savedTitle":"\#(host)""# + (container.map { #","containerID":"\#($0)""# } ?? "") + "}}}"
        }
        let home = "5A000000-0000-4000-8000-000000000002"
        let items = [
            item(1, #"{"container":{"_0":{"pinned":{}}}}"#), item(2, #"{"container":{"_0":{"today":{}}}}"#, [3, 4]),
            item(3, tab("cra2-home.example")), item(4, tab("cra2-bank.example", bank)),
        ]
        lab.put(
            #"{"version":1,"spaceOrder":["\#(home)"],"spaces":[{"id":"\#(home)","title":"Home","#
                + #""pinnedContainerID":"1D000000-0000-4000-8000-000000000001","todayContainerID":"1D000000-0000-4000-8000-000000000002"}],"#
                + #""items":[\#(items.joined(separator: ","))],"tabContainers":[{"id":"\#(bank)","name":"Banking"},"#
                + #"{"id":"\#(shop)","name":"Shopping"},{"id":"\#(trip)","name":"Travel"}]}"#,
            "\(support)/sidebar.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/VictorKildahl/cra@main: TabContainer.swift, MCPCleanProfile.swift, SidebarModel.swift; "
                + "github.com/chromium/chromium@main: profile_manager.cc, url_database.cc, sqlite_persistent_cookie_store.cc")
        let manifest = ImportManifest(
            browser: "Cra", truth: truth,
            profiles: [
                .init(
                    name: "Default", spaces: [.init(name: "Home", today: "cra2-home.example")], history: ["cra2-home.example 1"],
                    cookies: ["cra2-home.example a=1"], notImported: []),
                .init(
                    name: "Banking", spaces: [.init(name: "Home", today: "cra2-bank.example")], history: ["cra2-bank.example 2"],
                    cookies: ["cra2-bank.example sid=1"], notImported: []),
                .init(name: "Travel", spaces: [], history: [], cookies: ["cra2-trip.example t=1"], notImported: []),
            ])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Cra" }) else {
            record("cra audit: a Cra data folder beside its sidebar is found", false, "nothing detected")
            return
        }
        let names = browser.profiles.map(\.name)
        record(
            "cra audit: a container in use comes as a profile under its Cra name; an unused one and an agent's do not",
            names == ["Default", "Banking", "Travel"], "\(names)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager, taking: [.spaces, .history, .cookies])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("cra audit: the containers' import is taken back", landed.model.tookBack, "\(landed.model.phase)")
    }
}
#endif
