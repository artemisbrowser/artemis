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
    /// a saved secret the built-in agent fills is hidden from every other reader of the tab
    static func testAgentTaskFillHidden(manager: TabManager) async {
        func form(_ method: String) -> String {
            """
            <html><head><title>Sign in</title></head><body>
            <form action="/session" method="\(method)">
            <input name="user" autocomplete="username" aria-label="User">
            <input type="password" name="pass" autocomplete="current-password" aria-label="Pass">
            <button>Sign in</button>
            </form></body></html>
            """
        }
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard, store = PasswordStore.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, scripts = bridge.allowsScripts
        let advanced = bridge.powers, program = AgentTask.program, check = OwnerUnlock.check, previous = manager.selectedTabID
        let appleJS = defaults.bool(forKey: Scripting.allowsJavaScriptKey)
        let fake = fakeClaude(first: "claude-opus-5-5", later: "claude-opus-5-5")
        guard let post = serveLoopback(form("post")), let get = serveLoopback(form("get")) else {
            return record("agent task fill: the pages are served", false)
        }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(post.port)/")!, select: true)
        let byGet = manager.newTab(url: URL(string: "http://127.0.0.1:\(get.port)/")!, select: false)
        let login = store.save(origin: "http://127.0.0.1:\(post.port)", username: "selftest-hide", password: "Fake-Hide-Pass-3", in: tab.loginProfile)
        let getLogin = store.save(origin: "http://127.0.0.1:\(get.port)", username: "selftest-get", password: "Fake-Get-Pass-4", in: tab.loginProfile)
        var checks = 0
        OwnerUnlock.check = { _ in
            checks += 1
            return true
        }
        AgentTask.program = fake
        defaults.removeObject(forKey: AgentTask.Mode.storageKey)
        defaults.set(true, forKey: AgentTask.fillsSavedKey)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let task = AgentTask(in: manager), outsider = agentConnect(task: nil)
        defer {
            outsider.map { _ = close($0) }
            task?.close()
            for served in [post, get] {
                shutdown(served.socket, SHUT_RDWR)
                close(served.socket)
            }
            store.delete(login)
            store.delete(getLogin)
            manager.close(tab)
            manager.close(byGet)
            manager.selectedTabID = previous
            OwnerUnlock.check = check
            AgentTask.program = program
            defaults.removeObject(forKey: AgentTask.fillsSavedKey)
            defaults.set(appleJS, forKey: Scripting.allowsJavaScriptKey)
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.allowsScripts = scripts
            bridge.powers = advanced
            try? FileManager.default.removeItem(at: fake)
        }
        await tab.settle()
        await byGet.settle()
        await settle(.seconds(15)) { tab.url?.scheme == "http" && manager.unlockedContentTab === tab }
        guard let task, let outsider, let profile = tab.profileID else { return record("agent task fill: a task and an outside agent attach", false) }
        task.answers = { _ in .pick(0) }
        task.send("sign in")
        await agentSettled(task)
        task.adopt(byGet)
        guard let fd = agentConnect(task: task) else { return record("agent task fill: the task attaches", false) }
        defer { close(fd) }
        bridge.powers[profile] = AgentPower.stops[4]
        bridge.allowsScripts = true
        let id = tab.id.uuidString
        func value(_ tab: BrowserTab) async -> String { await holdCall(tab, "return document.querySelector('[type=password]').value;") }

        let filled = await agentCall(fd, "fill_saved", ["tab": id, "kind": "login"])
        let typed = await value(tab)
        let shot = await agentCall(outsider, "screenshot", ["tab": id])
        let script = await agentCall(outsider, "evaluate_script", ["tab": id, "function": "() => document.querySelector('[name=user]').value"])
        let waited = await agentCall(outsider, "wait_for", ["tab": id, "text": "Sign in", "timeout_ms": 500])
        let outline = await agentCall(outsider, "take_snapshot", ["tab": id])
        defaults.set(true, forKey: Scripting.allowsJavaScriptKey)
        let apple = await osascript(
            "tell application id \"\(Bundle.main.bundleIdentifier ?? "")\" to execute tab id \"\(id)\" javascript \"document.querySelector('[name=user]').value\"")
        let read = GetCurrentPageIntent()
        read.tab = TabEntity(tab)
        let shortcut = await (try? read.perform()) == nil
        record(
            "agent task fill: a login the built-in agent fills is hidden from outside agents, AppleScript, Shortcuts and saved tab state",
            !filled.failed && typed == "Fake-Hide-Pass-3" && tab.holdsAgentFill && shot.failed && script.failed && waited.failed
                && !outline.failed && outline.text.contains("[value hidden]") && !outline.text.contains("selftest-hide")
                && !apple.contains("selftest-hide") && shortcut && tab.persistableInteractionState == nil,
            "\(filled.text) \(tab.holdsAgentFill) | \(shot.text.prefix(60)) | \(script.text.prefix(60)) | \(waited.text.prefix(60)) | \(outline.text.suffix(160)) | \(apple) | \(shortcut)")

        let before = checks
        let refused = await agentCall(fd, "fill_saved", ["tab": byGet.id.uuidString, "kind": "login"])
        let left = await value(byGet)
        record(
            "agent task fill: the built-in agent fills no login into a form that sends it by GET",
            refused.failed && refused.text.contains("POST") && left.isEmpty && checks == before, "\(refused.text) '\(left)' \(checks - before)")
    }
}
#endif
