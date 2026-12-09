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
    static func testContinuityAndTranslation(manager: TabManager) async {
        let continuity = Continuity()
        continuity.offer(URL(string: "https://handoff.selftest.example/page"), title: "A page", isPrivate: false)
        record(
            "handoff: an ordinary page is offered to your other devices",
            continuity.advertisedURL?.absoluteString == "https://handoff.selftest.example/page",
            continuity.advertisedURL?.absoluteString ?? "nothing")

        // the whole point of the burner space is that it doesn't leave the machine
        continuity.offer(URL(string: "https://secret.selftest.example/"), title: "x", isPrivate: true)
        record("handoff: a burner space's page is never offered", continuity.advertisedURL == nil)

        continuity.offer(URL(string: "https://back.selftest.example/"), title: "x", isPrivate: false)
        continuity.offer(URL(fileURLWithPath: "/tmp/local.html"), title: "x", isPrivate: false)
        record("handoff: a local file is not a page to continue", continuity.advertisedURL == nil)

        continuity.offer(URL(string: "https://again.selftest.example/"), title: "x", isPrivate: false)
        continuity.withdraw()
        record("handoff: withdrawing stops advertising", continuity.advertisedURL == nil)
        record("handoff: nothing offered stays nothing", {
            continuity.offer(nil, title: "", isPrivate: false)
            return continuity.advertisedURL == nil
        }())

        // a space switch never passes through the selection setter, and still settles on its page
        let home = manager.currentSpace
        let away = Space(name: "Handoff", icon: "circle.fill")
        manager.spaces.append(away)
        let awayPage = manager.newTab(select: false, in: away)
        awayPage.webView.loadHTMLString(
            "<html><body>away</body></html>", baseURL: URL(string: "https://away.handoff.selftest.example/"))
        await settle { awayPage.url != nil && !awayPage.webView.isLoading }
        manager.selectSpace(away, animatePosition: false)
        await settle { manager.continuity.advertisedURL == awayPage.url }
        record(
            "handoff: switching space offers the page it lands on",
            manager.continuity.advertisedURL?.host() == "away.handoff.selftest.example",
            "shown \(manager.selectedTab === awayPage), offered \(manager.continuity.advertisedURL?.host() ?? "nothing")")
        manager.close(awayPage)
        await settle { manager.continuity.advertisedURL == nil }
        record(
            "handoff: closing the last page on screen withdraws the offer",
            manager.continuity.advertisedURL == nil, manager.continuity.advertisedURL?.host() ?? "")
        if manager.closedTabs.first?.url.host() == "away.handoff.selftest.example" { manager.removeFirstForTesting() }
        manager.selectSpace(home, animatePosition: false)
        manager.deleteSpace(away)

        // translation reads the page's own selection
        let previous = manager.selectedTabID
        // selected only once it has a page: a blank selected tab opens the ⌘T bar
        let tab = manager.newTab(select: false)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        await load(tab, html: "<html><body><p id=p>Guten Tag, wie geht es Ihnen?</p></body></html>")
        manager.selectedTabID = tab.id
        await tab.translateSelection()
        record("translate: nothing selected translates nothing", tab.pendingTranslation == nil)

        _ = try? await tab.webView.evaluateJavaScript(
            "window.getSelection().selectAllChildren(document.getElementById('p')); true")
        await tab.translateSelection()
        record(
            "translate: the page's selection is what gets translated",
            tab.pendingTranslation == "Guten Tag, wie geht es Ihnen?",
            tab.pendingTranslation ?? "nothing")
        tab.clearTranslation()
        record("translate: dismissing clears it", tab.pendingTranslation == nil)

        // whole-page translation's page side; the strings stand in for the framework's output
        await load(tab, html: """
            <html><body><p id=a>Guten Tag</p><code>let x = 1</code><p translate=no>Marke</p>
            <div class=notranslate><p>Name</p></div><p id=b>  Wie geht es?  </p><p id=c>Tschüss</p></body></html>
            """)
        let world = PageTranslation.world
        let token = try? await tab.webView.callAsyncJavaScript(PageTranslation.start, contentWorld: world) as? String
        let batch = try? await tab.webView.callAsyncJavaScript(PageTranslation.next, contentWorld: world) as? [String: Any]
        let units = batch?["units"] as? [[Any]] ?? []
        let texts = units.compactMap { $0.last as? String }
        record(
            "translate page: finds the prose, not code or what opts out",
            texts == ["Guten Tag", "Wie geht es?", "Tschüss"], texts.joined(separator: "|"))
        let hidden = (try? await tab.webView.evaluateJavaScript("typeof window.artemisTranslation")) as? String
        record("translate page: the page can't see the translator", hidden == "undefined", hidden ?? "nil")

        let shown = "['a','b','c'].map(id => document.getElementById(id).textContent).join('|')"
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('c').firstChild.data = 'Bis bald'; true")
        let english = ["Guten Tag": "Good day", "Wie geht es?": "How are you?", "Tschüss": "Bye"]
        let pairs: [[Any]] = units.compactMap { unit in
            guard let index = unit.first as? Int, let text = unit.last as? String, let out = english[text] else { return nil }
            return [index, out]
        }
        _ = try? await tab.webView.callAsyncJavaScript(
            PageTranslation.apply, arguments: ["token": token ?? "", "pairs": pairs], contentWorld: world)
        let translated = (try? await tab.webView.evaluateJavaScript(shown)) as? String
        record(
            "translate page: keeps each node's spacing and spares what the site rewrote",
            translated == "Good day|  How are you?  |Bis bald", translated ?? "nil")
        _ = try? await tab.webView.callAsyncJavaScript(PageTranslation.restore, contentWorld: world)
        let restored = (try? await tab.webView.evaluateJavaScript(shown)) as? String
        record(
            "translate page: Show Original puts back only our own text",
            restored == "Guten Tag|  Wie geht es?  |Bis bald", restored ?? "nil")

        await load(tab, html: "<html><body><p>12 345</p></body></html>")
        await tab.toggleTranslation()
        record(
            "translate page: a page without words says so instead of translating",
            { if case .failed = tab.pageTranslation { true } else { false } }(), "\(tab.pageTranslation)")
        await load(tab, html: "<html><body><p>Hallo</p></body></html>")
        record("translate page: navigating clears it", tab.pageTranslation == .idle, "\(tab.pageTranslation)")
    }
}
#endif
