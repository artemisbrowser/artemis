// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Ressac install written from its writer code: ~/Ressac/session.json with two login profiles, one shared by two
    /// spaces, pinned folders, essentials and open tabs; history.sqlite per space; cookies in the private containers
    static func testRessacAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Ressac"
        let main = "\(root)/Profiles/r1.default"
        // quality/session.ts: application.ini Name=Ressac, so Gecko's root is Application Support/Ressac
        lab.put(
            """
            [Profile0]
            Name=default
            IsRelative=1
            Path=Profiles/r1.default
            Default=1

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // chrome/store/containers.ts: a private identity per login profile; site apps get their own
        lab.put(
            #"""
            {"version":5,"lastUserContextId":6,"identities":[
              {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal"},
              {"userContextId":5,"public":false,"icon":"","color":"","name":"userContextIdInternal.webaios-work"},
              {"userContextId":6,"public":false,"icon":"","color":"","name":"userContextIdInternal.webaios-site-mail"}]}
            """#, "\(main)/containers.json")
        let later = (Int64(Date().timeIntervalSince1970) + 86_400 * 30) * 1000
        // netwerk/cookie/CookiePersistentStorage.cpp
        lab.sql(
            "\(main)/cookies.sqlite",
            """
            PRAGMA user_version = 16;
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
              isHttpOnly, sameSite) VALUES
              ('', 'dc', '1', '.rd.example', '/', \(later), 0, 0, 1, 0, 0),
              ('^userContextId=5', 'wc', '1', '.rw.example', '/', \(later), 0, 0, 1, 0, 0);
            """)
        // core/state/persistence.ts SchemaSession version 3; a tab linked to a favourite is that favourite open
        func fav(_ id: String, _ host: String, folder: String? = nil) -> String {
            #"{"id":"\#(id)","url":"https://\#(host)/","title":"\#(host)","favicon":null\#(folder.map { #","folder":"\#($0)""# } ?? "")}"#
        }
        func tab(_ id: String, _ space: String, _ host: String, link: String = "null", agent: Bool = false) -> String {
            #""\#(id)":{"id":"\#(id)","windowId":"w1","spaceId":"\#(space)","url":"https://\#(host)/","title":"\#(host)","#
                + #""favicon":null,"link":\#(link),"openedByAgent":\#(agent),"zoom":1}"#
        }
        lab.put(
            """
            {"version":3,
             "spaces":[
              {"id":"s1","name":"Perso","icon":"🏠","pinned":[\(fav("p1", "rpin.example")),\(fav("p2", "rd1.example", folder: "f1")),\(fav("p3", "rd2.example", folder: "f1"))],
               "folders":[{"id":"f1","name":"Docs","collapsed":false}],"private":false,"profile":"default","aura":"lagon"},
              {"id":"s2","name":"Work","icon":"💼","pinned":[\(fav("p4", "rwpin.example"))],"folders":[],"private":false,"profile":"work","aura":"braise"},
              {"id":"s3","name":"Notes","icon":"N","pinned":[],"folders":[],"private":true,"profile":"work","aura":"verger"}],
             "profiles":[{"id":"default"},{"id":"work"}],
             "essentials":[\(fav("e1", "ress.example")),{"id":"e2","url":"https://rmail.example/","title":"Mail","favicon":null,"site":"mail"}],
             "siteBar":[],
             "tabs":{\([
                tab("t1", "s1", "rtoday.example"), tab("t2", "s1", "rpin.example", link: #"{"type":"pinned","id":"p1"}"#),
                tab("t3", "s1", "ragent.example", agent: true), tab("t4", "s2", "rwork.example"), tab("t5", "s3", "rnote.example"),
                tab("t6", "s1", "ress.example", link: #"{"type":"essential","id":"e1"}"#),
            ].joined(separator: ","))},
             "windows":[{"id":"w1","activeSpace":"s1","order":{"s1":["t2","t1","t3","t6"],"s2":["t4"],"s3":["t5"]},"active":{},
               "compact":false,"agentPanelOpen":false,"recentlyClosed":[],"frame":null}],
             "settings":{},"syncLinked":null}
            """, "Ressac/session.json")
        // core/history.ts createTables; last_visit is Date.toISOString(); user_visits leaves out the agent's
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let day = { (ago: Double) in iso.string(from: Date().addingTimeInterval(-86_400 * ago)) }
        lab.sql(
            "Ressac/history.sqlite",
            """
            CREATE TABLE visits (url TEXT NOT NULL, space_id TEXT NOT NULL, title TEXT NOT NULL, last_visit TEXT NOT NULL,
              visits INTEGER NOT NULL DEFAULT 1, private INTEGER NOT NULL DEFAULT 0, url_fold TEXT NOT NULL DEFAULT '',
              title_fold TEXT NOT NULL DEFAULT '', user_visits INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (url, space_id));
            INSERT INTO visits (url, space_id, title, last_visit, visits, private, user_visits) VALUES
              ('https://rh1.example/a', 's1', 'One', '\(day(3))', 3, 0, 3),
              ('https://rh1.example/a', 's2', 'One', '\(day(1))', 1, 0, 1),
              ('https://rh2.example/', 's1', 'Agent', '\(day(1))', 2, 0, 0),
              ('https://rh3.example/', 'import', 'Three', '\(day(5))', 1, 0, 1);
            """)

        let manifest = ImportManifest(
            browser: "Ressac",
            truth: .writerCode(
                link: "github.com/kodolaHQ/Ressac@e42c52ae (MPL-2.0): apps/firefox/core/state/persistence.ts, core/history.ts, chrome/store/containers.ts"),
            profiles: [
                .init(
                    name: "default",
                    spaces: [.init(name: "Perso", pinned: "[Docs* rd1.example rd2.example] rpin.example", today: "rtoday.example")],
                    favourites: ["ress.example", "rmail.example"], history: ["rh1.example 4", "rh3.example 1"], cookies: ["rd.example dc=1"],
                    notImported: ["the hidden-from-agent setting on spaces (they come across as ordinary spaces)"]),
                .init(
                    name: "Work",
                    spaces: [.init(name: "Work", pinned: "rwpin.example", today: "rwork.example"), .init(name: "Notes", today: "rnote.example")],
                    favourites: [], cookies: ["rw.example wc=1"]),
            ],
            order: ["Perso", "Work", "Notes"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.root.lastPathComponent == "Ressac" }) else {
            record("ressac audit: a Ressac data folder is found", false, "nothing detected")
            return
        }
        record(
            "ressac audit: Ressac is named as its app", browser.name == "Ressac" && browser.bundleID == "fr.ressac.ressac",
            "\(browser.name) \(browser.bundleID)")
        let spaces = browser.profiles.flatMap(\.spaces)
        let perso = spaces.first { $0.name == "Perso" }, notes = spaces.first { $0.name == "Notes" }
        let aura = perso?.colors.first
        record(
            "ressac audit: a space keeps its emoji and aura, and a word for an icon is left out",
            perso?.icon == "🏠" && perso?.colors.count == 3 && notes?.icon == nil
                && aura.map { abs($0.r - 0x4F / 255.0) < 0.01 && abs($0.g - 0xD1 / 255.0) < 0.01 } == true,
            "\(perso?.icon ?? "nil") \(perso?.colors.count ?? 0) \(notes?.icon ?? "nil") \(aura.map { "\($0)" } ?? "nil")")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .history, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
