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
    /// The commands behind Arc's keyboard map — the keys themselves are menu
    /// declarations AppKit owns, but what they call is ours to prove.
    static func testArcCommands(manager: TabManager) async {
        let previousSpace = manager.selectedSpaceID

        // ⌘⇧C: a link you copy to send someone shouldn't carry who sent you
        let tracked = URL(
            string: "https://example.com/article?id=7&utm_source=news&fbclid=xyz")!
        let cleaned = URLInput.withoutTrackingParameters(tracked)
        record("copy: tracking parameters are stripped",
            cleaned.absoluteString == "https://example.com/article?id=7",
            cleaned.absoluteString)
        let video = URLInput.withoutTrackingParameters(
            URL(string: "https://www.youtube.com/watch?v=abc123&si=xyz&pp=q")!)
        record("copy: a site's own trackers are stripped on that site",
            video.absoluteString == "https://www.youtube.com/watch?v=abc123", video.absoluteString)
        let plain = URL(string: "https://example.com/watch?v=abc123")!
        record("copy: a link that isn't tracking is left exactly alone",
            URLInput.withoutTrackingParameters(plain) == plain)
        let left = ["https://www.googleadservices.com/pagead/aclk?gclid=1&sig=2", "http://localhost:3000/?utm_source=a"].compactMap(URL.init)
        record("copy: a signed ad link and a local address are left exactly alone",
            left.count == 2 && left.allSatisfy { URLInput.withoutTrackingParameters($0) == $0 })
        let shared = URL(string: "https://example.com/?" + (URLInput.clickIDs + ["mkt_tok", "utm_id"]).map { "\($0)=1" }.joined(separator: "&"))!
        record("copy: every id taken out as you browse goes from a copy too, and so does mkt_tok",
            URLInput.withoutTrackingParameters(shared).absoluteString == "https://example.com/")
        let place = URL(string: "https://maps.example.com/?cid=123&si=4&pp=5&share_id=6")!
        record("copy: those names elsewhere are the page, and stay",
            URLInput.withoutTrackingParameters(place) == place)
        let signed = URLInput.withoutTrackingParameters(
            URL(string: "https://example.com/p?q=a%2Bb%26c&sig=x%2Fy%3D&utm_source=z")!)
        record("copy: what stays keeps its exact encoding, so a + or signature means the same",
            signed.absoluteString == "https://example.com/p?q=a%2Bb%26c&sig=x%2Fy%3D", signed.absoluteString)

        // ⌘1–⌘8: the Nth row of the sidebar, favourites first
        let first = manager.newTab(url: URL(string: "https://one.selftest.example/")!, select: false)
        let second = manager.newTab(url: URL(string: "https://two.selftest.example/")!, select: false)
        let rows = manager.essentials + manager.currentSpace.visibleRows.compactMap(\.tabs.first)
        if let index = rows.firstIndex(where: { $0.id == second.id }) {
            manager.selectSidebarItem(at: index)
            record("shortcuts: ⌘N selects the Nth sidebar row",
                manager.selectedTabID == second.id)
        }
        manager.selectSidebarItem(at: 9999)
        record("shortcuts: a row number past the end does nothing",
            manager.selectedTabID == second.id)

        // a favourite shown over `second`: Next then Previous Tab come back to it
        manager.toggleEssential(first)
        manager.selectedTabID = second.id
        manager.selectedTabID = first.id
        manager.selectNextTab()
        let next = manager.selectedTab
        manager.selectPreviousTab()
        record("shortcuts: Next then Previous Tab from a favourite come back to it",
            manager.selectedTabID == first.id && next?.id != first.id,
            "next \(next?.isEssential == true ? "favourite" : "tab") back \(manager.selectedTabID == first.id)")
        manager.toggleEssential(first)

        // a pinned tab on screen while its section is hidden: Next and Previous Tab still move
        manager.togglePin(first)
        manager.setPinnedCollapsed(manager.currentSpace, true)
        manager.selectedTabID = first.id
        manager.selectNextTab()
        let forward = manager.selectedTabID
        manager.selectedTabID = first.id
        manager.selectPreviousTab()
        let back = manager.selectedTabID
        manager.setPinnedCollapsed(manager.currentSpace, false)
        manager.togglePin(first)
        record("shortcuts: Next and Previous Tab move from a pinned tab while pinned tabs are hidden",
            forward != first.id && back != first.id, "moved \(forward != first.id) \(back != first.id)")

        // ⌃⇥: back to the tab you were on before this one
        manager.selectedTabID = first.id
        manager.selectedTabID = second.id
        manager.tabSwitcher.begin()
        record("shortcuts: ⌃⇥ goes back to the previous tab",
            manager.selectedTabID == first.id,
            manager.selectedTab?.displayTitle ?? "nil")

        // ⌘⌥←/→: step between spaces, clamped at the ends
        if manager.spaces.count > 1 {
            manager.selectSpace(at: 0)
            manager.cycleSpace(by: 1)
            record("shortcuts: ⌘⌥→ moves to the next space",
                manager.selectedSpaceID == manager.spaces[1].id)
            manager.cycleSpace(by: -1)
            record("shortcuts: ⌘⌥← moves back",
                manager.selectedSpaceID == manager.spaces[0].id)
            manager.cycleSpace(by: -1)
            record("shortcuts: cycling stops at the first space",
                manager.selectedSpaceID == manager.spaces[0].id)
        }

        // ⌘⇧K: clear the Today tabs, keeping the pinned ones and the one on
        // screen — and filing the rest in the archive rather than binning them
        let keep = manager.newTab(url: URL(string: "https://keep.selftest.example/")!, select: false)
        manager.togglePin(keep)
        let onScreen = manager.newTab(
            url: URL(string: "https://onscreen.selftest.example/")!, select: true)
        let doomed = manager.newTab(url: URL(string: "https://doomed.selftest.example/")!, select: false)
        manager.rename(doomed, to: "SelfTest Doomed")
        let archivedBefore = manager.archive.entries.count
        manager.clearTodayTabs()
        record("shortcuts: ⌘⇧K clears the space's Today tabs",
            !manager.currentSpace.tabs.contains { $0.id == doomed.id })
        record("shortcuts: ⌘⇧K keeps pinned tabs",
            manager.currentSpace.tabs.contains { $0.id == keep.id })
        record("shortcuts: ⌘⇧K keeps the tab you're looking at",
            manager.currentSpace.tabs.contains { $0.id == onScreen.id })
        record("shortcuts: cleared tabs go to the archive, not away",
            manager.archive.entries.count > archivedBefore)
        record("shortcuts: and they can be brought back",
            !manager.closedTabs.isEmpty)
        record("shortcuts: a cleared tab is filed with the name you gave it",
            manager.archive.entries.contains { $0.name == "SelfTest Doomed" })

        // duplicate: a second copy, original untouched
        if let copy = manager.duplicateTab(onScreen) {
            record("shortcuts: duplicate makes a second copy of the page",
                copy.id != onScreen.id
                    && copy.url == onScreen.url
                    && manager.currentSpace.tabs.contains { $0.id == onScreen.id },
                copy.url?.absoluteString ?? "nil")
            manager.close(copy)
        }

        manager.close(onScreen)
        manager.close(keep)
        manager.close(first)
        manager.close(second)
        if let space = manager.spaces.first(where: { $0.id == previousSpace }) {
            manager.selectSpace(space)
        }
    }
}
#endif
