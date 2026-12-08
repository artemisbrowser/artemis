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
    /// what outside agents gain only in a profile where the user turned on advanced agent tools
    static func testAgentAdvanced(manager: TabManager) async {
        let html = """
            <html><head><title>Advanced</title></head><body>
            <button onclick="window.__c = confirm('Delete the draft?')">Delete</button>
            </body></html>
            """
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, previous = manager.selectedTabID
        guard let served = serveLoopback(html) else { return record("agent advanced: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        let jar = tab.dataStore.httpCookieStore
        let planted = [
            HTTPCookie(properties: [.name: "sid_selftest", .value: "SECRETVALUE1", .domain: "127.0.0.1", .path: "/", HTTPCookiePropertyKey("HttpOnly"): "TRUE"]),
            HTTPCookie(properties: [
                .name: "pref_selftest", .value: "SECRETVALUE2", .domain: "127.0.0.1", .path: "/", .secure: "TRUE",
                .sameSitePolicy: HTTPCookieStringPolicy.sameSiteStrict.rawValue,
            ]),
            HTTPCookie(properties: [.name: "elsewhere_selftest", .value: "SECRETVALUE3", .domain: "other.selftest.example", .path: "/"]),
        ].compactMap { $0 }
        for cookie in planted { await jar.setCookie(cookie) }
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            tab.abandonDialog()
            manager.close(tab)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            Task { for cookie in planted { await jar.deleteCookie(cookie) } }
        }
        await tab.settle()
        guard let fd, let profile = tab.profileID else { return record("agent advanced: an outside client attaches", false) }
        let id = tab.id.uuidString
        func listed() async -> Set<String> {
            let tools = ((await shim("tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
            return Set(tools.compactMap { $0["name"] as? String })
        }
        func ask(_ script: String) async {
            _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => { \(script) }, 50); 0")
            await settle(.seconds(5)) { tab.pendingDialog != nil }
        }
        /// a dialog left up holds the page's scripts, so it is cancelled first
        func page(_ key: String) async -> String {
            guard tab.pendingDialog == nil else {
                tab.answerDialog(false)
                return "dialog still up"
            }
            return await holdCall(tab, "return String(window.\(key));")
        }

        let offList = await listed()
        let offClick = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Delete", in: await agentCall(fd, "take_snapshot", ["tab": id]).text)])
        let offAnswer = await agentCall(fd, "handle_dialog", ["tab": id, "accept": true])
        let stillUp = tab.pendingDialog != nil
        tab.answerDialog(false)
        let offCookies = await agentCall(fd, "list_cookies", ["tab": id])

        bridge.powers = [profile: AgentPower.stops[4]]
        let onList = await listed()
        record(
            "agent advanced: the advanced tools are absent from an outside agent's list until a profile turns them on",
            !offList.isEmpty && offList.isDisjoint(with: AgentBridge.advancedTools) && onList.isSuperset(of: AgentBridge.advancedTools),
            "off \(offList.sorted()) | on \(onList.sorted())")

        let onClick = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Delete", in: await agentCall(fd, "take_snapshot", ["tab": id]).text)])
        let declined = await agentCall(fd, "handle_dialog", ["tab": id, "accept": false])
        let confirmed = await page("__c")
        await ask("window.__p = prompt('Your first name?', 'x');")
        let named = await agentCall(fd, "handle_dialog", ["tab": id, "accept": true, "text": "Ada"])
        let name = await page("__p")
        record(
            "agent advanced: an outside agent answers a page's confirm and prompt only where the option is on, and is told the question's words",
            offAnswer.failed && stillUp && !offClick.text.contains("handle_dialog")
                && onClick.text.contains("Delete the draft?") && onClick.text.contains("handle_dialog")
                && !declined.failed && confirmed == "false" && !named.failed && name == "Ada",
            "\(offAnswer.text) | up \(stillUp) | \(onClick.text) | \(declined.text) \(confirmed) | \(named.text) \(name)")

        await ask("window.__s = prompt('Enter your password to continue');")
        let typed = await agentCall(fd, "handle_dialog", ["tab": id, "accept": true, "text": "hunter2"])
        let held = tab.pendingDialog != nil
        let cancelled = await agentCall(fd, "handle_dialog", ["tab": id, "accept": false])
        let secret = await page("__s")
        record(
            "agent advanced: a prompt asking for a password takes no text from an agent, which can still cancel it",
            typed.failed && held && !cancelled.failed && secret == "null", "\(typed.text) | held \(held) | \(cancelled.text) \(secret)")

        let cookies = await agentCall(fd, "list_cookies", ["tab": id])
        record(
            "agent advanced: list_cookies gives the tab's site's cookie names and flags, never a value or another site's",
            offCookies.failed && !cookies.failed && cookies.text.contains("sid_selftest") && cookies.text.contains("pref_selftest")
                && cookies.text.contains("\"httpOnly\" : true")
                && cookies.text.contains("\"sameSite\" : \"\(HTTPCookieStringPolicy.sameSiteStrict.rawValue)\"")
                && !cookies.text.contains("SECRETVALUE") && !cookies.text.contains("elsewhere_selftest"),
            "\(offCookies.text) | \(cookies.text)")
    }
}
#endif
