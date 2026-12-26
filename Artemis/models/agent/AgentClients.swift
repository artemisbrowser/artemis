// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import os

/// an MCP client Artemis adds itself to, through the client's documented config file or its own CLI
enum AgentClient: String, CaseIterable, Identifiable {
    case claudeCode, claude, codex, cursor

    var id: Self { self }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        }
    }

    /// below the home folder; Claude Code is reached through `claude mcp` instead
    var configPath: String? {
        switch self {
        case .claudeCode: nil
        case .claude: "Library/Application Support/Claude/claude_desktop_config.json"
        case .codex: ".codex/config.toml"
        case .cursor: ".cursor/mcp.json"
        }
    }

    var bundleID: String? {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        default: nil
        }
    }
}

/// one client as last read
struct AgentLink: Equatable {
    /// the config file, or the `claude` that runs; nil when the client isn't on this Mac
    var target: URL?
    /// our server's entry as the client's config holds it
    var entry: String?
    /// the entry runs this copy of Artemis
    var current = false
    var error: String?
}

@Observable
final class AgentConnector {
    static let shared = AgentConnector(home: FileManager.default.homeDirectoryForCurrentUser, searchPath: nil)

    let home: URL
    /// folders searched for `claude`; nil means the login shell's PATH, then the usual install folders
    private let searchPath: [URL]?
    private(set) var links: [AgentClient: AgentLink] = [:]
    private(set) var busy: AgentClient?

    init(home: URL, searchPath: [URL]?) {
        self.home = home
        self.searchPath = searchPath
    }

    func refresh() async {
        let home = home, searchPath = searchPath
        links = await Task.detached {
            Dictionary(uniqueKeysWithValues: AgentClient.allCases.map { ($0, AgentConfig.read($0, home: home, searchPath: searchPath)) })
        }.value
    }

    func change(_ client: AgentClient, adding: Bool) async {
        guard busy == nil else { return }
        busy = client
        let home = home, searchPath = searchPath
        links[client] = await Task.detached {
            var failure: String?
            do {
                try AgentConfig.apply(client, adding: adding, home: home, searchPath: searchPath)
            } catch { failure = (error as? AgentConfig.Failure)?.message ?? error.localizedDescription }
            var link = AgentConfig.read(client, home: home, searchPath: searchPath)
            link.error = failure ?? link.error
            return link
        }.value
        busy = nil
    }
}

/// reads and edits each client's config so that Remove undoes Add byte for byte and leaves the client's own entries be
enum AgentConfig {
    struct Failure: Error {
        let message: String
    }

    static let server = "artemis"
    static let executable = Bundle.main.executablePath!

    static func read(_ client: AgentClient, home: URL, searchPath: [URL]?) -> AgentLink {
        do {
            guard let path = client.configPath else { return try readClaudeCode(home: home, searchPath: searchPath) }
            guard let file = try target(path, home: home) else { return AgentLink() }
            guard let data = FileManager.default.contents(atPath: file.path), !data.isEmpty else { return AgentLink(target: file) }
            do {
                let found = client == .codex ? try TOMLEdit.entry(in: data) : try JSONEdit.entry(in: data)
                return AgentLink(target: file, entry: found?.text, current: found?.current ?? false)
            } catch is ConfigUnreadable {
                return AgentLink(target: file, error: unreadable(file, client))
            }
        } catch {
            return AgentLink(target: home.appending(path: client.configPath ?? ""), error: (error as? Failure)?.message)
        }
    }

    private static func unreadable(_ file: URL, _ client: AgentClient) -> String {
        "\(tilde(file)) isn't valid \(client == .codex ? "TOML" : "JSON"), so Artemis leaves it alone."
    }

    static func apply(_ client: AgentClient, adding: Bool, home: URL, searchPath: [URL]?) throws {
        guard let path = client.configPath else { return try applyClaudeCode(adding: adding, home: home, searchPath: searchPath) }
        guard let file = try target(path, home: home) else { throw Failure(message: "\(client.name) isn't set up on this Mac.") }
        let fm = FileManager.default
        let old = fm.contents(atPath: file.path)
        guard adding || old != nil else { return }
        let edit: ConfigOutcome
        do {
            edit = client == .codex
                ? (adding ? try TOMLEdit.adding(to: old ?? Data()) : try TOMLEdit.removing(from: old ?? Data()))
                : (adding ? try JSONEdit.adding(to: old) : try JSONEdit.removing(from: old ?? Data()))
        } catch is ConfigUnreadable { throw Failure(message: unreadable(file, client)) }
        switch edit {
        case .unchanged: return
        case .delete: try fm.removeItem(at: file)
        case .write(let data):
            let mode = try? fm.attributesOfItem(atPath: file.path)[.posixPermissions]
            try data.write(to: file, options: .atomic)
            if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
        }
    }

    /// the file `path` names below `home`, following links that stay inside it; nil when its folder is missing
    static func target(_ path: String, home: URL) throws -> URL? {
        let fm = FileManager.default
        let root = home.resolvingSymlinksInPath()
        var url = root
        for part in path.split(separator: "/") {
            url.append(path: String(part))
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { continue }
            let resolved = url.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(root.path + "/") else {
                throw Failure(message: "Nothing was changed: \(tilde(url)) links outside your home folder.")
            }
            url = resolved
        }
        var folder: ObjCBool = false
        guard fm.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &folder), folder.boolValue else { return nil }
        let kind = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard !fm.fileExists(atPath: url.path) || (kind?.isRegularFile == true && kind?.isSymbolicLink != true) else {
            throw Failure(message: "Nothing was changed: \(tilde(url)) isn't a plain file.")
        }
        return url
    }

    static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    // MARK: Claude Code

    private static func readClaudeCode(home: URL, searchPath: [URL]?) throws -> AgentLink {
        guard let claude = claude(home: home, searchPath: searchPath) else { return AgentLink() }
        let data = FileManager.default.contents(atPath: home.appending(path: ".claude.json").path)
        let entry = data.flatMap { try? JSONEdit.entry(in: $0) }
        return AgentLink(target: claude, entry: entry?.text, current: entry?.current ?? false)
    }

    private static func applyClaudeCode(adding: Bool, home: URL, searchPath: [URL]?) throws {
        guard let claude = claude(home: home, searchPath: searchPath) else {
            throw Failure(message: "Claude Code isn't set up on this Mac.")
        }
        let link = try readClaudeCode(home: home, searchPath: searchPath)
        if adding, link.current { return }
        if link.entry != nil { try run(claude, ["mcp", "remove", "--scope", "user", server], home: home, searchPath: searchPath) }
        if adding { try run(claude, ["mcp", "add", "--scope", "user", server, "--", executable, "mcp"], home: home, searchPath: searchPath) }
    }

    /// `claude` with fixed arguments and no shell; a non-zero exit throws the CLI's own words
    private static func run(_ claude: URL, _ arguments: [String], home: URL, searchPath: [URL]?) throws {
        let process = Process()
        process.executableURL = claude
        process.arguments = arguments
        process.currentDirectoryURL = home
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = folders(home: home, searchPath: searchPath).map(\.path).joined(separator: ":")
        process.environment = environment
        let (said, finished) = try output(of: process, within: 30)
        guard finished else { throw Failure(message: "Claude Code didn't answer within 30 seconds, so Artemis stopped it.") }
        guard process.terminationStatus == 0 else {
            let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: words.isEmpty ? "Claude Code stopped with code \(process.terminationStatus)." : String(words.suffix(400)))
        }
    }

    /// the first `claude` on the search path
    private static func claude(home: URL, searchPath: [URL]?) -> URL? {
        folders(home: home, searchPath: searchPath).lazy.map { $0.appending(path: "claude") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func folders(home: URL, searchPath: [URL]?) -> [URL] {
        if let searchPath { return searchPath }
        let usual = [".local/bin", ".claude/local", ".npm-global/bin", ".bun/bin"].map { home.appending(path: $0) }
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].map { URL(filePath: $0) }
        return loginPath + usual
    }

    /// the login shell's PATH, read once with a marker so startup chatter is ignored
    private static let loginPath: [URL] = {
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-ilc", "printf '\\n<artemis>%s</artemis>' \"$PATH\""]
        guard let said = try? output(of: process, within: 5).said, let start = said.range(of: "<artemis>", options: .backwards),
              let end = said.range(of: "</artemis>", range: start.upperBound..<said.endIndex)
        else { return [] }
        return said[start.upperBound..<end.lowerBound].split(separator: ":").filter { $0.hasPrefix("/") }.map { URL(filePath: String($0)) }
    }()

    /// stdout and stderr until `process` exits, SIGKILLed at `seconds`; a child still holding the pipe gets 1 s more
    private static func output(of process: Process, within seconds: Double) throws -> (said: String, finished: Bool) {
        let pipe = Pipe(), got = OSAllocatedUnfairLock(initialState: Data())
        let exited = DispatchSemaphore(value: 0), drained = DispatchSemaphore(value: 0)
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; drained.signal() } else { got.withLock { $0.append(chunk) } }
        }
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let finished = exited.wait(timeout: .now() + seconds) == .success
        if !finished { kill(process.processIdentifier, SIGKILL); exited.wait() }
        _ = drained.wait(timeout: .now() + 1)
        pipe.fileHandleForReading.readabilityHandler = nil
        return (String(decoding: got.withLock { $0 }, as: UTF8.self), finished)
    }
}
