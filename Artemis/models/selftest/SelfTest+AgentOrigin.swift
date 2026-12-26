// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a task's act, an acting script and native input each land only on the origin they were checked on
    static func testAgentOrigin(manager: TabManager) async {
        let defaults = UserDefaults.standard, mode = defaults.object(forKey: AgentTask.Mode.storageKey)
        let previous = manager.selectedTabID, program = AgentTask.program, panel = manager.isAgentPanelVisible
        let page = #"<html><body><input id=n aria-label="Note"><script>n.focus()</script></body></html>"#
        guard let first = serveLoopback(page), let second = serveLoopback(page) else {
            return record("agent origin: two loopback pages are served", false)
        }
        // one host, two ports: the same site to a host check, two origins
        let here = URL(string: "http://127.0.0.1:\(first.port)/")!, there = URL(string: "http://127.0.0.1:\(second.port)/")!
        let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        AgentTask.program = fake
        defaults.removeObject(forKey: AgentTask.Mode.storageKey)
        let tab = manager.newTab(url: here, select: true)
        defer {
            for socket in [first.socket, second.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            manager.close(tab)
            manager.selectedTabID = previous
            manager.isAgentPanelVisible = panel
            AgentTask.program = program
            defaults.set(mode, forKey: AgentTask.Mode.storageKey)
            try? FileManager.default.removeItem(at: fake)
        }
        func field() async -> String { await holdCall(tab, "return document.getElementById('n')?.value ?? 'none';") }
        func arrive(_ url: URL) async {
            if tab.url != url { tab.load(url) }
            await settle(.seconds(15)) { tab.url == url && !tab.webView.isLoading && manager.unlockedContentTab === tab }
            await settle(.seconds(5)) { await holdCall(tab, "return document.activeElement?.id ?? '';") == "n" }
        }
        func refusal(_ body: () async throws -> Void) async -> String {
            do {
                try await body()
                return "done"
            } catch {
                return (error as? AgentFailure)?.message ?? "\(error)"
            }
        }
        await tab.settle()
        await arrive(here)
        guard let task = AgentTask(in: manager) else { return record("agent origin: a task starts in a main window", false) }
        defer { task.close() }
        task.send("look at this page")
        await agentSettled(task)
        guard let fd = agentConnect(task: task) else { return record("agent origin: the agent socket is open while a task runs", false) }
        defer { close(fd) }

        async let late = agentCall(fd, "type_text", ["tab": tab.id.uuidString, "text": "agent-words"])
        await settle(.seconds(10)) { !task.questions.isEmpty }
        let asked = task.questions.first?.title ?? ""
        await arrive(there)
        if let question = task.questions.first { task.answer(question, .once) }
        let refused = await late, elsewhere = await field()
        record(
            "agent origin: text a task's user was asked about on one port isn't typed once the tab is on another",
            asked.hasPrefix("Type into") && refused.failed && refused.text.contains("page changed while") && elsewhere.isEmpty,
            "\(asked) | \(refused.text) | \(elsewhere)")

        await arrive(here)
        let stopped = await refusal { _ = try await AgentBridge.act(tab, at: there, "return A.typeText(text);", ["text": "other-port"]) }
        let untouched = await field()
        let typed = await refusal { _ = try await AgentBridge.act(tab, at: here, "return A.typeText(text);", ["text": "this-port"]) }
        let kept = await field()
        record(
            "agent origin: an acting script refuses in a document of another origin than its act's, and acts in its own",
            stopped.contains("page changed before") && untouched.isEmpty && typed == "done" && kept == "this-port",
            "\(stopped) | \(untouched) | \(typed) | \(kept)")

        _ = try? await AgentBridge.page(tab, "return A.typable();")
        let barred = await refusal { try await AgentBridge.armed(tab, at: there) { try AgentInput.insert("-elsewhere", in: tab.webView) } }
        let clean = await field()
        _ = try? await AgentBridge.page(tab, "return A.typable();")
        let sent = await refusal { try await AgentBridge.armed(tab, at: here) { try AgentInput.insert("-native", in: tab.webView) } }
        let both = await field()
        record(
            "agent origin: native input is held back once the tab is off the origin it was checked on, and sent while on it",
            barred.contains("page changed before") && clean == "this-port" && sent == "done" && both == "this-port-native",
            "\(barred) | \(clean) | \(sent) | \(both)")
    }
}
#endif
