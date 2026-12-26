// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an outside client's snapshot of a page with a modal open, in the ways pages hide what is behind one,
    /// and its clicks, fills and snapshots there by an element's name or role
    static func testAgentDialogs(manager: TabManager) async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, previous = manager.selectedTabID
        let powers = bridge.powers
        guard let served = serveLoopback("<html><head><title>Dialogs</title></head><body></body></html>"),
            let asleep = serveLoopback("<button onclick=\"window.clicked = 'woke'\">Wake me</button>")
        else { return record("agent dialogs: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        let sleeper = manager.newTab(url: URL(string: "http://127.0.0.1:\(asleep.port)/")!, select: false)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            for server in [served, asleep] {
                shutdown(server.socket, SHUT_RDWR)
                close(server.socket)
            }
            manager.close(tab)
            manager.close(sleeper)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = powers
        }
        await tab.settle()
        await sleeper.settle()
        guard let fd else { return record("agent dialogs: an outside client attaches", false) }

        let dialog = #"role=dialog aria-modal=true aria-label=Settings"#
        let layouts = [
            ("portal", #"<div aria-hidden=true><button>Behind</button></div><div><div \#(dialog)><button>Signatures</button></div></div>"#),
            ("native", #"<button>Behind</button><dialog aria-label=Settings><button>Signatures</button></dialog>"#),
            ("hidden layer", #"<button>Behind</button><div style="visibility:hidden">Hidden words<button>Hidden</button><div \#(dialog) style="visibility:visible"><button>Signatures</button></div></div>"#),
            ("focus under aria-hidden", #"<div aria-hidden=true><button>Behind</button><div \#(dialog)><button data-focus>Signatures</button></div></div>"#),
        ]
        var read: [String] = [], portal = "", layer = ""
        for (name, html) in layouts {
            _ = try? await tab.webView.callAsyncJavaScript(
                "document.body.innerHTML = html; document.querySelector('dialog')?.showModal(); document.querySelector('[data-focus]')?.focus();",
                arguments: ["html": html], contentWorld: .page)
            let outline = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString, "interactive": true]).text
            if outline.contains("dialog \"Settings\"") && outline.contains("button \"Signatures\"") { read.append(name) }
            if name == "portal" { portal = outline }
            if name == "hidden layer" { layer = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString]).text }
        }
        record(
            "agent dialogs: a snapshot reads an open dialog's controls however the page hides what is behind it",
            read == layouts.map(\.0), "read: \(read)")
        record(
            "agent dialogs: what aria-hidden hides while nothing in it has focus, and an invisible layer's own words and controls, stay out",
            portal.contains("\"Signatures\"") && !portal.contains("\"Behind\"")
                && layer.contains("\"Signatures\"") && !layer.contains("Hidden"), portal + "\n" + layer)

        _ = try? await tab.webView.callAsyncJavaScript(
            "document.body.innerHTML = html;", arguments: ["html": #"""
                <div \#(dialog)><div role=tablist><button role=tab onclick="clicked = 'tab'">Signatures</button><button role=tab>General</button></div>
                <button onclick="clicked = 'button'">Signatures</button><label>Email <input id=email></label><label>Password <input type=password id=pw></label></div>
                <button style="display:none">Gone</button>
                """#], contentWorld: .page)
        let id = tab.id.uuidString
        let tabbed = await agentCall(fd, "click", ["tab": id, "text": "Signatures", "role": "tab"])
        let filled = await agentCall(fd, "fill", ["tab": id, "text": "email", "value": "a@example.com"])
        let state = try? await tab.webView.callAsyncJavaScript(
            "return [window.clicked ?? '', email.value, pw.value].join(' | ');", contentWorld: .page) as? String
        record(
            "agent dialogs: click and fill take a control's name, and a role to narrow it, in place of a uid",
            !tabbed.failed && !filled.failed && state == "tab | a@example.com | ", "\(tabbed.text) / \(filled.text) / \(state ?? "nil")")
        _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => alert('Saved'), 50); 0")
        await settle(.seconds(5)) { tab.pendingDialog != nil }
        let heldClick = await agentCall(fd, "click", ["tab": id, "text": "General"])
        let heldPart = await agentCall(fd, "take_snapshot", ["tab": id, "role": "dialog"])
        let alerted = tab.pendingDialog != nil
        tab.answerDialog(false)
        record(
            "agent dialogs: by name or role, a page's open alert is a wait on the user, as by uid, not a failed call",
            alerted && [heldClick, heldPart].allSatisfy { !$0.failed && $0.text.contains("Artemis is waiting for the user to dismiss a message") },
            "\(heldClick.text) / \(heldPart.text)")
        sleeper.hibernate()
        let slept = sleeper.isHibernated
        let woken = await agentCall(fd, "click", ["tab": sleeper.id.uuidString, "text": "Wake me"])
        let wokenState = await holdCall(sleeper, "return String(window.clicked);")
        record(
            "agent dialogs: by name, a click on a hibernated tab wakes it first and lands",
            slept && !woken.failed && wokenState == "woke", "\(slept) \(woken.text) / \(wokenState)")
        let doubled = await agentCall(fd, "click", ["tab": id, "text": "Signatures"])
        let gone = await agentCall(fd, "click", ["tab": id, "text": "Gone"])
        let secret = await agentCall(fd, "fill", ["tab": id, "text": "Password", "value": "x"])
        let after = try? await tab.webView.callAsyncJavaScript(
            "return [window.clicked ?? '', pw.value].join(' | ');", contentWorld: .page) as? String
        record(
            "agent dialogs: by name, a doubled, hidden or secret control refuses as it does by uid",
            doubled.failed && doubled.text.contains("2 elements named") && gone.failed && gone.text.contains("No element named")
                && secret.failed && secret.text.contains("Agents never type those") && after == "tab | ",
            "\(doubled.text) / \(gone.text) / \(secret.text) / \(after ?? "nil")")

        let ribbon = (1...40).map { "<button>Tool \($0)</button>" }.joined()
        _ = try? await tab.webView.callAsyncJavaScript(
            "document.body.innerHTML = html;",
            arguments: ["html": "<div role=toolbar>\(ribbon)</div><main><a href=#m1>Message one</a></main><div \(dialog)><button>Signatures</button></div>"],
            contentWorld: .page)
        let inDialog = await agentCall(fd, "take_snapshot", ["tab": id, "role": "dialog", "interactive": true]).text
        let inMain = await agentCall(fd, "take_snapshot", ["tab": id, "role": "main", "interactive": true, "max_chars": 400]).text
        record(
            "agent dialogs: a snapshot takes a role in place of a uid and reads only that part",
            inDialog.contains("\"Signatures\"") && !inDialog.contains("Tool 1") && !inDialog.contains("Message one")
                && inMain.contains("\"Message one\"") && !inMain.contains("Tool"), inDialog + "\n" + inMain)
    }
}
#endif
