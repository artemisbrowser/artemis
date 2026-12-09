// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a saved card the built-in agent fills never brings its security code, and the agent's text keeps the code's digits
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
        let scrubbed = task.scrub("number 4242 4242 4242 4242, code 737")
        record(
            "agent card fill: the agent's text hides the filled number and leaves the code's digits alone",
            scrubbed == "number [secret], code 737", scrubbed)
    }
}
#endif
