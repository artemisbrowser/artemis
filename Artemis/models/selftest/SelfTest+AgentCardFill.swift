// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a saved card the built-in agent fills never brings its security code, and its tab shows the agent no text
    static func testAgentCardFill(manager: TabManager) async {
        let page = """
            <html><head><title>Checkout</title></head><body>
            <form action="/pay" method="post">
            <input name="cardname" autocomplete="cc-name" aria-label="Name">
            <input name="cardnumber" autocomplete="cc-number" aria-label="Number">
            <input name="exp" autocomplete="cc-exp" placeholder="MM/YY" aria-label="Expiry">
            <input name="cvc" autocomplete="cc-csc" aria-label="CVC">
            <button>Pay</button>
            </form></body></html>
            """
        let (store, restore) = scratchAutofill()
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let program = AgentTask.program, previous = manager.selectedTabID
        let fake = fakeClaude(first: "claude-opus-5-5", later: "claude-opus-5-5")
        guard let served = serveLoopback(page) else {
            restore()
            return record("agent card fill: the page is served", false)
        }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        store.save(
            SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "",
                profileID: PasswordStore.stored(tab.loginProfile)),
            number: "4242 4242 4242 4242", code: "737")
        var checks: [String] = []
        OwnerUnlock.check = { reason in
            checks.append(reason)
            return true
        }
        AgentTask.program = fake
        defaults.removeObject(forKey: AgentTask.Mode.storageKey)
        defaults.set(true, forKey: AgentTask.fillsSavedKey)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let task = AgentTask(in: manager)
        defer {
            task?.close()
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.close(tab)
            manager.selectedTabID = previous
            AgentTask.program = program
            defaults.removeObject(forKey: AgentTask.fillsSavedKey)
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            try? FileManager.default.removeItem(at: fake)
            restore()
        }
        await tab.settle()
        await settle(.seconds(15)) { tab.url?.scheme == "http" && manager.unlockedContentTab === tab }
        guard let task else { return record("agent card fill: a task attaches", false) }
        task.answers = { _ in .pick(0) }
        task.send("pay")
        await agentSettled(task)
        guard let fd = agentConnect(task: task) else { return record("agent card fill: the task attaches", false) }
        defer { close(fd) }

        let filled = await agentCall(fd, "fill_saved", ["tab": tab.id.uuidString, "kind": "card"])
        let values = await holdCall(
            tab, "return ['cardname', 'cardnumber', 'exp', 'cvc'].map(n => document.querySelector(`[name=${n}]`).value).join('|');")
        record(
            "agent card fill: the agent's fill of a card with a saved code leaves the code field empty",
            !filled.failed && values == "Ada Lovelace|4242424242424242|04/29|" && checks.count == 1
                && !filled.text.contains("737"),
            "\(filled.text) | \(values) | \(checks)")
        // as on a tab Artemis filled nothing in
        tab.labForgetFills()
        func waited(_ text: String) async -> (text: String, failed: Bool) {
            await agentCall(fd, "wait_for", ["tab": tab.id.uuidString, "text": text, "timeout_ms": 300])
        }
        let right = await waited("4242 4242 4242 4242"), wrong = await waited("4000 0566 5566 5556")
        tab.holdsAgentFill = true
        record(
            "agent card fill: text the agent sends comes back the same whether or not it is the filled number",
            right.failed && wrong.failed
                && right.text.replacing("4242 4242 4242 4242", with: "#") == wrong.text.replacing("4000 0566 5566 5556", with: "#"),
            "\(right.text) | \(wrong.text)")
        _ = await holdCall(tab, "document.body.insertAdjacentHTML('beforeend', `<p>Paying with ${document.querySelector('[name=cardnumber]').value}</p>`); return '';")
        let outline = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString])
        let sought = await waited("Paying with")
        record(
            "agent card fill: the filled tab shows the task its controls but no text, title or path, and won't be searched for text",
            !outline.failed && outline.text.contains("[uid=") && !outline.text.contains("- text ") && !outline.text.contains("4242")
                && !outline.text.contains("Checkout") && sought.failed && sought.text.contains("Artemis filled a saved"),
            "\(outline.text.suffix(400)) | \(sought.text)")
        _ = await holdCall(tab, """
            const n = document.querySelector('[name=cardnumber]').value.replace(/(\\d{4})(?=\\d)/g, '$1 ');
            document.body.insertAdjacentHTML('beforeend', `<h2>Card ${n}</h2><button>Pay with ${n}</button><a href="/card/${n}">Card</a>`);
            return '';
            """)
        let named = await agentCall(fd, "take_snapshot", ["tab": tab.id.uuidString])
        record(
            "agent card fill: in the filled tab no control's name shows a run of digits, no link its address, no heading its words",
            !named.failed && named.text.contains("button \"Pay with [digits hidden]\"") && !named.text.contains("4242")
                && !named.text.contains("/card/") && !named.text.contains("heading \"Card"),
            String(named.text.suffix(400)))
    }
}
#endif
