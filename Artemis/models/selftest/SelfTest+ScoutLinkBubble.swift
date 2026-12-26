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
    /// a link hovered in a Scout shows the bubble a browser window shows for it
    static func testScoutLinkBubble(manager: TabManager) async {
        let link = URL(string: "https://selftest-bubble.example/scout")!
        let html = "<html><body><a id='l' href='\(link.absoluteString)'>go</a></body></html>"
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        // a browser window hosts its card in a nested NSView, which its root's AX children don't reach
        func texts(in e: NSObject, depth: Int = 0, seen: inout Set<ObjectIdentifier>) -> [String] {
            guard depth < 60, !(e is WKWebView), seen.insert(ObjectIdentifier(e)).inserted else { return [] }
            let below = (ax(e, "accessibilityChildren") as? [Any] ?? []) + ((e as? NSView)?.subviews ?? [])
            let children = below.flatMap { ($0 as? NSObject).map { texts(in: $0, depth: depth + 1, seen: &seen) } ?? [] }
            return [ax(e, "accessibilityValue") as? String].compactMap { $0 } + children
        }
        var reported: [Bool] = []
        func bubble(_ owner: TabManager, _ tab: BrowserTab) async -> String? {
            guard let content = BrowserWindows.shared.window(of: owner)?.contentView else { return nil }
            await load(tab, html: html)
            tab.webView.evaluateJavaScript(
                "document.getElementById('l').dispatchEvent(new MouseEvent('mouseover', {bubbles: true}))", completionHandler: nil)
            var found: String?
            await settle {
                var seen: Set<ObjectIdentifier> = []
                found = texts(in: content, seen: &seen).first { $0.contains("selftest-bubble.example") }
                return found == LinkHoverCapsule.trimmed(link)
            }
            reported.append(owner.hoveredLinkURL != nil)
            owner.hoveredLinkURL = nil
            return found
        }
        guard let main = BrowserWindows.shared.window(of: manager) else { return record("scout: a browser window", false) }
        func hold(_ flags: NSEvent.ModifierFlags) {
            NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: main.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: 55
            ).map(NSApp.sendEvent)
        }
        let home = manager.selectedTabID
        let page = manager.newTab()
        manager.isCommandBarVisible = false
        // ⌘ goes down and its release never arrives
        hold(.command)
        try? await Task.sleep(for: .milliseconds(200))
        let browser = await bubble(manager, page)
        hold([])
        manager.close(page)
        manager.selectedTabID = home
        record(
            "link bubble: a ⌘ whose release went unheard gives the next hovered link no hint",
            browser == LinkHoverCapsule.trimmed(link), "bubble \(browser ?? "none")")

        let window = ScoutWindow.open(URL(string: "about:blank")!)
        await settle { BrowserWindows.shared.manager(for: window)?.selectedTab != nil }
        let scout = BrowserWindows.shared.manager(for: window)
        var shown: String?
        if let scout, let tab = scout.selectedTab { shown = await bubble(scout, tab) }
        if let scout, let held = scout.selectedTab {
            await held.settle()
            await load(held, html: "<p id=w>artemis</p>", at: "https://scout.selftest.example/")
            _ = try? await held.webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('w')); 0")
            // WebKit learns of a selection made by script only once the page has drawn it
            await settle {
                held.webView.validRequestor(forSendType: NSPasteboard.PasteboardType("NSStringPboardType"), returnType: nil) != nil
            }
            let front = BrowserWindows.shared.browserScope
            let before: Set<BrowserTab.ID> = Set(front?.allTabs.map(\.id) ?? [])
            // a test engine, so the opened tab loads nothing off the machine
            let profiles = [scout.currentProfile, front?.currentProfile].compactMap { $0 }
            let (engines, custom) = (profiles.map(\.searchEngine), Bangs.custom)
            Bangs.setCustom(custom + [Bang(trigger: "scouttest", name: "Test", template: "https://search.selftest.example/?q={q}")])
            for profile in profiles { profile.searchEngine = .bang("scouttest") }
            let want = URLInput.searchURL(for: "artemis")
            _ = held.webView.perform(Selector(("searchSelection")))
            await settle {
                scout.selectedTab !== held || front?.allTabs.contains { !before.contains($0.id) && $0.lastAttemptedURL == want } == true
            }
            let opened = front?.allTabs.first { !before.contains($0.id) }
            record(
                "scout: Search with… opens in the browser and leaves the Scout's page",
                scout.selectedTab === held && opened?.lastAttemptedURL == want,
                "scout shows \(scout.selectedTab?.lastAttemptedURL?.absoluteString ?? "nil"), browser opened \(opened?.lastAttemptedURL?.absoluteString ?? "nil")")
            if let opened { front?.close(opened) }
            for (profile, engine) in zip(profiles, engines) { profile.searchEngine = engine }
            Bangs.setCustom(custom)
        }
        window.close()
        BrowserWindows.shared.window(of: manager).map(becomeKey)
        record(
            "scout: a hovered link shows the bubble a browser window shows",
            browser == LinkHoverCapsule.trimmed(link) && shown == browser,
            "browser \(browser ?? "none"), scout \(shown ?? "none"), reported \(reported)")
    }
}
#endif
