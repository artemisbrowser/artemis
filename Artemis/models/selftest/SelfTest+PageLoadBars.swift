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
    /// Each page owns its load bar: two panes side by side, one stalled mid-load
    /// and one done, must draw one bar, not a shared one. Stop fades the bar where
    /// it stands; only a finished load runs to the end.
    static func testPageLoadBars(manager: TabManager) async {
        record(
            "load bar: idle draws nothing, a finish runs to the end, a stop has no tail",
            PageLoadBar.target(isLoading: false, progress: 0.4, isFinishing: false) == nil
                && PageLoadBar.target(isLoading: false, progress: 0.4, isFinishing: true) == 1
                && PageLoadBar.target(isLoading: true, progress: 0, isFinishing: false) ?? 0 > 0)

        record(
            "tab border: an unseen finish wears the full border, a shown tab wears nothing",
            TabLoadBorder.state(isLoading: false, finishing: false, unseen: true, isSelected: false, hasError: false) == .finished
                && TabLoadBorder.state(isLoading: false, finishing: false, unseen: true, isSelected: true, hasError: false) == .hidden
                && TabLoadBorder.state(isLoading: true, finishing: false, unseen: false, isSelected: false, hasError: false) == .loading
                && TabLoadBorder.state(isLoading: false, finishing: false, unseen: true, isSelected: false, hasError: true) == .hidden)

        let wrapped = TabLoadBorder.segments(phase: 0.8, length: 0.5)
        record(
            "tab border: the snake wraps past the start",
            wrapped.count == 2 && abs(wrapped[0].from - 0.8) < 0.001 && abs(wrapped[1].to - 0.3) < 0.001,
            "\(wrapped)")

        // a tab that loads behind the shown one settles into the full border;
        // showing it clears the border
        let borderPrevious = manager.selectedTabID
        let borderSource = manager.newTab(select: true)
        let borderTab = manager.newTab(select: false)
        defer {
            manager.close(borderTab)
            manager.close(borderSource)
        }
        await load(borderTab, html: "<html><body>behind</body></html>")
        await settle(.seconds(8)) { !borderTab.isLoading && borderTab.loadFinishedUnseen }
        record(
            "tab border: finishing unseen sets the flag",
            borderTab.loadFinishedUnseen && !borderTab.isLoading,
            "loading=\(borderTab.isLoading) unseen=\(borderTab.loadFinishedUnseen)")
        manager.selectedTabID = borderTab.id
        record("tab border: showing the tab clears it", !borderTab.loadFinishedUnseen)
        if let borderPrevious { manager.selectedTabID = borderPrevious }

        // an image whose request never answers holds the page in its load
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(StallScheme(), forURLScheme: "artemis-stall")
        let stalled = manager.newTab(configuration: configuration, select: false)
        let done = manager.newTab(select: false)
        defer {
            manager.close(stalled)
            manager.close(done)
        }
        await load(done, html: "<html><body>done</body></html>")
        stalled.webView.loadHTMLString(
            "<html><body><img src='artemis-stall://x.png'></body></html>",
            baseURL: URL(string: "https://selftest.example/"))
        for _ in 0..<20 where !stalled.isLoading { try? await Task.sleep(for: .milliseconds(50)) }

        let width: CGFloat = 200
        let hosting = NSHostingView(
            rootView: HStack(spacing: 0) {
                PageLoadBar(tab: stalled, accent: .blue).frame(width: width)
                PageLoadBar(tab: done, accent: .blue).frame(width: width)
            }
            .frame(width: width * 2, height: 8, alignment: .top))
        hosting.frame = NSRect(x: 0, y: 0, width: width * 2, height: 8)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        /// whether each half of the strip has anything drawn in it
        func inked() -> (left: Bool, right: Bool) {
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
            else { return (false, false) }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            func any(_ xs: StrideTo<Int>) -> Bool {
                xs.contains { x in (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.1 } }
            }
            let half = rep.pixelsWide / 2
            return (any(stride(from: 0, to: half, by: 4)), any(stride(from: half, to: rep.pixelsWide, by: 4)))
        }

        try? await Task.sleep(for: .milliseconds(500))
        let loading = inked()
        record(
            "load bar: only the loading pane draws a bar",
            stalled.isLoading && loading.left && !loading.right,
            "loading=\(stalled.isLoading) left=\(loading.left) right=\(loading.right)")

        let before = stalled.progress
        stalled.stopLoading()
        for _ in 0..<20 where stalled.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        record(
            "load bar: a stopped load skips the run to the end",
            !stalled.isLoading && !stalled.isFinishingLoad && stalled.progress == before,
            "loading=\(stalled.isLoading) finishing=\(stalled.isFinishingLoad) progress \(before)→\(stalled.progress)")
        // the fade rides the main thread, which the suite keeps busy
        let clock = ContinuousClock()
        let start = clock.now
        var stopped = inked()
        while stopped.left || stopped.right, clock.now - start < .seconds(2) {
            try? await Task.sleep(for: .milliseconds(50))
            stopped = inked()
        }
        record(
            "load bar: and its bar is gone", !stopped.left && !stopped.right,
            "after \(clock.now - start)")

        // WebKit can report loading for good once the newest navigation ended
        let outlived = manager.newTab(configuration: configuration, select: false)
        defer { manager.close(outlived) }
        let navigation = outlived.webView.loadHTMLString(
            "<html><body><img src='artemis-stall://y.png'></body></html>", baseURL: URL(string: "https://selftest.example/"))
        await settle { outlived.isLoading && outlived.url != nil }
        outlived.webView(outlived.webView, didFinish: navigation)
        let ended = (webKit: outlived.webView.isLoading, tab: outlived.isLoading)
        await settle(.seconds(2)) { !outlived.isFinishingLoad }
        record(
            "load bar: the newest navigation finishing ends the tab's load, though WebKit reports one",
            ended.webKit && !ended.tab && !outlived.isFinishingLoad, "\(ended) finishing=\(outlived.isFinishingLoad)")
        outlived.webView.loadHTMLString(
            "<html><body><img src='artemis-stall://z.png'></body></html>", baseURL: URL(string: "https://selftest.example/next"))
        await settle { outlived.isLoading }
        record("load bar: and the next navigation shows its load", outlived.isLoading)

        // a load asked for before WebKit has reported the stop: its isLoading never drops between the two
        let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!
        let (answers, answered) = AsyncStream<Void>.makeStream()
        guard
            let server = LiveLoopback(reply: { path, port in
                let slow = path.hasPrefix("/slow")
                if slow { Thread.sleep(forTimeInterval: 0.8) }
                if path.hasPrefix("/cross") { answered.yield() }
                if path.hasPrefix("/hop") {
                    return Data("HTTP/1.1 302 Found\r\nLocation: http://localhost:\(port)/landed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                let image = path == "/first" || path == "/second" ? "<img src=/slow\(path)>" : ""
                let links = path == "/links" ? "<a id=plain href=/file>file</a>" : ""
                let body = slow ? gif : Data("<!doctype html><title>bar</title><h1>bar</h1>\(image)\(links)".utf8)
                let type = slow ? "image/gif" : path == "/file" ? "text/html\r\nContent-Disposition: attachment" : "text/html"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("load bar: a loopback server starts", false) }
        defer { server.close() }
        let tab = manager.newTab(select: false)
        defer { manager.close(tab) }
        tab.load(URL(string: "http://127.0.0.1:\(server.port)/first")!)
        for _ in 0..<40 where tab.progress < 0.5 { try? await Task.sleep(for: .milliseconds(50)) }
        tab.stopLoading()
        tab.load(URL(string: "http://127.0.0.1:\(server.port)/second")!)
        var lagged = false
        var finished = false
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(20))
            if tab.isLoading, tab.progress != tab.webView.estimatedProgress { lagged = true }
            if tab.isFinishingLoad { finished = true }
            if !tab.webView.isLoading, finished || !tab.isLoading { break }
        }
        record(
            "load bar: a load started straight after a stop tracks its own progress and runs to the end",
            !lagged && finished && tab.progress == 1,
            "lagged=\(lagged) finished=\(finished) progress \(tab.progress) vs WebKit \(tab.webView.estimatedProgress)")

        // a load asked for as a cross-site load commits: WebKit drops it, yet reports it pending for good
        var dropped: [String] = []
        var answer = answers.makeAsyncIterator()
        for attempt in 0..<8 {
            let base = URL(string: "http://127.0.0.1:\(server.port)/base\(attempt)")!
            tab.load(base)
            for _ in 0..<150 where tab.webView.isLoading || tab.url != base { try? await Task.sleep(for: .milliseconds(20)) }
            tab.load(URL(string: "http://localhost:\(server.port)/cross\(attempt)")!)
            await answer.next()
            let second = URL(string: "http://127.0.0.1:\(server.port)/second\(attempt)")!
            tab.load(second)
            for _ in 0..<150 where tab.webView.isLoading || tab.url != second { try? await Task.sleep(for: .milliseconds(20)) }
            if tab.webView.isLoading || tab.url != second {
                let was = "\(tab.url?.lastPathComponent ?? "nothing"), \(tab.webView.isLoading ? "loading" : "loaded")"
                // a miss waits 5 s more, telling a slow load from a lost one
                for _ in 0..<250 where tab.webView.isLoading || tab.url != second { try? await Task.sleep(for: .milliseconds(20)) }
                dropped.append("\(attempt): on \(was); 5 s later on \(tab.url?.lastPathComponent ?? "nothing"), \(tab.webView.isLoading ? "loading" : "loaded")"
                    + "; trace " + (tab.loadTrace?.lines.suffix(12).joined(separator: " | ") ?? "off"))
            }
        }
        record(
            "load bar: a load asked for as a cross-site load commits still happens, and loading ends",
            dropped.isEmpty, dropped.joined(separator: "; "))

        var lost: [String] = []
        let landed = URL(string: "http://localhost:\(server.port)/landed")!
        for attempt in 0..<4 {
            let base = URL(string: "http://127.0.0.1:\(server.port)/base\(attempt)")!
            tab.load(base)
            for _ in 0..<150 where tab.webView.isLoading || tab.url != base { try? await Task.sleep(for: .milliseconds(20)) }
            tab.load(URL(string: "http://localhost:\(server.port)/cross\(attempt)")!)
            await answer.next()
            tab.load(URL(string: "http://127.0.0.1:\(server.port)/hop\(attempt)")!)
            for _ in 0..<150 where tab.webView.isLoading || tab.url != landed { try? await Task.sleep(for: .milliseconds(20)) }
            if tab.webView.isLoading || tab.url != landed {
                lost.append("\(attempt): on \(tab.url?.lastPathComponent ?? "nothing"), \(tab.webView.isLoading ? "loading" : "loaded")")
            }
        }
        record(
            "load bar: and so does one that redirects to another site", lost.isEmpty, lost.joined(separator: "; "))

        // a download waiting on the site's answer holds its navigation open
        let origin = "http://127.0.0.1:\(server.port)"
        let links = URL(string: origin + "/links")!
        tab.sitePermissions?.forget(origin)
        await pressNatively(on: nil)
        tab.load(links)
        for _ in 0..<150 where tab.webView.isLoading || tab.url != links { try? await Task.sleep(for: .milliseconds(20)) }
        tab.webView.evaluateJavaScript("document.getElementById('plain').click()", completionHandler: nil)
        let waits = { manager.permissionQueue.contains { $0.tabID == tab.id } }
        for _ in 0..<150 where !waits() { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(300))
        let waiting = (asked: waits(), held: tab.webView.isLoading, loading: tab.isLoading, finishing: tab.isFinishingLoad)
        record(
            "load bar: a download waiting on the site's answer shows no bar",
            waiting.asked && !waiting.loading && !waiting.finishing, "\(waiting)")
        tab.load(URL(string: origin + "/first")!)
        var shown = false
        for _ in 0..<150 where tab.webView.isLoading {
            if tab.isLoading { shown = true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        record(
            "load bar: and a load started while it waits shows one",
            shown && !tab.isLoading && tab.url?.lastPathComponent == "first" && !waits(),
            "shown=\(shown) loading=\(tab.isLoading) on \(tab.url?.lastPathComponent ?? "nothing") asked=\(waits())")

        // an isolated (COOP) page woken from sleep moves process; WebKit keeps loading after its wake fails
        do {
            let answersEmpty = OSAllocatedUnfairLock(initialState: false)
            guard
                let isolating = LiveLoopback(reply: { _, _ in
                    let head = "Cross-Origin-Opener-Policy: same-origin\r\nCache-Control: no-store\r\nConnection: close\r\n"
                    if answersEmpty.withLock({ $0 }) { return Data("HTTP/1.1 204 No Content\r\n\(head)Content-Length: 0\r\n\r\n".utf8) }
                    let body = Data("<!doctype html><title>isolated</title>".utf8)
                    return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\(head)Content-Length: \(body.count)\r\n\r\n".utf8) + body
                })
            else { return record("load bar: an isolated page's server starts", false) }
            defer { isolating.close() }
            let sleeper = manager.newTab(url: URL(string: "http://127.0.0.1:\(isolating.port)/isolated")!, select: true)
            defer { manager.close(sleeper) }
            await settle { sleeper.url != nil && !sleeper.webView.isLoading }
            let cover = manager.newTab(select: true, opensBar: false)
            defer { manager.close(cover) }
            sleeper.hibernate()
            answersEmpty.withLock { $0 = true }
            try? await Task.sleep(for: .seconds(1))
            manager.focus(sleeper)
            sleeper.activateIfNeeded()
            let failed = { sleeper.loadTrace?.lines.contains { $0.contains("didFailProvisional 102 ") } == true }
            await settle { failed() }
            await settle { !sleeper.isLoading }
            record(
                "load bar: a woken page whose load fails after moving process ends its load",
                failed() && !sleeper.isLoading, "failed \(failed()), tab \(sleeper.isLoading), WebKit \(sleeper.webView.isLoading)")
        }
    }

    /// a scheme whose requests never answer, so a page using it never finishes loading
    final class StallScheme: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {}
        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

    /// rasterise a view for comparison — the only way to test what was drawn
    static func render<V: View>(_ view: V) -> Data? {
        let renderer = ImageRenderer(
            content: view.frame(width: 220, height: 20).background(Color.black))
        renderer.scale = 2
        return renderer.nsImage?.tiffRepresentation
    }
}
#endif
