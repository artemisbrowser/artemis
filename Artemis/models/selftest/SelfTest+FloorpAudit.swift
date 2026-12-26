// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Floorp data folder written from Floorp-Projects/Floorp's own writers: workspaces, one on a container, a split,
    /// the private container with its tabs, cookie and archived pages, web panels, notes, a web app, and a Daylight root
    static func testFloorpAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970)
        let us = now * 1_000_000, later = (now + 86_400 * 30) * 1000

        // toolkit/profile/nsToolkitProfileService.cpp
        func profiles(_ root: String) {
            lab.put(
                """
                [Profile0]
                Name=default-release
                IsRelative=1
                Path=Profiles/f1.default-release
                Default=1

                [General]
                StartWithLastProfile=1
                Version=2
                """, "\(root)/profiles.ini")
        }
        // workspaces-static-names.ts WORKSPACE_DATA_PREF_NAME: {defaultID, data: Map entries, order}, as a prefs.js string
        func store(_ workspaces: [(id: String, name: String, container: Int)]) -> String {
            let data = workspaces.map {
                #"["\#($0.id)",{"name":"\#($0.name)","userContextId":\#($0.container),"isSelected":false,"isDefault":\#($0.id == workspaces[0].id),"icon":"floorp-icon:v1:fingerprint"}]"#
            }
            let json = #"{"defaultID":"\#(workspaces[0].id)","data":[\#(data.joined(separator: ","))],"order":[\#(workspaces.map { "\"\($0.id)\"" }.joined(separator: ","))]}"#
            return "user_pref(\"floorp.workspaces.v4.store\", \"\(json.replacingOccurrences(of: "\"", with: "\\\""))\");\n"
        }
        func pref(_ name: String, _ json: String) -> String {
            "user_pref(\"\(name)\", \"\(json.replacingOccurrences(of: "\"", with: "\\\""))\");\n"
        }
        // SessionStore.sys.mjs, with the TabState patch's floorpWorkspaceId, floorpDisableHistory and floorpSplitViewGroupId
        func tab(
            _ host: String, space: String, pinned: Bool = false, container: Int = 0, secret: Bool = false, split: String? = nil,
            splitView: Int? = nil
        ) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":\#(container),"#
                + #""floorpWorkspaceId":"\#(space)","floorpLastShowWorkspaceId":"","#
                + #""floorpDisableHistory":\#(secret ? "\"true\"" : "null"),"floorpSplitViewGroupId":\#(split.map { "\"\($0)\"" } ?? "null")"#
                + (splitView.map { #","splitViewId":\#($0)"# } ?? "") + "}"
        }

        // Floorp checks a workspace id is a bare UUID and drops the store otherwise
        func uuid(_ n: Int) -> String { "0b6f3a52-6c1e-4f43-9a51-6d2f0e0c000\(n)" }
        let homeID = uuid(1), workID = uuid(2), shopID = uuid(3), oldID = uuid(4), dayID = uuid(5)
        let root = "Library/Application Support/Floorp"
        let main = "\(root)/Profiles/f1.default-release"
        profiles(root)
        // ContextualIdentityService.create plus private-container-identity.patch's serialised marker
        lab.put(
            """
            {"version":5,"lastUserContextId":6,"identities":[
             {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal","accessKey":""},
             {"userContextId":6,"public":true,"icon":"chill","color":"purple","name":"Private","accessKey":"","floorpPrivateContainer":true}]}
            """, "\(main)/containers.json")
        lab.put(
            store([(homeID, "Home", 0), (workID, "Work", 0), (shopID, "Shop", 1)])
                // panel-sidebar/utils/type.ts zPanelSidebarData; static and extension panels are Floorp's own
                + pref("floorp.panelSidebar.data", """
                    {"data":[{"id":"p1","type":"web","width":400,"url":"https://chat.example/","userContextId":0,"zoomLevel":1,"userAgent":true},
                    {"id":"p2","type":"static","width":400,"url":"floorp//bookmarks"},
                    {"id":"p3","type":"web","width":400,"url":"https://music.example/","userContextId":1}]}
                    """)
                // notes-record.ts decodeNotes: parallel arrays
                + pref("floorp.browser.note.memos", #"{"titles":["Lab"],"contents":["a note"],"ids":["n1"],"createdAts":[1],"updatedAts":[1]}"#),
            "\(main)/prefs.js")
        // pwa/DataStore.sys.mts: manifests keyed by id
        lab.put(#"{"app1":{"name":"Lab App","start_url":"https://app.example/","scope":"https://app.example/"}}"#, "\(main)/ssb/ssb.json")
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tab("pin.example", space: homeID, pinned: true)),
               \(tab("sa.example", space: homeID, splitView: 1)),\(tab("sb.example", space: homeID, splitView: 1)),
               \(tab("news.example", space: homeID)),\(tab("hidden.example", space: homeID, container: 6, secret: true)),
               \(tab("work.example", space: workID)),\(tab("shop.example", space: shopID, container: 1))],
              "selected":1,"splitViews":[{"id":1,"numberOfTabs":2}],
              "_closedTabs":[{"state":\(tab("closed.example", space: homeID)),"title":"closed","closedAt":\(now * 1000)},
               {"state":\(tab("gone.example", space: homeID, container: 6, secret: true)),"title":"gone","closedAt":\(now * 1000)},
               {"state":\(tab("arch.example", space: oldID)),"title":"arch","closedAt":\(now * 1000)},
               {"state":\(tab("arch.example", space: homeID)),"title":"arch","closedAt":\(now * 1000)}]}],
             "_closedWindows":[]}
            """, "\(main)/sessionstore.jsonlz4")
        // workspaces/utils/archive-types.ts WorkspaceArchiveFile
        lab.put(
            """
            {"version":1,"snapshot":{"capturedAt":\(now * 1000),
             "workspace":{"workspaceId":"\(oldID)","name":"Old","userContextId":0,"icon":null},
             "tabs":[{"state":null,"title":"arch","url":"https://arch.example/","pinned":false,"isSelected":true,"userContextId":0},
              {"state":null,"title":"veiled","url":"https://veiled.example/","pinned":false,"isSelected":false,"userContextId":6}]}}
            """, "\(main)/workspaces/archive/7d1c9e44-2b3a-4f5e-8c6d-1a2b3c4d5e6f.json")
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
              ('', 'sid', '1', '.news.example', '/', \(later), \(us), \(us), 1, 0, 0),
              ('^userContextId=1', 'cart', '1', '.shop.example', '/', \(later), \(us), \(us), 1, 0, 0),
              ('^userContextId=6', 'hush', '1', '.hidden.example', '/', \(later), \(us), \(us), 1, 0, 0);
            """)

        // .github/daylight: Daylight keeps its own root, Floorp-Daylight
        let day = "Library/Application Support/Floorp-Daylight"
        profiles(day)
        lab.put(store([(dayID, "Day", 0)]), "\(day)/Profiles/f1.default-release/prefs.js")
        // the selected tab is pinned: an unpinned one loads where the space opens, and a lab page that fails keeps no url
        lab.lz4(
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("dpin.example", space: dayID, pinned: true)),"#
                + #"\#(tab("da.example", space: dayID, split: "sv1")),"#
                + #"\#(tab("db.example", space: dayID, split: "sv1")),"#
                + #"\#(tab("day.example", space: dayID))],"selected":1}],"_closedWindows":[]}"#,
            "\(day)/Profiles/f1.default-release/sessionstore.jsonlz4")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/Floorp-Projects/Floorp@826d753e v12.21.6 (MPL-2.0): TabState and SessionStore patches, "
                + "private-container-identity.patch, workspaces, panel-sidebar, notes-record.ts, pwa/DataStore.sys.mts")
        let manifest = ImportManifest(
            browser: "Floorp", truth: truth,
            profiles: [
                .init(
                    name: "default-release",
                    spaces: [
                        .init(name: "Home", pinned: "pin.example", today: "(sa.example|sb.example) news.example"),
                        .init(name: "Work", today: "work.example"),
                    ],
                    favourites: [], cookies: ["news.example sid=1"],
                    notImported: ["web panels", "notes", "installed web apps"]),
                .init(name: "Personal", spaces: [.init(name: "Shop", today: "shop.example")], favourites: [], cookies: ["shop.example cart=1"]),
            ],
            order: ["Home", "Work", "Shop"])
        let daylight = ImportManifest(
            browser: "Floorp Daylight", truth: truth,
            profiles: [.init(name: "default-release", spaces: [.init(name: "Day", pinned: "dpin.example", today: "(da.example|db.example) day.example")], favourites: [])],
            order: ["Day"])

        let found = GeckoImport.detect(home: lab.home)
        guard let browser = found.first(where: { $0.name == "Floorp" }) else {
            record("floorp audit: a Floorp data folder is found", false, "nothing detected")
            return
        }
        let archived = browser.profiles.flatMap(\.archive).map { "\($0.url) \($0.spaceName)" }.sorted()
        // archiving a workspace also leaves its tabs among the closed ones
        record(
            "floorp audit: the archive holds an archived workspace's page once, the same page closed elsewhere, no private page",
            archived == ["https://arch.example/ Home", "https://arch.example/ Old", "https://closed.example/ Home"], "\(archived)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        for (manifest, name, taking) in [(manifest, "Floorp", [ImportCategory.spaces, .cookies]), (daylight, "Floorp Daylight", [.spaces])] {
            guard let browser = found.first(where: { $0.name == name }) else {
                record("floorp audit: \(name) is found", false, "detected \(found.map(\.name))")
                continue
            }
            let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: Set(taking))
            for space in landed.spaces { manager.deleteSpace(space) }
            for profile in landed.profiles { manager.deleteProfile(profile) }
        }
    }
}
#endif
