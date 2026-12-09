// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// ⌘Z's routing, and every sidebar act it takes back, in a space of its own
    /// the sidebar's right-click menus: niche items gone, every label says what it does, no stray dividers
    static func testSidebarMenus(manager: TabManager) async {
        let previousSpace = manager.currentSpace
        let scratch = manager.createSpace(
            name: "SelfTest Menus", icon: "list.bullet", appearance: SpacePreset.all[2].appearance,
            profileID: manager.currentProfile.id)
        let incognito = makeIncognito(from: manager)
        defer {
            incognito.windowWillClose()
            manager.deleteSpace(scratch)
            manager.undo.removeAllActions()
            manager.selectSpace(previousSpace)
        }
        manager.selectSpace(scratch)
        func make(_ name: String, pinned: Bool = false, in owner: TabManager) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://menu-\(name).selftest.example/")!, pinned: pinned)
            owner.wire(tab)
            owner.currentSpace.tabs.append(tab)
            owner.currentSpace.normalizeTree()
            return tab
        }
        func titles(_ tab: BrowserTab, in owner: TabManager) -> [String] {
            TabMenu(tab: tab, tabManager: owner).entries.tidied.map { $0.isDivider ? "—" : $0.title }
        }
        let plain = make("plain", in: manager), other = make("other", in: manager)
        let pin = make("pin", pinned: true, in: manager)
        let privatePin = incognito.currentSpace.tabs[0]
        incognito.togglePin(privatePin)
        let lists = [titles(plain, in: manager), titles(other, in: manager), titles(pin, in: manager), titles(privatePin, in: incognito)]
        let stray = lists.filter { $0.first == "—" || $0.last == "—" || zip($0, $0.dropFirst()).contains { $0 == "—" && $1 == "—" } }
        let dropped = lists.joined().filter { ["Reload Tab", "Keep Loaded", "Stop Keeping Loaded", "Close Other Tabs"].contains($0) }
        record(
            "sidebar menus: a tab's menu drops Reload and Keep Loaded, says which tabs close, and never doubles a divider",
            dropped.isEmpty && stray.isEmpty && lists[0].contains("Close Other Unpinned Tabs")
                && lists[2].contains("Archive Pinned Tab") && lists[3].contains("Close Pinned Tab") && !lists[3].contains("Archive Pinned Tab"),
            "plain \(lists[0]) · pinned \(lists[2]) · incognito pin (private \(privatePin.isPrivate)) \(lists[3])")
        let favourite = EssentialsGrid.menuEntries(for: plain, in: manager).map(\.title)
        record(
            "sidebar menus: a favourite's destructive item says it deletes the favourite",
            favourite.contains("Delete Favourite") && !favourite.contains("Remove from Favourites"), "\(favourite)")
        manager.closeTodayTabs(besides: plain, onlyBelow: false)
        record(
            "sidebar menus: closing the others keeps the pin and undoes under the menu's own name",
            manager.currentSpace.tabs.contains { $0.id == pin.id } && !manager.currentSpace.tabs.contains { $0.id == other.id }
                && manager.undo.undoActionName == "Close Other Unpinned Tabs",
            "undo says \(manager.undo.undoActionName)")
    }
}
#endif
