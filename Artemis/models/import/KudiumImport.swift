// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// Kudium, an Electron browser: spaces and tabs sit in its own page's Local Storage (origin file://), each group's
/// sign-ins in Partitions/kudiumbrowser-<login>, history and site settings in JSON beside them. All of it is one profile.
nonisolated enum KudiumImport {
    private static let bundleID = "com.kudium.kudiumbrowser"
    private static let keys: Set<String> = ["kudiumbrowser-spaces", "user_apps", "kudiumbrowser-quick-tabs", "kudiumbrowser-search-engines"]
    static let mergedSignIns = "Groups share one profile here, so a site you're signed in to twice keeps the latest sign-in."

    private struct Space: Decodable {
        var id: String
        var name: String?
        var iconEmoji: String?
        var customColor: String?
        var folders: [Importers.Lossy<Collection>]?
    }
    private struct Collection: Decodable {
        var id: String
        var name: String?
    }
    private struct App: Decodable {
        var url: String
        var name: String?
        var customName: String?
        var position: Double?
        var sessionId: String?
        var sessionName: String?
        var spaceId: String?
        var folderId: String?
        var pinned: Bool?
        var archived: Bool?
        var favorite: Bool?
        var tabFavorite: Bool?
        var favoriteOrder: Double?
        var tabFavoriteOrder: Double?
    }
    private struct Engine: Decodable {
        var id: String
        var name: String
        var keyword: String?
        var url: String
    }
    private struct Visit: Decodable {
        var url: String
        var title: String?
        /// ms since 1970
        var visitedAt: Double
    }
    private struct Site: Decodable { var permissions: [String: Importers.Lossy<String>]? }

    private static func named(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
    private static func web(_ url: String?) -> String? {
        url.flatMap { $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://") ? $0 : nil }
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        // Electron names the folder after productName, or after the package name when a build has none
        for name in ["Kudium Browser", "kudium-browser"] {
            let folder = home.appending(path: "Library/Application Support/\(name)")
            if FileManager.default.fileExists(atPath: folder.appending(path: "Local Storage/leveldb").path) { return [read(folder)] }
        }
        return []
    }

    private static func read(_ folder: URL) -> ImportedBrowser {
        var profile = ImportedProfile(
            id: Importers.stableID("\(bundleID)/profile/default"), key: "default", name: "Kudium", isDefault: true, folder: folder)
        if let stored = LocalStorageLevelDB.values(in: folder.appending(path: "Local Storage/leveldb"), origin: "file://", keys: keys) {
            func list<T: Decodable>(_ key: String, as label: String) -> [T] {
                guard let text = stored[key] else { return [] }
                guard let rows = try? JSONDecoder().decode([Importers.Lossy<T>].self, from: Data(text.utf8)) else {
                    profile.unreadable.append(label)
                    return []
                }
                let read = rows.compactMap(\.value)
                if read.count < rows.count { profile.unreadable.append("\(rows.count - read.count) of its \(label)") }
                return read
            }
            let spaces: [Space] = list("kudiumbrowser-spaces", as: "spaces"), apps: [App] = list("user_apps", as: "tabs")
            let quick: [App] = list("kudiumbrowser-quick-tabs", as: "quick tabs")
            (profile.spaces, profile.favourites) = layout(spaces, apps, quick)
            let engines: [Engine] = list("kudiumbrowser-search-engines", as: "search engines")
            let made = engines.filter { !["duckduckgo", "google", "bing"].contains($0.id) }
            profile.searches = made.compactMap { engine in
                guard let keyword = named(engine.keyword), let url = web(engine.url) else { return nil }
                let template = url.replacingOccurrences(of: "%s", with: "{q}")
                guard template.contains("{q}"), !template.replacingOccurrences(of: "{q}", with: "").contains("{") else { return nil }
                return ImportedSearch(name: engine.name, keyword: keyword, template: template)
            }
            if profile.searches.count < made.count { profile.notImported.append("search engines with no keyword") }
        } else {
            profile.unreadable.append("spaces and tabs")
        }

        let manager = FileManager.default
        let partitions = folder.appending(path: "Partitions")
        let jars = ((try? manager.contentsOfDirectory(atPath: partitions.path)) ?? []).filter { $0.hasPrefix("kudiumbrowser-") }.sorted()
            .compactMap { ChromiumData.cookieFile(in: partitions.appending(path: $0)) }
            .map { ($0, ChromiumData.cookieCount($0)) }.filter { $0.1 > 0 }
        profile.cookieCount = jars.reduce(0) { $0 + $1.1 }
        if jars.count == 1 { profile.cookies = [.chromium(jars[0].0)] }
        if jars.count > 1 {
            profile.cookies = [.chromiumMerged(jars.map(\.0))]
            profile.caveats.append(mergedSignIns)
        }

        let history = folder.appending(path: "browsing-history.json")
        if let rows = Importers.read(history, as: "history", unread: &profile.unreadable, visits) {
            profile.historyCount = Set(rows.map(\.url)).count
            if !rows.isEmpty { profile.history = .kudium(history) }
        }
        if let sites = Importers.read(folder.appending(path: "site-settings.json"), as: "site settings", unread: &profile.unreadable, {
            try? JSONDecoder().decode([String: Importers.Lossy<Site>].self, from: $0)
        }) {
            profile.permissions = permissions(sites.compactMapValues(\.value))
        }

        if let vault = try? Data(contentsOf: folder.appending(path: "password-manager/vault.json")), !vault.isEmpty {
            profile.notImported.append("passwords and passkeys (behind Kudium's master password)")
        }
        if manager.fileExists(atPath: folder.appending(path: "notes.bin").path) { profile.notImported.append("notes") }
        if manager.fileExists(atPath: folder.appending(path: "email.bin").path) { profile.notImported.append("email") }
        if let data = try? Data(contentsOf: folder.appending(path: "extensions.json")), let list = try? JSONSerialization.jsonObject(with: data),
            (list as? [Any])?.isEmpty == false || (list as? [String: Any])?.isEmpty == false
        {
            profile.notImported.append("extensions")
        }
        return ImportedBrowser(
            name: "Kudium", bundleID: bundleID, family: .kudium, root: folder, profiles: [profile],
            keychain: [KeychainItem(service: "Kudium Browser Safe Storage", account: nil)], spaceOrder: profile.spaces.map(\.id))
    }

    /// Kudium's spaces in its order, then any a tab names that the list lacks; collections and groups of two or more
    /// tabs become folders, quick tabs are today's, and favourite tabs or groups are favourites
    private static func layout(_ spaces: [Space], _ apps: [App], _ quick: [App]) -> ([ImportedSpace], [ImportedTab]) {
        func tab(_ app: App) -> ImportedTab? { web(app.url).map { ImportedTab(url: $0, title: named(app.customName) ?? named(app.name)) } }
        let live = apps.enumerated()
            .filter { $0.element.archived != true && $0.element.sessionId?.hasPrefix("quick:") != true && web($0.element.url) != nil }
            .sorted { ($0.element.position ?? Double($0.offset), $0.offset) < ($1.element.position ?? Double($1.offset), $1.offset) }
            .map(\.element)
        func spaceID(_ app: App) -> String { named(app.spaceId) ?? app.sessionId.flatMap { $0.hasPrefix("quick:") ? String($0.dropFirst(6)) : nil } ?? "default" }
        var ids = spaces.map(\.id)
        for app in live + quick where !ids.contains(spaceID(app)) { ids.append(spaceID(app)) }
        let known = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func items(_ apps: [App]) -> [ImportedItem] {
            let sizes = Dictionary(grouping: apps) { $0.sessionId ?? "" }.mapValues(\.count)
            var out: [ImportedItem] = [], at: [String: Int] = [:]
            for app in apps {
                guard let made = tab(app) else { continue }
                guard let group = app.sessionId, sizes[group, default: 0] > 1 else {
                    out.append(.tab(made))
                    continue
                }
                if let f = at[group], case .folder(let name, let expanded, let inside) = out[f] {
                    out[f] = .folder(name: name, expanded: expanded, inside + [.tab(made)])
                } else {
                    at[group] = out.count
                    out.append(.folder(name: named(app.sessionName) ?? "Group", expanded: true, [.tab(made)]))
                }
            }
            return out
        }

        let made = ids.map { id in
            // a favourite group leaves its space for Favourites; a favourite tab stays, with a shortcut there too
            let space = known[id], mine = live.filter { spaceID($0) == id && $0.favorite != true }
            let collections = (space?.folders ?? []).compactMap(\.value)
            let kept = mine.filter { $0.pinned != false }
            var pinned = collections.compactMap { collection -> ImportedItem? in
                let inside = items(kept.filter { $0.folderId == collection.id })
                return inside.isEmpty ? nil : .folder(name: named(collection.name) ?? "Collection", expanded: true, inside)
            }
            let held = Set(collections.map(\.id))
            pinned += items(kept.filter { $0.folderId.map { !held.contains($0) } ?? true })
            let today = items(mine.filter { $0.pinned == false }) + quick.filter { spaceID($0) == id }.compactMap(tab).map(ImportedItem.tab)
            return ImportedSpace(
                id: Importers.stableID("\(bundleID)/default/space/\(id)"), name: named(space?.name) ?? "Kudium", icon: named(space?.iconEmoji),
                colors: space?.customColor.flatMap(RGBA.init(hex:)).map { [$0] } ?? [], pinned: pinned, today: today)
        }
        func order(_ app: App) -> Double { (app.tabFavorite == true ? app.tabFavoriteOrder : app.favoriteOrder) ?? .infinity }
        var urls = Set<String>()
        let favourites = live.filter { $0.favorite == true || $0.tabFavorite == true }.enumerated()
            .sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }
            .compactMap { tab($0.element) }.filter { urls.insert($0.url).inserted }
        return (made, favourites)
    }

    private static func visits(_ data: Data) -> [Visit]? {
        (try? JSONDecoder().decode([Importers.Lossy<Visit>].self, from: data)).map { $0.compactMap(\.value).filter { web($0.url) != nil } }
    }

    /// one row per page, newest first: Kudium writes one per visit
    static func history(_ file: URL) -> [ImportedVisit] {
        var pages: [String: ImportedVisit] = [:]
        for visit in (try? Data(contentsOf: file)).flatMap(visits) ?? [] {
            let when = Date(timeIntervalSince1970: visit.visitedAt / 1000)
            var page = pages[visit.url] ?? ImportedVisit(url: visit.url, title: "", lastVisited: .distantPast, visitCount: 0)
            page.visitCount += 1
            if when >= page.lastVisited { (page.lastVisited, page.title) = (when, visit.title ?? "") }
            pages[visit.url] = page
        }
        return Array(pages.values.sorted { $0.lastVisited > $1.lastVisited }.prefix(Importers.historyLimit))
    }

    /// site-settings.json keys each answer by [login, origin]; across logins a refusal wins
    private static func permissions(_ sites: [String: Site]) -> [String: [SitePermission: Bool]] {
        let kinds: [String: SitePermission] = ["geolocation": .location, "camera": .camera, "microphone": .microphone, "notifications": .notifications]
        var out: [String: [SitePermission: Bool]] = [:]
        for (key, site) in sites {
            guard let pair = try? JSONDecoder().decode([String].self, from: Data(key.utf8)), pair.count == 2, let origin = web(pair[1]) else { continue }
            for (name, answer) in (site.permissions ?? [:]).compactMapValues(\.value) {
                guard let kind = kinds[name], let allowed = ["allow": true, "block": false][answer] else { continue }
                out[origin, default: [:]][kind] = (out[origin]?[kind] ?? true) && allowed
            }
        }
        return out
    }
}
