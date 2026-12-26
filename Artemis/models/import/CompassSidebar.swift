// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// CompassSidebar's store shapes, colour palette and split, archive and favourites rules are adapted from BSD-3-Clause code (Settings ▸ Acknowledgements)
import Foundation

/// Compass's per-profile "Compass Sidebar.json": each space's Pinned, Today and archive, and the profile's favourites.
/// "Compass Rooms.json" and the "Compass Sync" folders are never read.
nonisolated enum CompassSidebar {
    private struct File: Decodable {
        var version: Int?
        var spaces: [Importers.Lossy<Space>]?
        var favorites: [Importers.Lossy<Node>]?
        var linkRules: [Importers.Lossy<Present>]?
    }

    private struct Space: Decodable {
        var id: String?
        var name: String?
        var color: String?
        var gradient: [String]?
        var grain: Double?
        var icon: Icon?
        var pinned: [Importers.Lossy<Node>]?
        var today: [Importers.Lossy<Node>]?
        var archive: [Importers.Lossy<Archived>]?
    }

    private struct Icon: Decodable {
        var emoji: String?
        var symbol: String?
    }

    private struct Node: Decodable {
        var type: String?
        var title: String?
        var url: String?
        var customTitle: String?
        /// a pinned tab's or favourite's own page
        var savedUrl: String?
        var collapsed: Bool?
        var layout: String?
        var live: Importers.Lossy<Present>?
        var children: [Importers.Lossy<Node>]?
    }

    private struct Archived: Decodable {
        var archivedAt: Stamp?
        var tabs: [Importers.Lossy<Node>]?
    }

    /// base::TimeToValue: microseconds since 1601 as a decimal string
    private struct Stamp: Decodable {
        var date: Date
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            let us = try (try? value.decode(String.self)).flatMap(Double.init) ?? value.decode(Double.self)
            date = Date(timeIntervalSince1970: us / 1_000_000 - 11_644_473_600)
        }
    }

    private struct Present: Decodable {}

    private struct Directory: Decodable {
        var order: [Importers.Lossy<String>]?
    }

    private static let palette = [
        "blue": "#3B82F6", "purple": "#8B5CF6", "pink": "#EC4899", "red": "#EF4444", "orange": "#F97316", "yellow": "#EAB308",
        "green": "#22C55E",
    ]
    private static let store = "Compass Sidebar.json"

    private enum Loaded {
        case missing, unreadable
        case read(File, [Importers.Lossy<Space>])
    }

    /// a version 1 file is itself the one space
    private static func load(_ folder: URL) -> Loaded {
        guard let data = try? Data(contentsOf: folder.appending(path: store)) else { return .missing }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let file = try? decoder.decode(File.self, from: data) else { return .unreadable }
        switch file.version {
        case 1: return .read(file, [Importers.Lossy(try? decoder.decode(Space.self, from: data))])
        case 2: return .read(file, file.spaces ?? [])
        default: return .unreadable
        }
    }

    /// a missing or repeated id is a fresh space to Compass
    private static func keys(_ spaces: [Space]) -> [String] {
        var seen = Set<String>()
        return spaces.enumerated().map { i, space in
            let id = space.id?.lowercased() ?? ""
            return !id.isEmpty && seen.insert(id).inserted ? id : "#\(i)"
        }
    }

    private static func colour(_ text: String) -> RGBA? { text == "grey" ? nil : RGBA(hex: palette[text] ?? text) }

    /// nil without the profile's sidebar file, or with one holding no space, which Compass starts over from
    static func read(_ folder: URL, key profile: String, bundleID: String) -> CraSidebar.Read? {
        let file: File, saved: [Importers.Lossy<Space>]
        switch load(folder) {
        case .missing: return nil
        case .unreadable: return CraSidebar.Read(unreadable: ["spaces and open tabs"])
        case .read(let f, let s): (file, saved) = (f, s)
        }
        var out = CraSidebar.Read(), layout = CraSidebar.Layout(), skipped: [(label: String, count: Int)] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value), lost = (list?.count ?? 0) - read.count
            if lost > 0 {
                if let i = skipped.firstIndex(where: { $0.label == label }) { skipped[i].count += lost } else { skipped.append((label, lost)) }
            }
            return read
        }
        func named(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        func note(_ text: String) { if !layout.notImported.contains(text) { layout.notImported.append(text) } }
        func page(_ node: Node) -> ImportedTab? {
            guard let url = node.url, ["http", "https"].contains(URL(string: url)?.scheme?.lowercased()) else { return nil }
            return ImportedTab(url: url, title: named(node.title), name: named(node.customTitle), home: named(node.savedUrl).flatMap { $0 == url ? nil : $0 })
        }
        // a split holds its first four tabs, one pane is a plain tab; a folder can't sit in a split
        func item(_ node: Node) -> ImportedItem? {
            switch node.type {
            case "tab":
                return page(node).map(ImportedItem.tab)
            case "folder":
                guard node.live == nil else {
                    note("live folders")
                    return nil
                }
                return .folder(name: node.title ?? "", expanded: node.collapsed != true, rows(node.children, as: "tabs").compactMap(item))
            case "split":
                let panes = rows(node.children, as: "tabs").filter { $0.type == "tab" }.prefix(4).compactMap(page)
                return panes.count > 1 ? .split(panes, node.layout == "stacked" ? .rows : .columns) : panes.first.map(ImportedItem.tab)
            default:
                return nil
            }
        }

        let read = rows(saved, as: "spaces")
        guard !read.isEmpty else { return saved.isEmpty ? nil : CraSidebar.Read(unreadable: ["spaces and open tabs"]) }
        for (space, key) in ranked(read, keys(read), ranks(folder.deletingLastPathComponent())) {
            let id = Importers.stableID("\(bundleID)/\(profile)/space/\(key)")
            let name = named(space.name) ?? "Space"
            if space.icon?.emoji == nil, space.icon?.symbol != nil { note("spaces' icons from Compass's own set") }
            // the gradient goes on from the colour, none after grey, three in all
            let first = space.color.flatMap(colour), colours = first.map { [$0] + (space.gradient ?? []).compactMap(colour) } ?? []
            layout.spaces.append(
                ImportedSpace(
                    id: id, name: name, icon: named(space.icon?.emoji),
                    colors: Array(colours.prefix(3)), grain: min(max(space.grain ?? 0, 0), 1),
                    pinned: rows(space.pinned, as: "tabs").compactMap(item), today: rows(space.today, as: "tabs").compactMap(item)))
            out.order.append(id)
            for entry in rows(space.archive, as: "archived tabs") {
                for tab in rows(entry.tabs, as: "archived tabs").filter({ $0.url != nil }).prefix(4) {
                    guard let made = page(tab) else { continue }
                    layout.archive.append(
                        ImportedArchive(
                            url: made.url, title: tab.title ?? "", archivedAt: entry.archivedAt?.date ?? Date(timeIntervalSince1970: 0), spaceName: name))
                }
            }
        }
        layout.favourites = rows(file.favorites, as: "tabs").filter { $0.type == "tab" }.compactMap(page)
        if file.linkRules?.isEmpty == false { note("sites set to open in a space") }
        out.layouts[profile] = layout
        out.unreadable = skipped.map { "\($0.count) of its \($0.label)" }
        return out
    }

    /// each space id's place in the switcher, from "Compass Spaces.json"
    private static func ranks(_ root: URL) -> [String: Int] {
        let listed = (try? Data(contentsOf: root.appending(path: "Compass Spaces.json")))
            .flatMap { try? JSONDecoder().decode(Directory.self, from: $0) }?.order?.compactMap(\.value) ?? []
        return Dictionary(listed.enumerated().map { ($1.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// in the switcher's order, the rest after in file order
    private static func ranked<T>(_ items: [T], _ keys: [String], _ rank: [String: Int]) -> [(item: T, key: String)] {
        zip(items, keys).enumerated().sorted { (rank[$0.element.1] ?? .max, $0.offset) < (rank[$1.element.1] ?? .max, $1.offset) }
            .map { (item: $0.element.0, key: $0.element.1) }
    }

    /// every profile's spaces in the switcher's order, the rest after in profile order
    static func order(_ root: URL, profiles: [String], bundleID: String) -> [UUID] {
        let rank = ranks(root)
        let found = profiles.flatMap { profile -> [(String, String)] in
            guard case .read(_, let saved) = load(root.appending(path: profile)) else { return [] }
            return keys(saved.compactMap(\.value)).map { (profile, $0) }
        }
        return ranked(found, found.map(\.1), rank).map { Importers.stableID("\(bundleID)/\($0.item.0)/space/\($0.key)") }
    }
}
