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
    /// the sources that read only what the profile already holds
    static func testLiveLocal(manager: TabManager) async {
        let space = manager.currentSpace
        let history = BrowserCore.shared.profile(of: space).history
        let visits = [
            "https://docs.selftest.example/", "https://other.selftest.example/d", "https://docs.selftest.example/a",
            "https://www.docs.selftest.example/b", "https://team.docs.selftest.example/c",
        ].compactMap { URL(string: $0) }
        for (index, visit) in visits.enumerated() {
            history.record(url: visit, title: "Page \(index)")
            try? await Task.sleep(for: .milliseconds(5))
        }
        let recent = await LiveSource.history(host: "www.docs.selftest.example").load(in: space)
        record(
            "live sources: a site's history is its pages and subdomains', newest first, without its front page",
            liveRows(recent)?.map(\.link.absoluteString) == [
                "https://team.docs.selftest.example/c", "https://www.docs.selftest.example/b",
                "https://docs.selftest.example/a",
            ],
            "\(liveRows(recent)?.map(\.link.absoluteString) ?? [])")
        history.forget { visits.contains($0.url) }

        let tab = manager.newTab(url: nil, select: false)
        tab.webView.loadHTMLString("<html><body>chat</body></html>", baseURL: URL(string: "https://chat.selftest.example/"))
        await settle { tab.url != nil }
        let now = Date()
        WebNotifications.shared.recent[tab.id] = [
            .init(id: "2", title: "New message", body: "from Ada", date: now),
            .init(id: "1", title: "Older", body: "", date: now.addingTimeInterval(-60)),
        ]
        let notified = await LiveSource.notifications(tab: tab.id).load(in: space)
        let previewed = tab.url.flatMap { LiveSource.preview(for: $0, tab: tab.id) }
        record(
            "live sources: a tab's notifications, newest first, each opening the tab's page",
            liveRows(notified)?.map(\.title) == ["New message", "Older"]
                && liveRows(notified)?.first?.subtitle == "from Ada"
                && liveRows(notified)?.allSatisfy { $0.link == tab.url } == true
                && previewed == .notifications(tab: tab.id),
            describe(notified))
        let away = Space(name: "Away", icon: "star")
        let awayTab = BrowserTab(restoring: URL(string: "https://away.selftest.example/")!, pinned: false)
        away.tabs = [awayTab]
        away.normalizeTree()
        manager.spaces.append(away)
        WebNotifications.shared.recent[awayTab.id] = [.init(id: "3", title: "Away", body: "", date: now)]
        let elsewhere = await LiveSource.notifications(tab: awayTab.id).load(in: space)
        WebNotifications.shared.recent[awayTab.id] = nil
        manager.deleteSpace(away)
        WebNotifications.shared.forgetPage(in: tab.id)
        let forgotten = await LiveSource.notifications(tab: tab.id).load(in: space)
        record(
            "live sources: a tab outside the space has none, and a page going takes its notifications along",
            liveRows(elsewhere)?.isEmpty == true && liveRows(forgotten)?.isEmpty == true
                && tab.url.flatMap { LiveSource.preview(for: $0, tab: tab.id) } == nil)
        manager.close(tab)

        // one tag and silent: the lab's Notification Center holds one quiet slot at most
        let site = "https://livenotify.selftest.example"
        manager.currentProfile.sitePermissions.set(.allow, for: site, .notifications, ephemeral: false)
        let poster = manager.newTab(url: nil, select: false)
        poster.webView.loadHTMLString("<html><body>post</body></html>", baseURL: URL(string: site + "/"))
        await settle(.seconds(6)) {
            (try? await poster.webView.evaluateJavaScript("Notification.permission")) as? String == "granted"
        }
        _ = try? await poster.webView.callAsyncJavaScript(
            """
            for (let i = 0; i < 12; i++) {
              const body = i === 11 ? "x".repeat(5000) : "";
              new Notification("Post " + i + "\\u202E", { body, tag: "live", silent: true });
            }
            """, contentWorld: .page)
        await settle { WebNotifications.shared.recent[poster.id]?.first?.title == "Post 11" }
        let kept = WebNotifications.shared.recent[poster.id] ?? []
        record(
            "live sources: a page's posts are kept newest first, ten at most, each cut as a row shows it",
            kept.count == 10 && kept.first?.title == "Post 11" && kept.last?.title == "Post 2"
                && kept.first?.body.count == LiveRow.maxLength,
            "\(kept.map(\.title)) body \(kept.first?.body.count ?? 0)")
        manager.close(poster)
        let burner = makeIncognito(from: manager)
        if let page = burner.currentSpace.tabs.first {
            page.webView.loadHTMLString("<html><body>post</body></html>", baseURL: URL(string: site + "/"))
            await settle { !page.webView.isLoading && page.webView.url != nil }
            _ = try? await page.webView.callAsyncJavaScript(
                """
                new Notification("Private", { tag: "live", silent: true });
                webkit.messageHandlers.\(WebNotificationPage.messageName).postMessage(
                  { type: "create", id: "forged", title: "Private", tag: "live", silent: true });
                """, contentWorld: .page)
            try? await Task.sleep(for: .milliseconds(500))
            record(
                "live sources: a private tab's page records nothing, even posting to the handler itself",
                WebNotifications.shared.recent[page.id] == nil)
        }
        burner.windowWillClose()
        manager.currentProfile.sitePermissions.forget(site)
    }

    // MARK: - Live folders
}
#endif
