// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// ZephiumImport's space colours, icon order and Essentials ownership rule are adapted from MPL-2.0 code (Settings ▸ Acknowledgements)
import Foundation
import SQLite3

/// Zephium keeps Application Support/app.zephium/meta.sqlite, whose session_snapshot row holds every profile's spaces and
/// tabs as JSON, and one profile-<ULID>.sqlite per profile with its history and bookmarks. Each profile's cookies sit in
/// the WebKit store named by its ULID's 16 bytes.
nonisolated enum ZephiumImport {
    private static let bundleID = "app.zephium"
    /// the frame's curated symbols, by stored index
    private static let symbols = [
        "globe", "briefcase", "house", "chevron.left.forwardslash.chevron.right", "paintpalette", "book", "graduationcap",
        "music.note", "camera", "gamecontroller", "cup.and.saucer", "leaf", "heart", "star", "paperplane", "airplane", "bag",
        "dumbbell", "lightbulb", "moon",
    ]
    /// hues 1–9: the avatar tops, oklch converted to sRGB; 0 is no hue
    private static let hues = ["5EACEB", "898EE7", "B786DB", "EA86AF", "ED756E", "F4A25C", "DEB95C", "6FC082", "5DBCC1"]

    private struct Snapshot: Decodable {
        var profiles: [Importers.Lossy<Profile>]?
        var spaces: [Importers.Lossy<Space>]?
        var items: [Importers.Lossy<Item>]?
        var splits: Importers.Lossy<Present>?
        var recentlyClosed: [Importers.Lossy<Closed>]?
    }
    private struct Profile: Decodable {
        var id: String
        var name: String?
        var kind: String?
    }
    private struct Space: Decodable {
        var id: String
        var profile: String
        var name: String?
        var look: Look?
    }
    private struct Look: Decodable {
        var icon: Icon?
        var color: Int?
        var theme: Present?
    }
    private struct Icon: Decodable {
        var symbol: Int?
        var emoji: String?
    }
    private struct Item: Decodable {
        var id: String
        var parent: String?
        var placement: Placement
        var kind: Kind
    }
    private struct Placement: Decodable {
        struct Favorites: Decodable {
            var space: String?
            var profile: String?
        }
        struct InSpace: Decodable {
            var space: String
            var section: String
        }
        var favorites: Favorites?
        var space: InSpace?
        enum CodingKeys: String, CodingKey { case favorites = "Favorites", space = "Space" }
    }
    private struct Kind: Decodable {
        struct Folder: Decodable { var name: String? }
        struct Tab: Decodable {
            var url: String
            var title: String?
        }
        var folder: Folder?
        var tab: Tab?
        enum CodingKeys: String, CodingKey { case folder = "Folder", tab = "Tab" }
    }
    private struct Closed: Decodable {
        var space: String
        var url: String
        var title: String?
        var closedAtMs: Double?
    }
    /// any value, only counted
    private struct Present: Decodable {}
    private struct Blocker: Decodable {
        var paused: [String]?
        var hides: [Present]?
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        let library = home.appending(path: "Library"), folder = library.appending(path: "Application Support/\(bundleID)")
        let meta = folder.appending(path: "meta.sqlite")
        guard FileManager.default.fileExists(atPath: meta.path) else { return [] }
        let read = read(folder, meta: meta, library: library)
        return [ImportedBrowser(name: "Zephium", bundleID: bundleID, family: .zephium, root: folder, profiles: read.profiles, spaceOrder: read.order)]
    }

    private static func read(_ folder: URL, meta: URL, library root: URL) -> (profiles: [ImportedProfile], order: [UUID]) {
        var unread: [String] = [], skipped: [(label: String, count: Int)] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value), lost = (list?.count ?? 0) - read.count
            if lost > 0 {
                if let i = skipped.firstIndex(where: { $0.label == label }) { skipped[i].count += lost } else { skipped.append((label, lost)) }
            }
            return read
        }
        var version = 0, blocker: [String: Blocker] = [:], listed: [Profile] = []
        let stored: Snapshot? = SQLiteCopy.reading(meta) { db in
            var data: Data?
            SQLiteCopy.rows(db, "SELECT schema_version, data FROM session_snapshot WHERE id = 1;") { row in
                version = Int(sqlite3_column_int64(row, 0))
                data = SQLiteCopy.text(row, 1).map { Data($0.utf8) }
            }
            if SQLiteCopy.columns(db, "profile_blocker_sites").contains("payload") {
                SQLiteCopy.rows(db, "SELECT profile_id, payload FROM profile_blocker_sites;") { row in
                    guard let id = SQLiteCopy.text(row, 0), let payload = SQLiteCopy.text(row, 1) else { return }
                    blocker[id] = try? JSONDecoder().decode(Blocker.self, from: Data(payload.utf8))
                }
            }
            SQLiteCopy.rows(db, "SELECT id, name, kind FROM profiles ORDER BY position;") { row in
                guard let id = SQLiteCopy.text(row, 0) else { return }
                listed.append(Profile(id: id, name: SQLiteCopy.text(row, 1), kind: SQLiteCopy.text(row, 2) == "default" ? "Default" : "Named"))
            }
            let json = JSONDecoder()
            json.keyDecodingStrategy = .convertFromSnakeCase
            return data.flatMap { try? json.decode(Snapshot.self, from: $0) }
        } ?? nil
        if stored == nil { unread.append("spaces and open tabs") }

        var seen = Set<String>()
        var people = (stored.map { rows($0.profiles, as: "profiles") } ?? listed).filter { $0.kind != "Incognito" && seen.insert($0.id).inserted }
        if people.isEmpty { people = [Profile(id: "main", name: nil, kind: "Default")] }
        let index = Dictionary(uniqueKeysWithValues: people.enumerated().map { ($1.id, $0) })
        let main = people.firstIndex { $0.kind == "Default" } ?? 0
        func named(_ name: String?, else fallback: String) -> String { name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback }
        var out: [ImportedProfile] = people.map { person in
            ImportedProfile(
                id: Importers.stableID("\(bundleID)/profile/\(person.id)"), key: person.id, name: named(person.name, else: "Zephium"),
                isDefault: person.kind == "Default", folder: folder)
        }
        func name(_ text: String, at: Int) { if !out[at].notImported.contains(text) { out[at].notImported.append(text) } }

        seen = []
        let spaces = rows(stored?.spaces, as: "spaces").filter { index[$0.profile] != nil && seen.insert($0.id).inserted }
        let owner = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, index[$0.profile]!) })
        let items = rows(stored?.items, as: "tabs")
        var children: [String: [Item]] = [:]
        for item in items { if let parent = item.parent { children[parent, default: []].append(item) } }
        func node(_ item: Item, depth: Int = 0) -> ImportedItem? {
            if let tab = item.kind.tab { return .tab(ImportedTab(url: tab.url, title: tab.title.flatMap { $0.isEmpty ? nil : $0 })) }
            guard let folder = item.kind.folder, depth < 64 else { return nil }
            return .folder(name: named(folder.name, else: "Folder"), expanded: false, (children[item.id] ?? []).compactMap { node($0, depth: depth + 1) })
        }
        func tabs(_ item: ImportedItem) -> [ImportedTab] {
            switch item {
            case .tab(let tab): [tab]
            case .split(let inside, _): inside
            case .folder(_, _, let inside): inside.flatMap(tabs)
            }
        }
        var sections: [String: (pinned: [ImportedItem], today: [ImportedItem])] = [:], essentials: [String: Set<String>] = [:]
        for item in items where item.parent == nil {
            if let favourites = item.placement.favorites {
                let at = version <= 1 ? favourites.profile.flatMap { index[$0] } : favourites.space.flatMap { owner[$0] }
                guard let at, let made = node(item) else { continue }
                if let space = favourites.space { essentials[space, default: []].formUnion(tabs(made).map(\.url)) }
                for tab in tabs(made) where !out[at].favourites.contains(where: { $0.url == tab.url }) { out[at].favourites.append(tab) }
            } else if let place = item.placement.space, owner[place.space] != nil, let made = node(item) {
                if place.section == "Pinned" { sections[place.space, default: ([], [])].pinned.append(made) }
                if place.section == "Today" { sections[place.space, default: ([], [])].today.append(made) }
            }
        }

        var order: [UUID] = []
        for space in spaces {
            let at = owner[space.id]!, id = Importers.stableID("\(bundleID)/\(space.profile)/space/\(space.id)")
            let icon = space.look?.icon.flatMap { $0.emoji ?? $0.symbol.flatMap { symbols.indices.contains($0) ? symbols[$0] : nil } }
            let hue = space.look?.color ?? 0
            if space.look?.theme != nil { name("spaces' themes", at: at) }
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: named(space.name, else: "Space"), icon: icon,
                    colors: (1...hues.count).contains(hue) ? [RGBA(hex: hues[hue - 1])].compactMap { $0 } : [],
                    pinned: sections[space.id]?.pinned ?? [], today: sections[space.id]?.today ?? []))
            order.append(id)
        }
        for at in out.indices where Set(spaces.filter { owner[$0.id] == at }.map { essentials[$0.id] ?? [] }).count > 1 {
            name("each space's own Essentials (they come as one set of favourites)", at: at)
        }
        if stored?.splits?.value != nil { name("split views (their pages come as tabs)", at: main) }
        for closed in rows(stored?.recentlyClosed, as: "recently closed tabs") {
            guard let at = owner[closed.space] else { continue }
            out[at].archive.append(
                ImportedArchive(
                    url: closed.url, title: closed.title ?? "", archivedAt: closed.closedAtMs.map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast,
                    spaceName: named(spaces.first { $0.id == closed.space }?.name, else: "Space")))
        }

        for (at, person) in people.enumerated() {
            out[at].unblocked = (blocker[person.id]?.paused ?? []).map { $0.lowercased() }.filter { !$0.isEmpty }
            if blocker[person.id]?.hides?.isEmpty == false { name("hidden page elements", at: at) }
            let file = folder.appending(path: "profile-\(person.id).sqlite")
            if FileManager.default.fileExists(atPath: file.path) {
                let read: (Int, [ImportedItem], [String])? = SQLiteCopy.reading(file) { db in
                    let tables = Set(
                        ["history", "bookmarks", "user_resources", "userscripts", "page_permission_grants"].filter { !SQLiteCopy.columns(db, $0).isEmpty })
                    let visits = tables.contains("history") ? SQLiteCopy.scalar(db, "SELECT count(DISTINCT url) FROM history;") : 0
                    var marks: [Int64: [(id: Int64, title: String, url: String?)]] = [:]
                    if tables.contains("bookmarks") {
                        SQLiteCopy.rows(db, "SELECT id, parent_id, title, url FROM bookmarks ORDER BY parent_id, position, id;") { row in
                            marks[sqlite3_column_int64(row, 1), default: []].append((sqlite3_column_int64(row, 0), SQLiteCopy.text(row, 2) ?? "", SQLiteCopy.text(row, 3)))
                        }
                    }
                    func tree(_ parent: Int64, depth: Int) -> [ImportedItem] {
                        guard depth < 64 else { return [] }
                        return (marks[parent] ?? []).map { mark in
                            mark.url.map { .tab(ImportedTab(url: $0, title: mark.title.isEmpty ? nil : mark.title)) }
                                ?? .folder(name: named(mark.title, else: "Folder"), expanded: false, tree(mark.id, depth: depth + 1))
                        }
                    }
                    var held: [String] = []
                    let kinds: [String: SitePermission] = ["geolocation": .location, "camera": .camera, "microphone": .microphone, "notifications": .notifications]
                    if tables.contains("page_permission_grants") {
                        SQLiteCopy.rows(db, "SELECT origin, kind, decision FROM page_permission_grants;") { row in
                            guard let origin = SQLiteCopy.text(row, 0), let kind = SQLiteCopy.text(row, 1) else { return }
                            guard let known = kinds[kind] else { return held.append("clipboard permissions") }
                            let allowed: Bool? = ["allow": true, "deny": false][SQLiteCopy.text(row, 2) ?? ""]
                            if let allowed { out[at].permissions[origin, default: [:]][known] = allowed }
                        }
                    }
                    let of = { (table: String, kinds: String) in
                        tables.contains(table) && SQLiteCopy.scalar(db, "SELECT count(*) FROM \(table) WHERE \(kinds);") > 0
                    }
                    if of("user_resources", "kind IN ('note', 'task')") { held.append("notes and tasks") }
                    if of("user_resources", "kind IN ('object', 'media')") { held.append("objects and media from Work") }
                    if of("userscripts", "1") { held.append("user scripts") }
                    return (visits, tree(0, depth: 0), held)
                }
                if let (visits, marks, held) = read {
                    out[at].historyCount = visits
                    if visits > 0 { out[at].history = .zephium(file) }
                    if !marks.isEmpty { out[at].bookmarks = [.folder(name: "Bookmarks", expanded: false, marks)] }
                    for text in held { name(text, at: at) }
                } else {
                    unread.append("\(out[at].name)'s history and bookmarks")
                }
            }
            if let store = uuid(person.id) {
                let jars = [store.uuidString, store.uuidString.lowercased()].map {
                    root.appending(path: "WebKit/\(bundleID)/WebsiteDataStore/\($0)/Cookies/Cookies.binarycookies")
                }
                if let jar = jars.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    out[at].cookies = [.binary(jar)]
                    out[at].cookieCount = BinaryCookies.count(jar)
                }
            }
        }
        let extensions = FileManager.default.enumerator(at: folder.appending(path: "webext"), includingPropertiesForKeys: nil)
        if extensions?.contains(where: { ($0 as? URL)?.lastPathComponent == "manifest.json" }) == true { name("extensions", at: main) }
        out[main].unreadable = unread + skipped.map { "\($0.count) of its \($0.label)" }
        return (out, order)
    }

    /// a ULID's 128 bits as the UUID WebKit names the profile's store by
    private static func uuid(_ ulid: String) -> UUID? {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard ulid.count == 26 else { return nil }
        var hi: UInt64 = 0, lo: UInt64 = 0
        for character in ulid.uppercased() {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            hi = hi << 5 | lo >> 59
            lo = lo << 5 | UInt64(value)
        }
        let bytes = (hi.bigEndian, lo.bigEndian)
        return withUnsafeBytes(of: bytes) { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    /// one row per visit, seconds since 1970; a page's newest visit names it
    static func history(_ file: URL) -> [ImportedVisit] {
        SQLiteCopy.reading(file) { db in
            var out: [ImportedVisit] = []
            SQLiteCopy.rows(
                db, "SELECT url, title, count(*), max(visited_at) AS last FROM history GROUP BY url ORDER BY last DESC LIMIT \(Importers.historyLimit);"
            ) { row in
                guard let url = SQLiteCopy.text(row, 0) else { return }
                out.append(
                    ImportedVisit(
                        url: url, title: SQLiteCopy.text(row, 1) ?? "", lastVisited: Date(timeIntervalSince1970: sqlite3_column_double(row, 3)),
                        visitCount: Int(sqlite3_column_int64(row, 2)), typedCount: 0))
            }
            return out
        } ?? []
    }
}
