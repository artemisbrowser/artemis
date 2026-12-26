// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// one-click connect against a stand-in home folder: no real config or `claude` is ever touched
    static func testAgentClients() async {
        let fm = FileManager.default
        let root = labFiles("selftest-agent-clients"), outside = labFiles("selftest-agent-clients-outside")
        for url in [root, outside] { try? fm.removeItem(at: url) }
        defer { for url in [root, outside] { try? fm.removeItem(at: url) } }
        func file(_ path: String, _ text: String?) {
            let url = root.appending(path: path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let text { try? Data(text.utf8).write(to: url) }
        }
        func bytes(_ path: String) -> Data? { fm.contents(atPath: root.appending(path: path).path) }
        func servers(_ path: String) -> [String: Any]? {
            bytes(path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["mcpServers"] as? [String: Any]
        }
        let ours: [String: Any] = ["command": AgentConfig.executable, "args": ["mcp"]]
        let claudePath = "Library/Application Support/Claude/claude_desktop_config.json"
        let cursorText = "{\n  \"mcpServers\": {\n    \"other\": {\n      \"command\": \"x\"\n    }\n  },\n  \"theme\": \"dark\"\n}\n"
        let codexText = "model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"x\"\nargs = [\"y\"]\n"
        file(claudePath, nil)
        file(".cursor/mcp.json", cursorText)
        file(".codex/config.toml", codexText)
        let connector = AgentConnector(home: root, searchPath: [root.appending(path: ".local/bin"), root.appending(path: "bin2")])
        await connector.refresh()
        let unmade = connector.links[.claude]
        for client in [AgentClient.claude, .cursor, .codex] { await connector.change(client, adding: true) }
        let afterAdd = [claudePath, ".cursor/mcp.json", ".codex/config.toml"].map(bytes)
        for client in [AgentClient.claude, .cursor, .codex] { await connector.change(client, adding: true) }
        let cursor = servers(".cursor/mcp.json"), cursorAll = bytes(".cursor/mcp.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let codex = bytes(".codex/config.toml").map { String(decoding: $0, as: UTF8.self) }
        record(
            "agent connect: a config not yet made reads as not added; Add writes only Artemis's entry into each config, creating none but the file, and Add again changes nothing",
            unmade?.target != nil && unmade?.error == nil && unmade?.entry == nil && (servers(claudePath)?[AgentConfig.server] as? NSDictionary)?.isEqual(to: ours) == true && servers(claudePath)?.count == 1
                && (cursor?[AgentConfig.server] as? NSDictionary)?.isEqual(to: ours) == true && (cursor?["other"] as? [String: String]) == ["command": "x"]
                && cursorAll?["theme"] as? String == "dark" && cursorAll?.count == 2
                && codex?.hasPrefix(codexText + "\n[mcp_servers.artemis]\n") == true
                && [AgentClient.claude, .cursor, .codex].allSatisfy { connector.links[$0]?.current == true && connector.links[$0]?.error == nil }
                && afterAdd == [claudePath, ".cursor/mcp.json", ".codex/config.toml"].map(bytes),
            "unmade \(unmade?.error ?? "no error"), codex \(codex ?? "none"), links \(connector.links.mapValues { "\($0.current) \($0.error ?? "")" })")

        for client in [AgentClient.claude, .cursor, .codex] { await connector.change(client, adding: false) }
        var shapes = ["{}", "{\"a\":1}", "{\"mcpServers\":{\"x\":{\"command\":\"y\"}}}", "{\n  \"a\": [1, {\"b\": \"}\"}]\n}",
                      "{\"mcpServers\":{}}", "{\n  \"mcpServers\": {}\n}\n"].map { Data($0.utf8) }
        shapes = shapes.filter { shape in
            guard case .write(let added) = (try? JSONEdit.adding(to: shape)) else { return true }
            return (try? JSONEdit.removing(from: added)) != .write(shape)
        }
        shapes += ["a = 1\n", "a = 1\r\n\r\n[x]\r\nb = 2\r\n", "[[mcp_servers]]\nname = \"a\"\n"].map { Data($0.utf8) }.filter { shape in
            guard case .write(let added) = (try? TOMLEdit.adding(to: shape)) else { return true }
            return (try? TOMLEdit.removing(from: added)) != .write(shape)
        }
        record(
            "agent connect: Remove gives each config back byte for byte, and deletes a file only Add made",
            bytes(claudePath) == nil && fm.fileExists(atPath: root.appending(path: "Library/Application Support/Claude").path)
                && bytes(".cursor/mcp.json") == Data(cursorText.utf8) && bytes(".codex/config.toml") == Data(codexText.utf8) && shapes.isEmpty,
            "unrestored \(shapes.map { String(decoding: $0, as: UTF8.self) })")

        await connector.change(.cursor, adding: true)
        await connector.change(.codex, adding: true)
        if var whole = cursorAll, var list = servers(".cursor/mcp.json") {
            list["added"] = ["command": "z"]
            whole["mcpServers"] = list
            if let rewritten = try? JSONSerialization.data(withJSONObject: whole, options: [.prettyPrinted, .sortedKeys]) {
                try? rewritten.write(to: root.appending(path: ".cursor/mcp.json"))
            }
        }
        let lateTable = "\n[mcp_servers.late]\ncommand = \"z\"\n"
        if let handle = try? FileHandle(forWritingTo: root.appending(path: ".codex/config.toml")) {
            handle.seekToEndOfFile()
            handle.write(Data(lateTable.utf8))
            try? handle.close()
        }
        await connector.change(.cursor, adding: false)
        await connector.change(.codex, adding: false)
        let kept = servers(".cursor/mcp.json")
        let codexKept = bytes(".codex/config.toml").map { String(decoding: $0, as: UTF8.self) }
        record(
            "agent connect: a config its app changed between Add and Remove loses only Artemis's entry",
            kept?.keys.sorted() == ["added", "other"] && codexKept == codexText + lateTable.dropFirst()
                && connector.links[.cursor]?.error == nil && connector.links[.codex]?.error == nil,
            "cursor \(kept?.keys.sorted() ?? []), codex \(codexKept ?? "none")")

        let crlf = Data("a = 1\r\n\r\n[mcp_servers.artemis]\r\ncommand = \"old\"\r\n".utf8)
        let crlfEntry = (try? TOMLEdit.entry(in: crlf)).flatMap { $0 }
        var tables = -1
        if case .write(let rewritten) = try? TOMLEdit.adding(to: crlf) {
            tables = String(decoding: rewritten, as: UTF8.self).components(separatedBy: "[mcp_servers.artemis]").count - 1
        }
        let elsewhere = ["[\"mcp_servers\"]\nartemis = { command = \"x\" }\n", "a = 1\r\nmcp_servers.artemis.command = \"x\"\r\n"]
            .filter { (try? TOMLEdit.adding(to: Data($0.utf8))) != nil }
        record(
            "agent connect: an entry with Windows line endings is found and replaced, and one under a quoted name is left alone",
            crlfEntry != nil && tables == 1 && elsewhere.isEmpty,
            "found \(crlfEntry != nil), tables \(tables), written over \(elsewhere)")

        let broken = "{\"mcpServers\": {\"other\": ", brokenTOML = "args = [\"a\",\n"
        file(".cursor/mcp.json", broken)
        file(".codex/config.toml", brokenTOML)
        await connector.change(.cursor, adding: true)
        await connector.change(.codex, adding: true)
        record(
            "agent connect: a malformed config stays untouched and the page says why",
            bytes(".cursor/mcp.json") == Data(broken.utf8) && bytes(".codex/config.toml") == Data(brokenTOML.utf8)
                && connector.links[.cursor]?.error?.contains("isn't valid JSON") == true
                && connector.links[.codex]?.error?.contains("isn't valid TOML") == true,
            "\(connector.links[.cursor]?.error ?? "no error") / \(connector.links[.codex]?.error ?? "no error")")

        try? fm.removeItem(at: root.appending(path: ".cursor"))
        try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(at: root.appending(path: ".cursor"), withDestinationURL: outside)
        try? fm.removeItem(at: root.appending(path: ".codex"))
        await connector.change(.cursor, adding: true)
        await connector.change(.codex, adding: true)
        record(
            "agent connect: a config folder that links outside home is refused, and no folder is made for an agent that isn't here",
            (try? fm.contentsOfDirectory(atPath: outside.path))?.isEmpty == true
                && connector.links[.cursor]?.error?.contains("links outside your home folder") == true
                && !fm.fileExists(atPath: root.appending(path: ".codex").path) && connector.links[.codex]?.target == nil,
            "\(connector.links[.cursor]?.error ?? "no error") / codex \(connector.links[.codex]?.error ?? "no error")")

        let bin = root.appending(path: ".local/bin"), said = bin.appending(path: "args")
        let fake = "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"${0%/*}/args\"\nif [ -f \"${0%/*}/fail\" ]; then echo 'boom: not signed in' >&2; exit 1; fi\n"
            + "if [ -f \"${0%/*}/linger\" ]; then /bin/sleep 20 & fi\n"
        for folder in [bin, root.appending(path: "bin2")] {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(fake.utf8).write(to: folder.appending(path: "claude"))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: "claude").path)
        }
        func ran() -> [String] { (try? String(contentsOf: said, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }
        await connector.refresh()
        let found = connector.links[.claudeCode]
        await connector.change(.claudeCode, adding: true)
        let added = ran()
        file(".claude.json", "{\"mcpServers\": {\"artemis\": {\"type\": \"stdio\", \"command\": \"\(AgentConfig.executable)\", \"args\": [\"mcp\"]}}}")
        try? fm.removeItem(at: said)
        await connector.change(.claudeCode, adding: true)
        let again = ran()
        await connector.change(.claudeCode, adding: false)
        let removed = ran()
        file(".claude.json", "{}")
        file(".local/bin/fail", "")
        await connector.change(.claudeCode, adding: true)
        let failed = connector.links[.claudeCode]
        record(
            "agent connect: Claude Code runs the first claude found with fixed arguments, once, and a failure shows its own words",
            found?.target == bin.appending(path: "claude")
                && added == ["mcp", "add", "--scope", "user", "artemis", "--", AgentConfig.executable, "mcp"] && again.isEmpty
                && removed == ["mcp", "remove", "--scope", "user", "artemis"]
                && failed?.error == "boom: not signed in" && failed?.entry == nil,
            "found \(found?.target?.path ?? "none"), add \(added), again \(again), remove \(removed), fail \(failed?.error ?? "none")")

        try? fm.removeItem(at: bin.appending(path: "fail"))
        file(".local/bin/linger", "")
        let start = ContinuousClock.now
        await connector.change(.claudeCode, adding: true)
        let took = ContinuousClock.now - start
        record(
            "agent connect: a claude that exits leaving a child on its output is done within 3 s",
            took < .seconds(3) && connector.links[.claudeCode]?.error == nil && connector.busy == nil,
            "took \(took), error \(connector.links[.claudeCode]?.error ?? "none")")
    }
}
#endif
