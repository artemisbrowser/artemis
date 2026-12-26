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
    /// per-site choices on a live page: a tracker request, an ad request, an ad element and a cookie banner.
    /// needs public hosts: EasyList gives loopback pages no generic hides
    static func testSiteBlocking() async {
        let blocker = ContentBlocker.shared
        let cookies = ContentBlocker.catalog[0]
        let wasEnabled = blocker.isEnabled, wereOn = ContentBlocker.catalog.filter(blocker.isOn)
        func settle() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }
        defer {
            for site in Array(blocker.siteChoices.keys) { blocker.forgetSite(site) }
            blocker.isEnabled = wasEnabled
            for list in ContentBlocker.catalog { blocker.setList(list, enabled: wereOn.contains(list)) }
        }
        record(
            "siteblocking: a choice belongs to the registrable domain",
            ContentBlocker.site(of: "News.BBC.co.uk") == "bbc.co.uk" && ContentBlocker.site(of: "127.0.0.1") == "127.0.0.1"
                && ContentBlocker.site(of: "www.example.com") == "example.com")

        blocker.isEnabled = true
        for list in ContentBlocker.catalog { blocker.setList(list, enabled: list == cookies) }
        await settle()
        await blocker.updateLists(force: false)
        await settle()
        let tab = BrowserTab()
        let here = "https://www.example.com/?siteblocking-\(UUID().uuidString)", there = "https://example.org/"
        func state(_ url: String? = nil) async -> String {
            if let url { _ = await loadRemote(tab, url) } else {
                tab.reload()
                try? await Task.sleep(for: .milliseconds(100))
                for _ in 0..<100 where tab.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            }
            return await measured(tab.webView)
        }
        /// tracker request, ad request, ad element, cookie banner
        func measured(_ webView: WKWebView) async -> String {
            let probed = await probe(webView, urls: [
                "tracker": "https://sb.scorecardresearch.com/beacon.js?\(UUID().uuidString)",
                "ad": "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?\(UUID().uuidString)",
            ])
            let hides = (try? await webView.evaluateJavaScript("""
                document.body.insertAdjacentHTML("beforeend", "<div class=ad-slot>ad</div><div id=cookie-banner>cookies</div>");
                [".ad-slot", "#cookie-banner"].map(s => getComputedStyle(document.querySelector(s)).display === "none" ? "hidden" : "shown").join()
                """)) as? String
            return "\(probed["tracker"] ?? "?"),\(probed["ad"] ?? "?"),\(hides ?? "?,?")"
        }
        let all = "blocked,blocked,hidden,hidden"
        let before = await state(here)
        record(
            "siteblocking: with no choice a site gets the global switches", before == all,
            "\(before), \(UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs") ?? []), \(blocker.lastError ?? "")")

        let compiled = UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs")
        var started = Date()
        blocker.setBlocks(.ads, false, on: "example.com", ephemeral: false)
        let switched = Date().timeIntervalSince(started)
        let adsOff = await state()
        blocker.setBlocks(.trackers, false, on: "example.com", ephemeral: false)
        let trackersOff = await state()
        blocker.setBlocks(.cookies, false, on: "example.com", ephemeral: false)
        let cookiesOff = await state()
        record(
            "siteblocking: each switch lets its own kind through on that site, and only its own",
            adsOff == "blocked,ok,shown,hidden" && trackersOff == "ok,ok,shown,hidden" && cookiesOff == "ok,ok,shown,shown",
            "ads off \(adsOff), trackers off \(trackersOff), cookie banners off \(cookiesOff)")
        await settle()
        record(
            "siteblocking: switching a kind off compiles and installs nothing",
            compiled != nil && UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs") == compiled,
            "\(ms(switched)) to switch, \(compiled?.count ?? 0) lists")
        let elsewhere = await state(there)
        record("siteblocking: another site stays blocked", elsewhere == all, elsewhere)
        let back = await state(here)
        record("siteblocking: the choices hold on the next visit", back == "ok,ok,shown,shown", back)

        blocker.setBlocks(.ads, false, on: "example.org", ephemeral: true)
        record(
            "siteblocking: an incognito choice reaches incognito tabs only and never disk",
            !blocker.blocks(.ads, on: "example.org", ephemeral: true) && blocker.blocks(.ads, on: "example.org", ephemeral: false)
                && blocker.siteChoices["example.org"] == nil)
        blocker.forgetEphemeral()

        blocker.setList(cookies, enabled: false)
        await settle()
        // the kept cookie list would be reused, so this switch has to compile one
        let store = WKContentRuleListStore.default()
        for id in (try? await store?.availableIdentifiers()) ?? [] where id.hasPrefix("artemis-block-cookies-") {
            try? await store?.removeContentRuleList(forIdentifier: id)
        }
        let compilesBefore = ContentBlocker.compilesToday
        started = Date()
        blocker.setBlocks(.cookies, true, on: "example.org", ephemeral: false)
        await settle()
        let siteCompiles = ContentBlocker.compilesToday.filter { compilesBefore[$0.key] != $0.value }
        let installedOne = Date().timeIntervalSince(started)
        let onThere = await state(there), offHere = await state(here)
        record(
            "siteblocking: a site can switch on what is off everywhere else",
            onThere == all && offHere == "ok,ok,shown,shown" && blocker.blocksGlobally(.cookies) == false,
            "example.org \(onThere), example.com \(offHere), \(ms(installedOne)) to install the cookie list")

        let flow = AuthFlow(
            url: URL(string: here)!, redirectHost: "redirect.invalid", title: "", dataStore: tab.webView.configuration.websiteDataStore)
        // run() ends the page with its answer: loaded without it, the flow still decides what the page may do
        flow.webView.load(URLRequest(url: URL(string: here)!))
        await Self.settle(.seconds(8)) { flow.webView.url != nil && !flow.webView.isLoading }
        let signIn = await measured(flow.webView)
        record(
            "siteblocking: an extension's sign-in window keeps each site's choices to that site",
            signIn == "ok,ok,shown,shown", "example.com \(signIn)")

        blocker.forgetSite("example.com")
        let forgotten = await state(here)
        record(
            "siteblocking: a forgotten site follows the global switches again",
            forgotten == "blocked,blocked,hidden,shown" && blocker.siteChoices["example.com"] == nil
                && blocker.siteChoices["example.org"] == [.cookies: true],
            forgotten)

        let cookieLists = (UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs") ?? [])
            .filter { $0.hasPrefix("artemis-block-cookies-") }
        let folder = ContentBlocker.storeDirectory
        let stale = folder?.appendingPathComponent("ContentRuleListSt4le1"), fresh = folder?.appendingPathComponent("ContentRuleListFr3sh1")
        for file in [stale, fresh].compactMap(\.self) { FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8)) }
        if let stale { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: stale.path) }
        blocker.forgetSite("example.org")
        await settle()
        let kept = Set((try? await WKContentRuleListStore.default()?.availableIdentifiers()) ?? [])
        started = Date()
        blocker.setBlocks(.cookies, true, on: "example.org", ephemeral: false)
        await settle()
        let again = Date().timeIntervalSince(started)
        let reuseCompiles = ContentBlocker.compilesToday.filter { compilesBefore[$0.key] != $0.value && siteCompiles[$0.key] != $0.value }
        let plain = ContentBlocker.compilesToday.keys.allSatisfy {
            $0.wholeMatch(of: /(trackers|ads|cookies), (helper|app), [a-z ,]+/) != nil
        }
        record(
            "siteblocking: a report says which kind compiled, where and why, and names no site",
            siteCompiles.keys.contains { $0.hasPrefix("cookies, ") && $0.hasSuffix(", site") } && reuseCompiles.isEmpty && plain,
            "site switch \(siteCompiles), switching back \(reuseCompiles), today \(ContentBlocker.compilesToday)")
        let reused = (UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs") ?? []).filter { $0.hasPrefix("artemis-block-cookies-") }
        record(
            "siteblocking: a kind a site switches off and on again keeps its compiled list, and compiles nothing",
            !cookieLists.isEmpty && Set(cookieLists).isSubset(of: kept) && reused == cookieLists,
            "\(cookieLists) kept \(Set(cookieLists).isSubset(of: kept)), back as \(reused) in \(ms(again))")
        let swept = stale.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
        let spared = fresh.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let liveIntact = kept.allSatisfy { id in folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("ContentRuleList-\(id)").path) } ?? false }
        record(
            "siteblocking: an unfinished compile's leftover goes; a recent one and every live list stay",
            folder != nil && swept && spared && liveIntact,
            "\(folder?.path ?? "no store folder"): stale gone \(swept), recent kept \(spared), live \(kept.count) intact \(liveIntact)")
        if let fresh { try? FileManager.default.removeItem(at: fresh) }

        blocker.forgetSite("example.org")
        for _ in 0..<100_000 where !blocker.isUpdating { await Task.yield() }
        let isInstalling = blocker.isUpdating
        blocker.setBlocks(.cookies, true, on: "example.org", ephemeral: false)
        await settle()
        let recorded = (UserDefaults.standard.stringArray(forKey: "contentBlockingCompiledIDs") ?? []).contains { $0.hasPrefix("artemis-block-cookies-") }
        let backOn = await state(there)
        record(
            "siteblocking: a kind switched back on while the change before it installs is installed, and recorded for the next launch",
            isInstalling && recorded && backOn == all, "installing \(isInstalling), recorded \(recorded), example.org \(backOn)")
    }

    /// ask a live page to request each url and report whether it was blocked. a blocked
    /// request leaves no Resource Timing entry, which `fetch` alone can't tell; entries
    /// land when the response completes, so the probe waits on a PerformanceObserver
    static func probe(_ webView: WKWebView, urls: [String: String]) async -> [String: String] {
        let script = """
            const probe = async (url) => {
              const seen = new Promise((resolve) => {
                const observer = new PerformanceObserver((list) => {
                  if (list.getEntries().some((e) => e.name === url)) {
                    observer.disconnect();
                    resolve(true);
                  }
                });
                observer.observe({type: 'resource', buffered: true});
                setTimeout(() => {
                  observer.disconnect();
                  resolve(performance.getEntriesByName(url).length > 0);
                }, 2000);
              });
              // a stalled request must not hold the probe past its timer
              const stalled = new Promise((resolve) => setTimeout(resolve, 2000));
              try { await Promise.race([fetch(url, {mode: 'no-cors', cache: 'no-store'}), stalled]); } catch (e) {}
              return (await seen) ? 'ok' : 'blocked';
            };
            const out = {};
            for (const [key, url] of Object.entries(targets)) { out[key] = await probe(url); }
            return out;
            """
        let raw = try? await webView.callAsyncJavaScript(
            script, arguments: ["targets": urls], contentWorld: .page)
        return (raw as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }

    // MARK: - Undo

    /// one event through the app, waited on until every window's open undo group has closed
    static func turn() async {
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, subtype: 0, data1: 0, data2: 0)
        {
            NSApp.postEvent(event, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(20))
        let stacks = (BrowserWindows.shared.allManagers + [BrowserWindows.shared.seed].compactMap { $0 }).map(\.undo)
        await settle { stacks.allSatisfy { $0.groupingLevel == 0 } }
    }
}
#endif
