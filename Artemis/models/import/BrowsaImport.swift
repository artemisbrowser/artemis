// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// BrowsaImport's pinned-layout reconcile and hue-to-colour maths are adapted from MIT-licensed code (Settings ▸ Acknowledgements)
import Foundation

/// Browsa keeps its spaces, favourites and archive in Application Support/com.orriginal.browsa/Browser/state.json (its
/// container's Application Support/Browser before it left the sandbox) and its history beside it. A space picks a
/// profile from the settings' list; the default profile has no id.
nonisolated enum BrowsaImport {
    private static let bundleID = "com.orriginal.browsa"
    /// an untouched space's system colour (indigo, orange, teal, pink, green, purple), by `colorIndex` wrapped into 0..<6
    private static let palette = ["5856D6", "FF9500", "30B0C7", "FF2D55", "28CD41", "AF52DE"]

    private struct Tab: Decodable {
        var id: String
        var url: String?
        var title: String?
        var lastActive: Date?
        var favoriteID: String?
        var customTitle: String?
    }
    private struct Space: Decodable {
        var id: String
        var name: String?
        var symbol: String?
        var colorIndex: Int?
        var pinned: [Importers.Lossy<Tab>]?
        var today: [Importers.Lossy<Tab>]?
        var themeHue: Double?
        var themeShade: Double?
        var profileID: String?
        var pinnedLayout: [Importers.Lossy<Node>]?
    }
    private struct Folder: Decodable {
        var id: String
        var name: String?
        var isOpen: Bool?
        var children: [Importers.Lossy<Node>]?
        var live: Live?
    }
    private struct Live: Decodable {
        var items: [Importers.Lossy<Post>]?
        struct Post: Decodable { var tabID: String }
    }
    private enum Node: Decodable {
        case tab(String), folder(Folder)
        private enum Keys: String, CodingKey { case tab, folder }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            self = try c.decodeIfPresent(String.self, forKey: .tab).map { .tab($0.uppercased()) } ?? .folder(c.decode(Folder.self, forKey: .folder))
        }
    }
    private struct Favourite: Decodable {
        var url: String
        var title: String?
        var customName: String?
        var order: Int?
    }
    private struct Saved: Decodable {
        var url: String
        var title: String?
    }
    private struct Named: Decodable {
        var id: String
        var name: String?
    }

    /// macOS may ask before one app looks in another's container, so `inContainer` waits until the person opens the import
    static func detect(home: URL, inContainer: Bool = true) -> [ImportedBrowser] {
        let library = home.appending(path: "Library"), container = library.appending(path: "Containers/\(bundleID)/Data/Library")
        let places = [
            (library.appending(path: "Application Support/\(bundleID)/Browser"), library, library.appending(path: "WebKit/\(bundleID)")),
            (container.appending(path: "Application Support/Browser"), container, container.appending(path: "WebKit")),
        ]
        guard let (folder, root, webKit) = places.prefix(inContainer ? 2 : 1).first(where: { FileManager.default.fileExists(atPath: $0.0.appending(path: "state.json").path) })
        else { return [] }
        let read = read(folder, library: root, webKit: webKit)
        return [ImportedBrowser(name: "Browsa", bundleID: bundleID, family: .browsa, root: folder, profiles: read.profiles, spaceOrder: read.order)]
    }

    private static func lenient<T: Decodable>(_ type: T.Type, _ any: Any?) -> T? {
        guard let any, any is [String: Any] else { return nil }
        return (try? JSONSerialization.data(withJSONObject: any)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func read(_ folder: URL, library: URL, webKit: URL) -> (profiles: [ImportedProfile], order: [UUID]) {
        var unread: [String] = []
        let state = Importers.read(folder.appending(path: "state.json"), as: "spaces", unread: &unread) {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        func list<T: Decodable>(_ any: Any?, _ type: T.Type, as name: String) -> [T] {
            let rows = any as? [Any] ?? []
            let read = rows.compactMap { lenient(T.self, $0) }
            if read.count < rows.count { unread.append("\(rows.count - read.count) of its \(name)") }
            return read
        }
        let spaces = list(state["spaces"], Space.self, as: "spaces")
        var seen = Set<String>()
        let named = list((state["settings"] as? [String: Any])?["profiles"], Named.self, as: "profiles").filter { seen.insert($0.id.uppercased()).inserted }
        let keys = ["default"] + named.map { $0.id.uppercased() }
        func owner(_ space: Space) -> String { space.profileID.map { $0.uppercased() }.flatMap { keys.contains($0) ? $0 : nil } ?? "default" }

        var out: [ImportedProfile] = keys.map { key in
            ImportedProfile(
                id: Importers.stableID("\(bundleID)/profile/\(key)"), key: key,
                name: key == "default" ? "Browsa" : named.first { $0.id.uppercased() == key }?.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Profile",
                isDefault: key == "default", folder: folder)
        }
        var order: [UUID] = []
        for space in spaces {
            let at = keys.firstIndex(of: owner(space)) ?? 0
            let id = Importers.stableID("\(bundleID)/default/space/\(space.id.uppercased())")
            let untouched = palette[((space.colorIndex ?? 0) % 6 + 6) % 6]
            let themed = space.themeHue != nil || space.themeShade != nil
            let (pins, live) = pinned(space)
            if live, !out[at].notImported.contains(livePosts) { out[at].notImported.append(livePosts) }
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: space.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Space", icon: space.symbol.flatMap { $0.isEmpty ? nil : $0 },
                    colors: [themed ? Optional(Importers.hsl(space.themeHue ?? hues[untouched] ?? 0)) : RGBA(hex: untouched)].compactMap { $0 }, pinned: pins,
                    today: (space.today ?? []).compactMap(\.value).filter { $0.favoriteID == nil }.compactMap(tab).map { .tab($0) }))
            order.append(id)
        }

        out[0].favourites = list(state["favorites"], Favourite.self, as: "favourites").enumerated()
            .sorted { ($0.element.order ?? $0.offset, $0.offset) < ($1.element.order ?? $1.offset, $1.offset) }
            .map { ImportedTab(url: $0.element.url, title: $0.element.title, name: $0.element.customName.flatMap { $0.isEmpty ? nil : $0 }) }
        let saved = list(state["saved"], Saved.self, as: "saved sites").map { ImportedItem.tab(ImportedTab(url: $0.url, name: $0.title)) }
        if !saved.isEmpty { out[0].bookmarks = [.folder(name: "Saved", expanded: false, saved)] }
        out[0].archive = list(state["archive"], Tab.self, as: "archived tabs").compactMap { record in
            tab(record).map { ImportedArchive(url: $0.url, title: $0.title ?? $0.url, name: $0.name, archivedAt: record.lastActive ?? .distantPast, spaceName: "") }
        }
        out[0].unreadable = unread
        let history = folder.appending(path: "history.json")
        if let visits = Self.history(history) {
            out[0].history = visits.isEmpty ? nil : .browsa(history)
            out[0].historyCount = visits.count
        } else if FileManager.default.fileExists(atPath: history.path) {
            out[0].unreadable.append("history")
        }
        for (at, key) in keys.enumerated() {
            let jars =
                key == "default"
                ? [library.appending(path: "HTTPStorages/\(bundleID).binarycookies")]
                : [key, key.lowercased()].map { webKit.appending(path: "WebsiteDataStore/\($0)/Cookies/Cookies.binarycookies") }
            if let jar = jars.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                out[at].cookies = [.binary(jar)]
                out[at].cookieCount = BinaryCookies.count(jar)
            }
        }
        return (out, order)
    }

    private static let livePosts = "live folders' posts"

    private static func tab(_ record: Tab) -> ImportedTab? {
        guard let url = record.url, !url.isEmpty else { return nil }
        return ImportedTab(url: url, title: record.title.flatMap { $0.isEmpty ? nil : $0 }, name: record.customTitle.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// SpaceColors.paletteHues: a theme given only a shade keeps its palette colour's hue
    private static let hues = Dictionary(uniqueKeysWithValues: zip(palette, [236.0, 24, 180, 340, 135, 276]))

    /// PinnedOutline.reconciled: first of each id, tabs no longer pinned dropped, a pinned tab missing from the layout
    /// placed before the next one that is in it, else last; a live folder keeps the user's own tabs, its posts stay behind
    private static func pinned(_ space: Space) -> (items: [ImportedItem], live: Bool) {
        let pins = (space.pinned ?? []).compactMap(\.value)
        let ids = pins.map { $0.id.uppercased() }
        let byID = Dictionary(zip(ids, pins), uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), folders = Set<String>()
        func clean(_ nodes: [Importers.Lossy<Node>]) -> [Importers.Lossy<Node>] {
            nodes.compactMap { lossy in
                switch lossy.value {
                case nil: return nil
                case .tab(let id): return byID[id] != nil && seen.insert(id).inserted ? lossy : nil
                case .folder(var folder):
                    guard folders.insert(folder.id.uppercased()).inserted else { return nil }
                    folder.children = clean(folder.children ?? [])
                    return Importers.Lossy(.folder(folder))
                }
            }
        }
        func insert(_ id: String, before next: String, in nodes: [Importers.Lossy<Node>]) -> [Importers.Lossy<Node>]? {
            for (index, node) in nodes.enumerated() {
                switch node.value {
                case .tab(let at) where at == next:
                    return Array(nodes[..<index]) + [Importers.Lossy(.tab(id))] + nodes[index...]
                case .folder(var folder):
                    guard let children = insert(id, before: next, in: folder.children ?? []) else { continue }
                    folder.children = children
                    var out = nodes
                    out[index] = Importers.Lossy(.folder(folder))
                    return out
                default: continue
                }
            }
            return nil
        }
        var tree = clean(space.pinnedLayout ?? [])
        var placed = seen
        for (index, id) in ids.enumerated().reversed() where !seen.contains(id) {
            tree = ids[(index + 1)...].first(where: placed.contains).flatMap { insert(id, before: $0, in: tree) } ?? tree + [Importers.Lossy(.tab(id))]
            placed.insert(id)
        }
        var live = false
        func items(_ nodes: [Importers.Lossy<Node>], skipping posts: Set<String> = []) -> [ImportedItem] {
            nodes.compactMap { node in
                switch node.value {
                case nil: return nil
                case .tab(let id): return posts.contains(id) ? nil : byID[id].flatMap(tab).map { .tab($0) }
                case .folder(let folder):
                    if folder.live != nil { live = true }
                    let posts = Set((folder.live?.items ?? []).compactMap { $0.value?.tabID.uppercased() })
                    return .folder(
                        name: folder.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Folder", expanded: folder.isOpen != false,
                        items(folder.children ?? [], skipping: posts))
                }
            }
        }
        return (items(tree), live)
    }

    /// history.json: normalised key → url, title, lastUpdate, visitCount
    static func history(_ file: URL) -> [ImportedVisit]? {
        struct Row: Decodable {
            let url: String
            var title: String?
            let lastUpdate: Date
            var visitCount: Int?
        }
        guard let data = try? Data(contentsOf: file), let rows = try? JSONDecoder().decode([String: Row].self, from: data) else { return nil }
        // a favourite never visited is kept with no visits
        return rows.values.filter { $0.visitCount != 0 }.sorted { $0.lastUpdate > $1.lastUpdate }.prefix(Importers.historyLimit).map {
            ImportedVisit(url: $0.url, title: $0.title ?? "", lastVisited: $0.lastUpdate, visitCount: $0.visitCount ?? 1)
        }
    }
}
