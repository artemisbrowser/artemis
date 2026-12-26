// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// everything that makes up "your browser as you left it": the profiles (with
/// their favourites), the spaces (with their tabs, splits and appearance), and
/// which space was showing.
nonisolated struct BrowsingSession: Codable {
    /// bumped only for changes older builds can't read; decoding stays tolerant
    var version = 1
    var profiles: [ProfileData] = []
    var spaces: [SpaceData] = []
    /// the default profile's favourites by their homes, kept at the top level for older builds
    var essentialURLs: [String] = []
    var selectedSpaceID: UUID?
    /// false in a file from a build that kept typed names by url: it drops this key
    /// with the names on the records, so `TabNameStore` hands its names over again
    var namesOnTabs = true
    /// false in a file from a build that missed where pinned pages land: a pinned row with
    /// no landing there is at home, wherever it is
    var landingsKnown = true
    /// spaces, tabs, favourites and profile ids in the file that failed to decode; never written
    var droppedRecords = 0

    private enum CodingKeys: String, CodingKey {
        case version, profiles, spaces, essentialURLs, selectedSpaceID, namesOnTabs, landingsKnown
    }

    init(
        profiles: [ProfileData] = [], spaces: [SpaceData] = [], essentialURLs: [String] = [],
        selectedSpaceID: UUID? = nil
    ) {
        self.profiles = profiles
        self.spaces = spaces
        self.essentialURLs = essentialURLs
        self.selectedSpaceID = selectedSpaceID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        profiles = try c.decodeIfPresent([ProfileData].self, forKey: .profiles) ?? []
        let unnamed = profiles.filter(\.hasLostID).count
        let stored = try c.decodeIfPresent([Lossy<SpaceData>].self, forKey: .spaces) ?? []
        spaces = stored.compactMap(\.value)
        droppedRecords = stored.count - spaces.count + unnamed
            + spaces.reduce(0) { $0 + $1.droppedTabs } + profiles.reduce(0) { $0 + $1.droppedFavourites }
        if unnamed > 0 { reclaimProfiles() }
        essentialURLs = (try? c.decodeIfPresent([String].self, forKey: .essentialURLs)) ?? []
        selectedSpaceID = try? c.decodeIfPresent(UUID.self, forKey: .selectedSpaceID)
        namesOnTabs = try c.decodeIfPresent(Bool.self, forKey: .namesOnTabs) ?? false
        if try c.decodeIfPresent(Bool.self, forKey: .landingsKnown) != true {
            for s in spaces.indices {
                for t in spaces[s].tabs.indices where spaces[s].tabs[t].isPinned && spaces[s].tabs[t].landing == nil {
                    spaces[s].tabs[t].landing = spaces[s].tabs[t].url
                }
            }
        }
        migrateToProfiles()
    }

    /// an id only spaces still name is a profile whose own id was lost: a lone one takes it back, else each
    /// gets a bare profile, so no space moves to another's logins
    private mutating func reclaimProfiles() {
        let known = Set(profiles.map(\.id))
        let orphaned = Set(spaces.compactMap(\.profileID) + [Profile.defaultID]).subtracting(known)
        let unnamed = profiles.indices.filter { profiles[$0].hasLostID }
        if let id = orphaned.first, orphaned.count == 1, unnamed.count == 1 {
            profiles[unnamed[0]].id = id
            return
        }
        for id in orphaned {
            profiles.append(id == Profile.defaultID ? .makeDefault() : ProfileData(id: id, name: "Profile", icon: "person.crop.circle"))
        }
    }

    /// a file from before profiles: the favourites become the default profile's,
    /// and each isolated or burner space becomes a profile of its own, so no
    /// space starts sharing logins it never shared
    mutating func migrateToProfiles() {
        if !profiles.contains(where: { $0.id == Profile.defaultID }) {
            profiles.insert(.makeDefault(favourites: essentialURLs.map { TabRecord(url: $0, pinnedURL: $0) }), at: 0)
        }
        for i in spaces.indices where spaces[i].profileID == nil {
            guard let jar = spaces[i].legacyIsolatedJar else {
                spaces[i].profileID = Profile.defaultID
                continue
            }
            if !profiles.contains(where: { $0.id == jar }) {
                profiles.append(ProfileData(id: jar, name: spaces[i].name, icon: spaces[i].icon))
            }
            spaces[i].profileID = jar
        }
        let known = Set(profiles.map(\.id))
        for i in spaces.indices where !known.contains(spaces[i].profileID ?? Profile.defaultID) {
            spaces[i].profileID = Profile.defaultID
        }
    }
}

/// one persisted tab. `id` is stable across relaunches, so a session blob or a
/// Shortcuts entity can name the same tab after a restart.
nonisolated struct TabRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var url: String
    /// pinned tabs and favourites only: the home the tab returns to, which it can
    /// navigate away from without losing it
    var pinnedURL: String?
    /// where the home page moved itself on loading, which reads as home too
    var landing: String?
    var isPinned: Bool
    /// drives the auto-archive clock
    var lastAccessed: Date
    var keepsLoaded = false
    /// the name you gave the tab
    var name: String?
    /// the page's title as last saved, shown until the tab loads
    var title: String?

    init(
        id: UUID = UUID(), url: String, pinnedURL: String? = nil, landing: String? = nil, isPinned: Bool = false,
        lastAccessed: Date = Date(), keepsLoaded: Bool = false, name: String? = nil, title: String? = nil
    ) {
        self.id = id
        self.url = url
        self.pinnedURL = pinnedURL
        self.landing = landing
        self.isPinned = isPinned
        self.lastAccessed = lastAccessed
        self.keepsLoaded = keepsLoaded
        self.name = name
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        url = try c.decode(String.self, forKey: .url)
        pinnedURL = try c.decodeIfPresent(String.self, forKey: .pinnedURL)
        landing = try? c.decodeIfPresent(String.self, forKey: .landing)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        lastAccessed = try c.decodeIfPresent(Date.self, forKey: .lastAccessed) ?? Date()
        keepsLoaded = try c.decodeIfPresent(Bool.self, forKey: .keepsLoaded) ?? false
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, pinnedURL, landing, isPinned, lastAccessed, keepsLoaded, name, title
    }
}

/// one persisted sidebar entry. every field decodes on its own terms and an
/// unknown `kind` is skipped, so a malformed tree costs the folders rather than
/// the session it sits in
nonisolated struct EntryData: Codable {
    var kind: String
    var id: UUID
    var name: String?
    var expanded: Bool?
    var children: [EntryData]?
    /// a live folder's source and items; a build that skips the key, or can't read it, has a plain folder
    var live: LiveFolderData?

    init(
        kind: String, id: UUID, name: String? = nil, expanded: Bool? = nil, children: [EntryData]? = nil,
        live: LiveFolderData? = nil
    ) {
        self.kind = kind
        self.id = id
        self.name = name
        self.expanded = expanded
        self.children = children
        self.live = live
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name)
        expanded = try c.decodeIfPresent(Bool.self, forKey: .expanded)
        children = try c.decodeIfPresent([EntryData].self, forKey: .children)
        live = try? c.decodeIfPresent(LiveFolderData.self, forKey: .live)
    }

    private enum CodingKeys: String, CodingKey { case kind, id, name, expanded, children, live }
}

/// a live folder as the session stores it. `sources` are `LiveSource` values, each
/// as its own JSON text; `items` name the folder's tabs that stand for a source's rows
nonisolated struct LiveFolderData: Codable, Equatable {
    var sources: [String]
    var items: [LiveItemData]
    var dismissed: [String]
    var fetched: Date?
}

// in an extension so the memberwise init survives; only `sources` is required
nonisolated extension LiveFolderData {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sources = try c.decode([String].self, forKey: .sources)
        items = (try? c.decode([Lossy<LiveItemData>].self, forKey: .items))?.compactMap(\.value) ?? []
        dismissed = (try? c.decode([String].self, forKey: .dismissed)) ?? []
        fetched = try? c.decodeIfPresent(Date.self, forKey: .fetched)
    }
}

/// one tab a live folder made for a row: the row as it came, and what the user did with it
nonisolated struct LiveItemData: Codable, Equatable {
    var tab: UUID
    var id: String
    var link: URL
    var title: String
    var unread: Bool
    var opened: Bool
}

/// codable snapshot of a space (urls only — web views are rebuilt lazily)
nonisolated struct SpaceData: Codable {
    var id: UUID
    var name: String
    var icon: String
    var appearance: SpaceAppearance
    /// absent in files written before profiles; `BrowsingSession` migrates those
    var profileID: UUID?
    /// a pre-profile file's own cookie jar, read only so migration can turn it
    /// into a profile: an isolated space keeps its logins, a burner gets an empty jar
    var legacyIsolatedJar: UUID?
    var splitGroups: [SplitGroupData]

    /// v2: the tabs in [pinned…, today…] order. the v1 parallel arrays are still
    /// written from this for older builds, and read when this is absent
    var tabs: [TabRecord]
    /// v2: replaces v1's `selectedIndex`
    var selectedTabID: UUID?
    /// the favourite the space showed over its own tab; absent → its own tab
    var selectedEssentialID: UUID?
    /// v3: the sidebar tree. absent → a flat list, rebuilt from `tabs`. an empty
    /// folder persists here; a split below two panes does not
    var pinnedEntries: [EntryData]
    var todayEntries: [EntryData]
    var requiresUnlock: Bool
    var pinnedCollapsed: Bool
    /// tabs in the file that failed to decode; never written
    var droppedTabs = 0

    init(
        id: UUID, name: String, icon: String, appearance: SpaceAppearance,
        profileID: UUID? = nil,
        splitGroups: [SplitGroupData] = [], tabs: [TabRecord] = [], selectedTabID: UUID? = nil,
        selectedEssentialID: UUID? = nil, pinnedEntries: [EntryData] = [], todayEntries: [EntryData] = [],
        requiresUnlock: Bool = false, pinnedCollapsed: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.appearance = appearance
        self.profileID = profileID
        self.splitGroups = splitGroups
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.selectedEssentialID = selectedEssentialID
        self.pinnedEntries = pinnedEntries
        self.todayEntries = todayEntries
        self.requiresUnlock = requiresUnlock
        self.pinnedCollapsed = pinnedCollapsed
    }

    // every field is optional or has a fallback, including the legacy `themeIndex`
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "circle.fill"
        if let appearance = try? c.decodeIfPresent(SpaceAppearance.self, forKey: .appearance) {
            self.appearance = appearance
        } else {
            let legacy = try c.decodeIfPresent(Int.self, forKey: .themeIndex) ?? 0
            appearance = SpacePreset.appearance(forLegacyIndex: legacy)
        }
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        switch try c.decodeIfPresent(String.self, forKey: .containerMode) {
        case "isolated": legacyIsolatedJar = try c.decodeIfPresent(UUID.self, forKey: .containerID)
        case "ephemeral": legacyIsolatedJar = UUID()
        default: break
        }
        splitGroups = (try? c.decodeIfPresent([SplitGroupData].self, forKey: .splitGroups)) ?? []
        pinnedEntries = (try? c.decode([EntryData].self, forKey: .pinnedEntries)) ?? []
        todayEntries = (try? c.decode([EntryData].self, forKey: .todayEntries)) ?? []
        requiresUnlock = try c.decodeIfPresent(Bool.self, forKey: .requiresUnlock) ?? false
        pinnedCollapsed = try c.decodeIfPresent(Bool.self, forKey: .pinnedCollapsed) ?? false
        selectedEssentialID = try c.decodeIfPresent(UUID.self, forKey: .selectedEssentialID)

        if let records = try c.decodeIfPresent([Lossy<TabRecord>].self, forKey: .tabs) {
            tabs = records.compactMap(\.value)
            droppedTabs = records.count - tabs.count
            selectedTabID = try c.decodeIfPresent(UUID.self, forKey: .selectedTabID)
        } else {
            // a v1 file: build records from the parallel arrays, minting the ids
            // this format never had. Order is [pinned…, today…], the same order
            // `selectedIndex` and the split pane indices are relative to
            let pinnedURLs = try c.decodeIfPresent([String].self, forKey: .pinnedURLs) ?? []
            let pinnedAnchorURLs =
                try c.decodeIfPresent([String].self, forKey: .pinnedAnchorURLs) ?? []
            let todayURLs = try c.decodeIfPresent([String].self, forKey: .todayURLs) ?? []
            let todayLastAccessed =
                try c.decodeIfPresent([Date].self, forKey: .todayLastAccessed) ?? []
            let selectedIndex = try c.decodeIfPresent(Int.self, forKey: .selectedIndex) ?? 0
            tabs =
                pinnedURLs.enumerated().map { i, url in
                    TabRecord(
                        url: url,
                        pinnedURL: pinnedAnchorURLs.indices.contains(i)
                            ? pinnedAnchorURLs[i] : url,
                        isPinned: true)
                }
                + todayURLs.enumerated().map { i, url in
                    TabRecord(
                        url: url,
                        lastAccessed: todayLastAccessed.indices.contains(i)
                            ? todayLastAccessed[i] : Date())
                }
            selectedTabID = tabs.indices.contains(selectedIndex) ? tabs[selectedIndex].id : nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(icon, forKey: .icon)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(tabs, forKey: .tabs)
        try c.encodeIfPresent(selectedTabID, forKey: .selectedTabID)
        try c.encodeIfPresent(selectedEssentialID, forKey: .selectedEssentialID)
        // the v1 mirror, derived from `tabs`
        let pinned = tabs.filter(\.isPinned)
        let today = tabs.filter { !$0.isPinned }
        try c.encode(pinned.map(\.url), forKey: .pinnedURLs)
        try c.encode(pinned.map { $0.pinnedURL ?? $0.url }, forKey: .pinnedAnchorURLs)
        try c.encode(today.map(\.url), forKey: .todayURLs)
        try c.encode(today.map(\.lastAccessed), forKey: .todayLastAccessed)
        try c.encode(
            selectedTabID.flatMap { id in tabs.firstIndex { $0.id == id } } ?? 0,
            forKey: .selectedIndex)
        try c.encodeIfPresent(profileID, forKey: .profileID)
        // an older build reads a profile as the isolated container of the same id
        if let profileID, profileID != Profile.defaultID {
            try c.encode("isolated", forKey: .containerMode)
            try c.encode(profileID, forKey: .containerID)
        }
        try c.encode(splitGroups, forKey: .splitGroups)
        try c.encode(pinnedEntries, forKey: .pinnedEntries)
        try c.encode(todayEntries, forKey: .todayEntries)
        if requiresUnlock { try c.encode(true, forKey: .requiresUnlock) }
        if pinnedCollapsed { try c.encode(true, forKey: .pinnedCollapsed) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, appearance, themeIndex
        case pinnedURLs, pinnedAnchorURLs, todayURLs, todayLastAccessed, selectedIndex
        case profileID, containerMode, containerID, splitGroups
        case tabs, selectedTabID, selectedEssentialID
        case pinnedEntries, todayEntries, requiresUnlock, pinnedCollapsed
    }
}

/// a profile as the session file stores it
nonisolated struct ProfileData: Codable {
    var id: UUID
    var name: String
    var icon: String
    /// the favourites grid in order, each `pinnedURL` its home. `essentialURLs` (the homes)
    /// and `essentialNames` are written from it for older builds, and read when it is absent
    var favourites: [TabRecord] = []
    /// absent until set, and for the default profile, whose choices live in the app-wide keys
    var searchEngine: String?
    var searchSuggestions: Bool?
    var archiveAfterHours: Double?
    /// favourites in the file that failed to decode; never written
    var droppedFavourites = 0
    /// its id failed to decode, and `id` is a new one; never written
    var hasLostID = false

    static func makeDefault(favourites: [TabRecord] = []) -> ProfileData {
        ProfileData(id: Profile.defaultID, name: "Default", icon: "person.crop.circle.fill", favourites: favourites)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, favourites, essentialURLs, essentialNames
        case searchEngine, searchSuggestions, archiveAfterHours
    }
}

// in an extension so the memberwise init survives. every field has a fallback, and `BrowsingSession`
// settles a lost `id`: a profile is never dropped while its spaces and jar remain
nonisolated extension ProfileData {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try? c.decode(UUID.self, forKey: .id)
        id = saved ?? UUID()
        hasLostID = saved == nil
        name = (try? c.decode(String.self, forKey: .name)) ?? "Profile"
        icon = (try? c.decode(String.self, forKey: .icon)) ?? "person.crop.circle"
        if let records = try? c.decode([Lossy<TabRecord>].self, forKey: .favourites) {
            favourites = records.compactMap(\.value)
            droppedFavourites = records.count - favourites.count
        } else {
            // an older build's file: its favourites never had ids, and their page is their home
            let urls = (try? c.decode([String].self, forKey: .essentialURLs)) ?? []
            let names = (try? c.decode([String?].self, forKey: .essentialNames)) ?? []
            favourites = urls.enumerated().map { i, url in
                TabRecord(url: url, pinnedURL: url, name: names.indices.contains(i) ? names[i] : nil)
            }
        }
        searchEngine = try? c.decodeIfPresent(String.self, forKey: .searchEngine)
        searchSuggestions = try? c.decodeIfPresent(Bool.self, forKey: .searchSuggestions)
        archiveAfterHours = try? c.decodeIfPresent(Double.self, forKey: .archiveAfterHours)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(icon, forKey: .icon)
        try c.encode(favourites, forKey: .favourites)
        try c.encode(favourites.map { $0.pinnedURL ?? $0.url }, forKey: .essentialURLs)
        try c.encode(favourites.map(\.name), forKey: .essentialNames)
        try c.encodeIfPresent(searchEngine, forKey: .searchEngine)
        try c.encodeIfPresent(searchSuggestions, forKey: .searchSuggestions)
        try c.encodeIfPresent(archiveAfterHours, forKey: .archiveAfterHours)
    }
}

/// how a split tiles its panes along one axis. a layout is a *tree* of these:
/// each split node stacks its children along its axis, and a child can itself be
/// another split — so columns-of-rows (and rows-of-columns) give arbitrary 2-D
/// tilings (2×2, "3 across the top + 1 spanning the bottom", …) up to four panes.
nonisolated enum SplitOrientation: String, Codable, CaseIterable, Identifiable {
    case columns  // children side by side, vertical dividers
    case rows     // children stacked, horizontal dividers

    /// an axis from a newer build reads as side by side
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .columns
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .columns: "Side by side"
        case .rows: "Stacked"
        }
    }

    // MARK: - Settings

    static let defaultKey = "defaultSplitOrientation"
    static var defaultForNewSplits: SplitOrientation {
        let raw = UserDefaults.standard.string(forKey: defaultKey)
        return raw.flatMap(SplitOrientation.init(rawValue:)) ?? .columns
    }
}

/// codable snapshot of one split-tree node. a leaf names its pane by tab id;
/// `tabIndex` is that pane's slot in the space's ordered tab list (pinned…,
/// today…), written for builds that predate the id and read when it's absent.
nonisolated indirect enum SplitNodeData: Codable {
    case leaf(tabID: UUID?, tabIndex: Int)
    case split(axis: SplitOrientation, children: [Child])

    struct Child: Codable {
        var node: SplitNodeData
        var ratio: Double
    }

    // the synthesized shape, decoded tolerantly: an older build's leaf has no `tabID`
    private enum CaseKey: String, CodingKey { case leaf, split }
    private enum LeafKey: String, CodingKey { case tabID, tabIndex }
    private enum SplitKey: String, CodingKey { case axis, children }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CaseKey.self)
        if let leaf = try? c.nestedContainer(keyedBy: LeafKey.self, forKey: .leaf) {
            self = .leaf(
                tabID: try leaf.decodeIfPresent(UUID.self, forKey: .tabID),
                tabIndex: try leaf.decodeIfPresent(Int.self, forKey: .tabIndex) ?? -1)
            return
        }
        // a node kind from a newer build is an empty split, which restore drops
        guard let split = try? c.nestedContainer(keyedBy: SplitKey.self, forKey: .split) else {
            self = .split(axis: .columns, children: [])
            return
        }
        self = .split(
            axis: try split.decodeIfPresent(SplitOrientation.self, forKey: .axis) ?? .columns,
            children: try split.decodeIfPresent([Child].self, forKey: .children) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CaseKey.self)
        switch self {
        case .leaf(let id, let index):
            var leaf = c.nestedContainer(keyedBy: LeafKey.self, forKey: .leaf)
            try leaf.encodeIfPresent(id, forKey: .tabID)
            try leaf.encode(index, forKey: .tabIndex)
        case .split(let axis, let children):
            var split = c.nestedContainer(keyedBy: SplitKey.self, forKey: .split)
            try split.encode(axis, forKey: .axis)
            try split.encode(children, forKey: .children)
        }
    }
}

/// codable snapshot of a split group. carries the tiling `tree`; older blobs
/// (pre-tiling) instead hold flat `tabIDs`/`tabIndices` + `orientation` +
/// `ratios`, which `effectiveRoot` synthesizes into a flat split.
nonisolated struct SplitGroupData: Codable {
    var id: UUID
    var tree: SplitNodeData?
    // the pre-tiling flat layout: still written for older builds, read when `tree` is absent
    var tabIDs: [UUID]
    var tabIndices: [Int]
    var orientation: SplitOrientation
    var ratios: [Double]
    /// the link source + target as tab ids, with the indices older builds read
    var linkSourceID: UUID?
    var linkTargetID: UUID?
    var linkSourceIndex: Int?
    var linkTargetIndex: Int?

    init(
        id: UUID, tree: SplitNodeData?, tabIDs: [UUID], tabIndices: [Int],
        orientation: SplitOrientation, ratios: [Double], linkSourceID: UUID?,
        linkTargetID: UUID?, linkSourceIndex: Int?, linkTargetIndex: Int?
    ) {
        self.id = id
        self.tree = tree
        self.tabIDs = tabIDs
        self.tabIndices = tabIndices
        self.orientation = orientation
        self.ratios = ratios
        self.linkSourceID = linkSourceID
        self.linkTargetID = linkTargetID
        self.linkSourceIndex = linkSourceIndex
        self.linkTargetIndex = linkTargetIndex
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        tree = try c.decodeIfPresent(SplitNodeData.self, forKey: .tree)
        tabIDs = try c.decodeIfPresent([UUID].self, forKey: .tabIDs) ?? []
        tabIndices = try c.decodeIfPresent([Int].self, forKey: .tabIndices) ?? []
        orientation = try c.decodeIfPresent(SplitOrientation.self, forKey: .orientation) ?? .columns
        ratios = try c.decodeIfPresent([Double].self, forKey: .ratios) ?? []
        linkSourceID = try c.decodeIfPresent(UUID.self, forKey: .linkSourceID)
        linkTargetID = try c.decodeIfPresent(UUID.self, forKey: .linkTargetID)
        linkSourceIndex = try c.decodeIfPresent(Int.self, forKey: .linkSourceIndex)
        linkTargetIndex = try c.decodeIfPresent(Int.self, forKey: .linkTargetIndex)
    }

    private enum CodingKeys: String, CodingKey {
        case id, tree, tabIDs, tabIndices, orientation, ratios
        case linkSourceID, linkTargetID, linkSourceIndex, linkTargetIndex
    }
}

/// codable sRGB color
nonisolated struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

/// a single colour blob in a mesh gradient: a normalised position on the
/// canvas (0…1 in each axis) and the colour radiating from it
nonisolated struct MeshPoint: Codable, Equatable, Hashable, Identifiable {
    var id: UUID = UUID()
    var x: Double
    var y: Double
    var color: RGBA

    enum CodingKeys: String, CodingKey { case id, x, y, color }
}

/// how a space paints its background
nonisolated enum SpaceFill: String, Codable, CaseIterable, Identifiable {
    case solid, gradient, glass
    var id: Self { self }

    /// a fill from a newer build reads as the default gradient
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gradient
    }

    var label: String {
        switch self {
        case .solid: "Solid"
        case .gradient: "Gradient"
        case .glass: "Glass"
        }
    }
}

/// a space's full background configuration — fill type, colors, gradient
/// angle, and film grain. drives both the window backdrop and the accent
nonisolated struct SpaceAppearance: Codable, Equatable {
    static let defaultColors = [RGBA(0.18, 0.14, 0.40), RGBA(0.30, 0.18, 0.48)]

    var fill: SpaceFill = .gradient
    var colors: [RGBA] = SpaceAppearance.defaultColors
    var angle: Double = 135  // gradient direction, degrees (legacy linear)
    var grain: Double = 0  // film-grain overlay, 0...1
    // glass frost, 0 = clear (the desktop shows through) … 1 = heavy frost
    var backgroundFrost: Double = 0.6
    var sidebarFrost: Double = 0.6
    // glass brightness, 0 = dimmed like an inactive window … 1 = full
    var glassBrightness: Double = 1
    var meshPoints: [MeshPoint] = []  // gradient fill paints these as a mesh
    var meshSharpness: Double = 4  // mesh blend tightness (2 soft … 10 distinct)

    enum CodingKeys: String, CodingKey {
        case fill, colors, angle, grain, meshPoints, meshSharpness, sidebarFrost, glassBrightness
        case backgroundFrost = "glassBlur"
    }
}

// in an extension so the memberwise init survives; every field has a fallback
nonisolated extension SpaceAppearance {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fill = try c.decodeIfPresent(SpaceFill.self, forKey: .fill) ?? .gradient
        colors = try c.decodeIfPresent([RGBA].self, forKey: .colors) ?? Self.defaultColors
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 135
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? 0
        backgroundFrost = try c.decodeIfPresent(Double.self, forKey: .backgroundFrost) ?? 0.6
        sidebarFrost = try c.decodeIfPresent(Double.self, forKey: .sidebarFrost) ?? backgroundFrost
        glassBrightness = try c.decodeIfPresent(Double.self, forKey: .glassBrightness) ?? 1
        meshPoints = try c.decodeIfPresent([MeshPoint].self, forKey: .meshPoints) ?? []
        meshSharpness = try c.decodeIfPresent(Double.self, forKey: .meshSharpness) ?? 4
    }

    /// the one frost level older readers know
    var glassBlur: Double {
        get { backgroundFrost }
        set { backgroundFrost = newValue }
    }
}

/// the preset appearances shown as swatches in the editor: seven cut from the app icons' colours, then
/// clear glass. a legacy `themeIndex` indexes into `all`
nonisolated struct SpacePreset: Identifiable {
    let id: Int
    let name: String
    let appearance: SpaceAppearance

    static let all: [SpacePreset] = [
        .init(id: 0, name: "Rigel", appearance: .mesh(
            sharpness: 3.5, grain: 0.15,
            (0.24, 0.28, RGBA(0.06, 0.12, 0.32)),
            (0.72, 0.30, RGBA(0.16, 0.31, 0.66)),
            (0.50, 0.82, RGBA(0.26, 0.52, 0.80)))),
        .init(id: 1, name: "Aurora", appearance: .mesh(
            sharpness: 6, grain: 0.3,
            (0.20, 0.30, RGBA(0.04, 0.16, 0.18)),
            (0.62, 0.24, RGBA(0.10, 0.46, 0.48)),
            (0.80, 0.70, RGBA(0.16, 0.50, 0.36)),
            (0.30, 0.82, RGBA(0.06, 0.28, 0.26)))),
        .init(id: 2, name: "Io", appearance: .mesh(
            sharpness: 3, grain: 0.35,
            (0.24, 0.30, RGBA(0.22, 0.17, 0.08)),
            (0.70, 0.32, RGBA(0.62, 0.48, 0.14)),
            (0.48, 0.82, RGBA(0.66, 0.55, 0.40)))),
        .init(id: 3, name: "Ember", appearance: .mesh(
            sharpness: 5, grain: 0.5,
            (0.22, 0.30, RGBA(0.24, 0.08, 0.05)),
            (0.70, 0.24, RGBA(0.62, 0.26, 0.12)),
            (0.52, 0.80, RGBA(0.85, 0.46, 0.16)),
            (0.16, 0.78, RGBA(0.44, 0.18, 0.08)))),
        .init(id: 4, name: "Hydrogen", appearance: .mesh(
            sharpness: 3.5, grain: 0.2,
            (0.26, 0.30, RGBA(0.26, 0.05, 0.12)),
            (0.72, 0.30, RGBA(0.64, 0.16, 0.30)),
            (0.50, 0.82, RGBA(0.80, 0.36, 0.46)))),
        .init(id: 5, name: "Nebula", appearance: .mesh(
            sharpness: 4, grain: 0,
            (0.25, 0.28, RGBA(0.12, 0.08, 0.30)),
            (0.72, 0.35, RGBA(0.42, 0.20, 0.64)),
            (0.50, 0.82, RGBA(0.58, 0.36, 0.78)))),
        .init(id: 6, name: "Moon", appearance: .mesh(
            sharpness: 2.5, grain: 0.6,
            (0.28, 0.30, RGBA(0.10, 0.11, 0.13)),
            (0.72, 0.70, RGBA(0.36, 0.38, 0.42)))),
        .init(id: 7, name: "Glass", appearance: SpaceAppearance(fill: .glass)),
    ]

    static func appearance(forLegacyIndex index: Int) -> SpaceAppearance {
        all[max(0, min(index, all.count - 1))].appearance
    }
}

nonisolated extension SpaceAppearance {
    /// a mesh-gradient appearance from (x, y, colour) blobs
    static func mesh(
        sharpness: Double, grain: Double, _ points: (Double, Double, RGBA)...
    ) -> SpaceAppearance {
        let pts = points.map { MeshPoint(x: $0.0, y: $0.1, color: $0.2) }
        return SpaceAppearance(
            fill: .gradient, colors: pts.map(\.color), angle: 135, grain: grain,
            meshPoints: pts, meshSharpness: sharpness)
    }

    static func solid(_ color: RGBA, grain: Double = 0) -> SpaceAppearance {
        SpaceAppearance(fill: .solid, colors: [color], grain: grain)
    }

    /// an incognito window's fixed look; not in `SpacePreset.all`, so it is never
    /// offered as a swatch
    static let incognito: SpaceAppearance = .mesh(
        sharpness: 3, grain: 0.12,
        (0.28, 0.26, RGBA(0.05, 0.04, 0.09)),
        (0.74, 0.38, RGBA(0.13, 0.09, 0.22)),
        (0.46, 0.84, RGBA(0.09, 0.06, 0.16)))
}

/// one Boost: quick controls, custom CSS, hidden elements and optionally a script for a host and its subdomains.
/// fields added later are optional, so files written before them still decode
nonisolated struct Boost: Codable, Identifiable {
    var id = UUID()
    var host: String
    var css: String = ""
    var js: String = ""
    var isEnabled: Bool = true
    /// nil: what the list shows, the host
    var name: String?
    /// nil: every profile
    var profile: UUID?
    /// the script also runs in incognito; style always does
    var inPrivate: Bool?
    /// CSS selectors of the elements Zap hid
    var zaps: [String]?
    /// what the Zap pane lists a zap by, keyed by its selector; older zaps have none
    var zapNames: [String: String]?
    /// the script runs in the page's own world, where it can call the site's code
    var pageAccess: Bool?
    var style: BoostStyle?
}

extension Boost {
    /// the host of the one Boost that applies on every site: style, zaps and approved CSS, never a script
    static let everySite = "*"

    var title: String { name ?? (host == Self.everySite ? "Every Site" : host) }

    func reaches(_ profile: UUID) -> Bool { (self.profile ?? profile) == profile }

    /// the quick controls and zaps as CSS. a zap that could reach past its own rule is left out
    var quickCSS: String { [style?.css ?? "", zapCSS].filter { !$0.isEmpty }.joined(separator: "\n") }

    /// `data-artemis-peek` shows a zap while its row is hovered; a pseudo-element can't sit inside `:is()`
    var zapCSS: String {
        (zaps ?? []).filter(Self.isContained).map {
            "\($0.contains("::") ? $0 : ":is(\($0)):not([data-artemis-peek])") { display: none !important; }"
        }.joined(separator: "\n")
    }

    func zapTitle(_ selector: String) -> String { zapNames?[selector] ?? Self.zapName(selector) }

    /// a name read off the selector itself, for a zap picked before names were kept
    static func zapName(_ selector: String) -> String {
        let last = selector.split(whereSeparator: " >+~".contains).last.map(String.init) ?? selector
        if let quoted = last.firstMatch(of: /\[(?:aria-label|title|alt)="([^"]+)"\]/) { return "“\(quoted.1)”" }
        let tag = last.prefix { $0.isLetter || $0.isNumber }.lowercased()
        let words = [
            "header": "Header", "nav": "Menu", "footer": "Footer", "aside": "Sidebar", "video": "Video", "img": "Image",
            "picture": "Image", "iframe": "Embed", "button": "Button", "form": "Form", "dialog": "Pop-up", "section": "Section",
            "article": "Article", "p": "Paragraph", "a": "Link", "ul": "List", "ol": "List", "figure": "Figure", "table": "Table",
        ]
        guard let token = last.firstMatch(of: /[#.]([A-Za-z_][\w-]*)|\[data-testid="([^"]+)"\]/).map({ String($0.1 ?? $0.2 ?? "") }),
            !token.isEmpty
        else { return words[tag] ?? "Element" }
        let spaced = token.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.replacing(/[-_]+/, with: " ").lowercased()
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    /// the every-site Boost covers every site; a site's Boost covers its subdomains
    func covers(_ other: Boost) -> Bool {
        host == Self.everySite || other.host == host || other.host.hasSuffix("." + host)
    }

    /// a selector that ends where it starts: no braces, at-rules, comments or line breaks, every bracket,
    /// parenthesis and quote closed, and no `url(`, whose token ends at the first `)` whatever it holds
    static func isContained(_ selector: String) -> Bool {
        guard !selector.isEmpty, selector.utf8.count <= 2048, !selector.contains("/*"),
            !selector.unicodeScalars.contains(where: "{}@;\n\r\u{0C}".unicodeScalars.contains)
        else { return false }
        var open: [Character] = []
        var quote: Character?
        var escaped = false
        var word = ""
        for c in selector {
            if escaped {
                escaped = false
                word.append(c)
                continue
            } else if c == "\\" {
                escaped = true
                word.append(c)
                continue
            } else if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "(" || c == "[" {
                if c == "(", word.lowercased() == "url" || word.contains("\\") { return false }
                open.append(c)
            } else if c == ")" || c == "]" {
                let opener: Character = c == ")" ? "(" : "["
                guard open.popLast() == opener else { return false }
            }
            word = quote == nil && (c.isLetter || c.isNumber || c == "-" || c == "_") ? word + String(c) : ""
        }
        return open.isEmpty && quote == nil && !escaped
    }

    /// what a file, backup or sync may bring: code within sync's caps, at most 500 zaps, a short name
    var bounded: Boost? {
        guard css.utf8.count <= 64 << 10, js.utf8.count <= 64 << 10, (zaps?.count ?? 0) <= 500 else { return nil }
        var boost = self
        boost.name = name.map { String($0.prefix(100)) }
        boost.zapNames = zapNames?.filter { zaps?.contains($0.key) == true }.mapValues { String($0.prefix(100)) }
        return boost
    }
}

/// the quick controls, each nil until touched. `css` writes only clamped numbers, fixed keywords and a
/// filtered font name, so a style from a backup or sync carries no CSS of its own
nonisolated struct BoostStyle: Codable, Equatable {
    /// the colour the page is tinted towards, "#rrggbb"
    var tintColour: String?
    /// that colour's hue in degrees, for builds that read only a hue
    var tint: Double?
    /// 0...1, nil a half
    var tintAmount: Double?
    var dark: Bool?
    var font: String?
    /// multipliers, 1 unchanged
    var contrast: Double?
    var brightness: Double?
    var saturation: Double?
    /// 0...1
    var grey: Double?
    var sepia: Double?
    /// multiple of the font size
    var lineSpacing: Double?
    /// em
    var letterSpacing: Double?
    /// reading width, ch
    var width: Double?
    /// "uppercase", "lowercase" or "capitalize"
    var textCase: String?

    private static let genericFonts: Set = ["serif", "sans-serif", "monospace", "cursive", "system-ui", "ui-serif", "ui-rounded"]
    private static let cases: Set = ["uppercase", "lowercase", "capitalize"]
    /// text, not icon fonts or code
    private static let text =
        #"*:not(i, code, pre, kbd, samp, code *, pre *, svg, svg *, [class*="icon" i], [class*="glyph" i], [class*="fa-"], [class*="material-symbols"])"#
    /// elements with no laid-out children: a filter makes its element the containing block of positioned descendants
    private static let media = #"img, video, canvas, iframe, embed, object, svg image, [style*="background-image"]:not(:has(*))"#

    /// this style with what it leaves unset taken from `base`
    func over(_ base: BoostStyle) -> BoostStyle {
        var merged = self
        func fill<Value>(_ path: WritableKeyPath<BoostStyle, Value?>) {
            if merged[keyPath: path] == nil { merged[keyPath: path] = base[keyPath: path] }
        }
        if colour == nil { (merged.tintColour, merged.tint) = (base.tintColour, base.tint) }
        fill(\.tintAmount); fill(\.dark); fill(\.font); fill(\.contrast); fill(\.brightness); fill(\.saturation)
        fill(\.grey); fill(\.sepia); fill(\.lineSpacing); fill(\.letterSpacing); fill(\.width); fill(\.textCase)
        return merged
    }

    /// the tint as `tintColour`, or as the quick pick of an older Boost's hue
    var colour: String? {
        get { tintColour.flatMap { Self.rgb($0) == nil ? nil : $0 } ?? tint.map { Self.preset(hue: $0) } }
        set {
            tintColour = newValue
            tint = newValue.flatMap(Self.rgb).map { Self.hue(of: $0) }
        }
    }

    /// a quick pick: `hue` at half saturation, nine tenths bright
    static func preset(hue: Double) -> String {
        let h = (hue.isFinite ? hue : 0).truncatingRemainder(dividingBy: 360) / 60
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let (c, low) = (0.45, 0.45)
        let rgb: [Double] = switch Int((h + 6).truncatingRemainder(dividingBy: 6)) {
        case 0: [c, c * x, 0]
        case 1: [c * x, c, 0]
        case 2: [0, c, c * x]
        case 3: [0, c * x, c]
        case 4: [c * x, 0, c]
        default: [c, 0, c * x]
        }
        return hex(r: rgb[0] + low, g: rgb[1] + low, b: rgb[2] + low)
    }

    static func hex(r: Double, g: Double, b: Double) -> String {
        func byte(_ v: Double) -> Int { Int((min(max(v.isFinite ? v : 0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }

    /// each channel 0...1; nil unless `hex` is "#" and six hex digits
    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        guard hex.utf8.count == 7, hex.first == "#", let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return (Double(v >> 16 & 0xFF) / 255, Double(v >> 8 & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// `1 - hue-rotate(180deg)(scale × c)`: what Dark's invert-and-turn draws as `scale × c`
    private static func turnedByDark(_ c: (r: Double, g: Double, b: Double), scale: Double) -> (r: Double, g: Double, b: Double) {
        let (r, g, b) = (c.r * scale, c.g * scale, c.b * scale)
        func flip(_ v: Double) -> Double { 1 - min(max(v, 0), 1) }
        return (flip(-0.574 * r + 1.430 * g + 0.144 * b), flip(0.426 * r + 0.430 * g + 0.144 * b), flip(0.426 * r + 1.430 * g - 0.856 * b))
    }

    static func hue(of c: (r: Double, g: Double, b: Double)) -> Double {
        let top = max(c.r, c.g, c.b), spread = top - min(c.r, c.g, c.b)
        guard spread > 0 else { return 0 }
        let sixth = top == c.r ? (c.g - c.b) / spread : top == c.g ? 2 + (c.b - c.r) / spread : 4 + (c.r - c.g) / spread
        return (sixth * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    var css: String {
        func number(_ value: Double, _ range: ClosedRange<Double>) -> String {
            String(format: "%.2f", value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound)
        }
        var rules: [String] = []
        // Dark leaves a page the Mac's judge marks artemis-dark=off as it is, and turns over what it marks artemis-dark-flip
        let darkens = dark == true
        let (on, off) = (darkens ? ":root:not([artemis-dark=off])" : "html", ":root[artemis-dark=off]")
        let flip = "invert(1) hue-rotate(180deg)"
        func tinted(_ root: String, _ c: (r: Double, g: Double, b: Double)) -> String {
            #"\#(root)::after { content: "" !important; position: fixed !important; inset: 0 !important; "#
                + "z-index: 2147483647 !important; pointer-events: none !important; mix-blend-mode: multiply !important; "
                + "background: rgb(\(number(c.r * 255, 0...255)) \(number(c.g * 255, 0...255)) \(number(c.b * 255, 0...255))) !important; "
                + "opacity: \(number(tintAmount ?? 0.5, 0...1)) !important; }"
        }
        if let tone = colour.flatMap(Self.rgb) {
            // multiplied over the page, white becomes the colour at full strength; under Dark's filter it is
            // drawn as the colour that Dark turns into half the colour, so the dark page takes the tint
            rules.append(tinted(on, darkens ? Self.turnedByDark(tone, scale: 0.5) : tone))
            if darkens { rules.append(tinted(off, tone)) }
        }
        var filters: [String] = []
        if let brightness { filters.append("brightness(\(number(brightness, 0.5...1.5)))") }
        if let contrast { filters.append("contrast(\(number(contrast, 0.5...1.5)))") }
        if let saturation { filters.append("saturate(\(number(saturation, 0...2)))") }
        if let grey { filters.append("grayscale(\(number(grey, 0...1)))") }
        if let sepia { filters.append("sepia(\(number(sepia, 0...1)))") }
        // the top layer is drawn outside html's filter
        let top = { (root: String) in "\(root), \(root) :modal, \(root) :popover-open" }
        if darkens || !filters.isEmpty {
            rules.append("\(top(on)) { filter: \(((darkens ? [flip] : []) + filters).joined(separator: " ")) !important; }")
        }
        if darkens {
            if !filters.isEmpty { rules.append("\(top(off)) { filter: \(filters.joined(separator: " ")) !important; }") }
            rules.append(":where(\(on)) { background-color: #fff; }")
            let region = "[artemis-dark-flip]"
            rules.append("\(on) :is(\(Self.media)), \(region), \(off) \(region) :is(\(Self.media)) { filter: \(flip) !important; }")
            rules.append(
                "\(on) :is(\(Self.media)) :is(\(Self.media)), \(on) \(region) :is(\(Self.media)), \(off) \(region) :is(\(Self.media)) :is(\(Self.media)) "
                    + "{ filter: none !important; }")
        }
        var type: [String] = []
        let family = String((font ?? "").filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }.prefix(64))
        if !family.isEmpty {
            type.append("font-family: \(Self.genericFonts.contains(family) ? family : "\"\(family)\"") !important;")
        }
        if let lineSpacing { type.append("line-height: \(number(lineSpacing, 1...3)) !important;") }
        if let letterSpacing { type.append("letter-spacing: \(number(letterSpacing, -0.05...0.5))em !important;") }
        if let textCase, Self.cases.contains(textCase) { type.append("text-transform: \(textCase) !important;") }
        if !type.isEmpty { rules.append("\(Self.text) { \(type.joined(separator: " ")) }") }
        if let width {
            rules.append("body { max-width: \(number(width, 30...200))ch !important; margin-inline: auto !important; }")
        }
        return rules.joined(separator: "\n")
    }
}

/// a complete, portable copy of an Artemis setup as one readable JSON document: profiles and their
/// favourites, spaces (tabs, splits, appearance), Boosts, per-site zoom, and the preference values
/// that aren't derivable from those
nonisolated struct BackupArchive: Codable {
    /// bumped when the shape changes in a way an older build can't read
    var formatVersion = 1
    var createdAt = Date()
    var appVersion: String = Bundle.main
        .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    var session: BrowsingSession
    var boosts: [Boost]
    var zoomLevels: [String: Double]
    /// the subset of defaults worth carrying — anything the user deliberately set
    var preferences: [String: BackupValue]
    /// custom search engines; nil in a backup made before they were carried
    var bangs: [Bang]?

    /// a preference value, narrowed to the types a setting can be so the file
    /// stays readable by hand
    enum BackupValue: Codable, Equatable {
        case bool(Bool)
        case number(Double)
        case string(String)

        init?(_ value: Any) {
            switch value {
            case let value as Bool: self = .bool(value)
            case let value as Double: self = .number(value)
            case let value as Int: self = .number(Double(value))
            case let value as String: self = .string(value)
            default: return nil
            }
        }

        var raw: Any {
            switch self {
            case .bool(let value): value
            case .number(let value): value
            case .string(let value): value
            }
        }
    }
}
