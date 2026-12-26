// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Foundation
import SQLite3
import WebKit

extension SelfTest {
    /// `importflow`: detection and the import sheet's model over a home this test writes itself;
    /// never ~/Library, never the Keychain
    static func testImportFlow(manager: TabManager) async {
        NSApp.mainMenu.map(AppDelegate.refresh)
        let imports = (NSApp.mainMenu?.item(withTitle: "File")?.submenu?.items ?? []).map(\.title)
            .filter { $0.hasPrefix("Import") && $0 != "Import Arc Easels…" }
        record(
            "import flow: File has one way in, Import from Browser…, and bookmark files are a row in its sheet",
            imports == ["Import from Browser…"], imports.joined(separator: ", "))
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "importflow-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        func put(_ text: String, _ path: String) {
            let url = home.appending(path: path)
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        let support = "Library/Application Support"

        for root in [
            "Chromium", "BraveSoftware/Brave-Browser-Dev", "BraveSoftware/Brave-Origin-Beta",
            "BraveSoftware/Brave-Origin-Nightly", "Comet", "Thorium", "WaveboxApp", "BrowserOS", "Google/Chrome for Testing",
            "FooLab/Foo-Browser",
        ] {
            put("{}", "\(support)/\(root)/Local State")
            put("{}", "\(support)/\(root)/Default/Preferences")
        }
        put(
            """
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
            <key>CFBundleName</key><string>Foo Browser</string><key>CFBundleIdentifier</key><string>lab.foo.browser</string>
            <key>CrProductDirName</key><string>FooLab/Foo-Browser</string></dict></plist>
            """, "Applications/Foo Browser.app/Contents/Info.plist")
        let found = ChromiumImport.detect(home: home)
        func services(_ name: String) -> [String] { found.first { $0.name == name }?.keychain.map(\.service) ?? [] }
        record(
            "import flow: each Chromium root is found under its own name, and Chrome for Testing is left out",
            found.map(\.name) == [
                "Chromium", "Brave Dev", "Brave Origin Beta", "Brave Origin Nightly", "Comet", "Thorium", "Wavebox", "BrowserOS",
                "Foo Browser",
            ], "\(found.map(\.name))")
        record(
            "import flow: Thorium asks for its own key before Chromium's",
            services("Thorium") == ["Thorium Safe Storage", "Chromium Safe Storage"], "\(services("Thorium"))")
        record(
            "import flow: Wavebox, BrowserOS, Comet and the Brave channels name their keys",
            services("Wavebox") == ["Wavebox Safe Storage"] && services("BrowserOS") == ["BrowserOS Safe Storage"]
                && services("Comet") == ["Comet Safe Storage"]
                && ["Brave Dev", "Brave Origin Beta", "Brave Origin Nightly"].allSatisfy { services($0) == ["Brave Safe Storage"] },
            "\(found.map { "\($0.name): \($0.keychain.map(\.service))" })")
        record(
            "import flow: the Chromium row draws ungoogled-chromium's icon, and Wavebox carries its bundle id",
            found.first { $0.name == "Chromium" }?.aliases == ["io.ungoogled-software.ungoogled-chromium"]
                && found.first { $0.name == "Wavebox" }?.bundleID == "io.wavebox.wavebox")
        record(
            "import flow: a Chromium browser Artemis doesn't know is named and drawn as the app whose data it is",
            found.last?.name == "Foo Browser" && found.last?.bundleID == "lab.foo.browser", "\(found.last?.bundleID ?? "none")")
        for app in ["Glide", "Thunderbird"] {
            put("[Profile0]\nName=default\nIsRelative=1\nPath=Profiles/main\nDefault=1\n", "\(support)/\(app)/profiles.ini")
            put("", "\(support)/\(app)/Profiles/main/places.sqlite")
            put("[App]\nVendor=Lab\nName=\(app)\n", "Applications/\(app).app/Contents/Resources/application.ini")
            put(
                #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>lab.\#(app)</string></dict></plist>"#,
                "Applications/\(app).app/Contents/Info.plist")
        }
        let gecko = GeckoImport.detect(home: home)
        record(
            "import flow: a Firefox-based browser Artemis doesn't list is found by its profiles.ini, and mail apps aren't",
            gecko.map { "\($0.name) \($0.bundleID)" } == ["Glide lab.Glide"], "\(gecko.map(\.name))")
        // files that are there but don't read are named, not taken for nothing
        put("{\"addresses\": [", "\(support)/Glide/Profiles/main/autofill-profiles.json")
        put("not mozlz4", "\(support)/Glide/Profiles/main/search.json.mozlz4")
        let garbled = GeckoImport.detect(home: home).first?.profiles.first
        let glide = garbled.map(ImportSheet.contents) ?? ""
        for name in ["autofill-profiles.json", "search.json.mozlz4"] {
            try? FileManager.default.removeItem(at: home.appending(path: "\(support)/Glide/Profiles/main/\(name)"))
        }
        record(
            "import flow: a profile whose files are there but don't read says so, not that there's nothing to import",
            glide == "Couldn't read search engines and addresses", glide)
        let chromiumProfile = "\(support)/Chromium/Default"
        func chromium() -> String {
            ChromiumImport.detect(home: home).first { $0.name == "Chromium" }?.profiles.first.map(ImportSheet.contents) ?? "none"
        }
        put("{", "\(chromiumProfile)/Preferences")
        put(#"{"roots": {"#, "\(chromiumProfile)/Bookmarks")
        let damaged = chromium()
        put("{}", "\(chromiumProfile)/Preferences")
        try? files.removeItem(at: home.appending(path: "\(chromiumProfile)/Bookmarks"))
        put("sealed", "\(chromiumProfile)/EncryptedBookmarks2")
        let sealed = chromium()
        try? files.removeItem(at: home.appending(path: "\(chromiumProfile)/EncryptedBookmarks2"))
        record(
            "import flow: a Chromium profile whose settings and bookmarks don't read says so",
            damaged == "Couldn't read site settings and bookmarks", damaged)
        record(
            "import flow: sealed Chromium bookmarks keep their macOS line, with nothing said about reading them",
            sealed == "Readable once macOS allows it", sealed)
        put(#"{"sidebar": {"cont"#, "\(support)/Arc/StorableSidebar.json")
        put(#"{"items": ["#, "\(support)/Arc/StorableArchiveItems.json")
        put("{}", "\(support)/Arc/User Data/Default/Preferences")
        let arc = ArcImport.detect(home: home).first?.profiles.map(ImportSheet.contents) ?? []
        put(
            #"{"sidebar": {"containers": [{"spaces": ["S", {"title": "Work", "profile": {"custom": {"_0": {"directoryBasename": "Profile 1"}}}}]}]}}"#,
            "\(support)/Arc/StorableSidebar.json")
        let split = ArcImport.detect(home: home).first?.profiles ?? []
        try? files.removeItem(at: home.appending(path: "\(support)/Arc"))
        record(
            "import flow: an Arc whose sidebar and archive files don't read says so, not that there's nothing to import",
            arc == ["Couldn't read spaces and archived tabs"], "\(arc)")
        record(
            "import flow: an Arc archive file that doesn't read is named on every profile's row, and once in the result",
            split.map(ImportSheet.contents) == ["Couldn't read archived tabs", "1 space · couldn't read archived tabs"]
                && [split, split.filter { !$0.isDefault }].map(ImportModel.unread) == Array(repeating: "Couldn't read archived tabs", count: 2),
            "\(split.map(ImportSheet.contents)), \(ImportModel.unread(split.filter { !$0.isDefault }) ?? "nothing said")")
        put("", "\(support)/Orion RC/Defaults/history")
        put(#"<?xml version="1.0"?><plist version="1.0"><dict/></plist>"#, "Library/SafariTechnologyPreview/Bookmarks.plist")
        let channels = (OrionImport.detect(home: home) + SafariImport.detect(home: home)).map { "\($0.name) \($0.bundleID)" }
        record(
            "import flow: Orion RC and Safari Technology Preview are found with their own bundle ids",
            channels == ["Orion RC com.kagi.kagimacOS.RC", "Safari Technology Preview com.apple.SafariTechnologyPreview"], "\(channels)")
        let orionFiles = ["profiles", "Defaults/named_windows.plist", "Defaults/favourites.plist"].map { "\(support)/Orion RC/\($0)" }
        for path in orionFiles { put("not a plist", path) }
        let orion = OrionImport.detect(home: home).first?.profiles.first.map(ImportSheet.contents) ?? "none"
        for path in orionFiles { try? files.removeItem(at: home.appending(path: path)) }
        let orionWanted = "Couldn't read " + ["other profiles", "tabs", "bookmarks"].formatted(.list(type: .and))
        record("import flow: an Orion profile whose profile list, windows and favourites don't read says so", orion == orionWanted, orion)
        put(
            #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.duckduckgo.macos.browser</string></dict></plist>"#,
            "Applications/DuckDuckGo.app/Contents/Info.plist")
        let duck = Importers.detect(home: home).first { $0.family == .duckDuckGo }
        let exported = BookmarkImport.parse(
            Data(
                """
                <!DOCTYPE NETSCAPE-Bookmark-file-1>
                <DL><p>
                    <DT><A HREF="https://news.duck.example/" duckduckgo:favorite="true">News</A>
                    <DT><H3 FOLDED>Work</H3>
                    <DL><p>
                        <DT><A HREF="https://work.duck.example/">Desk</A>
                    </DL><p>
                </DL><p>
                """.utf8))
        let duckLogins = PasswordStore.entries(
            "\"title\",\"url\",\"username\",\"password\",\"notes\"\n\"Duck\",\"duck.example\",\"fin\",\"pw\",\"\"")?.entries
        record(
            "import flow: DuckDuckGo is found by its app and comes in by its own export files, favourites marked",
            duck?.wall == .exportOnly && duck?.profiles.first.map { ImportModel.has($0, .passwords) } == true
                && exported?.favourites.map(\.title) == ["News"] && exported?.tree.count == 2
                && duckLogins?.map { "\($0.origin) \($0.username)" } == ["https://duck.example fin"],
            "\(duck?.name ?? "not found"), favourites \(exported?.favourites.map(\.title) ?? []), \(duckLogins ?? [])")

        let engine = CommandBarEngine(manager: manager)
        let missing = ["arc", "brave", "cookies", "edge"].filter { word in
            !engine.items(input: word, scope: nil, textHits: [], suggestions: []).contains { item in
                if case .action(let action) = item.kind { return action.id == "import" }
                return false
            }
        }
        record("import flow: the command bar offers Import for a browser's name", missing.isEmpty, "missing for \(missing)")

        var shut = ImportedProfile(id: UUID(), key: "shut", name: "Shut", folder: home)
        shut.spaces = [ImportedSpace(id: UUID(), name: "Open", today: [.tab(ImportedTab(url: "https://open.example/"))])]
        shut.archive = ["https://open.example/", "https://closed.example/"].map {
            ImportedArchive(url: $0, title: "", archivedAt: Date(), spaceName: "Open")
        }
        let shutHaul = ImportBuilder.haul(
            ImportedBrowser(name: "Shut", bundleID: "shut", family: .chromium, root: home, profiles: [shut]),
            into: [shut.id: Profile.defaultID], taking: [.spaces, .archive], names: [])
        record(
            "import flow: a closed tab that comes across open is not archived as well",
            shutHaul.archive[Profile.defaultID]?.map(\.url.absoluteString) == ["https://closed.example/"],
            "\(shutHaul.archive)")
        let stamped = shutHaul.archive[Profile.defaultID]?.map(\.space) ?? []
        record(
            "import flow: an archived tab carries the id of the imported space it came from, so that space's lock covers it",
            stamped == [shut.spaces.first?.id], "\(stamped)")

        func used(_ name: String, _ bundleID: String, _ family: Family, days: Double) -> ImportedBrowser {
            let history = home.appending(path: "used-\(name)")
            FileManager.default.createFile(atPath: history.path, contents: Data())
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: history.path)
            var profile = ImportedProfile(id: UUID(), key: name, name: name, folder: home)
            profile.history = .chromium(history)
            return ImportedBrowser(name: name, bundleID: bundleID, family: family, root: home, profiles: [profile])
        }
        let usedBrowsers = [
            used("Firefox", "org.mozilla.firefox", .gecko, days: 9), used("Chrome", "com.google.Chrome", .chromium, days: 1),
            used("Yab", "yab", .yab, days: 0),
        ]
        let picks = ["org.mozilla.firefox", "dev.findles.Artemis", nil].map {
            ImportModel.preferred(usedBrowsers, default: $0)?.name ?? "none"
        }
        record(
            "import flow: the default browser is chosen first, else the one whose history changed last",
            picks == ["Firefox", "Yab", "Yab"], "\(picks)")
        let extensions = home.appending(path: "store-profile/Extensions")
        let store = "abcdefghijklmnopabcdefghijklmnop", unlisted = "ponmlkjihgfedcbaponmlkjihgfedcba"
        for (id, manifest) in [
            (store, #"{"name": "__MSG_appName__", "default_locale": "en_GB", "update_url": "https://clients2.google.com/service/update2/crx"}"#),
            (unlisted, #"{"name": "Elsewhere", "update_url": "https://elsewhere.example/crx"}"#),
        ] {
            let version = extensions.appending(path: "\(id)/1.0_0")
            try? FileManager.default.createDirectory(at: version.appending(path: "_locales/en_GB"), withIntermediateDirectories: true)
            try? Data(manifest.utf8).write(to: version.appending(path: "manifest.json"))
            try? Data(#"{"APPNAME": {"message": "Lab Helper"}}"#.utf8).write(to: version.appending(path: "_locales/en_GB/messages.json"))
        }
        var withExtensions = ImportedProfile(id: UUID(), key: "x", name: "X", folder: home)
        withExtensions.extensions = ChromiumData.storeExtensions(in: extensions.deletingLastPathComponent())
        withExtensions.bookmarks = [.tab(ImportedTab(url: "https://kept.example/"))]
        let extensionHaul = ImportBuilder.haul(
            ImportedBrowser(name: "X", bundleID: "x", family: .chromium, root: home, profiles: [withExtensions]),
            into: [withExtensions.id: Profile.defaultID], taking: [.bookmarks, .extensions], names: [])
        let folder = extensionHaul.bookmarks.last?.pinnedEntries.first
        record(
            "import flow: a Chrome Web Store extension lands as its store page, in a folder of its own",
            withExtensions.extensions == [ImportedTab(url: "https://chromewebstore.google.com/detail/\(store)", title: "Lab Helper")]
                && folder?.name == "Extensions from X" && folder?.children?.count == 1
                && extensionHaul.bookmarks.count == 2 && extensionHaul.extensionFolders == Set([folder?.id].compactMap { $0 }),
            "\(withExtensions.extensions) \(folder?.name ?? "no folder")")

        let loginData = home.appending(path: "noted/Login Data")
        sqlite(
            loginData,
            """
            CREATE TABLE logins(id INTEGER PRIMARY KEY, origin_url TEXT, username_value TEXT, password_value BLOB,
              signon_realm TEXT, blacklisted_by_user INTEGER);
            INSERT INTO logins VALUES (1, 'https://noted.example/', 'ann', CAST('pw' AS BLOB), 'https://noted.example/', 0);
            CREATE TABLE password_notes(id INTEGER PRIMARY KEY, parent_id INTEGER, key TEXT, value BLOB, date_created INTEGER);
            INSERT INTO password_notes VALUES (1, 1, '', CAST('door code 42' AS BLOB), 0);
            """)
        let noted = ChromiumData.logins([loginData], key: Data(count: 16)).logins
        let notedCSV = PasswordStore.csv(noted.map { ($0.title, $0.url, $0.username, $0.password, "", $0.notes) })
        record(
            "import flow: a Chromium password's note comes across with it",
            noted.map(\.notes) == ["door code 42"] && notedCSV.hasPrefix("name,url,username,password,notes\n")
                && notedCSV.hasSuffix(",\"door code 42\"\n"),
            notedCSV)

        manager.importer = nil
        ImportModel.open(in: manager, found: [usedBrowsers[2], usedBrowsers[0]], home: home)
        let opened = manager.importer
        manager.importer = nil
        record(
            "import flow: the sheet opens at once on browsers already found, the likeliest chosen",
            opened?.looking == false && opened?.browser?.name == "Yab", "\(opened?.browser?.name ?? "no sheet")")

        let contained = home.appending(path: "contained")
        put(#"{"spaces": []}"#, "contained/Library/Containers/com.orriginal.browsa/Data/Library/Application Support/Browser/state.json")
        let early = Importers.detect(home: contained, inContainers: false).filter { $0.family == .browsa }
        ImportModel.open(in: manager, found: [], home: contained)
        let sheet = manager.importer
        for _ in 0..<50 where sheet?.browser == nil { try? await Task.sleep(for: .milliseconds(100)) }
        manager.importer = nil
        record(
            "import flow: another app's container is looked in once the sheet opens, not before",
            early.isEmpty && sheet?.browser?.family == .browsa, "\(early.count), \(sheet?.browser?.name ?? "none")")

        testReimport(manager: manager, home: home)
        await testKeyless(manager: manager, home: home, put: put)
        await testSealedLogins(manager: manager, home: home)
        await testUnreadBeside(manager: manager, home: home)
        await testShutBookmarks(manager: manager, home: home, put: put)
        await testSafariUnread(manager: manager, home: home)
        await testCutExport(home: home)
        await testOddExport(home: home)
        await testKeptCookies(manager: manager, home: home)
        await testWebData(manager: manager, home: home)
        await testSafariExport(manager: manager, home: home)
        await testTakeBack(manager: manager, home: home)
        await testSitePermissions(manager: manager, home: home)
        await testShieldsDown(manager: manager, home: home)
    }

    /// Brave Shields down on one site keeps blocking off there; nothing wider, nothing but `braveShields`
    private static func testShieldsDown(manager: TabManager, home: URL) async {
        let prefs = try? JSONSerialization.jsonObject(with: Data(#"""
            {"profile": {"content_settings": {"exceptions": {
              "braveShields": {"shieldsdown.example,*": {"setting": 2}, "https://www.shieldsorigin.example:443,*": {"setting": 2},
                "[*.]shieldswide.example,*": {"setting": 2}, "*,*": {"setting": 2}, "shieldsup.example,*": {"setting": 1}},
              "shieldsAds": {"shieldsaggressive.example,*": {"setting": 2}}
            }}}}
            """#.utf8))
        let blocker = ContentBlocker.shared
        let sites = ["shieldsdown.example", "shieldsorigin.example", "shieldswide.example", "shieldsup.example", "shieldsaggressive.example"]
        let wasEnabled = blocker.isEnabled
        blocker.isEnabled = true
        defer {
            for site in sites { blocker.forgetSite(site) }
            blocker.isEnabled = wasEnabled
        }
        let (hosts, wide) = ChromiumImport.shieldsDown(prefs)
        blocker.setBlocks(.ads, false, on: "shieldsdown.example", ephemeral: false)
        var profile = ImportedProfile(id: UUID(), key: "shields", name: "Shields", folder: home)
        (profile.unblocked, profile.wideUnblocked) = (hosts, wide)
        let source = ImportedBrowser(name: "Brave", bundleID: "shields", family: .chromium, root: home, profiles: [profile])
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection = [.unblocked]
        model.destinations[profile.id] = Profile.defaultID
        await land(model, manager, withoutKey: true)
        let lines = if case .done(let lines) = model.phase { lines } else { [ImportModel.Line]() }
        let off = { (site: String) in [BlockingKind.ads, .trackers].allSatisfy { !blocker.blocks($0, on: site, ephemeral: false) } }
        record(
            "import flow: a site with Brave Shields down keeps blocking off here, and Shields entries for more than one site change nothing",
            hosts == ["shieldsdown.example", "www.shieldsorigin.example"] && wide == 2
                && off("shieldsdown.example") && off("www.shieldsorigin.example")
                && ["shieldswide.example", "shieldsup.example", "shieldsaggressive.example"].allSatisfy { blocker.siteChoices[$0] == nil }
                && lines == [
                    .ok("Blocking stays off on shieldsdown.example and shieldsorigin.example"),
                    .note("2 Shields settings for more than one site stayed behind"),
                ],
            "\(hosts) wide \(wide), \(sites.map { "\($0) \(String(describing: blocker.siteChoices[$0]))" }), \(lines)")

        blocker.setBlocks(.ads, true, on: "shieldsorigin.example", ephemeral: false)
        await model.reviewTakeBack(in: manager)
        let (going, staying) = (named(model.removal?.going), named(model.removal?.staying))
        await model.takeBack(in: manager)
        record(
            "import flow: removing an import turns blocking back on where it turned it off, keeping a site changed since and a kind off before",
            going == ["Blocking off": ["shieldsdown.example"]] && staying == ["Blocking off": ["shieldsorigin.example, changed since"]]
                && blocker.siteChoices["shieldsdown.example"] == [.ads: false] && blocker.blocks(.trackers, on: "shieldsdown.example", ephemeral: false)
                && blocker.siteChoices["shieldsorigin.example"]?[.ads] == nil && blocker.siteChoices["shieldsorigin.example"]?[.trackers] == false,
            "going \(going), staying \(staying), \(sites.map { "\($0) \(String(describing: blocker.siteChoices[$0]))" })")
    }

    /// site permissions: a refusal lands, an allow asks again, and wider or one-time answers stay behind
    private static func testSitePermissions(manager: TabManager, home: URL) async {
        let prefs = try? JSONSerialization.jsonObject(with: Data(#"""
            {"profile": {"content_settings": {"exceptions": {
              "media_stream_camera": {"https://cam.perm.example:443,*": {"setting": 1}, "https://nocam.perm.example:443,*": {"setting": 2},
                "https://mine.perm.example:443,*": {"setting": 2}, "https://kept.perm.example:443,*": {"setting": 1},
                "https://soon.perm.example:443,*": {"setting": 2, "expiration": "13400000000000000"}},
              "media_stream_mic": {"https://mic.perm.example:443,*": {"setting": 1}, "https://nomic.perm.example:443,*": {"setting": 2}},
              "geolocation": {"https://geo.perm.example:443,*": {"setting": 1}, "https://nogeo.perm.example:443,*": {"setting": 2},
                "[*.]wide.perm.example,*": {"setting": 2}, "https://once.perm.example:443,*": {"setting": 2, "session_model": 2}},
              "notifications": {"https://ping.perm.example:443,*": {"setting": 1}, "http://127.0.0.1:8080,*": {"setting": 2}},
              "automatic_downloads": {"https://dl.perm.example:443,*": {"setting": 1}, "https://nodl.perm.example:443,*": {"setting": 2}}
            }}}}
            """#.utf8))
        let (answers, wide) = ChromiumImport.permissions(prefs)
        let (target, drop) = scratch(manager, "Permissions Self-Test")
        defer { drop() }
        let store = target.sitePermissions
        store.set(.allow, for: "https://mine.perm.example", .camera, ephemeral: false)
        store.set(.allow, for: "https://kept.perm.example", .camera, ephemeral: false)
        var profile = ImportedProfile(id: UUID(), key: "perm", name: "Perm", folder: home)
        (profile.permissions, profile.widePermissions) = (answers, wide)
        let source = ImportedBrowser(name: "Perm", bundleID: "perm", family: .chromium, root: home, profiles: [profile])
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection = [.permissions]
        model.destinations[profile.id] = target.id
        await land(model, manager, withoutKey: true)
        let lines = if case .done(let lines) = model.phase { lines } else { [ImportModel.Line]() }
        let ask = { (origin: String, kind: SitePermission) in store.decision(for: origin, kind, ephemeral: false) }
        for (kind, host) in [(SitePermission.camera, "cam"), (.microphone, "mic"), (.location, "geo"), (.notifications, "ping"), (.downloads, "dl")] {
            let refused = kind == .notifications ? "http://127.0.0.1:8080" : "https://no\(host).perm.example"
            let (allowed, kept) = (ask("https://\(host).perm.example", kind), ask(refused, kind))
            record(
                "import flow: a site allowed the \(kind.label.lowercased()) elsewhere asks again here, and a refusal stays refused",
                allowed == nil && kept == .deny, "allowed → \(String(describing: allowed)), refused → \(String(describing: kept))")
        }
        record(
            "import flow: answers for more than one site or one visit stay behind, and an answer already here is kept",
            wide == 1 && answers["https://once.perm.example"] == nil && answers["https://soon.perm.example"] == nil
                && ask("https://mine.perm.example", .camera) == .allow
                && lines == [
                    .ok("5 sites you refused stay refused"),
                    .note("5 sites will ask again for camera, microphone, location, notifications or downloads"),
                    .note("1 answer for more than one site stayed behind"),
                ],
            "wide \(wide), \(answers.keys.sorted()), \(lines)")

        let moz = home.appending(path: "perm-gecko/permissions.sqlite")
        try? FileManager.default.createDirectory(at: moz.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        if sqlite3_open(moz.path, &db) == SQLITE_OK {
            sqlite3_exec(
                db, """
                CREATE TABLE moz_perms (id INTEGER PRIMARY KEY, origin TEXT, type TEXT, permission INTEGER, expireType INTEGER,
                  expireTime INTEGER, modificationTime INTEGER);
                INSERT INTO moz_perms (origin, type, permission, expireType) VALUES
                  ('https://cam.fox.example', 'camera', 1, 0), ('https://nocam.fox.example', 'camera', 2, 0),
                  ('https://geo.fox.example:8443', 'geo', 2, 0), ('https://ping.fox.example', 'desktop-notification', 2, 0),
                  ('https://mic.fox.example', 'microphone', 2, 1), ('https://box.fox.example^userContextId=1', 'camera', 2, 0),
                  ('https://pop.fox.example', 'popup', 2, 0);
                """, nil, nil, nil)
            sqlite3_close(db)
        }
        let fox = GeckoImport.permissions(moz)[0] ?? [:]
        record(
            "import flow: Firefox's lasting answers come across per origin; session, container and other kinds stay behind",
            fox == [
                "https://cam.fox.example": [.camera: true], "https://nocam.fox.example": [.camera: false],
                "https://geo.fox.example:8443": [.location: false], "https://ping.fox.example": [.notifications: false],
            ], "\(fox)")

        store.set(.allow, for: "https://nogeo.perm.example", .location, ephemeral: false)
        await model.reviewTakeBack(in: manager)
        let (going, staying) = (named(model.removal?.going), named(model.removal?.staying))
        await model.takeBack(in: manager)
        record(
            "import flow: removing an import forgets the refusals it brought, keeping one changed since",
            going["Site permissions"]?.count == 4 && staying == ["Site permissions": ["https://nogeo.perm.example, location, changed since"]]
                && ask("https://nocam.perm.example", .camera) == nil && ask("http://127.0.0.1:8080", .notifications) == nil
                && ask("https://nogeo.perm.example", .location) == .allow && ask("https://mine.perm.example", .camera) == .allow,
            "going \(going), staying \(staying)")
    }

    /// a browser imported again brings only the pins and bookmarks it gained, into the folders they sit in
    private static func testReimport(manager: TabManager, home: URL) {
        let space = UUID()
        let profile = UUID()
        let (target, drop) = scratch(manager, "Re-import Self-Test")
        defer { drop() }
        func pin(_ host: String) -> ImportedItem { .tab(ImportedTab(url: "https://\(host).again.example/")) }
        func run(_ pins: [ImportedItem], _ marks: [ImportedItem]) -> (merged: Int, bookmarks: Int) {
            var source = ImportedProfile(id: profile, key: "again", name: "Again", folder: home)
            source.spaces = [ImportedSpace(id: space, name: "Again", pinned: pins)]
            source.bookmarks = marks
            let browser = ImportedBrowser(name: "Again", bundleID: "again", family: .chromium, root: home, profiles: [source])
            let landed = manager.importBrowser(
                ImportBuilder.haul(browser, into: [profile: target.id], taking: [.spaces, .bookmarks], names: []))
            return (landed.merged, landed.bookmarks)
        }
        let first = run([pin("a"), .folder(name: "Docs", expanded: true, [pin("b")])], [pin("m1")])
        let second = run(
            [pin("a"), pin("c"), .folder(name: "Docs", expanded: true, [pin("b"), pin("d")])], [pin("m1"), pin("m2")])
        let landed = manager.spaces.first { $0.id == space }
        let docs = landed?.folders.first { $0.name == "Docs" }
        let marks = manager.spaces.flatMap(\.folders).first { $0.name == "Imported bookmarks from Again" }
        record(
            "import flow: importing again adds exactly the 2 pins and 1 bookmark the browser gained, in their folders",
            first.merged == 0 && first.bookmarks == 1 && second.merged == 2 && second.bookmarks == 1
                && landed?.tabs.count == 6 && docs?.children.count == 2 && marks?.children.count == 2,
            "first \(first), second \(second), \(landed?.tabs.count ?? 0) tabs, Docs \(docs?.children.count ?? 0), "
                + "bookmarks \(marks?.children.count ?? 0)")
    }

    /// Remove What Was Imported takes back what one import added, only once the owner unlocks what is locked
    private static func testTakeBack(manager: TabManager, home: URL) async {
        let dir = home.appending(path: "takeback")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let history = dir.appending(path: "History.json")
        try? Data(
            #"{"metadata": {"browser_name": "Safari", "data_type": "history", "schema_version": 1}, "history": [{"url": "https://seen.takeback.example/", "time_usec": 1.7e15, "visits_count": 4}, {"url": "https://new.takeback.example/", "time_usec": 1.7e15, "visits_count": 2}]}"#
                .utf8
        ).write(to: history)
        let csv = dir.appending(path: "Passwords.csv")
        try? Data("name,url,username,password\nBack,https://login.takeback.example/,fin,lab-secret\n".utf8).write(to: csv)
        let (autofill, restoreAutofill) = scratchAutofill()
        let custom = Bangs.custom
        let (check, unlockedAt) = (OwnerUnlock.check, OwnerUnlock.unlockedAt)
        let (target, drop) = scratch(manager, "Take Back Self-Test")
        let (main, side, space) = (UUID(), UUID(), UUID())
        defer {
            if let profile = manager.core.profile(side) {
                for space in manager.spaces where space.profileID == side { manager.deleteSpace(space) }
                manager.deleteProfile(profile)
            }
            PasswordStore.shared.deleteAll(in: target.id)
            Bangs.setCustom(custom)
            restoreAutofill()
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
            drop()
        }
        var asked: [String] = []
        var answer = true
        var whileAsking = {}
        OwnerUnlock.check = { reason in
            asked.append(reason)
            whileAsking()
            return answer
        }
        func run(savingMidway origin: String? = nil, appleFile: URL? = nil) async -> ImportModel {
            func pin(_ host: String, _ title: String) -> ImportedItem {
                .tab(ImportedTab(url: "https://\(host).takeback.example/", title: title))
            }
            var first = ImportedProfile(id: main, key: "main", name: "Main", folder: dir)
            first.spaces = [
                ImportedSpace(
                    id: space, name: "Taken Back", pinned: [pin("alpha", "Alpha"), .folder(name: "Docs", expanded: true, [pin("beta", "Beta")])])
            ]
            first.favourites = [ImportedTab(url: "https://fav.takeback.example/", title: "Fav")]
            (first.history, first.historyCount) = (.safariExport(history), 2)
            (first.logins, first.loginCount) = (.csv(csv), 1)
            first.searches = [ImportedSearch(name: "Back", keyword: "back", template: "https://back.example/?q={q}")]
            first.addresses = [SavedAddress(givenName: "Taken", familyName: "Back")]
            first.cards = [(SavedCard(nickname: "Back Card", expiryMonth: 4, expiryYear: 2031, brand: .visa, last4: "1111"), "4111111111111111", nil)]
            first.cardCount = 1
            var second = ImportedProfile(id: side, key: "side", name: "Take Back Side", folder: dir)
            second.spaces = [ImportedSpace(id: UUID(), name: "Side", pinned: [pin("side", "Side Tab")])]
            let source = ImportedBrowser(name: "Take Back", bundleID: "takeback", family: .chromium, root: dir, profiles: [first, second])
            let model = ImportModel(browsers: [source])
            model.choose(source)
            model.selection = Set(model.available)
            model.destinations[main] = target.id
            model.destinations[side] = side
            model.passwordFile = appleFile
            // a login saved from a page while the password step is suspended, before importLogins returns
            let saving = origin.map { origin in
                Task {
                    while !Task.isCancelled, model.phase != .working("Passwords…") { await Task.yield() }
                    if !Task.isCancelled { _ = PasswordStore.shared.save(origin: origin, username: "ann", password: "pw", in: target.id) }
                }
            }
            await land(model, manager, withoutKey: true)
            saving?.cancel()
            return model
        }
        /// cards another group left in the store stay out of the comparison and are named in the detail
        let cardsBefore = Set(autofill.cards.map(\.id))
        let mine = { (card: SavedCard) in cardsBefore.contains(card.id) || card.nickname == "Back Card" }
        func state() -> [String] {
            [
                "\(manager.spaces.map(\.id))", "\(manager.spaces.flatMap(\.folders).map(\.id))", "\(manager.spaces.flatMap(\.tabs).map(\.id))",
                "\(manager.profiles.flatMap(\.essentials).map(\.id))", "\(manager.profiles.map(\.id))",
                "\(target.history.entries.map { "\($0.url) \($0.visitCount)" }.sorted())", "\(PasswordStore.shared.logins.map(\.id))",
                "\(autofill.addresses.map(\.id))", "\(autofill.cards.filter(mine).map(\.id))", "\(Bangs.custom.map(\.trigger))",
            ]
        }
        // a pinned tab as the sidebar names it: the import's title until it loads, then the page's
        let shown = { (host: String) in manager.spaces.flatMap(\.tabs).first { $0.pinnedURL?.host() == "\(host).takeback.example" }?.displayTitle ?? host }
        target.history.record(url: URL(string: "https://seen.takeback.example/")!, title: "Seen")
        let parts = ["spaces", "folders", "tabs", "favourites", "profiles", "history", "logins", "addresses", "cards", "searches"]
        let before = state()

        let whole = await run()
        let ready = whole.canTakeBack
        let resave = { manager.core.profile(side)?.sitePermissions.saveNow() }
        resave()
        // the namer retitles a tab at the review's next suspension after an unlock ask: the last plan's first jar read
        let alphaPin = manager.spaces.flatMap(\.tabs).first { $0.pinnedURL?.host() == "alpha.takeback.example" }
        // a pin is named by its page, which a never-loaded one gets once parked, as on restore
        if let alphaPin, let page = alphaPin.pinnedURL, (alphaPin.url ?? alphaPin.pendingURL) == nil { alphaPin.park(at: page) }
        let alphaPage = alphaPin.flatMap { $0.url ?? $0.pendingURL }
        whileAsking = { Task { if whole.phase != .reviewing { TabNameStore.shared.setGenerated("Alpha, named mid-review", for: alphaPage) } } }
        await whole.reviewTakeBack(in: manager)
        whileAsking = {}
        let going = named(whole.removal?.going)
        let goingTabs = ["Alpha, named mid-review", shown("beta"), "Side Tab"]
        TabNameStore.shared.clearGenerated(for: alphaPage)
        // a store's second save keeps the first beside it as a backup; a save in flight stages its file beside it
        resave()
        let staged = Profile.directory(for: side).appending(path: "permissions.json.sb-94ad312b-00UMd7")
        FileManager.default.createFile(atPath: staged.path, contents: Data())
        let linked = Profile.directory(for: side).appending(path: "permissions.json.bak-next")
        FileManager.default.createFile(atPath: linked.path, contents: Data())
        // a queued write still under way when Remove is pressed
        let midWrite = Profile.directory(for: side).appending(path: "Mid-write")
        AppStorageLocation.enqueueDurable {
            FileManager.default.createFile(atPath: midWrite.path, contents: Data())
            Thread.sleep(forTimeInterval: 3)
            try? FileManager.default.removeItem(at: midWrite)
        }
        for _ in 0..<1000 where !FileManager.default.fileExists(atPath: midWrite.path) { try? await Task.sleep(for: .milliseconds(10)) }
        // the namer retitles a tab, and the history cap drops an imported page
        let retitled = manager.spaces.flatMap(\.tabs).first { ($0.url ?? $0.pendingURL)?.host()?.hasSuffix(".takeback.example") == true }
        let page = retitled.flatMap { $0.url ?? $0.pendingURL }
        let fav = manager.profiles.flatMap(\.essentials).first { ($0.url ?? $0.pendingURL)?.host() == "fav.takeback.example" }
        let favPage = fav.flatMap { $0.url ?? $0.pendingURL }
        TabNameStore.shared.setGenerated("Renamed by the namer", for: page)
        TabNameStore.shared.setGenerated("Fav, renamed", for: favPage)
        let shownAs = [retitled?.displayTitle, fav?.displayTitle]
        target.history.forget { $0.url.host() == "new.takeback.example" }
        await whole.takeBack(in: manager)
        TabNameStore.shared.clearGenerated(for: page)
        TabNameStore.shared.clearGenerated(for: favPage)
        for file in [staged, linked] { try? FileManager.default.removeItem(at: file) }
        let (sideStays, reshown) = (manager.core.profile(side) != nil, whole.phase == .reviewing)
        let relisted = named(whole.removal?.going)
        let differ = reshown ? "\(Set(relisted.keys).union(going.keys).filter { relisted[$0] != going[$0] }.sorted())" : "none"
        let after = state()
        record(
            "import flow: removing an import takes back exactly what it added; what was there before stays as it was",
            ready && after == before && whole.tookBack,
            (zip(zip(parts, before), after).filter { $0.1 != $1 }.map { "\($0.0) \($0.1) → \($1)" }
                + ["other cards \(autofill.cards.filter { !mine($0) }.map(\.holder))"]).joined(separator: " · "))
        record(
            "import flow: the removal names everything that will go, grouped by kind, before it goes",
            going == [
                "Profiles": ["Take Back Side"], "Spaces": ["Taken Back", "Side"], "Folders": ["Docs"], "Tabs": Set(goingTabs),
                "Favourites": ["Fav"], "History": ["https://new.takeback.example/"], "Passwords": ["login.takeback.example, fin"],
                "Site searches": ["back"], "Addresses": ["Taken Back"], "Cards": ["Back Card •••• 1111"],
            ],
            "\(going)")
        record(
            "import flow: a profile's own store saving again, or mid-save, or a write under way at Remove still lets the profile go",
            !sideStays && !reshown && whole.tookBack, "profile stays \(sideStays), shown again with \(differ) changed")
        record(
            "import flow: a tab retitling itself, or the history cap dropping an imported page, between the review and Remove still lets it go",
            shownAs == ["Renamed by the namer", "Fav, renamed"] && !reshown && whole.tookBack, "retitled \(shownAs), shown again with \(differ) changed")

        let grown = await run()
        let standIn = Profile.directory(for: side).appending(path: "Stand-in")
        try? FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        await grown.reviewTakeBack(in: manager)
        let grownStays = named(grown.removal?.staying)
        // a tab opened into an imported space while Remove is still reading the cookie jars
        let removing = Task { await grown.takeBack(in: manager) }
        await Task.yield()
        let opened = manager.newTab(select: false, in: manager.spaces.first { $0.id == space }, opensBar: false)
        let renamed = manager.spaces.first { $0.id == space }?.tabs.first { $0.pinnedURL?.host() == "alpha.takeback.example" }
        renamed?.customName = "Renamed mid-Remove"
        await removing.value
        // a list shown again is confirmed the way a person would, by pressing Remove once more
        let again = grown.removal?.changed == true ? named(grown.removal?.going) : nil
        if again != nil { await grown.takeBack(in: manager) }
        let kept = manager.core.profile(side) != nil && FileManager.default.fileExists(atPath: standIn.path)
        record(
            "import flow: Remove keeps an imported profile that has gained a folder since the import",
            kept && grownStays["Profiles"] == ["Take Back Side, holds more than this import"] && grown.tookBack,
            "kept \(kept), staying \(grownStays), shown again \(again.map { "\($0)" } ?? "no")")
        let openedIn = manager.spaces.first { $0.tabs.contains { $0 === opened } }
        let renamedKept = renamed.map { tab in openedIn?.tabs.contains { $0 === tab } == true } == true
        record(
            "import flow: a tab opened into an imported space, or an imported tab renamed, while Remove is under way stays, and so does its space",
            openedIn?.id == space && renamedKept && again != nil && grown.tookBack,
            "opened tab in \(openedIn?.name ?? "no space"), renamed kept \(renamedKept), shown again \(again.map { "\($0)" } ?? "no")")
        if let openedIn { manager.deleteSpace(openedIn) }
        try? FileManager.default.removeItem(at: standIn)
        if let profile = manager.core.profile(side) {
            for space in manager.spaces where space.profileID == side { manager.deleteSpace(space) }
            manager.deleteProfile(profile)
        }

        let midSave = await run(savingMidway: "https://page.takeback.example")
        let pageLogin = PasswordStore.shared.logins.first { $0.origin == "https://page.takeback.example" }
        let receipted = midSave.receipt?.logins.map(\.id) ?? []
        await midSave.reviewTakeBack(in: manager)
        let midGoing = named(midSave.removal?.going)["Passwords"] ?? []
        await midSave.takeBack(in: manager)
        let pageKept = pageLogin.map { login in PasswordStore.shared.logins.contains { $0.id == login.id } } == true
        record(
            "import flow: a login saved elsewhere while the import's passwords come in isn't the import's, and Remove leaves it",
            pageLogin.map { !receipted.contains($0.id) } == true && receipted.count == 1 && pageKept && midSave.tookBack,
            "saved \(pageLogin != nil), receipt holds \(receipted.count), going \(midGoing.sorted()), kept \(pageKept), removed \(midSave.tookBack)")
        if let pageLogin { PasswordStore.shared.delete(pageLogin) }

        let halted = await run()
        let landedState = state()
        // a cookie the import set, so Remove has a jar to clear
        let targetJar = target.dataStore.httpCookieStore
        let baked = HTTPCookie(properties: [.domain: "jar.takeback.example", .path: "/", .name: "back", .value: "lab"])
        if let baked {
            await targetJar.setCookie(baked)
            halted.receipt?.cookies[target.id, default: []].append(baked)
        }
        await halted.reviewTakeBack(in: manager)
        // Stop, as Esc does, while Remove waits on the unlock or the cookie jars
        let halting = Task { await halted.takeBack(in: manager) }
        await Task.yield()
        halted.stop()
        await halting.value
        record(
            "import flow: Stop while Remove waits takes nothing and shows the list again",
            state() == landedState && halted.phase == .reviewing && !halted.stopping && !halted.tookBack,
            "\(zip(zip(parts, landedState), state()).filter { $0.1 != $1 }.map { $0.0.0 }) changed, phase \(halted.phase), stopping \(halted.stopping)")
        // what is left of the import once Remove is clearing the jar, when a person could still change it
        let clearing = Task { await halted.takeBack(in: manager) }
        await Task.yield()
        var midway: [String]?
        while midway == nil, halted.phase == .working("Removing…") {
            if !manager.spaces.contains(where: { $0.id == space }) {
                midway = (PasswordStore.shared.logins.contains { $0.origin == "https://login.takeback.example" } ? ["login"] : [])
                    + (autofill.cards.contains { $0.nickname == "Back Card" } ? ["card"] : []) + (manager.core.profile(side) != nil ? ["profile"] : [])
            }
            await Task.yield()
        }
        await clearing.value
        let crumbs = await targetJar.allCookies().filter { $0.domain.hasSuffix("jar.takeback.example") }
        record(
            "import flow: once Remove has started taking, all it takes but cookies is already gone, and the import's cookie goes too",
            baked != nil && midway == [] && crumbs.isEmpty && halted.tookBack && state() == before,
            "left while clearing \(midway.map { "\($0)" } ?? "never seen"), cookie \(crumbs.map(\.value)), removed \(halted.tookBack)")

        // an Apple Passwords export (CXF) chosen alongside, carrying a card
        let appleFile = dir.appending(path: "Passwords.json")
        let appleCard: [String: Any] = ["type": "credit-card", "number": "5555 5555 5555 4444", "fullName": "Fin Back", "expiryDate": "2030-06"]
        let cxf: [String: Any] = ["version": ["major": 1, "minor": 0], "accounts": [["id": "acct", "items": [["id": "card", "credentials": [appleCard]]]]]]
        try? JSONSerialization.data(withJSONObject: cxf).write(to: appleFile)
        let apple = await run(appleFile: appleFile)
        await apple.reviewTakeBack(in: manager)
        let appleGoing = named(apple.removal?.going)["Cards"] ?? []
        await apple.takeBack(in: manager)
        let appleLeft = autofill.cards.filter { $0.last4 == "4444" }
        record(
            "import flow: a card from an Apple Passwords export brought in with the import is listed and goes with Remove",
            appleGoing.contains { $0.hasSuffix("4444") } && appleLeft.isEmpty && apple.tookBack && state() == before,
            "going \(appleGoing.sorted()), left \(appleLeft.map(\.last4)), removed \(apple.tookBack)")
        for card in appleLeft { autofill.delete(card) }

        let locked = await run()
        // an archived tab the import filed from the space about to lock
        let shelved = UUID()
        target.archive.add(
            id: shelved, url: URL(string: "https://shelved.takeback.example/")!, title: "Shelved", spaceName: "Taken Back", space: space, name: nil)
        locked.receipt?.archive.insert(shelved)
        manager.spaces.first { $0.id == space }?.requiresUnlock = true
        (answer, asked) = (false, [])
        await locked.reviewTakeBack(in: manager)
        let (shutGoing, shutStaying, refused) = (named(locked.removal?.going), named(locked.removal?.staying), asked)
        let shutTabs = Set([shown("alpha"), shown("beta")].map { "\($0), in a locked space" })
        locked.cancelTakeBack()
        // the app going to the background between the review and Remove relocks the space
        let othersUnlocked = manager.spaces.filter { $0.requiresUnlock && !SpaceLock.shared.isLocked($0) && $0.id != space }
        let relock = { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        let lockedTabs = { Set([shown("alpha"), shown("beta")].map { "\($0), in a locked space" }) }
        (answer, asked) = (true, [])
        await locked.reviewTakeBack(in: manager)
        relock()
        answer = false
        var offered: [Bool] = []
        whileAsking = { offered.append(locked.phase == .reviewing) }
        await locked.takeBack(in: manager)
        whileAsking = {}
        let (relockAsked, relockStays, relockTabs) =
            (asked.count, locked.removal?.changed == true ? named(locked.removal?.staying)["Tabs"] : nil, lockedTabs())
        // refused at Remove, the space isn't asked again; a renamed favourite shows the list again
        let lockedFav = manager.profiles.flatMap(\.essentials).first { $0.pinnedURL?.host() == "fav.takeback.example" }
        lockedFav?.customName = "Locked Fav"
        answer = true
        await locked.takeBack(in: manager)
        let reasked = asked.count - relockAsked
        lockedFav?.customName = nil
        locked.cancelTakeBack()
        // relocked while Remove reads the cookie jars
        (answer, asked) = (true, [])
        await locked.reviewTakeBack(in: manager)
        let midRemove = Task { await locked.takeBack(in: manager) }
        await Task.yield()
        relock()
        await midRemove.value
        let (midAsked, midStays, midTabs) =
            (asked.count, locked.removal?.changed == true ? named(locked.removal?.staying)["Tabs"] : nil, lockedTabs())
        locked.cancelTakeBack()
        (answer, asked) = (true, [])
        await locked.reviewTakeBack(in: manager)
        let reviewAsked = asked.count
        relock()
        await locked.takeBack(in: manager)
        for other in othersUnlocked { SpaceLock.shared.requireUnlock(for: other) }
        let lockedAgain = locked.removal?.changed == true ? "\(named(locked.removal?.staying))" : "no"
        let lockedLeft = zip(zip(parts, before), state()).filter { $0.1 != $1 }.map { "\($0.0) \($0.1) → \($1)" }
        record(
            "import flow: a locked space, passwords and cards go only once the owner unlocks them, and stay named when refused",
            refused == Array(repeating: "remove what came in from Take Back", count: 3)
                && shutStaying["Tabs"] == shutTabs
                && shutStaying["Passwords"] == ["login.takeback.example, fin, not unlocked"]
                && shutStaying["Cards"] == ["Back Card •••• 1111, not unlocked"]
                && shutGoing["Passwords"] == nil && shutGoing["Cards"] == nil && shutGoing["Spaces"] == ["Side"]
                && reviewAsked == 3 && state() == before,
            "asked \(refused), staying \(shutStaying), going \(shutGoing.keys.sorted()); unlocked: asked \(reviewAsked), shown again \(lockedAgain), left \(lockedLeft)")
        let shelf = target.archive.entries.filter { $0.id == shelved }.map(\.title)
        record(
            "import flow: an archived tab a locked space filed stays named while the space is shut, and goes once it is unlocked",
            shutStaying["Archived tabs"] == ["Shelved, in a locked space"] && shutGoing["Archived tabs"] == nil && shelf.isEmpty,
            "staying \(shutStaying["Archived tabs"] ?? []), going \(shutGoing["Archived tabs"] ?? []), left \(shelf)")
        record(
            "import flow: a space relocked between the review and Remove asks again, and stays named if refused",
            relockAsked == 4 && relockStays == relockTabs && reasked == 0 && asked.count == 4 && state() == before,
            "refused: asked \(relockAsked), staying \(relockStays.map { "\($0)" } ?? "nothing, not shown again"), asked again \(reasked); granted: asked \(asked.count), left \(lockedLeft)")
        record(
            "import flow: while Remove waits on an unlock it offers no Cancel or second Remove",
            offered == [false], "list offered while asking: \(offered)")
        record(
            "import flow: a space relocked while Remove reads the cookie jars stays, and the list is shown again",
            midAsked == 3 && midStays == midTabs, "asked \(midAsked), staying \(midStays.map { "\($0)" } ?? "nothing, not shown again")")

        // the import's only trace in a locked space is a tab that space archived: the lock is still asked
        let shelfOnly = await run()
        let lockHome = manager.spaces.first { $0.profileID == target.id && shelfOnly.receipt?.spaces[$0.id] == nil }
        let filedHere = UUID()
        target.archive.add(
            id: filedHere, url: URL(string: "https://filed.takeback.example/")!, title: "Filed", spaceName: lockHome?.name ?? "", space: lockHome?.id,
            name: nil)
        shelfOnly.receipt?.archive.insert(filedHere)
        lockHome?.requiresUnlock = true
        (answer, asked) = (false, [])
        await shelfOnly.reviewTakeBack(in: manager)
        let (shelfAsked, shelfStays) = (asked.count, named(shelfOnly.removal?.staying)["Archived tabs"])
        shelfOnly.cancelTakeBack()
        (answer, asked) = (true, [])
        await shelfOnly.reviewTakeBack(in: manager)
        let (grantAsked, shelfGoing) = (asked.count, named(shelfOnly.removal?.going)["Archived tabs"])
        await shelfOnly.takeBack(in: manager)
        let shelfLeft = target.archive.entries.filter { $0.id == filedHere }.map(\.title)
        lockHome?.requiresUnlock = false
        target.archive.forget { $0.id == filedHere }
        record(
            "import flow: a locked space whose only trace of the import is a tab it archived is asked to unlock, and the tab goes once it is",
            lockHome != nil && shelfAsked == 3 && shelfStays == ["Filed, in a locked space"] && grantAsked == 3 && shelfGoing == ["Filed"]
                && shelfLeft.isEmpty && state() == before,
            "refused: asked \(shelfAsked), staying \(shelfStays ?? []); granted: asked \(grantAsked), going \(shelfGoing ?? []), left \(shelfLeft)")

        // a routing rule made since that sends links into an imported space
        let routedRun = await run()
        RoutingStore.shared.add(pattern: "routed.takeback.example", spaceID: space)
        await routedRun.reviewTakeBack(in: manager)
        let (routedStays, routedGoing) = (named(routedRun.removal?.staying)["Spaces"], named(routedRun.removal?.going)["Spaces"])
        await routedRun.takeBack(in: manager)
        let routeRule = RoutingStore.shared.rules.first { $0.spaceID == space }
        let ruleKept = routeRule != nil && manager.spaces.contains { $0.id == space }
        if let routeRule { RoutingStore.shared.remove(routeRule) }
        if let routedSpace = manager.spaces.first(where: { $0.id == space }) { manager.deleteSpace(routedSpace) }
        record(
            "import flow: an imported space that links are routed to since stays, named, and so does the rule",
            routedStays == ["Taken Back, links route to it"] && routedGoing == ["Side"] && ruleKept && routedRun.tookBack && state() == before,
            "staying \(routedStays ?? []), going \(routedGoing ?? []), rule and space kept \(ruleKept)")

        // a favourite moved to another profile since, as a paired Mac's sync can
        let movedRun = await run()
        let movedFav = target.essentials.first { $0.pinnedURL?.host() == "fav.takeback.example" }
        let elsewhere = manager.core.profile(Profile.defaultID)
        if let movedFav, let elsewhere, elsewhere !== target {
            target.essentials.removeAll { $0 === movedFav }
            elsewhere.essentials.append(movedFav)
        }
        await movedRun.reviewTakeBack(in: manager)
        let movedStays = named(movedRun.removal?.staying)["Favourites"]
        await movedRun.takeBack(in: manager)
        let favKept = elsewhere?.essentials.contains { $0 === movedFav } == true
        if let movedFav, favKept { manager.removeEssential(movedFav) }
        record(
            "import flow: a favourite moved to another profile since the import stays",
            movedFav != nil && movedStays == ["Fav, changed since"] && favKept && movedRun.tookBack && state() == before,
            "staying \(movedStays ?? []), kept \(favKept)")

        // an imported archived tab the archive's cap drops while the review is open
        let cappedRun = await run()
        let evicted = UUID()
        target.archive.add(
            id: evicted, url: URL(string: "https://evicted.takeback.example/")!, title: "Evicted", spaceName: "Taken Back", space: space, name: nil)
        cappedRun.receipt?.archive.insert(evicted)
        await cappedRun.reviewTakeBack(in: manager)
        let cappedGoing = named(cappedRun.removal?.going)["Archived tabs"]
        target.archive.forget { $0.id == evicted }
        await cappedRun.takeBack(in: manager)
        let (cappedDone, cappedAgain) = (cappedRun.tookBack, cappedRun.removal?.changed == true)
        if cappedAgain { await cappedRun.takeBack(in: manager) }
        record(
            "import flow: an imported archived tab the archive's cap drops during the review doesn't hold up Remove",
            cappedGoing == ["Evicted"] && cappedDone && !cappedAgain && state() == before,
            "going \(cappedGoing ?? []), removed \(cappedDone), shown again \(cappedAgain)")

        let edited = await run()
        let alpha = manager.spaces.first { $0.id == space }?.tabs.first { $0.pinnedURL?.host() == "alpha.takeback.example" }
        alpha?.customName = "Mine"
        target.history.record(url: URL(string: "https://new.takeback.example/")!, title: "New")
        Bangs.setCustom(Bangs.custom.map { $0.trigger == "back" ? Bang(trigger: "back", name: "Mine", template: "https://mine.example/?q={q}") : $0 })
        manager.core.profile(side)?.archive.add(
            id: UUID(), url: URL(string: "https://kept.takeback.example/")!, title: "Kept", spaceName: "Side", name: nil)
        await edited.reviewTakeBack(in: manager)
        let stays = named(edited.removal?.staying)
        let fav2 = manager.profiles.flatMap(\.essentials).first { $0.pinnedURL?.host() == "fav.takeback.example" }
        fav2?.customName = "My Fav"
        await edited.takeBack(in: manager)
        let favAgain = edited.removal?.changed == true ? named(edited.removal?.staying)["Favourites"] : nil
        fav2?.customName = nil
        if var address = autofill.addresses.first(where: { $0.givenName == "Taken" }) {
            address.familyName = "Kept"
            autofill.save(address)
        }
        await edited.takeBack(in: manager)
        let (shownAgain, restays) = (edited.removal?.changed == true && edited.phase == .reviewing, named(edited.removal?.staying))
        await edited.takeBack(in: manager)
        record(
            "import flow: something changed between the review and Remove shows the list again, naming it, and it stays",
            favAgain == ["My Fav, changed since"] && shownAgain && restays["Addresses"] == ["Taken Back, changed since"]
                && restays["Favourites"] == nil && autofill.addresses.contains { $0.familyName == "Kept" } && edited.tookBack,
            "favourite renamed: shown again with \(favAgain.map { "\($0)" } ?? "no"); address: shown again \(shownAgain), staying \(restays), addresses \(autofill.addresses.map(\.name))")
        let left = manager.spaces.first { $0.id == space }
        record(
            "import flow: what changed after the import stays, and the removal names it",
            stays["Tabs"] == ["Mine, changed since"] && stays["History"] == ["https://new.takeback.example/, visited since"]
                && stays["Spaces"] == ["Taken Back, holds what stays"] && left?.tabs.map(\.displayTitle) == ["Mine"]
                && stays["Site searches"] == ["back, changed since"] && stays["Profiles"] == ["Take Back Side, holds more than this import"]
                && target.history.entries.contains { $0.url.host() == "new.takeback.example" }
                && PasswordStore.shared.logins.allSatisfy { $0.profile != target.id },
            "staying \(stays), left \(left?.tabs.map(\.displayTitle) ?? [])")
    }

    /// Safari's export zip: files named in the Mac's language, a history file per profile, cards in plain text
    private static func testSafariExport(manager: TabManager, home: URL) async {
        func file(_ kind: String, _ body: String) -> Data {
            Data(#"{"metadata": {"browser_name": "Safari", "data_type": "\#(kind)", "schema_version": 1}, \#(body)}"#.utf8)
        }
        let zip = zipped(
            [
                "Verlauf.json": file("history", #""history": [{"url": "https://seven.example/", "time_usec": 1.7e15, "visits_count": 7}]"#),
                "Verlauf - Arbeit.json": file("history", #""history": [{"url": "https://work.example/", "time_usec": 1.7e15}]"#),
                "Zahlungskarten.json": file(
                    "payment_cards",
                    #""payment_cards": [{"card_number": "4111 1111 1111 1111", "card_name": "Lab Visa", "cardholder_name": "Lab Person", "card_expiration_month": 4, "card_expiration_year": 2031}]"#),
            ], in: home, name: "safari-export")
        guard let zip, let read = await SafariImport.readExport(zip) else {
            return record("import flow: the Safari export fixture reads", false)
        }
        let (store, restore) = scratchAutofill()
        let (profile, drop) = scratch(manager, "Safari Export Self-Test")
        defer {
            restore()
            drop()
            try? FileManager.default.removeItem(at: read.root)
        }
        let histories = read.profiles.map { each in
            "\(each.name): " + (each.history.map(Importers.history) ?? []).map { "\($0.url) \($0.visitCount)" }.joined()
        }
        let model = ImportModel(browsers: [read])
        model.choose(read)
        model.selection = [.cards]
        for each in read.profiles { model.destinations[each.id] = profile.id }
        await land(model, manager)
        let cards = store.cards(in: profile.id).map { "\($0.nickname) \($0.holder) \($0.last4) \($0.expiryMonth)/\($0.expiryYear)" }
        record(
            "import flow: a Safari export in another language brings every profile's history, its visit counts and its cards",
            histories == ["Safari: https://seven.example/ 7", "Arbeit: https://work.example/ 1"]
                && cards == ["Lab Visa Lab Person 1111 4/2031"] && model.keyed.isEmpty
                && doneLines(model) == [.ok("1 card for AutoFill")],
            "\(histories) \(cards) \(doneLines(model))")

        let mangled = zipped(
            ["Verlauf.json": file("history", #""history": [{"url": "https://seven.example/", "time_usec": 1.7e15}]"#),
             "Zahlungskarten.json": Data(#"{"metadata": "#.utf8)], in: home, name: "safari-export-partial")
        guard let mangled, let partial = await SafariImport.readExport(mangled) else {
            return record("import flow: a Safari export with a file that doesn't read still reads", false)
        }
        let exportRead = partial.profiles.first.map(ImportSheet.contents) ?? ""
        try? FileManager.default.removeItem(at: partial.root)
        record(
            "import flow: a Safari export file that doesn't read is named, and the rest still comes",
            exportRead == "1 page · couldn't read Zahlungskarten.json", exportRead)

        let rows = "Title,URL,Username,Password,Notes,OTPAuth\nExport,https://export.selftest.example/,ann,pw,,\n"
        let chosen = home.appending(path: "chosen-logins.csv")
        try? Data(rows.replacingOccurrences(of: "export.selftest", with: "chosen.selftest").utf8).write(to: chosen)
        guard let logins = zipped(["Passwoerter.csv": Data(rows.utf8)], in: home, name: "safari-export-logins"),
            let plain = await SafariImport.readExport(logins)
        else { return record("import flow: a Safari export holding only passwords reads", false) }
        var only = ImportedProfile(id: UUID(), key: "only", name: "Only", folder: home)
        only.logins = .csvOnly(hint: "")
        let needsFile = ImportedBrowser(name: "File", bundleID: "file", family: .safari, root: home, profiles: [only])
        func passwords(_ browser: ImportedBrowser, file: URL? = nil) async -> [ImportModel.Line] {
            let model = ImportModel(browsers: [browser])
            model.choose(browser)
            model.passwordFile = file
            model.selection = [.passwords]
            for each in browser.profiles { model.destinations[each.id] = profile.id }
            await land(model, manager)
            return doneLines(model)
        }
        let fresh = await passwords(plain), repeated = await passwords(plain)
        let again = [await passwords(needsFile, file: chosen), await passwords(needsFile, file: chosen)].last ?? []
        try? FileManager.default.removeItem(at: plain.root)
        let nothingNew = [ImportModel.Line.ok("0 passwords into Artemis Passwords (1 already there or unusable). Now delete the exported file")]
        record(
            "import flow: an export read with passwords in it comes with the advice to delete it, also when it brought nothing new",
            fresh == [.ok("1 password into Artemis Passwords. Now delete the exported file")] && repeated == nothingNew && again == nothingNew,
            "\(fresh) \(repeated) \(again)")
    }

    /// Chrome's site searches and saved addresses; a keyword already taken here keeps its engine
    private static func testWebData(manager: TabManager, home: URL) async {
        sqlite(
            home.appending(path: "Library/Application Support/Chromium/Default/Web Data"),
            """
            CREATE TABLE keywords(id INTEGER PRIMARY KEY, short_name TEXT, keyword TEXT, url TEXT, prepopulate_id INTEGER,
              created_by_policy INTEGER, safe_for_autoreplace INTEGER, is_active INTEGER);
            INSERT INTO keywords VALUES (1, 'Google', 'google.com', 'https://www.google.com/search?q={searchTerms}', 1, 0, 1, 0),
              (2, 'Lab Search', 'lab', 'https://lab.example/s?q={searchTerms}', 0, 0, 0, 1),
              (3, 'Found', 'found.example', 'https://found.example/?q={searchTerms}', 0, 0, 1, 0),
              (4, 'Odd', 'odd', '{google:baseURL}search?q={searchTerms}', 0, 0, 0, 1),
              (5, 'Theirs', 'mine', 'https://theirs.example/?q={searchTerms}', 0, 0, 0, 1),
              (6, 'Off', 'off', 'https://off.example/?q={searchTerms}', 0, 0, 0, 2);
            CREATE TABLE address_type_tokens(guid TEXT, type INTEGER, value TEXT);
            INSERT INTO address_type_tokens VALUES ('g', 3, 'Lab'), ('g', 5, 'Person'), ('g', 7, 'Lab Person'),
              ('g', 60, 'Lab Co'), ('g', 77, '1 Test Street' || char(10) || 'Flat 2'), ('g', 33, 'Testville'),
              ('g', 35, 'TE1 2ST'), ('g', 36, 'gb'), ('g', 14, '+44 20 7946 0000'), ('g', 9, 'lab@example.com');
            CREATE TABLE credit_cards(guid TEXT, name_on_card TEXT, expiration_month INTEGER, expiration_year INTEGER,
              card_number_encrypted BLOB, nickname TEXT);
            INSERT INTO credit_cards VALUES ('c', 'Lab Person', 4, 2031, CAST('4111111111111111' AS BLOB), 'Lab Visa');
            CREATE TABLE local_stored_cvc(guid TEXT, value_encrypted BLOB);
            INSERT INTO local_stored_cvc VALUES ('c', CAST('123' AS BLOB));
            """)
        guard let source = ChromiumImport.detect(home: home).first(where: { $0.name == "Chromium" }) else {
            return record("import flow: the Chromium Web Data fixture is found", false)
        }
        let (store, restore) = scratchAutofill()
        let custom = Bangs.custom
        let (profile, drop) = scratch(manager, "Web Data Self-Test")
        // Chromium wrote these unsealed, which any key opens
        BrowserKeychain.labPassphrase = Data("lab".utf8)
        defer {
            BrowserKeychain.labPassphrase = nil
            Bangs.setCustom(custom)
            restore()
            drop()
        }
        Bangs.setCustom([Bang(trigger: "mine", name: "Mine", template: "https://mine.example/?q={q}")])
        func run() async -> [ImportModel.Line] {
            let model = ImportModel(browsers: [source])
            model.choose(source)
            model.selection = [.searches, .addresses, .cards]
            for each in source.profiles { model.destinations[each.id] = profile.id }
            await land(model, manager, withoutKey: false)
            return doneLines(model)
        }
        let first = await run()
        let engines = Bangs.custom.map { "\($0.trigger) \($0.template)" }
        let saved = store.addresses(in: profile.id)
        let cards = store.cards(in: profile.id).map {
            "\($0.nickname) \($0.holder) \($0.brand) \($0.last4) \($0.expiryMonth)/\($0.expiryYear) \($0.hasSecurityCode) "
                + (store.number(for: $0) ?? "no number")
        }
        record(
            "import flow: site searches the user made, saved addresses and cards come across, once",
            engines == ["mine https://mine.example/?q={q}", "lab https://lab.example/s?q={q}"]
                && saved.map { [$0.name, $0.organization, $0.street, $0.city, $0.postalCode, $0.country, $0.phone, $0.email] }
                    == [["Lab Person", "Lab Co", "1 Test Street\nFlat 2", "Testville", "TE1 2ST", "GB", "+44 20 7946 0000",
                        "lab@example.com"]]
                && cards == ["Lab Visa Lab Person visa 1111 4/2031 true 4111111111111111"]
                && first == [.ok("1 site search: type lab, then ⇥"), .ok("1 address for AutoFill"), .ok("1 card for AutoFill")],
            "\(engines), \(saved.map(\.name)), \(cards), \(first)")
        let again = await run()
        record(
            "import flow: importing them again adds nothing",
            store.addresses(in: profile.id).count == 1 && Bangs.custom.count == 2 && store.cards(in: profile.id).count == 1
                && again == [
                    .ok("Its site searches were already here"), .ok("Its addresses were already here"),
                    .ok("Its cards were already here"),
                ],
            "\(again)")
    }

    /// a profile with one space for an import to land in; `drop` removes both
    static func scratch(_ manager: TabManager, _ name: String) -> (profile: Profile, drop: () -> Void) {
        let previous = manager.currentSpace.id
        let profile = manager.createProfile(name: name, icon: "person")
        _ = manager.createSpace(
            name: "Shelf", icon: "tray", appearance: SpacePreset.all[1].appearance, profileID: profile.id)
        return (profile, {
            for space in manager.spaces where space.profileID == profile.id { manager.deleteSpace(space) }
            manager.deleteProfile(profile)
            if let space = manager.spaces.first(where: { $0.id == previous }) { manager.selectSpace(space) }
        })
    }

    private static func named(_ groups: [(kind: String, names: [String])]?) -> [String: Set<String>] {
        Dictionary((groups ?? []).map { ($0.kind, Set($0.names)) }, uniquingKeysWith: { $0.union($1) })
    }

    private static func land(_ model: ImportModel, _ manager: TabManager, withoutKey: Bool = false) async {
        model.run(into: manager, withoutKey: withoutKey)
        await settle(.seconds(10)) {
            if case .working = model.phase { return false }
            return true
        }
    }

    private static func doneLines(_ model: ImportModel) -> [ImportModel.Line] {
        if case .done(let lines) = model.phase { lines } else { [] }
    }

    static func sqlite(_ file: URL, _ sql: String) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
    }

    /// logins the key opens land; the ones it doesn't are counted, once however many files hold them
    private static func testSealedLogins(manager: TabManager, home: URL) async {
        let (profile, drop) = scratch(manager, "Sealed Self-Test")
        // Chromium wrote the plain ones unsealed, which any key opens
        BrowserKeychain.labPassphrase = Data("lab".utf8)
        defer {
            BrowserKeychain.labPassphrase = nil
            drop()
        }
        /// a profile holding `plain` logins the key opens, `sealed` it doesn't, and one saved without a password
        func source(_ name: String, plain: Int, sealed: Int) -> ImportedProfile {
            let files = ["Login Data", "Login Data For Account"].map { home.appending(path: "sealed/\(name)/\($0)") }
            let open = (0..<plain).map { "('https://\(name)\($0).example/', 'ann', CAST('pw' AS BLOB), 'https://\(name)\($0).example/', 0)" }
            let shut = (0..<sealed).map {
                "('https://\(name)shut\($0).example/', 'ann', X'7631300102030405060708090a0b0c0d0e0f10', 'https://\(name)shut\($0).example/', 0)"
            }
            let rows = (open + shut + ["('https://none.example/', 'ann', X'', 'https://none.example/', 0)"]).joined(separator: ", ")
            for file in files {
                sqlite(
                    file,
                    """
                    CREATE TABLE logins(origin_url TEXT, username_value TEXT, password_value BLOB, signon_realm TEXT,
                      blacklisted_by_user INTEGER);
                    INSERT INTO logins VALUES \(rows);
                    """)
            }
            return ImportedProfile(
                id: UUID(), key: name, name: name, folder: home, logins: .chromium(files), loginCount: ChromiumData.loginCount(files))
        }
        func run(_ profiles: [ImportedProfile]) async -> [ImportModel.Line] {
            let browser = ImportedBrowser(name: "Sealed", bundleID: "sealed", family: .chromium, root: home, profiles: profiles)
            let model = ImportModel(browsers: [browser])
            model.choose(browser)
            model.selection = [.passwords]
            for each in profiles { model.destinations[each.id] = profile.id }
            await land(model, manager)
            return doneLines(model)
        }
        let some = await run([source("part", plain: 3, sealed: 2)])
        record(
            "import flow: passwords the key didn't open are counted in the result, as a warning",
            some == [.warning("3 passwords into Artemis Passwords, 2 couldn't be opened")], "\(some)")
        let beside = await run([source("whole", plain: 1, sealed: 0), source("shut", plain: 0, sealed: 4)])
        record(
            "import flow: a profile whose passwords all stay shut is counted beside one whose came in",
            beside == [.warning("1 password into Artemis Passwords, 4 couldn't be opened")], "\(beside)")
        var gone = source("gone", plain: 0, sealed: 0)
        gone.logins = .csv(home.appending(path: "sealed/gone.csv"))
        let named = await run([source("other", plain: 1, sealed: 0), gone])
        record(
            "import flow: a profile whose password file can't be read is named beside one whose came in",
            named == [.warning("1 password into Artemis Passwords, none from gone")], "\(named)")
        let all = await run([source("good", plain: 2, sealed: 0)])
        record("import flow: a login saved without a password is no fault", all == [.ok("2 passwords into Artemis Passwords")], "\(all)")
    }

    /// a Safari export cut short after its first file
    private static func testCutExport(home: URL) async {
        var noise = SystemRandomNumberGenerator()
        let history = Data(
            #"{"metadata": {"data_type": "history"}, "history": [{"url": "https://cut.example/", "time_usec": 1.7e15}]}"#.utf8)
        let rest = Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &noise) })
        guard let zip = zipped(["a.json": history, "b.bin": rest], in: home, name: "cut"), let bytes = try? Data(contentsOf: zip) else {
            return record("import flow: the cut Safari export fixture is made", false)
        }
        let whole = await SafariImport.readExport(zip)
        try? bytes.prefix(bytes.count / 2).write(to: zip)
        let cut = await SafariImport.readExport(zip)
        for each in [whole, cut] { each.map { try? FileManager.default.removeItem(at: $0.root) } }
        record(
            "import flow: a Safari export that only unpacks in part says so",
            whole?.profiles.first?.unreadable == [] && cut?.profiles.first?.unreadable == ["all of cut.zip"]
                && cut?.profiles.first?.historyCount == 1,
            "\(String(describing: whole?.profiles.first?.unreadable)) \(String(describing: cut?.profiles.first?.unreadable))")
    }

    /// a Safari export holding a link to a file outside it, and one of more files than an export has
    private static func testOddExport(home: URL) async {
        let files = FileManager.default, source = home.appending(path: "linked-src"), zip = home.appending(path: "linked.zip")
        let outside = home.appending(path: "outside.json")
        func history(_ host: String) -> Data {
            Data(#"{"metadata": {"data_type": "history"}, "history": [{"url": "https://\#(host)/", "time_usec": 1.7e15}]}"#.utf8)
        }
        try? files.createDirectory(at: source, withIntermediateDirectories: true)
        try? history("outside.example").write(to: outside)
        try? history("inside.example").write(to: source.appending(path: "a.json"))
        try? files.createSymbolicLink(at: source.appending(path: "b.json"), withDestinationURL: outside)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--norsrc", source.path, zip.path]
        try? ditto.run()
        ditto.waitUntilExit()
        let read = await SafariImport.readExport(zip)
        let pages = (read?.profiles ?? []).flatMap { ($0.history.map(Importers.history) ?? []).map(\.url) }
        read.map { try? files.removeItem(at: $0.root) }
        record(
            "import flow: a link in a Safari export is named as unread, never read through",
            pages == ["https://inside.example/"] && read?.profiles.first?.unreadable == ["b.json"],
            "\(pages) \(String(describing: read?.profiles.first?.unreadable))")

        var many = ["a.json": history("many.example")]
        for n in 0..<600 { many["\(n).txt"] = Data([0]) }
        guard let big = zipped(many, in: home, name: "many") else { return record("import flow: the crowded Safari export fixture is made", false) }
        let unpacked = { Set((try? files.contentsOfDirectory(atPath: SafariImport.exports.path)) ?? []) }
        let before = unpacked(), crowd = await SafariImport.readExport(big)
        crowd.map { try? files.removeItem(at: $0.root) }
        record(
            "import flow: a Safari export of more files than any export holds is not read, and nothing of it stays unpacked",
            crowd == nil && unpacked() == before, "\(crowd?.profiles.count ?? 0) profiles, left \(unpacked().subtracting(before))")
    }

    /// a Safari whose SafariTabs.db is damaged, beside bookmarks that read
    private static func testSafariUnread(manager: TabManager, home: URL) async {
        let files = FileManager.default, root = home.appending(path: "safari-unread")
        let marks = root.appending(path: "Library/Safari/Bookmarks.plist")
        let groups = root.appending(path: "Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db")
        for file in [marks, groups] {
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let leaf: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://bar.example/", "URIDictionary": ["title": "Bar"],
        ]
        let tree: [String: Any] = ["Children": [["Title": "BookmarksBar", "WebBookmarkType": "WebBookmarkTypeList", "Children": [leaf]]]]
        try? PropertyListSerialization.data(fromPropertyList: tree, format: .binary, options: 0).write(to: marks)
        let whole = SafariImport.detect(home: root).first?.profiles.first?.unreadable
        try? Data(repeating: 0x5A, count: 8192).write(to: groups)
        guard let browser = SafariImport.detect(home: root).first, let only = browser.profiles.first else {
            return record("import flow: the damaged Safari fixture is found", false)
        }
        let (profile, drop) = scratch(manager, "Safari Unread Self-Test")
        defer { drop() }
        let model = ImportModel(browsers: [browser])
        model.choose(browser)
        model.selection = [.favourites]
        model.destinations[only.id] = profile.id
        await land(model, manager)
        let lines = doneLines(model)
        record(
            "import flow: a damaged file of Safari's tab groups is named in the row and the result, and a missing one isn't",
            whole == [] && only.unreadable == ["tab groups"]
                && lines == [.warning("Couldn't read tab groups"), .ok("1 favourite")],
            "\(String(describing: whole)) \(only.unreadable) \(model.phase)")
    }

    /// sealed bookmarks that the key doesn't open, with no plain file beside them
    private static func testShutBookmarks(manager: TabManager, home: URL, put: (String, String) -> Void) async {
        let folder = "Library/Application Support/Chromium/Default"
        put("{}", "\(folder)/Preferences")
        put("sealed", "\(folder)/EncryptedBookmarks2")
        let (profile, drop) = scratch(manager, "Shut Bookmarks Self-Test")
        BrowserKeychain.labPassphrase = Data("lab".utf8)
        defer {
            BrowserKeychain.labPassphrase = nil
            try? FileManager.default.removeItem(at: home.appending(path: "\(folder)/EncryptedBookmarks2"))
            drop()
        }
        guard let source = ChromiumImport.detect(home: home).first(where: { $0.name == "Chromium" }) else {
            return record("import flow: the Chromium fixture with sealed bookmarks is found", false)
        }
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection = [.bookmarks]
        for each in source.profiles { model.destinations[each.id] = profile.id }
        let before = source.profiles.map(\.unreadable)
        await land(model, manager)
        record(
            "import flow: bookmarks the key doesn't open are named in the result",
            before == [[]] && doneLines(model).contains(.warning("Couldn't read bookmarks")), "\(before) \(model.phase)")
    }

    /// two profiles, one whose cookies and history read and one whose don't
    private static func testUnreadBeside(manager: TabManager, home: URL) async {
        let (profile, drop) = scratch(manager, "Beside Self-Test")
        BrowserKeychain.labPassphrase = Data("lab".utf8)
        defer {
            BrowserKeychain.labPassphrase = nil
            drop()
        }
        let far = Int64((Date().timeIntervalSince1970 + 11_644_473_600 + 86_400 * 30) * 1_000_000)
        func jar(_ name: String, _ value: String?) -> URL {
            let file = home.appending(path: "beside/\(name)/Cookies")
            let row = value.map { "INSERT INTO cookies VALUES ('.\(name).example', 'a', \($0), '/', \(far), 1, 0, 1, 0);" } ?? ""
            sqlite(
                file,
                """
                CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB, value TEXT, path TEXT, expires_utc INTEGER,
                  is_secure INTEGER, is_httponly INTEGER, has_expires INTEGER, samesite INTEGER);
                \(row)
                """)
            return file
        }
        func visits(_ name: String, filled: Bool) -> URL {
            let file = home.appending(path: "beside/\(name)/History")
            let row = filled ? "INSERT INTO urls VALUES (1, 'https://\(name).example/', 'Page', 1, 1, 13400000000000000, 0);" : ""
            sqlite(
                file,
                """
                CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER,
                  last_visit_time INTEGER, hidden INTEGER);
                \(row)
                """)
            return file
        }
        /// `cookies` nil is a file that gives no rows though one was counted
        func source(_ name: String, cookies: String?, history: Bool) -> ImportedProfile {
            ImportedProfile(
                id: UUID(), key: name, name: name, folder: home, history: .chromium(visits(name, filled: history)),
                cookies: [.chromium(jar(name, cookies))], historyCount: 1, cookieCount: 1)
        }
        let opened = LabHome().osCrypt([0x31], passphrase: Data("lab".utf8)).map { String(format: "%02x", $0) }.joined()
        let profiles = [
            source("Home", cookies: "X'\(opened)', ''", history: true), source("Work", cookies: nil, history: false),
            source("Shut", cookies: "X'7631300102030405060708090a0b0c0d0e0f10', ''", history: true),
        ]
        let browser = ImportedBrowser(name: "Beside", bundleID: "beside", family: .chromium, root: home, profiles: profiles)
        let model = ImportModel(browsers: [browser])
        model.choose(browser)
        model.selection = [.cookies, .history]
        for each in profiles { model.destinations[each.id] = profile.id }
        await land(model, manager)
        let warnings = doneLines(model).filter { if case .warning = $0 { true } else { false } }
        record(
            "import flow: a profile whose cookies or history didn't come in is named beside one whose did",
            warnings == [
                .warning("Work's cookies couldn't be read. Quit Beside and import again to bring them."),
                .warning("Beside's key didn't open any of Shut's cookies"), .warning("Work's history couldn't be read"),
            ] && doneLines(model).contains(.ok("2 pages of history")), "\(model.phase)")

        var mixed = source("Mixed", cookies: "X'', '1'", history: true)
        mixed.cookies.append(.chromium(jar("Sealed", "X'7631300102030405060708090a0b0c0d0e0f10', ''")))
        let plain = [source("Plain", cookies: "X'', '1'", history: true), mixed]
        let unopened = ImportedBrowser(name: "Beside", bundleID: "beside", family: .chromium, root: home, profiles: plain)
        let second = ImportModel(browsers: [unopened])
        second.choose(unopened)
        second.selection = [.cookies]
        for each in plain { second.destinations[each.id] = profile.id }
        await land(second, manager)
        let lines = doneLines(second)
        record(
            "import flow: cookies that were never sealed come in though the key opened none, and the profile it failed on is named",
            lines.contains(.warning("Beside's key didn't open any of Mixed's cookies")) && lines.contains(.ok("2 cookies, so you stay signed in"))
                && !lines.contains { if case .failed = $0 { true } else { false } }, "\(lines)")
    }

    /// plain-text Chromium cookies into a profile that already holds `a`: `a` keeps its value
    private static func testKeptCookies(manager: TabManager, home: URL) async {
        let far = Int64((Date().timeIntervalSince1970 + 11_644_473_600 + 86_400 * 30) * 1_000_000)
        sqlite(
            home.appending(path: "Library/Application Support/Chromium/Default/Cookies"),
            """
            CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB, value TEXT, path TEXT, expires_utc INTEGER,
              is_secure INTEGER, is_httponly INTEGER, has_expires INTEGER, samesite INTEGER);
            INSERT INTO cookies VALUES ('.kept.example', 'a', X'', '9', '/', \(far), 1, 0, 1, 0),
              ('.kept.example', 'b', X'', '2', '/', \(far), 1, 0, 1, 0),
              ('.kept.example', 's', X'', 'x', '/', 0, 1, 0, 0, 0);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 600)
            INSERT INTO cookies SELECT '.bulk.example', 'n' || i, X'', 'v', '/', \(far), 1, 0, 1, 0 FROM n;
            """)
        guard let source = ChromiumImport.detect(home: home).first(where: { $0.name == "Chromium" }) else {
            return record("import flow: the Chromium cookie fixture is found", false)
        }
        let (profile, drop) = scratch(manager, "Kept Self-Test")
        defer { drop() }
        let store = profile.dataStore.httpCookieStore
        // host-only here, domain-wide in the source: still the same sign-in
        if let seeded = HTTPCookie(properties: [
            .domain: "kept.example", .path: "/", .name: "a", .value: "1", .secure: "TRUE",
            .expires: Date(timeIntervalSinceNow: 86_400),
        ]) {
            await store.setCookie(seeded)
        }
        let early = ImportModel(browsers: [source])
        early.choose(source)
        early.selection = [.cookies]
        for each in source.profiles { early.destinations[each.id] = profile.id }
        early.run(into: manager, withoutKey: true)
        early.stop()
        await settle(.seconds(10)) { if case .working = early.phase { false } else { true } }
        let untouched = await store.allCookies().filter { $0.domain.hasSuffix("bulk.example") }.isEmpty
        record(
            "import flow: Stop before the first step brings nothing in and says what stayed behind",
            untouched && doneLines(early) == [.warning("Stopped before cookies")], "\(doneLines(early))")
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection = [.cookies]
        for each in source.profiles { model.destinations[each.id] = profile.id }
        await land(model, manager, withoutKey: true)
        let all = await store.allCookies()
        let kept = all.filter { $0.domain.hasSuffix("kept.example") }.map { "\($0.name)=\($0.value)" }.sorted()
        let bulk = all.filter { $0.domain.hasSuffix("bulk.example") }.count
        let lines = doneLines(model)
        record(
            "import flow: a cookie already here is kept, the rest land in batches, and session cookies are named",
            kept == ["a=1", "b=2", "s=x"] && bulk == 600 && lines.contains(.ok("602 cookies, so you stay signed in"))
                && lines.contains(.ok("Kept 1 cookie you already had here"))
                && lines.contains { if case .note = $0 { true } else { false } },
            "\(kept), \(bulk) bulk, \(lines)")
    }

    /// Chrome with sealed cookies and passwords; a test run never gets a key, so it is always refused
    private static func testKeyless(manager: TabManager, home: URL, put: (String, String) -> Void) async {
        let chrome = "Library/Application Support/Google/Chrome"
        put(#"{"profile":{"info_cache":{"Default":{"name":"Keyless"}}}}"#, "\(chrome)/Local State")
        put(
            #"{"roots":{"bookmark_bar":{"type":"folder","children":[{"type":"url","name":"Kept","url":"https://keyless.example/"}]}}}"#,
            "\(chrome)/Default/Bookmarks")
        for (file, sql) in [
            ("Cookies", """
                CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB, value TEXT, path TEXT, expires_utc INTEGER,
                  is_secure INTEGER, is_httponly INTEGER, has_expires INTEGER, samesite INTEGER);
                INSERT INTO cookies VALUES ('.keyless.example', 'sid', X'7631300102030405060708090a0b0c0d0e0f10', '', '/',
                  0, 1, 1, 0, 0);
                """),
            ("Login Data", """
                CREATE TABLE logins(origin_url TEXT, username_value TEXT, password_value BLOB, signon_realm TEXT,
                  blacklisted_by_user INTEGER);
                INSERT INTO logins VALUES ('https://keyless.example/', 'ann', X'7631300102030405060708090a0b0c0d0e0f10',
                  'https://keyless.example/', 0);
                """),
            ("History", """
                CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
                  last_visit_time INTEGER, hidden INTEGER);
                INSERT INTO urls VALUES (1, 'https://keyless.example/', 'Kept', 3, 13400000000000000, 0);
                """),
        ] {
            sqlite(home.appending(path: "\(chrome)/Default/\(file)"), sql)
        }
        guard let source = ChromiumImport.detect(home: home).first(where: { $0.name == "Chrome" }) else {
            return record("import flow: the keyless Chrome fixture is found", false)
        }
        let (profile, drop) = scratch(manager, "Keyless Self-Test")
        defer { drop() }
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection.insert(.passwords)
        for each in source.profiles { model.destinations[each.id] = profile.id }
        let spaces = manager.spaces.count

        await land(model, manager)
        record(
            "import flow: a refused key stops before anything lands, and says what needs it",
            model.phase == .refused && model.keyed == ["sign-ins", "passwords"] && manager.spaces.count == spaces,
            "\(model.phase), \(model.keyed)")

        await land(model, manager, withoutKey: true)
        let lines = doneLines(model)
        let warnings = lines.filter { if case .warning = $0 { true } else { false } }
        let failures = lines.filter { if case .failed = $0 { true } else { false } }
        let visits = profile.history.entries.filter { $0.url.host() == "keyless.example" }
        let cookies = await profile.dataStore.httpCookieStore.allCookies()
        record(
            "import flow: without the key the rest lands, with one warning naming what stayed behind",
            warnings == [.warning("Without Chrome's key, its sign-ins and passwords stayed behind")]
                && lines.contains(.ok("1 bookmark in a folder")) && !cookies.contains { $0.domain.hasSuffix("keyless.example") },
            "\(model.phase), \(cookies.count) cookies")
        record(
            "import flow: history Artemis can't read is one failed line, and the rest still lands",
            failures == [.failed("Chrome's history couldn't be read")] && visits.isEmpty && lines.contains(where: \.isOK),
            "\(failures)")
    }
}
#endif
