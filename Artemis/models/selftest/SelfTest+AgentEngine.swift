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
    static func testAgentEngine(manager: TabManager) async {
        let script = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        let real = AgentTask.program, defaults = UserDefaults.standard
        defer {
            AgentTask.program = real
            try? FileManager.default.removeItem(at: script)
            defaults.removeObject(forKey: AgentModel.storageKey)
            defaults.removeObject(forKey: AgentEffort.storageKey)
        }
        AgentTask.program = script
        defaults.set("opus", forKey: AgentModel.storageKey)
        defaults.set("high", forKey: AgentEffort.storageKey)
        guard let task = AgentTask(in: manager) else { return record("agent engine: a task starts in a main window", false) }
        task.send("first")
        await agentSettled(task)
        task.send("second")
        await agentSettled(task)
        let folder = AgentTask.folders.appending(path: task.id.uuidString)
        let flags = (try? String(contentsOf: folder.appending(path: "args"), encoding: .utf8)) ?? ""
        let replies = task.entries.filter { $0.kind == .agent }.map(\.text)
        record(
            "agent engine: one Claude Code process, given no tools but Artemis's, answers turn after turn and names its model",
            replies == ["reply 1", "reply 2"] && !task.isWorking && flags.contains("--tools  --allowedTools mcp__artemis")
                && flags.contains("--restricted") && flags.contains("--strict-mcp-config") && task.model == "claude-fable-5-2",
            "\(replies) \(flags) \(task.model ?? "nil")")

        func stopLingering() async {
            task.send("LINGER")
            await settle { task.entries.last?.text == "lingering" }
            task.stop()
        }
        await stopLingering()
        await agentSettled(task)
        await stopLingering()
        task.send("third")
        await settle { task.entries.last?.text == "reply 3" }
        let problems = task.entries.filter { $0.kind == .problem }.map(\.text)
        record(
            "agent engine: Stop leaves no error behind, alone or with a prompt sent straight after",
            problems.isEmpty && task.entries.filter { $0.text == "lingering" }.count == 2 && task.entries.last?.text == "reply 3",
            "\(problems) \(task.entries.suffix(3).map(\.text))")
        task.close()
        record("agent engine: closing a task removes its folder", !FileManager.default.fileExists(atPath: folder.path))

        defaults.removeObject(forKey: AgentModel.storageKey)
        defaults.removeObject(forKey: AgentEffort.storageKey)
        guard let plain = AgentTask(in: manager) else { return }
        let unstarted = plain.launched == nil
        plain.send("first")
        await agentSettled(plain)
        let unchosen = (try? String(
            contentsOf: AgentTask.folders.appending(path: plain.id.uuidString).appending(path: "args"), encoding: .utf8)) ?? ""
        plain.close()
        record(
            "agent engine: Claude Code is started on the model and effort chosen, Sonnet at medium when none is, never on its own default",
            flags.contains("--model opus --effort high") && unchosen.contains("--model sonnet --effort medium") && unstarted
                && plain.launched.map { $0.model == .sonnet && $0.effort == .medium } == true
                && AgentModel.name("claude-opus-5-5-20260101") == "Opus 5.5" && AgentModel.name("claude-fable-5-2[1m]") == "Fable 5.2",
            "\(flags) | \(unchosen)")

        AgentTask.program = nil
        guard let lone = AgentTask(in: manager) else { return }
        lone.send("anyone?")
        record(
            "agent engine: without Claude Code the task says so and is not left working",
            lone.entries.last?.kind == .problem && !lone.isWorking, lone.entries.last?.text ?? "")
    }
}
#endif
