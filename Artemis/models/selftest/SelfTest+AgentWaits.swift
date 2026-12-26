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
    static func testAgentWaits(manager: TabManager) async {
        let vscode = { (version: String) in "claude-code — /Users/u/.vscode/extensions/anthropic.claude-code-\(version)-darwin-arm64/resources/native-binary/claude" }
        let older = AgentBridge.identity(vscode("2.1.326")), newer = AgentBridge.identity(vscode("2.1.331"))
        let elsewhere = AgentBridge.identity(vscode("2.1.331").replacing("anthropic.", with: "evil."))
        let otherBinary = AgentBridge.identity(vscode("2.1.331") + "2")
        let local = "claude-code — /Users/u/.local/share/claude/versions/*"
        let folded = AgentBridge.unique([vscode("2.1.326"), local, vscode("2.1.330"), vscode("2.1.331"), local])
        let unversioned = "x — /opt/py/python3.15/bin/agent"
        record(
            "agent approvals: one install's versions share one approval, another folder or binary doesn't, and old per-version rows fold into one",
            older == newer && newer.contains("/anthropic.claude-code-*-darwin-arm64/") && elsewhere != newer && otherBinary != newer
                && AgentBridge.identity(local.replacing("*", with: "2.1.331")) == local && folded == [newer, local]
                && AgentBridge.identity(newer) == newer && AgentBridge.identity(unversioned) == unversioned,
            "\(newer) | \(elsewhere) | \(folded)")

        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, patience = AgentBridge.approvalPatience
        let page = "<html><body><a href=\"/file.bin\" download=\"file.bin\">Get</a> <button onclick=\"document.title = String(confirm('Sure?'))\">Ask</button></body></html>"
        guard let served = serveLoopback(page) else { return record("agent waits: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: false)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            tab.answerDialog(false)
            manager.close(tab)
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            AgentBridge.approvalPatience = patience
        }
        await tab.settle()
        guard let fd else { return record("agent waits: an outside client attaches", false) }
        let id = tab.id.uuidString
        func click(_ label: String) async -> (text: String, failed: Bool, seconds: Double) {
            let outline = await agentCall(fd, "take_snapshot", ["tab": id]).text
            let uid = outline.split(separator: "\n").first { $0.contains("\"\(label)\"") }?.firstMatch(of: /uid=(e\d+)/).map { String($0.1) } ?? "missing"
            let start = Date()
            let reply = await agentCall(fd, "click", ["tab": id, "uid": uid])
            return (reply.text, reply.failed, Date().timeIntervalSince(start))
        }
        let download = await click("Get")
        let listed = await agentCall(fd, "list_tabs")
        let pending = await agentCall(fd, "wait_for", ["tab": id, "timeout_ms": 1000])
        async let answered = agentCall(fd, "wait_for", ["tab": id, "timeout_ms": 5000])
        try? await Task.sleep(for: .milliseconds(600))
        let core = BrowserCore.shared
        if let index = core.permissionQueue.firstIndex(where: { $0.tabID == tab.id }) { core.permissionQueue.remove(at: index).answer(.deny) }
        let (answer, _) = await answered
        record(
            "agent waits: a click that asks the user about a download returns at once saying so, list_tabs shows it, and wait_for holds until the user answers",
            !download.failed && download.seconds < 8 && download.text.contains("waiting for the user to allow 127.0.0.1 to download files")
                && listed.text.contains("waitingForUser") && !pending.failed && pending.text.hasPrefix("Still waiting")
                && answer.hasPrefix("The user has answered"),
            "\(download.text.suffix(120)) \(Int(download.seconds))s | \(pending.text.prefix(60)) | \(answer.prefix(60))")

        let confirm = await click("Ask")
        tab.answerDialog(true)
        await settle(.seconds(3)) { tab.webView.title == "true" }
        record(
            "agent waits: a click whose page then asks the user a question returns at once saying so, and the page goes on once answered",
            !confirm.failed && confirm.seconds < 5 && confirm.text.contains("answer a question from 127.0.0.1") && tab.webView.title == "true",
            "\(confirm.text.prefix(120)) \(Int(confirm.seconds))s \(tab.webView.title ?? "nil")")

        bridge.isEnabled = false
        let off = await shimCall("list_tabs")
        record("agent waits: with agents off in an open Artemis, the stdio server says to ask for the switch", off == AgentBridge.agentsOff, off)
        record(
            "agent waits: that message points to the switch by the card Settings shows it in",
            off.contains("the switch under \(SettingID.agentsEnabled.entry.section ?? "no section") in Artemis › Settings › Agent"), off)

        bridge.isEnabled = true
        AgentBridge.approvalPatience = .seconds(1)
        // the alert is the app's modal; nothing else answers it in a lab
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if NSApp.modalWindow != nil { NSApp.abortModal() } }
        func stranger() -> Int32? {
            guard let fd = AgentSocket.connect() else { return nil }
            var patience = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            AgentSocket.writeAll(fd, AgentSocket.line(["attach": ["version": 1, "client": ["name": "Waiting test", "parentPath": "/selftest-waits"]]]))
            return fd
        }
        guard let asking = stranger() else { return record("agent waits: a new agent connects", false) }
        let held = await agentCall(asking, "list_tabs")
        let alert = NSApp.modalWindow != nil
        NSApp.abortModal()
        close(asking)
        try? await Task.sleep(for: .milliseconds(300))
        var declined = (text: "no connection", failed: false)
        if let again = stranger() {
            declined = await agentCall(again, "list_tabs")
            close(again)
        }
        record(
            "agent waits: a call from an agent the user hasn't answered yet comes back saying to ask for Allow, and once declined, says so",
            held.failed && held.text.contains("asking the user whether to allow “Waiting test”") && alert
                && declined.failed && declined.text.contains("chose Don't Allow"),
            "\(held.text.prefix(80)) \(alert) | \(declined.text.prefix(80))")
    }

    /// approvals follow the launcher's verified signature, not its self-reported name or path
    static func testAgentSigners() async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, patience = AgentBridge.approvalPatience
        let ours = AgentSocket.signer(of: getpid()) ?? ""
        let adHoc = FileManager.default.temporaryDirectory.appending(path: "agent-launcher-\(UUID().uuidString)")
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-s", "-", "-f", "-i", Bundle.main.bundleIdentifier ?? "", adHoc.path]
        let made = (try? FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sh"), to: adHoc)) != nil && (try? sign.run()) != nil
        if made { await Task.detached { sign.waitUntilExit() }.value }
        defer {
            try? FileManager.default.removeItem(at: adHoc)
            bridge.isEnabled = false
            bridge.isEnabled = enabled
            bridge.approved = approved
            AgentBridge.approvalPatience = patience
        }
        bridge.isEnabled = true
        AgentBridge.approvalPatience = .seconds(1)
        func call(via launcher: URL?) async -> (text: String, asked: Bool) {
            let text = await shimCall("list_tabs", via: launcher)
            let asked = NSApp.modalWindow != nil
            if asked { NSApp.abortModal() }
            try? await Task.sleep(for: .milliseconds(300))
            return (text, asked)
        }
        let waiting = "asking the user whether to allow “Shim test”"
        bridge.approved = [ours]
        let same = await call(via: nil)
        bridge.approved = [ours.replacing(/\([A-Z0-9]{10}\)$/) { _ in "(B0B0B0B0B0)" }]
        let otherTeam = await call(via: nil)
        bridge.approved = [ours, "Shim test — \(adHoc.path)"]
        let unsigned = made && sign.terminationStatus == 0 ? await call(via: adHoc) : (text: "ad-hoc copy not made", asked: false)
        record(
            "agent approvals: one stored for this team's launcher lets it in, but not a launcher of another team, nor an ad-hoc one using the same name and path",
            ours.hasPrefix("\(Bundle.main.bundleIdentifier ?? "-") (") && !same.asked && !same.text.contains(waiting)
                && otherTeam.asked && otherTeam.text.contains(waiting) && unsigned.asked && unsigned.text.contains(waiting),
            "\(ours) | \(same.text.prefix(60)) \(same.asked) | \(otherTeam.text.prefix(60)) \(otherTeam.asked) | \(unsigned.text.prefix(60)) \(unsigned.asked)")
    }

    /// an approval lasts as long as the prompt's picker says, 30 days unless changed, and the window says who is connected
    static func testAgentExpiry() async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, patience = AgentBridge.approvalPatience
        let identity = "Expiry test — /selftest-expiry"
        defer {
            bridge.forget(identity)
            bridge.isEnabled = false
            bridge.isEnabled = enabled
            bridge.approved = approved
            AgentBridge.approvalPatience = patience
        }
        bridge.isEnabled = true
        AgentBridge.approvalPatience = .seconds(1)
        func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
            (view?.subviews ?? []).flatMap { [$0 as? V].compactMap { $0 } + views(type, in: $0) }
        }
        /// a connection's first call, and whether it raised the prompt, which `answer` then sees
        func connect(_ answer: (NSWindow) -> Void) async -> (fd: Int32, text: String, asked: Bool)? {
            guard let fd = AgentSocket.connect() else { return nil }
            var wait = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            AgentSocket.writeAll(fd, AgentSocket.line(["attach": ["version": 1, "client": ["name": "Expiry test", "parentPath": "/selftest-expiry"]]]))
            let text = await agentCall(fd, "list_tabs").text
            let alert = NSApp.modalWindow
            if let alert {
                answer(alert)
                // a click's stop takes a turn of the modal loop
                try? await Task.sleep(for: .milliseconds(300))
                if NSApp.modalWindow != nil { NSApp.abortModal() }
                try? await Task.sleep(for: .milliseconds(300))
            }
            return (fd, text, alert != nil)
        }
        var offered = "no picker"
        guard let first = await connect({ alert in
            offered = views(NSPopUpButton.self, in: alert.contentView).first?.titleOfSelectedItem ?? offered
            views(NSButton.self, in: alert.contentView).first { $0.title == "Allow" }?.performClick(nil)
        }) else { return record("agent expiry: a new agent connects", false) }
        await settle(.seconds(3)) { bridge.connectedTitle != nil }
        let shown = bridge.connectedTitle
        let days = bridge.approvedUntil[identity].map { $0.timeIntervalSinceNow / 86400 } ?? -1
        record(
            "agent expiry: the prompt offers 30 days, and allowing it stores that",
            first.asked && offered == "30 days" && bridge.approved.contains(identity) && (29.9...31.1).contains(days),
            "asked \(first.asked), offered \(offered), \(days) days")
        close(first.fd)
        await settle(.seconds(3)) { bridge.connectedTitle == nil }
        record(
            "agent expiry: the window names a connected agent while it is connected, and not after",
            shown == "Expiry test Connected" && bridge.connectedTitle == nil, "\(shown ?? "nil") then \(bridge.connectedTitle ?? "nil")")
        let again = await connect { _ in }
        if let again { close(again.fd) }
        bridge.lapse(identity)
        let late = await connect { _ in }
        if let late { close(late.fd) }
        record(
            "agent expiry: an approval in date lets its agent back in unasked, and one past its date asks again",
            again?.asked == false && late?.asked == true && late?.text.contains("asking the user whether to allow") == true
                && !bridge.approved.contains(identity),
            "\(again?.asked ?? true) | \(late?.asked ?? false) \(late?.text.prefix(60) ?? "")")
    }
}
#endif
