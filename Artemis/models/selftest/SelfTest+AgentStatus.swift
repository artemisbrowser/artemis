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
    /// a prompt holding `HOLD` keeps the fake's turn open until its folder holds `release`
    static func testAgentStatus(manager: TabManager) async {
        let name = "agent status"
        let program = AgentTask.program, check = OwnerUnlock.check
        let fake = fakeClaude(first: "claude-fable-5-2[1m]", later: "claude-fable-5-2[1m]")
        AgentTask.program = fake
        OwnerUnlock.check = { _ in true }
        manager.showAgent(fresh: true)
        guard let (tab, host, socket) = await agentTab(manager), let task = manager.agentTask,
            let content = BrowserWindows.shared.window(of: manager)?.contentView
        else { return record("\(name): a task starts in a main window", false) }
        let origin = "http://\(host)"
        let release = AgentTask.folders.appending(path: "\(task.id.uuidString)/release")
        task.adopt(tab)
        task.send("HOLD")
        let fd = agentConnect(task: task)
        defer {
            FileManager.default.createFile(atPath: release.path, contents: nil)
            fd.map { _ = close($0) }
            shutdown(socket, SHUT_RDWR)
            close(socket)
            manager.endAgent()
            manager.close(tab)
            manager.currentProfile.sitePermissions.forget(origin)
            AgentTask.program = program
            OwnerUnlock.check = check
            try? FileManager.default.removeItem(at: fake)
        }
        guard let fd else { return record("\(name): the task's agent attaches", false) }

        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func status(in e: NSObject, depth: Int = 0) -> String? {
            if ax(e, "accessibilityIdentifier") as? String == "agent-status" { return ax(e, "accessibilityLabel") as? String }
            guard depth < 60 else { return nil }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { status(in: $0, depth: depth + 1) } }.first
        }
        var seen: [String] = []
        func shows(_ word: String?) async {
            await settle { status(in: content) == word }
            seen.append(status(in: content) ?? "none")
        }
        await shows("Thinking")
        let call = Task { await agentCall(fd, "wait_for", ["tab": tab.id.uuidString, "text": "never on this page", "timeout_ms": 1500]) }
        await shows("Browsing")
        let waited = await call.value.text
        await shows("Thinking")
        task.doing = "search"
        await shows("Searching")
        task.doing = nil
        manager.requestPermission([.location], origin: origin, tab: tab) { _ in }
        await shows("Waiting for you")
        task.questions.first.map { task.answer($0, .refuse) }
        await shows("Thinking")
        FileManager.default.createFile(atPath: release.path, contents: nil)
        await agentSettled(task)
        await shows(nil)
        record(
            "\(name): the working status names the step kind (Thinking between calls, Browsing in a wait, Searching, Waiting for you in an ask) and is gone when the task ends",
            seen == ["Thinking", "Browsing", "Thinking", "Searching", "Waiting for you", "Thinking", "none"],
            "\(seen) \(waited.prefix(60).debugDescription)")
    }
}
#endif
