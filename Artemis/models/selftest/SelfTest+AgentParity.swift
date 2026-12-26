// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// native input, other sites' frames and closed shadow roots, only for outside agents where advanced tools are on
    static func testAgentParity(manager: TabManager) async {
        let line = AgentSocket.line(["result": ["id": 7, "bad": Double.nan, "flag": true]])
        let parsed = (try? JSONSerialization.jsonObject(with: Data(line.dropLast()))) as? [String: Any]
        let inner = parsed?["result"] as? [String: Any]
        record(
            "agent parity: a reply with NaN frames as one JSON line, NaN as null and Bools kept",
            line.last == 0x0A && inner?["bad"] is NSNull && inner?["flag"] as? Bool == true,
            String(decoding: line, as: UTF8.self))

        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, previous = manager.selectedTabID
        let child = serveLoopback("""
            <html><body><button onclick="parent.postMessage('child-ok', '*')">ChildAction</button></body></html>
            """)
        let login = serveLoopback("""
            <html><body><button>LoginFrameButton</button><input type="password" name="pw"></body></html>
            """)
        guard let child, let login else { return record("agent parity: the frames are served", false) }
        let served = serveLoopback("""
            <html><head><title>Parity</title></head><body>
            <button id="trust" onclick="document.title = event.isTrusted ? 'trusted' : 'synthetic'">TrustMe</button>
            <div style="position:relative"><button>Covered</button>
            <div style="position:absolute;inset:0;background:#fff"></div></div>
            <input id="pw" type="password" placeholder="Password">
            <input id="note" placeholder="Note">
            <div id="host"></div>
            <iframe src="http://127.0.0.1:\(child.port)/" width="300" height="80"></iframe>
            <iframe src="http://127.0.0.1:\(login.port)/" width="300" height="80"></iframe>
            <script>
            addEventListener('message', e => { if (e.data === 'child-ok') document.title = 'child-ok'; });
            const root = document.getElementById('host').attachShadow({ mode: 'closed' });
            root.innerHTML = '<button>ShadowButton</button><input type="password" name="inner-pw">';
            </script>
            </body></html>
            """)
        guard let served else { return record("agent parity: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            for socket in [served.socket, child.socket, login.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            manager.close(tab)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
        }
        await tab.settle()
        try? await Task.sleep(for: .milliseconds(300))
        guard let fd, let profile = tab.profileID else { return record("agent parity: an outside client attaches", false) }
        let id = tab.id.uuidString
        func schema(_ tool: String) async -> Set<String> {
            let tools = ((await shim("tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
            let found = tools.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any]
            return Set((found?["properties"] as? [String: Any] ?? [:]).keys)
        }

        let offOutline = await agentCall(fd, "take_snapshot", ["tab": id]).text
        let offNative = await agentCall(fd, "click", ["tab": id, "uid": uidOf("TrustMe", in: offOutline), "mode": "native"])
        let offFrames = await agentCall(fd, "take_snapshot", ["tab": id, "frames": true])
        let offSchema = await schema("click")
        bridge.powers = [profile: AgentPower.stops[4]]
        let onSchema = await schema("click")
        record(
            "agent parity: native mode and frames are refused and unlisted until the profile turns advanced tools on",
            offNative.failed && offFrames.failed && tab.webView.title == "Parity" && !offSchema.contains("mode") && onSchema.contains("mode"),
            "\(offNative.text) | \(offFrames.text) | \(offSchema.sorted()) → \(onSchema.sorted())")

        let outline = await agentCall(fd, "take_snapshot", ["tab": id, "frames": true]).text
        let childUID = outline.split(separator: "\n").first { $0.contains("\"ChildAction\"") }?
            .firstMatch(of: /uid=(f\d+:e\d+)/).map { String($0.1) } ?? "missing"
        let childClick = await agentCall(fd, "click", ["tab": id, "uid": childUID])
        await settle(.seconds(3)) { tab.webView.title == "child-ok" }
        let childTitle = tab.webView.title
        record(
            "agent parity: another site's frame is read with prefixed uids and clicked by them; a frame with a password field is left out",
            !childClick.failed && childTitle == "child-ok" && !outline.contains("LoginFrameButton") && outline.contains("left to the user"),
            "\(childUID) \(childClick.text) \(childTitle ?? "") | \(outline.suffix(400))")

        if #available(macOS 27, *) {
            record(
                "agent parity: closed shadow roots are read where advanced tools are on, their password field still secret",
                outline.contains("ShadowButton") && !offOutline.contains("ShadowButton")
                    && outline.split(separator: "\n").contains { $0.contains("[secret]") && !$0.contains("Password") },
                outline)
        }

        let trusted = await agentCall(fd, "click", ["tab": id, "uid": uidOf("TrustMe", in: outline), "mode": "native"])
        await settle(.seconds(2)) { tab.webView.title == "trusted" }
        let trustedTitle = tab.webView.title
        let covered = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Covered", in: outline), "mode": "native"])
        let pwUID = outline.split(separator: "\n").first { $0.contains("\"Password\"") }?.firstMatch(of: /uid=(e\d+)/).map { String($0.1) } ?? "missing"
        let pwFill = await agentCall(fd, "fill", ["tab": id, "uid": pwUID, "value": "hunter2", "mode": "native"])
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('pw').focus(); 0")
        let pwType = await agentCall(fd, "type_text", ["tab": id, "text": "hunter2", "mode": "native"])
        let pwValue = try? await tab.webView.evaluateJavaScript("document.getElementById('pw').value") as? String
        let noteFill = await agentCall(fd, "fill", ["tab": id, "uid": uidOf("Note", in: outline), "value": "hello", "mode": "native"])
        let note = try? await tab.webView.evaluateJavaScript("document.getElementById('note').value") as? String
        let paste = await agentCall(fd, "press_key", ["tab": id, "key": "v", "modifiers": ["Meta"], "mode": "native"])
        record(
            "agent parity: native input is trusted, refuses a covered element, a password field and the clipboard, and types into a plain field",
            !trusted.failed && trustedTitle == "trusted" && covered.failed && pwFill.failed && pwType.failed && pwValue == ""
                && !noteFill.failed && note == "hello" && paste.failed,
            "\(trusted.text) \(trustedTitle ?? "") | \(covered.text) | \(pwFill.text) | \(pwType.text) \(pwValue ?? "nil") | \(noteFill.text) \(note ?? "nil") | \(paste.text)")

        let store = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        await store.settle()
        store.webView.loadHTMLString("<button>StoreInstall</button>", baseURL: URL(string: "https://chromewebstore.google.com/")!)
        await settle(.seconds(5)) { store.webView.url?.host() == "chromewebstore.google.com" && !store.webView.isLoading }
        let storeOutline = await agentCall(fd, "take_snapshot", ["tab": store.id.uuidString]).text
        let storeClick = await agentCall(fd, "click", ["tab": store.id.uuidString, "uid": uidOf("StoreInstall", in: storeOutline), "mode": "native"])
        let storeDOM = await agentCall(fd, "click", ["tab": store.id.uuidString, "uid": uidOf("StoreInstall", in: storeOutline)])
        manager.close(store)
        manager.selectedTabID = tab.id
        await tab.settle()
        record(
            "agent parity: native input is refused on an extension store page",
            storeClick.failed && storeClick.text.contains("extension store") && !storeDOM.failed, "\(storeClick.text) | \(storeDOM.text)")

        tab.loginTarget = nil
        let pwClick = await agentCall(fd, "click", ["tab": id, "uid": pwUID, "mode": "native"])
        try? await Task.sleep(for: .milliseconds(500))
        let offered = tab.loginTarget?.focused == true
        let arrow = await agentCall(fd, "press_key", ["tab": id, "key": "ArrowDown", "mode": "native"])
        let markedBefore = tab.holdsAgentFill
        let target = LoginTarget(frame: nil, origin: "http://127.0.0.1:\(served.port)", focused: true)
        await PasswordAutofill.shared.fill(username: "", password: "x", into: target, in: tab)
        let marked = tab.holdsAgentFill
        tab.labForgetFills()
        record(
            "agent parity: native input opens no saved-login offer and moves through no secret field, and any fill in a tab an agent touched hides it",
            !pwClick.failed && !offered && arrow.failed && !markedBefore && marked, "\(pwClick.text) offered \(offered) | \(arrow.text) | \(markedBefore) → \(marked)")

        let loginFrame = await PageTranslation.allFrames(in: tab.webView)?.first { $0.securityOrigin.port == Int(login.port) }
        func framePassword() async -> String? {
            guard let loginFrame else { return nil }
            return try? await tab.webView.callAsyncJavaScript(
                "return document.querySelector('[name=pw]').value", in: loginFrame, contentWorld: .page) as? String
        }
        _ = try? await tab.webView.evaluateJavaScript("document.querySelector('iframe[src*=\"\(login.port)\"]').focus(); 0")
        if let loginFrame {
            _ = try? await tab.webView.callAsyncJavaScript(
                "const p = document.querySelector('[name=pw]'); p.value = 'kept'; p.focus(); return 0", in: loginFrame, contentWorld: .page)
        }
        let frameKey = await agentCall(fd, "press_key", ["tab": id, "key": "Backspace", "mode": "native"])
        try? await Task.sleep(for: .milliseconds(300))
        let frameValue = await framePassword()
        record(
            "agent parity: native keys other than Tab and Escape never reach a field in another site's frame",
            frameKey.failed && frameValue == "kept" && !tab.isBare, "\(frameKey.text) | \(frameValue ?? "nil")")

        _ = try? await tab.webView.evaluateJavaScript(
            "document.body.insertAdjacentHTML('beforeend', '<input id=cc autocomplete=cc-number value=4111111111111111>'); 0")
        let cardShot = await agentCall(fd, "screenshot", ["tab": id])
        let cardPDF = await agentCall(fd, "pdf", ["tab": id])
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('cc').remove(); 0")
        record(
            "agent parity: an outside agent gets no screenshot or PDF of a page showing a card number",
            cardShot.failed && cardPDF.failed && cardShot.text.contains("picture") && !tab.isBare, "\(cardShot.text) | \(cardPDF.text)")

        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        let outside = NSTextView(frame: other.contentLayoutRect)
        outside.string = "outside the agent's tab"
        other.isReleasedWhenClosed = false
        other.contentView = outside
        other.makeKeyAndOrderFront(nil)
        other.makeFirstResponder(outside)
        outside.setSelectedRange(NSRange(location: 0, length: 0))
        _ = try? await tab.webView.evaluateJavaScript("(() => { const n = document.getElementById('note'); n.focus(); n.setSelectionRange(0, 0); return 0; })()")
        let selectAll = await agentCall(fd, "press_key", ["tab": id, "key": "a", "modifiers": ["Meta"], "mode": "native"])
        let outsideSelected = outside.selectedRange().length
        let insideSelected = try? await tab.webView.evaluateJavaScript("document.getElementById('note').selectionEnd") as? Int
        other.close()
        record(
            "agent parity: native select all goes to the agent's own page, never the key window",
            !selectAll.failed && outsideSelected == 0 && insideSelected == 5, "\(selectAll.text) | outside \(outsideSelected) inside \(insideSelected ?? -1)")

        // last: turning agents off closes every outside session
        if let second = agentConnect(task: nil) {
            _ = try? await tab.webView.evaluateJavaScript("document.title = 'Parity'; 0")
            let fresh = await agentCall(second, "take_snapshot", ["tab": id]).text
            AgentSocket.writeAll(fd, AgentSocket.line(["call": ["id": 1, "name": "wait_for", "arguments": ["tab": id, "selector": "#never", "timeout_ms": 1500]]]))
            try? await Task.sleep(for: .milliseconds(300))
            AgentSocket.writeAll(second, AgentSocket.line(["call": ["id": 1, "name": "click", "arguments": ["tab": id, "uid": uidOf("TrustMe", in: fresh)]]]))
            try? await Task.sleep(for: .milliseconds(300))
            bridge.isEnabled = false
            try? await Task.sleep(for: .seconds(2))
            close(second)
            record("agent parity: a call queued behind another on the tab does nothing once agents are turned off",
                tab.webView.title == "Parity", tab.webView.title ?? "nil")
        }
    }

    /// observers, background viewports, waits on selectors, saved pictures and page-text search, where advanced tools are on
    static func testAgentObserve(manager: TabManager) async {
        let html = """
            <html><head><title>Observe</title></head><body><p>observe-marker-text</p>
            <script>
            fetch('/observe-data.json');
            setTimeout(() => { const b = document.createElement('button'); b.id = 'late'; b.textContent = 'Late'; document.body.append(b); }, 400);
            </script>
            </body></html>
            """
        let bridge = AgentBridge.shared, disk = FileManager.default
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, scripts = bridge.allowsScripts
        let advanced = bridge.powers, folder = bridge.filesFolder, previous = manager.selectedTabID
        let files = labFiles("selftest-agent-observe")
        try? disk.removeItem(at: files)
        try? disk.createDirectory(at: files, withIntermediateDirectories: true)
        try? Data("theirs".utf8).write(to: files.appendingPathComponent("taken.png"))
        guard let served = serveLoopback(html) else { return record("agent observe: the page is served", false) }
        let url = URL(string: "http://127.0.0.1:\(served.port)/")!
        let tab = manager.newTab(url: url, select: true)
        let background = manager.newTab(url: url, select: false)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        bridge.allowsScripts = false
        bridge.filesFolder = files
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.close(tab)
            manager.close(background)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.allowsScripts = scripts
            bridge.filesFolder = folder
            try? disk.removeItem(at: files)
        }
        await tab.settle()
        guard let fd, let profile = tab.profileID else { return record("agent observe: an outside client attaches", false) }
        let id = tab.id.uuidString
        var off: [String] = []
        for (name, extra) in [
            ("console_messages", [:]), ("network_requests", [:]), ("pdf", [:]), ("annotated_screenshot", [:]),
            ("set_viewport", ["width": 400, "height": 700]), ("wait_for", ["selector": "#late"]), ("screenshot", ["save": "x.png"]),
        ] as [(String, [String: Any])] where !(await agentCall(fd, name, ["tab": id].merging(extra) { a, _ in a })).text.contains("Advanced agent tools are off") {
            off.append(name)
        }
        let offSearch = await agentCall(fd, "search_page_text", ["query": "observe"])
        record(
            "agent observe: observers, viewport, pdf, selector waits, saves and page search refuse until the profile turns advanced tools on",
            off.isEmpty && offSearch.text.contains("Advanced agent tools are off"), "\(off) | \(offSearch.text)")

        bridge.powers = [profile: AgentPower.stops[4]]
        _ = await agentCall(fd, "console_messages", ["tab": id])
        _ = try? await tab.webView.evaluateJavaScript("console.log('quiet-log'); setTimeout(() => { throw new Error('observe-boom') }, 0); 0")
        try? await Task.sleep(for: .milliseconds(300))
        let errorsOnly = await agentCall(fd, "console_messages", ["tab": id])
        bridge.allowsScripts = true
        _ = await agentCall(fd, "console_messages", ["tab": id, "clear": true])
        _ = try? await tab.webView.evaluateJavaScript("console.log('loud-log'); 0")
        let logged = await agentCall(fd, "console_messages", ["tab": id])
        bridge.allowsScripts = false
        let requests = await agentCall(fd, "network_requests", ["tab": id, "url_filter": "observe-data"])
        record(
            "agent observe: console_messages keeps uncaught errors, and logs only where scripts are allowed; network_requests lists fetches",
            errorsOnly.text.contains("observe-boom") && !errorsOnly.text.contains("quiet-log") && logged.text.contains("loud-log")
                && requests.text.contains("observe-data.json") && !requests.failed,
            "\(errorsOnly.text) | \(logged.text) | \(requests.text)")

        let shown = await agentCall(fd, "set_viewport", ["tab": id, "width": 400, "height": 700])
        await background.settle()
        let sized = await agentCall(fd, "set_viewport", ["tab": background.id.uuidString, "width": 400, "height": 700])
        let width = try? await background.webView.evaluateJavaScript("innerWidth") as? Int
        record(
            "agent observe: set_viewport sizes a background tab and never the window of a tab on screen",
            shown.failed && !sized.failed && width == 400, "\(shown.text) | \(sized.text) \(width ?? -1)")

        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('late')?.remove(); setTimeout(() => { const b = document.createElement('button'); b.id = 'late'; document.body.append(b); }, 400); 0")
        let waited = await agentCall(fd, "wait_for", ["tab": id, "selector": "#late", "timeout_ms": 5000])
        let broken = await agentCall(fd, "wait_for", ["tab": id, "selector": "##", "timeout_ms": 500])
        record(
            "agent observe: wait_for waits for a selector and refuses a broken one",
            !waited.failed && broken.failed, "\(waited.text) | \(broken.text)")

        let saved = await agentCall(fd, "screenshot", ["tab": id, "save": "shot.png"])
        let clash = await agentCall(fd, "screenshot", ["tab": id, "save": "taken.png"])
        let escape = await agentCall(fd, "pdf", ["tab": id, "save": "../escape.pdf"])
        let pdf = await agentCall(fd, "pdf", ["tab": id, "save": "page.pdf"])
        let shot = files.appendingPathComponent("shot.png")
        let quarantined = getxattr(shot.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
            && getxattr(files.appendingPathComponent("page.pdf").path, "com.apple.quarantine", nil, 0, 0, 0) > 0
        let kept = (try? String(contentsOf: files.appendingPathComponent("taken.png"), encoding: .utf8)) == "theirs"
        record(
            "agent observe: saved pictures land only as new files in the agent folder, quarantined, never replacing one",
            !saved.failed && !pdf.failed && quarantined && clash.failed && kept && escape.failed
                && !disk.fileExists(atPath: files.deletingLastPathComponent().appendingPathComponent("escape.pdf").path),
            "\(saved.text) | \(pdf.text) | q \(quarantined) | \(clash.text) kept \(kept) | \(escape.text)")

        let cut = await agentCall(fd, "screenshot", ["tab": id, "save": "cut\u{0}.png"])
        record(
            "agent observe: a save name with a control character in it is refused, not cut short there",
            cut.failed && cut.text.contains("plain file name") && !disk.fileExists(atPath: files.appendingPathComponent("cut").path), cut.text)
    }
}
#endif
