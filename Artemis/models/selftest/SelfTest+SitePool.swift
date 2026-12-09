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
}
#endif
