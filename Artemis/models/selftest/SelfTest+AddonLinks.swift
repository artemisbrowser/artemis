// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a pressed link to a new window on an add-on's own page opens one tab, as on a site
    static func testAddonLinks(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-addonlinks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, text) in [
            "manifest.json": #"{"manifest_version": 3, "name": "Artemis Link Probe", "version": "1.0", "options_page": "page.html", "#
                + #""web_accessible_resources": [{"resources": ["listed.html"], "matches": ["http://127.0.0.1/*"]}]}"#,
            "listed.html": "<!doctype html><title>Listed</title><body>listed</body>",
            "page.html": "<!doctype html><title>Add-on</title><body>page</body>",
        ] { try? text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = "<!doctype html><title>site</title><body>\(path)</body>"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            }), let ext = try? await extensions.installFromDisk(root)
        else { return record("add-on links: a server and the probe add-on", false) }
        defer {
            server.close()
            extensions.remove(ext)
        }
        extensions.setEnabled(ext, true)
        let context = ext.context(in: manager.currentProfile.id)
        await settle { context.isLoaded }
        let site = "http://127.0.0.1:\(server.port)/", own = context.baseURL.appendingPathComponent("page.html").absoluteString
        guard let page = extensions.openTab(URL(string: own), for: context) else {
            return record("add-on links: the add-on's page opens", false)
        }
        let plain = manager.newTab(url: URL(string: site), select: false)
        await settle(.seconds(10)) { !page.isLoading && !plain.isLoading && page.url != nil && plain.url != nil }

        let known = Set(BrowserWindows.shared.allManagers.flatMap(\.allTabs).map(\.id))
        let opened = {
            BrowserWindows.shared.allManagers.flatMap { owner in owner.allTabs.map { (owner: owner, tab: $0) } }
                .filter { !known.contains($0.tab.id) }
        }
        /// presses a link that covers `tab`'s page, in a site's frame there when `framed` (one that calls
        /// `window.open` when `calls`), and tells what opened
        func press(
            _ tab: BrowserTab, _ href: String, _ flags: NSEvent.ModifierFlags = [], framed: Bool = false, calls: Bool = false,
            scripted: Bool = false
        ) async -> String {
            manager.focus(tab)
            NSApp.activate(ignoringOtherApps: true)
            BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
            // a press stays the page's for 2 s
            try? await Task.sleep(for: .milliseconds(2200))
            let placed = (try? await tab.webView.callAsyncJavaScript("""
                document.body.replaceChildren();
                const cover = (el) => { el.style.cssText = "position:fixed;inset:0;width:100%;height:100%;border:0;display:block"; return el; };
                if (framed) {
                  const frame = cover(document.createElement("iframe"));
                  await new Promise((done) => { frame.onload = done; frame.src = site + "frame"; document.body.append(frame); });
                  return "framed";
                }
                const link = cover(document.createElement("a"));
                link.href = href;
                link.target = "_blank";
                document.body.append(link);
                await new Promise((done) => setTimeout(done, 300));
                if (scripted) link.click();
                return "placed";
                """, arguments: ["href": href, "site": site, "framed": framed, "scripted": scripted],
                contentWorld: .defaultClient)) as? String ?? "no link"
            if framed { await linkFrame(of: tab, to: href, calls: calls) }
            if !scripted { await pressNatively(on: tab.webView, flags) }
            await settle(.seconds(3)) { !opened().isEmpty || manager.peekTab != nil }
            // a second one would come late
            try? await Task.sleep(for: .milliseconds(700))
            var told: [String] = placed == "no link" ? [placed] : []
            for (owner, tab) in opened() {
                await settle(.seconds(10)) { tab.url != nil && !tab.isLoading }
                let opener = (try? await tab.webView.evaluateJavaScript("String(window.opener)")) as? String ?? "?"
                told.append([
                    tab.webView.url?.absoluteString ?? "nothing", owner === manager ? "same window" : "another window",
                    owner.selectedTabID == tab.id ? "front" : "behind", "opener \(opener)",
                    tab.dataStore === manager.currentProfile.dataStore ? "its store" : "another store",
                ].joined(separator: ", "))
            }
            if let peek = manager.peekTab { told.append("Peek \((peek.url ?? peek.lastAttemptedURL)?.absoluteString ?? "nothing")") }
            if let group = manager.currentSpace.splitGroup(containing: tab.id) {
                told.append("split of \(group.tabIDs.count)")
                manager.dissolveSplit(group)
            }
            manager.closePeek()
            for (owner, tab) in opened() { owner.close(tab) }
            return told.isEmpty ? "nothing" : told.joined(separator: "; ")
        }
        let front = { (address: String) in "\(address), same window, front, opener null, its store" }

        let scripted = await press(page, site + "scripted", scripted: true)
        record("add-on links: a link a script clicks opens nothing", scripted == "nothing", scripted)
        let help = await press(page, site + "help")
        record("add-on links: a pressed link to a site opens it in one new tab of the same window, with no opener",
            help == front(site + "help"), help)
        let mine = await press(page, own + "?mine")
        record("add-on links: a pressed link to the add-on's own page opens that in one new tab", mine == front(own + "?mine"), mine)
        let framed = await press(page, site + "framed", framed: true)
        record("add-on links: a link pressed in a site's frame on the page opens one new tab", framed == front(site + "framed"), framed)
        let unlisted = [
            await press(page, own + "?framed", framed: true), await press(page, own + "?called", framed: true, calls: true),
            await press(page, own + "?held", .command, framed: true),
        ]
        record("add-on links: a site's frame on the page opens no page the add-on doesn't list, by a link, a script or ⌘",
            unlisted.allSatisfy { $0 == "nothing" }, "\(unlisted)")
        let open = context.baseURL.appendingPathComponent("listed.html").absoluteString
        let listed = [await press(page, open, framed: true), await press(page, open, framed: true, calls: true)]
        record("add-on links: it opens a page the add-on lists for the site, by a link or a script",
            listed.allSatisfy { $0.hasPrefix(open + ",") && !$0.contains(";") }, "\(listed)")
        var refused: [String] = []
        for href in [
            "file:///etc/hosts", "javascript:document.title='ran'", "data:text/html,data",
            "webkit-extension://\(UUID().uuidString)/page.html",
        ] { refused.append(await press(page, href)) }
        record("add-on links: a file, a script, a data address and another add-on's page open nothing",
            refused.allSatisfy { $0 == "nothing" }, "\(refused)")

        var differing: [String] = []
        for (name, flags) in [("⌘", NSEvent.ModifierFlags.command), ("⇧⌘", [.shift, .command]), ("⇧", .shift), ("⌥", .option)] {
            let there = await press(plain, site + "held", flags), here = await press(page, site + "held", flags)
            emit("add-on links: \(name): on a site \(there) | on the add-on's page \(here)")
            if there != here || there == "nothing" { differing.append("\(name): \(there) | \(here)") }
        }
        record("add-on links: with ⌘, ⇧⌘, ⇧ or ⌥ held, a link opens where it does from a site", differing.isEmpty, "\(differing)")
        manager.close(page)
        manager.close(plain)
    }

    /// fills the site's frame on `tab`'s page with a link to `href` in a new window
    private static func linkFrame(of tab: BrowserTab, to href: String, calls: Bool) async {
        guard let frame = await PageTranslation.allFrames(in: tab.webView)?.first(where: { !$0.isMainFrame }) else {
            return record("add-on links: the site's frame loads", false)
        }
        _ = try? await tab.webView.callAsyncJavaScript("""
            const link = document.createElement("a");
            link.style.cssText = "position:fixed;inset:0;display:block";
            link.href = href;
            link.target = "_blank";
            if (calls) link.onclick = (event) => { event.preventDefault(); window.open(href); };
            document.body.replaceChildren(link);
            await new Promise((done) => setTimeout(done, 300));
            """, arguments: ["href": href, "calls": calls], in: frame, contentWorld: .defaultClient)
    }
}
#endif
