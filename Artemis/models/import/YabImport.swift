// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// Yab keeps everything as JSON in Application Support/Yab: spaces.json lists the spaces, session.json
/// and session-<space id>.json hold each space's rows, empty-folders.json the folders with no tab under them.
/// A Yab profile is the first space's sign-ins, or a space with sign-ins of its own and those that share them.
nonisolated enum YabImport {
    private static let bundleID = "dev.serafim.fast"
    /// under Library; the generic Chromium scan skips it
    static let chromium = "Application Support/Yab/Chromium"
    /// the first space, whose sign-ins every space without its own uses
    private static let first = "00000000-0000-0000-0000-000000000001"
    /// the pins row shared by every space signing in as the first one
    private static let shared = "00000000-0000-0000-0000-000000000A11"
    private static let mail = "00000000-0000-0000-0000-00000000A11E"

    private struct Space: Decodable {
        var id: String
        var name: String?
        var icon: String?
        var ownSignIns: Bool?
        var signInWith: String?
        var paint: Paint?
    }
    private struct Paint: Decodable {
        var swatch: String?
        var color: String?
        var colors: [String]?
        var grain: Bool?
        var grainAmount: Double?
    }
    /// each swatch's light colour; `custom` and an unknown swatch show `color`
    private static let swatches = [
        "gray": "E3E3E5", "paper": "ECEAE4", "coral": "F2837C", "peach": "F5BB8C", "sage": "A8C3A0", "sky": "8DB6E6",
        "lavender": "B6A6E6", "rose": "EEA2C4", "graphite": "3B3B3E", "plain": "FFFFFF",
    ]
    /// a folder above a row's own, top down
    private struct Step: Decodable {
        let id: String
        var name: String?
        var open: Bool?
    }
    private struct Row: Decodable {
        let url: String
        var title: String?
        /// set on a pin, Yab's favourite
        var pin: String?
        var name: String?
        /// pinned, as opposed to today's
        var kept: Bool?
        var folder: String?
        var folderName: String?
        var folderOpen: Bool?
        var folderPath: [Step]?
        var id: String?
        var home: String?
    }
    /// two rows side by side, by their index in `tabs`
    private struct Pair: Decodable {
        let first: Int
        let second: Int
    }
    private struct Shape: Decodable {
        let tabs: [Row]
        var pairs: [Pair]?
    }
    private struct Empty: Decodable {
        let id: String
        var name: String?
        var open: Bool?
        var path: [Step]?
        /// the row whose run it heads among the pinned; nil at their end
        var before: String?
        var ordinaryToday: Bool?
    }
    private struct Mark: Decodable {
        var title: String?
        var url: String?
        var children: [Mark]?
        var space: String?
    }

    static func detect(home: URL) -> [ImportedBrowser] {
        let files = FileManager.default
        let library = home.appending(path: "Library")
        let webKit = library.appending(path: "WebKit/\(bundleID)")
        let jar = library.appending(path: "HTTPStorages/\(bundleID).binarycookies")
        let data = ["Yab", "Fast"].map { library.appending(path: "Application Support/\($0)") }
            .first { files.fileExists(atPath: $0.path) }
        guard let root = [data, webKit, jar].compactMap(\.self).first(where: { files.fileExists(atPath: $0.path) }) else { return [] }
        var profiles = data.map(read) ?? (profiles: [], order: [])
        if profiles.profiles.isEmpty { profiles.profiles = [profile(key: "default", name: "Yab", folder: root)] }
        for index in profiles.profiles.indices {
            let key = profiles.profiles[index].key
            let jars =
                key == "default"
                ? [jar, webKit.appending(path: "WebsiteDataStore/\(first)/Cookies/Cookies.binarycookies")]
                : [[key, key.lowercased()].map { webKit.appending(path: "WebsiteDataStore/\($0)/Cookies/Cookies.binarycookies") }
                    .first { files.fileExists(atPath: $0.path) }].compactMap(\.self)
            let found = jars.filter { files.fileExists(atPath: $0.path) }
            profiles.profiles[index].cookies = found.map { .binary($0) }
            profiles.profiles[index].cookieCount = found.reduce(0) { $0 + BinaryCookies.count($1) }
        }
        if let data {
            let history = data.appending(path: "history.json")
            let read = Self.history(history)
            let visits = read?.count ?? 0
            profiles.profiles[0].history = visits > 0 ? .yab(history) : nil
            profiles.profiles[0].historyCount = visits
            if read == nil { profiles.profiles[0].unreadable.append("history") }
        }
        return [
            ImportedBrowser(
                name: "Yab", bundleID: bundleID, family: .yab, root: root, profiles: profiles.profiles, spaceOrder: profiles.order)
        ]
    }

    private static func profile(key: String, name: String, folder: URL) -> ImportedProfile {
        ImportedProfile(
            id: Importers.stableID("\(bundleID)/profile/\(key)"), key: key, name: name, isDefault: key == "default", folder: folder,
            logins: key == "default" ? .csvOnly(hint: "In the Passwords app, choose File > Export All Passwords to File.") : nil)
    }

    /// every profile with its spaces, favourites and bookmarks, the first space's profile first; and the spaces' order
    static func read(_ folder: URL) -> (profiles: [ImportedProfile], order: [UUID]) {
        var unread: [String] = []
        let decoder = JSONDecoder()
        var spaces: [Space] = [Space(id: first, name: "Personal", icon: "🏠")]
        if let rows = Importers.read(
            folder.appending(path: "spaces.json"), as: "spaces", unread: &unread,
            { try? JSONSerialization.jsonObject(with: $0) as? [Any] })
        {
            let read = rows.compactMap { row in
                (try? JSONSerialization.data(withJSONObject: row)).flatMap { try? decoder.decode(Space.self, from: $0) }
            }
            if read.count < rows.count { unread.append("\(rows.count - read.count) of its spaces") }
            let prefs = folder.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Preferences/\(bundleID).plist")
            let settings = (try? Data(contentsOf: prefs)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            let erasing = ((settings?["spaces.erasing-soon"] as? [String]) ?? []).map { $0.prefix(36).uppercased() }
            let kept = read.map { var space = $0; space.id = space.id.uppercased(); return space }
                .filter { ![shared, mail].contains($0.id) && !erasing.contains($0.id) }
            if !kept.isEmpty { spaces = kept }
        }
        func owner(_ space: Space) -> String { space.ownSignIns == true ? (space.signInWith ?? space.id).uppercased() : first }
        var keys: [String] = [first]
        for space in spaces where !keys.contains(owner(space)) { keys.append(owner(space)) }
        var out = keys.map { key in
            profile(
                key: key == first ? "default" : key,
                name: key == first ? "Yab" : (spaces.first { $0.id == key } ?? spaces.first { owner($0) == key })?.name ?? "Yab", folder: folder)
        }
        out[0].unreadable = unread

        let empties =
            Importers.read(
                folder.appending(path: "empty-folders.json"), as: "empty folders", unread: &out[0].unreadable,
                { try? decoder.decode([String: [Empty]].self, from: $0) }) ?? [:]
        var order: [UUID] = []
        for space in spaces {
            let at = keys.firstIndex(of: owner(space)) ?? 0
            let file = folder.appending(path: space.id == first ? "session.json" : "session-\(space.id).json")
            let name = space.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Space"
            let shape =
                Importers.read(file, as: "the tabs of \(name)", unread: &out[at].unreadable, { try? decoder.decode(Shape.self, from: $0) })
                ?? Shape(tabs: [])
            let rows = rows(shape, empties: empties.first { $0.key.uppercased() == space.id }?.value ?? [])
            let id = Importers.stableID("\(bundleID)/default/space/\(space.id)")
            let paint = space.paint
            let colors = [paint?.swatch.flatMap { swatches[$0] } ?? paint?.color].compactMap(\.self) + (paint?.colors ?? [])
            out[at].spaces.append(
                ImportedSpace(
                    id: id, name: name, icon: space.icon.flatMap { $0.isEmpty ? nil : $0 },
                    colors: Array(colors.compactMap(RGBA.init(hex:)).prefix(3)), grain: min(1, max(0, paint?.grainAmount ?? (paint?.grain == true ? 0.35 : 0))),
                    pinned: rows.pinned, today: rows.today))
            for pin in rows.pins where !out[at].favourites.contains(where: { $0.url == pin.url }) { out[at].favourites.append(pin) }
            order.append(id)
        }
        if let pins = Importers.read(
            folder.appending(path: "session-\(shared).json"), as: "favourites", unread: &out[0].unreadable,
            { try? decoder.decode(Shape.self, from: $0) })
        {
            let row = pins.tabs.filter { !$0.url.isEmpty }.map(tab)
            out[0].favourites = row + out[0].favourites.filter { pin in !row.contains { $0.url == pin.url } }
        }
        if let marks = Importers.read(
            folder.appending(path: "bookmarks.json"), as: "bookmarks", unread: &out[0].unreadable, { try? decoder.decode([Mark].self, from: $0) })
        {
            func item(_ mark: Mark) -> ImportedItem {
                guard let url = mark.url else { return .folder(name: mark.title ?? "Folder", expanded: false, (mark.children ?? []).map(item)) }
                return .tab(ImportedTab(url: url, name: mark.title.flatMap { $0.isEmpty ? nil : $0 }))
            }
            for at in out.indices {
                let mine = marks.filter { mark in
                    let space = spaces.first { $0.id == mark.space?.uppercased() }
                    return keys.firstIndex(of: space.map(owner) ?? first) == at
                }
                if !mine.isEmpty { out[at].bookmarks = [.folder(name: "Bookmarks", expanded: false, mine.map(item))] }
            }
        }
        return (out, order)
    }

    private static func tab(_ row: Row) -> ImportedTab {
        ImportedTab(
            url: row.url, title: row.title.flatMap { $0.isEmpty ? nil : $0 }, name: row.name.flatMap { $0.isEmpty ? nil : $0 },
            home: row.home.flatMap { $0.isEmpty || $0 == row.url ? nil : $0 })
    }

    private final class Folder {
        let name: String
        let open: Bool
        var items: [Node] = []
        init(name: String?, open: Bool?) {
            self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? "Folder"
            self.open = open ?? false
        }
    }
    private enum Node {
        case tabs([ImportedTab], ids: [String])
        case folder(Folder)

        /// the row a run starts with, as an empty folder's `before` names it
        var head: String? {
            switch self {
            case .tabs(_, let ids): ids.first
            case .folder(let folder): folder.items.lazy.compactMap(\.head).first
            }
        }
        var item: ImportedItem {
            switch self {
            case .tabs(let tabs, _): tabs.count == 1 ? .tab(tabs[0]) : .split(tabs, .columns)
            case .folder(let folder): .folder(name: folder.name, expanded: folder.open, folder.items.map(\.item))
            }
        }
    }

    /// one space's rows: its pins, then its pinned and today's rows with their folders rebuilt from each row's path,
    /// every folder where its first row is, and its empty folders where Yab stands them
    private static func rows(_ shape: Shape, empties: [Empty]) -> (pins: [ImportedTab], pinned: [ImportedItem], today: [ImportedItem]) {
        var pins: [ImportedTab] = []
        let pinned = Folder(name: nil, open: nil), today = Folder(name: nil, open: nil)
        var folders: [String: Folder] = [:]
        func folder(_ id: String, _ name: String?, _ open: Bool?, in parent: Folder) -> Folder {
            if let made = folders[id] { return made }
            let made = Folder(name: name, open: open)
            folders[id] = made
            parent.items.append(.folder(made))
            return made
        }
        func place(_ path: [Step]?, _ own: Step?, in top: Folder) -> Folder {
            ((path ?? []) + [own].compactMap(\.self)).reduce(top) { folder($1.id, $1.name, $1.open, in: $0) }
        }
        let partner = Dictionary(
            (shape.pairs ?? []).filter { shape.tabs.indices.contains($0.first) && shape.tabs.indices.contains($0.second) }
                .map { ($0.second, $0.first) }, uniquingKeysWith: { first, _ in first })
        var paired: [Int: (folder: Folder, at: Int)] = [:]
        for (index, row) in shape.tabs.enumerated() where !row.url.isEmpty {
            if row.pin != nil {
                if !pins.contains(where: { $0.url == row.url }) { pins.append(tab(row)) }
                continue
            }
            let at = place(row.folderPath, row.folder.map { Step(id: $0, name: row.folderName, open: row.folderOpen) }, in: row.kept == true ? pinned : today)
            if let lead = partner[index], let side = paired[lead], side.folder === at,
                case .tabs(var tabs, var ids) = at.items[side.at], tabs.count == 1
            {
                tabs.append(tab(row))
                ids.append(row.id ?? "")
                at.items[side.at] = .tabs(tabs, ids: ids)
                continue
            }
            paired[index] = (at, at.items.count)
            at.items.append(.tabs([tab(row)], ids: [row.id ?? ""]))
        }
        for empty in empties {
            let top = empty.ordinaryToday == true ? today : pinned
            let parent = place(empty.path, nil, in: top)
            guard folders[empty.id] == nil else { continue }
            let made = Folder(name: empty.name, open: empty.open)
            folders[empty.id] = made
            let at = parent === top ? empty.before.flatMap { before in top.items.firstIndex { $0.head == before } } : nil
            parent.items.insert(.folder(made), at: at ?? parent.items.count)
        }
        return (pins, pinned.items.map(\.item), today.items.map(\.item))
    }

    /// Yab's own history.json, which covers both its engines; `last` is seconds since 2001; nil when it won't read
    static func history(_ file: URL) -> [ImportedVisit]? {
        struct Row: Decodable {
            let url: String
            let key: String?
            let title: String?
            let last: Double
            let count: Int?
        }
        var rows: [String: Row] = [:]
        if let data = try? Data(contentsOf: file) {
            guard let list = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
            for row in list where row.last > rows[row.key ?? row.url]?.last ?? -.infinity { rows[row.key ?? row.url] = row }
        }
        // visits since the last full write, one JSON list per line, newest last; a line cut short is passed over
        let journal = (try? Data(contentsOf: file.appendingPathExtension("journal"))) ?? Data()
        for line in journal.split(separator: 0x0A) {
            for row in (try? JSONDecoder().decode([Row].self, from: line)) ?? [] { rows[row.key ?? row.url] = row }
        }
        return rows.values.sorted { $0.last > $1.last }.prefix(Importers.historyLimit).map {
            ImportedVisit(
                url: $0.url, title: $0.title ?? "", lastVisited: Date(timeIntervalSinceReferenceDate: $0.last), visitCount: $0.count ?? 1)
        }
    }
}
