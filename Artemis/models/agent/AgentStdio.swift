// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// `Artemis mcp`: the stdio MCP server a coding agent launches. It answers the
/// handshake and the tool catalog itself and relays each `tools/call` to the
/// running app over `AgentSocket`. Single-threaded: one poll loop over stdin and the socket
enum AgentStdio {
    private static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    /// an unterminated line past this ends the connection it came on
    private static let maxLineBytes = 16 << 20
    private static var socket: Int32 = -1
    private static var input = Data()
    private static var replies = Data()
    /// relay call id → the client's JSON-RPC id
    private static var pending: [Int: Any] = [:]
    private static var nextCallID = 0
    private static var clientInfo: [String: Any] = [:]
    /// names the built-in task whose CLI launched this server
    static let taskVariable = "ARTEMIS_AGENT_TASK"
    private static let task = ProcessInfo.processInfo.environment[taskVariable]
    /// the powers any profile gives outside agents, and whether the user lets agents have saved ones filled,
    /// read afresh; each call is checked again in the app
    private static func offered() -> (powers: Set<AgentPower>, fillsSaved: Bool) {
        guard task == nil else { return ([], false) }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        return (AgentPower.stored().values.reduce([]) { $0.union($1) }, UserDefaults.standard.bool(forKey: AgentBridge.fillsSavedKey))
    }
    /// what the client's tool list was made from, so a change is announced
    private static var listed: (powers: Set<AgentPower>, fillsSaved: Bool)?

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)]
            if socket >= 0 { fds.append(pollfd(fd: socket, events: Int16(POLLIN), revents: 0)) }
            guard poll(&fds, nfds_t(fds.count), 1000) >= 0 else {
                if errno == EINTR { continue }
                exit(1)
            }
            if let shown = listed, case let now = offered(), now != shown {
                listed = now
                send(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
            }
            if fds.count > 1, fds[1].revents != 0 {
                let n = read(socket, &chunk, chunk.count)
                if n > 0 {
                    replies.append(contentsOf: chunk[0..<n])
                    for line in replies.takeLines() { relayReply(line) }
                    if replies.count > maxLineBytes { disconnect("Artemis sent a reply over 16 MB.") }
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
                for line in input.takeLines() { handle(line) }
                if input.count > maxLineBytes { exit(1) }
            }
        }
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
                "capabilities": ["tools": ["listChanged": true]],
                "serverInfo": [
                    "name": "artemis",
                    "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
                ],
                "instructions": instructions(offered()),
            ])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            let offer = offered()
            listed = offer
            var hidden: Set = task != nil ? ["list_spaces", "evaluate_script"] : offer.fillsSaved ? [] : ["fill_saved"]
            hidden.formUnion(AgentPower.tools.filter { !offer.powers.contains($0.value) }.keys)
            reply(id, ["tools": tools.filter { !hidden.contains($0["name"] as? String ?? "") }.map { tool in
                var tool = tool
                let name = tool["name"] as? String ?? ""
                if offer.fillsSaved, name == "fill" || name == "type_text" { tool["description"] = "\(tool["description"] ?? "") Agents never type or see those: \(savedNote)" }
                if offer.fillsSaved, name == "fill_saved" {
                    tool["description"] = "\(tool["description"] ?? "") Artemis asks over the page, so call show_tab first, then wait_for on the tab for the outcome. "
                        + "Once filled, the tab shows agents no page text, title or address past its site."
                }
                // modifiers widens a basic argument to Meta, which only native input takes
                guard let extra = advancedArguments[name]?.filter({ offer.powers.contains(AgentPower.arguments[$0.key] ?? .native) }),
                    !extra.isEmpty, var schema = tool["inputSchema"] as? [String: Any]
                else { return tool }
                schema["properties"] = (schema["properties"] as? [String: Any] ?? [:]).merging(extra) { _, new in new }
                tool["inputSchema"] = schema
                return tool
            }])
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
        return "Artemis is open with coding agents allowed, but its agent connection failed (\(reason)). Ask the user to look at Artemis › Settings › Agent, which shows the problem, or to quit and reopen Artemis. Then call this tool again."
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

    private static func instructions(_ offer: (powers: Set<AgentPower>, fillsSaved: Bool)) -> String {
        """
        Artemis is the user's own browser: its tabs are real and signed in. The tools work only while \
        the Artemis app is open; if a reply says it isn't, ask the user to open it. Work in tabs \
        you open with open_tab where you can, and leave the user's tabs as they are unless asked. \
        Call take_snapshot before click/fill/hover; uids come from the latest snapshot. Input is \
        synthesized DOM events, so a few sites may ignore it. \
        \(offer.fillsSaved ? "Agents never type or see passwords, card details or one-time codes: \(savedNote)" : "Passwords, card details and one-time codes are never typed by agents.") \
        Where the user lets agents run scripts in pages, evaluate_script has the page's own reach, so it can read what the user \
        typed there; never in a page Artemis filled, or in its site while that page is open. \
        Downloads, site permissions, page dialogs and file pickers wait for the user, and agents can't answer them. \
        When a reply says Artemis is waiting for the user, that is a safety prompt, not a block to work around: \
        tell the user what to click, then call wait_for on the tab, which returns once they have answered.
        """ + (offer.powers.isEmpty ? "" : advancedNote)
    }

    private static let savedNote = "fill_saved asks Artemis to fill a saved one, and the user approves each fill on screen."

    private static let advancedNote = """
         Where the user has given agents more power in a profile, handle_dialog answers a page's \
        alert, confirm, prompt or leave question (persist arms the answer for your next act on the tab); cookie tools read \
        and change the tab's own site's cookies, never httpOnly ones unless the user allows it; upload_files, download, download_url and saves work \
        with the one folder the user picked for agent files, never replacing a file; mode native sends real input to a \
        tab showing in a window; and repl runs JavaScript with fetch and file access. Password, card and code fields, \
        tabs Artemis filled them in, and incognito windows stay out of these tools' reach, and downloads and dialogs a page raises on its own still wait for the user.
        """

    private static let mode: [String: Any] = [
        "type": "string", "enum": ["dom", "native"],
        "description": "native sends real mouse and key events, for sites that ignore synthetic ones; the tab must be showing in a window. Default dom.",
    ]
    /// each listed only while some profile has its power; the app refuses them elsewhere
    private static let advancedArguments: [String: [String: Any]] = [
        "click": ["mode": mode, "count": ["type": "integer", "description": "2 double-clicks; native mode only."]],
        "hover": ["mode": mode], "fill": ["mode": mode], "type_text": ["mode": mode],
        "press_key": [
            "mode": mode,
            "modifiers": ["type": "array", "items": ["type": "string", "enum": ["Shift", "Meta"]],
                          "description": "Meta only in native mode, with A (select all) or Z (undo; with Shift, redo)."],
        ],
        "wait_for": [
            "selector": string("Wait for an element matching this CSS selector instead of text."),
            "load_state": ["type": "string", "enum": ["load", "domcontentloaded"], "description": "With neither text nor selector: wait for the page to load (default) or only to be parsed."],
        ],
        "screenshot": ["save": save], "pdf": ["save": save],
        "list_cookies": ["site": site], "get_cookies": ["site": site], "set_cookies": ["site": site], "delete_cookies": ["site": site],
        "take_snapshot": ["frames": ["type": "boolean", "description": "Also read frames from other sites, as sections whose uids start f1:, f2:…; click, hover, fill and scroll take those uids with dom mode."]],
    ]

    private static let site: [String: Any] = [
        "type": "string", "description": "Another site's host, such as example.com, instead of the tab's own; every cookie of that site's in the tab's profile.",
    ]

    private static let save: [String: Any] = [
        "type": "string", "description": "Save as a new file of this name in the folder the user picked for agent files instead of returning it.",
    ]

    private static let tab: [String: Any] = ["type": "string", "description": "Tab id from list_tabs or open_tab."]
    private static let uid: [String: Any] = [
        "type": "string", "description": "Element uid from the latest take_snapshot, e.g. e12.",
    ]

    private static let byName: [String: Any] = [
        "type": "string", "description": "Instead of uid: the element's name as take_snapshot shows it, e.g. Signatures. It must pick out one element.",
    ]
    private static let byRole: [String: Any] = ["type": "string", "description": "With text: only elements of this role, e.g. tab or button."]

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

    private static let tools: [[String: Any]] = [
        tool("list_spaces", "List the Artemis spaces the user has shared with agents."),
        tool(
            "list_tabs",
            "List tabs (id, space, title, url, isPinned, selected, status) in shared spaces. status is the page's HTTP status. waitingForUser names a prompt on the tab only the user can answer.",
            ["space": string("Only this space (id or name).")]),
        tool(
            "open_tab", "Open an http(s) URL in a new tab. Opens in the background unless show is true.",
            ["space": string("Space id or name from list_spaces."), "url": string("http or https URL."),
             "show": ["type": "boolean", "description": "Bring the new tab to the front."]],
            required: task == nil ? ["space", "url"] : ["url"]),
        tool(
            "search",
            "Search the web with the search engine the user chose, in a new tab. Use this to look anything up; open no other search engine unless the user names one.",
            ["space": string("Space id or name from list_spaces."), "query": string("What to search for."),
             "show": ["type": "boolean", "description": "Bring the new tab to the front."]],
            required: task == nil ? ["space", "query"] : ["query"]),
        tool(
            "navigate", "Load a URL in a tab, or go back, forward or reload. Pass url or action.",
            ["tab": tab, "url": string("http or https URL."),
             "action": ["type": "string", "enum": ["back", "forward", "reload"]]],
            required: ["tab"]),
        tool("show_tab", "Bring a tab to the front in Artemis so the user sees it.", ["tab": tab], required: ["tab"]),
        tool("close_tab", "Close a tab. Pinned tabs and favourites can't be closed.", ["tab": tab], required: ["tab"]),
        tool(
            "take_snapshot",
            "Text accessibility outline of the page, same-site frames included. Interactive elements carry [uid=…] for click, hover, fill and scroll. Take a new one after the page changes.",
            ["tab": tab,
             "interactive": ["type": "boolean", "description": "Only controls, headings and landmarks; no text."],
             "uid": ["type": "string", "description": "Only this element's part of the page, e.g. a dialog or list from an earlier snapshot."],
             "role": ["type": "string", "description": "Instead of uid: only the part inside the showing element of this role, e.g. dialog or main."],
             "text": ["type": "string", "description": "With role: that element's name, where more than one has the role."],
             "max_chars": ["type": "integer", "description": "Character budget, 200 to 60000 (default)."],
             "diff": ["type": "boolean", "description": "Only the lines changed since your last snapshot of this tab with the same interactive and uid."]],
            required: ["tab"]),
        tool("click", "Click an element.", ["tab": tab, "uid": uid, "text": byName, "role": byRole], required: ["tab"]),
        tool("hover", "Move the pointer over an element.", ["tab": tab, "uid": uid, "text": byName, "role": byRole], required: ["tab"]),
        tool(
            "fill",
            "Set a text field or textarea, pick a select option (value or label), or set a checkbox with \"true\"/\"false\". Refuses password, card and one-time-code fields.",
            ["tab": tab, "uid": uid, "text": byName, "role": byRole, "value": string("The value to set.")], required: ["tab", "value"]),
        tool(
            "type_text", "Type text key by key into the focused text field. Refuses password, card and one-time-code fields.",
            ["tab": tab, "text": string("Text to type.")], required: ["tab", "text"]),
        tool(
            "press_key",
            "Press Enter, Tab, Escape, Backspace, an arrow, Home, End, PageUp or PageDown on the focused element, or a character in a focused text field. Enter in a form field submits its form.",
            ["tab": tab, "key": string("KeyboardEvent.key value."),
             "modifiers": ["type": "array", "items": ["type": "string", "enum": ["Shift"]]]],
            required: ["tab", "key"]),
        tool(
            "scroll",
            "Scroll the page, or the element uid, by dy CSS pixels (default: most of a screen). With only uid, scroll that element into view.",
            ["tab": tab, "uid": uid, "dy": ["type": "number", "description": "Pixels; negative scrolls up."]],
            required: ["tab"]),
        tool(
            "screenshot", "Image of the tab's viewport, one element, or the whole page; at most 1600px wide and 8000px tall.",
            ["tab": tab, "uid": ["type": "string", "description": "Only this element, scrolled into view."],
             "full_page": ["type": "boolean", "description": "The whole page, not just the viewport."],
             "format": ["type": "string", "enum": ["png", "jpeg"], "description": "Default png; jpeg is much smaller."],
             "quality": ["type": "integer", "description": "JPEG quality 10 to 100, default 80."]],
            required: ["tab"]),
        tool(
            "wait_for",
            "Wait until text appears on the page, or until it finishes loading when text is omitted. Also waits while Artemis is asking the user about the tab (a download, a permission, a page dialog), and says so if they haven't answered by the timeout.",
            ["tab": tab, "text": string("Text to wait for."),
             "gone": ["type": "boolean", "description": "Wait for text to leave the page instead, e.g. a loading message."],
             "timeout_ms": ["type": "integer", "description": "Default 10000, at most 60000."]],
            required: ["tab"]),
        tool(
            "fill_saved",
            "Have Artemis fill the user's saved login, one-time code or card into the page's form. The user approves each fill and picks which one when several fit; you never see what was filled. From then on the tab shows you only its controls; to read the site afterwards, open its page in a new tab. Refused when the user has this off.",
            ["tab": tab, "kind": ["type": "string", "enum": ["login", "code", "card"]]],
            required: ["tab", "kind"]),
        tool(
            "handle_dialog",
            "Answer the alert, confirm, prompt or leave-page question open on a tab: accept true is OK or Leave, false is Cancel or Stay. Never answers sign-in or open-another-app prompts, and never types into a prompt that asks for a password, card or code.",
            ["tab": tab, "accept": ["type": "boolean", "description": "true to accept, false to cancel."],
             "text": string("A prompt's answer; omit to keep the page's default."),
             "persist": ["type": "boolean", "description": "true answers the alerts, confirms and prompts your next act on this tab raises itself, that act only; false disarms it. No dialog need be open; leave questions always wait for the user."]],
            required: ["tab", "accept"]),
        tool(
            "list_cookies",
            "List the cookies the tab's site has set: name, domain, path, expiry, secure, httpOnly and sameSite. Values are never shown.",
            ["tab": tab], required: ["tab"]),
        tool(
            "upload_files",
            "Choose files for the page's file field by clicking it: uid of the field or the button that opens it. Files are names of files directly in the folder the user picked for agent files, not in a subfolder; nothing outside it can be uploaded.",
            ["tab": tab, "uid": uid, "files": ["type": "array", "items": ["type": "string"], "description": "File names in the agent files folder."]],
            required: ["tab", "uid", "files"]),
        tool(
            "download",
            "Click a link or button that downloads a file and save it, unasked, into the folder the user picked for agent files. Waits up to 30 s for it to finish and returns its name and state.",
            ["tab": tab, "uid": uid], required: ["tab", "uid"]),
        tool(
            "download_url",
            "Download an http or https address with the tab's sign-ins, unasked, into the folder the user picked for agent files, never replacing a file there. Waits up to timeout_ms for it to finish.",
            ["tab": tab, "url": string("http or https URL."),
             "timeout_ms": ["type": "integer", "description": "Default 60000, at most 300000."]],
            required: ["tab", "url"]),
        tool(
            "wait_for_download",
            "Wait for the next download the tab's page starts, which asks the user as usual, and return its name and state once it ends.",
            ["tab": tab, "timeout_ms": ["type": "integer", "description": "Default 30000, at most 300000."]],
            required: ["tab"]),
        tool(
            "get_cookies",
            "The cookies the tab's site gets, with the values its own scripts can read. httpOnly values are never shown.",
            ["tab": tab], required: ["tab"]),
        tool(
            "set_cookies",
            "Set cookies for the tab's own site. httpOnly cookies are never set or changed.",
            ["tab": tab,
             "cookies": ["type": "array", "items": [
                 "type": "object", "required": ["name", "value"],
                 "properties": [
                     "name": string("Name."), "value": string("Value."),
                     "domain": string("The site or one of its subdomains; default the page's host."),
                     "path": string("Default /."), "expires": ["type": "number", "description": "Unix time in seconds; default a session cookie."],
                     "secure": ["type": "boolean"], "sameSite": ["type": "string", "enum": ["Strict", "Lax"]],
                 ],
             ]]],
            required: ["tab", "cookies"]),
        tool(
            "delete_cookies",
            "Delete the tab's site's cookies that its scripts can read, or only those named name. httpOnly cookies stay.",
            ["tab": tab, "name": string("Only cookies of this name.")], required: ["tab"]),
        tool(
            "list_downloads",
            "List the files agents downloaded from this tab, with each one's state and percent arrived.",
            ["tab": tab], required: ["tab"]),
        tool(
            "annotated_screenshot", "Image of the tab's viewport with each element of your latest take_snapshot labelled by its uid.",
            ["tab": tab], required: ["tab"]),
        tool("pdf", "The tab's page as a PDF.", ["tab": tab], required: ["tab"]),
        tool(
            "console_messages",
            "The page's uncaught errors, and its console logs where the user lets agents run scripts, kept from your first call on this page on.",
            ["tab": tab, "level": ["type": "string", "enum": ["log", "info", "warn", "error", "debug"]],
             "limit": ["type": "integer", "description": "Default 100, at most 200."],
             "clear": ["type": "boolean", "description": "Forget what was kept after reading it."]],
            required: ["tab"]),
        tool(
            "network_requests",
            "The page's own load and the files and requests it has fetched since: address, type, HTTP status, time and size.",
            ["tab": tab, "url_filter": string("Only addresses containing this."),
             "status": ["type": "integer", "description": "Only this HTTP status."],
             "limit": ["type": "integer", "description": "Default 100, at most 200."]],
            required: ["tab"]),
        tool(
            "set_viewport", "Size the page of a tab in the background, for example to see a phone layout. Tabs showing in a window keep the user's size.",
            ["tab": tab, "width": ["type": "integer", "description": "320 to 3840."], "height": ["type": "integer", "description": "320 to 4000."]],
            required: ["tab", "width", "height"]),
        tool(
            "search_page_text",
            "Search the saved text of the pages open in shared spaces, where the user keeps page text. Returns matching tabs with a snippet.",
            ["query": string("Words to find."), "limit": ["type": "integer", "description": "Default 10, at most 50."]],
            required: ["query"]),
        tool(
            "page_content",
            "The page's HTML, up to a million characters, with password, card and code fields' values left out. Only works when the user has allowed scripts.",
            ["tab": tab], required: ["tab"]),
        tool(
            "locate",
            "Up to 50 elements matching a CSS selector, each with a uid for click, fill and hover, its role, name and whether it shows.",
            ["tab": tab, "selector": string("CSS selector."),
             "attribute": string("Also return this attribute of each; needs scripts allowed, and is never a password, card or code field's.")],
            required: ["tab", "selector"]),
        tool(
            "repl",
            """
            Run JavaScript in your own session, outside any page; its globals last until you disconnect, and nothing of it runs between calls. \
            Code without await runs as a script whose last expression is the result; code with await runs in an async function: return the result. \
            In it: call(tool, args) runs any of these tools and resolves to its text; fetch(url, {method, headers, body, tab, credentials: 'omit', binary}) \
            reaches http and https, with the sign-ins of tab, or of the first shared profile, where the user allows signed requests, and resolves to {status, ok, headers, text(), json()}, or base64 with binary; \
            fs.readFile/writeFile/readdir/exists/mkdir/unlink work in scratch and, where the user allows files, the agent files folder and the folders they added, never replacing a file; \
            display(base64 or path) returns an image; console.log, setTimeout and sleep(ms).
            """,
            ["code": string("JavaScript."), "timeout_ms": ["type": "integer", "description": "Default 30000, at most 300000."]],
            required: ["code"]),
        tool(
            "evaluate_script",
            "Run a JavaScript function such as `() => document.title` in the page and return its JSON result. Only works when the user has allowed scripts.",
            ["tab": tab, "function": string("Function source; may be async.")], required: ["tab", "function"]),
    ]
}
