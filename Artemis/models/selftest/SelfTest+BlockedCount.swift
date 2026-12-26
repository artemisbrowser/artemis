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
    /// Site settings' blocked count stays with the page the address names. `blockme` requests are blocked by a
    /// list of the test's own, and a number each page draws as it loads tells one shown again from one loaded again
    static func testBlockedCount(manager: TabManager) async {
        let rules = """
            [{"trigger": {"url-filter": "blockme"}, "action": {"type": "block"}}]
            """
        let pages = ["/two": 2, "/one": 1, "/none": 0, "/many": 30]
        guard
            let server = LiveLoopback(reply: { path, _ in
                let file = path.hasPrefix("/file")
                let images = (0..<(pages[path] ?? 0)).map { "<img src='https://h\($0).example.invalid/blockme'>" }.joined()
                let body = Data((file ? "bytes" : "<!doctype html><title>\(path)</title><script>window.born = String(Math.random())</script><p>page\(images)").utf8)
                let type = file ? "application/octet-stream\r\nContent-Disposition: attachment; filename=count.bin" : "text/html"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            }),
            let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(
                forIdentifier: "artemis-selftest-blockedcount", encodedContentRuleList: rules)
        else { return record("blockedcount: a loopback server starts and the rule compiles", false) }
        let previous = manager.selectedTabID, downloaded = Set(DownloadManager.shared.items.map(\.id))
        let controller = SharedWebContent.userContentController(for: manager.currentProfile.id)
        controller.add(list)
        let tab = manager.newTab(url: nil, select: true)
        defer {
            controller.remove(list)
            server.close()
            for item in DownloadManager.shared.items where !downloaded.contains(item.id) { DownloadManager.shared.remove(item) }
            manager.close(tab)
            manager.selectedTabID = previous
        }
        func url(_ path: String, on host: String = "127.0.0.1") -> URL { URL(string: "http://\(host):\(server.port)\(path)")! }
        func served(_ path: String) -> Int { server.heads.count { $0.hasPrefix("GET \(path) ") } }
        var count: Int { tab.blockedHosts.values.reduce(0, +) }
        var born: Set<String> = []
        /// the page's path, its count, and whether it loaded or was shown again from memory
        func landed(on path: String, host: String = "127.0.0.1") async -> String {
            await settle(.seconds(8)) { tab.url == url(path, on: host) && !tab.isLoading && count == pages[path] }
            try? await Task.sleep(for: .milliseconds(400))
            let number = try? await tab.webView.evaluateJavaScript("window.born") as? String
            return "\(tab.url?.path ?? "nil") \(count) \(number.map { born.insert($0).inserted ? "loaded" : "kept" } ?? "no page")"
        }
        func open(_ path: String, host: String = "127.0.0.1") async -> String {
            tab.load(url(path, on: host))
            return await landed(on: path, host: host)
        }
        func move(to path: String, host: String = "127.0.0.1", _ go: () async -> Void) async -> String {
            await go()
            return await landed(on: path, host: host)
        }

        let first = await open("/two"), again = await move(to: "/two") { tab.reload() }
        record("blockedcount: a page counts its own, and a reload starts over", [first, again] == ["/two 2 loaded", "/two 2 loaded"], "\(first), \(again)")
        let hosts = tab.blockedHosts.map { "\($0.key.host) \($0.key.kind) \($0.value)" }.sorted()
        record("blockedcount: the list names each host", hosts == ["h0.example.invalid ads 1", "h1.example.invalid ads 1"], "\(hosts)")

        tab.load(URL(string: "http://127.0.0.1:1/")!)
        let waiting = count, asked = tab.requestedURL != nil
        await settle(.seconds(8)) { tab.loadError != nil }
        let failed = "\(tab.url?.path ?? "nil") \(count) \(tab.loadError != nil)"
        record(
            "blockedcount: an address still to arrive shows none, and one that fails gives the old page its count back",
            asked && waiting == 0 && failed == "/two 2 true", "asked \(asked), waiting \(waiting), failed \(failed)")
        tab.goBack()

        let files = served("/file")
        tab.load(url("/file"))
        await settle(.seconds(8)) { served("/file") > files && !tab.isLoading && tab.requestedURL == nil }
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "blockedcount: a load that becomes a download leaves the page its count", served("/file") > files && tab.url == url("/two") && count == 2,
            "\(tab.url?.path ?? "nil") \(count), served \(served("/file") - files), log \(tab.blockedRequests.count)")

        var trail = [await open("/one")]
        trail.append(await move(to: "/two") { tab.goBack() })
        trail.append(await move(to: "/one") { tab.goForward() })
        trail.append(await move(to: "/two") { _ = try? await tab.webView.evaluateJavaScript("history.back()") })
        record(
            "blockedcount: back and forward bring a kept page's count with it",
            trail == ["/one 1 loaded", "/two 2 kept", "/one 1 kept", "/two 2 kept"], "\(trail)")

        trail = [await open("/one", host: "localhost")]
        trail.append(await move(to: "/two") { tab.goBack() })
        trail.append(await move(to: "/one", host: "localhost") { tab.goForward() })
        record(
            "blockedcount: the same across two sites", trail == ["/one 1 loaded", "/two 2 kept", "/one 1 kept"], "\(trail)")

        let clear = Selector(("_clearBackForwardCache"))
        func forgetKeptPages() { if tab.webView.responds(to: clear) { tab.webView.perform(clear) } }
        forgetKeptPages()
        trail = [await move(to: "/two") { tab.goBack() }]
        forgetKeptPages()
        trail.append(await move(to: "/one", host: "localhost") { tab.goForward() })
        record("blockedcount: across two sites, pages that load again count afresh", trail == ["/two 2 loaded", "/one 1 loaded"], "\(trail)")

        _ = await open("/two")
        _ = try? await tab.webView.evaluateJavaScript("history.pushState(null, '', '/pushed')")
        await settle { tab.url?.path == "/pushed" }
        let pushed = "\(tab.url?.path ?? "nil") \(count)"
        _ = await open("/none")
        let none = count
        tab.goBack()
        await settle(.seconds(8)) { tab.url?.path == "/pushed" && !tab.isLoading && count == 2 }
        record(
            "blockedcount: an address the page gave itself keeps the page's count, there and coming back",
            pushed == "/pushed 2" && none == 0 && tab.url?.path == "/pushed" && count == 2, "\(pushed), none \(none), back \(tab.url?.path ?? "nil") \(count)")

        _ = await open("/two")
        _ = await open("/one")
        forgetKeptPages()
        let evicted = await move(to: "/two") { tab.goBack() }
        record("blockedcount: a page dropped from the cache counts afresh", evicted == "/two 2 loaded", evicted)

        tab.hibernate()
        let asleep = (tab.isHibernated, count)
        let woken = await move(to: "/two") { tab.activateIfNeeded() }
        record(
            "blockedcount: a sleeping tab shows none, and counts afresh once awake", asleep == (true, 0) && woken == "/two 2 loaded",
            "asleep \(asleep), \(woken)")

        _ = await open("/many")
        await blockedPanelFits(manager: manager, tab: tab)
    }

    /// Site settings with its list open stays on the screen from the lowest, shortest window, and scrolls where it can't fit
    private static func blockedPanelFits(manager: TabManager, tab: BrowserTab) async {
        guard let window = BrowserWindows.shared.window(of: manager), let screen = window.screen?.visibleFrame else { return record("blockedcount: a window for the panel", false) }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func button(_ e: NSObject, _ match: (String) -> Bool, _ depth: Int = 0) -> NSObject? {
            if ax(e, "accessibilityRole") as? String == "AXButton", let label = ax(e, "accessibilityLabel") as? String, match(label) { return e }
            guard depth < 60 else { return nil }
            for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                if let hit = button(child, match, depth + 1) { return hit }
            }
            return nil
        }
        func press(in view: NSView?, _ match: (String) -> Bool) -> Bool {
            guard let hit = view.flatMap({ button($0, match) }) else { return false }
            hit.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            return true
        }
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        func height(of view: NSScrollView) -> (shown: CGFloat, whole: CGFloat) { (view.frame.height, view.documentView?.frame.height ?? 0) }
        func popover() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") } }

        let frame = window.frame, least = max(300, window.minSize.height), collapsed = manager.isSidebarCollapsed
        defer {
            window.setFrame(frame, display: true)
            manager.isSidebarCollapsed = collapsed
        }
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false
        for (place, y) in [("bottom", screen.minY), ("top", screen.maxY - least)] {
            window.setFrame(CGRect(x: screen.minX + 40, y: y, width: 1000, height: least), display: true)
            NSApp.activate()
            becomeKey(window)
            try? await Task.sleep(for: .milliseconds(600))
            let opened = press(in: window.contentView) { $0 == "Site settings" }
            await settle { popover() != nil }
            try? await Task.sleep(for: .milliseconds(600))
            let closed = popover()?.frame.height ?? 0
            let listed = press(in: popover()?.contentView) { $0.hasSuffix("blocked on this page") }
            try? await Task.sleep(for: .milliseconds(900))
            let panel = popover()?.frame ?? .zero
            record(
                "blockedcount: the panel stays on the screen from a short window at the \(place), list open",
                opened && listed && panel.height > closed && screen.insetBy(dx: -1, dy: -1).contains(panel), "window \(window.frame), panel \(closed) then \(panel), screen \(screen)")
            _ = press(in: window.contentView) { $0 == "Site settings" }
            await settle { popover() == nil }
        }

        for room in [800, 560] as [CGFloat] {
            let host = NSHostingView(rootView: SiteSettingsPanel(tab: tab, room: room).environment(ExtensionManager.shared).environment(manager))
            let holder = NSWindow(contentRect: CGRect(x: screen.minX + 40, y: screen.minY + 40, width: 260, height: 800), styleMask: .borderless, backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            holder.contentView = host
            holder.orderFront(nil)
            defer { holder.close() }
            try? await Task.sleep(for: .milliseconds(500))
            let listed = press(in: host) { $0.hasSuffix("blocked on this page") }
            try? await Task.sleep(for: .milliseconds(700))
            let all = scrolls(host).map(height), panel = all.max { $0.shown < $1.shown } ?? (0, 0), list = all.min { $0.shown < $1.shown } ?? (0, 0)
            record(
                "blockedcount: on a \(Int(room)) pt screen the panel fits under the address bar\(room < 800 ? " and scrolls" : "")",
                listed && all.count == 2 && host.fittingSize.height <= room - 70 && (panel.whole > panel.shown + 1) == (room < 800)
                    && list.shown <= 120 && list.whole > 400,
                "panel \(panel), list \(list), fits \(host.fittingSize.height)")
        }
    }
}
#endif
