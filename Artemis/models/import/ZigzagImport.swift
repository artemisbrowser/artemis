// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// ZigzagImport's palette hues, renamed-colour table and folder placement are adapted from Apache-2.0 code (Settings ▸ Acknowledgements)
import Foundation
import SQLite3

/// Zigzag keeps its spaces, pinned pages and favourites in Application Support/Zigzag/Library.json, which profile owns a
/// space or favourite in Profiles.json (unlisted: the first), open tabs in Session.json, and history per profile in
/// History.sqlite (the first's beside the library, the others' in Profiles/<id>).
nonisolated enum ZigzagImport {
    private static let bundleID = "wang.zigao.zigzag"
    private static let firstID = "6F1E2D6A-5B0C-4C1B-9E1A-2A7B5D3C9E10"
    private static let livePosts = "live folders' posts", splits = "split views (their pages come as tabs)"

    private struct Library: Decodable {
        var spaces: [Importers.Lossy<Space>]?
        var favorites: [Importers.Lossy<Page>]?
        var favoriteSplits: [Importers.Lossy<Present>]?
        var siteRoutes: [Importers.Lossy<Present>]?
    }
    /// any row, only counted
    private struct Present: Decodable {}
    private struct Space: Decodable {
        var id: String
        var name: String?
        var color: String?
        var paletteColor: String?
        var hue: Double?
        var tint: Double?
        var glass: Bool?
        var icon: String?
        var pinnedSplits: [Importers.Lossy<Present>]?
        var bookmarks: [Importers.Lossy<Page>]?
        var folders: [Importers.Lossy<Folder>]?
    }
    private struct Page: Decodable {
        var id: String
        var url: String
        var title: String?
    }
    private struct Folder: Decodable {
        var id: String
        var name: String?
        var bookmarkIDs: [String]?
        var isOpen: Bool?
        var parentID: String?
        var live: Live?
        var rank: Double?
        struct Live: Decodable { var items: [Importers.Lossy<Post>]? }
        struct Post: Decodable { var bookmarkID: String }
    }
    private struct Directory: Decodable {
        var first: First?
        var others: [Importers.Lossy<Named>]?
        var spaces: [String: String]?
        var favorites: [String: String]?
    }
    private struct First: Decodable { var name: String? }
    private struct Named: Decodable {
        var id: String
        var name: String?
        var role: String?
    }
    private struct Session: Decodable {
        var windows: [Importers.Lossy<Window>]?
        struct Window: Decodable {
            var spaces: [Importers.Lossy<Tabs>]?
            var tabGroups: [Importers.Lossy<Group>]?
        }
        struct Tabs: Decodable {
            var spaceID: String
            var tabs: [Importers.Lossy<Tab>]?
        }
        struct Tab: Decodable {
            var url: String?
            var title: String?
            var customTitle: String?
            var groupID: String?
        }
        struct Group: Decodable {
            var id: String
            var name: String?
            var isOpen: Bool?
        }
    }

    /// where each curated colour sits on the wheel, 0..<1 from red
    private static let hues: [String: Double] = [
        "sky": 0.585, "sage": 0.29, "sand": 0.11, "rose": 0.935, "lavender": 0.765, "mint": 0.46, "peach": 0.055,
        "slate": 0.5689, "stone": 0.126, "smoke": 0.58, "azure": 0.5499, "navy": 0.6066, "seafoam": 0.483, "pine": 0.4551,
        "fern": 0.3105, "citron": 0.1447, "coral": 0.0634, "red": 0.9808, "iris": 0.7425, "pink": 0.9005, "mist": 0.6,
        "dew": 0.42, "shell": 0.075, "orchid": 0.8,
    ]
    private static let neutrals = ["snow": "FFFFFF", "graphite": "8E8E93", "ink": "1C1C1E"]
    private static let renamed = [
        "lagoon": "slate", "sunset": "coral", "dusk": "navy", "citrus": "citron", "midnight": "navy", "petrol": "pine", "forest": "pine",
        "merlot": "red", "watermelon": "coral", "fuchsia": "pink", "volt": "fern", "lilac": "iris", "dune": "stone",
    ]

    static func detect(home: URL) -> [ImportedBrowser] {
        let library = home.appending(path: "Library"), folder = library.appending(path: "Application Support/Zigzag")
        guard FileManager.default.fileExists(atPath: folder.appending(path: "Library.json").path) else { return [] }
        let read = read(folder, library: library)
        return [ImportedBrowser(name: "Zigzag", bundleID: bundleID, family: .zigzag, root: folder, profiles: read.profiles, spaceOrder: read.order)]
    }

    private static func read(_ folder: URL, library root: URL) -> (profiles: [ImportedProfile], order: [UUID]) {
        var unread: [String] = []
        func decode<T: Decodable>(_ name: String, as label: String, _ type: T.Type) -> T? {
            Importers.read(folder.appending(path: name), as: label, unread: &unread) { try? JSONDecoder().decode(T.self, from: $0) }
        }
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value)
            if read.count < list?.count ?? 0 { unread.append("\(list!.count - read.count) of its \(label)") }
            return read
        }
        let library = decode("Library.json", as: "spaces", Library.self)
        let directory = decode("Profiles.json", as: "profiles", Directory.self)
        let session = decode("Session.json", as: "open tabs", Session.self)
        let spaces = rows(library?.spaces, as: "spaces")

        var seen: Set<String> = [firstID]
        let listed = rows(directory?.others, as: "profiles")
        let others = listed.filter { $0.role == nil && seen.insert($0.id.uppercased()).inserted }
        let keys = [firstID] + others.map { $0.id.uppercased() }
        let hidden = Set(listed.filter { $0.role != nil }.map { $0.id.uppercased() })
        /// nil for the AI apps profile's own rows, which Zigzag never shows
        func owner(_ id: String, in map: [String: String]?) -> Int? {
            guard let to = map?.first(where: { $0.key.uppercased() == id.uppercased() })?.value.uppercased() else { return 0 }
            return hidden.contains(to) ? nil : keys.firstIndex(of: to) ?? 0
        }
        func named(_ name: String?, else fallback: String) -> String { name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback }
        var out: [ImportedProfile] = keys.enumerated().map { at, key in
            ImportedProfile(
                id: Importers.stableID("\(bundleID)/profile/\(key)"), key: key,
                name: at == 0 ? named(directory?.first?.name, else: "Zigzag") : named(others[at - 1].name, else: "Profile"),
                isDefault: at == 0, folder: at == 0 ? folder : folder.appending(path: "Profiles/\(key)"))
        }

        func name(_ text: String, at: Int) { if !out[at].notImported.contains(text) { out[at].notImported.append(text) } }

        var today: [String: [ImportedItem]] = [:]
        for window in rows(session?.windows, as: "windows") {
            let groups = Dictionary(
                (window.tabGroups ?? []).compactMap(\.value).map { ($0.id.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
            for entry in (window.spaces ?? []).compactMap(\.value) {
                var items = today[entry.spaceID.uppercased()] ?? [], at: [String: Int] = [:]
                for record in (entry.tabs ?? []).compactMap(\.value) {
                    guard let url = record.url, !url.isEmpty else { continue }
                    let tab = ImportedItem.tab(ImportedTab(url: url, title: record.title.flatMap { $0.isEmpty ? nil : $0 }, name: record.customTitle.flatMap { $0.isEmpty ? nil : $0 }))
                    guard let key = record.groupID?.uppercased(), let group = groups[key] else {
                        items.append(tab)
                        continue
                    }
                    if let i = at[key], case .folder(let name, let expanded, let inside) = items[i] {
                        items[i] = .folder(name: name, expanded: expanded, inside + [tab])
                    } else {
                        at[key] = items.count
                        items.append(.folder(name: named(group.name, else: "Group"), expanded: group.isOpen != false, [tab]))
                    }
                }
                today[entry.spaceID.uppercased()] = items
            }
        }

        var order: [UUID] = []
        for space in spaces {
            guard let at = owner(space.id, in: directory?.spaces) else { continue }
            let id = Importers.stableID("\(bundleID)/default/space/\(space.id.uppercased())")
            let colour = [space.paletteColor, space.color].compactMap { $0.map { renamed[$0] ?? $0 } }
                .first { hues[$0] != nil || neutrals[$0] != nil } ?? "graphite"
            let hue = space.hue ?? hues[colour]
            let paint = (space.tint ?? 1) < 0.005 || space.glass == true || hue == nil ? RGBA(hex: neutrals[colour] ?? neutrals["graphite"]!) : Optional(Importers.hsl(hue! * 360))
            let (pins, live) = pinned(space)
            if live { name(livePosts, at: at) }
            if space.pinnedSplits?.isEmpty == false { name(splits, at: at) }
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: named(space.name, else: "Space"), icon: space.icon.flatMap { $0.isEmpty ? nil : $0 },
                    colors: [paint].compactMap { $0 }, pinned: pins, today: today[space.id.uppercased()] ?? []))
            order.append(id)
        }
        for favourite in rows(library?.favorites, as: "favourites") {
            guard let at = owner(favourite.id, in: directory?.favorites) else { continue }
            out[at].favourites.append(ImportedTab(url: favourite.url, title: favourite.title.flatMap { $0.isEmpty ? nil : $0 }))
        }
        if library?.favoriteSplits?.isEmpty == false { name(splits, at: 0) }
        if library?.siteRoutes?.isEmpty == false { name("site routes", at: 0) }
        out[0].unreadable = unread
        for (at, key) in keys.enumerated() {
            let history = out[at].folder.appending(path: "History.sqlite")
            if FileManager.default.fileExists(atPath: history.path) {
                out[at].historyCount = SQLiteCopy.count(history, "SELECT count(*) FROM visits;")
                if out[at].historyCount > 0 {
                    out[at].history = .zigzag(history)
                } else if SQLiteCopy.reading(history, { SQLiteCopy.scalar($0, "SELECT count(*) FROM sqlite_master WHERE name = 'visits';") }) != 1 {
                    out[at].unreadable.append("history")
                }
            }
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

    /// PinnedLine.children: a page sits at its index in the space's list, a folder at its rank, else just before its
    /// first page at any depth, else just before its parent's first child in folder order; a page first on a tie.
    /// Cycles lose the parent of their earliest folder; a live folder's posts stay behind.
    private static func pinned(_ space: Space) -> (items: [ImportedItem], live: Bool) {
        var pages: [Page] = [], index: [String: Int] = [:]
        for page in (space.bookmarks ?? []).compactMap(\.value) where index[page.id.uppercased()] == nil {
            index[page.id.uppercased()] = pages.count
            pages.append(page)
        }
        var folders: [String: Folder] = [:], folderOrder: [String] = []
        for folder in (space.folders ?? []).compactMap(\.value) where folders[folder.id.uppercased()] == nil {
            folders[folder.id.uppercased()] = folder
            folderOrder.append(folder.id.uppercased())
        }
        let order = Dictionary(uniqueKeysWithValues: folderOrder.enumerated().map { ($1, $0) })
        var cut = Set<String>()
        for id in folderOrder {
            var path: [String] = [], next: String? = id
            while let at = next, folders[at] != nil, !path.contains(at) {
                path.append(at)
                next = folders[at]?.parentID?.uppercased()
            }
            if let at = next, let start = path.firstIndex(of: at), let lowest = path[start...].min(by: { order[$0]! < order[$1]! }) {
                cut.insert(lowest)
            }
        }
        var parent: [String: String] = [:]
        for id in folderOrder where !cut.contains(id) {
            if let up = folders[id]?.parentID?.uppercased(), folders[up] != nil { parent[id] = up }
        }
        var home: [String: String] = [:]
        for id in folderOrder {
            for page in folders[id]?.bookmarkIDs ?? [] where index[page.uppercased()] != nil && home[page.uppercased()] == nil {
                home[page.uppercased()] = id
            }
        }
        var first: [String: Int] = [:]
        for (at, page) in pages.enumerated() {
            var folder = home[page.id.uppercased()]
            while let id = folder, first[id] == nil {
                first[id] = at
                folder = parent[id]
            }
        }
        let posts = Set(folders.values.flatMap { ($0.live?.items ?? []).compactMap { $0.value?.bookmarkID.uppercased() } })
        func children(_ of: String?) -> [ImportedItem] {
            let own = pages.indices.filter { home[pages[$0].id.uppercased()] == of }
            let inside = folderOrder.filter { parent[$0] == of }
            let top = (own + inside.compactMap { first[$0] }).min() ?? pages.count
            var rows = own.filter { !posts.contains(pages[$0].id.uppercased()) }.map { at in
                let page = pages[at]
                return (Double(at), true, 0, ImportedItem.tab(ImportedTab(url: page.url, title: page.title.flatMap { $0.isEmpty ? nil : $0 })))
            }
            for (at, id) in inside.enumerated() {
                let folder = folders[id]!
                let place = folder.rank ?? first[id].map { Double($0) - 0.5 } ?? Double(top) - 0.5 - Double(at + 1) * 0.001
                let name = folder.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Folder"
                rows.append((place, false, at, .folder(name: name, expanded: folder.isOpen != false, children(id))))
            }
            return rows.sorted { ($0.0, $0.1 ? 0 : 1, $0.2) < ($1.0, $1.1 ? 0 : 1, $1.2) }.map(\.3)
        }
        return (children(nil), folders.values.contains { $0.live != nil })
    }

    /// visits: url, title, visit_count, last_visit in seconds since 1970
    static func history(_ file: URL) -> [ImportedVisit] {
        SQLiteCopy.reading(file) { db in
            var out: [ImportedVisit] = []
            SQLiteCopy.rows(db, "SELECT url, title, visit_count, last_visit FROM visits ORDER BY last_visit DESC LIMIT \(Importers.historyLimit);") { row in
                guard let url = SQLiteCopy.text(row, 0) else { return }
                out.append(
                    ImportedVisit(
                        url: url, title: SQLiteCopy.text(row, 1) ?? "", lastVisited: Date(timeIntervalSince1970: sqlite3_column_double(row, 3)),
                        visitCount: Int(sqlite3_column_int64(row, 2))))
            }
            return out
        } ?? []
    }
}
