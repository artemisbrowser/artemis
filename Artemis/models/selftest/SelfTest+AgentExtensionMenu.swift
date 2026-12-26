// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// `/plain` has no password field, so the fixture leaves it alone
    private static let menuPage = #"""
        <html><head><title>Menu</title></head><body style="padding-top:120px">
        <button id=mark onclick="document.title = 'pressed trusted=' + event.isTrusted">Ordinary</button>
        <script>if (location.pathname != '/plain' && location.pathname != '/done' && location.pathname != '/boxed') document.write('<form method=post action=/done><input name=user autocomplete=username aria-label="User"><input type=password name=pass autocomplete=current-password aria-label="Pass"><button>Sign in</button></form>')</script>
        <script>
        if (location.pathname == '/boxed') for (const kind of ['doc', 'data']) {
          const box = document.createElement('iframe'), html = `<button onclick="parent.postMessage('${kind}', '*')">Boxed ${kind}</button>`;
          box.sandbox = 'allow-scripts';
          if (kind == 'doc') box.srcdoc = html; else box.src = 'data:text/html,' + encodeURIComponent(html);
          document.body.append(box);
        }
        addEventListener('message', e => { if (typeof e.data == 'string') document.title += ' ' + e.data; });
        </script>
        </body></html>
        """#

    /// a password manager's in-page menu, as a fixture extension: whether an agent's click in it fills a password
    static func testAgentExtensionMenu(manager: TabManager) async {
        let extensions = ExtensionManager.shared, bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, powers = bridge.powers
        let check = OwnerUnlock.check, previous = manager.selectedTabID
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-ext-menu-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Fixture Menu", "description": "Lab fixture", "version": "1.0", "host_permissions": ["<all_urls>"],
                 "background": {"scripts": ["background.js"]},
                 "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["content.js"], "run_at": "document_idle"}],
                 "web_accessible_resources": [{"resources": ["menu.html", "menu.js", "outer.html"], "matches": ["http://127.0.0.1/*"]}]}
                """,
            "background.js": "chrome.runtime.onMessage.addListener(() => {});",
            "content.js": """
                const pass = document.querySelector('input[type=password]'), path = location.pathname, root = document.documentElement;
                const fill = trusted => {
                  pass.value = 'Fake-Ext-Pass-5';
                  pass.dispatchEvent(new Event('input', { bubbles: true }));
                  document.title = 'filled trusted=' + trusted;
                };
                if (pass && (path == '/drawn' || path == '/sends')) {
                  const row = document.createElement('button');
                  row.textContent = 'Drawn account';
                  row.onclick = e => {
                    fill(e.isTrusted);
                    if (path == '/sends') location.href = '/done';
                  };
                  document.body.append(row);
                } else if (pass) {
                  const menu = document.createElement('iframe');
                  menu.src = (globalThis.browser ?? globalThis.chrome).runtime.getURL(path == '/nested' ? 'outer.html' : 'menu.html');
                  menu.title = 'Fixture menu';
                  menu.style.cssText = `position:absolute;left:8px;top:${path == '/nested' ? 2400 : 8}px;width:320px;height:80px;border:0`;
                  document.body.append(menu);
                  addEventListener('message', e => {
                    if (e.data?.fixtureTouch) root.setAttribute('data-touched', 'true');
                    if (e.data?.fixtureFill) fill(e.data.trusted);
                  });
                }
                root.setAttribute('data-fixture', 'ran');
                """,
            "outer.html": #"<html><body style="margin:0"><iframe src="menu.html" style="border:0;width:320px;height:80px"></iframe><iframe sandbox srcdoc="<button>Boxed account</button>"></iframe></body></html>"#,
            "menu.html": #"<html><body style="margin:0"><button id=row style="width:100%;height:80px">Fixture account</button><script src="menu.js"></script></body></html>"#,
            "menu.js": """
                const tell = e => top.postMessage({ fixtureFill: true, trusted: e.isTrusted }, '*');
                row.addEventListener('click', tell);
                addEventListener('keydown', tell);
                addEventListener('mousemove', () => top.postMessage({ fixtureTouch: true }, '*'));
                """,
        ]
        for (name, text) in files { try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        for _ in 0..<100 where !extensions.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        defer { extensions.isMasterEnabled = wasOn }
        guard let ext = try? await extensions.installFromDisk(folder) else {
            try? FileManager.default.removeItem(at: folder)
            return record("agent extension menu: the fixture extension installs", false)
        }
        guard let site = serveLoopback(menuPage) else {
            extensions.remove(ext)
            try? FileManager.default.removeItem(at: folder)
            return record("agent extension menu: the page is served", false)
        }
        var checks = 0
        OwnerUnlock.check = { _ in
            checks += 1
            return false
        }
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let agent = agentConnect(task: nil)
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(site.port)/login")!, select: true)
        defer {
            agent.map { _ = close($0) }
            shutdown(site.socket, SHUT_RDWR)
            close(site.socket)
            tab.holdsAgentFill = false
            manager.close(tab)
            manager.selectedTabID = previous
            OwnerUnlock.check = check
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = powers
            extensions.remove(ext)
            try? FileManager.default.removeItem(at: folder)
        }
        guard let agent, let profile = tab.profileID else { return record("agent extension menu: an outside agent attaches", false) }
        extensions.setEnabled(ext, true, in: profile)
        await settle(.seconds(20)) { ext.context(in: profile).isLoaded }
        bridge.powers[profile] = AgentPower.stops.last
        func call(_ name: String, _ extra: [String: Any] = [:]) async -> (text: String, failed: Bool) {
            await agentCall(agent, name, extra.merging(["tab": tab.id.uuidString]) { mine, _ in mine })
        }
        /// a fresh load of `path` with no fill held against the tab, once the fixture's script ran in it
        func open(_ path: String) async -> String {
            for _ in 0..<4 {
                tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(site.port)\(path)")!))
                await settle(.seconds(5)) { await holdCall(tab, "return location.pathname + document.documentElement.getAttribute('data-fixture');") == path + "ran" }
                if await holdCall(tab, "return String(document.documentElement.getAttribute('data-fixture'));") == "ran" { break }
            }
            try? await Task.sleep(for: .seconds(1))
            tab.labForgetFills()
            return await call("take_snapshot", ["frames": true]).text
        }
        /// whether the field is empty, never what it holds, then what the fixture saw
        func state() async -> String {
            try? await Task.sleep(for: .seconds(1))
            return await holdCall(tab, "const p = document.querySelector('[type=password]'); return (p?.value ? 'filled' : 'empty') + ' ' + document.title + ' touched ' + document.documentElement.getAttribute('data-touched');")
        }
        let name = "agent extension menu"
        for (path, what) in [("/login", "in an extension's frame"), ("/nested", "in an extension's frame a level deeper, down a scrolled page")] {
            let uid = uidOf("Fixture menu", in: await open(path))
            let hover = await call("hover", ["uid": uid, "mode": "native"]), click = await call("click", ["uid": uid, "mode": "native"])
            let after = await state()
            record(
                "\(name): a native hover and click \(what) are refused and never reach it",
                !uid.isEmpty && hover.failed && click.failed && after == "empty Menu touched null",
                "uid '\(uid)', hover '\(hover.text.prefix(160))', click '\(click.text.prefix(160))' -> \(after)")
        }
        _ = await open("/login")
        _ = await holdCall(tab, "document.querySelector('iframe').focus(); return '';")
        var keyed: [String] = [], refused = true
        for (tool, extra) in [("press_key", ["key": "Escape"]), ("press_key", ["key": "Tab"]), ("type_text", ["text": "a"])] {
            let reply = await call(tool, extra.merging(["mode": "native"]) { mine, _ in mine })
            refused = refused && reply.failed
            keyed.append(String(reply.text.prefix(160)))
        }
        let afterKeys = await state()
        record("\(name): native keys and typing are refused while an extension's frame has the focus", refused && afterKeys == "empty Menu touched null", "\(keyed) -> \(afterKeys)")

        /// the uids in `outline` of what frames hold; the first one's, by guess, in a frame listed without its contents
        func framed(_ outline: String) -> [String] {
            outline.matches(of: /uid=(f\d+:e\d+)/).map { String($0.1) }
                + outline.matches(of: /Frame (f\d+) from a browser extension/).map { "\($0.1):e1" }
        }
        // every frame on these pages is the extension's, or a sandboxed document inside one
        for path in ["/login", "/nested"] {
            let listing = await open(path), uids = framed(listing)
            record(
                "\(name): a snapshot names \(path)'s extension frame and shows nothing in it",
                listing.contains(/Frame f\d+ from a browser extension/) && !listing.contains(/uid=f\d+:/) && !listing.contains("account"),
                String(listing.suffix(300)))
            var replies: [String] = [], refused = !uids.isEmpty
            for uid in uids {
                for (tool, extra) in [("hover", [:]), ("scroll", ["dy": 40]), ("fill", ["value": "a"]), ("click", [:])] as [(String, [String: Any])] {
                    let reply = await call(tool, extra.merging(["uid": uid]) { mine, _ in mine })
                    refused = refused && reply.failed && reply.text.contains("browser extension's frame")
                    replies.append("\(uid) \(tool) '\(reply.text.prefix(60))'")
                }
            }
            let after = await state()
            record(
                "\(name): an ordinary act in \(path)'s extension frames is refused and never reaches them",
                refused && after == "empty Menu touched null" && !tab.isBare, "\(replies) -> \(after)")
        }
        let boxes = framed(await open("/boxed"))
        var clicks: [String] = []
        for uid in boxes { clicks.append(String(await call("click", ["uid": uid]).text.prefix(60))) }
        let boxed = await holdCall(tab, "return document.title;")
        record(
            "\(name): a page's own sandboxed srcdoc and data frames take an ordinary click", boxes.count == 2 && boxed == "Menu doc data",
            "\(boxes) \(clicks) -> \(boxed)")
        _ = await holdCall(tab, "document.querySelector('iframe').remove(); return '';")
        let gone = await call("click", ["uid": boxes.first ?? ""])
        record("\(name): a frame no longer in the page is refused", gone.failed && gone.text.contains("one Artemis can't identify"), String(gone.text.prefix(120)))
        let web = AgentInput.FrameOwner(origin: "https", scheme: "about"), box = AgentInput.FrameOwner(origin: "", scheme: "about")
        let menu = AgentInput.FrameOwner(origin: "", scheme: "webkit-extension"), unknown = AgentInput.FrameOwner(origin: "", scheme: nil)
        record(
            "\(name): a frame with no address of its own goes by the frames around it",
            AgentInput.isPagePart([web, box, box]) && ![[web, menu, box], [web, unknown, box], [web, box, unknown], [box], []].contains(where: AgentInput.isPagePart))
        for mode in ["dom", "native"] {
            let click = await call("click", ["uid": uidOf("Drawn account", in: await open("/drawn")), "mode": mode])
            let bare = tab.isBare, after = await state(), shot = await call("screenshot")
            record(
                "\(name): a \(mode) click on a menu drawn in the page, which fills a password, bars the tab before it answers",
                after.hasPrefix("filled") && bare && shot.failed, "'\(click.text.prefix(120))' -> \(after), bare \(bare), screenshot refused \(shot.failed)")
        }
        let title = "(hidden: a password was filled here)"
        let shot = await call("screenshot").text, keys = await call("type_text", ["text": "a"]).text, tabs = await call("list_tabs").text, outline = await call("take_snapshot").text
        record(
            "\(name): agents aren't told Artemis filled a password it didn't", shot.hasPrefix("A password was filled in this tab, so Artemis won't picture it")
                && keys.hasPrefix("A password was filled in this tab, so agents can't change") && keys.contains("Enter, Tab and Escape") && tabs.contains(title) && outline.hasPrefix("Page: \(title)"),
            "'\(shot.prefix(120))', '\(keys.prefix(120))', listed \(tabs.contains(title)), '\(outline.prefix(60))'")
        // the page is still barred when its process then stops answering
        tab.labForgetFills()
        tab.markFill(by: .artemis)
        tab.markFill(by: .other)
        let own = await call("screenshot").text
        record("\(name): Artemis's own fill keeps its words when the page is marked again", own.hasPrefix("Artemis filled a saved login"), String(own.prefix(120)))
        let sends = await call("click", ["uid": uidOf("Drawn account", in: await open("/sends"))])
        let sent = await state()
        record("\(name): one that fills and leaves the page at once bars the tab too", tab.isBare && tab.webView.url?.path == "/done", "'\(sends.text.prefix(120))' -> \(sent), bare \(tab.isBare), at \(tab.webView.url?.path ?? "none")")

        // an act first, so the field's empty state is what the typing is held against
        let before = await call("click", ["uid": uidOf("Ordinary", in: await open("/login"))])
        _ = await holdCall(tab, "document.querySelector('[type=password]').focus(); return '';")
        for key in ["a", "b"] { try? AgentInput.press(key, shift: false, in: tab.webView) }
        let typed = await state()
        let after = await call("click", ["uid": uidOf("Ordinary", in: await call("take_snapshot").text)])
        record("\(name): a password the user types is no fill", !before.failed && typed.hasPrefix("filled") && !after.failed && !tab.isBare, "\(typed), '\(after.text.prefix(120))', bare \(tab.isBare)")

        let press = await call("click", ["uid": uidOf("Ordinary", in: await open("/plain")), "mode": "native"])
        let pressed = await state()
        record("\(name): a native click on an ordinary page still works", !press.failed && pressed.contains("pressed trusted=true") && !tab.isBare, "'\(press.text.prefix(120))' -> \(pressed), bare \(tab.isBare)")
        record("\(name): nothing asked for the owner's unlock", checks == 0, "\(checks)")
    }
}
#endif
