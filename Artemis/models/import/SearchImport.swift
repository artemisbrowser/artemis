// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// Search and its forks keep everything as JSON in Application Support/<name>: profiles.json and spaces.json list them,
/// pins.json and pin-folders.json hold each space's pins by space id, session.json and session-<space id>.json its tabs.
/// A space with a store of its own comes in as a profile of its own, as its sign-ins and history are its own.
nonisolated enum SearchImport {
    private struct Source {
        let name: String
        let folder: String
        /// whose settings and WebKit stores go with `folder`
        let bundleID: String
    }
    /// first found per name wins; Office Browser is Search's folder before the rename
    private static let sources = [
        Source(name: "Search", folder: "Search", bundleID: "com.officecommun.search"),
        Source(name: "Search", folder: "Office Browser", bundleID: "com.driceroland.officebrowser"),
        Source(name: "Quo", folder: "Quo", bundleID: "com.edinabazi.quo"),
    ]
    private static let first = "00000000-0000-0000-0000-000000000001"
    private static let personal = "00000000-0000-0000-0000-0000000000A1"
    private static let livePosts = "live folders' posts"
    /// `Space.colour` 1…5; 0 is none
    private static let colours = ["4285F5", "33A873", "F59E33", "E65466", "9E66E6"]

    private struct Space: Decodable {
        var id: String
        var name: String?
        var colour: Int?
        var icon: String?
        var sharesSignIns: Bool?
        var profile: String?
        var gradient: Gradient?
    }
    private struct Gradient: Decodable {
        var colours: [String]?
        var grain: Bool?
    }
    private struct Profile: Decodable {
        var id: String
        var name: String?
        var home: String?
    }
    private struct Pin: Decodable {
        let home: String
        var title: String?
        var name: String?
        var listed: Bool?
        var folder: String?
        var pair: String?
        var shape: Shape?
        struct Shape: Decodable { var axis: String? }
    }
    private struct PinFolder: Decodable {
        var id: String
        var name: String?
        var parent: String?
        var collapsed: Bool?
        var feed: String?
    }
    private struct Entry: Decodable {
        let url: String
        var title: String?
        var pin: String?
        var name: String?
        var home: String?
        var groupID: String?
    }
    private struct Group: Decodable {
        let id: String
        var name: String?
        var collapsed: Bool?
    }
    private struct Split: Decodable {
        let tabs: [Int]
        var axis: String?
        private enum Keys: String, CodingKey { case tabs, axis, left, right }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            tabs = try c.decodeIfPresent([Int].self, forKey: .tabs) ?? [c.decode(Int.self, forKey: .left), c.decode(Int.self, forKey: .right)]
            axis = try? c.decodeIfPresent(String.self, forKey: .axis)
        }
    }
    /// groups or splits that won't read leave the tabs, as Search reads them
    private struct Session: Decodable {
        var tabs: [Entry]
        var groups: [Group]? = nil
        var splits: [Split]? = nil
        init(tabs: [Entry]) { self.tabs = tabs }
        private enum Keys: String, CodingKey { case tabs, groups, splits }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            tabs = try c.decode([Entry].self, forKey: .tabs)
            groups = try? c.decodeIfPresent([Group].self, forKey: .groups)
            splits = try? c.decodeIfPresent([Split].self, forKey: .splits)
        }
    }
    private struct Mark: Decodable {
        var title: String?
        var url: String?
        var children: [Mark]?
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        let files = FileManager.default
        let library = home.appending(path: "Library")
        var found: [ImportedBrowser] = []
        for source in sources where !found.contains(where: { $0.name == source.name }) {
            let folder = library.appending(path: "Application Support/\(source.folder)")
            guard ["spaces.json", "session.json"].contains(where: { files.fileExists(atPath: folder.appending(path: $0).path) }) else { continue }
            let read = read(folder, source: source)
            found.append(
                ImportedBrowser(
                    name: source.name, bundleID: source.bundleID, family: .search, root: folder, profiles: read.profiles, spaceOrder: read.order))
        }
        return found
    }

    private static func lenient<T: Decodable>(_ type: T.Type, _ any: Any) -> T? {
        guard any is [String: Any] else { return nil }
        return (try? JSONSerialization.data(withJSONObject: any)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// every profile with its spaces, pins and bookmarks, Personal first; and the spaces' order
    private static func read(_ folder: URL, source: Source) -> (profiles: [ImportedProfile], order: [UUID]) {
        let decoder = JSONDecoder()
        var unread: [String] = []
        func list<T: Decodable>(_ file: String, as name: String, _ type: T.Type) -> [T]? {
            guard let rows = Importers.read(folder.appending(path: file), as: name, unread: &unread, { try? JSONSerialization.jsonObject(with: $0) as? [Any] })
            else { return nil }
            let read = rows.compactMap { lenient(T.self, $0) }
            if read.count < rows.count { unread.append("\(rows.count - read.count) of its \(name)") }
            return read
        }
        let profiles: [Profile] = (list("profiles.json", as: "profiles", Profile.self) ?? []).map { var p = $0; p.id = p.id.uppercased(); return p }
        func home(of profile: String, or other: String?) -> String {
            profiles.first { $0.id == profile }?.home?.uppercased() ?? (profile == personal ? first : other ?? first)
        }
        func owner(_ space: Space) -> String { space.id == first ? personal : space.profile?.uppercased() ?? personal }

        // Spaces.read: one first space at most, put back when Personal's home is gone, and home first unless moved off it
        var spaces: [Space] = []
        for var space in list("spaces.json", as: "spaces", Space.self) ?? [] {
            space.id = space.id.uppercased()
            if space.id == first, spaces.contains(where: { $0.id == first }) { continue }
            spaces.append(space)
        }
        let personalHome = home(of: personal, or: nil)
        if !spaces.contains(where: { $0.id == first }), personalHome == first || !spaces.contains(where: { $0.id == personalHome }) {
            spaces.insert(Space(id: first, name: "Personal"), at: 0)
        }
        let prefs = folder.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Preferences/\(source.bundleID).plist")
        let settings = (try? Data(contentsOf: prefs)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let moved = Set(spaces.map(owner)).contains { profile in
            let block = spaces.filter { owner($0) == profile }
            return block.first.map { $0.id != home(of: profile, or: $0.id) } ?? false
        }
        if settings?["spaces.orderKept"] as? Bool != true, !moved {
            spaces = spaces.filter { $0.id == first } + spaces.filter { $0.id != first }
        }

        // Spaces.ownsStore
        func store(_ space: Space) -> String {
            let profile = owner(space)
            let shared =
                space.id == first || space.sharesSignIns == true
                || (profile != personal && home(of: profile, or: nil) == space.id && space.sharesSignIns == nil)
            return shared ? profile : space.id
        }
        var keys = [personal]
        for profile in profiles.map({ $0.id }) where !keys.contains(profile) { keys.append(profile) }
        for space in spaces where !keys.contains(store(space)) { keys.append(store(space)) }
        keys = keys.filter { key in key == personal || spaces.contains { store($0) == key } || profiles.contains { $0.id == key } }
        func name(_ key: String) -> String {
            if key == personal { return source.name }
            if let named = profiles.first(where: { $0.id == key })?.name { return named }
            return spaces.first { store($0) == key }?.name.flatMap { $0.isEmpty ? nil : $0 } ?? source.name
        }
        var out: [ImportedProfile] = keys.map { key in
            ImportedProfile(
                id: Importers.stableID("\(source.bundleID)/profile/\(key)"), key: key == personal ? "default" : key, name: name(key),
                isDefault: key == personal, folder: folder,
                logins: key == personal ? .csvOnly(hint: "In the Passwords app, choose File > Export All Passwords to File.") : nil)
        }

        let pinsFile =
            Importers.read(folder.appending(path: "pins.json"), as: "pins", unread: &unread, { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let pins: [String: [Pin]] = (pinsFile ?? [:]).mapValues { value in ((value as? [Any]) ?? []).compactMap { lenient(Pin.self, $0) } }
        let folders: [String: [PinFolder]] = (Importers.read(
            folder.appending(path: "pin-folders.json"), as: "pinned folders", unread: &unread,
            { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:])
            .mapValues { value in ((value as? [Any]) ?? []).compactMap { lenient(PinFolder.self, $0) } }
        out[0].unreadable = unread

        var order: [UUID] = []
        for space in spaces {
            let at = keys.firstIndex(of: store(space)) ?? 0
            let name = space.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Space"
            let session =
                Importers.read(
                    folder.appending(path: space.id == first ? "session.json" : "session-\(space.id).json"), as: "the tabs of \(name)",
                    unread: &out[at].unreadable, { try? decoder.decode(Session.self, from: $0) }) ?? Session(tabs: [])
            let fromSession: [Pin] =
                pinsFile == nil ? session.tabs.filter { $0.pin != nil }.map { Pin(home: $0.home ?? $0.url, title: $0.title, name: $0.name) } : []
            let own: [Pin] = pins.first { $0.key.uppercased() == space.id }?.value ?? fromSession
            let id = Importers.stableID("\(source.bundleID)/default/space/\(space.id)")
            let gradient: [RGBA] = (space.gradient?.colours ?? []).compactMap { RGBA(hex: $0.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) }
            let colour: RGBA? = space.colour.flatMap { (1...colours.count).contains($0) ? RGBA(hex: colours[$0 - 1]) : nil }
            let painted = gradient.count >= 2
            let icon: String = space.icon.flatMap { $0.isEmpty ? nil : $0 } ?? (space.id == first ? "house" : "briefcase")
            let ownFolders: [PinFolder] = folders.first { $0.key.uppercased() == space.id }?.value ?? []
            if ownFolders.contains(where: { $0.feed != nil }), !out[at].notImported.contains(livePosts) { out[at].notImported.append(livePosts) }
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: name, icon: icon, colors: painted ? Array(gradient.prefix(3)) : [colour].compactMap { $0 },
                    grain: painted && space.gradient?.grain == true ? 0.35 : 0, pinned: pinned(own, folders: ownFolders), today: today(session)))
            order.append(id)
        }
        for (key, value) in pins where key == "shared" || key.hasPrefix("shared:") {
            let profile = key == "shared" ? personal : String(key.dropFirst(7)).uppercased()
            guard let at = keys.firstIndex(of: profile) else { continue }
            out[at].favourites = value.map(tab)
        }
        for (at, key) in keys.enumerated() where profiles.contains(where: { $0.id == key }) || key == personal {
            let archive = folder.appending(path: key == personal ? "archive.json" : "archive-\(key).json")
            if ((try? Data(contentsOf: archive)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? []).isEmpty == false {
                out[at].notImported.append("archived tabs")
            }
            if let marks = Importers.read(
                folder.appending(path: key == personal ? "bookmarks.json" : "bookmarks-\(key).json"), as: "bookmarks",
                unread: &out[at].unreadable, { try? decoder.decode([Mark].self, from: $0) }), !marks.isEmpty
            {
                func item(_ mark: Mark) -> ImportedItem {
                    guard let url = mark.url else { return .folder(name: mark.title ?? "Folder", expanded: false, (mark.children ?? []).map(item)) }
                    return .tab(ImportedTab(url: url, name: mark.title.flatMap { $0.isEmpty ? nil : $0 }))
                }
                out[at].bookmarks = [.folder(name: "Bookmarks", expanded: false, marks.map(item))]
            }
        }
        let library = folder.deletingLastPathComponent().deletingLastPathComponent()
        for (at, key) in keys.enumerated() {
            let file =
                key == personal ? "history.json" : spaces.contains { $0.id == key } ? "history-space-\(key).json" : "history-\(key).json"
            let history = folder.appending(path: file)
            if FileManager.default.fileExists(atPath: history.path) {
                let visits = YabImport.history(history)
                out[at].history = (visits?.isEmpty ?? true) ? nil : .yab(history)
                out[at].historyCount = visits?.count ?? 0
                if visits == nil { out[at].unreadable.append("history") }
            }
            let jars =
                key == personal
                ? [library.appending(path: "HTTPStorages/\(source.bundleID).binarycookies")]
                : [key, key.lowercased()].map { library.appending(path: "WebKit/\(source.bundleID)/WebsiteDataStore/\($0)/Cookies/Cookies.binarycookies") }
            let found = jars.first { FileManager.default.fileExists(atPath: $0.path) }
            let session = folder.appending(path: "session-cookies-\(key == personal ? "default" : key.lowercased()).json")
            let signIns = sessionCookies(session)
            out[at].cookies = (found.map { [.binary($0)] } ?? []) + (signIns.rows == 0 ? [] : [.searchSession(session)])
            out[at].cookieCount = (found.map(BinaryCookies.count) ?? 0) + signIns.rows
        }
        return (out, order)
    }

    /// a store's session cookies, kept by Search across launches; older than two weeks, Search drops them too
    static func sessionCookies(_ file: URL) -> ImportedCookies {
        struct Saved: Decodable {
            let saved: Date
            let cookies: [Cookie]
        }
        struct Cookie: Decodable {
            let name: String, value: String, domain: String, path: String
            var secure: Bool?, httpOnly: Bool?, sameSite: String?
        }
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data),
            Date().timeIntervalSince(saved.saved) <= 14 * 24 * 3600
        else { return ImportedCookies() }
        let cookies: [HTTPCookie] = saved.cookies.compactMap { cookie in
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: cookie.name, .value: cookie.value, .domain: cookie.domain, .path: cookie.path.isEmpty ? "/" : cookie.path,
            ]
            if cookie.secure == true { properties[.secure] = "TRUE" }
            if cookie.httpOnly == true { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let sameSite = cookie.sameSite { properties[.sameSitePolicy] = sameSite }
            return HTTPCookie(properties: properties)
        }
        return ImportedCookies(cookies: cookies, rows: saved.cookies.count)
    }

    private static func tab(_ pin: Pin) -> ImportedTab {
        ImportedTab(url: pin.home, title: pin.title.flatMap { $0.isEmpty ? nil : $0 }, name: pin.name.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func orientation(_ axis: String?) -> SplitOrientation { axis == "vertical" ? .rows : .columns }

    /// pins sharing a pair stand as one split where the first of them is
    private static func paired(_ pins: [Pin]) -> [ImportedItem] {
        var out: [ImportedItem] = []
        var at: [String: Int] = [:]
        for pin in pins {
            guard let pair = pin.pair else {
                out.append(.tab(tab(pin)))
                continue
            }
            if let index = at[pair], case .split(let tabs, let axis) = out[index] {
                out[index] = .split(tabs + [tab(pin)], axis)
            } else {
                at[pair] = out.count
                out.append(.split([tab(pin)], orientation(pin.shape?.axis)))
            }
        }
        return out.map { item in
            if case .split(let tabs, _) = item, tabs.count == 1 { return .tab(tabs[0]) }
            return item
        }
    }

    /// PinTree.sanitized: first of each id; a parent gone, itself, live or in a loop is the top; past 5 deep, up to the 5th
    private static func sanitized(_ list: [PinFolder]) -> [PinFolder] {
        var seen = Set<String>()
        var folders = list.map { var f = $0; f.id = f.id.uppercased(); f.parent = f.parent?.uppercased(); return f }
            .filter { seen.insert($0.id).inserted }
        let live = Set(folders.filter { $0.feed != nil }.map(\.id))
        for index in folders.indices where folders[index].parent.map({ !seen.contains($0) || $0 == folders[index].id || live.contains($0) }) == true {
            folders[index].parent = nil
        }
        func ancestors(_ id: String) -> [String] {
            var chain: [String] = [], current = folders.first { $0.id == id }?.parent
            while let up = current, !chain.contains(up), up != id {
                chain.append(up)
                current = folders.first { $0.id == up }?.parent
            }
            return chain
        }
        for index in folders.indices {
            var visited: Set<String> = [folders[index].id], current = folders[index].parent
            while let id = current {
                guard visited.insert(id).inserted else { folders[index].parent = nil; break }
                current = folders.first { $0.id == id }?.parent
            }
        }
        for index in folders.indices {
            var chain = ancestors(folders[index].id)
            while chain.count >= 5 {
                chain.removeFirst()
                folders[index].parent = chain.first
            }
        }
        return folders
    }

    /// squares first, then the rows: at each level the folders in their order, then the pins in theirs
    private static func pinned(_ pins: [Pin], folders list: [PinFolder]) -> [ImportedItem] {
        let folders = sanitized(list)
        let holders = Set(folders.filter { $0.feed == nil }.map(\.id))
        let rows = pins.filter { $0.listed == true }
        func level(_ parent: String?) -> [ImportedItem] {
            folders.filter { $0.parent == parent }.map { folder in
                .folder(name: folder.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Folder", expanded: folder.collapsed != true, level(folder.id))
            } + paired(rows.filter { ($0.folder?.uppercased()).flatMap { holders.contains($0) ? $0 : nil } == parent })
        }
        return paired(pins.filter { $0.listed != true }) + level(nil)
    }

    /// the open tabs but pins, each group as a folder where its first tab is, each split where its first page is
    private static func today(_ session: Session) -> [ImportedItem] {
        let groups = Dictionary((session.groups ?? []).map { ($0.id.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var lead: [Int: (pages: [Int], axis: SplitOrientation)] = [:]
        var follows = Set<Int>()
        let open = { (index: Int) in session.tabs.indices.contains(index) && session.tabs[index].pin == nil && !session.tabs[index].url.isEmpty }
        for split in session.splits ?? [] where split.tabs.count > 1 && split.tabs.allSatisfy(open) {
            guard let head = split.tabs.first, lead[head] == nil, follows.isDisjoint(with: split.tabs) else { continue }
            lead[head] = (split.tabs, orientation(split.axis))
            follows.formUnion(split.tabs.dropFirst())
        }
        func page(_ entry: Entry) -> ImportedTab {
            ImportedTab(url: entry.url, title: entry.title.flatMap { $0.isEmpty ? nil : $0 }, name: entry.name.flatMap { $0.isEmpty ? nil : $0 })
        }
        var out: [ImportedItem] = []
        var folderAt: [String: Int] = [:]
        for (index, entry) in session.tabs.enumerated() where entry.pin == nil && !entry.url.isEmpty && !follows.contains(index) {
            let item: ImportedItem = lead[index].map { .split($0.pages.map { page(session.tabs[$0]) }, $0.axis) } ?? .tab(page(entry))
            guard let id = entry.groupID?.uppercased(), let group = groups[id] else {
                out.append(item)
                continue
            }
            if let at = folderAt[id], case .folder(let name, let open, let items) = out[at] {
                out[at] = .folder(name: name, expanded: open, items + [item])
            } else {
                folderAt[id] = out.count
                out.append(.folder(name: group.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Group", expanded: group.collapsed != true, [item]))
            }
        }
        return out
    }
}
