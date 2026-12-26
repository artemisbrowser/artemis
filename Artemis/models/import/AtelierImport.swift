// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// AtelierImport's project colour values are adapted from MPL-2.0 code (Settings ▸ Acknowledgements)
import Foundation
import SQLite3

/// Atelier, an Electron browser, keeps its own JSON beside Chromium's site data: the default profile in its data
/// folder, the rest in profiles/<id>, each signed in through Partitions/atelier-web or atelier-profile-<id>.
/// session.json holds every window; a window's projects are its spaces, and its pinned tabs show in all of them.
nonisolated enum AtelierImport {
    /// the official and unofficial brandings: data folder under Application Support, bundle id
    private static let brandings = [("Atelier", "com.sennechin.atelier"), ("Summit", "dev.summit.browser")]
    /// PROJECT_COLORS in their light shade; an unknown id shows as graphite
    private static let colours = [
        "graphite": "6F6A63", "berry": "B0476D", "honey": "A8730F", "fern": "3D8A4E", "lagoon": "2C7C9C", "iris": "6150C2",
        "coral": "BF553B", "sage": "5C7A67",
    ]

    private struct Profiles: Decodable { var items: [Importers.Lossy<Person>]? }
    private struct Person: Decodable {
        var id: String
        var name: String
    }
    private struct Session: Decodable {
        var version: Int
        var windows: [Importers.Lossy<Window>]?
    }
    private struct Window: Decodable {
        var name: String?
        /// positional: spaces and the split point into it by index
        var tabs: [Importers.Lossy<Tab>]?
        var split: Split?
        var groups: [Importers.Lossy<Group>]?
        var spaces: [Importers.Lossy<Space>]?
        var profileId: String?
    }
    private struct Tab: Decodable {
        var url: String
        var title: String?
        var pinned: Bool?
        var groupId: String?
    }
    private struct Split: Decodable {
        var primary: Int
        var secondary: Int
    }
    private struct Group: Decodable {
        var id: String
        var name: String?
        var collapsed: Bool?
    }
    private struct Space: Decodable {
        var projectId: String?
        var tabIndexes: [Int]
    }
    private struct Pin: Decodable {
        var url: String
        var title: String?
    }
    private struct Marks: Decodable {
        var bar: [Importers.Lossy<Mark>]?
        var other: [Importers.Lossy<Mark>]?
    }
    private struct Mark: Decodable {
        var kind: String?
        var title: String?
        var url: String?
        var children: [Importers.Lossy<Mark>]?
    }
    private struct Visit: Decodable {
        var url: String
        var title: String?
        var visits: Int?
        /// ms since 1970
        var lastVisit: Double
        var typed: Int?
    }
    private struct Apps: Decodable { var apps: [Importers.Lossy<Present>]? }
    private struct Present: Decodable {}
    private struct Settings: Decodable { var customSearchEngines: [Importers.Lossy<Present>]? }
    private struct Tweaks: Decodable { var tweaks: [Importers.Lossy<Present>]? }
    private struct Vault: Decodable { var credentials: [Importers.Lossy<Credential>]? }
    private struct Credential: Decodable {
        var origin: String
        var username: String
        var password: String
    }

    private static func named(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
    private static func web(_ url: String?) -> String? {
        url.flatMap { $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://") ? $0 : nil }
    }

    private static func visits(_ data: Data) -> [Visit]? {
        (try? JSONDecoder().decode([Importers.Lossy<Visit>].self, from: data)).map { $0.compactMap(\.value).filter { web($0.url) != nil } }
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        brandings.compactMap { name, bundleID in
            let folder = home.appending(path: "Library/Application Support/\(name)")
            guard FileManager.default.fileExists(atPath: folder.appending(path: "Partitions/atelier-web").path) else { return nil }
            return read(folder, name: name, bundleID: bundleID)
        }
    }

    private static func read(_ folder: URL, name: String, bundleID: String) -> ImportedBrowser {
        func decode<T: Decodable>(_ file: URL, as label: String, into unread: inout [String], _ type: T.Type) -> T? {
            Importers.read(file, as: label, unread: &unread) { try? JSONDecoder().decode(T.self, from: $0) }
        }
        var unread: [String] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value)
            if read.count < list?.count ?? 0 { unread.append("\((list?.count ?? 0) - read.count) of its \(label)") }
            return read
        }
        // a profile id names its folders, so only Atelier's own form is taken
        let listed = rows(decode(folder.appending(path: "profiles.json"), as: "profiles", into: &unread, Profiles.self)?.items, as: "profiles")
        var seen: Set<String> = []
        let people = ([Person(id: "default", name: listed.first { $0.id == "default" }?.name ?? "Personal")]
            + listed.filter { $0.id.wholeMatch(of: #/[a-z0-9]{8,32}/#) != nil })
            .filter { seen.insert($0.id).inserted }

        var out: [ImportedProfile] = people.map { person in
            let isDefault = person.id == "default"
            var profile = ImportedProfile(
                id: Importers.stableID("\(bundleID)/profile/\(person.id)"), key: person.id, name: named(person.name) ?? "Profile",
                isDefault: isDefault, folder: isDefault ? folder : folder.appending(path: "profiles/\(person.id)"))
            let partition = folder.appending(path: "Partitions/\(isDefault ? "atelier-web" : "atelier-profile-\(person.id)")")
            if let jar = ChromiumData.cookieFile(in: partition) {
                profile.cookies = [.chromium(jar)]
                profile.cookieCount = ChromiumData.cookieCount(jar)
            }
            let history = profile.folder.appending(path: "history.json")
            if let rows = Importers.read(history, as: "history", unread: &profile.unreadable, visits) {
                profile.historyCount = rows.count
                if !rows.isEmpty { profile.history = .atelier(history) }
            }
            func item(_ mark: Mark) -> ImportedItem? {
                if mark.kind == "folder" {
                    return .folder(name: named(mark.title) ?? "Folder", expanded: false, (mark.children ?? []).compactMap(\.value).compactMap(item))
                }
                return web(mark.url).map { .tab(ImportedTab(url: $0, title: named(mark.title))) }
            }
            // version 2's bar and other, or the older flat list that all sits on the bar
            if let data = try? Data(contentsOf: profile.folder.appending(path: "bookmarks.json")) {
                let tree = (try? JSONDecoder().decode(Marks.self, from: data)).flatMap { $0.bar == nil && $0.other == nil ? nil : $0 }
                let flat = tree == nil ? try? JSONDecoder().decode([Importers.Lossy<Mark>].self, from: data) : nil
                if tree == nil, flat == nil { profile.unreadable.append("bookmarks") }
                for (root, marks) in [("Bookmarks Bar", tree?.bar ?? flat), ("Other Bookmarks", tree?.other)] {
                    let inside = (marks ?? []).compactMap(\.value).compactMap(item)
                    if !inside.isEmpty { profile.bookmarks.append(.folder(name: root, expanded: false, inside)) }
                }
            }
            let apps = decode(profile.folder.appending(path: "web-apps.json"), as: "web apps", into: &profile.unreadable, Apps.self)
            if apps?.apps?.isEmpty == false { profile.notImported.append("web apps") }
            let settings = decode(profile.folder.appending(path: "profile-settings.json"), as: "settings", into: &profile.unreadable, Settings.self)
            if settings?.customSearchEngines?.isEmpty == false { profile.notImported.append("search engines (Atelier gives them no keyword)") }
            let extensions = (try? FileManager.default.contentsOfDirectory(atPath: profile.folder.appending(path: "Extensions").path)) ?? []
            if extensions.contains(where: { !$0.hasPrefix(".") }) { profile.notImported.append("extensions") }
            return profile
        }

        var projects: [String: (name: String, colour: String?)] = [:]
        let workspace = folder.appending(path: "workspace.sqlite")
        if FileManager.default.fileExists(atPath: workspace.path) {
            let read: Bool? = SQLiteCopy.reading(workspace) { db in
                SQLiteCopy.rows(db, "SELECT id, name, color FROM projects;") { row in
                    if let id = SQLiteCopy.text(row, 0) { projects[id] = (named(SQLiteCopy.text(row, 1)) ?? "Project", SQLiteCopy.text(row, 2)) }
                }
                return true
            }
            if read == nil { unread.append("project names") }
        }

        let session = decode(folder.appending(path: "session.json"), as: "open tabs", into: &unread, Session.self)
        if let session, session.version != 1 { unread.append("open tabs") }
        var pins = Array(repeating: [ImportedTab](), count: out.count)
        var placedSpace: [String: (profile: Int, index: Int)] = [:], order: [UUID] = []
        for window in session?.version == 1 ? rows(session?.windows, as: "windows") : [] {
            let at = people.firstIndex { $0.id == window.profileId ?? "default" } ?? 0
            let tabs = (window.tabs ?? []).map(\.value)
            func page(_ i: Int) -> ImportedTab? {
                guard tabs.indices.contains(i), let tab = tabs[i], let url = web(tab.url) else { return nil }
                return ImportedTab(url: url, title: named(tab.title))
            }
            pins[at] += tabs.indices.filter { tabs[$0]?.pinned == true }.compactMap(page)
            let groups = Dictionary((window.groups ?? []).compactMap(\.value).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let saved = (window.spaces ?? []).compactMap(\.value)
            var placed = Set<Int>()
            // tabs no saved space holds, or all of them in an older file, are in the window's own space
            for entry in saved + [Space(tabIndexes: Array(tabs.indices))] {
                let project = entry.projectId.flatMap { projects[$0] != nil ? $0 : nil }
                let mine = Set(entry.tabIndexes)
                var items: [ImportedItem] = [], folderAt: [String: Int] = [:]
                for i in entry.tabIndexes where tabs.indices.contains(i) && tabs[i]?.pinned != true && placed.insert(i).inserted {
                    if let split = window.split, [split.primary, split.secondary].contains(i) {
                        let other = i == split.primary ? split.secondary : split.primary
                        if mine.contains(other), tabs.indices.contains(other), tabs[other]?.pinned != true, placed.insert(other).inserted {
                            let panes = [split.primary, split.secondary].compactMap(page)
                            if panes.count == 2 { items.append(.split(panes, .columns)) } else { items += panes.map(ImportedItem.tab) }
                            continue
                        }
                    }
                    guard let made = page(i) else { continue }
                    guard let id = tabs[i]?.groupId, let group = groups[id] else {
                        items.append(.tab(made))
                        continue
                    }
                    if let f = folderAt[id], case .folder(let name, let expanded, let inside) = items[f] {
                        items[f] = .folder(name: name, expanded: expanded, inside + [.tab(made)])
                    } else {
                        folderAt[id] = items.count
                        items.append(.folder(name: named(group.name) ?? "Group", expanded: group.collapsed != true, [.tab(made)]))
                    }
                }
                guard project != nil || !items.isEmpty else { continue }
                let key = project.map { "project:\($0)" } ?? "window:\(window.name ?? "")"
                if let found = placedSpace["\(at)/\(key)"] {
                    out[found.profile].spaces[found.index].today += items
                    continue
                }
                let id = Importers.stableID("\(bundleID)/\(people[at].id)/space/\(key)")
                let colour = project.flatMap { projects[$0]?.colour }.flatMap { colours[$0] ?? colours["graphite"] }.flatMap { RGBA(hex: $0) }
                placedSpace["\(at)/\(key)"] = (at, out[at].spaces.count)
                out[at].spaces.append(
                    ImportedSpace(
                        id: id, name: project.flatMap { projects[$0]?.name } ?? named(window.name) ?? out[at].name,
                        icon: nil, colors: colour.map { [$0] } ?? [], pinned: [], today: items))
                order.append(id)
            }
        }
        // session.json's pins, then pinned-tabs.json, all Atelier reopens after the last window closed
        for at in out.indices {
            let file = decode(out[at].folder.appending(path: "pinned-tabs.json"), as: "pinned tabs", into: &out[at].unreadable, [Importers.Lossy<Pin>].self)
            let saved = (file ?? []).compactMap(\.value).compactMap { pin in web(pin.url).map { ImportedTab(url: $0, title: named(pin.title)) } }
            var urls = Set<String>()
            out[at].favourites = (pins[at] + saved).filter { urls.insert($0.url).inserted }
        }

        let manager = FileManager.default
        // one vault for every profile; Electron's safeStorage on macOS seals it as "v10" with the browser key
        let vault = folder.appending(path: "passwords/vault.bin")
        if let sealed = try? Data(contentsOf: vault), !sealed.isEmpty {
            if sealed.starts(with: Data("v10".utf8)) { out[0].logins = .atelier(vault) } else { out[0].unreadable.append("passwords") }
        }
        if manager.fileExists(atPath: folder.appending(path: "passwords/wallet.bin").path) { out[0].notImported.append("addresses and cards") }
        let tweaks = decode(folder.appending(path: "tweaks.json"), as: "site tweaks", into: &unread, Tweaks.self)
        if tweaks?.tweaks?.isEmpty == false || tweaks == nil && manager.fileExists(atPath: folder.appending(path: "boosts.json").path) {
            out[0].notImported.append("site tweaks")
        }
        out[0].unreadable += unread
        return ImportedBrowser(
            name: name, bundleID: bundleID, family: .atelier, root: folder, profiles: out,
            keychain: [KeychainItem(service: "\(name) Safe Storage", account: nil)], spaceOrder: order)
    }

    /// vault.bin's `{v: 2, credentials}` or the older bare array; nil when it won't open with `key` or no row reads
    static func logins(_ file: URL, key: Data) -> [ImportedLogin]? {
        guard let sealed = try? Data(contentsOf: file), sealed.starts(with: Data("v10".utf8)),
            let data = (try? BrowserKeychain.decrypt(sealed, key: key)).map({ Data($0.utf8) })
        else { return nil }
        let vault = try? JSONDecoder().decode(Vault.self, from: data)
        guard let rows = vault.map({ $0.credentials ?? [] }) ?? (try? JSONDecoder().decode([Importers.Lossy<Credential>].self, from: data))
        else { return nil }
        let read = rows.compactMap(\.value)
        guard rows.isEmpty || !read.isEmpty else { return nil }
        return read.map { ImportedLogin(title: URL(string: $0.origin)?.host() ?? $0.origin, url: $0.origin, username: $0.username, password: $0.password) }
    }

    /// history.json, newest first
    static func history(_ file: URL) -> [ImportedVisit] {
        ((try? Data(contentsOf: file)).flatMap(visits) ?? []).sorted { $0.lastVisit > $1.lastVisit }.prefix(Importers.historyLimit).map {
            ImportedVisit(
                url: $0.url, title: $0.title ?? "", lastVisited: Date(timeIntervalSince1970: $0.lastVisit / 1000),
                visitCount: max($0.visits ?? 1, 1), typedCount: $0.typed ?? 0)
        }
    }
}
