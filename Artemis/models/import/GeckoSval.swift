// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation

/// Sval's sealed documents (engine/src/crypto.rs): `svl\x01`, a 12-byte nonce, then AES-256-GCM under
/// HKDF-SHA256(sval-local-key, "sval seal v1"); the associated data is the header and the path under the profile.
nonisolated extension GeckoSession {
    /// workspaces with their pins, favourites, archive and Favorites; false when they can't be opened
    static func sval(_ folder: URL, namespace: String, into layout: inout Layout) -> Bool {
        guard let raw = try? Data(contentsOf: folder.appending(path: "sval-local-key")), raw.count == 32 else {
            layout.unreadable.append("workspaces")
            return false
        }
        let root = SymmetricKey(data: raw)
        let seal = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, info: Data("sval seal v1".utf8), outputByteCount: 32)
        let naming = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, info: Data("sval name v1".utf8), outputByteCount: 32)
        let identity = (try? Data(contentsOf: folder.appending(path: "sval-identity.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let device = identity?["deviceId"] as? String ?? ""
        let header = Data("svl\u{1}".utf8)

        /// this device's copy of the document `name`; nil when it can't be opened, empty when it was never written
        func nodes(_ name: String) -> [String: [String: Any]]? {
            let dir = HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: naming).map { String(format: "%02x", $0) }.joined()
            let path = "sval/ws/\(dir)/\(device).json"
            guard let sealed = try? Data(contentsOf: folder.appending(path: path)) else { return [:] }
            guard sealed.prefix(4) == header, let box = try? AES.GCM.SealedBox(combined: sealed.dropFirst(4)),
                let plain = try? AES.GCM.open(box, using: seal, authenticating: header + Data(path.utf8)),
                let json = try? JSONSerialization.jsonObject(with: plain) as? [String: Any]
            else { return nil }
            return json["nodes"] as? [String: [String: Any]] ?? [:]
        }
        func field(_ node: [String: Any], _ group: String, _ key: String) -> Any? { (node[group] as? [String: Any])?[key] }
        func text(_ node: [String: Any], _ key: String) -> String? {
            (field(node, "content", key) as? String).flatMap { $0.isEmpty ? nil : $0 }
        }

        guard let tree = nodes("workspaces"), let marks = nodes("favorites") else {
            layout.unreadable.append("workspaces")
            return false
        }
        func children(_ all: [String: [String: Any]]) -> [String: [(id: String, node: [String: Any])]] {
            var out: [String: [(id: String, node: [String: Any])]] = [:]
            for (id, node) in all {
                out[field(node, "placement", "parent") as? String ?? "", default: []].append((id, node))
            }
            // fractional indices as lowercase hex compare as strings
            return out.mapValues { $0.sorted { (field($0.node, "placement", "order") as? String ?? "", $0.id) < (field($1.node, "placement", "order") as? String ?? "", $1.id) } }
        }
        func tab(_ node: [String: Any]) -> ImportedTab? {
            text(node, "url").map { ImportedTab(url: $0, title: text(node, "name")) }
        }
        typealias Kids = [String: [(id: String, node: [String: Any])]]
        // bounded, since a corrupt parent chain can cycle
        func item(_ id: String, _ node: [String: Any], in kids: Kids, depth: Int = 0) -> ImportedItem? {
            guard depth < 32 else { return nil }
            switch node["kind"] as? String {
            case "tab", "favorite": return tab(node).map(ImportedItem.tab)
            case "group", "folder":
                return .folder(name: text(node, "name") ?? "", expanded: false, items(id, in: kids, depth: depth + 1))
            case "split": return .split((kids[id] ?? []).compactMap { tab($0.node) }, .columns)
            default: return nil
            }
        }
        func items(_ parent: String, in kids: Kids, depth: Int = 0) -> [ImportedItem] {
            (kids[parent] ?? []).compactMap { item($0.id, $0.node, in: kids, depth: depth) }
        }
        func flat(_ item: ImportedItem) -> [ImportedTab] {
            switch item {
            case .tab(let tab): [tab]
            case .folder(_, _, let inside): inside.flatMap(flat)
            case .split(let panes, _): panes
            }
        }

        let marked = children(marks)
        let roots = Dictionary(
            marked[""]?.compactMap { entry in text(entry.node, "guid").map { ($0, entry.id) } } ?? [], uniquingKeysWith: { a, _ in a })
        var scoped: [String: [ImportedItem]] = [:]
        for (id, node) in roots["pins________"].flatMap({ marked[$0] }) ?? [] {
            guard let pin = item(id, node, in: marked) else { continue }
            let scope = field(node, "lifecycle", "pin_scope") as? [String] ?? []
            if scope.isEmpty {
                layout.favourites[0, default: []] += flat(pin)
            }
            for workspace in scope { scoped[workspace, default: []].append(pin) }
        }
        let kids = children(tree)
        for (id, node) in kids[""] ?? [] where node["kind"] as? String == "workspace" {
            layout.spaces[0, default: []].append(
                ImportedSpace(
                    id: Importers.stableID(namespace + id), name: text(node, "name") ?? "Workspace",
                    icon: text(node, "icon") ?? field(node, "appearance", "emoji") as? String,
                    pinned: scoped[id] ?? [], today: items(id, in: kids)))
        }
        // SvalArchive.sys.mjs: an idle tab Sval put away, until it is restored
        for node in (nodes("archive") ?? [:]).values where node["kind"] as? String == "archived" {
            guard field(node, "lifecycle", "restored") as? Bool != true, let url = text(node, "url"),
                let archived = field(node, "content", "archived") as? [String: Any], let at = archived["closed_at"] as? Double
            else { continue }
            layout.archive.append(
                ImportedArchive(
                    url: url, title: text(node, "name") ?? url, archivedAt: Date(timeIntervalSince1970: at / 1000),
                    spaceName: archived["workspace_name"] as? String ?? ""))
        }
        layout.bookmarks = [("toolbar_____", "Favorites"), ("menu________", "Favorites Menu"), ("unfiled_____", "Other Favorites")]
            .compactMap { guid, name in
                let inside = roots[guid].map { items($0, in: marked) } ?? []
                return inside.isEmpty ? nil : .folder(name: name, expanded: false, inside)
            }
        return true
    }
}
