// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// CraSidebar's store shapes, Cra's starter container names and favourites rules, and Crack's profile and icon shapes are adapted from MIT code (Settings ▸ Acknowledgements)
import Foundation

/// Cra's own store beside its Chromium folder: sidebar.json (spaces over one tree of items), settings.json, archive.json;
/// Crack, forked from an earlier Cra, keeps the same files with favourites per profile and "Profile-<id>" folders
nonisolated enum CraSidebar {
    enum Flavour: String { case cra = "Cra", crack = "Crack" }

    struct Layout {
        var spaces: [ImportedSpace] = []
        var favourites: [ImportedTab] = []
        var archive: [ImportedArchive] = []
        var notImported: [String] = []
    }

    struct Read {
        /// by Chromium profile folder: "Default", "Profile <id>", and "Container <id>" for each container asked `apart`
        var layouts: [String: Layout] = [:]
        var order: [UUID] = []
        /// "Container <id>" → its name, for each container a tab or a space points at
        var containers: [String: String] = [:]
        /// "Container <id>" → its name, for every container Cra keeps; Crack's and Bay's profile folders → their names
        var names: [String: String] = [:]
        /// the profile folders Crack's sidebar.json or Bay's session.json owns, lowercased; nil when its profiles or spaces can't all be read
        var known: Set<String>?
        var unreadable: [String] = []
    }

    private struct Document: Decodable {
        var spaceOrder: [UUID]
        /// the one list every space shared before each space kept its own
        var favoritesContainerID: UUID?
        var spaces: [Importers.Lossy<Space>]
        var items: [Importers.Lossy<Item>]
        var profiles: [Importers.Lossy<Profile>]?
        var profileFavorites: [Importers.Lossy<ProfileList>]?
        var tabContainers: [Importers.Lossy<Profile>]?
    }
    private struct Space: Decodable {
        var id: UUID
        var title: String?
        var emoji: String?
        var symbol: String?
        var iconImage: String?
        var theme: Theme?
        var favoritesContainerID: UUID?
        var pinnedContainerID: UUID
        var todayContainerID: UUID
        var profileID: UUID?
        var standaloneWindowID: UUID?
        var defaultContainerID: UUID?
        var customIcon: Importers.Lossy<Icon>?
    }
    private struct Theme: Decodable {
        var colors: [String]?
        var noise: Double?
    }
    private struct Profile: Decodable {
        var id: UUID
        var name: String?
        var favoritesContainerID: UUID?
    }
    /// Crack's `SidebarCustomIcon`; its `icon` case names one of Arc's own pictures
    private struct Icon: Decodable {
        var emoji: Payload<String>?
        var symbol: Payload<String>?
        var icon: Payload<String>?
    }
    private struct Boosts: Decodable { var boosts: [Importers.Lossy<Present>] }
    private struct Shelved: Decodable { var space: Space }
    private struct ProfileList: Decodable {
        var profileID: UUID?
        var containerID: UUID
    }
    private struct Item: Decodable {
        var id: UUID
        var title: String?
        var children: [UUID]?
        var data: Kind
        var liveFolder: Present?
        var pluginFolder: Present?
    }
    /// Swift's own coding of `ItemData`: one key per case, an unlabelled payload under "_0"
    private struct Kind: Decodable {
        var tab: Payload<Tab>?
        var split: Payload<Split>?
    }
    private struct Payload<T: Decodable>: Decodable {
        var value: T
        enum CodingKeys: String, CodingKey { case value = "_0" }
    }
    private struct Tab: Decodable {
        var url: String
        var savedURL: String?
        var savedTitle: String?
        var containerID: UUID?
    }
    private struct Split: Decodable { var orientation: String? }
    private struct Present: Decodable {}
    private struct Archived: Decodable {
        var archivedAt: Date
        var sourceSpaceID: UUID?
        /// a Little Window's page, which has no space: its profile's id, or "default"
        var sourceProfile: String?
        var item: Item
    }
    private struct Settings: Decodable { var sharedFavorites: Bool? }

    /// the four Cra lists before its sidebar.json saves any
    private static let starters = ["Personal", "Work", "Banking", "Shopping"].enumerated().map { n, name in
        (UUID(uuidString: "C0A7A1E5-0000-4000-8000-00000000000\(n + 1)")!, name)
    }

    /// nil without a sidebar.json, empty `layouts` when it can't be read; `apart` names the container folders that
    /// come as profiles of their own, whose tabs leave their space's profile for them
    static func read(_ support: URL, _ flavour: Flavour = .cra, apart: Set<String> = [], bundleID: String) -> Read? {
        let chromium = support.appending(path: "Chromium")
        let file = support.appending(path: "sidebar.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let json = JSONDecoder()
        json.dateDecodingStrategy = .iso8601
        func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
            (try? Data(contentsOf: support.appending(path: name))).flatMap { try? json.decode(T.self, from: $0) }
        }
        guard let document = load("sidebar.json", as: Document.self) else { return Read(unreadable: ["spaces and open tabs"]) }

        var out = Read(), skipped: [(label: String, count: Int)] = []
        func rows<T>(_ list: [Importers.Lossy<T>]?, as label: String) -> [T] {
            let read = (list ?? []).compactMap(\.value), lost = (list?.count ?? 0) - read.count
            if lost > 0 {
                if let i = skipped.firstIndex(where: { $0.label == label }) { skipped[i].count += lost } else { skipped.append((label, lost)) }
            }
            return read
        }
        func named(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        let items = Dictionary(rows(document.items, as: "tabs").map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let profiles = rows(document.profiles, as: "profiles")
        let containers = Dictionary(
            (document.tabContainers.map { rows($0, as: "tab containers").map { ($0.id, $0.name ?? "Container") } } ?? starters),
            uniquingKeysWith: { first, _ in first })
        // Crack's Default profile has the nil UUID
        func base(_ profile: UUID?) -> String {
            profile.flatMap { id in
                let key = (flavour == .crack ? "Profile-" : "Profile ") + id.uuidString
                return id.uuidString != "00000000-0000-0000-0000-000000000000" && profiles.contains { $0.id == id }
                    && ChromiumImport.isProfile(chromium.appending(path: key)) ? key : nil
            } ?? "Default"
        }
        func folder(_ container: UUID?) -> String? {
            container.flatMap { containers[$0] == nil ? nil : "Container \($0.uuidString)" }
        }
        func owner(_ tab: Tab, _ base: String) -> String { folder(tab.containerID).flatMap { apart.contains($0) ? $0 : nil } ?? base }
        func note(_ text: String, on key: String) {
            if !out.layouts[key, default: Layout()].notImported.contains(text) { out.layouts[key, default: Layout()].notImported.append(text) }
        }
        func page(_ tab: Tab, _ item: Item, kept: Bool) -> ImportedTab? {
            guard !tab.url.isEmpty, tab.url != "about:blank" else { return nil }
            let home = named(tab.savedURL).flatMap { kept && $0 != tab.url ? $0 : nil }
            return ImportedTab(url: tab.url, title: named(tab.savedTitle), name: named(item.title), home: home)
        }
        // `kept`: pinned or a favourite, whose saved page is its home
        func node(_ id: UUID, for key: String, base: String, kept: Bool, path: Set<UUID> = []) -> ImportedItem? {
            guard !path.contains(id), let item = items[id] else { return nil }
            if let tab = item.data.tab?.value { return owner(tab, base) == key ? page(tab, item, kept: kept).map(ImportedItem.tab) : nil }
            let inside = (item.children ?? []).compactMap { items[$0] }
            if let split = item.data.split?.value {
                let panes = inside.compactMap { pane in pane.data.tab.flatMap { owner($0.value, base) == key ? page($0.value, pane, kept: kept) : nil } }
                return panes.count > 1 ? .split(panes, split.orientation == "vertical" ? .rows : .columns) : panes.first.map(ImportedItem.tab)
            }
            let children = inside.compactMap { node($0.id, for: key, base: base, kept: kept, path: path.union([id])) }
            if item.liveFolder != nil || item.pluginFolder != nil { note("live folders (their pages come as a plain folder)", on: base) }
            return children.isEmpty && key != base ? nil : .folder(name: named(item.title) ?? "Folder", expanded: false, children)
        }
        func tabs(_ item: ImportedItem) -> [ImportedTab] {
            switch item {
            case .tab(let tab): [tab]
            case .split(let panes, _): panes
            case .folder(_, _, let inside): inside.flatMap(tabs)
            }
        }
        func favourites(_ container: UUID?, base: String) {
            guard let container = container ?? document.favoritesContainerID else { return }
            for key in [base] + apart.sorted() {
                let made = (items[container]?.children ?? []).compactMap { node($0, for: key, base: base, kept: true) }.flatMap(tabs)
                for tab in made where !out.layouts[key, default: Layout()].favourites.contains(where: { $0.url == tab.url }) {
                    out.layouts[key, default: Layout()].favourites.append(tab)
                }
            }
        }

        var seen = Set<UUID>()
        let all = rows(document.spaces, as: "spaces")
        // Crack revives a profile a space points at even when its row is gone
        if flavour == .crack, document.profiles != nil, !skipped.contains(where: { ["profiles", "spaces"].contains($0.label) }) {
            out.known = Set((profiles.map(\.id) + all.compactMap(\.profileID)).map { "profile-" + $0.uuidString.lowercased() })
        }
        let spaces = (document.spaceOrder.compactMap { id in all.first { $0.id == id } } + all)
            .filter { $0.standaloneWindowID == nil && seen.insert($0.id).inserted }
        out.layouts["Default"] = Layout()
        for space in spaces {
            let home = base(space.profileID)
            if space.iconImage != nil || space.customIcon?.value?.icon != nil { note("spaces' picture icons", on: home) }
            for key in [home] + apart.sorted() {
                let pinned = (items[space.pinnedContainerID]?.children ?? []).compactMap { node($0, for: key, base: home, kept: true) }
                let today = (items[space.todayContainerID]?.children ?? []).compactMap { node($0, for: key, base: home, kept: false) }
                guard key == home || !(pinned.isEmpty && today.isEmpty) else { continue }
                let id = Importers.stableID("\(bundleID)/\(key)/space/\(space.id.uuidString)")
                out.layouts[key, default: Layout()].spaces.append(
                    ImportedSpace(
                        id: id, name: named(space.title) ?? "Space",
                        icon: named(space.customIcon?.value?.emoji?.value) ?? named(space.customIcon?.value?.symbol?.value) ?? named(space.emoji)
                            ?? named(space.symbol),
                        colors: Array((space.theme?.colors ?? []).compactMap { RGBA(hex: $0) }.prefix(3)), grain: space.theme?.noise ?? 0,
                        pinned: pinned, today: today))
                out.order.append(id)
            }
        }
        if all.contains(where: { $0.standaloneWindowID != nil }) { note("blank windows", on: "Default") }
        out.names = Dictionary(uniqueKeysWithValues: containers.map { ("Container \($0.key.uuidString)", $0.value) })
        let shelved = (load("archived-spaces.json", as: [Importers.Lossy<Shelved>].self) ?? []).compactMap { $0.value?.space }
        for space in shelved { note("archived spaces", on: base(space.profileID)) }
        if flavour == .crack {
            // a profile without its folder yet comes into Default, and leaves Default's name alone
            for profile in profiles {
                let key = base(profile.id)
                if let name = named(profile.name), key != "Default" || profile.id.uuidString == "00000000-0000-0000-0000-000000000000" {
                    out.names[key] = name
                }
            }
            if load("Boosts.json", as: Boosts.self)?.boosts.isEmpty == false { note("boosts", on: "Default") }
        }
        for id in items.values.compactMap({ $0.data.tab?.value.containerID }) + spaces.compactMap(\.defaultContainerID) {
            if let key = folder(id) { out.containers[key] = containers[id] }
        }

        let shared = rows(document.profileFavorites, as: "favourites")
        if flavour == .crack {
            for profile in profiles { favourites(profile.favoritesContainerID, base: base(profile.id)) }
            for space in spaces { favourites(space.favoritesContainerID, base: base(space.profileID)) }
        } else if load("settings.json", as: Settings.self)?.sharedFavorites == true, !shared.isEmpty {
            for list in shared { favourites(list.containerID, base: base(list.profileID)) }
        } else {
            for space in spaces { favourites(space.favoritesContainerID, base: base(space.profileID)) }
            for home in Set(spaces.map { base($0.profileID) }) {
                let sets = Set(spaces.filter { base($0.profileID) == home }.map { space in
                    Set(((space.favoritesContainerID ?? document.favoritesContainerID).flatMap { items[$0] }?.children ?? []).compactMap { items[$0]?.data.tab?.value.url })
                })
                if sets.count > 1 { note("each space's own favourites (they come as one set)", on: home) }
            }
        }

        let archived = load("archive.json", as: [Importers.Lossy<Archived>].self).map { rows($0, as: "archived tabs") } ?? []
        for entry in archived {
            guard let tab = entry.item.data.tab?.value, let made = page(tab, entry.item, kept: false) else { continue }
            let space = (all + shelved).first { $0.id == entry.sourceSpaceID }
            let key = owner(tab, base(space?.profileID ?? entry.sourceProfile.flatMap(UUID.init(uuidString:))))
            out.layouts[key, default: Layout()].archive.append(
                ImportedArchive(
                    url: made.url, title: made.title ?? "", name: made.name, archivedAt: entry.archivedAt,
                    spaceName: named(space?.title) ?? flavour.rawValue))
        }
        out.unreadable = skipped.map { "\($0.count) of its \($0.label)" }
        return out
    }
}
