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
    static func testAgentOutsideMark(manager: TabManager) async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, previous = manager.selectedTabID
        guard let window = BrowserWindows.shared.window(of: manager),
            let served = serveLoopback("<html><body><button onclick=\"document.title='pressed'\">Go</button></body></html>")
        else { return record("agent activity: an outside client's page is served in a window", false) }
        let shown = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/shown")!, select: true)
        let behind = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/behind")!, select: false)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.close(shown)
            manager.close(behind)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
        }
        await shown.settle()
        await behind.settle()
        guard let fd else { return record("agent activity: an outside client attaches", false) }
        /// a click draws its mark only in an active, key, visible window whose page has come to rest
        func ready() async {
            NSApp.activate(ignoringOtherApps: true)
            becomeKey(window)
            await settle { NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible) }
            var held = 0, last: [NSRect] = []
            for _ in 0..<100 where held < 10 {
                let now = [window.frame, shown.webView.convert(shown.webView.bounds, to: nil)]
                held = now == last ? held + 1 : 0
                last = now
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        func click(_ tab: BrowserTab) async -> (text: String, failed: Bool) {
            let outline = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString]).text
            let uid = outline.split(separator: "\n").first { $0.contains("\"Go\"") }?.firstMatch(of: /uid=(e\d+)/).map { String($0.1) } ?? "missing"
            return await agentCall(fd, "click", ["tab": tab.id.uuidString, "uid": uid])
        }
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let writers = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix("SelfTest") }
            .filter { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains(/\.approved\s*(=[^=]|\.(append|insert|remove))/) }
        record(
            "agent bridge: nothing but the self-test writes the approved agents from outside the bridge",
            writers.isEmpty && FileManager.default.fileExists(atPath: sources.appending(path: "models/agent/AgentBridge.swift").path),
            "\(writers.map(\.lastPathComponent))")
        await ready()
        let seen = "\(manager.isShowing(shown)) \(window.occlusionState.contains(.visible)) \(NSApp.isActive)"
        let first = await click(shown)
        let drawn = AgentSprite.on(shown.webView) != nil, badged = AgentDriving.shared.driven.contains(shown.id)
        record(
            "agent activity: an outside client's click on a tab in view shows its mark there and badges the tab's row",
            !first.failed && drawn && badged, "\(first.text.prefix(30)) \(seen) \(drawn) \(badged)")

        await ready()
        let key = window.isKeyWindow
        let second = await click(behind)
        // key lost while another app is active is the user's doing, not the agent's
        let still = manager.selectedTabID == shown.id && (window.isKeyWindow == key || !NSApp.isActive)
        let unmarked = AgentSprite.on(behind.webView) == nil, rowed = AgentDriving.shared.driven.contains(behind.id)
        try? await Task.sleep(for: .seconds(AgentDriving.linger + 0.5))
        let cleared = !AgentDriving.shared.driven.contains(behind.id) && !AgentDriving.shared.driven.contains(shown.id)
        record(
            "agent activity: an outside client acting in a background tab moves no tab or window, draws no mark there, and its row's badge clears once it stops",
            !second.failed && still && unmarked && rowed && cleared, "\(second.text.prefix(80)) \(still) \(key)/\(window.isKeyWindow)/\(NSApp.isActive) \(unmarked) \(rowed) \(cleared)")
    }
}
#endif
