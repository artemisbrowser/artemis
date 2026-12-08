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
    static func testAgentSearch(manager: TabManager) async {
        let profile = manager.currentProfile, chosen = profile.searchEngine, program = AgentTask.program
        let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        AgentTask.program = fake
        defer {
            profile.searchEngine = chosen
            AgentTask.program = program
            try? FileManager.default.removeItem(at: fake)
        }
        guard let task = AgentTask(in: manager) else { return record("agent search: a task starts in a main window", false) }
        defer { task.close() }
        var asked: [String] = []
        task.answers = {
            asked.append($0.detail.split(separator: "\n").last.map(String.init) ?? "")
            return .refuse
        }
        task.send("look something up")
        await agentSettled(task)
        guard let socket = agentConnect(task: task) else { return record("agent search: the task's session attaches", false) }
        defer { close(socket) }
        for engine in [SearchEngine.duckduckgo, .google] {
            profile.searchEngine = engine
            _ = await agentCall(socket, "search", ["query": "best espresso"])
        }
        record(
            "agent search: a search asks to open its profile's search engine, DuckDuckGo or whichever is chosen, and no other",
            asked == ["https://duckduckgo.com/?q=best%20espresso", "https://www.google.com/search?q=best%20espresso"],
            "\(asked)")

        await task.choose(.auto)
        defer { UserDefaults.standard.removeObject(forKey: AgentTask.Mode.storageKey) }
        await settle { task.classifies == true }
        let start = task.entries.count
        task.send("UNCHECKED")
        await agentSettled(task)
        await settle { task.processID == nil }
        let turn = task.entries.dropFirst(start)
        let input = (try? String(contentsOf: AgentTask.folders.appending(path: "\(task.id.uuidString)/input"), encoding: .utf8)) ?? ""
        task.send("again")
        await agentSettled(task)
        record(
            "agent auto: a run Claude Code ends because auto mode couldn't check an action says so once, runs no step, and the next prompt starts a new Claude Code",
            !task.isWorking && turn.filter { $0.kind == .problem }.map(\.text).contains { $0.hasPrefix("Auto mode couldn't check") }
                && !turn.contains { $0.kind == .problem && $0.text.contains("could not click") }
                && turn.filter { $0.kind == .agent }.count == 1 && !turn.contains { $0.kind == .step }
                && task.entries.last?.kind == .agent && input.split(separator: "\n").filter { $0.contains("UNCHECKED\"") }.count == 1,
            "\(turn.map { "\($0.kind) \($0.text)" }) | \(task.entries.last?.text ?? "")")
    }

    /// what `claude --version` prints
    @concurrent nonisolated static func cliRelease(_ program: URL) async -> String {
        let process = Process(), out = Pipe()
        process.executableURL = program
        process.arguments = ["--version"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "unrunnable" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// real key events, through the app's queue, at the panel's field in its own window
    /// the agent records need a task, which exists only while the agent is on
    static func agentOn(_ records: () async -> Void) async {
        let was = AgentTask.isEnabled
        AgentTask.isEnabled = true
        await records()
        AgentTask.isEnabled = was
    }
}
#endif
