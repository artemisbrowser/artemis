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
    /// The Badging API and the sidebar's unread mark. Allowing a site here is only a
    /// stored answer, so macOS is never asked for notification authorization
    static func testAppBadge(manager: TabManager) async {
        let site = "https://badge.selftest.example"
        manager.currentProfile.sitePermissions.forget(site)
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
            manager.currentProfile.sitePermissions.forget(site)
        }
        func load(_ page: WKWebView, _ base: String, title: String = "Badge") async {
            page.loadHTMLString("<html><head><title>\(title)</title></head><body></body></html>", baseURL: URL(string: base))
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                if !page.isLoading { break }
            }
        }
        func call(_ page: WKWebView, _ js: String) async -> String {
            let body = "try { await \(js); return 'ok'; } catch (e) { return e.name; }"
            return ((try? await page.callAsyncJavaScript(body, contentWorld: .page)) as? String) ?? "?"
        }

        record(
            "appbadge: a title's leading count is read as unread",
            TabManager.unreadCount(in: " (12) Inbox") == 12 && TabManager.unreadCount(in: "(3) (7) Inbox") == 3
                && TabManager.unreadCount(in: "(0) Inbox") == nil && TabManager.unreadCount(in: "Inbox (3)") == nil)

        await load(tab.webView, "http://badge.selftest.example/")
        let insecure = (try? await tab.webView.evaluateJavaScript("typeof navigator.setAppBadge")) as? String
        record("appbadge: no API in an insecure page", insecure == "undefined", insecure ?? "?")

        await load(tab.webView, site + "/")
        let shape = (try? await tab.webView.evaluateJavaScript(
            "String(navigator.setAppBadge.length === 0 && navigator.clearAppBadge.length === 0)")) as? String
        record("appbadge: both methods take no required argument", shape == "true", shape ?? "?")
        let unallowed = await call(tab.webView, "navigator.setAppBadge(3)")
        record(
            "appbadge: a site without the notifications permission is refused",
            unallowed == "NotAllowedError" && tab.appBadge == nil, unallowed)

        manager.currentProfile.sitePermissions.set(.allow, for: site, .notifications, ephemeral: false)
        let set = await call(tab.webView, "navigator.setAppBadge(3)")
        record("appbadge: an allowed site sets a count", set == "ok" && tab.appBadge == .count(3), set)
        _ = await call(tab.webView, "navigator.setAppBadge(2.7)")
        record("appbadge: a fraction is truncated", tab.appBadge == .count(2))
        let negative = await call(tab.webView, "navigator.setAppBadge(-1)")
        let nan = await call(tab.webView, "navigator.setAppBadge(NaN)")
        record(
            "appbadge: out-of-range counts throw and change nothing",
            negative == "TypeError" && nan == "TypeError" && tab.appBadge == .count(2), "\(negative) \(nan)")
        _ = await call(tab.webView, "navigator.setAppBadge()")
        record("appbadge: no argument sets a flag", tab.appBadge == .flag)
        _ = await call(tab.webView, "navigator.setAppBadge(0)")
        record("appbadge: zero clears it", tab.appBadge == nil)
        _ = await call(tab.webView, "navigator.setAppBadge(5)")
        _ = await call(tab.webView, "navigator.clearAppBadge()")
        record("appbadge: clearAppBadge clears it", tab.appBadge == nil)

        await load(tab.webView, site + "/inbox", title: "(7) Inbox")
        for _ in 0..<20 where tab.title != "(7) Inbox" { try? await Task.sleep(for: .milliseconds(100)) }
        record("appbadge: with no badge the title's count shows", tab.unread == .count(7), tab.title)
        record("appbadge: the name beside the badge drops its count", tab.badgedTitle == "Inbox", tab.badgedTitle)
        _ = await call(tab.webView, "navigator.setAppBadge(2)")
        record("appbadge: the page's badge wins over its title", tab.unread == .count(2))
        await load(tab.webView, site + "/elsewhere")
        record("appbadge: it survives a navigation within the origin", tab.appBadge == .count(2))
        await load(tab.webView, "https://other.selftest.example/")
        record("appbadge: navigating to another origin clears it", tab.appBadge == nil && tab.unread == nil)
        record("appbadge: with no badge the name is left alone", tab.badgedTitle == tab.displayTitle, tab.badgedTitle)

        let burner = makeIncognito(from: manager)
        if let page = burner.currentSpace.tabs.first {
            await load(page.webView, site + "/")
            let incognito = await call(page.webView, "navigator.setAppBadge(4)")
            record(
                "appbadge: an allowed site is refused in incognito",
                incognito == "NotAllowedError" && page.appBadge == nil, incognito)
        }
        burner.windowWillClose()

        manager.currentProfile.sitePermissions.forget(site)
        await load(tab.webView, site + "/")
        let revoked = await call(tab.webView, "navigator.setAppBadge(1)")
        record("appbadge: a forgotten permission refuses again", revoked == "NotAllowedError", revoked)
    }

    /// macOS' own answer for the whole app, which sits underneath the per-site
    /// one. WebKit never asks the page's question when the app itself is refused
    private static func locationAuthorizationName() -> String {
        switch CLLocationManager().authorizationStatus {
        case .notDetermined: "not determined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        case .authorizedAlways: "always"
        @unknown default: "unknown"
        }
    }

    /// the half only WebKit can prove: a real page's request reaches the delegate, and
    /// the answer comes back out of the page's promise
    static func testLiveCapturePermission(manager: TabManager) async {
        // while the app's own location authorization is undecided, a page's request makes WebKit
        // raise the system prompt and never ask us: no page asks until macOS has said yes
        let system = CLLocationManager().authorizationStatus
        guard system == .authorized || system == .authorizedAlways else {
            note(
                "permissions: skipped the live geolocation path — macOS location for Artemis is "
                    + "\(locationAuthorizationName()). "
                    + "Grant it once in System Settings › Privacy & Security › Location Services.")
            return
        }
        // a decision left by an earlier run would answer from memory and never reach the prompt
        manager.currentProfile.sitePermissions.forget("https://capture.selftest.example")
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        // geolocation, not capture: the same delegate → queue → page path without a device;
        // `getUserMedia` never settles while another app holds the microphone.
        // `ARTEMIS_DIAG=capture` covers the hardware
        let html = """
            <html><body><script>
              window.__result = "pending";
              window.__secure = window.isSecureContext;
              navigator.geolocation.getCurrentPosition(
                () => { window.__result = "granted"; },
                e => { window.__result = "error:" + e.code + ":" + e.message; });
            </script></body></html>
            """
        // the page's origin comes from the base url, and getUserMedia is only
        // offered to a secure context
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://capture.selftest.example/"))
        // wait for the load, then the request: a loaded machine can take seconds to reach
        // getUserMedia
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading { break }
        }
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            if !manager.permissionQueue.isEmpty { break }
        }
        let secure =
            ((try? await tab.webView.evaluateJavaScript("window.__secure")) as? Bool) ?? false
        record("permissions: the test page is a secure context", secure)
        let pageState =
            ((try? await tab.webView.evaluateJavaScript("window.__result")) as? String) ?? "?"

        record(
            "permissions: a live page's request reaches the app",
            manager.currentPermissionRequest?.origin == "https://capture.selftest.example",
            manager.currentPermissionRequest?.origin
                ?? "nothing was asked (page: \(pageState))")

        guard !manager.permissionQueue.isEmpty else { return }
        manager.answerPermission(.deny, remember: false)
        var result = "pending"
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            result =
                ((try? await tab.webView.evaluateJavaScript("window.__result")) as? String)
                ?? "pending"
            if result != "pending" { break }
        }
        // GeolocationPositionError.PERMISSION_DENIED is 1
        record(
            "permissions: refusing reaches the page as a denial",
            result.hasPrefix("error:1"), result)
    }
}
#endif
