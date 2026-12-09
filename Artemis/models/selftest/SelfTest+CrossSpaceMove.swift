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
    static func testCrossSpaceMove(manager: TabManager) {
        // a swipe released onto a locked space shows none of it while the slide settles
        let vault = Space(name: "Vault", icon: "lock.fill")
        let secret = BrowserTab(restoring: URL(string: "https://selftest.example.com/vault")!, pinned: false)
        vault.tabs = [secret]
        vault.normalizeTree()
        vault.selectedTabID = secret.id
        vault.requiresUnlock = true
        manager.spaces.append(vault)
        let shown = manager.displayedContentTab
        manager.beginContentSwitch(toSpaceAt: manager.spaces.count - 1)
        record(
            "spaces: a swipe onto a locked space keeps its page off screen and unloaded",
            manager.displayedContentTab === shown && secret.pendingURL != nil)
        manager.endContentSwitch()
        manager.deleteSpace(vault)

        let home = manager.currentSpace
        let scratch = manager.spaces.count < 2
            ? manager.createSpace(
                name: "SelfTest Move", icon: "star.fill",
                appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
            : nil
        defer {
            if let scratch {
                manager.deleteSpace(scratch)
                manager.isCommandBarVisible = false
            }
        }
        let source = manager.spaces[0]
        let destination = manager.spaces[1]
        let tab = BrowserTab(restoring: URL(string: "https://selftest.example.com/move")!, pinned: false)
        source.tabs.append(tab)

        manager.moveTab(tab, toSpace: destination)
        record("spaces: tab leaves the source space", !source.tabs.contains { $0.id == tab.id })
        record("spaces: tab arrives in the destination", destination.tabs.contains { $0.id == tab.id })
        record("spaces: destination selects the moved tab", destination.selectedTabID == tab.id)

        // a sidebar drag carried across a space switch drops into the shown space's list,
        // where this window has already picked a tab of its own
        manager.selectSpace(destination)
        manager.selectedTabID = tab.id
        let carried = BrowserTab(restoring: URL(string: "https://selftest.example.com/carry")!, pinned: false)
        source.tabs.append(carried)
        manager.moveTab(carried, to: .section(.today), at: 0)
        record(
            "spaces: a tab dropped into another space's list moves rather than copies",
            !source.tabs.contains { $0.id == carried.id }
                && destination.tabs.filter { $0.id == carried.id }.count == 1)
        record("spaces: a tab carried into the shown space is selected", manager.selectedTabID == carried.id)
        // a row slid away by a space switch stays hovered until the pointer moves
        manager.selectSpace(source)
        let hovered = BrowserTab(restoring: URL(string: "https://selftest.example.com/hovered")!, pinned: false)
        source.tabs.append(hovered)
        manager.hoverRow(hovered, true)
        manager.selectSpace(destination)
        manager.closeHoveredRow()
        record(
            "spaces: a middle click after a space switch never closes the row hovered in the space left",
            source.tabs.contains { $0 === hovered })
        source.tabs.removeAll { $0 === hovered }
        manager.selectSpace(home)

        destination.tabs.removeAll { $0.id == tab.id || $0.id == carried.id }
        destination.normalizeTree()
        destination.selectedTabID = destination.tabs.first?.id

        // the switcher's drag commits through moveSpace; the moved space is the selected one
        let order = manager.spaces.map(\.id)
        let from = order.firstIndex(of: home.id)!
        let to = from == 0 ? order.count - 1 : 0
        var expected = order
        expected.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
        manager.moveSpace(home, to: to)
        record("spaces: a dragged space takes its new slot", manager.spaces.map(\.id) == expected)
        record(
            "spaces: a reorder keeps the selected space, its positions on the new slot",
            manager.selectedSpaceID == home.id && manager.spacePagePosition == Double(to)
                && manager.backdropPosition == Double(to),
            "selected \(manager.selectedSpaceID == home.id), page \(manager.spacePagePosition), want \(to)")
        manager.saveNow()
        record(
            "spaces: the new order is what the session file loads",
            SessionStore.load()?.spaces.map(\.id) == expected)
        manager.moveSpace(home, to: from)
        manager.saveNow()
        record("spaces: moving it back restores the order", manager.spaces.map(\.id) == order)

        // a drag that lands after its tab was closed brings nothing back; a favourite dragged into the list lands
        let dragged = BrowserTab(restoring: URL(string: "https://selftest.example.com/dragged")!, pinned: false)
        manager.currentSpace.tabs.append(dragged)
        manager.currentSpace.normalizeTree()
        manager.close(dragged)
        manager.moveTab(dragged, to: .section(.today), at: 0)
        record(
            "spaces: a tab closed mid-drag stays closed when the drag lands",
            !manager.spaces.contains { $0.tabs.contains { $0 === dragged } })
        let favourite = BrowserTab(restoring: URL(string: "https://selftest.example.com/favourite")!, pinned: false)
        manager.currentSpace.tabs.append(favourite)
        manager.currentSpace.normalizeTree()
        manager.promoteEssential(favourite, at: 0)
        manager.demoteEssential(favourite, to: .section(.today), at: 0)
        record(
            "spaces: a favourite dragged into the list joins it",
            manager.currentSpace.tabs.contains { $0 === favourite } && !manager.essentials.contains { $0 === favourite })
        manager.close(favourite)
    }
}
#endif
