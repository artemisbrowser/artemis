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
    /// a task acts only in tabs of the profile it started in, never in an incognito one
    static func testAgentProfiles(manager: TabManager) async {
        let previous = manager.selectedTabID
        let enabledBefore = AgentBridge.shared.isEnabled, program = AgentTask.program
        let fake = fakeClaude(first: "claude-opus-5-5", later: "claude-opus-5-5")
        AgentBridge.shared.isEnabled = false
        AgentTask.program = fake
        UserDefaults.standard.removeObject(forKey: AgentTask.Mode.storageKey)
        let elsewhere = manager.createProfile(name: "SelfTest Agent Elsewhere", icon: "person")
        guard let (tab, _, socket) = await agentTab(manager), let task = AgentTask(in: manager) else {
            manager.deleteProfile(elsewhere)
            return record("agent profiles: a task starts in a main window", false)
        }
        task.answers = { _ in .refuse }
        let foreign = manager.newTab(
            url: tab.url, configuration: BrowserTab.defaultConfiguration(dataStore: elsewhere.dataStore), select: false)
        let ghost = manager.newTab(
            url: tab.url, configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()), select: false)
        await foreign.settle()
        await ghost.settle()
        defer {
            task.close()
            shutdown(socket, SHUT_RDWR)
            close(socket)
            for page in [tab, foreign, ghost] { manager.close(page) }
            manager.deleteProfile(elsewhere)
            manager.selectedTabID = previous
            AgentBridge.shared.isEnabled = enabledBefore
            AgentTask.program = program
            try? FileManager.default.removeItem(at: fake)
        }
        var handed: [String] = []
        for page in [foreign, ghost] {
            manager.focus(page)
            await settle { manager.unlockedContentTab === page }
            task.send("what does this page say?")
            await agentSettled(task)
            handed.append("\(manager.unlockedContentTab === page) \(task.tabs.contains(page.id))")
        }
        record(
            "agent profiles: asking from another profile's tab or an incognito one hands the task neither",
            handed == ["true false", "true false"], "\(handed)")
        guard let fd = agentConnect(task: task) else {
            return record("agent profiles: the agent socket is open while a task runs", false)
        }
        defer { close(fd) }
        var refused: [String] = []
        for page in [foreign, ghost] {
            task.adopt(page)
            let read = await agentCall(fd, "take_snapshot", ["tab": page.id.uuidString])
            let listed = await agentCall(fd, "list_tabs")
            refused.append("\(read.failed && read.text.contains("profile")) \(!listed.text.contains(page.id.uuidString))")
        }
        task.adopt(tab)
        let own = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString])
        record(
            "agent profiles: a task handed another profile's tab or an incognito one neither lists nor reaches it, and reaches its own",
            refused == ["true true", "true true"] && !own.failed, "\(refused) \(own.text.prefix(120))")
    }

    /// a stand-in for Claude Code: answers each prompt as `first`, and as `later` from the third on;
    /// auto mode only while its folder holds no `refuse-auto`. LINGER, HOLD, BLOCKED, UNCHECKED and FOREIGN
    /// act out the cases below; `foreign` puts a second server in its server list or its init's tools;
    /// its first `pending` server lists are empty and say connectors are loading, and the next is empty too unless `foreign`
    static func fakeClaude(first: String, later: String, saying: String? = nil, foreign: Foreign? = nil, pending: Int = 0) -> URL {
        let script = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-claude-\(UUID().uuidString)")
        // the answer as the inside of a JSON string, safe between a shell's single quotes
        let said = saying.map {
            String(decoding: (try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed)) ?? Data(), as: UTF8.self)
                .dropFirst().dropLast().replacing("'", with: "'\\''")
        } ?? "reply '$n'"
        let artemis = #"{"name":"artemis","status":"pending"}"#
        let listed = foreign == .status ? artemis + #",{"name":"other","status":"pending"}"# : pending > 0 ? "" : artemis
        let source = """
            #!/bin/sh
            printf '%s\\n' "$*" > args
            printf '%s\\0' "$@" > argv
            n=0 asked=0
            while IFS= read -r line; do
              printf '%s\\n' "$line" >> input
              case "$line" in
                *'"control_response"'*) ;;
                *mcp_status*)
                  asked=$((asked+1)) servers='\(listed)' loading=
                  [ $asked -le \(pending) ] && servers= loading=',"connectorsPending":true'
                  echo '{"type":"control_response","response":{"subtype":"success","request_id":"servers","response":{"mcpServers":['"$servers"']'"$loading"'}}}' ;;
                *FOREIGN*)
                  echo '{"type":"control_request","request_id":"ask-foreign","request":{"subtype":"can_use_tool","tool_name":"mcp__other__other_tool","input":{},"tool_use_id":"tu-foreign"}}'
                  echo '{"type":"control_request","request_id":"ask-own","request":{"subtype":"can_use_tool","tool_name":"mcp__artemis__take_snapshot","input":{},"tool_use_id":"tu-own"}}'
                  echo '{"type":"result","subtype":"success","is_error":false}' ;;
                *interrupt*)
                  [ "$open" = 1 ] && echo '{"type":"result","subtype":"error_during_execution","is_error":true}'
                  open=0 ;;
                *LINGER*)
                  open=1
                  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"lingering"}]}}' ;;
                *set_permission_mode*)
                  mode=$(printf '%s' "$line" | sed 's/.*"mode":"\\([a-z]*\\)".*/\\1/')
                  if [ "$mode" = auto ] && [ -f refuse-auto ]; then
                    echo '{"type":"control_response","response":{"subtype":"error","request_id":"mode-auto","error":"Auto mode is unavailable"}}'
                  else
                    echo '{"type":"control_response","response":{"subtype":"success","request_id":"mode-'$mode'","response":{"mode":"'$mode'"}}}'
                  fi ;;
                *HOLD*)
                  while [ ! -f release ]; do sleep 0.1; done
                  echo '{"type":"result","subtype":"success","is_error":false}' ;;
                *BLOCKED*)
                  for i in 1 2 3; do
                    echo '{"type":"system","subtype":"permission_denied","tool_name":"mcp__artemis__click","tool_use_id":"tu-'$i'","decision_reason_type":"classifier","decision_reason":"[Destructive or Unwanted Actions]"}'
                  done
                  echo '{"type":"control_request","request_id":"ask-artemis","request":{"subtype":"can_use_tool","tool_name":"mcp__artemis__click","input":{"uid":"e1"},"tool_use_id":"tu-fallback"}}'
                  echo '{"type":"control_request","request_id":"ask-bash","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"true"},"tool_use_id":"tu-bash"}}'
                  echo '{"type":"control_request","request_id":"ask-other","request":{"subtype":"rewind_files"}}'
                  echo '{"type":"result","subtype":"success","is_error":false}' ;;
                *'UNCHECKED"'*)
                  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"I could not click Save."}]}}'
                  echo '{"type":"result","subtype":"success","is_error":true,"result":"I could not click Save.","permission_denials":[{"tool_name":"mcp__artemis__click","tool_use_id":"tu-u","tool_input":{},"auto_mode_unchecked":"no_verdict"}],"errors":["Auto mode could not check some actions Claude tried, so they did not run: mcp__artemis__click. To run them, try again or use another permission mode. [auto_mode_unchecked]"]}'
                  exit 1 ;;
                *) n=$((n+1))
                   model=\(first)
                   [ $n -gt 2 ] && model=\(later)
                   [ $n -eq 1 ] && echo '{"type":"system","subtype":"init","model":"'$model'","tools":["mcp__artemis__click"\(foreign == .initTools ? #","mcp__other__other_tool""# : "")],"mcp_servers":[{"name":"artemis","status":"connected"}]}'
                   printf '%s\\n' '{"type":"assistant","message":{"model":"'$model'","content":[{"type":"text","text":"\(said)"}]}}'
                   echo '{"type":"result","subtype":"success","is_error":false}' ;;
              esac
            done
            """
        try? source.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    enum Foreign { case status, initTools }

    static func agentSettled(_ task: AgentTask) async {
        for _ in 0..<100 where task.isWorking { try? await Task.sleep(for: .milliseconds(50)) }
    }
}
#endif
