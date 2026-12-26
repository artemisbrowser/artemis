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
    static func testSitePool(manager: TabManager) async {
        guard
            let server = LiveLoopback(reply: { _, _ in
                let body = Data("<!doctype html><title>pool</title><p>pool".utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("sitepool: a loopback server starts", false) }
        defer { server.close() }
        func pid(_ tab: BrowserTab) -> Int32 { tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0 }
        let site = "http://pool.localhost:\(server.port)/"
        let before = manager.allTabs.filter { $0.url.flatMap(BrowserTab.site(of:)) == BrowserTab.site(of: URL(string: site)!) }
        var tabs: [BrowserTab] = []
        defer { tabs.forEach { manager.close($0) } }
        for page in 0..<(BrowserTab.processesPerSite + 2) {
            let tab = manager.newTab(url: URL(string: site + "p\(page)")!, select: false)
            tabs.append(tab)
            await tab.settle()
        }
        let pids = tabs.map(pid)
        let pool = Set(pids.prefix(BrowserTab.processesPerSite))
        record(
            "sitepool: a site's tabs fill \(BrowserTab.processesPerSite) processes, then join the least-loaded",
            before.isEmpty && pool.count == BrowserTab.processesPerSite && !pool.contains(0)
                && pids.suffix(2).allSatisfy(pool.contains) && pids[pids.count - 1] != pids[pids.count - 2],
            "pids \(pids), \(before.count) tabs already on the site")

        let mover = tabs.removeLast()
        defer { manager.close(mover) }
        _ = await loadRemote(mover, "http://127.0.0.1:\(server.port)/away")
        let kept = Array(pids.dropLast())
        record(
            "sitepool: a pooled tab leaves on a cross-site navigation and the rest stay put",
            !pool.contains(pid(mover)) && pid(mover) != 0 && tabs.map(pid) == kept,
            "moved to \(pid(mover)), rest \(tabs.map(pid))")

        // the process the fifth tab joined holds two of them
        let victim = pids[BrowserTab.processesPerSite]
        kill(victim, SIGKILL)
        for _ in 0..<50 where tabs.indices.contains(where: { kept[$0] == victim && pid(tabs[$0]) != 0 }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let after = tabs.map(pid)
        record(
            "sitepool: killing one pooled process takes out its tabs only",
            kept.filter { $0 == victim }.count == 2
                && zip(kept, after).allSatisfy { $0.0 == victim ? $0.1 == 0 : $0.0 == $0.1 },
            "killed \(victim), before \(kept), after \(after)")
        // the kill was each victim's first crash; a second within the minute is not a loop of its own
        let victims = tabs.indices.filter { kept[$0] == victim }.map { tabs[$0] }
        for tab in victims { tab.webViewWebContentProcessDidTerminate(tab.webView) }
        record(
            "sitepool: a crash shared by several tabs marks none of them as crashing in a loop",
            victims.count == 2 && victims.allSatisfy { $0.loadError == nil },
            victims.map { $0.loadError ?? "nil" }.joined(separator: ", "))
    }

    static func testSiteWake(manager: TabManager) async {
        guard
            let server = LiveLoopback(reply: { _, _ in
                let body = Data("<!doctype html><title>wake</title><p>wake".utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("sitewake: a loopback server starts", false) }
        defer { server.close() }
        let site = "http://wake.localhost:\(server.port)/", count = BrowserTab.processesPerSite * 3
        func pid(_ tab: BrowserTab) -> Int32 { tab.madeWebView?.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0 }
        func backs(_ tabs: [BrowserTab]) -> [String] {
            tabs.map { $0.madeWebView?.backForwardList.backItem?.url.lastPathComponent ?? "none" }
        }
        func megabytes(_ pids: Set<Int32>) -> Int {
            pids.reduce(0) { sum, pid in
                var info = rusage_info_v4()
                let ok = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                return sum + (ok == 0 ? Int(info.ri_phys_footprint >> 20) : 0)
            }
        }
        func wake(_ tabs: [BrowserTab], from: String, history: [String]) async {
            for tab in tabs {
                tab.activateIfNeeded()
                // a first wake launches its process: past 5 s with other labs running
                for _ in 0..<150 where tab.url?.lastPathComponent.hasPrefix("b") != true || tab.isLoading {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let pids = tabs.map(pid), pool = Set(pids), pages = tabs.map { $0.url?.lastPathComponent ?? "nil" }
            let shown = pages == history.map { "b" + $0.dropFirst() }
            let blank = tabs.enumerated().filter { $0.element.url?.lastPathComponent.hasPrefix("b") != true }.map { i, tab in
                "tab \(i): wk \(tab.madeWebView?.url?.lastPathComponent ?? "nil"), loading \(tab.madeWebView?.isLoading ?? false), "
                    + "error \(tab.loadError ?? "none"), trace \(tab.loadTrace?.lines.suffix(8) ?? [])"
            }
            record(
                "sitewake: \(tabs.count) tabs of one site \(from) show their pages in at most \(BrowserTab.processesPerSite) processes, back items kept",
                pool.count <= BrowserTab.processesPerSite && !pool.contains(0) && shown && backs(tabs) == history,
                "\(pool.count) processes, \(megabytes(pool)) MB; pids \(pids); pages \(shown ? "shown" : "\(pages) \(blank)"); back items \(backs(tabs) == history ? "kept" : "\(backs(tabs))"); "
                    + "restored again \(tabs.filter { $0.loadTrace?.lines.contains { $0.contains("restore never started") } == true }.count)")
        }
        let previous = manager.selectedTabID
        var tabs: [BrowserTab] = []
        defer {
            tabs.forEach { manager.close($0) }
            manager.selectedTabID = previous
        }
        for page in 0..<count {
            let tab = manager.newTab(url: URL(string: site + "a\(page)")!, select: false)
            tabs.append(tab)
            await tab.settle()
            _ = await loadRemote(tab, site + "b\(page)")
        }
        let history = backs(tabs), awake = Set(tabs.map(pid))
        record(
            "sitewake: \(count) tabs of one site load into \(BrowserTab.processesPerSite) processes, each with a page behind it",
            awake.count == BrowserTab.processesPerSite && history == (0..<count).map { "a\($0)" },
            "\(awake.count) processes, \(megabytes(awake)) MB; back items \(history)")

        for tab in tabs { tab.hibernate() }
        guard tabs.allSatisfy(\.isHibernated) else { return record("sitewake: every tab sleeps", false) }
        await wake(tabs, from: "woken from sleep", history: history)

        let blobs = tabs.map { ($0.url, $0.webView.interactionState) }
        tabs.forEach { manager.close($0) }
        tabs = blobs.compactMap { url, blob in
            guard let url else { return nil }
            let tab = BrowserTab(
                restoring: url, pinned: false, dataStore: manager.dataStore(for: manager.currentSpace))
            manager.wire(tab)
            manager.currentSpace.tabs.append(tab)
            tab.adopt(interactionState: blob)
            return tab
        }
        manager.currentSpace.normalizeTree()
        await wake(tabs, from: "restored from a saved session", history: history)

        // ⇧⌘T after closing a pin away from home: parked at home, then handed the closed page's history
        let pin = manager.newTab(url: URL(string: site + "home")!, select: false)
        await pin.settle()
        manager.togglePin(pin)
        _ = await loadRemote(pin, "http://127.0.0.1:\(server.port)/away")
        let away = pin.webView.interactionState
        manager.closeAndKeepPinned(pin)
        pin.adopt(interactionState: away)
        pin.activateIfNeeded()
        for _ in 0..<50 where pin.url?.path() != "/away" || pin.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        tabs.append(pin)
        let pool = Set(tabs.dropLast().map(pid))
        record(
            "sitewake: a pin reopened away from its home site stays out of that site's pooled processes",
            pin.url?.path() == "/away" && pid(pin) != 0 && !pool.contains(pid(pin)),
            "at \(pin.url?.absoluteString ?? "nil") in \(pid(pin)); home pool \(pool.sorted())")
    }
}
#endif
