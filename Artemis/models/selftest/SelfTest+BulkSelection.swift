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
    /// acting on several tabs at once: the verbs that take a ⌘/⇧-click selection
    static func testBulkSelection(manager: TabManager) async {
        let previousSpace = manager.selectedSpaceID
        let space = manager.currentSpace
        let before = space.tabs.count
        let made = (0..<3).map { i in
            manager.newTab(url: URL(string: "https://bulk\(i).selftest.example/"), select: false)
        }
        defer {
            manager.clearSelection()
            for tab in made where space.tabs.contains(where: { $0.id == tab.id }) {
                manager.close(tab)
            }
            manager.selectedSpaceID = previousSpace
        }
        manager.clearSelection()
        for tab in made { manager.selection.insert(tab.id) }
        let selectedIDs: [BrowserTab.ID] = manager.selectedTabs.map(\.id)
        let expectedIDs: [BrowserTab.ID] = space.tabs.filter { made.contains($0) }.map(\.id)
        record(
            "bulk: the selection reads back in list order", selectedIDs == expectedIDs,
            "\(selectedIDs.count) selected")

        manager.setPinnedForSelection(true)
        record("bulk: pinning takes the whole selection", made.allSatisfy(\.isPinned))
        record("bulk: acting clears the selection", manager.selection.isEmpty)

        for tab in made { manager.selection.insert(tab.id) }
        manager.setPinnedForSelection(false)
        record("bulk: unpinning takes it back", made.allSatisfy { !$0.isPinned })
        record(
            "bulk: and keeps their order",
            space.tabs.filter { made.contains($0) }.map(\.id) == expectedIDs)

        for tab in made { manager.selection.insert(tab.id) }
        manager.setMutedForSelection(true)
        record("bulk: muting takes the whole selection", made.allSatisfy(\.isMuted))
        for tab in made { manager.selection.insert(tab.id) }
        manager.setMutedForSelection(false)
        record("bulk: unmuting takes it back", made.allSatisfy { !$0.isMuted })

        // closing several tabs is one act, so one ⇧⌘T brings the lot back
        for tab in made { manager.selection.insert(tab.id) }
        manager.closeSelection()
        record(
            "bulk: closing removes every selected tab",
            space.tabs.count == before, "\(space.tabs.count) vs \(before)")
        let acts = manager.closedTabs.prefix(3).map(\.act)
        record(
            "bulk: they land on the undo stack as one group", acts.allSatisfy { $0 === acts.first },
            "\(acts.count) closed")

        manager.reopenLastClosedTab()
        record(
            "bulk: one undo brings the whole group back",
            space.tabs.count == before + 3, "\(space.tabs.count) vs \(before + 3)")
        record(
            "bulk: and the group leaves the stack together",
            !manager.closedTabs.contains { $0.act === acts.first })

        // an act comes back in its order, and whole however big: the stack drops older acts instead
        func unloaded(_ count: Int, _ name: String) -> [BrowserTab] {
            let tabs = (0..<count).map { i in
                BrowserTab(restoring: URL(string: "https://bulk-\(name)\(i).selftest.example/")!, pinned: false)
            }
            space.tabs += tabs
            space.normalizeTree()
            return tabs
        }
        func closeTogether(_ tabs: [BrowserTab]) -> ClosedAct? {
            for tab in tabs { manager.selection.insert(tab.id) }
            manager.closeSelection()
            return manager.closedTabs.first?.act
        }
        let trio = unloaded(3, "order")
        let order = trio.compactMap(\.pendingURL)
        _ = closeTogether(trio)
        manager.reopenLastClosedTab()
        let back = space.tabs.compactMap(\.lastAttemptedURL).filter { order.contains($0) }
        record(
            "bulk: the group comes back in the order it had", back == order,
            back.compactMap { $0.host() }.joined(separator: " "))
        let older = closeTogether(unloaded(2, "older"))
        let act = closeTogether(unloaded(30, "act"))
        let whole = manager.closedTabs.filter { $0.act === act }.count
        let olderLeft = manager.closedTabs.filter { $0.act === older }.count
        record(
            "bulk: an act bigger than the stack stays whole, and an older one leaves whole",
            whole == 30 && (olderLeft == 0 || olderLeft == 2), "\(whole) of 30, \(olderLeft) of 2")
        manager.closedTabs.removeAll { $0.act === act || $0.act === older }

        // closing the shown tab with others wakes only what is left selected, not each in turn
        let asleep = unloaded(3, "asleep")
        let shownBefore = manager.selectedTabID
        manager.selectedTabID = asleep[0].id
        let slept = closeTogether(asleep)
        record(
            "bulk: closing the shown tab with the rest wakes none of the rest",
            asleep.dropFirst().allSatisfy { $0.pendingURL != nil })
        manager.closedTabs.removeAll { $0.act === slept }
        manager.selectedTabID = shownBefore

        // an incognito window emptied by a bulk close stays open; closed, it falls back onto spaces[0] and leaves it alone
        let probe = Space(name: "Probe", icon: "circle.fill")
        let untouched = BrowserTab(restoring: URL(string: "https://bulk-probe.selftest.example/")!, pinned: false)
        probe.tabs = [untouched]
        probe.normalizeTree()
        manager.spaces.insert(probe, at: 0)
        let incognito = makeIncognito(from: manager)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BrowserWindows.shared.register(incognito, for: window)
        incognito.newTab(select: false)
        incognito.selection = Set(incognito.currentSpace.tabs.map(\.id))
        incognito.closeSelection()
        let stayed = BrowserWindows.shared.manager(for: window) === incognito && incognito.privateSpace?.tabs.isEmpty == true
        window.close()
        await settle { incognito.privateSpace == nil }
        record(
            "bulk: an incognito window closed with all its pages leaves the shared spaces as they were",
            stayed && incognito.privateSpace == nil && probe.selectedTabID == nil && untouched.pendingURL != nil,
            "stayed=\(stayed) closed=\(incognito.privateSpace == nil) selected=\(probe.selectedTabID != nil)")
        manager.deleteSpace(probe)

        // tidy up whatever came back
        for tab in space.tabs.filter({ ($0.url ?? $0.lastAttemptedURL ?? $0.pendingURL)?.host()?
            .hasPrefix("bulk") == true })
        {
            manager.close(tab)
        }
        while let closed = manager.closedTabs.first,
            closed.url.host()?.hasPrefix("bulk") == true
        {
            manager.removeFirstForTesting()
        }
    }
}
#endif
