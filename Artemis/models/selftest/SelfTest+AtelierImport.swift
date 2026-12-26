// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// an Atelier data folder written from Atelier's own writer code: two profiles with their partitions, session.json's
    /// windows with projects, groups, a split and a tab no space holds, pinned tabs, both bookmarks shapes, history and sealed cookies
    static func testAtelierImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Atelier", work = "a1b2c3d4e5f6"
        let now = Date().timeIntervalSince1970
        let us = (Int64(now) + 11_644_473_600) * 1_000_000, ms = Int64(now * 1000)
        let passphrase = Data("lab fixture passphrase".utf8)

        lab.put(
            #"{"version":1,"items":[{"id":"default","name":"Home","hue":"moss","createdAt":1},"#
                + #"{"id":"\#(work)","name":"Work","hue":"tide","createdAt":2},{"id":"../x","name":"Bad","hue":"fig","createdAt":3}]}"#,
            "\(root)/profiles.json")
        lab.chromiumCookies(
            "\(root)/Partitions/atelier-web/Network/Cookies", now: us, passphrase: passphrase, [(".at-home.example", "sid", "1", "", false)])
        lab.chromiumCookies(
            "\(root)/Partitions/atelier-profile-\(work)/Cookies", now: us, passphrase: passphrase, [(".at-work.example", "sid", "2", "", false)])
        lab.put(#"[{"url":"https://at-home.example/","title":"Home","visits":3,"lastVisit":\#(ms),"typed":1}]"#, "\(root)/history.json")
        lab.put(#"[{"url":"https://at-work.example/","title":"Work","visits":1,"lastVisit":\#(ms - 60000)}]"#, "\(root)/profiles/\(work)/history.json")
        func mark(_ host: String) -> String {
            #"{"kind":"bookmark","id":"b-\#(host)","title":"\#(host)","url":"https://\#(host)/","createdAt":1}"#
        }
        lab.put(
            #"{"version":2,"bar":[{"kind":"folder","id":"f1","title":"Reading","createdAt":1,"children":[\#(mark("r1.example"))]},"#
                + #"\#(mark("b1.example"))],"other":[\#(mark("o1.example"))]}"#, "\(root)/bookmarks.json")
        // the older flat list, all of it on the bar
        lab.put(#"[\#(mark("w1.example"))]"#, "\(root)/profiles/\(work)/bookmarks.json")
        lab.put(#"[{"url":"https://pin1.example/","title":"Pin"},{"url":"atelier://settings","title":"Settings"}]"#, "\(root)/pinned-tabs.json")
        lab.sql(
            "\(root)/workspace.sqlite",
            "CREATE TABLE projects (id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', "
                + "instructions TEXT NOT NULL DEFAULT '', files TEXT NOT NULL DEFAULT '[]', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);"
                + "INSERT INTO projects (id, name, color, created_at, updated_at) VALUES ('p1', 'Launch', 'fern', 1, 1);")

        func tab(_ host: String, pinned: Bool = false, group: String? = nil) -> String {
            let group = group.map { #""\#($0)""# } ?? "null"
            return #"{"url":"https://\#(host)/","title":"\#(host)","pinned":\#(pinned),"groupId":\#(group),"entries":[],"index":0}"#
        }
        func window(_ tabs: [String], extra: String) -> String {
            #"{"bounds":{"x":0,"y":0,"width":800,"height":600},"displayMode":"normal","sidebarOpen":true,"tabs":[\#(tabs.joined(separator: ","))],"#
                + #""activeIndex":0,\#(extra)}"#
        }
        let session =
            #"{"version":1,"windows":["#
            + window(
                [
                    tab("pin2.example", pinned: true), tab("a.example", group: "g1"), tab("b.example", group: "g1"), tab("c.example"),
                    tab("d.example"), tab("e.example"), tab("f.example"), tab("h.example"),
                ],
                extra: #""name":null,"split":{"primary":3,"secondary":4,"ratio":0.5},"groups":[{"id":"g1","name":"Reads","color":"berry","collapsed":true}],"#
                    + #""spaces":[{"projectId":null,"tabIndexes":[0,1,2,3,4],"activeIndex":0},{"projectId":"p1","tabIndexes":[5,6],"activeIndex":0}]"#)
            + "," + window([tab("w.example")], extra: #""name":null,"split":null,"groups":[],"profileId":"\#(work)""#)
            + "," + window([tab("g.example")], extra: #""name":null,"split":null,"groups":[],"spaces":[{"projectId":"p1","tabIndexes":[0],"activeIndex":0}]"#)
            + "]}"
        lab.put(session, "\(root)/session.json")
        lab.put(#"{"version":1,"apps":[{"id":"app1","name":"Mail","url":"https://mail.example/"}]}"#, "\(root)/web-apps.json")
        lab.put(#"{"customSearchEngines":[{"id":"ddg","name":"Duck","template":"https://duck.example/?q=%s"}]}"#, "\(root)/profile-settings.json")
        // Atelier's own writer: safeStorage.encryptString(JSON.stringify({v: 2, credentials, neverSave}))
        func credential(_ origin: String, _ user: String, _ secret: String) -> String {
            #"{"id":"\#(UUID().uuidString)","origin":"\#(origin)","username":"\#(user)","password":"\#(secret)","createdAt":1,"updatedAt":1,"lastUsedAt":null}"#
        }
        let vault = lab.url("\(root)/passwords/vault.bin")
        let credentials = [credential("https://vault-a.example", "ana", "fixture-1"), credential("http://localhost:3000", "bo", "fixture-2")]
        let plain = #"{"v":2,"credentials":[\#(credentials.joined(separator: ","))],"neverSave":["https://never.example"]}"#
        try? Data(lab.osCrypt(Array(plain.utf8), passphrase: passphrase)).write(to: vault)
        lab.put(#"{"version":1,"scriptsAllowed":false,"tweaks":[{"host":"news.example"}]}"#, "\(root)/tweaks.json")
        lab.put("{}", "\(root)/profiles/\(work)/Extensions/abc/manifest.json")
        lab.put("{}", "Library/Application Support/Summit/Partitions/atelier-web/Preferences")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/3SENN/atelier@3c78c66: sessionRestore.ts, windows.ts, workspace/spaces.ts, workspace/projects.ts, "
                + "profiles/store.ts, profiles/paths.ts, shared/bookmarks.ts, history.ts, tabState.ts, tweaks/store.ts (MPL-2.0)")
        let manifest = ImportManifest(
            browser: "Atelier", truth: truth,
            profiles: [
                .init(
                    name: "Home",
                    spaces: [
                        .init(name: "Home", today: "[Reads a.example b.example] (c.example|d.example) h.example"),
                        .init(name: "Launch", today: "e.example f.example g.example"),
                    ],
                    favourites: ["pin2.example", "pin1.example"], bookmarks: "[Bookmarks Bar [Reading r1.example] b1.example] [Other Bookmarks o1.example]",
                    history: ["at-home.example 3"], cookies: ["at-home.example sid=1"],
                    notImported: ["web apps", "search engines (Atelier gives them no keyword)", "site tweaks"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", today: "w.example")], favourites: [], bookmarks: "[Bookmarks Bar w1.example]",
                    history: ["at-work.example 1"], cookies: ["at-work.example sid=2"], notImported: ["extensions"]),
            ],
            order: ["Home", "Launch", "Work"])

        let found = AtelierImport.detect(home: lab.home)
        guard let browser = found.first(where: { $0.name == "Atelier" }) else {
            record("atelier import: an Atelier data folder is found", false, "\(found.map(\.name))")
            return
        }
        let summit = found.first { $0.name == "Summit" }
        record(
            "atelier import: both brandings found, each unlocked with its own Keychain item, a bad profile id left out",
            browser.keychain == [KeychainItem(service: "Atelier Safe Storage", account: nil)]
                && summit?.keychain == [KeychainItem(service: "Summit Safe Storage", account: nil)] && summit?.bundleID == "dev.summit.browser"
                && browser.profiles.map(\.key) == ["default", work],
            "\(found.map { "\($0.name) \($0.keychain)" }) \(browser.profiles.map(\.key))")
        let launch = browser.profiles.first?.spaces.first { $0.name == "Launch" }
        record("atelier import: a project's colour", launch?.colors == [RGBA(hex: "3D8A4E")!], "\(String(describing: launch?.colors))")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager,
            taking: [.spaces, .favourites, .bookmarks, .history, .cookies, .passwords])
        let hosts = { PasswordStore.shared.logins.map(\.host).filter { ["vault-a.example", "localhost"].contains($0) }.sorted() }
        record("atelier import: the vault's passwords land, a local http one too", hosts() == ["localhost", "vault-a.example"], "\(hosts())")
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("atelier import: the import is taken back, passwords too", landed.model.tookBack && hosts().isEmpty, "\(landed.model.phase)")
        BrowserKeychain.labPassphrase = passphrase
        let opened = AtelierImport.logins(vault, key: (try? BrowserKeychain.key(for: [], browser: "Atelier")) ?? Data())
        BrowserKeychain.labPassphrase = Data("another passphrase".utf8)
        let wrong = AtelierImport.logins(vault, key: (try? BrowserKeychain.key(for: [], browser: "Atelier")) ?? Data())
        BrowserKeychain.labPassphrase = nil
        record("atelier import: the vault opens only with its own key", opened?.count == 2 && wrong == nil, "\(String(describing: opened?.count)) \(String(describing: wrong?.count))")

        try? Data("{".utf8).write(to: lab.home.appending(path: "\(root)/session.json"))
        try? Data("{}".utf8).write(to: vault)
        let kept = AtelierImport.detect(home: lab.home).first { $0.name == "Atelier" }
        record(
            "atelier import: with session.json and the vault unreadable, every profile still comes and the sheet says so",
            kept?.profiles.count == 2 && kept?.profiles.first?.unreadable == ["passwords", "open tabs"] && kept?.profiles.first?.logins == nil,
            "\(String(describing: kept?.profiles.map { "\($0.key) \($0.unreadable)" }))")
    }
}
#endif
