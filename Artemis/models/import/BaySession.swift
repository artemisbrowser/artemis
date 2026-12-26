// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// BaySession's session shapes, colour presets and favourites, folder and split rules are adapted from Apache-2.0 code (Settings ▸ Acknowledgements)
import Foundation

/// Bay's own session.json beside its Chromium folder: spaces, each on the profile "Default" or "Profile <id>",
/// over one list of tabs (favourite tiles, Pinned rows in folders, Today with groups and splits) and cleaned-up tabs
nonisolated enum BaySession {
    private struct Session: Decodable {
        var version: Int
        var spaces: [String: Importers.Lossy<Space>]?
        var spaceOrder: [String]?
        var orphanedProfileData: [String]?
        var tabs: [Importers.Lossy<Tab>]?
        var tabLists: [String: [String]]?
        var groups: [Importers.Lossy<Group>]?
        var pinnedFolders: [Importers.Lossy<Folder>]?
        var splits: [Importers.Lossy<Split>]?
        var localFiles: [Importers.Lossy<Present>]?
        var cleanedTabs: [Importers.Lossy<Cleaned>]?
    }
    private struct Space: Decodable {
        var id: String
        var name: String
        var color: String
        var icon: String?
        var profileId: String?
        var sharesSignIns: Bool?
        var theme: Theme?
    }
    private struct Theme: Decodable {
        var colors: [String]
        var grain: Double?
    }
    private struct Tab: Decodable {
        var id: String
        var spaceId: String
        var url: String?
        var title: String?
        var pinned: Bool?
        var pinnedRow: Bool?
        var folderId: String?
        var pinnedUrl: String?
        var customTitle: String?
        var favoriteOrder: Double?
        var peekOf: String?
        var liveItem: Present?
    }
    private struct Group: Decodable {
        var spaceId: String
        var name: String
        var pinned: Bool?
        var tabIds: [String]?
    }
    private struct Folder: Decodable {
        var id: String
        var parentId: String?
        var beforeId: String?
        var spaceId: String
        var name: String
    }
    private struct Split: Decodable {
        var tabIds: [String]
        var orientation: String
    }
    private struct Cleaned: Decodable {
        var closedAt: Double?
        var tab: Snapshot
    }
    private struct Snapshot: Decodable {
        var url: String?
        var title: String?
        var customTitle: String?
        var spaceId: String
    }
    private struct Present: Decodable {}
    /// live.json's `folders` and boosts.json's `boosts`, both keyed by id
    private struct Keyed: Decodable {
        var folders: [String: Importers.Lossy<Present>]?
        var boosts: [String: Importers.Lossy<Present>]?
    }

    private static let presets = [
        "blue": "#4691C3", "purple": "#7873AF", "pink": "#D37B8B", "red": "#C1575C", "orange": "#D87249",
        "yellow": "#E3AC38", "green": "#3EB489", "plum": "#C07A98", "neutral": "#8E8E93",
    ]

    /// nil without a session.json Bay would load (version 2); `known` names the "Profile <id>" folders a space owns
    static func read(_ support: URL, bundleID: String) -> CraSidebar.Read? {
        let chromium = support.appending(path: "Chromium")
        guard let data = try? Data(contentsOf: support.appending(path: "session.json")) else { return nil }
        guard let session = try? JSONDecoder().decode(Session.self, from: data) else {
            return CraSidebar.Read(unreadable: ["spaces and open tabs"])
        }
        guard session.version == 2 else { return nil }

        var out = CraSidebar.Read(), skipped: [(label: String, count: Int)] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value), lost = (list?.count ?? 0) - read.count
            if lost > 0 {
                if let i = skipped.firstIndex(where: { $0.label == label }) { skipped[i].count += lost } else { skipped.append((label, lost)) }
            }
            return read
        }
        func named(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        func note(_ text: String, on key: String) {
            if !out.layouts[key, default: .init()].notImported.contains(text) { out.layouts[key, default: .init()].notImported.append(text) }
        }

        let byID = Dictionary(rows(session.spaces.map { Array($0.values) }, as: "spaces").map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let spaces = ((session.spaceOrder ?? []).compactMap { byID[$0] } + byID.values.sorted { $0.id < $1.id })
            .filter { seen.insert($0.id).inserted }
        // a space shares its profile when it's the owner or shares sign-ins; any other gets its own, as
        // "<id>-isolated[-n]" when its id names another profile or one queued for deletion
        var profile: [String: String] = [:], sharing: [(profile: String, ids: [String])] = []
        for space in spaces {
            let wanted = named(space.profileId) ?? space.id
            profile[space.id] = wanted
            if let i = sharing.firstIndex(where: { $0.profile == wanted }) { sharing[i].ids.append(space.id) } else { sharing.append((wanted, [space.id])) }
        }
        let orphaned = session.orphanedProfileData ?? []
        var reserved = Set(sharing.map(\.profile) + byID.keys + orphaned.map { $0.isEmpty ? "default" : $0 })
        for (wanted, ids) in sharing {
            let owner = ids.contains(wanted) ? wanted : ids[0]
            for id in ids where id != owner && byID[id]?.sharesSignIns != true {
                var own = id
                if sharing.contains(where: { $0.profile == id }) || orphaned.contains(id == "default" ? "" : id) {
                    own = "\(id)-isolated"
                    var n = 1
                    while reserved.contains(own) { own = "\(id)-isolated-\(n)"; n += 1 }
                }
                reserved.insert(own)
                profile[id] = own
            }
        }
        func folder(_ id: String) -> String { id == "default" ? "Default" : "Profile \(id)" }
        func home(_ space: String) -> String {
            let key = profile[space].map(folder) ?? "Default"
            return ChromiumImport.isProfile(chromium.appending(path: key)) ? key : "Default"
        }
        if session.spaces != nil, !skipped.contains(where: { $0.label == "spaces" }) {
            out.known = Set(profile.values.map { folder($0).lowercased() })
        }
        // a profile is named after the space whose id it is, else its first space
        for space in spaces.reversed() + spaces.filter({ profile[$0.id] == $0.id })
        where home(space.id) != "Default" || profile[space.id] == "default" {
            out.names[home(space.id)] = named(space.name)
        }

        let tabRows = rows(session.tabs, as: "tabs")
        let tabs = Dictionary(tabRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func link(_ text: String?) -> String? { named(text).flatMap { $0 == "about:blank" || $0.hasPrefix("bay://") ? nil : $0 } }
        func page(_ tab: Tab, kept: Bool) -> ImportedTab? {
            guard let url = link(tab.url) else { return nil }
            let saved = named(tab.pinnedUrl).flatMap { kept && $0 != url ? $0 : nil }
            return ImportedTab(url: url, title: named(tab.title), name: named(tab.customTitle), home: saved)
        }
        // each space's tabs in the saved lists' order, then those no list holds
        var listed = Set<String>()
        let ordered = ((session.tabLists ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value) + tabRows.map(\.id))
            .compactMap { listed.insert($0).inserted ? tabs[$0] : nil }.filter { $0.peekOf == nil }
        func list(_ space: String) -> [Tab] { ordered.filter { $0.spaceId == space } }
        let groups = rows(session.groups, as: "tab groups"), splits = rows(session.splits, as: "splits")
        var folderByID: [String: Folder] = [:], folderOrder: [String] = []
        for f in rows(session.pinnedFolders, as: "pinned folders") where folderByID[f.id] == nil {
            folderByID[f.id] = f
            folderOrder.append(f.id)
        }
        // in id order, a parent that's missing, in another space or over 5 deep (a loop is endless) is cut, as Bay loads it
        func depth(_ id: String) -> Int {
            var path = Set<String>(), at = folderByID[id]
            while let f = at {
                guard path.insert(f.id).inserted else { return .max }
                at = f.parentId.flatMap { folderByID[$0] }
            }
            return path.count
        }
        for id in folderByID.keys.sorted() {
            guard let f = folderByID[id], let up = f.parentId else { continue }
            if folderByID[up]?.spaceId != f.spaceId || depth(id) > 5 { folderByID[id]?.parentId = nil }
        }

        out.layouts["Default"] = .init()
        for space in spaces {
            let key = home(space.id), mine = list(space.id)
            let rowTabs = mine.filter { $0.pinned != true && $0.pinnedRow == true }
            let rowByID = Dictionary(rowTabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let own = folderOrder.compactMap { folderByID[$0] }.filter { $0.spaceId == space.id }
            func inFolder(_ tab: Tab) -> String? { tab.folderId.flatMap { folderByID[$0]?.spaceId == space.id ? $0 : nil } }
            var used = Set<String>()
            // a split is one row: in Pinned when every pane is a row in one folder, else of its Today panes
            func entry(_ tab: Tab, among pool: [String: Tab], kept: Bool) -> ImportedItem? {
                guard used.insert(tab.id).inserted else { return nil }
                let split = splits.first { s in
                    s.tabIds.contains(tab.id)
                        && (kept ? s.tabIds.allSatisfy { pool[$0].map { $0.folderId == tab.folderId } == true } : s.tabIds.filter { pool[$0] != nil }.count > 1)
                }
                guard let split else { return page(tab, kept: kept).map(ImportedItem.tab) }
                var panes: [ImportedTab] = [], taken = Set<String>()
                for id in split.tabIds where pool[id] != nil && taken.insert(id).inserted && (id == tab.id || used.insert(id).inserted) {
                    if let pane = pool[id].flatMap({ page($0, kept: kept) }) { panes.append(pane) }
                }
                return panes.count > 1 ? .split(panes, split.orientation == "vertical" ? .rows : .columns) : panes.first.map(ImportedItem.tab)
            }
            func level(_ at: String?) -> [ImportedItem] {
                var placed: [(index: Int, key: String, item: ImportedItem)] = []
                for (i, tab) in rowTabs.enumerated() where inFolder(tab) == at {
                    if let made = entry(tab, among: rowByID, kept: true) { placed.append((i, "t:" + tab.id, made)) }
                }
                var empty: [(Folder, [ImportedItem])] = []
                for f in own where f.parentId == at {
                    let inside = level(f.id)
                    let first = rowTabs.firstIndex { tab in
                        var id = inFolder(tab)
                        while let current = id, current != f.id { id = folderByID[current]?.parentId }
                        return id == f.id
                    }
                    if let first { placed.append((first, "f:" + f.id, .folder(name: f.name, expanded: false, inside))) } else { empty.append((f, inside)) }
                }
                var items = placed.sorted { $0.index < $1.index }.map { (key: $0.key, item: $0.item) }
                // an empty folder goes before the row, or the folder holding it, it was left in front of; else last
                let keys = Set(items.map(\.key) + empty.map { "f:" + $0.0.id })
                func anchor(_ f: Folder) -> String? {
                    guard let before = f.beforeId else { return nil }
                    if keys.contains("t:" + before) { return "t:" + before }
                    var visited: Set<String> = [f.id], at = folderByID[before] ?? tabs[before]?.folderId.flatMap { folderByID[$0] }
                    while let x = at, visited.insert(x.id).inserted {
                        if keys.contains("f:" + x.id) { return "f:" + x.id }
                        at = x.parentId.flatMap { folderByID[$0] }
                    }
                    return nil
                }
                var pending = empty
                while !pending.isEmpty {
                    var moved = false, i = 0
                    while i < pending.count {
                        let (f, inside) = pending[i], to = anchor(f)
                        if let to, pending.contains(where: { "f:" + $0.0.id == to }) { i += 1; continue }
                        let at = to.flatMap { to in items.firstIndex { $0.key == to } } ?? items.count
                        items.insert(("f:" + f.id, .folder(name: f.name, expanded: false, inside)), at: at)
                        pending.remove(at: i)
                        moved = true
                    }
                    if !moved {
                        items += pending.map { ("f:" + $0.0.id, .folder(name: $0.0.name, expanded: false, $0.1)) }
                        pending = []
                    }
                }
                return items.map(\.item)
            }
            var pinned = level(nil)
            let loose = mine.filter { $0.pinned != true && $0.pinnedRow != true && $0.liveItem == nil }
            let looseByID = Dictionary(loose.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let mineGroups = groups.filter { $0.spaceId == space.id }
            // a group sits at its first tab, holding its tabs in its own order; a pinned one goes after the Pinned rows
            var todayItems: [ImportedItem] = [], done = Set<Int>()
            for tab in loose {
                guard let g = mineGroups.firstIndex(where: { $0.tabIds?.contains(tab.id) == true }) else {
                    if let made = entry(tab, among: looseByID, kept: false) { todayItems.append(made) }
                    continue
                }
                guard done.insert(g).inserted else { continue }
                let inside = (mineGroups[g].tabIds ?? []).compactMap { looseByID[$0] }.compactMap { entry($0, among: looseByID, kept: false) }
                guard !inside.isEmpty else { continue }
                let made = ImportedItem.folder(name: mineGroups[g].name, expanded: false, inside)
                if mineGroups[g].pinned == true { pinned.append(made) } else { todayItems.append(made) }
            }
            let icon = space.icon.map { $0.hasPrefix("symbol:") ? String($0.dropFirst(7)) : $0 }
            let colours = space.theme.map(\.colors) ?? presets[space.color].map { [$0] } ?? []
            let id = Importers.stableID("\(bundleID)/\(key)/space/\(space.id)")
            out.layouts[key, default: .init()].spaces.append(
                ImportedSpace(
                    id: id, name: named(space.name) ?? "Space", icon: named(icon),
                    colors: Array(colours.compactMap { RGBA(hex: $0) }.prefix(3)), grain: space.theme?.grain ?? 0,
                    pinned: pinned, today: todayItems))
            out.order.append(id)
        }

        // a profile's favourites are every one of its spaces' tiles, ranked by favoriteOrder, the rest after in space order
        var tiles: [String: [(rank: Double, tab: ImportedTab)]] = [:]
        for space in spaces {
            for tab in list(space.id) where tab.pinned == true {
                if let made = page(tab, kept: true) { tiles[home(space.id), default: []].append((tab.favoriteOrder ?? .infinity, made)) }
            }
        }
        for (key, list) in tiles {
            var urls = Set<String>()
            let ranked = list.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.tab)
            out.layouts[key, default: .init()].favourites = ranked.filter { urls.insert($0.url).inserted }
        }

        for entry in rows(session.cleanedTabs, as: "archived tabs") where !entry.tab.spaceId.hasPrefix("incognito:") {
            guard let url = link(entry.tab.url) else { continue }
            let space = byID[entry.tab.spaceId]
            out.layouts[space.map { home($0.id) } ?? "Default", default: .init()].archive.append(
                ImportedArchive(
                    url: url, title: entry.tab.title ?? "", name: named(entry.tab.customTitle),
                    archivedAt: Date(timeIntervalSince1970: (entry.closedAt ?? 0) / 1000), spaceName: named(space?.name) ?? "Bay"))
        }

        if !rows(session.localFiles, as: "pinned files").isEmpty { note("pinned Finder files and folders", on: "Default") }
        func decodes<T: Decodable>(_ name: String, as: T.Type) -> T? {
            (try? Data(contentsOf: support.appending(path: name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        if decodes("live.json", as: Keyed.self)?.folders?.isEmpty == false { note("live folders", on: "Default") }
        if decodes("boosts.json", as: Keyed.self)?.boosts?.isEmpty == false { note("boosts", on: "Default") }
        out.unreadable = skipped.map { "\($0.count) of its \($0.label)" }
        return out
    }
}
