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
    /// the sidebar row draws a tab's display name, not the page's raw title, read off
    /// the real rendered sidebar
    static func testSidebarShowsNames(manager: TabManager) {
        let url = URL(string: "https://render.selftest.example/page")!
        let pageTitle = "A very long raw page title that nobody wants to read - Example"
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab) }
        tab.webView.loadHTMLString(
            "<html><title>\(pageTitle)</title><body>x</body></html>", baseURL: url)
        manager.togglePin(tab)
        manager.rename(tab, to: "Renamed In Sidebar")

        // SwiftUI builds an accessibility tree only for a live assistive client, so compare
        // pixels: a row drawing the name differs from the unnamed one
        let named = renderRow(tab: tab, manager: manager)
        manager.usePageTitle(for: tab)
        let unnamed = renderRow(tab: tab, manager: manager)
        guard let named, let unnamed else {
            note("sidebar: row wouldn't render; name-rendering check skipped")
            return
        }
        record(
            "sidebar: the row draws the tab's name, not the page title",
            named != unnamed,
            "named \(named.count)B vs unnamed \(unnamed.count)B")

        // a name at rest is plain text, with no gradient mask left over from the animation
        let settled = render(
            RenamingTitle(
                title: "A tab name long enough to reach the end",
                renameToken: "A tab name long enough to reach the end",
                identity: "https://render.selftest.example/", fontSize: 13, ink: .white))
        let plain = render(
            Text("A tab name long enough to reach the end")
                .font(.system(size: 13))
                .lineLimit(1)
                .foregroundStyle(Color.white))
        record(
            "sidebar: a settled name is drawn plainly, with no fade at its end",
            settled != nil && settled == plain,
            settled == plain ? "identical" : "differs from plain text")

        // the rename animation breaks the name into particles that travel right and thin
        // out; inequality alone would pass letters merely rotating in place
        let early = dustStats(progress: 0.25)
        let late = dustStats(progress: 0.75)
        let spent = dustStats(progress: 1.0)
        note("dust: early lit=\(early.lit) meanX=\(Int(early.meanX)) · "
            + "late lit=\(late.lit) meanX=\(Int(late.meanX)) · spent lit=\(spent.lit)")
        record(
            "dust: the particles travel to the right",
            late.meanX > early.meanX + 8,
            "mean x \(Int(early.meanX)) → \(Int(late.meanX))")
        record(
            "dust: the name thins out as it goes",
            late.lit < early.lit && early.lit > 0,
            "lit \(early.lit) → \(late.lit)")
        record(
            "dust: nothing is left behind at the end", spent.lit == 0, "\(spent.lit) lit")
    }
}
#endif
