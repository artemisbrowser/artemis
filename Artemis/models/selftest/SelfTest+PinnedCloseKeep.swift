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
    /// Arc's pinned-tab pair: "–" closes the page but keeps the pin (the tab
    /// goes dormant at its pinned URL), "✕" removes the pin outright, and ⌘W on
    /// an open pinned tab means "–", never delete-the-pin.
    static func testPinnedCloseKeep(manager: TabManager) async {
        let previous = manager.selectedTabID
        let url = URL(string: "https://pinned.selftest.example/page")!
        let tab = manager.newTab(url: nil, select: true)
        await load(tab, html: "<html><title>Pinned page</title><body>hi</body></html>")
        manager.togglePin(tab)
        record("pinned: tab is pinned and open",
            tab.isPinned && tab.pendingURL == nil && tab.pinnedURL != nil)
        let anchor = tab.pinnedURL

        manager.closeAndKeepPinned(tab)
        record("pinned: – keeps the pin", tab.isPinned)
        record("pinned: – makes the tab dormant at its anchor",
            tab.pendingURL == anchor,
            "pending=\(tab.pendingURL?.absoluteString ?? "nil")")
        record("pinned: – keeps the row in the space",
            manager.currentSpace.tabs.contains { $0.id == tab.id })
        record("pinned: – moves selection off the closed page",
            manager.selectedTabID != tab.id)
        record("pinned: – releases the page", tab.webView.url == nil)

        // ⌘W on an open pinned tab is "close and keep pinned", not delete. selftest.example
        // never resolves, so dormancy clearing and a load being attempted is what's provable
        _ = url
        manager.selectedTabID = tab.id
        tab.activateIfNeeded()
        record("pinned: selecting a dormant pin wakes it", tab.pendingURL == nil)
        try? await Task.sleep(for: .milliseconds(300))
        manager.closeSelectedTab()
        record("pinned: ⌘W keeps the pin", tab.isPinned
            && manager.currentSpace.tabs.contains { $0.id == tab.id })
        record("pinned: ⌘W leaves the tab dormant", tab.pendingURL != nil)

        // ✕ removes the pin and files it in the archive
        manager.close(tab)
        record("pinned: ✕ removes the pinned tab",
            !manager.currentSpace.tabs.contains { $0.id == tab.id })
        record("pinned: ✕ files the pin in the archive",
            manager.archive.entries.contains { $0.url == anchor })

        // a pinned split is one pin: − sleeps every pane and keeps the split;
        // ✕ on a dormant pane archives that pane and leaves the rest pinned
        let panes = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        for (i, pane) in panes.enumerated() {
            await load(pane, html: "<html><title>Pane \(i)</title><body>hi</body></html>")
        }
        if let group = manager.createSplit(panes, anchor: panes[0]) {
            let space = manager.currentSpace
            let isSplit = { space.splitGroups.contains { $0.id == group.id } }
            manager.togglePin(group)
            record("pinned split: pinning moves every pane, still split",
                panes.allSatisfy(\.isPinned) && isSplit())
            manager.selectedTabID = panes[1].id
            manager.closeSelectedTab()
            record("pinned split: ⌘W sleeps every pane at its pin",
                panes.allSatisfy { $0.isPinned && $0.pendingURL != nil })
            record("pinned split: ⌘W keeps it one whole split",
                isSplit() && group.leafCount == 3)
            record("pinned split: ⌘W moves selection off the split",
                manager.selectedTabID.map(group.contains) != true)
            let archived = manager.archive.entries.count
            manager.requestClose(panes[2])
            record("pinned split: ✕ on a dormant pane archives just that pane",
                !space.tabs.contains { $0.id == panes[2].id }
                    && manager.archive.entries.count == archived + 1)
            record("pinned split: closing a pane keeps the rest a pinned split",
                isSplit() && group.leafCount == 2 && panes[0].isPinned && panes[1].isPinned)
            manager.togglePin(group)
            record("split: unpinning moves the split as one",
                isSplit() && !panes[0].isPinned && !panes[1].isPinned)
            manager.requestClose(panes[1])
            record("split: ✕ on the last but one pane leaves the other a plain tab",
                !isSplit() && space.tabs.contains { $0.id == panes[0].id })
        } else {
            record("pinned split: three loaded tabs make a split", false)
        }
        panes.forEach { manager.close($0) }

        // a link dropped into the pinned section becomes a pinned tab at the drop position,
        // loading in the background (the sidebar's dropDestination routes here)
        let droppedURL = URL(string: "https://drop.selftest.example/article")!
        let dropped = manager.addTab(from: droppedURL, to: .section(.pinned), at: 0)
        record("pinned: a dropped link lands pinned at the top",
            dropped.isPinned && manager.currentSpace.pinnedTabs.first?.id == dropped.id)
        record("pinned: a dropped link doesn't steal selection",
            manager.selectedTabID != dropped.id)
        record("pinned: a dropped link is anchored to its url",
            dropped.pinnedURL == droppedURL)
        manager.close(dropped)

        // a successor, or an empty space's first choice, is never a dormant pin; a lazy tab counts
        let home = manager.currentSpace
        let scratch = manager.createSpace(
            name: "Pinned Scratch", icon: "pin", appearance: SpacePreset.all[1].appearance, profileID: home.profileID)
        scratch.tabs.forEach { manager.close($0) }
        let openPin = manager.newTab(url: nil, select: true)
        await load(openPin, html: "<html><title>Open pin</title><body>hi</body></html>")
        manager.togglePin(openPin)
        let pinURL = URL(string: "https://dormant.selftest.example/")!
        let dormant = BrowserTab(restoring: pinURL, pinned: true, pinnedURL: pinURL)
        let lazy = BrowserTab(restoring: URL(string: "https://lazy.selftest.example/")!, pinned: false)
        scratch.tabs += [dormant, lazy]
        scratch.normalizeTree()
        manager.selectedTabID = openPin.id
        manager.closeAndKeepPinned(openPin)
        record("pinned: – lands on a lazy Today tab and wakes it, not on an empty space",
            manager.selectedTabID == lazy.id && lazy.pendingURL == nil,
            "selected=\(manager.selectedTab?.displayTitle ?? "nil")")
        lazy.lastAccessed = .distantPast
        manager.selectSpace(home)
        record("lifecycle: leaving a space stamps the tab it showed", lazy.lastAccessed.timeIntervalSinceNow > -60)
        manager.selectSpace(scratch)
        manager.close(lazy)
        record("pinned: closing the last open tab leaves dormant pins unselected", manager.selectedTabID == nil)
        manager.selectSpace(home)
        manager.selectSpace(scratch)
        record("pinned: returning to an empty space loads none of its dormant pins",
            scratch.selectedTabID == nil && dormant.pendingURL != nil && openPin.pendingURL != nil)
        manager.selectSpace(home)
        manager.deleteSpace(scratch)

        // ✕ and – go back to the tab shown before; here the nearest is always another
        let recency = manager.createSpace(
            name: "Recency Scratch", icon: "clock", appearance: SpacePreset.all[1].appearance, profileID: home.profileID)
        recency.tabs.forEach { manager.close($0) }
        let rows = (0..<4).map { BrowserTab(restoring: URL(string: "https://recency\($0).selftest.example/")!, pinned: false) }
        recency.tabs += rows
        recency.normalizeTree()
        for i in [3, 0, 1] { manager.selectedTabID = rows[i].id }
        manager.close(rows[1])
        let closedTo = manager.selectedTabID
        let pin = manager.newTab(url: nil, select: true)
        await load(pin, html: "<html><title>Recency pin</title><body>hi</body></html>")
        manager.togglePin(pin)
        manager.selectedTabID = rows[2].id
        manager.selectedTabID = pin.id
        manager.closeAndKeepPinned(pin)
        record("closing: ✕ and – go back to the tab shown before, not the nearest",
            closedTo == rows[0].id && manager.selectedTabID == rows[2].id,
            "\(rows.firstIndex { $0.id == closedTo }.map(String.init) ?? "nil") \(manager.selectedTab?.displayTitle ?? "nil")")
        manager.selectSpace(home)
        manager.deleteSpace(recency)
        manager.selectedTabID = previous
    }
}
#endif
