// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import SQLite3

/// Firefox, LibreWolf, Waterfox, Mullvad, Zen, Floorp, Sval, Hilal, Arcla, Swell and Ressac.
nonisolated enum GeckoImport {
    /// detected by data root under Application Support; `bundleID` names every namespace, whichever build is installed
    private static let browsers: [(name: String, bundleID: String, root: String, flavour: GeckoSession.Flavour)] = [
        ("Firefox", "org.mozilla.firefox", "Firefox", .firefox),
        ("Zen", "app.zen-browser.zen", "zen", .zen),
        ("Floorp", "app.floorp.Floorp", "Floorp", .floorp),
        ("Floorp Daylight", "app.floorp.FloorpDaylight", "Floorp-Daylight", .floorp),
        ("LibreWolf", "net.librewolf.librewolf", "librewolf", .firefox),
        ("Waterfox", "net.waterfox.waterfox", "Waterfox", .waterfox),
        ("Mullvad Browser", "net.mullvad.mullvadbrowser", "MullvadBrowser", .firefox),
        ("Sval", "app.sval.sval", "Sval", .sval),
        ("Hilal Browser", "org.hilal.browser", "Hilal", .hilal),
        ("Arcla", "app.arcla.arcla", "Arcla", .arcla),
        ("Swell", "dev.swell.browser", "Swell", .swell),
        ("Ressac", "fr.ressac.ressac", "Ressac", .ressac),
    ]

    /// other builds sharing a data root, for the icon
    private static let aliases: [String: [String]] = [
        "org.mozilla.firefox": ["org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"],
        "app.zen-browser.zen": ["org.mozilla.com.zen.browser"],
        "app.floorp.Floorp": ["one.ablaze.floorp"],
        "net.librewolf.librewolf": ["io.gitlab.librewolf-community.librewolf"],
        "net.waterfox.waterfox": ["org.waterfoxproject.waterfox"],
        "net.mullvad.mullvadbrowser": ["net.mullvad.mullvadbrowseralpha", "net.mullvad.mullvadbrowsernightly"],
    ]

    /// Firefox's profile-manager avatars
    private static let avatars = [
        "barbell": "dumbbell.fill", "bike": "bicycle", "book": "book.fill", "briefcase": "briefcase.fill",
        "canvas": "paintpalette.fill", "craft": "scissors", "default-favicon": "globe", "diamond": "diamond.fill",
        "flower": "camera.macro", "folder": "folder.fill", "hammer": "hammer.fill", "heart": "heart.fill",
        "heart-rate": "waveform.path.ecg", "history": "clock.arrow.circlepath", "leaf": "leaf.fill",
        "lightbulb": "lightbulb.fill", "makeup": "sparkles", "message": "message.fill", "musical-note": "music.note",
        "palette": "paintpalette.fill", "paw-print": "pawprint.fill", "plane": "airplane", "present": "gift.fill",
        "shopping": "cart.fill", "soccer": "soccerball", "sparkle-single": "sparkle", "star": "star.fill",
        "video-game-controller": "gamecontroller.fill",
    ]

    static func detect(home: URL) -> [ImportedBrowser] {
        let support = home.appending(path: "Library/Application Support")
        return (browsers + others(home: home)).compactMap { browser in
            let root = support.appending(path: browser.root)
            // Sval keeps one profile, Data, and no profiles.ini
            guard let ini = (try? String(contentsOf: root.appending(path: "profiles.ini"), encoding: .utf8))
                ?? (browser.flavour == .sval ? "[Profile0]\nName=\(browser.name)\nPath=Data\nDefault=1" : nil)
            else { return nil }
            let profiles = found(ini, root: root).flatMap { found in
                let key = found.folder.lastPathComponent
                let layout = GeckoSession.layout(
                    browser.flavour, folder: found.folder, name: found.name,
                    namespace: "\(browser.bundleID)/\(key)/space/", theme: found.theme)
                return profiles(found, key: key, layout: layout, of: browser)
            }
            guard !profiles.isEmpty else { return nil }
            return ImportedBrowser(
                name: browser.name, bundleID: browser.bundleID, family: .gecko, root: root, profiles: profiles,
                aliases: aliases[browser.bundleID] ?? [])
        }
    }

    /// mail apps that keep a profiles.ini too
    private static let mail: Set<String> = ["thunderbird", "betterbird", "postbox", "interlink"]

    /// any other folder holding a profiles.ini, named as the installed app whose application.ini `Name` it is
    private static func others(home: URL) -> [(name: String, bundleID: String, root: String, flavour: GeckoSession.Flavour)] {
        let files = FileManager.default
        let support = home.appending(path: "Library/Application Support")
        let known = mail.union(browsers.map { $0.root.lowercased() })
        let roots = ((try? files.contentsOfDirectory(atPath: support.path)) ?? []).sorted().filter {
            !known.contains($0.lowercased()) && files.fileExists(atPath: support.appending(path: "\($0)/profiles.ini").path)
        }
        guard !roots.isEmpty else { return [] }
        var apps: [String: (name: String, bundleID: String)] = [:]
        for app in Importers.apps(home: home) {
            let contents = app.appending(path: "Contents")
            guard let ini = try? String(contentsOf: contents.appending(path: "Resources/application.ini"), encoding: .utf8),
                let name = ini.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Name=") })?.dropFirst(5).lowercased(),
                apps[name] == nil, let info = NSDictionary(contentsOf: contents.appending(path: "Info.plist")),
                let id = info["CFBundleIdentifier"] as? String
            else { continue }
            apps[name] = (info["CFBundleName"] as? String ?? app.deletingPathExtension().lastPathComponent, id)
        }
        return roots.map { root in
            let app = apps[root.lowercased()]
            return (app?.name ?? root, app?.bundleID ?? "gecko/\(root)", root, .firefox)
        }
    }

    // MARK: - Profiles

    private struct Found {
        var folder: URL
        var name: String
        var icon: String? = nil
        /// a CSS colour
        var theme: String? = nil
        var isDefault = false
    }

    /// profiles.ini's profiles and every Profile Group row, once each by folder, keeping those that hold data
    private static func found(_ ini: String, root: URL) -> [Found] {
        var sections: [(header: String, values: [String: String])] = []
        for raw in ini.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                sections.append((line, [:]))
            } else if let equals = line.firstIndex(of: "="), !sections.isEmpty {
                sections[sections.count - 1].values[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
        }
        func folder(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path) }
        // APFS matches names without case
        func id(_ path: String) -> String { folder(path).standardizedFileURL.path.lowercased() }

        let listed = sections.filter { $0.header.hasPrefix("[Profile") }
        var out: [Found] = []
        var at: [String: Int] = [:]
        for section in listed {
            guard let path = section.values["Path"], at[id(path)] == nil else { continue }
            at[id(path)] = out.count
            out.append(Found(folder: folder(path), name: section.values["Name"] ?? folder(path).lastPathComponent))
        }
        // a group stands for its lowest-id row; its ini path names whichever member ran last
        var first: [String: String] = [:]
        for store in Set(listed.compactMap { $0.values["StoreID"] }).sorted() {
            SQLiteCopy.withDatabase(at: root.appending(path: "Profile Groups/\(store).sqlite")) { db in
                var lowest: String?
                SQLiteCopy.rows(db, "SELECT path, name, avatar, themeBg FROM Profiles ORDER BY id;") { row in
                    guard let path = SQLiteCopy.text(row, 0) else { return }
                    let key = id(path)
                    let i = at[key] ?? out.count
                    if i == out.count {
                        at[key] = i
                        out.append(Found(folder: folder(path), name: folder(path).lastPathComponent))
                    }
                    if let name = SQLiteCopy.text(row, 1), !name.isEmpty { out[i].name = name }
                    out[i].icon = SQLiteCopy.text(row, 2).flatMap { avatars[$0] }
                    out[i].theme = SQLiteCopy.text(row, 3)
                    lowest = lowest ?? key
                    first[key] = lowest
                }
            }
        }
        func chosen(_ path: String) -> Int? { at[first[id(path)] ?? id(path)] }
        let installs = Set(
            sections.filter { $0.header.hasPrefix("[Install") }.compactMap { $0.values["Default"] }
                .map { first[id($0)] ?? id($0) })
        let preferred = listed.first { $0.values["Default"] == "1" }?.values["Path"].flatMap(chosen)
        // installs that disagree leave no profile the default
        if let index = installs.count > 1 ? nil : installs.first.flatMap({ at[$0] }) ?? preferred {
            out[index].isDefault = true
        }
        let data = [
            "places.sqlite", "cookies.sqlite", "sessionstore.jsonlz4", "sessionstore-backups", "zen-sessions.jsonlz4", "zen-sessions-backup",
        ]
        return out.filter { profile in
            data.contains { FileManager.default.fileExists(atPath: profile.folder.appending(path: $0).path) }
        }
    }

    /// the profile itself, then one per container that something lands in
    private static func profiles(
        _ found: Found, key: String, layout: GeckoSession.Layout,
        of browser: (name: String, bundleID: String, root: String, flavour: GeckoSession.Flavour)
    ) -> [ImportedProfile] {
        let places = found.folder.appending(path: "places.sqlite")
        let cookies = found.folder.appending(path: "cookies.sqlite")
        let jar = FileManager.default.fileExists(atPath: cookies.path)
        var unread = layout.unreadable
        let engines = searches(found.folder, unread: &unread)
        let saved = addresses(found.folder, unread: &unread)
        let perms = permissions(found.folder.appending(path: "permissions.sqlite"))
        var stays = notImported(found.folder) + (layout.branches > 0 ? ["tab trees"] : []) + layout.left
        // librewolf.cfg turns sanitizeOnShutdown on; cookiesAndStorage is on by Firefox's default
        // a jar that can't be read counts 0, so only a readable empty table counts 1
        let prefs = (try? String(contentsOf: found.folder.appending(path: "prefs.js"), encoding: .utf8)) ?? ""
        if browser.root == "librewolf", SQLiteCopy.count(cookies, "SELECT count(*) + 1 FROM moz_cookies;") == 1,
            !["privacy.sanitize.sanitizeOnShutdown", "privacy.clearOnShutdown_v2.cookiesAndStorage"].contains(where: { GeckoSession.pref($0, in: prefs) == "false" })
        {
            stays.append("sign-ins (LibreWolf clears them when it quits)")
        }
        let visited = SQLiteCopy.count(places, "SELECT count(*) FROM moz_places WHERE hidden = 0 AND last_visit_date > 0 AND visit_count > 0;")
        let signedIn = jar ? cookieCount(cookies, container: 0) : 0
        // 001-base-profile.js browses privately by default and locks saved sign-ins off; selective saving clears at quit
        let mullvad = browser.root == "MullvadBrowser"
        if mullvad, visited == 0, signedIn == 0, layout.spaces.isEmpty {
            if GeckoSession.pref("browser.privatebrowsing.autostart", in: prefs) != "false" {
                stays.append("history, sign-ins and open tabs (Mullvad Browser keeps none while it browses privately)")
            } else if GeckoSession.pref("privacy.sanitize.sanitizeOnShutdown", in: prefs) == "true" {
                stays.append("history, sign-ins and open tabs (Mullvad Browser clears them when it quits)")
            }
        }
        // SwellLoginStorage.sys.mjs seals them with a Keychain secret per container, and Swell has no export
        if browser.flavour == .swell { stays.append("saved passwords") }
        let source = ImportedProfile(
            id: Importers.stableID("\(browser.bundleID)/profile/\(key)"), key: key, name: found.name, icon: found.icon,
            isDefault: found.isDefault, folder: found.folder, spaces: layout.spaces[0] ?? [],
            favourites: layout.favourites[0] ?? [], bookmarks: layout.bookmarks ?? bookmarks(places, feeds: liveBookmarks(found.folder)),
            archive: layout.archive,
            history: layout.history?.source ?? (FileManager.default.fileExists(atPath: places.path) ? .gecko(places) : nil),
            cookies: jar ? [.gecko(cookies, container: 0)] : [],
            logins: mullvad || browser.flavour == .swell
                ? nil
                : .csvOnly(hint: "In \(browser.name), open about:logins and choose Export Passwords from the menu. Then choose the saved file here."),
            searches: engines, addresses: saved,
            permissions: perms[0] ?? [:],
            historyCount: layout.history?.count ?? visited, cookieCount: signedIn, unreadable: unread, notImported: stays)
        return [source]
            + layout.containers.sorted { $0.key < $1.key }.compactMap { n, container in
                let count = jar ? cookieCount(cookies, container: n) : 0
                let answers = perms[n] ?? [:]
                guard layout.spaces[n] != nil || layout.favourites[n] != nil || count > 0 || !answers.isEmpty else { return nil }
                return ImportedProfile(
                    id: Importers.stableID("\(browser.bundleID)/\(key)/container/\(n)"), key: "\(key)/container/\(n)",
                    name: container.name, icon: container.icon, folder: found.folder, spaces: layout.spaces[n] ?? [],
                    favourites: layout.favourites[n] ?? [], cookies: jar ? [.gecko(cookies, container: n)] : [],
                    permissions: answers, cookieCount: count)
            }
    }

    /// camera, microphone, location and notification answers per container; private-browsing rows stay out
    static func permissions(_ file: URL) -> [Int: [String: [SitePermission: Bool]]] {
        let kinds: [String: SitePermission] = [
            "camera": .camera, "microphone": .microphone, "geo": .location, "desktop-notification": .notifications,
        ]
        var out: [Int: [String: [SitePermission: Bool]]] = [:]
        SQLiteCopy.withDatabase(at: file) { db in
            SQLiteCopy.rows(db, "SELECT origin, type, permission FROM moz_perms WHERE expireType = 0 AND permission IN (1, 2);") { row in
                guard let text = SQLiteCopy.text(row, 0), let (origin, attributes) = split(text),
                    let container = Int(attributes["userContextId"] ?? "0"), attributes["privateBrowsingId"] ?? "0" == "0", let kind = SQLiteCopy.text(row, 1).flatMap({ kinds[$0] }),
                    let url = URL(string: origin), ["http", "https"].contains(url.scheme), let key = SitePermissionStore.originString(url)
                else { return }
                out[container, default: [:]][key, default: [:]][kind] = sqlite3_column_int(row, 2) == 1
            }
        }
        return out
    }

    /// `origin^key=value&key=value` as the origin and its attributes; nil for a pair with no key, as Firefox rejects it
    private static func split(_ text: String) -> (String, [Substring: String])? {
        let parts = text.split(separator: "^", maxSplits: 1)
        var attributes: [Substring: String] = [:]
        for pair in parts.dropFirst().first?.split(separator: "&") ?? [] {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard !kv[0].isEmpty else { return nil }
            attributes[kv[0]] = kv.dropFirst().first.map(String.init) ?? ""
        }
        return (parts.first.map(String.init) ?? "", attributes)
    }

    /// what the profile holds that no reader brings, as the sheet names it
    private static func notImported(_ folder: URL) -> [String] {
        func count(_ file: String, _ sql: String) -> Int { SQLiteCopy.count(folder.appending(path: file), sql) }
        func counts(_ file: String, _ sql: [String]) -> [Int] {
            SQLiteCopy.reading(folder.appending(path: file)) { db in sql.map { SQLiteCopy.scalar(db, $0) } } ?? sql.map { _ in 0 }
        }
        func json(_ file: String) -> [String: Any] {
            (try? Data(contentsOf: folder.appending(path: file))).flatMap { file.hasSuffix("lz4") ? SQLiteCopy.mozLz4($0) : $0 }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        let perms = "SELECT count(*) FROM moz_perms WHERE expireType = 0 AND permission IN (1, 2) AND type = "
        // Waterfox prunes a subscription whose folder is gone, so only live folders count
        let guids = liveBookmarks(folder).keys.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" }.joined(separator: ",")
        let liveFeeds = guids.isEmpty ? 0 : count("places.sqlite", "SELECT count(*) FROM moz_bookmarks WHERE type = 2 AND guid IN (\(guids));")
        // the app's own distribution add-ons are copied into the profile tagged source "distribution" (XPIInstall.sys.mjs)
        let extensions = (json("extensions.json")["addons"] as? [[String: Any]] ?? []).filter {
            $0["type"] as? String == "extension" && $0["location"] as? String == "app-profile"
                && ($0["installTelemetryInfo"] as? [String: Any])?["source"] as? String != "distribution"
        }
        let boosts = json("zen-boosts.jsonlz4").values.compactMap { ($0 as? [String: Any])?["boostEntries"] as? [String: Any] }
        let cards = (json("autofill-profiles.json")["creditCards"] as? [[String: Any]] ?? []).filter { $0["deleted"] == nil }
        let prefs = (try? String(contentsOf: folder.appending(path: "prefs.js"), encoding: .utf8)) ?? ""
        func pref(_ name: String) -> [String: Any]? {
            GeckoSession.pref(name, in: prefs).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        }
        // Floorp 12's panels, else 11's, whose kind is in the url
        let legacy = pref("floorp.browser.sidebar2.data")
        let panels =
            (pref("floorp.panelSidebar.data")?["data"] as? [[String: Any]])?.filter { $0["type"] as? String == "web" }.count
            ?? (legacy?["index"] as? [String] ?? []).filter { key in
                let url = ((legacy?["data"] as? [String: Any])?[key] as? [String: Any])?["url"] as? String ?? ""
                return !url.isEmpty && !url.hasPrefix("extension") && !url.hasPrefix("floorp//")
            }.count
        let places = counts("places.sqlite", [
            """
            SELECT count(*) FROM moz_bookmarks b JOIN moz_bookmarks t ON t.id = b.parent JOIN moz_bookmarks r ON r.id = t.parent
            WHERE r.guid = 'tags________' AND b.type = 1;
            """,
            "SELECT count(*) FROM moz_keywords WHERE ifnull(post_data, '') != '';",
            """
            SELECT count(*) FROM moz_annos a JOIN moz_anno_attributes n ON n.id = a.anno_attribute_id
            WHERE n.name = 'downloads/destinationFileURI';
            """,
        ])
        let exceptions = counts("permissions.sqlite", ["popup", "autoplay-media", "cookie", "waterfox-blocker"].map { perms + "'\($0)';" })
        return [
            ("bookmark tags", places[0]),
            ("keyword searches that post a form", places[1]),
            ("extensions", extensions.count),
            ("zoom levels per site", count("content-prefs.sqlite", """
                SELECT count(*) FROM prefs p JOIN settings s ON s.id = p.settingID
                WHERE s.name = 'browser.content.full-zoom' AND p.groupID IS NOT NULL;
                """)),
            ("form history", count("formhistory.sqlite", "SELECT count(*) FROM moz_formhistory;")),
            ("saved cards", cards.count),
            ("the downloads list", places[2]),
            ("pop-up exceptions", exceptions[0]),
            ("autoplay exceptions", exceptions[1]),
            ("cookie exceptions", exceptions[2]),
            ("blocker exceptions", exceptions[3]),
            ("live bookmark feeds", liveFeeds),
            ("boosts", boosts.filter { !$0.isEmpty }.count),
            ("mods", json("zen-themes.json").count),
            ("web panels", panels),
            ("notes", (pref("floorp.browser.note.memos")?["titles"] as? [Any])?.count ?? 0),
            ("installed web apps", json("ssb/ssb.json").count),
        ].filter { $0.1 > 0 }.map { $0.0 }
    }

    // MARK: - Site searches and addresses

    /// engines the user gave a keyword, then bookmark keywords; a search that posts its words stays out
    static func searches(_ folder: URL, unread: inout [String]) -> [ImportedSearch] {
        func template(_ url: String, _ params: [[String: Any]]) -> String? {
            let query = params.compactMap { p in (p["name"] as? String).flatMap { n in (p["value"] as? String).map { "\(n)=\($0)" } } }
            // an engine the user added keeps the %s it was given; %s is the words escaped, %S as typed
            let t = (query.isEmpty ? url : url + (url.contains("?") ? "&" : "?") + query.joined(separator: "&"))
                .replacingOccurrences(of: "{searchTerms}", with: "{q}").replacingOccurrences(of: "%s", with: "{q}")
                .replacingOccurrences(of: "%S", with: "{q}")
            return t.contains("{q}") && !t.replacingOccurrences(of: "{q}", with: "").contains("{") ? t : nil
        }
        let engines =
            Importers.read(folder.appending(path: "search.json.mozlz4"), as: "search engines", unread: &unread) {
                SQLiteCopy.mozLz4($0).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            }?["engines"] as? [[String: Any]] ?? []
        var out: [ImportedSearch] = engines.compactMap { engine in
            // the results page is the url with no `type`; a `method` is only ever POST
            guard let name = engine["_name"] as? String,
                let keyword = (engine["_metaData"] as? [String: Any])?["alias"] as? String, !keyword.isEmpty,
                let url = (engine["_urls"] as? [[String: Any]])?.first(where: { $0["type"] == nil }), url["method"] == nil,
                let page = url["template"] as? String, let template = template(page, url["params"] as? [[String: Any]] ?? [])
            else { return nil }
            return ImportedSearch(name: name, keyword: keyword, template: template)
        }
        SQLiteCopy.withDatabase(at: folder.appending(path: "places.sqlite")) { db in
            SQLiteCopy.rows(
                db,
                """
                SELECT k.keyword, p.url,
                       coalesce((SELECT b.title FROM moz_bookmarks b WHERE b.fk = p.id AND b.title != '' LIMIT 1), p.title)
                FROM moz_keywords k JOIN moz_places p ON p.id = k.place_id WHERE ifnull(k.post_data, '') = '' ORDER BY k.id;
                """
            ) { row in
                guard let keyword = SQLiteCopy.text(row, 0), let url = SQLiteCopy.text(row, 1), let template = template(url, [])
                else { return }
                let name = SQLiteCopy.text(row, 2).flatMap { $0.isEmpty ? nil : $0 } ?? keyword
                out.append(ImportedSearch(name: name, keyword: keyword, template: template))
            }
        }
        return out
    }

    /// `autofill-profiles.json`'s addresses; its cards are sealed with a key in the login Keychain
    static func addresses(_ folder: URL, unread: inout [String]) -> [SavedAddress] {
        guard
            let json = Importers.read(folder.appending(path: "autofill-profiles.json"), as: "addresses", unread: &unread, {
                (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
            })
        else { return [] }
        return (json["addresses"] as? [[String: Any]] ?? []).compactMap { record in
            guard record["deleted"] as? Bool != true else { return nil }
            func field(_ key: String) -> String { record[key] as? String ?? "" }
            var out = SavedAddress()
            out.givenName = [field("given-name"), field("additional-name")].filter { !$0.isEmpty }.joined(separator: " ")
            out.familyName = field("family-name")
            if out.givenName.isEmpty, out.familyName.isEmpty { out.givenName = field("name") }
            out.organization = field("organization")
            out.street = field("street-address")
            out.city = field("address-level2")
            out.region = field("address-level1")
            out.postalCode = field("postal-code")
            out.country = field("country").uppercased()
            out.phone = field("tel")
            out.email = field("email")
            let named = [out.givenName, out.familyName, out.organization, out.street, out.phone, out.email]
            return named.allSatisfy(\.isEmpty) ? nil : out
        }
    }

    // MARK: - Bookmarks

    /// Waterfox's Live Bookmarks (LiveBookmarks.sys.mjs): folder guid → the feed's site, if it named one
    private static func liveBookmarks(_ folder: URL) -> [String: String?] {
        let file = (try? Data(contentsOf: folder.appending(path: "waterfox-live-bookmarks.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let subscriptions = file?["subscriptions"] as? [[String: Any]] ?? []
        return Dictionary(subscriptions.compactMap { entry in (entry["guid"] as? String).map { ($0, entry["siteURL"] as? String) } }) { first, _ in first }
    }

    /// the toolbar, menu, other and mobile roots, each a folder when it holds anything; tags stay out;
    /// a live bookmark's folder gains a bookmark to its feed's site, or becomes one when it holds nothing else
    private static func bookmarks(_ places: URL, feeds: [String: String?]) -> [ImportedItem] {
        SQLiteCopy.withDatabase(at: places) { db in
            var roots: [String: Int64] = [:]
            var children: [Int64: [(id: Int64, type: Int32, title: String, url: String?, guid: String?)]] = [:]
            SQLiteCopy.rows(
                db,
                """
                SELECT b.id, b.parent, b.type, b.title, p.url, b.guid FROM moz_bookmarks b
                LEFT JOIN moz_places p ON p.id = b.fk ORDER BY b.parent, b.position;
                """
            ) { row in
                let id = sqlite3_column_int64(row, 0)
                let guid = SQLiteCopy.text(row, 5)
                if let guid { roots[guid] = id }
                children[sqlite3_column_int64(row, 1), default: []].append(
                    (id, sqlite3_column_int(row, 2), SQLiteCopy.text(row, 3) ?? "", SQLiteCopy.text(row, 4), guid))
            }
            // bounded, since a corrupt parent chain can cycle
            func items(_ parent: Int64, depth: Int = 0) -> [ImportedItem] {
                guard depth < 32 else { return [] }
                return (children[parent] ?? []).compactMap { child -> ImportedItem? in
                    let title = child.title.isEmpty ? nil : child.title
                    switch child.type {
                    case 1: return child.url.map { .tab(ImportedTab(url: $0, title: title)) }
                    case 2:
                        let inside = items(child.id, depth: depth + 1)
                        guard let feed = child.guid.flatMap({ feeds[$0] }) else { return .folder(name: child.title, expanded: false, inside) }
                        let site = feed.map { ImportedItem.tab(ImportedTab(url: $0, title: title)) }
                        return inside.isEmpty ? site : .folder(name: child.title, expanded: false, (site.map { [$0] } ?? []) + inside)
                    default: return nil
                    }
                }
            }
            return [
                ("toolbar_____", "Bookmarks Toolbar"), ("menu________", "Bookmarks Menu"),
                ("unfiled_____", "Other Bookmarks"), ("mobile______", "Mobile Bookmarks"),
            ].compactMap { guid, name in
                let inside = roots[guid].map { items($0) } ?? []
                return inside.isEmpty ? nil : .folder(name: name, expanded: false, inside)
            }
        } ?? []
    }

    // MARK: - History

    /// newest first; times are microseconds since 1970, and a typed visit is `visit_type` 2
    static func history(_ places: URL) -> [ImportedVisit] {
        SQLiteCopy.withDatabase(at: places) { db in
            var out: [ImportedVisit] = []
            SQLiteCopy.rows(
                db,
                """
                SELECT p.url, p.title, p.last_visit_date, p.visit_count,
                       (SELECT count(*) FROM moz_historyvisits v WHERE v.place_id = p.id AND v.visit_type = 2)
                FROM moz_places p WHERE p.hidden = 0 AND p.last_visit_date > 0 AND p.visit_count > 0
                ORDER BY p.last_visit_date DESC LIMIT \(Importers.historyLimit);
                """
            ) { row in
                guard let url = SQLiteCopy.text(row, 0) else { return }
                out.append(
                    ImportedVisit(
                        url: url, title: SQLiteCopy.text(row, 1) ?? "",
                        lastVisited: Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, 2)) / 1_000_000),
                        visitCount: Int(sqlite3_column_int(row, 3)), typedCount: Int(sqlite3_column_int(row, 4))))
            }
            return out
        } ?? []
    }

    // MARK: - Cookies

    /// one container's jar: 0 is rows with no `userContextId`; partitioned rows stay out
    static func cookies(_ file: URL, container: Int) -> ImportedCookies {
        SQLiteCopy.withDatabase(at: file) { db in
            var read = ImportedCookies()
            var seen: Set<String> = []
            // `expiry` is seconds through schema 15, milliseconds after
            let perSecond: Double = SQLiteCopy.scalar(db, "PRAGMA user_version;") <= 15 ? 1 : 1000
            let sameSite = SQLiteCopy.columns(db, "moz_cookies").contains("sameSite") ? "sameSite" : "0"
            let jar = container == 0 ? nil : String(container)
            let now = Date()
            // under first-party isolation, only the copy set on the cookie's own site; an encoded
            // value, "(scheme,host)" or an IPv6 address, is kept unchecked
            func keep(_ host: String, _ name: String, _ path: String?, firstParty: String?) -> Bool {
                !host.isEmpty && (firstParty.map { $0.contains("%") || host == $0 || host.hasSuffix(".\($0)") } ?? true)
                    && seen.insert("\(host)\u{1}\(name)\u{1}\(path ?? "")").inserted
            }
            func add(_ properties: [HTTPCookiePropertyKey: Any], secure: Bool, httpOnly: Bool, sameSite: Int32) {
                var properties = properties
                if secure { properties[.secure] = "TRUE" }
                if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
                switch sameSite {
                case 1: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
                case 2: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
                default: break
                }
                if let cookie = HTTPCookie(properties: properties) { read.cookies.append(cookie) }
            }
            SQLiteCopy.rows(
                db,
                """
                SELECT host, name, value, path, expiry, isSecure, isHttpOnly, \(sameSite), originAttributes
                FROM moz_cookies;
                """
            ) { row in
                // `^key=value&key=value`
                var attributes: [Substring: String] = [:]
                for pair in (SQLiteCopy.text(row, 8) ?? "").dropFirst().split(separator: "&") {
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    guard let key = parts.first else { continue }
                    attributes[key] = parts.dropFirst().first.map(String.init) ?? ""
                }
                guard attributes["partitionKey"] == nil, attributes["userContextId"] == jar else { return }
                read.rows += 1
                guard let host = SQLiteCopy.text(row, 0), let name = SQLiteCopy.text(row, 1),
                    keep(host, name, SQLiteCopy.text(row, 3), firstParty: attributes["firstPartyDomain"])
                else { return }
                let expiry = Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, 4)) / perSecond)
                guard expiry > now else { return }
                add(
                    [
                        .name: name, .value: SQLiteCopy.text(row, 2) ?? "", .domain: host,
                        .path: SQLiteCopy.text(row, 3) ?? "/", .expires: expiry,
                    ],
                    secure: sqlite3_column_int(row, 5) != 0, httpOnly: sqlite3_column_int(row, 6) != 0,
                    sameSite: sqlite3_column_int(row, 7))
            }
            // session cookies are kept only in the session file, which Firefox restores them from
            for raw in GeckoSession.cookies(file.deletingLastPathComponent()) {
                let attributes = raw["originAttributes"] as? [String: Any] ?? [:]
                guard attributes["userContextId"] as? Int ?? 0 == container, (attributes["partitionKey"] as? String ?? "").isEmpty,
                    attributes["privateBrowsingId"] as? Int ?? 0 == 0
                else { continue }
                read.rows += 1
                let firstParty = (attributes["firstPartyDomain"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                guard let host = raw["host"] as? String, let name = raw["name"] as? String,
                    keep(host, name, raw["path"] as? String, firstParty: firstParty)
                else { continue }
                add(
                    [
                        .name: name, .value: raw["value"] as? String ?? "", .domain: host,
                        .path: raw["path"] as? String ?? "/", .discard: "TRUE",
                    ],
                    secure: raw["secure"] as? Bool == true, httpOnly: raw["httponly"] as? Bool == true,
                    sameSite: Int32(raw["sameSite"] as? Int ?? 0))
            }
            return read
        } ?? ImportedCookies()
    }

    /// a cheap count of `cookies(_:container:)`'s unexpired rows; `expiry` past 10^11 is milliseconds, below it seconds
    private static func cookieCount(_ file: URL, container: Int) -> Int {
        let now = Int64(Date().timeIntervalSince1970)
        let jar =
            container == 0
            ? "originAttributes NOT LIKE '%userContextId=%'"
            : "(originAttributes = '^userContextId=\(container)' OR originAttributes LIKE '^userContextId=\(container)&%')"
        return SQLiteCopy.count(
            file, """
                SELECT count(*) FROM moz_cookies WHERE \(jar) AND originAttributes NOT LIKE '%partitionKey=%'
                AND (expiry > \(now * 1000) OR expiry BETWEEN \(now + 1) AND 99999999999);
                """)
    }
}
