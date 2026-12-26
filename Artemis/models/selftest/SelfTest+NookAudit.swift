// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// Nook's Tabs JSON and SwiftData store as its writer code builds them, through the audit
    static func testNookAudit(manager: TabManager) async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "nookaudit-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let root = home.appending(path: "Library/Application Support/com.gstudios.nook")
        let tabs = root.appending(path: "Tabs")
        try? files.createDirectory(at: tabs, withIntermediateDirectories: true)
        let a1 = "AAAAAAAA-0000-4000-8000-000000000001", a2 = "AAAAAAAA-0000-4000-8000-000000000002"
        let a3 = "AAAAAAAA-0000-4000-8000-000000000003", store3 = "DDDDDDDD-0000-4000-8000-000000000099"
        func item(_ id: Int, _ parent: String, _ ref: String, url: String? = nil, title: String? = nil, order: String = "V") -> String {
            let key = parent == "folder" ? "itemID" : "spaceID"
            let kind = url.map { #"{"tab":{"url":"\#($0)","pageTitle":"x"}}"# } ?? #"{"folder":{}}"#
            let custom = title.map { #","customTitle":"\#($0)""# } ?? ""
            return #"{"id":"BBBBBBBB-0000-4000-8000-0000000000\#(id)","parent":{"\#(parent)":{"\#(key)":"\#(ref)"}},"order":"\#(order)","kind":\#(kind)\#(custom),"modifiedAt":787654321.5}"#
        }
        let folder15 = "BBBBBBBB-0000-4000-8000-000000000015", trail17 = "BBBBBBBB-0000-4000-8000-000000000017"
        // spaces 1 and 2 share space 1's data store; space 3 has its own; the agent space and a deleted one stay out
        let structure = #"""
            {"formatVersion":2,"spaces":[
            {"id":"\#(a1)","name":"Personal","icon":"house","order":"V","modifiedAt":787654321.5},
            {"id":"\#(a2)","name":"Side","icon":"star","order":"k","modifiedAt":787654321.5,"dataStoreID":"\#(a1)"},
            {"id":"\#(a3)","name":"Work","icon":"briefcase","order":"s","modifiedAt":787654321.5,"dataStoreID":"\#(store3)","profileName":"Work"},
            {"id":"AAAAAAAA-0000-4000-8000-000000000004","name":"Agent","icon":"nook.agent:AAAAAAAA-0000-4000-8000-000000000009","order":"t","modifiedAt":787654321.5},
            {"id":"AAAAAAAA-0000-4000-8000-000000000005","name":"Gone","icon":"star","order":"u","modifiedAt":787654321.5,"deletedAt":787654322.5}],
            "items":[
            \#(item(11, "pinned", a1, url: "https:\\/\\/mail.example.com\\/inbox")),
            \#(item(12, "favorites", a1, url: "https:\\/\\/calendar.example.com\\/")),
            \#(item(13, "favorites", a2, url: "https:\\/\\/docs.example.com\\/d\\/1", title: "Docs")),
            \#(item(15, "pinned", a3, title: "Reading")),
            \#(item(16, "folder", folder15, url: "https:\\/\\/blog.example.com\\/post")),
            \#(item(19, "pinned", "AAAAAAAA-0000-4000-8000-000000000004", url: "https:\\/\\/agent.example.com\\/"))]}
            """#
        // tabs-section items and trails live in device.json; a split pairs a tab with its own trail child
        let device = #"""
            {"formatVersion":2,"items":[
            \#(item(14, "tabs", a1, url: "https:\\/\\/news.example.com\\/today")),
            \#(item(17, "tabs", a2, url: "https:\\/\\/search.example.com\\/?q=x")),
            \#(item(18, "folder", trail17, url: "https:\\/\\/result.example.com\\/"))],
            "state":{"openFolders":["\#(folder15)","\#(trail17)"],
            "openPages":["BBBBBBBB-0000-4000-8000-000000000011",{"url":"https:\/\/mail.example.com\/thread\/42","title":"Re: lunch"}],
            "windows":[{"id":"EEEEEEEE-0000-4000-8000-000000000001","spaceID":"\#(a2)",
            "split":{"leftItemID":"\#(trail17)","rightItemID":"BBBBBBBB-0000-4000-8000-000000000018","fraction":0.5}}],
            "closed":[],"firstLaunchCompleted":true}}
            """#
        try? Data(structure.utf8).write(to: tabs.appending(path: "structure.json"))
        try? Data(device.utf8).write(to: tabs.appending(path: "device.json"))
        let now = Date().timeIntervalSinceReferenceDate
        func blob(_ id: String) -> String { "x'\(id.replacingOccurrences(of: "-", with: ""))'" }
        // a row with no owner lands once, with the first; one owned by an id no current profile has shows nowhere in Nook and stays out
        sqlite(
            root.appending(path: "default.store"),
            """
            CREATE TABLE ZHISTORYENTITY (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZID BLOB, ZURL VARCHAR,
                ZTITLE VARCHAR, ZVISITDATE TIMESTAMP, ZLASTVISITED TIMESTAMP, ZTABID BLOB, ZVISITCOUNT INTEGER, ZPROFILEID BLOB);
            INSERT INTO ZHISTORYENTITY VALUES (1, 1, 1, NULL, 'https://h1.example/', 'h1', \(now - 900), \(now - 100), NULL, 3, \(blob(a1)));
            INSERT INTO ZHISTORYENTITY VALUES (2, 1, 1, NULL, 'https://h2.example/', 'h2', \(now - 900), \(now - 200), NULL, 1, NULL);
            INSERT INTO ZHISTORYENTITY VALUES (3, 1, 1, NULL, 'https://h3.example/', 'h3', \(now - 900), \(now - 300), NULL, 2, \(blob(store3)));
            INSERT INTO ZHISTORYENTITY VALUES (4, 1, 1, NULL, 'https://h4.example/', 'h4', \(now - 900), \(now - 400), NULL, 1, \(blob("9C5D3125-E086-404C-8040-831706FC7DF4")));
            INSERT INTO ZHISTORYENTITY VALUES (5, 1, 1, NULL, 'https://h5.example/', 'h5', \(now - 900), \(now - 500), NULL, 1, \(blob("AAAAAAAA-0000-4000-8000-000000000005")));
            INSERT INTO ZHISTORYENTITY VALUES (6, 1, 1, NULL, 'https://h6.example/', 'h6', \(now - 900), \(now - 600), NULL, 1, \(blob("AAAAAAAA-0000-4000-8000-000000000004")));
            """)

        guard let browser = NookImport.detect(home: home).first else {
            record("nook audit: the fixture is found", false, "no Nook")
            return
        }
        let manifest = ImportManifest(
            browser: "Nook", truth: .writerCode(link: "github.com/nook-browser/Nook develop, NookTabsCore Model.swift, TabStore.swift"),
            profiles: [
                .init(
                    name: "Personal",
                    spaces: [
                        .init(name: "Personal", pinned: "mail.example.com", today: "news.example.com"),
                        .init(name: "Side", today: "(search.example.com|result.example.com)"),
                    ],
                    favourites: ["calendar.example.com", "docs.example.com"], history: ["h1.example 3", "h2.example 1"]),
                .init(name: "Work", spaces: [.init(name: "Work", pinned: "[Reading* blog.example.com]")], history: ["h3.example 2"]),
            ],
            order: ["Personal", "Side", "Work"])

        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .history])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("nook audit: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")
        unanchor()
    }
}
#endif
