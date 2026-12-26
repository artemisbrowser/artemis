// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

enum ConfigOutcome: Equatable {
    case unchanged, delete
    case write(Data)
}

/// the file isn't valid JSON or TOML
struct ConfigUnreadable: Error {}

/// our server in an `mcpServers` JSON config, edited as text so every other byte stays put
enum JSONEdit {
    /// what a file we created holds once our entry is gone
    private static let emptied = Data("{\n}\n".utf8)

    static func entry(in data: Data) throws -> (text: String, current: Bool)? {
        let scan = try Scan(data)
        guard let ours = try scan.servers()?.members.first(where: { $0.key == AgentConfig.server }) else { return nil }
        let value = try? JSONSerialization.jsonObject(with: Data(scan.b[ours.value..<ours.end])) as? [String: Any]
        let current = value?["command"] as? String == AgentConfig.executable && value?["args"] as? [String] == ["mcp"]
        return (String(decoding: scan.b[ours.keyAt..<ours.end], as: UTF8.self), current)
    }

    static func adding(to data: Data?) throws -> ConfigOutcome {
        guard let data, !data.isEmpty else {
            return .write(Data(("{\n  \"mcpServers\": {\n    \(member(indent: 4))\n  }\n}\n").utf8))
        }
        let scan = try Scan(data)
        var b = scan.b
        if let servers = try scan.servers() {
            if let ours = servers.members.first(where: { $0.key == AgentConfig.server }) {
                if try entry(in: data)?.current == true { return .unchanged }
                b.replaceSubrange(ours.value..<ours.end, with: value(indent: 4).utf8)
            } else {
                b.insert(contentsOf: ("\n    " + member(indent: 4) + (servers.members.isEmpty ? "" : ",")).utf8, at: servers.open + 1)
            }
        } else {
            let top = scan.object(at: scan.space(0))
            let added = "\n  \"mcpServers\": {\n    \(member(indent: 4))\n  }" + (top.members.isEmpty ? "" : ",")
            b.insert(contentsOf: added.utf8, at: top.open + 1)
        }
        return .write(Data(b))
    }

    static func removing(from data: Data) throws -> ConfigOutcome {
        let scan = try Scan(data)
        guard let servers = try scan.servers(), let at = servers.members.firstIndex(where: { $0.key == AgentConfig.server }) else {
            return .unchanged
        }
        var b = scan.b
        b.removeSubrange(scan.cut(at, of: servers))
        let rest = try Scan(Data(b))
        if let left = try rest.servers(), left.members.isEmpty, rest.b[left.open...].starts(with: "{\n  }".utf8) {
            let top = rest.object(at: rest.space(0))
            b.removeSubrange(rest.cut(top.members.firstIndex { $0.key == "mcpServers" }!, of: top))
        }
        return Data(b) == emptied ? .delete : .write(Data(b))
    }

    private static func member(indent: Int) -> String { "\"\(AgentConfig.server)\": " + value(indent: indent) }

    private static func value(indent: Int) -> String {
        let pad = String(repeating: " ", count: indent)
        let command = String(decoding: try! JSONSerialization.data(withJSONObject: AgentConfig.executable, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        return "{\n\(pad)  \"command\": \(command),\n\(pad)  \"args\": [\"mcp\"]\n\(pad)}"
    }

    /// byte offsets into JSON that `JSONSerialization` has already accepted
    private struct Scan {
        struct Member {
            let key: String
            let keyAt: Int, value: Int, end: Int
        }
        struct Object {
            let open: Int
            let members: [Member]
        }

        let b: [UInt8]

        init(_ data: Data) throws {
            b = Array(data)
            guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any], b[space(0)] == UInt8(ascii: "{") else { throw ConfigUnreadable() }
        }

        func space(_ i: Int) -> Int {
            var i = i
            while i < b.count, [0x20, 0x09, 0x0A, 0x0D].contains(b[i]) { i += 1 }
            return i
        }

        private func string(_ i: Int) -> Int {
            var i = i + 1
            while b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
            return i + 1
        }

        private func skip(_ i: Int) -> Int {
            switch b[i] {
            case UInt8(ascii: "\""): return string(i)
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                var i = i, depth = 0
                while true {
                    switch b[i] {
                    case UInt8(ascii: "\""): i = string(i); continue
                    case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                    case UInt8(ascii: "}"), UInt8(ascii: "]"):
                        depth -= 1
                        if depth == 0 { return i + 1 }
                    default: break
                    }
                    i += 1
                }
            default:
                var i = i
                while i < b.count, !",}] \t\r\n".utf8.contains(b[i]) { i += 1 }
                return i
            }
        }

        func object(at open: Int) -> Object {
            var members: [Member] = []
            var i = space(open + 1)
            while b[i] == UInt8(ascii: "\"") {
                let keyEnd = string(i)
                let value = space(space(keyEnd) + 1)
                let end = skip(value)
                members.append(Member(key: String(decoding: b[(i + 1)..<(keyEnd - 1)], as: UTF8.self), keyAt: i, value: value, end: end))
                i = space(end)
                if b[i] == UInt8(ascii: ",") { i = space(i + 1) }
            }
            return Object(open: open, members: members)
        }

        /// the top-level `mcpServers` object; throws when that name holds anything else
        func servers() throws -> Object? {
            guard let servers = object(at: space(0)).members.first(where: { $0.key == "mcpServers" }) else { return nil }
            guard b[servers.value] == UInt8(ascii: "{") else { throw ConfigUnreadable() }
            return object(at: servers.value)
        }

        /// the bytes that take member `at` out of `object` and leave valid JSON: the exact inverse of an insert after `{`
        func cut(_ at: Int, of object: Object) -> Range<Int> {
            let members = object.members
            if at > 0 { return members[at - 1].end..<members[at].end }
            if members.count == 1 { return (object.open + 1)..<members[0].end }
            return (object.open + 1)..<(space(members[0].end) + 1)
        }
    }
}

/// our server as a `[mcp_servers.artemis]` table appended to a TOML config
enum TOMLEdit {
    private static let servers = #"("mcp_servers"|'mcp_servers'|mcp_servers)"#, artemis = #"("artemis"|'artemis'|artemis)"#
    private static let ours = try! Regex(#"^\s*\[\s*"# + servers + #"\s*\.\s*"# + artemis + #"\s*[\].]"#)
    private static let header = try! Regex(#"^\s*\["#)
    private static let table = try! Regex(#"^\s*\[\s*"# + servers + #"\s*\]"#)
    private static let rootKey = try! Regex(#"^\s*"# + servers + #"\s*[.=]"#)
    private static let serverKey = try! Regex(#"^\s*"# + artemis + #"\s*[.=]"#)

    private static var block: String {
        let command = AgentConfig.executable.unicodeScalars.map { s in
            s == "\\" || s == "\"" ? "\\\(s)" : s.value < 0x20 || s.value == 0x7F ? String(format: "\\u%04X", s.value) : String(s)
        }.joined()
        return "[mcp_servers.\(AgentConfig.server)]\ncommand = \"\(command)\"\nargs = [\"mcp\"]\n"
    }

    static func entry(in data: Data) throws -> (text: String, current: Bool)? {
        let text = try checked(data)
        guard let range = span(in: text) else { return nil }
        let squeezed = Set(text[range].split(whereSeparator: \.isNewline).map { $0.filter { $0 != " " } })
        let current = block.split(separator: "\n").dropFirst().allSatisfy { squeezed.contains($0.filter { $0 != " " }) }
        return (text[range].trimmingCharacters(in: .newlines), current)
    }

    static func adding(to data: Data) throws -> ConfigOutcome {
        let text = try checked(data)
        if let range = span(in: text) {
            if try entry(in: data)?.current == true { return .unchanged }
            return .write(Data(text.replacingCharacters(in: range, with: block + (range.upperBound < text.endIndex ? "\n" : "")).utf8))
        }
        var scope = 0  // 0 root, 1 [mcp_servers], 2 any other table
        for line in text.split(whereSeparator: \.isNewline) {
            if line.contains(header) {
                scope = line.contains(table) ? 1 : 2
            } else if scope == 0 ? line.contains(rootKey) : scope == 1 && line.contains(serverKey) {
                throw AgentConfig.Failure(message: "Codex's settings already define an “artemis” server another way, so Artemis leaves them alone.")
            }
        }
        return .write(Data((text + (text.isEmpty ? "" : text.last!.isNewline ? "\n" : "\n\n") + block).utf8))
    }

    static func removing(from data: Data) throws -> ConfigOutcome {
        let text = try checked(data)
        guard let range = span(in: text) else { return .unchanged }
        var before = text[..<range.lowerBound]
        if before.suffix(2).count == 2, before.suffix(2).allSatisfy(\.isNewline) { before = before.dropLast() }
        let rest = before + text[range.upperBound...]
        return rest.isEmpty ? .delete : .write(Data(rest.utf8))
    }

    /// our table and any of its sub-tables, from the header line to the next other header or the end
    private static func span(in text: String) -> Range<String.Index>? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.firstIndex(where: { $0.contains(ours) }) else { return nil }
        let end = lines[(first + 1)...].first { $0.contains(header) && !$0.contains(ours) }?.startIndex ?? text.endIndex
        return lines[first].startIndex..<end
    }

    /// UTF-8 with every string closed and every bracket matched: damage an append would bury
    private static func checked(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw ConfigUnreadable() }
        let b = Array(data)
        func at(_ j: Int, _ q: UInt8) -> Bool { j + 2 < b.count && b[j] == q && b[j + 1] == q && b[j + 2] == q }
        var i = 0, depth = 0
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "#"):
                while i < b.count, b[i] != 0x0A { i += 1 }
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                let q = b[i], triple = at(i, q)
                i += triple ? 3 : 1
                while true {
                    guard i < b.count, triple || b[i] != 0x0A else { throw ConfigUnreadable() }
                    if q == UInt8(ascii: "\""), b[i] == UInt8(ascii: "\\") {
                        i += 2
                    } else if triple ? at(i, q) : b[i] == q {
                        i += triple ? 3 : 1
                        break
                    } else {
                        i += 1
                    }
                }
                continue
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
                if depth < 0 { throw ConfigUnreadable() }
            default: break
            }
            i += 1
        }
        guard depth == 0 else { throw ConfigUnreadable() }
        return text
    }
}
