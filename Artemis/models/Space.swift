// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// a browsing context — its own tabs (pinned + today), icon, and appearance.
/// switching spaces swaps the whole tab set
@Observable
final class Space: Identifiable {
    let id: UUID
    var name: String
    var icon: String  // SF Symbol name or emoji glyph
    var appearance: SpaceAppearance {
        didSet { if appearance.chromeInk != chromeInk { chromeInk = appearance.chromeInk } }
    }
    /// `appearance.chromeInk`, set only when it flips, so a re-tint that keeps it re-renders none of its readers
    private(set) var chromeInk: Color
    /// the committed theme while the editor's uncommitted one is worn, else nil
    @ObservationIgnored var committedAppearance: SpaceAppearance?
    /// what a save or sync writes: never an uncommitted theme
    var persistedAppearance: SpaceAppearance { committedAppearance ?? appearance }
    var tabs: [BrowserTab]
    /// counts tabs closed here: the list moves its rows up on a change, and on no other removal
    var closes = 0
    var selectedTabID: BrowserTab.ID? {
        didSet {
            guard let selectedTabID, selectedTabID != oldValue else { return }
            shown.removeAll { $0 == selectedTabID }
            shown.append(selectedTabID)
            if shown.count > 64 { shown.removeFirst() }
        }
    }
    /// tabs this space has selected, most recent last
    @ObservationIgnored private var shown: [BrowserTab.ID] = []
    /// the favourite this space last showed over its own tab, nil when it showed
    /// its own: where a new window and the next launch start in it
    var selectedEssentialID: BrowserTab.ID?
    /// when true the pinned section is folded away under the space header
    var pinnedCollapsed = false
    /// Touch ID or the account password opens it; see `SpaceLock`
    var requiresUnlock = false

    /// the sidebar tree: `tabs` says which tabs the space has, these say where
    /// they sit and which folders hold them. `normalizeTree()` keeps them in step
    var folders: [TabFolder] = [] { didSet { folderIndex = nil } }
    /// `folders` by id, the first of a repeated id winning; built on the first lookup after they change
    @ObservationIgnored private var folderIndex: [TabFolder.ID: TabFolder]?
    var pinnedEntries: [SidebarEntry] = []
    var todayEntries: [SidebarEntry] = []

    /// a tab belongs to at most one group, and a group's members stay contiguous
    /// in `tabs` so the sidebar draws it as one row
    var splitGroups: [SplitGroup] = []

    /// the identity this space browses as — its cookies, favourites, history and
    /// passwords. `TabManager.setProfile` rebuilds the tabs' web views when it changes
    var profileID: Profile.ID

    init(
        id: UUID = UUID(),
        name: String,
        icon: String,
        appearance: SpaceAppearance = SpaceAppearance(),
        tabs: [BrowserTab] = [],
        profileID: Profile.ID = Profile.defaultID
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.appearance = appearance
        self.chromeInk = appearance.chromeInk
        self.tabs = tabs
        self.profileID = profileID
        normalizeTree()
    }

    var pinnedTabs: [BrowserTab] { tabs.filter(\.isPinned) }
    var todayTabs: [BrowserTab] { tabs.filter { !$0.isPinned } }

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    /// the first tab with a page to land on; nil when only dormant pins remain
    var firstOpenTab: BrowserTab? { tabs.first { !$0.isDormantPin } }

    /// where the selection lands when tab `id` closes: a pane of its split that stays a split, else the
    /// tab selected before it, else the nearest, the one after it first. a dormant pin, or a pane of
    /// `leaving`, is nothing to land on
    func successor(of id: BrowserTab.ID, leaving: SplitGroup? = nil) -> BrowserTab.ID? {
        if leaving == nil, let group = splitGroup(containing: id), group.leafCount > SplitGroup.minPanes {
            return group.tabIDs.first { $0 != id }
        }
        func lands(_ tab: BrowserTab) -> Bool { tab.id != id && !tab.isDormantPin && leaving?.contains(tab.id) != true }
        if let back = shown.last(where: { id in tabs.contains { $0.id == id && lands($0) } }) { return back }
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let open = tabs.filter { $0.id != id }.enumerated().filter { lands($0.element) }
        return open.min { abs($0.offset - index) < abs($1.offset - index) }?.element.id
    }

    /// the split group a tab belongs to, if any
    func splitGroup(containing id: BrowserTab.ID) -> SplitGroup? {
        splitGroups.first { $0.contains(id) }
    }

    /// resolve a group's pane ids to their live tabs, in pane order, skipping any
    /// that no longer exist in the space
    func tabs(in group: SplitGroup) -> [BrowserTab] {
        group.tabIDs.compactMap { id in tabs.first { $0.id == id } }
    }

    /// reads `folders` on every call, so a view that looks a folder up still observes them
    func folder(_ id: TabFolder.ID) -> TabFolder? {
        let folders = folders
        if folderIndex == nil { folderIndex = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        return folderIndex?[id]
    }
}
