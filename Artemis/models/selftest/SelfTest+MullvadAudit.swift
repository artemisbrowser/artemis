// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Mullvad Browser data folder: one profile as the release leaves it, browsing privately with only bookmarks and
    /// its three distribution add-ons, one switched to normal browsing, its sign-ins and permissions first-party isolated,
    /// and one in selective saving, emptied when it quits
    static func testMullvadAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970)
        let us = now * 1_000_000, later = (now + 86_400 * 30) * 1000
        let root = "Library/Application Support/MullvadBrowser"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/m1.default-release
            Default=1

            [Profile1]
            Name=Normal
            IsRelative=1
            Path=Profiles/m2.Normal

            [Profile2]
            Name=Selective
            IsRelative=1
            Path=Profiles/m3.Selective

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        let quiet = "\(root)/Profiles/m1.default-release", normal = "\(root)/Profiles/m2.Normal"
        let selective = "\(root)/Profiles/m3.Selective"
        // toolkit/components/places/nsPlacesTables.h
        func places(_ rows: String) -> String {
            """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, rev_host LONGVARCHAR,
              visit_count INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0 NOT NULL, typed INTEGER DEFAULT 0 NOT NULL,
              frecency INTEGER DEFAULT -1 NOT NULL, last_visit_date INTEGER, guid TEXT, foreign_count INTEGER DEFAULT 0 NOT NULL);
            CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, from_visit INTEGER, place_id INTEGER, visit_date INTEGER,
              visit_type INTEGER, session INTEGER, source INTEGER DEFAULT 0 NOT NULL, triggeringPlaceId INTEGER);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER,
              position INTEGER, title LONGVARCHAR, keyword_id INTEGER, folder_type TEXT, dateAdded INTEGER, lastModified INTEGER,
              guid TEXT, syncStatus INTEGER NOT NULL DEFAULT 0, syncChangeCounter INTEGER NOT NULL DEFAULT 1);
            INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES
              (1, 2, NULL, 0, 0, '', 'root________'), (2, 2, NULL, 1, 0, 'menu', 'menu________'),
              (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____'), (4, 2, NULL, 1, 2, 'tags', 'tags________'),
              (5, 2, NULL, 1, 3, 'unfiled', 'unfiled_____'), (6, 2, NULL, 1, 4, 'mobile', 'mobile______');
            \(rows)
            """
        }
        // tor-browser-build projects/browser/build: NoScript, uBlock Origin and Mullvad Browser Extension, copied in
        // by XPIInstall.installDistributionAddon with source "distribution"
        func addons(_ more: String = "") -> String {
            let shipped = ["{73a6fe31-595d-460b-a920-fcc0f8843232}", "uBlock0@raymondhill.net", "{d19a89b9-76c1-4a61-bcd4-49e8de916403}"]
                .map { #"{"id":"\#($0)","type":"extension","location":"app-profile","active":true,"installTelemetryInfo":{"source":"distribution"}}"# }
            return #"{"schemaVersion":36,"addons":["# + (shipped + (more.isEmpty ? [] : [more])).joined(separator: ",") + "]}"
        }
        // netwerk/cookie/CookiePersistentStorage.cpp
        func jar(_ rows: String) -> String {
            """
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
              inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
              isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
            \(rows)
            """
        }

        // 001-base-profile.js: browser.privatebrowsing.autostart and permissions.memory_only, so no session, history,
        // cookie or permission reaches disk; SessionSaver returns early under permanent private browsing
        lab.sql(
            "\(quiet)/places.sqlite",
            places(
                """
                INSERT INTO moz_places (id, url, title, guid) VALUES (1, 'https://mv.example/', 'MV', 'pm');
                INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES (7, 1, 1, 3, 0, 'MV', 'bookmarkmv01');
                """))
        lab.sql("\(quiet)/cookies.sqlite", jar(""))
        lab.put(addons(), "\(quiet)/extensions.json")
        lab.put(#"user_pref("extensions.installedDistroAddon.uBlock0@raymondhill.net", true);"# + "\n", "\(quiet)/prefs.js")

        // SelectiveSavingMode.sys.mjs normal_browsing: all three prefs false; privacy.firstparty.isolate stays on
        lab.put(
            """
            user_pref("browser.privatebrowsing.autostart", false);
            user_pref("permissions.memory_only", false);
            user_pref("privacy.sanitize.sanitizeOnShutdown", false);
            """, "\(normal)/prefs.js")
        func tab(_ host: String, pinned: Bool) -> String {
            #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now * 1000),"pinned":\#(pinned),"hidden":false,"userContextId":0}"#
        }
        lab.lz4(
            #"{"version":["sessionrestore",1],"windows":[{"tabs":[\#(tab("pin.example", pinned: true)),\#(tab("n.example", pinned: false))],"#
                + #""selected":1}],"_closedWindows":[]}"#,
            "\(normal)/sessionstore.jsonlz4")
        lab.sql(
            "\(normal)/places.sqlite",
            places(
                """
                INSERT INTO moz_places (id, url, title, visit_count, hidden, last_visit_date, guid)
                  VALUES (1, 'https://h.example/', 'H', 1, 0, \(us - 1_000_000), 'ph');
                INSERT INTO moz_historyvisits (from_visit, place_id, visit_date, visit_type) VALUES (0, 1, \(us - 1_000_000), 1);
                """))
        lab.sql(
            "\(normal)/cookies.sqlite",
            jar(
                """
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure,
                  isHttpOnly, sameSite) VALUES ('^firstPartyDomain=n.example', 'nc', '1', '.n.example', '/', \(later), \(us), \(us), 1, 0, 0);
                """))
        // extensions/permissions/PermissionManager.cpp keeps firstPartyDomain on the origin
        lab.sql(
            "\(normal)/permissions.sqlite",
            """
            CREATE TABLE moz_perms (id INTEGER PRIMARY KEY, origin TEXT, type TEXT, permission INTEGER, expireType INTEGER,
              expireTime INTEGER, modificationTime INTEGER);
            INSERT INTO moz_perms (origin, type, permission, expireType, expireTime, modificationTime)
              VALUES ('https://n.example^firstPartyDomain=n.example', 'camera', 1, 0, 0, \(now * 1000));
            """)
        lab.put(addons(#"{"id":"mine@example","type":"extension","location":"app-profile","active":true,"installTelemetryInfo":{"source":"amo"}}"#),
            "\(normal)/extensions.json")

        // SelectiveSavingMode.sys.mjs selective_saving: sanitizeOnShutdown on, so the session, history and cookies
        // are gone at rest while autostart is off
        lab.put(
            """
            user_pref("browser.selectiveSavingMode", 2);
            user_pref("browser.privatebrowsing.autostart", false);
            user_pref("permissions.memory_only", false);
            user_pref("privacy.sanitize.sanitizeOnShutdown", true);
            """, "\(selective)/prefs.js")
        lab.sql("\(selective)/places.sqlite", places(""))
        lab.sql("\(selective)/cookies.sqlite", jar(""))
        lab.put(addons(), "\(selective)/extensions.json")

        let manifest = ImportManifest(
            browser: "Mullvad Browser",
            truth: .writerCode(
                link: "github.com/mullvad/mullvad-browser@9748ed6c (MPL-2.0): 001-base-profile.js#L57-L59 and #L98, "
                    + "XPIInstall.sys.mjs installDistributionAddon; alpha@3a1f006d SelectiveSavingMode.sys.mjs#L25-L41"),
            profiles: [
                .init(
                    name: "default-release", spaces: [], favourites: [], bookmarks: "[Bookmarks Toolbar mv.example]", history: [], cookies: [],
                    permissions: [], notImported: ["history, sign-ins and open tabs (Mullvad Browser keeps none while it browses privately)"]),
                .init(
                    name: "Normal", spaces: [.init(name: "Normal", pinned: "pin.example", today: "n.example")], favourites: [], bookmarks: "",
                    history: ["h.example 1"], cookies: ["n.example nc=1"], permissions: ["https://n.example camera true"], notImported: ["extensions"]),
                .init(
                    name: "Selective", spaces: [], favourites: [], bookmarks: "", history: [], cookies: [], permissions: [],
                    notImported: ["history, sign-ins and open tabs (Mullvad Browser clears them when it quits)"]),
            ],
            order: ["Normal"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Mullvad Browser" }) else {
            record("mullvad audit: a Mullvad Browser data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, manager: manager, taking: [.spaces, .bookmarks, .history, .cookies, .permissions])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
