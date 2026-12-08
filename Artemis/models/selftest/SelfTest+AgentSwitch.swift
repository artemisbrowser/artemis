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
    static func testAgentSwitch(manager: TabManager) async {
        let script = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        let was = AgentTask.isEnabled, real = AgentTask.program
        defer {
            AgentTask.isEnabled = was
            AgentTask.program = real
            manager.endAgent()
            try? FileManager.default.removeItem(at: script)
        }
        AgentTask.program = script
        UserDefaults.standard.removeObject(forKey: AgentTask.enabledKey)
        manager.endAgent()
        let unset = !AgentTask.isEnabled
        func folders() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: AgentTask.folders.path)) ?? [] }
        let before = folders()
        manager.showAgent()
        let offered = manager.isAgentPanelVisible && manager.agentTask == nil && AgentTask(in: manager) == nil
        let idle = folders() == before
        record(
            "agent switch: the agent is off until it is turned on, and asking for it then starts no task and no Claude Code, only the offer",
            unset && offered && idle, "\(unset) \(offered) \(idle)")

        AgentTask.isEnabled = true
        manager.showAgent()
        guard let task = manager.agentTask else { return record("agent switch: turned on, asking for the agent starts a task", false) }
        task.send("first")
        await agentSettled(task)
        let folder = AgentTask.folders.appending(path: task.id.uuidString)
        let ran = FileManager.default.fileExists(atPath: folder.appending(path: "args").path)
        AgentTask.isEnabled = false
        record(
            "agent switch: turned on, a task runs; turning it off ends the task, hides the panel and leaves no new one startable",
            ran && manager.agentTask == nil && !manager.isAgentPanelVisible && AgentTask(in: manager) == nil
                && !FileManager.default.fileExists(atPath: folder.path),
            "\(ran) \(manager.agentTask == nil) \(manager.isAgentPanelVisible)")
    }
}
#endif
