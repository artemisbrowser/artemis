// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// an Arcla profile written from arcla.js: spaces in prefs, one with its own logins and a Firefox theme, pinned rows
    /// and folders above the divider (one empty, kept by a blank holder), favourites per container, and its own archive
    static func testArclaAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970) * 1000
        let root = "Library/Application Support/Arcla"
        let main = "\(root)/Profiles/a1.default-release"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/a1.default-release
            Default=1

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // makeContainer: a space with its own logins gets an identity named after it, fingerprint, purple
        lab.put(
            #"""
            {"version":5,"lastUserContextId":4,"identities":[
              {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal"},
              {"userContextId":4,"public":true,"icon":"fingerprint","color":"purple","name":"Work"}]}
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
              ('', 'dc', '1', '.ad.example', '/', \(later), 0, 0, 1, 0, 0),
              ('^userContextId=4', 'wc', '1', '.aw.example', '/', \(later), 0, 0, 1, 0, 0);
            """)
        // saveState: Services.prefs string prefs, escaped as prefs.js writes them
        let stored = [
            #"{"id":"sp-home","name":"Home","icon":"🏠","color":"mint","mode":"auto","theme":null,"ai":"","archiveAfter":24,"container":0,"own":null}"#,
            #"{"id":"sp-read","name":"Read","icon":"R","color":"rose","mode":"auto","theme":null,"ai":"","archiveAfter":24,"container":0,"own":null}"#,
            #"{"id":"sp-work","name":"Work","icon":"💼","color":"ocean","mode":"dark","theme":{"id":"t1","name":"Night","palette":{"#
                + #""bg1":"rgba(20, 30, 40, 1)","bg2":"rgba(50, 60, 70, 1)","fg":"rgba(240, 240, 240, 1)","muted":"rgba(150, 150, 150, 1)","#
                + #""accent":"rgba(90, 120, 250, 1)","active":"rgba(255, 255, 255, 0.1)"}},"ai":"","archiveAfter":168,"container":4,"own":4}"#,
        ].joined(separator: ",")
        let quoted = "[\(stored)]".replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        lab.put(
            "user_pref(\"arcla.spaces\", \"\(quoted)\");\nuser_pref(\"arcla.activeSpace\", \"sp-home\");", "\(main)/prefs.js")
        // SessionStore.sys.mjs; setCustomTabValue keeps arcla-space, arcla-pinned, arcla-placeholder, arcla-folder-holder in extData
        func tab(
            _ url: String, _ space: String?, container: Int = 0, pinned: Bool = false, row: Bool = false, group: String? = nil,
            holder: Bool = false
        ) -> String {
            var ext: [String] = []
            if let space { ext.append(#""arcla-space":"\#(space)""#) }
            if row { ext.append(#""arcla-pinned":"1""#) }
            if holder { ext += [#""arcla-folder-holder":"1""#, #""arcla-placeholder":"1""#] }
            return #"{"entries":[{"url":"\#(url)","title":"\#(url)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now),"pinned":\#(pinned),"hidden":\#(holder),"userContextId":\#(container),"#
                + (group.map { #""groupId":"\#($0)","# } ?? "") + #""extData":{\#(ext.joined(separator: ","))}}"#
        }
        let tabs = [
            tab("https://afav.example/", "sp-home", pinned: true), tab("https://wfav.example/", "sp-work", container: 4, pinned: true),
            tab("https://apin.example/", "sp-home", row: true), tab("https://ad1.example/", "sp-home", group: "g-docs"),
            tab("https://ad2.example/", "sp-home", row: true, group: "g-docs"),
            tab("about:blank", "sp-home", group: "g-empty", holder: true), tab("about:blank", "sp-read", holder: true),
            tab("https://atoday.example/", "sp-home"), tab("https://aread.example/", nil),
            tab("https://awpin.example/", "sp-work", container: 4, row: true), tab("https://awork.example/", "sp-work", container: 4),
        ]
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tabs.joined(separator: ","))],
              "groups":[{"id":"g-docs","name":"Docs","color":"purple","collapsed":false},
                        {"id":"g-empty","name":"Empty","color":"blue","collapsed":true}],
              "selected":8,"_closedTabs":[],"extData":{"arcla-active-space":"sp-read"}}],
             "_closedWindows":[]}
            """, "\(main)/sessionstore.jsonlz4")
        // cleanArchive: IOUtils.writeJSON compressed, newest first; an entry's space may be gone since
        func shelved(_ id: String, _ space: String, _ spaceName: String, _ host: String, ago: Int64) -> String {
            #"{"id":"\#(id)","at":\#(now - ago * 3_600_000),"space":"\#(space)","spaceName":"\#(spaceName)","why":"auto","#
                + #""url":"https://\#(host)/","title":"\#(host)","history":[{"url":"https://\#(host)/","title":"\#(host)"}],"#
                + #""index":0,"userContextId":0}"#
        }
        lab.lz4(
            "[\(shelved("a1", "sp-work", "Old name", "aold.example", ago: 2)),\(shelved("a2", "sp-gone", "Gone", "agone.example", ago: 30))]",
            "\(main)/arcla-archive.jsonlz4")

        let manifest = ImportManifest(
            browser: "Arcla",
            truth: .writerCode(
                link: "github.com/roee-hersh/arcla@611fc5fb (MPL-2.0): firefox/src/browser/components/arcla/content/arcla.js"),
            profiles: [
                .init(
                    name: "default-release",
                    spaces: [
                        .init(name: "Home", pinned: "apin.example [Docs* ad1.example ad2.example] [Empty]", today: "atoday.example"),
                        .init(name: "Read", today: "aread.example"),
                    ],
                    favourites: ["afav.example"], cookies: ["ad.example dc=1"]),
                .init(
                    name: "Work", spaces: [.init(name: "Work", pinned: "awpin.example", today: "awork.example")],
                    favourites: ["wfav.example"], cookies: ["aw.example wc=1"]),
            ],
            order: ["Home", "Read", "Work"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.root.lastPathComponent == "Arcla" }) else {
            record("arcla audit: an Arcla data folder is found", false, "nothing detected")
            return
        }
        record(
            "arcla audit: Arcla is named as its app", browser.name == "Arcla" && browser.bundleID == "app.arcla.arcla",
            "\(browser.name) \(browser.bundleID)")
        let spaces = browser.profiles.flatMap(\.spaces)
        let home = spaces.first { $0.name == "Home" }, read = spaces.first { $0.name == "Read" }
        let work = spaces.first { $0.name == "Work" }
        // mint's swatch starts at hsl(152 46% 80%); Work's theme palette starts at rgba(20, 30, 40)
        let mint: RGBA? = home?.colors.first, night: RGBA? = work?.colors.first
        let minted = mint.map { abs($0.r - 0.708) < 0.01 && abs($0.g - 0.892) < 0.01 } ?? false
        let themed = night.map { abs($0.r - 20 / 255.0) < 0.01 && abs($0.b - 40 / 255.0) < 0.01 } ?? false
        let iconed = home?.icon == "🏠" && read?.icon == nil && home?.colors.count == 2
        record(
            "arcla audit: a space keeps its emoji and colour, a theme's palette wins, and a letter for an icon is left out",
            iconed && minted && themed, "\(home?.icon ?? "nil") \(read?.icon ?? "nil") \(home?.colors ?? []) \(String(describing: night))")
        let shelf = browser.profiles.flatMap(\.archive).map { "\($0.spaceName) \(ImportAudit.host($0.url))" }.sorted()
        record(
            "arcla audit: Arcla's own archive comes across under each page's space, by its saved name once the space is gone",
            shelf == ["Gone agone.example", "Work aold.example"], "\(shelf)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .favourites, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
