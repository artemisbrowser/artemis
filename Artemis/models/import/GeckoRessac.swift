// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import SQLite3

/// Ressac's own state (core/state/persistence.ts, core/history.ts) sits in `~/Ressac`, outside the Gecko root;
/// each login profile is a private container named `userContextIdInternal.webaios-<id>` (chrome/store/containers.ts).
nonisolated extension GeckoSession {
    /// shared/aura.ts
    private static let auras = [
        "aube": ["#FF9F7A", "#FF6F91", "#FFD36E"], "lagon": ["#4FD1C5", "#3B8BEB", "#B7F0D8"],
        "verger": ["#A3D977", "#2F9E6E", "#F2E27D"], "glacier": ["#9CC3FF", "#7FE0F0", "#E8D9FF"],
        "braise": ["#FF7A45", "#E8384F", "#FFB86B"],
    ]

    /// each login profile as the container holding its spaces; essentials are the default profile's favourites
    static func ressac(_ folder: URL, namespace: String, into layout: inout Layout) -> Bool {
        let path = folder.standardizedFileURL.path
        guard let library = path.range(of: "/Library/Application Support/") else { return false }
        let state = URL(fileURLWithPath: String(path[..<library.lowerBound])).appending(path: "Ressac")
        guard let data = try? Data(contentsOf: state.appending(path: "session.json")) else { return false }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], json["version"] as? Int == 3,
            let spaces = json["spaces"] as? [[String: Any]]
        else {
            layout.unreadable.append("spaces")
            return false
        }
        let visits = state.appending(path: "history.sqlite")
        let visited = SQLiteCopy.count(visits, "SELECT count(DISTINCT url) FROM visits WHERE user_visits > 0;")
        if visited > 0 { layout.history = (.ressac(visits), visited) }

        let prefix = "userContextIdInternal.webaios-"
        let identities = (try? Data(contentsOf: folder.appending(path: "containers.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["identities"] as? [[String: Any]] ?? []
        var contexts = ["default": 0]
        for identity in identities {
            guard let name = identity["name"] as? String, name.hasPrefix(prefix), let n = identity["userContextId"] as? Int, n > 0
            else { continue }
            contexts[String(name.dropFirst(prefix.count))] = n
        }
        func tab(_ fields: [String: Any]) -> ImportedTab? {
            guard let url = fields["url"] as? String, !url.isEmpty else { return nil }
            return ImportedTab(url: url, title: fields["title"] as? String)
        }
        let tabs = json["tabs"] as? [String: [String: Any]] ?? [:]
        let windows = json["windows"] as? [[String: Any]] ?? []
        layout.favourites[0, default: []] += (json["essentials"] as? [[String: Any]] ?? []).compactMap(tab)
        if spaces.contains(where: { flag($0["private"]) }) {
            layout.left.append("the hidden-from-agent setting on spaces (they come across as ordinary spaces)")
        }

        for space in spaces {
            guard let id = space["id"] as? String, let profile = space["profile"] as? String else { continue }
            // a login profile's container is made on its first page, so one never used has no jar to keep apart
            let n = contexts[profile] ?? 0
            if n > 0 {
                // shared/model.ts passportName
                let named: [String] = spaces.filter { $0["profile"] as? String == profile && !flag($0["private"]) }.compactMap { $0["name"] as? String }
                layout.containers[n] = Container(name: named.isEmpty ? space["name"] as? String ?? profile : named.joined(separator: ", "))
            }
            let pins = space["pinned"] as? [[String: Any]] ?? []
            var filed: Set<String> = []
            var pinned: [ImportedItem] = []
            for folder in space["folders"] as? [[String: Any]] ?? [] {
                guard let key = folder["id"] as? String else { continue }
                filed.insert(key)
                let inside: [ImportedItem] = pins.filter { $0["folder"] as? String == key }.compactMap(tab).map { .tab($0) }
                pinned.append(.folder(name: folder["name"] as? String ?? "", expanded: !flag(folder["collapsed"]), inside))
            }
            pinned += pins.filter { ($0["folder"] as? String).map(filed.contains) != true }.compactMap(tab).map { .tab($0) }
            // a tab linked to a favourite is that favourite open; the agent's tabs are its own
            let order: [String] = windows.flatMap { ($0["order"] as? [String: [String]])?[id] ?? [] }
            let open: [ImportedItem] = order.compactMap { tabs[$0] }.filter { (fields: [String: Any]) -> Bool in
                !(fields["link"] is [String: Any]) && !flag(fields["openedByAgent"]) && fields["profile"] as? String != "agent"
            }.compactMap(tab).map { .tab($0) }
            let icon = space["icon"] as? String
            layout.spaces[n, default: []].append(
                ImportedSpace(
                    id: Importers.stableID(namespace + "ressac/" + id), name: space["name"] as? String ?? "Ressac",
                    icon: icon?.isEmojiIcon == true ? icon : nil,
                    colors: (auras[space["aura"] as? String ?? ""] ?? auras["aube"] ?? []).compactMap { color($0) },
                    pinned: pinned, today: open))
        }
        return true
    }

    /// one visit per page across spaces; the agent's own visits stay out
    static func ressacHistory(_ file: URL) -> [ImportedVisit] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [ImportedVisit] = []
        SQLiteCopy.withDatabase(at: file) { db in
            SQLiteCopy.rows(db, "SELECT url, title, max(last_visit), sum(user_visits) FROM visits WHERE user_visits > 0 GROUP BY url;") { row in
                guard let url = SQLiteCopy.text(row, 0), let date = SQLiteCopy.text(row, 2).flatMap({ iso.date(from: $0) }) else { return }
                out.append(
                    ImportedVisit(url: url, title: SQLiteCopy.text(row, 1) ?? "", lastVisited: date, visitCount: Int(sqlite3_column_int64(row, 3))))
            }
        }
        return out
    }
}
