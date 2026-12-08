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
    /// the wiring, not the model: loading a page in a pinned tab ends with that tab
    /// showing a shorter name
    static func testTidyTitleWiring(manager: TabManager) async {
        guard Intelligence.isReady else {
            note("tidy wiring: no on-device model here, skipping")
            return
        }
        let defaults = UserDefaults.standard
        let wasEnabled = defaults.object(forKey: Intelligence.tidyTitlesKey)
        defaults.set(true, forKey: Intelligence.tidyTitlesKey)
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            defaults.set(wasEnabled, forKey: Intelligence.tidyTitlesKey)
            manager.close(tab)
            manager.selectedTabID = previous
        }

        // an ordinary Today tab is deliberately left alone
        let long = "Fix: WKWebView doesn't fire didFinish when loading local HTML - Stack Overflow"
        // the shared load() helper serves from selftest.example — that's the URL
        // the tab actually carries, so it's the URL names key off
        let url = URL(string: "https://selftest.example/")!
        TabNameStore.shared.setGenerated(nil, for: url)
        await load(tab, html: "<html><title>\(long)</title><body>hello</body></html>")
        try? await Task.sleep(for: .seconds(3))
        record(
            "tidy wiring: an ordinary tab keeps its page title",
            TabNameStore.shared.generated(for: tab.url) == nil)

        // pinned, it earns a short name without reloading: the title settled before the
        // pin, so the pin itself must ask for the name
        manager.togglePin(tab)
        var named: String?
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(400))
            if let name = TabNameStore.shared.generated(for: url) {
                named = name
                break
            }
        }
        let sawNavigation = manager.history.entries.contains { $0.url == url }
        record(
            "tidy wiring: a pinned tab gets a shorter name", named != nil,
            named
                ?? "never renamed (pinned=\(tab.isPinned) navigated=\(sawNavigation) "
                    + "tabURL=\(tab.url?.absoluteString ?? "nil") title=\(tab.title))")
        if let named {
            record(
                "tidy wiring: and the tab shows it",
                tab.displayTitle == named, tab.displayTitle)
            record("tidy wiring: which is shorter than the page's own", named.count < long.count)
        }

        // unpinning keeps the name: it belongs to the page, not to the pin.
        // (checked before "Use Page Title" clears it below)
        if named != nil {
            manager.togglePin(tab)
            record(
                "tidy wiring: a name survives being moved back to Today",
                !tab.isPinned && TabNameStore.shared.generated(for: url) == named,
                "pinned=\(tab.isPinned) name=\(TabNameStore.shared.generated(for: url) ?? "nil")")
            record(
                "tidy wiring: and the row still shows it",
                tab.displayTitle == named, tab.displayTitle)
            manager.togglePin(tab)
        }

        // and putting it back is one call
        manager.usePageTitle(for: tab)
        record(
            "tidy wiring: 'Use Page Title' puts the page title back",
            TabNameStore.shared.generated(for: url) == nil)

        // the settle path still works too: a pinned tab navigating to a new
        // page gets its name when that page's title arrives
        let url2 = URL(string: "https://tidy.selftest.example/second")!
        TabNameStore.shared.setGenerated(nil, for: url2)
        tab.webView.loadHTMLString(
            "<html><title>\(long)</title><body>second</body></html>", baseURL: url2)
        var namedOnSettle: String?
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(400))
            if let name = TabNameStore.shared.generated(for: url2) {
                namedOnSettle = name
                break
            }
        }
        record(
            "tidy wiring: a pinned tab is still named when a title settles",
            namedOnSettle != nil, namedOnSettle ?? "never renamed")

        // a page whose title churns while it loads and which then rewrites its own URL, as
        // YouTube does: four titles in two seconds, then the player appends parameters
        let churnBase = "https://churn.selftest.example/watch?v=abc123"
        let churn = URL(string: churnBase)!
        TabNameStore.shared.setGenerated(nil, for: churn)
        let churnTab = manager.newTab(url: nil, select: false)
        churnTab.webView.loadHTMLString(
            "<html><title>New Tab</title><body>x</body></html>", baseURL: churn)
        try? await Task.sleep(for: .milliseconds(500))
        manager.togglePin(churnTab)
        // title churn, exactly the shape YouTube produces
        for stage in ["(14) \(long)", "YouTube", long] {
            churnTab.webView.evaluateJavaScript("document.title = \(jsString(stage))") { _, _ in }
            try? await Task.sleep(for: .milliseconds(350))
        }
        // …then the page rewrites its own URL, as a video player does
        churnTab.webView.evaluateJavaScript(
            "history.replaceState(null, '', '\(churnBase)&pp=ygUDYXJj&t=42s')") { _, _ in }
        var churnName: String?
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            churnName = TabNameStore.shared.generated(for: churnTab.url)
            if churnName != nil { break }
        }
        record(
            "tidy wiring: a churning title that rewrites its URL still gets named",
            churnName != nil,
            churnName ?? "never renamed (url=\(churnTab.url?.absoluteString ?? "nil")) — "
                + manager.tidyTrail.suffix(4).joined(separator: " / "))

        // a page already named from this exact title is never asked about again
        if churnName != nil {
            // let any rename still in flight land first, or the churn test's answer counts as ours
            try? await Task.sleep(for: .seconds(2))
            let asksBefore = manager.tidyTrail.filter { $0.hasPrefix("asking for:") }.count
            manager.requestTidyName(for: churnTab)
            try? await Task.sleep(for: .seconds(2))
            let asksAfter = manager.tidyTrail.filter { $0.hasPrefix("asking for:") }.count
            record(
                "tidy wiring: a page already named from this title isn't asked again",
                asksAfter == asksBefore
                    && manager.tidyTrail.contains { $0.contains("already named") },
                "asks \(asksBefore) → \(asksAfter); trail: "
                    + manager.tidyTrail.suffix(3).joined(separator: " / "))
        }
        manager.close(churnTab)
    }

    /// a JS string literal for embedding in evaluateJavaScript
    private static func jsString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data()
        let array = String(data: data, encoding: .utf8) ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }
}
#endif
