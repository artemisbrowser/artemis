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
    static func testWebNotifications(manager: TabManager) async {
        // set once on the shared configuration and never read back, so only this holds it
        record(
            "config: Writing Tools rewrites in place",
            BrowserTab.defaultConfiguration().writingToolsBehavior == .complete)

        let site = "https://notify.selftest.example"
        manager.currentProfile.sitePermissions.forget(site)
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)

        func load(_ page: WKWebView, _ base: String, _ script: String = "") async {
            page.loadHTMLString(
                "<html><body><script>\(script)</script></body></html>", baseURL: URL(string: base))
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                if !page.isLoading { break }
            }
        }
        func settle(_ page: WKWebView, _ js: String, to expected: String) async -> String {
            var last = "?"
            for _ in 0..<30 {
                last = ((try? await page.evaluateJavaScript(js)) as? String) ?? "?"
                if last == expected { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return last
        }
        let asked = { manager.permissionQueue.contains { $0.origin == site } }

        await load(tab.webView, "http://notify.selftest.example/")
        let insecure = await settle(tab.webView, "typeof Notification", to: "undefined")
        record("notifications: no API in an insecure page", insecure == "undefined", insecure)

        await load(
            tab.webView, site + "/",
            """
            window.__perm = Notification.permission;
            window.__shape = String(Notification.maxActions === 0 && !Object.isFrozen(Notification)
              && Notification.prototype instanceof EventTarget);
            Notification.requestPermission().then(p => { window.__unprompted = p; });
            new Notification("x").onerror = () => { window.__refused = "error"; };
            """)
        let initial = await settle(tab.webView, "window.__perm", to: "default")
        record("notifications: a site starts with no answer", initial == "default", initial)
        let shape = await settle(tab.webView, "window.__shape", to: "true")
        record("notifications: the page sees a frozen EventTarget class", shape == "true")
        let unprompted = await settle(tab.webView, "window.__unprompted", to: "default")
        record(
            "notifications: asking without a click prompts nobody",
            unprompted == "default" && !asked(), unprompted)
        let refused = await settle(tab.webView, "window.__refused", to: "error")
        record("notifications: posting unallowed fires error", refused == "error", refused)

        // the page's own claim of a click is not one
        _ = try? await tab.webView.callAsyncJavaScript(
            """
            webkit.messageHandlers.\(WebNotificationPage.messageName).postMessage(
              { type: "requestPermission", request: 99, userActivation: true });
            """,
            contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(500))
        record("notifications: a page claiming a click prompts nobody", !asked())

        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.callAsyncJavaScript(
            "Notification.requestPermission().then(p => { window.__asked = p; })",
            contentWorld: .page)
        for _ in 0..<30 where !asked() { try? await Task.sleep(for: .milliseconds(100)) }
        // a click on a window that isn't key only activates it; the page never sees it
        if tab.webView.window?.isKeyWindow == true {
            record("notifications: a click-driven request reaches the prompt", asked())
        } else if !asked() {
            note("notifications: skipped the click-driven prompt (the window isn't key)")
        }
        if asked() {
            manager.answerPermission(.deny, remember: false)
            let answer = await settle(tab.webView, "window.__asked", to: "denied")
            record("notifications: refusing reaches the page as denied", answer == "denied", answer)
        }

        await load(tab.webView, site + "/")
        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.callAsyncJavaScript("Notification.requestPermission(); return 0", contentWorld: .page)
        for _ in 0..<30 where !asked() { try? await Task.sleep(for: .milliseconds(100)) }
        if asked() {
            await load(tab.webView, site + "/")
            let ignored = await settle(tab.webView, "Notification.permission", to: "default")
            record(
                "notifications: a question left unanswered is no refusal on the site's next page",
                ignored == "default" && !asked(), ignored)
        } else {
            note("notifications: skipped the unanswered question (the window isn't key)")
        }

        manager.currentProfile.sitePermissions.set(.allow, for: site, .notifications, ephemeral: false)
        await load(tab.webView, site + "/")
        let remembered = await settle(tab.webView, "Notification.permission", to: "granted")
        record(
            "notifications: a remembered allow reaches the page",
            remembered == "granted", remembered)
        let renotify = await settle(
            tab.webView,
            "(() => { try { new Notification('x', { renotify: true }); return 'made'; } catch (e) { return e.name; } })()",
            to: "TypeError")
        record("notifications: renotify without a tag throws", renotify == "TypeError", renotify)

        let other = manager.newTab(url: nil, select: true)
        tab.hibernate()
        let slept = tab.isHibernated
        WebNotifications.shared.respond(to: "\(tab.id.uuidString)/selftest", clicked: true)
        record(
            "notifications: a click shows and wakes a sleeping tab",
            slept && manager.selectedTabID == tab.id && !tab.isHibernated, "slept \(slept)")
        manager.close(other)
        manager.close(tab)
        manager.selectedTabID = previous

        let burner = makeIncognito(from: manager)
        if let page = burner.currentSpace.tabs.first?.webView {
            await load(page, site + "/")
            let incognito = await settle(page, "Notification.permission", to: "denied")
            record(
                "notifications: an allowed site is denied in incognito",
                incognito == "denied", incognito)
        }
        burner.windowWillClose()
        manager.currentProfile.sitePermissions.forget(site)
    }
}
#endif
