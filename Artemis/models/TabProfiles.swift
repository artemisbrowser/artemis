// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

/// a tab browsing in another profile than its space's, an option off by default. Kept on this Mac
/// only, in a file beside the session that exists while some tab differs; `session.json` never changes
enum TabProfiles {
    static let key = "tabProfiles"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    static let fileURL = AppStorageLocation.file("tab-profiles.json")

    /// what the file holds now, tab id → profile id; nil until read or written this launch
    private static var written: [UUID: UUID]?

    /// the saved tabs' jars, for those whose profile still exists; empty while the option is off
    static func restoredStores(live: Set<Profile.ID>, from url: URL = fileURL) -> [UUID: WKWebsiteDataStore] {
        guard isOn else { return [:] }
        let saved = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        var overrides: [UUID: UUID] = [:]
        for (tab, profile) in saved {
            if let tab = UUID(uuidString: tab), let profile = UUID(uuidString: profile) { overrides[tab] = profile }
        }
        if url == fileURL { written = overrides }
        let gone = overrides.filter { !live.contains($0.value) }
        if !gone.isEmpty { debugLog("tab profiles: \(gone.count) tab(s) back on their space's profile, theirs is gone") }
        return overrides.filter { live.contains($0.value) }.mapValues(ProfileStore.dataStore(for:))
    }

    /// writes `overrides` if they changed; none removes the file
    static func save(_ overrides: [UUID: UUID], to url: URL = fileURL, now: Bool = false) {
        if url == fileURL {
            guard overrides != written else { return }
            written = overrides
        }
        let data = overrides.isEmpty ? nil : try? JSONEncoder().encode(
            Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.uuidString, $0.value.uuidString) }))
        let work: @Sendable () -> Void = {
            if let data { try? data.write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
        }
        if now { AppStorageLocation.enqueueDurableNow(work) } else { AppStorageLocation.enqueueDurable(work) }
    }
}

extension TabManager {
    /// every space tab on another profile than its space's, tab id → profile id
    func profileOverrides() -> [BrowserTab.ID: Profile.ID] {
        var out: [BrowserTab.ID: Profile.ID] = [:]
        for space in spaces {
            for tab in space.tabs {
                if let own = tab.profileID, own != space.profileID { out[tab.id] = own }
            }
        }
        return out
    }

    /// `tab`'s own jar while the option is on and it differs from its space's, for what it opens or where it goes;
    /// a Peek's space is the one on screen
    func overrideStore(of tab: BrowserTab?) -> WKWebsiteDataStore? {
        guard TabProfiles.isOn, let tab, let own = tab.profileID,
            let space = space(of: tab) ?? (tab === peekTab ? currentSpace : nil),
            space.id != privateSpace?.id, own != space.profileID
        else { return nil }
        return tab.dataStore
    }

    /// whether `tab`'s menu offers Change Profile: a space tab in a browser window, its space unlocked
    func canChangeProfile(of tab: BrowserTab) -> Bool {
        guard TabProfiles.isOn, kind == .main, !tab.isEssential, tab.profileID != nil, profiles.count > 1,
            let space = space(of: tab)
        else { return false }
        return !SpaceLock.shared.isLocked(space)
    }

    func changeProfile(of tabs: [BrowserTab], to profile: Profile.ID) {
        let action = tabs.count == 1 ? "Change Profile" : "Change Profile of \(tabs.count) Tabs"
        setTabProfiles(tabs.map { ($0.id, profile) }, as: action)
        clearSelection()
    }

    /// an undo left from before the option went off does nothing
    private func setTabProfiles(_ moves: [(tab: BrowserTab.ID, profile: Profile.ID)], as action: String) {
        guard TabProfiles.isOn else { return }
        let live = Dictionary(spaces.flatMap(\.tabs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var back: [(tab: BrowserTab.ID, profile: Profile.ID)] = []
        for move in moves {
            guard let tab = live[move.tab], let old = tab.profileID, old != move.profile,
                let profile = core.profile(move.profile)
            else { continue }
            back.append((tab.id, old))
            tab.rebuildWebView(with: profile.dataStore)
        }
        guard !back.isEmpty else { return }
        undo.registerUndo(withTarget: self) { $0.setTabProfiles(back, as: action) }
        undo.setActionName(action)
        scheduleSave()
    }

    /// the option turned off: every tab goes back to its space's profile and the file goes
    func endTabProfiles() {
        for space in spaces {
            for tab in space.tabs where tab.profileID.map({ $0 != space.profileID }) == true {
                tab.rebuildWebView(with: dataStore(for: space))
            }
        }
        TabProfiles.save([:], now: true)
        scheduleSave()
    }
}
