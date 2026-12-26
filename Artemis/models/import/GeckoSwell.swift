// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import SQLite3

/// Swell's sidebar (core/core-store/src/store.rs): `swell/sidebar.db` holds identities, spaces and a node tree whose
/// `kind` and space `icon` are serde JSON; an identity is a Gecko user context, so its cookies sit in that container.
nonisolated extension GeckoSession {
    /// each identity as a container holding its spaces and favourites; false when there is no sidebar
    static func swell(_ folder: URL, namespace: String, into layout: inout Layout) -> Bool {
        let file = folder.appending(path: "swell/sidebar.db")
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        typealias Node = (id: String, kind: [String: Any])
        let read = SQLiteCopy.withDatabase(at: file) { db in
            var contexts: [String: (n: Int, name: String)] = [:]
            SQLiteCopy.rows(db, "SELECT id, name, gecko_user_context_id FROM identities;") { row in
                guard let id = SQLiteCopy.text(row, 0) else { return }
                contexts[id] = (Int(sqlite3_column_int64(row, 2)), SQLiteCopy.text(row, 1) ?? "")
            }
            let tint = SQLiteCopy.column("tint", SQLiteCopy.columns(db, "spaces"))
            var spaces: [[String?]] = []
            SQLiteCopy.rows(db, "SELECT id, title, icon, identity_id, pinned_root, today_root, \(tint) FROM spaces ORDER BY position;") {
                row in spaces.append((0..<7).map { SQLiteCopy.text(row, $0) })
            }
            var kids: [String: [Node]] = [:]
            var favourites: [String: String] = [:]
            SQLiteCopy.rows(db, "SELECT id, parent_id, kind FROM nodes ORDER BY position, id;") { row in
                guard let id = SQLiteCopy.text(row, 0),
                    let kind = SQLiteCopy.text(row, 2).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
                else { return }
                if let parent = SQLiteCopy.text(row, 1) { kids[parent, default: []].append((id, kind)) }
                if let identity = ((kind["Root"] as? [String: Any])?["Favorites"]) as? String { favourites[identity] = id }
            }
            return (contexts, spaces, kids, favourites)
        }
        guard let (contexts, spaces, kids, favourites) = read else {
            layout.unreadable.append("spaces")
            return false
        }

        // bounded, since a corrupt parent chain can cycle
        func items(_ parent: String?, depth: Int = 0) -> [ImportedItem] {
            guard depth < 32, let parent else { return [] }
            return (kids[parent] ?? []).compactMap { node in
                if let tab = node.kind["Tab"] as? [String: Any], let url = tab["url"] as? String, !url.isEmpty {
                    return .tab(ImportedTab(url: url, title: tab["title"] as? String, name: tab["custom_title"] as? String))
                }
                guard let folder = node.kind["Folder"] as? [String: Any] else { return nil }
                return .folder(
                    name: folder["title"] as? String ?? "", expanded: folder["collapsed"] as? Bool != true,
                    items(node.id, depth: depth + 1))
            }
        }
        func tabs(_ items: [ImportedItem]) -> [ImportedTab] {
            items.flatMap { item -> [ImportedTab] in
                switch item {
                case .tab(let tab): [tab]
                case .folder(_, _, let inside): tabs(inside)
                case .split(let tabs, _): tabs
                }
            }
        }

        for (id, context) in contexts {
            if context.n > 0 { layout.containers[context.n] = Container(name: context.name) }
            layout.favourites[context.n, default: []] += tabs(items(favourites[id]))
        }
        for space in spaces {
            guard let id = space[0], let context = space[3].flatMap({ contexts[$0] }) else { continue }
            let icon = space[2].flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
            layout.spaces[context.n, default: []].append(
                ImportedSpace(
                    id: Importers.stableID(namespace + "swell/" + id), name: space[1] ?? "Swell",
                    icon: icon?["Emoji"] as? String, colors: color(space[6]).map { [$0] } ?? [],
                    pinned: items(space[4]), today: items(space[5])))
        }
        return !contexts.isEmpty
    }
}
