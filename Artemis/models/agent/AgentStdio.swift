// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import Foundation

/// `Artemis mcp` and `Artemis repl`: stdio MCP server and fast CLI client that relay calls
/// to the running app over `AgentSocket`. Single-threaded poll loop over stdin and the socket
enum AgentStdio {
    private static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private static let maxBufferBytes = 16 << 20
    private static var socket: Int32 = -1
    private static var input = Data()
    private static var replies = Data()
    /// relay call id -> the client's JSON-RPC id
    private static var pending: [Int: Any] = [:]
    private static var nextCallID = 0
    private static var clientInfo: [String: Any] = [:]
    /// names the built-in task whose CLI launched this server
    static let taskVariable = "ARTEMIS_AGENT_TASK"
    private static let task = ProcessInfo.processInfo.environment[taskVariable]

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)]
            if socket >= 0 { fds.append(pollfd(fd: socket, events: Int16(POLLIN), revents: 0)) }
            guard poll(&fds, nfds_t(fds.count), -1) >= 0 else {
                if errno == EINTR { continue }
                exit(1)
            }
            if fds.count > 1, fds[1].revents != 0 {
                let n = read(socket, &chunk, chunk.count)
                if n > 0 {
                    replies.append(contentsOf: chunk[0..<n])
                    if replies.count > maxBufferBytes {
                        disconnect("Artemis sent a reply exceeding the 16 MB framing limit.")
                    } else {
                        for line in replies.takeLines() { relayReply(line) }
                    }
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    disconnect(
                        "Artemis closed the connection before answering: it quit, or the user turned agents off or disconnected this agent. Call the tool again; if Artemis can't take it, the reply says what to ask the user.")
                }
            }
            if fds[0].revents != 0 {
                let n = read(STDIN_FILENO, &chunk, chunk.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { exit(0) }
                input.append(contentsOf: chunk[0..<n])
                if input.count > maxBufferBytes { exit(1) }
                for line in input.takeLines() { handle(line) }
            }
        }
    }

    /// `Artemis repl [--session <id>] [--file <path>] [--title <name>] [--json] [code]`
    static func runRepl() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst(2))
        var sessionKey = "cli"
        var filePath: String?
        var title = "CLI repl"
        var rawJSON = false
        var positional: [String] = []
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-h", "--help":
                let usage = """
                    Usage: Artemis repl [options] [code]
                      -s, --session <id>   Persistent REPL session name (default: cli)
                      -f, --file <path>    Execute JavaScript file
                      -t, --title <name>   Label for this execution
                      --json               Print raw MCP result JSON
                    """
                FileHandle.standardOutput.write(Data((usage + "\n").utf8))
                exit(0)
            case "-s", "--session":
                idx += 1
                if idx < args.count { sessionKey = args[idx] }
            case "-f", "--file":
                idx += 1
                if idx < args.count { filePath = args[idx] }
            case "-t", "--title":
                idx += 1
                if idx < args.count { title = args[idx] }
            case "--json":
                rawJSON = true
            default:
                positional.append(arg)
            }
            idx += 1
        }

        let codeFromArgs: String?
        if let filePath {
            guard let text = try? String(contentsOfFile: filePath, encoding: .utf8) else {
                FileHandle.standardError.write(Data("Failed to read file: \(filePath)\n".utf8))
                exit(1)
            }
            codeFromArgs = text
        } else if !positional.isEmpty {
            codeFromArgs = positional.joined(separator: " ")
        } else if isatty(STDIN_FILENO) == 0 {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            codeFromArgs = String(decoding: data, as: UTF8.self)
        } else {
            codeFromArgs = nil
        }

        guard let fd = AgentSocket.connect() else {
            let msg = unreachable(String(cString: strerror(errno)))
            FileHandle.standardError.write(Data((msg + "\n").utf8))
            exit(1)
        }
        defer { close(fd) }

        let attach: [String: Any] = [
            "version": 1,
            "sessionKey": sessionKey,
            "client": [
                "name": "Artemis CLI",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
                "parentPath": parentPath() ?? "",
            ],
        ]
        AgentSocket.writeAll(fd, AgentSocket.line(["attach": attach]))

        var callSeq = 0
        var buf = Data()
        func sendRepl(_ snippet: String) -> (result: [String: Any], isError: Bool) {
            callSeq += 1
            let call: [String: Any] = [
                "id": callSeq,
                "name": "repl",
                "arguments": ["title": title, "code": snippet],
            ]
            AgentSocket.writeAll(fd, AgentSocket.line(["call": call]))
            var chunk = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                for line in buf.takeLines() {
                    if let msg = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                        let env = msg["result"] as? [String: Any],
                        env["id"] as? Int == callSeq,
                        let res = env["result"] as? [String: Any]
                    {
                        return (res, res["isError"] as? Bool == true)
                    }
                }
                let n = read(fd, &chunk, chunk.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else {
                    return (failure("Artemis closed the connection before answering."), true)
                }
                buf.append(contentsOf: chunk[0..<n])
                if buf.count > maxBufferBytes {
                    return (failure("Reply exceeded 16 MB framing limit."), true)
                }
            }
        }

        func printResult(_ res: [String: Any], isError: Bool) {
            if rawJSON {
                AgentSocket.writeAll(STDOUT_FILENO, AgentSocket.line(res))
                return
            }
            let content = res["content"] as? [[String: Any]] ?? []
            for block in content {
                if block["type"] as? String == "text", let text = block["text"] as? String {
                    let target = isError ? FileHandle.standardError : FileHandle.standardOutput
                    target.write(Data((text + "\n").utf8))
                } else if block["type"] as? String == "image", let data = block["data"] as? String {
                    let mime = block["mimeType"] as? String ?? "image/png"
                    FileHandle.standardOutput.write(Data("[image \(mime) \(data.count) base64 chars]\n".utf8))
                }
            }
        }

        if let codeFromArgs {
            let (res, isError) = sendRepl(codeFromArgs)
            printResult(res, isError: isError)
            exit(isError ? 1 : 0)
        }

        // interactive TTY loop
        FileHandle.standardOutput.write(Data("Artemis REPL (session: \(sessionKey)). Type .exit to quit.\n> ".utf8))
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == ".exit" || trimmed == ".quit" { break }
            if !trimmed.isEmpty {
                let (res, isError) = sendRepl(trimmed)
                printResult(res, isError: isError)
            }
            FileHandle.standardOutput.write(Data("> ".utf8))
        }
        exit(0)
    }

    private static func handle(_ line: Data) {
        guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) else { return }
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
            return
        }
        // notifications and stray responses get no reply
        guard let id = message["id"], let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            clientInfo = params["clientInfo"] as? [String: Any] ?? [:]
            let asked = params["protocolVersion"] as? String ?? ""
            reply(id, [
                "protocolVersion": protocolVersions.contains(asked) ? asked : protocolVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": [
                    "name": "artemis",
                    "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
                ],
                "instructions": instructions,
            ])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            let hidden: Set<String> = task == nil ? ["fill_saved"] : AgentBridge.externalOnlyTools
            reply(id, ["tools": tools.filter { !hidden.contains($0["name"] as? String ?? "") }])
        case "tools/call":
            guard let name = params["name"] as? String else {
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Missing tool name"]])
                return
            }
            let use = (params["_meta"] as? [String: Any])?["claudecode/toolUseId"] as? String
            forward(id, name, params["arguments"] as? [String: Any] ?? [:], use: use)
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    /// `use` is the tool use Claude Code names the call by, which its permission asks name too
    private static func forward(_ id: Any, _ name: String, _ arguments: [String: Any], use: String?) {
        if socket < 0 {
            guard let fd = AgentSocket.connect() else {
                reply(id, failure(unreachable(String(cString: strerror(errno)))))
                return
            }
            socket = fd
            var attach: [String: Any] = [
                "version": 1,
                "client": [
                    "name": clientInfo["name"] as? String ?? "Coding agent",
                    "version": clientInfo["version"] as? String ?? "",
                    "parentPath": parentPath() ?? "",
                ],
            ]
            attach["task"] = task
            AgentSocket.writeAll(fd, AgentSocket.line(["attach": attach]))
        }
        nextCallID += 1
        pending[nextCallID] = id
        var call: [String: Any] = ["id": nextCallID, "name": name, "arguments": arguments]
        call["use"] = use
        AgentSocket.writeAll(socket, AgentSocket.line(["call": call]))
    }

    private static func relayReply(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
            let envelope = message["result"] as? [String: Any], let callID = envelope["id"] as? Int,
            let id = pending.removeValue(forKey: callID)
        else { return }
        reply(id, envelope["result"] ?? failure("Artemis sent an empty result."))
    }

    private static func disconnect(_ reason: String) {
        close(socket)
        socket = -1
        replies = Data()
        for id in pending.values { reply(id, failure(reason)) }
        pending = [:]
    }

    /// why nothing took the connection: the app closed, its agents switched off, or a broken socket
    private static func unreachable(_ reason: String) -> String {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .contains { $0.processIdentifier != getpid() }
        guard running else {
            return "Artemis isn't running. The Artemis tools work only while the Artemis app is open. Ask the user to open Artemis, then call this tool again."
        }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        guard UserDefaults.standard.bool(forKey: AgentBridge.enabledKey) else { return AgentBridge.agentsOff }
        return "Artemis is open with coding agents allowed, but its agent connection failed (\(reason)). Ask the user to look at Artemis › Settings › Intelligence, which shows the problem, or to quit and reopen Artemis. Then call this tool again."
    }

    private static func parentPath() -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func failure(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }

    private static func reply(_ id: Any, _ result: Any) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func send(_ object: [String: Any]) {
        AgentSocket.writeAll(STDOUT_FILENO, AgentSocket.line(object))
    }

    // MARK: - Catalog

    private static let instructions = """
        Artemis is the user's own browser: its tabs are real and signed in. The tools work only while \
        the Artemis app is open; if a reply says it isn't, ask the user to open it. Work in tabs \
        you open with open_tab where you can, and leave the user's tabs as they are unless asked. \
        Call take_snapshot before click/fill/hover; uids (e12, or f1e3 inside cross-origin iframes) \
        come from the latest snapshot. Use diff: true on repeat snapshots to stay compact. \
        External agents can also use the persistent JavaScript `repl` tool (with Playwright-style \
        page/locator helpers, snapshot(), display(), cookie-backed fetch(), and sandboxed fs). \
        Passwords, card details and one-time codes are never typed by agents. \
        When a reply says Artemis is waiting for the user, that is a safety prompt, not a block to \
        work around: tell the user what to click, then call wait_for on the tab.
        """

    private static let tab: [String: Any] = ["type": "string", "description": "Tab id from list_tabs or open_tab."]
    private static let uid: [String: Any] = [
        "type": "string", "description": "Element uid from the latest take_snapshot, e.g. e12 or f1e3.",
    ]
    private static let inputMode: [String: Any] = [
        "type": "string", "enum": ["native", "dom"],
        "description": "Input dispatch mode. Defaults to native trusted events for external agents.",
    ]

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []
    ) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    private static func string(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func bool(_ description: String) -> [String: Any] {
        ["type": "boolean", "description": description]
    }

    private static func integer(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }

    private static let tools: [[String: Any]] = [
        tool("list_spaces", "List the Artemis spaces the user has shared with agents."),
        tool(
            "list_tabs",
            "List tabs (id, space, title, url, isPinned, selected) in shared spaces. waitingForUser names a prompt on the tab only the user can answer.",
            ["space": string("Only this space (id or name).")]),
        tool(
            "open_tab", "Open an http(s) URL in a new tab. Opens in the background unless show is true.",
            ["space": string("Space id or name from list_spaces. Defaults to the active or first shared space."),
             "url": string("http or https URL."),
             "show": bool("Bring the new tab to the front.")],
            required: ["url"]),
        tool(
            "search",
            "Search the web with the search engine the user chose, in a new tab. Use this to look anything up; open no other search engine unless the user names one.",
            ["space": string("Space id or name from list_spaces. Defaults to the active or first shared space."),
             "query": string("What to search for."),
             "show": bool("Bring the new tab to the front.")],
            required: ["query"]),
        tool(
            "navigate", "Load a URL in a tab, or go back, forward or reload. Pass url or action.",
            ["tab": tab, "url": string("http or https URL."),
             "action": ["type": "string", "enum": ["back", "forward", "reload"]]],
            required: ["tab"]),
        tool("show_tab", "Bring a tab to the front in Artemis so the user sees it.", ["tab": tab], required: ["tab"]),
        tool("close_tab", "Close a tab. Pinned tabs and favourites can't be closed.", ["tab": tab], required: ["tab"]),
        tool(
            "take_snapshot",
            "Text accessibility outline of the page and its cross-origin iframes. Interactive elements carry [uid=...] for click, hover, fill and scroll.",
            ["tab": tab,
             "interactive": bool("Only include interactive elements and iframes."),
             "showHidden": bool("Include elements hidden by CSS or aria-hidden."),
             "ref": string("Scope the snapshot to this element uid."),
             "selector": string("Scope the snapshot to the first element matching this CSS selector."),
             "diff": bool("Return a compact line diff against the previous snapshot for this tab."),
             "maxBytes": integer("Maximum output bytes (default 60000, or 16384 in diff mode).")],
            required: ["tab"]),
        tool(
            "click", "Click an element using trusted native pointer input (with automatic DOM fallback).",
            ["tab": tab, "uid": uid,
             "button": ["type": "string", "enum": ["left", "right", "middle"]],
             "clickCount": integer("Click count, e.g. 2 for double-click."),
             "modifiers": ["type": "array", "items": ["type": "string", "enum": ["Shift", "Control", "Alt", "Meta"]]],
             "mode": inputMode],
            required: ["tab", "uid"]),
        tool(
            "hover", "Move the pointer over an element.",
            ["tab": tab, "uid": uid, "mode": inputMode],
            required: ["tab", "uid"]),
        tool(
            "fill",
            "Set a text field, contenteditable editor or textarea, pick a select option (value or label), or set a checkbox with \"true\"/\"false\". Refuses password, card and one-time-code fields.",
            ["tab": tab, "uid": uid, "value": string("The value to set."), "mode": inputMode],
            required: ["tab", "uid", "value"]),
        tool(
            "type_text", "Type text into the focused text field or rich editor. Refuses password, card and one-time-code fields.",
            ["tab": tab, "text": string("Text to type."), "mode": inputMode],
            required: ["tab", "text"]),
        tool(
            "press_key",
            "Press a key or shortcut (such as Enter, Tab, Escape, Backspace, Delete, arrows, or Meta+A for external agents) on the focused element. Refuses typing into secret fields.",
            ["tab": tab, "key": string("Key name or chord, e.g. Enter or Meta+A."),
             "modifiers": ["type": "array", "items": [
                 "type": "string",
                 "enum": task == nil ? ["Shift", "Control", "Alt", "Meta"] : ["Shift"],
             ]],
             "mode": inputMode],
            required: ["tab", "key"]),
        tool(
            "scroll",
            "Scroll the page, or the element uid, by dy/dx CSS pixels (default: most of a screen). With only uid, scroll that element into view.",
            ["tab": tab, "uid": uid,
             "dy": ["type": "number", "description": "Vertical pixels; negative scrolls up."],
             "dx": ["type": "number", "description": "Horizontal pixels; negative scrolls left."],
             "mode": inputMode],
            required: ["tab"]),
        tool(
            "screenshot", "Capture a PNG or JPEG screenshot of the viewport, full page, or a specific element.",
            ["tab": tab,
             "fullPage": bool("Capture the entire scrollable document."),
             "uid": uid,
             "selector": string("Capture the bounding box of this CSS selector."),
             "format": ["type": "string", "enum": ["png", "jpeg"]],
             "quality": ["type": "number", "description": "JPEG quality between 0.1 and 1.0."],
             "maxWidth": integer("Maximum image width in pixels (default 1600, max 4096)."),
             "path": string("Optional file path on disk to save directly without base64 output.")],
            required: ["tab"]),
        tool(
            "annotated_screenshot",
            "Capture a screenshot with uid badges overlaid on interactive elements, then remove the overlay.",
            ["tab": tab,
             "fullPage": bool("Capture the entire scrollable document."),
             "format": ["type": "string", "enum": ["png", "jpeg"]],
             "quality": ["type": "number", "description": "JPEG quality between 0.1 and 1.0."],
             "maxWidth": integer("Maximum image width in pixels (default 1600, max 4096)."),
             "path": string("Optional file path on disk to save directly.")],
            required: ["tab"]),
        tool(
            "pdf", "Export the current page as a PDF.",
            ["tab": tab,
             "path": string("Optional file path to write the PDF to disk."),
             "transparent": bool("Allow transparent page background.")],
            required: ["tab"]),
        tool(
            "wait_for",
            "Wait until text or a CSS selector appears on the page, or until the page finishes loading. Uses MutationObserver when possible and also waits on user safety prompts.",
            ["tab": tab,
             "text": string("Text to wait for."),
             "selector": string("CSS selector to wait for."),
             "loadState": ["type": "string", "enum": ["load", "domcontentloaded"]],
             "timeout_ms": integer("Default 10000, at most 60000.")],
            required: ["tab"]),
        tool(
            "upload_files",
            "Upload one or more local files into a file input element without opening a system file picker.",
            ["tab": tab,
             "uid": uid,
             "selector": string("CSS selector for the file input or trigger if uid is omitted."),
             "paths": ["type": "array", "items": ["type": "string"], "description": "Absolute local file paths to upload."]],
            required: ["tab", "paths"]),
        tool(
            "download_url",
            "Download a URL in the tab's cookie context directly to disk without a save panel.",
            ["tab": tab,
             "url": string("http or https URL to download."),
             "path": string("Destination file or directory path. Defaults to Artemis temp downloads."),
             "timeout_ms": integer("Timeout in ms (default 60000).")],
            required: ["tab", "url"]),
        tool(
            "wait_for_download",
            "Arm a download capture on the tab and wait for the next download to finish without a save panel.",
            ["tab": tab,
             "path": string("Destination file or directory path."),
             "timeout_ms": integer("Timeout in ms (default 30000).")],
            required: ["tab"]),
        tool(
            "list_downloads",
            "List recent non-private downloads with their state, file path, size and MIME type.",
            ["tab": tab]),
        tool(
            "handle_dialog",
            "Answer a pending JS alert/confirm/prompt/beforeunload dialog, arm an automatic policy for the next dialog, or inspect recent dialogs.",
            ["tab": tab,
             "action": ["type": "string", "enum": ["accept", "dismiss", "clear", "status"]],
             "accept": bool("Accept (true) or dismiss (false) the dialog."),
             "promptText": string("Text to enter for prompt() dialogs."),
             "persist": bool("Keep this policy active for subsequent dialogs on the tab.")],
            required: ["tab"]),
        tool(
            "get_cookies",
            "Read cookies from the tab's profile cookie store (never incognito).",
            ["tab": tab,
             "url": string("Filter cookies matching this URL (defaults to the tab's current URL)."),
             "all": bool("Return all cookies in the tab's profile store.")],
            required: ["tab"]),
        tool(
            "set_cookies",
            "Set one or more cookies in the tab's profile cookie store.",
            ["tab": tab,
             "cookies": [
                 "type": "array",
                 "items": [
                     "type": "object",
                     "properties": [
                         "name": string("Cookie name."),
                         "value": string("Cookie value."),
                         "domain": string("Cookie domain."),
                         "path": string("Cookie path (default /)."),
                         "url": string("Origin URL to infer domain."),
                         "expires": ["type": "number", "description": "Unix timestamp in seconds."],
                         "secure": bool("Secure flag."),
                         "httpOnly": bool("HttpOnly flag."),
                         "sameSite": ["type": "string", "enum": ["Strict", "Lax", "None"]],
                     ],
                     "required": ["name", "value"],
                 ],
             ]],
            required: ["tab", "cookies"]),
        tool(
            "delete_cookies",
            "Delete matching cookies from the tab's profile cookie store.",
            ["tab": tab,
             "name": string("Exact cookie name."),
             "domain": string("Domain substring match."),
             "path": string("Exact cookie path."),
             "url": string("URL scope.")],
            required: ["tab"]),
        tool(
            "search_page_text",
            "Full-text search across pages indexed in Artemis's local SQLite FTS5 page index for shared spaces.",
            ["query": string("Search terms."),
             "space": string("Optional space id or name to narrow the search."),
             "limit": integer("Maximum results (default 10, max 50).")],
            required: ["query"]),
        tool(
            "console_messages",
            "Read recent console logs, warnings, errors and unhandled rejections captured from the tab.",
            ["tab": tab,
             "level": ["type": "string", "enum": ["log", "info", "warn", "error", "debug"]],
             "limit": integer("Maximum entries to return (default 100, max 200)."),
             "clear": bool("Clear the buffer after reading.")],
            required: ["tab"]),
        tool(
            "network_requests",
            "Read recent document, subframe, fetch and XHR network requests captured from the tab.",
            ["tab": tab,
             "urlFilter": string("Case-insensitive URL substring filter."),
             "statusFilter": integer("Exact HTTP status code filter."),
             "limit": integer("Maximum entries to return (default 100, max 200)."),
             "clear": bool("Clear the buffer after reading.")],
            required: ["tab"]),
        tool(
            "repl",
            "Execute JavaScript in a persistent in-process JavaScriptCore session with top-level await, Playwright-style page/locator helpers, snapshot(), annotatedScreenshot(), display(), cookie-backed fetch(), and sandboxed fs.",
            ["title": string("Short description of what this script does."),
             "code": string("JavaScript source to execute. Top-level bindings persist across calls."),
             "timeout_ms": integer("Timeout in ms (default 120000, max 300000).")],
            required: ["title", "code"]),
        tool(
            "fill_saved",
            "Have Artemis fill the user's saved login, one-time code or card into the page's form. The user approves each fill and picks which one when several fit; you never see what was filled. Refused when the user has this off.",
            ["tab": tab, "kind": ["type": "string", "enum": ["login", "code", "card"]]],
            required: ["tab", "kind"]),
        tool(
            "evaluate_script",
            "Run a JavaScript function such as `() => document.title` in the page and return its JSON result. Only works when the user has allowed scripts.",
            ["tab": tab, "function": string("Function source; may be async.")], required: ["tab", "function"]),
    ]
}
