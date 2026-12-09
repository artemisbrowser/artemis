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
    /// the agent's mark over a page of its own: the page can't find it, and a real click on it lands on the page
    /// a coding agent outside Artemis shows where it works as a task does, without moving the user's focus
    /// a page's permission request in a task's tab goes to the user in the panel, in every mode
    static func testAgentPermission(manager: TabManager) async {
        let name = "agent permission"
        let program = AgentTask.program, check = OwnerUnlock.check
        let fake = fakeClaude(first: "claude-fable-5-2[1m]", later: "claude-fable-5-2[1m]")
        AgentTask.program = fake
        OwnerUnlock.check = { _ in true }
        manager.showAgent(fresh: true)
        guard let (tab, host, socket) = await agentTab(manager), let task = manager.agentTask,
            let window = BrowserWindows.shared.window(of: manager), let content = window.contentView
        else { return record("\(name): a task starts in a main window", false) }
        let origin = "http://\(host)"
        manager.currentProfile.sitePermissions.forget(origin)
        let release = AgentTask.folders.appending(path: "\(task.id.uuidString)/release")
        task.adopt(tab)
        task.send("find pizza near me")
        await agentSettled(task)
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
            UserDefaults.standard.removeObject(forKey: AgentTask.Mode.storageKey)
            try? FileManager.default.removeItem(at: fake)
        }
        guard let fd else { return record("\(name): the task's agent attaches", false) }

        // the browser's own prompt answers a request outside the running turn's tabs
        func browserAsks() async -> Bool {
            var decided: PermissionDecision?
            manager.requestPermission([.location], origin: origin, tab: tab) { decided = $0 }
            try? await Task.sleep(for: .milliseconds(300))
            let queued = task.questions.isEmpty && manager.permissionQueue.contains { $0.tabID == tab.id }
            manager.answerPermission(.deny, remember: false)
            return queued && decided == .deny
        }
        let untouched = await browserAsks()
        _ = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString])

        var modes: [String] = []
        var decided: PermissionDecision?
        for mode in [AgentTask.Mode.manual, .auto, .bypass] {
            await task.choose(mode)
            decided = nil
            manager.requestPermission([.location], origin: origin, tab: tab) { decided = $0 }
            try? await Task.sleep(for: .milliseconds(300))
            let question = task.questions.first
            modes.append("\(task.mode) \(question?.title ?? "none") \(question?.permission == true) \(decided.map(\.rawValue) ?? "open")")
            guard let question, question.permission, decided == nil,
                !manager.permissionQueue.contains(where: { $0.tabID == tab.id })
            else { break }
            if mode != .bypass {
                task.answer(question, .refuse)
                _ = await agentCall(fd, "list_tabs")
            }
        }
        record(
            "\(name): a page's location request in an agent tab is asked in the panel, never answered by the agent, in Manual, Auto and Bypass",
            modes.count == 3 && modes.allSatisfy { $0.hasSuffix("\(host) wants to know your location true open") }
                && modes.last?.hasPrefix("bypass") == true,
            "\(modes)")

        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labelled(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
            if ax(e, "accessibilityLabel") as? String == label { return e }
            guard depth < 60 else { return nil }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { labelled(label, in: $0, depth: depth + 1) } }.first
        }
        let call = Task { await agentCall(fd, "list_tabs") }
        try? await Task.sleep(for: .milliseconds(800))
        let paused = task.questions.first?.permission == true && decided == nil
        let shown = labelled("Don't Allow", in: content) != nil && labelled("Allow", in: content) != nil
        _ = labelled("Don't Allow", in: content)?.perform(Selector(("accessibilityPerformPress")))
        let told = await call.value.text
        record(
            "\(name): it pauses the task's calls and shows Allow and Don't Allow inline; Don't Allow denies the page and tells the agent \"denied\" and nothing more",
            paused && shown && decided == .deny && task.questions.isEmpty
                && told.hasPrefix("[\(host) asked to know your location. The user denied it.]\n")
                && task.entries.last { $0.kind == .step }?.text == "Didn't allow \(host) to know your location",
            "\(paused) \(shown) \(decided.map(\.rawValue) ?? "open") \(task.questions.count) \(told.prefix(120).debugDescription)")

        FileManager.default.createFile(atPath: release.path, contents: nil)
        await agentSettled(task)
        let ended = await browserAsks()
        record(
            "\(name): in its tab before the running turn calls on it, and once the turn ends, a page's request gets the browser's own prompt",
            untouched && ended, "\(untouched) \(ended)")
    }
}
#endif
