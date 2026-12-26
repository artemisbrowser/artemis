// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a LibreWolf data folder: one profile as librewolf.cfg leaves it after a quit, its cookie jar emptied,
    /// one whose user turned sanitizeOnShutdown off and kept a sign-in, one signed in only in a container,
    /// and two whose cookie file is missing or not a database, which say nothing of sign-ins
    static func testLibreWolfAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970)
        let us = now * 1_000_000, later = (now + 86_400 * 30) * 1000
        let root = "Library/Application Support/librewolf"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/l1.default-release
            Default=1

            [Profile1]
            Name=Keep
            IsRelative=1
            Path=Profiles/l2.Keep

            [Profile2]
            Name=Boxed
            IsRelative=1
            Path=Profiles/l3.Boxed

            [Profile3]
            Name=Bare
            IsRelative=1
            Path=Profiles/l4.Bare

            [Profile4]
            Name=Broken
            IsRelative=1
            Path=Profiles/l5.Broken

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // browser/components/sessionstore/SessionStore.sys.mjs
        func tab(_ host: String, pinned: Bool) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":0}"#
        }
        // the selected tab is pinned: an unpinned one loads where the space opens, and a lab host keeps no url
        func session(_ host: String) -> String {
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("pin.example", pinned: true)),\#(tab(host, pinned: false))],"#
                + #""selected":1}],"_closedWindows":[]}"#
        }
        // netwerk/cookie/CookiePersistentStorage.cpp; the Sanitizer empties the table and leaves the file
        func jar(_ rows: String) -> String {
            """
            PRAGMA user_version = 16;
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            \(rows)
            """
        }
        let cleared = "\(root)/Profiles/l1.default-release", kept = "\(root)/Profiles/l2.Keep"
        lab.lz4(session("a.example"), "\(cleared)/sessionstore.jsonlz4")
        lab.sql("\(cleared)/cookies.sqlite", jar(""))
        lab.put(#"user_pref("browser.startup.page", 3);"# + "\n", "\(cleared)/prefs.js")
        lab.lz4(session("k.example"), "\(kept)/sessionstore.jsonlz4")
        lab.sql(
            "\(kept)/cookies.sqlite",
            jar(
                """
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
                  isHttpOnly, sameSite) VALUES ('', 'kc', '1', '.k.example', '/', \(later), \(us), \(us), 1, 0, 0);
                """))
        lab.put(#"user_pref("privacy.sanitize.sanitizeOnShutdown", false);"# + "\n", "\(kept)/prefs.js")
        // a cookie exception (moz_perms "cookie") keeps a site's jar in every container; this one signs in only in Personal
        lab.lz4(session("bare.example"), "\(root)/Profiles/l4.Bare/sessionstore.jsonlz4")
        lab.lz4(session("broken.example"), "\(root)/Profiles/l5.Broken/sessionstore.jsonlz4")
        lab.put("not a database", "\(root)/Profiles/l5.Broken/cookies.sqlite")
        let boxed = "\(root)/Profiles/l3.Boxed"
        lab.lz4(session("b.example"), "\(boxed)/sessionstore.jsonlz4")
        lab.put(
            #"{"version":5,"lastUserContextId":1,"identities":[{"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal","accessKey":""}]}"#,
            "\(boxed)/containers.json")
        lab.sql(
            "\(boxed)/cookies.sqlite",
            jar(
                """
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
                  isHttpOnly, sameSite) VALUES ('^userContextId=1', 'bc', '1', '.b.example', '/', \(later), \(us), \(us), 1, 0, 0);
                """))

        let manifest = ImportManifest(
            browser: "LibreWolf",
            truth: .writerCode(
                link: "codeberg.org/librewolf/settings@590dd1c2 librewolf.cfg#L76-L81 (sanitizeOnShutdown); "
                    + "mozilla-central firefox.js privacy.clearOnShutdown_v2.cookiesAndStorage, Sanitizer.sys.mjs"),
            profiles: [
                .init(
                    name: "default-release", spaces: [.init(name: "default-release", pinned: "pin.example", today: "a.example")], favourites: [], cookies: [],
                    notImported: ["sign-ins (LibreWolf clears them when it quits)"]),
                .init(
                    name: "Keep", spaces: [.init(name: "Keep", pinned: "pin.example", today: "k.example")], favourites: [], cookies: ["k.example kc=1"],
                    notImported: []),
                .init(
                    name: "Boxed", spaces: [.init(name: "Boxed", pinned: "pin.example", today: "b.example")], favourites: [], cookies: [],
                    notImported: []),
                .init(name: "Personal", spaces: [], favourites: [], cookies: ["b.example bc=1"]),
                .init(
                    name: "Bare", spaces: [.init(name: "Bare", pinned: "pin.example", today: "bare.example")], favourites: [], cookies: [],
                    notImported: []),
                .init(
                    name: "Broken", spaces: [.init(name: "Broken", pinned: "pin.example", today: "broken.example")], favourites: [],
                    cookies: [], notImported: []),
            ],
            order: ["default-release", "Keep", "Boxed", "Bare", "Broken"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "LibreWolf" }) else {
            record("librewolf audit: a LibreWolf data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
