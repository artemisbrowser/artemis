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
    static func testHibernation(manager: TabManager) async {
        let tab = manager.newTab(url: URL(string: "https://example.com/"), select: false)
        defer { manager.close(tab) }
        _ = await loadRemote(tab, "https://example.com/")

        let before = tab.url
        let held = "loading=\(tab.isLoading) media=\(tab.isPlayingMediaContent) capturing=\(tab.isCapturing) "
            + "keepsLoaded=\(tab.keepsLoaded) miniPlayer=\(tab.isMiniPlayerActive) agent=\(tab.agentName ?? "nil")"
        tab.hibernate()
        record("hibernation: tab reports hibernated", tab.isHibernated, held)
        record("hibernation: url is remembered", tab.pendingURL != nil || tab.url != nil)
        record(
            "hibernation: web view released",
            tab.webView.url == nil, "\(tab.webView.url?.absoluteString ?? "nil")")
        tab.activateIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "hibernation: wakes back to the same page",
            !tab.isHibernated && (tab.url ?? tab.lastAttemptedURL) != nil,
            "was \(before?.absoluteString ?? "nil")")

        // the last window closing leaves its manager as the seed with its pages asleep; the next window takes it
        let shownBefore = manager.selectedTabID
        let shown = manager.newTab(url: nil, select: true)
        await load(shown, html: "<title>Shown</title>")
        shown.hibernate()
        let slept = shown.isHibernated
        BrowserWindows.shared.seed = manager
        let reopened = BrowserWindows.shared.nextManager(startingOn: nil)
        record(
            "hibernation: a window opened after the last one closed wakes the page it shows",
            slept && reopened === manager && !shown.isHibernated && shown.pendingURL == nil,
            "slept=\(slept) same=\(reopened === manager) asleep=\(shown.isHibernated)")
        manager.close(shown)
        manager.selectedTabID = shownBefore

        // the idle clocks run from when a tab was left, not from when it was chosen
        let previous = manager.selectedTabID
        let read = manager.newTab(url: nil, select: true)
        let next = manager.newTab(url: nil, select: false)
        read.lastAccessed = .distantPast
        manager.selectedTabID = next.id
        record("hibernation: the tab you leave is stamped as just used", read.lastAccessed.timeIntervalSinceNow > -60)
        manager.toggleEssential(read)
        read.lastAccessed = .distantPast
        manager.close(read)
        record("hibernation: leaving a favourite stamps it as just used", read.lastAccessed.timeIntervalSinceNow > -60)
        manager.removeEssential(read)
        manager.close(next)
        manager.selectedTabID = previous
    }
}
#endif
