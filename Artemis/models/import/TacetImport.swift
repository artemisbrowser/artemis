// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// TacetImport's window-to-space matching is adapted from GPL-3.0 code (Settings ▸ Acknowledgements)
import Foundation
import SQLite3

/// Tacet keeps its data under its former name, Application Support/Lumen: spaces.plist and session.plist as binary
/// property lists, bookmarks.json and history.sqlite shared by every profile, and the profile list in its defaults.
/// A window showing a space holds that space's tabs; the rest of a profile's windows merge into one "Main" space.
nonisolated enum TacetImport {
    private static let bundleID = "com.lumen.browser"
    private static let passwordHint = "In Tacet, open Passwords and choose Export to CSV. Then pick that file here."
    private static let splits = "split views (their pages come as tabs)"
    /// TabGroup.colors: SwiftUI's blue, purple, pink, orange, green, teal, yellow and gray
    private static let colours = ["007AFF", "AF52DE", "FF2D55", "FF9500", "34C759", "30B0C7", "FFCC00", "8E8E93"]

    private struct Space: Decodable {
        var id: UUID
        var name: String?
        var symbol: String?
        var color: Int?
        var note: String?
        var profile: UUID?
        var saved: Window?
    }
    private struct Window: Decodable {
        var tabs: [Importers.Lossy<Tab>]?
        var groups: [Importers.Lossy<Group>]?
        var profile: UUID?
        var split: Int?
        var space: UUID?
    }
    private struct Tab: Decodable {
        var url: URL?
        var title: String?
        var pinned: Bool?
        var group: UUID?
        var home: URL?
    }
    private struct Group: Decodable {
        var id: UUID
        var name: String?
        var collapsed: Bool?
    }
    private struct Bookmark: Decodable {
        var title: String?
        var url: URL
    }
    private struct SavedGroup: Decodable {
        var name: String?
        var date: Date?
        var tabs: [Importers.Lossy<Bookmark>]?
    }
    private struct Shortcut: Decodable {
        var keyword: String
        var name: String?
        var template: String
    }
    /// any row, only counted
    private struct Present: Decodable {}
    private struct Named: Decodable {
        var id: UUID
        var name: String?
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        let library = home.appending(path: "Library"), folder = library.appending(path: "Application Support/Lumen")
        guard ["spaces.plist", "session.plist", "bookmarks.json", "history.sqlite", "session.json", "history.json"].contains(where: { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) })
        else { return [] }
        let read = read(folder, library: library)
        return [ImportedBrowser(name: "Tacet", bundleID: bundleID, family: .tacet, root: folder, profiles: read.profiles, spaceOrder: read.order)]
    }

    private static func read(_ folder: URL, library root: URL) -> (profiles: [ImportedProfile], order: [UUID]) {
        var unread: [String] = [], skipped: [(label: String, count: Int)] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value), lost = (list?.count ?? 0) - read.count
            if lost > 0, let i = skipped.firstIndex(where: { $0.label == label }) { skipped[i].count += lost } else if lost > 0 { skipped.append((label, lost)) }
            return read
        }
        let json = JSONDecoder()
        json.dateDecodingStrategy = .secondsSince1970
        func plist<T: Decodable>(_ name: String, as label: String, _ type: T.Type) -> T? {
            Importers.read(folder.appending(path: name), as: label, unread: &unread) { try? PropertyListDecoder().decode(T.self, from: $0) }
        }
        var once = Set<UUID>()
        let spaces = rows(plist("spaces.plist", as: "spaces", [Importers.Lossy<Space>].self), as: "spaces").filter { once.insert($0.id).inserted }
        let windows = rows(plist("session.plist", as: "open tabs", [Importers.Lossy<Window>].self), as: "windows")
        let marks = rows(
            Importers.read(folder.appending(path: "bookmarks.json"), as: "bookmarks", unread: &unread) {
                try? json.decode([Importers.Lossy<Bookmark>].self, from: $0)
            }, as: "bookmarks")
        let groupsSaved = rows(
            Importers.read(folder.appending(path: "savedGroups.json"), as: "saved tab groups", unread: &unread) {
                try? json.decode([Importers.Lossy<SavedGroup>].self, from: $0)
            }, as: "saved tab groups")
        let articles = rows(
            Importers.read(folder.appending(path: "Reading List/index.json"), as: "reading list", unread: &unread) {
                try? json.decode([Importers.Lossy<Bookmark>].self, from: $0)
            }, as: "reading list")
        let prefs = (try? Data(contentsOf: root.appending(path: "Preferences/\(bundleID).plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        func pref<T: Decodable>(_ key: String, _ type: T.Type) -> T? { (prefs?["lumen.\(key)"] as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        let listed = pref("profiles", [Importers.Lossy<Named>].self)
        var seen = Set<UUID>()
        let others = rows(listed, as: "profiles").filter { seen.insert($0.id).inserted }
        /// a window of a deleted profile opens in the main one
        func opens(_ profile: UUID?) -> Int { profile.flatMap { id in others.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0 }
        /// nil for a deleted profile's space, which Tacet never lists again; with no readable list, the main one
        func owner(_ space: Space) -> Int? { listed == nil || space.profile == nil ? 0 : others.firstIndex { $0.id == space.profile }.map { $0 + 1 } }
        func named(_ name: String?, else fallback: String) -> String { name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback }

        let keys = ["main"] + others.map { $0.id.uuidString }
        var out: [ImportedProfile] = keys.enumerated().map { at, key in
            ImportedProfile(
                id: Importers.stableID("\(bundleID)/profile/\(key)"), key: key, name: at == 0 ? "Tacet" : named(others[at - 1].name, else: "Profile"),
                isDefault: at == 0, folder: folder, logins: at == 0 ? .csvOnly(hint: passwordHint) : nil)
        }
        func name(_ text: String, at: Int) { if !out[at].notImported.contains(text) { out[at].notImported.append(text) } }

        /// pinned tabs, then the rest with each group as a folder where its first tab was
        func layout(_ window: Window) -> (pinned: [ImportedItem], today: [ImportedItem]) {
            let groups = Dictionary(rows(window.groups, as: "tab groups").map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var pinned: [ImportedItem] = [], today: [ImportedItem] = [], at: [UUID: Int] = [:]
            for record in (window.tabs ?? []).compactMap(\.value) {
                guard let url = record.url?.absoluteString else { continue }
                let title = record.title.flatMap { $0.isEmpty ? nil : $0 }
                if record.pinned == true {
                    let home = record.home?.absoluteString
                    pinned.append(.tab(ImportedTab(url: url, title: title, home: home == url ? nil : home)))
                    continue
                }
                let tab = ImportedItem.tab(ImportedTab(url: url, title: title))
                guard let key = record.group, let group = groups[key] else {
                    today.append(tab)
                    continue
                }
                if let i = at[key], case .folder(let name, let expanded, let inside) = today[i] {
                    today[i] = .folder(name: name, expanded: expanded, inside + [tab])
                } else {
                    at[key] = today.count
                    today.append(.folder(name: named(group.name, else: "Group"), expanded: group.collapsed != true, [tab]))
                }
            }
            return (pinned, today)
        }

        func append(_ space: Space, at: Int, pinned: [ImportedItem], today: [ImportedItem]) -> UUID {
            let id = Importers.stableID("\(bundleID)/main/space/\(space.id.uuidString)")
            let colour = colours[((space.color ?? 0) % colours.count + colours.count) % colours.count]
            if space.note?.isEmpty == false { name("spaces' notes", at: at) }
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: named(space.name, else: "Space"), icon: space.symbol.flatMap { $0.isEmpty ? nil : $0 },
                    colors: [RGBA(hex: colour)].compactMap { $0 }, pinned: pinned, today: today))
            return id
        }
        var order: [UUID] = [], shown = Set<Int>()
        for space in spaces {
            guard let at = owner(space) else { continue }
            let open = windows.indices.first { windows[$0].space == space.id && opens(windows[$0].profile) == at && !shown.contains($0) }
            if let open { shown.insert(open) }
            guard let window = open.map({ windows[$0] }) ?? space.saved else {
                order.append(append(space, at: at, pinned: [], today: []))
                continue
            }
            let (pinned, today) = layout(window)
            if window.split != nil { name(splits, at: at) }
            order.append(append(space, at: at, pinned: pinned, today: today))
        }
        var loose: [Int: (pinned: [ImportedItem], today: [ImportedItem])] = [:]
        for (i, window) in windows.enumerated() where !shown.contains(i) {
            let at = opens(window.profile), (pinned, today) = layout(window)
            if window.split != nil { name(splits, at: at) }
            loose[at, default: ([], [])].pinned += pinned
            loose[at, default: ([], [])].today += today
        }
        for (at, key) in keys.enumerated() {
            guard let tabs = loose[at], !(tabs.pinned.isEmpty && tabs.today.isEmpty) else { continue }
            let id = Importers.stableID("\(bundleID)/\(key)/space/session")
            out[at].spaces.append(ImportedSpace(id: id, name: "Main", pinned: tabs.pinned, today: tabs.today))
            order.append(id)
        }

        func links(_ list: [Bookmark]) -> [ImportedItem] { list.map { .tab(ImportedTab(url: $0.url.absoluteString, title: $0.title.flatMap { $0.isEmpty ? nil : $0 })) } }
        out[0].bookmarks = [("Bookmarks", marks), ("Reading List", articles)].filter { !$0.1.isEmpty }.map { .folder(name: $0.0, expanded: false, links($0.1)) }
        out[0].archive = groupsSaved.flatMap { group in
            rows(group.tabs, as: "saved tab groups").map {
                ImportedArchive(url: $0.url.absoluteString, title: $0.title ?? "", archivedAt: group.date ?? .distantPast, spaceName: named(group.name, else: "Saved group"))
            }
        }
        out[0].searches = (pref("shortcuts", [Importers.Lossy<Shortcut>].self) ?? []).compactMap(\.value).compactMap { row in
            let template = row.template.replacingOccurrences(of: "%s", with: "{q}")
            return row.keyword.isEmpty || !template.contains("{q}") ? nil : ImportedSearch(name: named(row.name, else: row.keyword), keyword: row.keyword, template: template)
        }
        out[0].unblocked = (pref("allowlist", [String].self) ?? []).map { $0.lowercased() }.filter { !$0.isEmpty }
        for (key, what) in [("openingRules", "opening rules")] where pref(key, [Importers.Lossy<Present>].self)?.isEmpty == false { name(what, at: 0) }
        for (file, what) in [("highlights.json", "highlights"), ("Extensions/extensions.json", "extensions")]
        where (try? Data(contentsOf: folder.appending(path: file))).flatMap({ try? JSONDecoder().decode([Importers.Lossy<Present>].self, from: $0) })?.isEmpty == false {
            name(what, at: 0)
        }
        for (legacy, what) in [("session.json", "open tabs"), ("history.json", "history")]
        where FileManager.default.fileExists(atPath: folder.appending(path: legacy).path) {
            name("\(what) an older version left (open Tacet once, then import again)", at: 0)
        }
        out[0].unreadable = unread + skipped.map { "\($0.count) of its \($0.label)" }
        let history = folder.appending(path: "history.sqlite")
        if FileManager.default.fileExists(atPath: history.path) {
            out[0].historyCount = SQLiteCopy.count(history, "SELECT count(*) FROM visits;")
            if out[0].historyCount > 0 {
                out[0].history = .tacet(history)
            } else if SQLiteCopy.reading(history, { SQLiteCopy.scalar($0, "SELECT count(*) FROM sqlite_master WHERE name = 'visits';") }) != 1 {
                out[0].unreadable.append("history")
            }
        }
        for (at, key) in keys.enumerated() {
            let jars =
                at == 0
                ? [root.appending(path: "HTTPStorages/\(bundleID).binarycookies")]
                : [key, key.lowercased()].map { root.appending(path: "WebKit/\(bundleID)/WebsiteDataStore/\($0)/Cookies/Cookies.binarycookies") }
            if let jar = jars.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                out[at].cookies = [.binary(jar)]
                out[at].cookieCount = BinaryCookies.count(jar)
            }
        }
        return (out, order)
    }

    /// visits: url, title, visits, date in seconds since 1970; `typed` only once a newer Tacet has added it
    static func history(_ file: URL) -> [ImportedVisit] {
        SQLiteCopy.reading(file) { db in
            let typed = SQLiteCopy.scalar(db, "SELECT count(*) FROM pragma_table_info('visits') WHERE name = 'typed';") == 1 ? "typed" : "0"
            var out: [ImportedVisit] = []
            SQLiteCopy.rows(db, "SELECT url, title, visits, date, \(typed) FROM visits ORDER BY date DESC LIMIT \(Importers.historyLimit);") { row in
                guard let url = SQLiteCopy.text(row, 0) else { return }
                out.append(
                    ImportedVisit(
                        url: url, title: SQLiteCopy.text(row, 1) ?? "", lastVisited: Date(timeIntervalSince1970: sqlite3_column_double(row, 3)),
                        visitCount: Int(sqlite3_column_int64(row, 2)), typedCount: Int(sqlite3_column_int64(row, 4))))
            }
            return out
        } ?? []
    }
}
