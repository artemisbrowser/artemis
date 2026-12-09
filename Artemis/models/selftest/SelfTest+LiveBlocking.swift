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
    /// end-to-end: a blocked request must fail inside a live page. first a one-rule list
    /// (does WebKit blocking reach our web views?), then the real EasyList set (does the
    /// converted ruleset catch a known ad host?)
    static func testLiveBlocking() async {
        await testBlocklistSchedule()
        let blocker = ContentBlocker.shared
        let wasEnabled = blocker.isEnabled
        blocker.isEnabled = true
        defer { blocker.isEnabled = wasEnabled }

        let tab = BrowserTab()
        guard await loadRemote(tab, "https://example.com/") else {
            record("blocker: live request blocked", false, "control page wouldn't load (offline?)")
            return
        }

        // --- half one: a hand-made rule
        // built through the converter's own Codable types; the blocked host must resolve, or
        // a DNS failure would pass as a block
        let probeRule = ContentRule(
            trigger: .init(urlFilter: "^https?://([^/]+\\.)?example\\.org"),
            action: .init(type: "block"))
        var handmade: WKContentRuleList?
        if let data = try? JSONEncoder().encode([probeRule]),
            let json = String(data: data, encoding: .utf8) {
            do {
                handmade = try await WKContentRuleListStore.default()?.compileContentRuleList(
                    forIdentifier: "artemis-selftest-probe", encodedContentRuleList: json)
                record("blocker: probe list compiles", handmade != nil)
            } catch {
                record("blocker: probe list compiles", false, error.localizedDescription)
            }
        } else {
            record("blocker: probe list compiles", false, "couldn't encode the probe rule")
        }
        if let handmade {
            SharedWebContent.userContentController(for: Profile.defaultID).add(handmade)
            // rule lists only apply to navigations started after they're installed
            _ = await loadRemote(tab, "https://example.com/?after-install=1")
            let probed = await probe(tab.webView, urls: [
                "ad": "https://example.org/?selftest-probe=1",
                "control": "https://example.com/?selftest=1",
            ])
            record(
                "blocker: WebKit blocking reaches our web views",
                probed["ad"] == "blocked", "got \(probed["ad"] ?? "?")")
            record(
                "blocker: control request unaffected", probed["control"] == "ok",
                "got \(probed["control"] ?? "?")")
            SharedWebContent.userContentController(for: Profile.defaultID).remove(handmade)
            try? await WKContentRuleListStore.default()?.removeContentRuleList(
                forIdentifier: "artemis-selftest-probe")
        }

        // --- half two: the real converted lists
        await blocker.updateLists(force: false)
        record("blocker: rules installed", blocker.ruleCount > 0, "\(blocker.ruleCount) rules")
        let shipped = ["easylist", "easyprivacy"].compactMap {
            try? String(
                contentsOf: blocker.cacheURL(Blocklist(id: $0, name: "", detail: "", url: URL(string: "https://example.com")!)),
                encoding: .utf8)
        }
        let (here, apart) = await Task.detached {
            (
                FilterConverter.convert(shipped, extraExceptions: ContentBlocker.siteFixes),
                ContentBlocker.builtByHelper(shipped, pages: nil, kind: .ads, qos: .userInitiated)
            )
        }.value
        record(
            "blocker: the helper compiles the shipped lists byte for byte as the app converts them",
            shipped.count == 2 && apart?.identifiers == [ContentBlocker.identifier(of: here.json, .ads)]
                && apart?.counts.ruleCount == here.ruleCount && apart?.counts.droppedCount == here.droppedCount
                && apart?.counts.overCeilingCount == here.overCeilingCount,
            "\(shipped.count) lists, \(here.ruleCount) rules, "
                + (apart.map { "\($0.identifiers) vs \(ContentBlocker.identifier(of: here.json, .ads))" } ?? "helper failed"))
        note(blocker.statusLine)
        _ = await loadRemote(tab, "https://example.com/?real=1")
        // EasyList targets the ad subdomains, not the doubleclick.net apex
        let real = await probe(tab.webView, urls: [
            "doubleclick": "https://ad.doubleclick.net/ad.js",
            "googlesyndication": "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
            "control": "https://example.com/?selftest=2",
        ])
        record(
            "blocker: doubleclick blocked by the real lists",
            real["doubleclick"] == "blocked", "got \(real["doubleclick"] ?? "?")")
        record(
            "blocker: adsbygoogle blocked by the real lists",
            real["googlesyndication"] == "blocked", "got \(real["googlesyndication"] ?? "?")")
        record("blocker: ordinary request still loads", real["control"] == "ok",
            "got \(real["control"] ?? "?")")

        // the ledger behind an extension's "blocked on this page" panel: WebKit
        // reports every rule-list result per subresource, and each block lands here
        record(
            "blocker: the tab ledger records what was blocked",
            tab.blockedRequests.count >= 2, "\(tab.blockedRequests.count) entries")
        let tracked = await probe(tab.webView, urls: [
            "tracker": "https://sb.scorecardresearch.com/beacon.js"
        ])
        record(
            "blocker: a privacy-list host is bucketed as a tracker",
            tab.blockedRequests.contains { $0.isTracker },
            "probe said \(tracked["tracker"] ?? "?"), "
                + "\(tab.blockedRequests.filter(\.isTracker).count) tracker entries")

        await testBlockingSwitches(tab)
        await testAdultHistory()
        // settles the lists on what the server serves now
        await blocker.updateLists(force: true)

        if let manager = ExtensionManager.shared.tabManager {
            let open = manager.newTab(url: nil, select: true)
            _ = await loadRemote(open, "https://example.com/?kept=1")
            _ = try? await open.webView.evaluateJavaScript("window.__kept = 1")
            await blocker.updateLists(force: true)
            try? await Task.sleep(for: .seconds(1))
            for _ in 0..<50 where open.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            let kept = (try? await open.webView.evaluateJavaScript("window.__kept")) as? Int
            record("blocker: an update that changes no rule reloads no page", kept == 1, kept == 1 ? "kept" : "reloaded")
            manager.close(open)
            await testRuleSwapReloads(manager)
        }

        // launch must reuse the rules WebKit already holds, not re-convert 3.5MB of filters
        let start = Date()
        let reused = await blocker.installPreviouslyCompiled()
        let elapsed = Date().timeIntervalSince(start)
        record("blocker: reuses already-compiled rules", reused)
        record(
            "perf: reinstalling compiled rules under 500ms", reused && elapsed < 0.5, ms(elapsed))
    }
}
#endif
