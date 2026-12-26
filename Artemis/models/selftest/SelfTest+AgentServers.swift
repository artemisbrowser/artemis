// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    static func testAgentServers(manager: TabManager) async {
        let program = AgentTask.program, stored = UserDefaults.standard.string(forKey: AgentTask.Mode.storageKey)
        defer {
            AgentTask.program = program
            UserDefaults.standard.set(stored, forKey: AgentTask.Mode.storageKey)
        }
        func told(_ task: AgentTask, _ name: String) -> String {
            (try? String(contentsOf: AgentTask.folders.appending(path: "\(task.id.uuidString)/\(name)"), encoding: .utf8)) ?? ""
        }
        UserDefaults.standard.set(AgentTask.Mode.manual.rawValue, forKey: AgentTask.Mode.storageKey)
        let refusal = "Claude Code had tools Artemis doesn't allow, so the task stopped."

        for (foreign, label) in [(Foreign.status, "lists a second MCP server"), (.initTools, "starts with another server's tool")] {
            let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2", foreign: foreign)
            AgentTask.program = fake
            guard let task = AgentTask(in: manager) else { return record("agent servers: a task starts in a main window", false) }
            task.send("first")
            await settle(.seconds(5)) { !task.isWorking && task.processID == nil }
            let sent = told(task, "input").contains(#""type":"user""#)
            record(
                "agent servers: a Claude Code that \(label) is stopped before the agent acts, and the user is told",
                task.entries.last?.text == refusal && task.entries.last?.kind == .problem && !task.entries.contains { $0.kind == .agent }
                    && task.processID == nil && !task.isWorking && sent == (foreign == .initTools),
                "\(task.entries.map(\.text)) sent \(sent) pid \(task.processID.map(String.init) ?? "nil")")
            task.close()
            try? FileManager.default.removeItem(at: fake)
        }

        for (pending, foreign, label) in [
            (2, nil, "whose connectors load and add none gets the prompt only then"),
            (2, Foreign.status, "whose connectors turn out to be a second server is stopped with nothing sent"),
            (.max, nil, "whose connectors never load is stopped with nothing sent"),
        ] as [(Int, Foreign?, String)] {
            let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2", foreign: foreign, pending: pending)
            AgentTask.program = fake
            guard let task = AgentTask(in: manager) else { return record("agent servers: a task starts in a main window", false) }
            task.send("first")
            await settle(.seconds(20)) { !task.isWorking }
            let lines = told(task, "input").split(separator: "\n")
            let asked = lines.prefix { !$0.contains(#""type":"user""#) }.filter { $0.contains("mcp_status") }.count
            let sent = lines.contains { $0.contains(#""type":"user""#) }
            let cleared = pending == 2 && foreign == nil
            let last = cleared ? "reply 1" : foreign == nil ? "Claude Code stopped." : refusal
            record(
                "agent servers: a Claude Code \(label)",
                sent == cleared && asked > 2 && task.entries.last?.text == last && task.entries.count == 2,
                "\(task.entries.map(\.text)) sent \(sent) after \(asked) lists")
            task.close()
            try? FileManager.default.removeItem(at: fake)
        }

        do {
            let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2", pending: 2)
            AgentTask.program = fake
            guard let task = AgentTask(in: manager) else { return record("agent servers: a task starts in a main window", false) }
            task.send("dropped-prompt")
            task.stop()
            let idle = !task.isWorking
            task.send("kept-prompt")
            await settle(.seconds(20)) { !task.isWorking }
            let input = told(task, "input")
            record(
                "agent servers: Stop while the connectors load leaves the task free, and only the next prompt goes out",
                idle && input.contains("kept-prompt") && !input.contains("dropped-prompt") && task.entries.last?.text == "reply 1",
                "idle \(idle) \(task.entries.map(\.text))")
            task.close()
            try? FileManager.default.removeItem(at: fake)
        }

        let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        defer { try? FileManager.default.removeItem(at: fake) }
        AgentTask.program = fake
        guard let task = AgentTask(in: manager) else { return }
        defer { task.close() }
        task.send("first")
        await agentSettled(task)
        let replied = task.entries.contains { $0.kind == .agent && $0.text == "reply 1" }
        var rounds: [String] = []
        for mode in [AgentTask.Mode.manual, .auto] {
            await task.choose(mode)
            task.send("FOREIGN")
            await agentSettled(task)
            await settle { told(task, "input").components(separatedBy: #""ask-own""#).count > rounds.count + 1 }
            let replies = told(task, "input").split(separator: "\n")
            func answered(_ request: String, _ word: String) -> Int {
                replies.filter { $0.contains("\"\(request)\"") && $0.contains(word) }.count
            }
            if answered("ask-foreign", "\"deny\"") == rounds.count + 1, answered("ask-foreign", "\"allow\"") == 0,
                answered("ask-own", "\"allow\"") == rounds.count + 1
            {
                rounds.append(task.mode.rawValue)
            }
        }
        record(
            "agent servers: another server's tool is denied in Manual and in Auto, while Artemis's own tools are let through",
            replied && rounds == ["Manual", "Auto"],
            "replied \(replied), rounds \(rounds)")
    }
}
#endif
