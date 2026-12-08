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
    /// ⇧⌘T: tabs you closed yourself, apart from the archive's auto-closed ones, back
    /// where they were rather than just at their url
    static func testReopenClosedTab(manager: TabManager) async {
        let space = manager.currentSpace
        // earlier groups can leave the shared stack at its cap, where a push drops the oldest
        manager.closedTabs.removeAll()
        let before = manager.closedTabs.count
        let tab = manager.newTab(url: nil, select: true)
        await load(tab, html: "<html><title>Closed Tab Test</title><body>x</body></html>")
        let index = space.tabs.firstIndex { $0.id == tab.id } ?? 0
        // the remembered place is a slot among its container's own children, so
        // a tab filed in a folder comes back inside that folder
        let container = space.parent(of: .tab(tab.id)) ?? .section(.today)
        let slot = space.entries(in: container).firstIndex(of: .tab(tab.id)) ?? 0
        try? await Task.sleep(for: .milliseconds(300))

        manager.close(tab)
        record("reopen: closing pushes onto the stack", manager.closedTabs.count == before + 1)
        record(
            "reopen: the entry remembers its space and place",
            manager.closedTabs.first?.spaceID == space.id
                && manager.closedTabs.first?.index == slot
                && manager.closedTabs.first?.folderID == nil)
        record(
            "reopen: the page's session came with it",
            manager.closedTabs.first?.interactionState != nil)

        let reopened = manager.reopenLastClosedTab()
        record("reopen: ⇧⌘T brings a tab back", reopened != nil)
        record("reopen: it lands in the space it left", space.tabs.contains { $0.id == reopened?.id })
        record("reopen: and at the position it left", space.tabs.firstIndex { $0.id == reopened?.id } == index)
        record("reopen: it becomes the selected tab", manager.selectedTabID == reopened?.id)
        record("reopen: the stack pops", manager.closedTabs.count == before)
        if let reopened { manager.close(reopened) }

        // a sleeping tab's session is the one it holds, not its empty stand-in view
        let sleeper = manager.newTab(url: nil, select: false)
        await load(sleeper, html: "<html><title>Sleeper</title><body>z</body></html>")
        sleeper.hibernate()
        manager.close(sleeper)
        record(
            "reopen: a sleeping tab's session comes with it",
            sleeper.isHibernated && manager.closedTabs.first?.interactionState != nil,
            "hibernated=\(sleeper.isHibernated)")
        manager.removeFirstForTesting()

        // a pin that wandered off comes back anchored where it was pinned
        let inbox = URL(string: "https://reopen.selftest.example/inbox")!
        let wandered = BrowserTab(
            restoring: URL(string: "https://reopen.selftest.example/thread")!, pinned: true, pinnedURL: inbox)
        space.tabs.append(wandered)
        space.normalizeTree()
        manager.close(wandered)
        let pin = manager.reopenLastClosedTab()
        record(
            "reopen: a pin away from its anchor keeps the anchor",
            pin?.isPinned == true && pin?.pinnedURL == inbox, pin?.pinnedURL?.path() ?? "no anchor")
        if let pin { manager.close(pin) }

        // an empty stack is a no-op, not a crash
        while manager.removeFirstForTesting() != nil {}
        record("reopen: an empty stack does nothing", manager.reopenLastClosedTab() == nil)
    }
}
#endif
