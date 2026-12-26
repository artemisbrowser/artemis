// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Kudium data folder from Kudium's own writer code: Local Storage spaces, tabs and quick tabs through our LevelDB
    /// writer, three sealed cookie jars, per-visit history, per-login site settings and its sealed stores
    static func testKudiumImport(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        typealias W = LevelDBWriter
        let root = "Library/Application Support/Kudium Browser", storage = "\(root)/Local Storage/leveldb", origin = "file://"
        let now = Date().timeIntervalSince1970
        let us = (Int64(now) + 11_644_473_600) * 1_000_000, ms = Int64(now * 1000)
        let passphrase = Data("lab fixture passphrase".utf8)

        let spaces =
            #"[{"id":"default","name":"Home","color":"iris","iconEmoji":"🏠","folders":[{"id":"c1","name":"Reading"}]},"#
            + ##"{"id":"s2","name":"Work","color":"blue","customColor":"#3366CC","folders":[]}]"##
        func app(_ id: String, _ url: String, _ position: Int, _ extra: String = "") -> String {
            #"{"id":"\#(id)","name":"\#(id)","url":"\#(url)","icon":"","position":\#(position)\#(extra)}"#
        }
        let apps =
            "["
            + [
                app("t1", "https://k1.example/", 0, #","spaceId":"default","sessionId":"g1","sessionName":"Mail","folderId":"c1""#),
                app("t2", "https://k2.example/", 1, #","spaceId":"default","sessionId":"g1","sessionName":"Mail","folderId":"c1""#),
                app("t3", "https://k3.example/", 2, #","spaceId":"default","sessionId":"g3","favorite":true,"favoriteOrder":1"#),
                app("t4", "kudium://settings", 3, #","spaceId":"default""#),
                app("t5", "https://k5.example/", 4, #","spaceId":"default","archived":true"#),
                app("t6", "https://k6.example/", 5, #","spaceId":"s2","pinned":false,"tabFavorite":true,"tabFavoriteOrder":0"#),
                app("t7", "https://k7.example/", -1, ""),
                app("t8", "https://k8.example/", 6, #","spaceId":"ghost""#),
                app("t9", "https://k9.example/", 7, #","spaceId":"default","pinned":"yes""#),
                app("t10", "https://k10.example/", 8, #","spaceId":"""#),
            ].joined(separator: ",") + "]"
        let quick = "[" + app("q1", "https://kq.example/", 0, #","sessionId":"quick:default","spaceId":"default""#) + "]"
        let engines =
            #"[{"id":"duckduckgo","name":"DuckDuckGo","keyword":"ddg","url":"https://duckduckgo.com/?q=%s"},"#
            + #"{"id":"wiki","name":"Wiki","keyword":"kw","url":"https://kwiki.example/?s=%s"},{"id":"nokw","name":"No","url":"https://no.example/?q=%s"}]"#
        let table = W.table(
            [
                (Array("VERSION".utf8), 1, Array("1".utf8)), (W.key(origin, "kudiumbrowser-spaces"), 2, W.utf16(spaces)),
                (W.key(origin, "user_apps"), 3, W.latin1("[" + app("old", "https://stale.example/", 0) + "]")),
            ], snappy: true)
        try? Data(table).write(to: lab.url("\(storage)/000005.ldb"))
        let log = W.log([
            W.batch(10, [(W.key(origin, "user_apps"), W.latin1(apps)), (W.key(origin, "kudiumbrowser-quick-tabs"), W.latin1(quick))]),
            W.batch(12, [(W.key(origin, "kudiumbrowser-search-engines"), W.latin1(engines))]),
        ])
        try? Data(log).write(to: lab.url("\(storage)/000006.log"))
        lab.put("not ours", "\(storage)/LOCK")

        // the same cookie in two jars: the later sign-in wins, and on a tie the jar sorted first
        lab.chromiumCookies(
            "\(root)/Partitions/kudiumbrowser-alpha/Cookies", now: us - 5_000_000, passphrase: passphrase,
            [("k-both.example", "sid", "older", "", false), ("k-tie.example", "tie", "alpha", "", false)])
        lab.chromiumCookies(
            "\(root)/Partitions/kudiumbrowser-beta/Network/Cookies", now: us, passphrase: passphrase, [("k-both.example", "sid", "newer", "", false)])
        lab.chromiumCookies(
            "\(root)/Partitions/kudiumbrowser-gamma/Network/Cookies", now: us - 5_000_000, passphrase: passphrase,
            [("k-tie.example", "tie", "gamma", "", false)])

        func visit(_ host: String, _ at: Int64) -> String {
            #"{"id":"\#(UUID().uuidString)","title":"\#(host)","url":"https://\#(host)/","visitedAt":\#(at),"profile":"g1"}"#
        }
        lab.put(
            "[" + [visit("k-h2.example", ms - 90000), visit("k-h1.example", ms - 60000), visit("k-h1.example", ms - 30000), visit("k-h1.example", ms)]
                .joined(separator: ",") + "]", "\(root)/browsing-history.json")
        lab.put(
            #"{"[\"g1\",\"https://p.example\"]":{"permissions":{"notifications":"block","camera":"allow","midi":null},"muted":false},"#
                + #""[\"g2\",\"https://p.example\"]":{"permissions":{"notifications":"allow","camera":"allow","geolocation":"block","midi":"block"},"muted":false},"#
                + #""[\"g2\",\"kudium://x\"]":{"permissions":{"camera":"block"},"muted":false}}"#, "\(root)/site-settings.json")
        lab.put(#"{"version":1,"salt":"x","entries":"sealed"}"#, "\(root)/password-manager/vault.json")
        lab.put("sealed", "\(root)/notes.bin")
        lab.put("sealed", "\(root)/email.bin")
        lab.put("[]", "\(root)/extensions.json")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/kudium/web-browser@7fea755: utils/SpaceManager.ts, utils/quickTabs.ts, utils/groups.ts, browser/searchEngines.ts, "
                + "main/history.ts, main/siteSettings.ts (MIT)")
        let manifest = ImportManifest(
            browser: "Kudium", truth: truth,
            profiles: [
                .init(
                    name: "Kudium",
                    spaces: [
                        .init(name: "Home", pinned: "[Reading* [Mail* k1.example k2.example]] k7.example k10.example", today: "kq.example"),
                        .init(name: "Work", today: "k6.example"),
                        .init(name: "Kudium", pinned: "k8.example"),
                    ],
                    favourites: ["k6.example", "k3.example"], history: ["k-h1.example 3", "k-h2.example 1"],
                    cookies: ["k-both.example sid=newer", "k-tie.example tie=alpha"], searches: ["kw https://kwiki.example/?s=%s"],
                    permissions: ["https://p.example camera true", "https://p.example location false", "https://p.example notifications false"],
                    notImported: ["search engines with no keyword", "passwords and passkeys (behind Kudium's master password)", "notes", "email"]),
            ],
            order: ["Home", "Work", "Kudium"])

        guard let browser = KudiumImport.detect(home: lab.home).first else {
            record("kudiumimport: a Kudium data folder is found", false)
            return
        }
        let profile = browser.profiles.first
        let home = profile?.spaces.first
        record(
            "kudiumimport: one profile for every group, its Keychain item, a space's emoji and colour, and the merged sign-ins said once",
            browser.profiles.count == 1 && browser.keychain == [KeychainItem(service: "Kudium Browser Safe Storage", account: nil)]
                && home?.icon == "🏠" && profile?.spaces.dropFirst().first?.colors == [RGBA(hex: "3366CC")!]
                && profile?.caveats == [KudiumImport.mergedSignIns] && profile?.unreadable == ["1 of its tabs"],
            "\(browser.profiles.count) \(String(describing: profile?.caveats)) \(String(describing: profile?.unreadable))")

        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager,
            taking: [.spaces, .favourites, .history, .cookies, .searches, .permissions])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("kudiumimport: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")

        let single = LabHome()
        defer { single.remove() }
        let other = "Library/Application Support/kudium-browser"
        try? Data(table).write(to: single.url("\(other)/Local Storage/leveldb/000005.ldb"))
        single.chromiumCookies("\(other)/Partitions/kudiumbrowser-one/Cookies", now: us, passphrase: passphrase, [("k-one.example", "a", "1", "", false)])
        let one = KudiumImport.detect(home: single.home).first?.profiles.first
        let jar: Bool = if case .chromium = one?.cookies.first { true } else { false }
        record(
            "kudiumimport: the package-named folder is found, and with one jar holding cookies the sheet says nothing of merging",
            jar && one?.caveats == [] && one?.spaces.map(\.name) == ["Home", "Work"], "\(String(describing: one?.spaces.map(\.name)))")

        var broken = table
        broken[broken.count / 2] ^= 0xFF
        try? Data(broken).write(to: lab.url("\(storage)/000005.ldb"))
        let kept = KudiumImport.detect(home: lab.home).first?.profiles.first
        record(
            "kudiumimport: with Local Storage unreadable, history, cookies and settings still come and the sheet says so",
            kept?.unreadable == ["spaces and tabs"] && kept?.spaces == [] && kept?.historyCount == 2 && kept?.cookies.count == 1
                && kept?.permissions.isEmpty == false,
            "\(String(describing: kept?.unreadable))")
    }
}
#endif
