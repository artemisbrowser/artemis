// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// keeps `tab`'s process in one script for `seconds`
    static func stick(_ tab: BrowserTab, for seconds: Double) {
        tab.webView.callAsyncJavaScript(
            "const end = Date.now() + ms; while (Date.now() < end);", arguments: ["ms": seconds * 1000], in: nil, in: .page)
    }

    /// what agents get from a page whose process is stuck in a script
    static func testAgentStuck(manager: TabManager) async {
        let page = #"<html><head><title>Stuck</title></head><body><button>Press</button></body></html>"#
        let bridge = AgentBridge.shared, enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let scripts = bridge.allowsScripts, powers = bridge.powers, previous = manager.selectedTabID
        defer {
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.allowsScripts = scripts
            bridge.powers = powers
            AgentBridge.forgetSites()
        }
        AgentBridge.forgetSites()
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.allowsScripts = true
        guard let site = serveLoopback(page), let first = agentConnect(task: nil), let second = agentConnect(task: nil) else {
            return record("agent stuck page: the page is served and agents attach", false)
        }
        var opened: [BrowserTab] = []
        defer {
            for fd in [first, second] { close(fd) }
            shutdown(site.socket, SHUT_RDWR)
            close(site.socket)
            opened.forEach { manager.close($0) }
            manager.selectedTabID = previous
        }
        func open(_ host: String) async -> BrowserTab {
            let tab = manager.newTab(url: URL(string: "http://\(host):\(site.port)/page")!, select: true)
            opened.append(tab)
            await tab.settle()
            await settle(.seconds(10)) { tab.displayTitle == "Stuck" && !tab.webView.isLoading }
            return tab
        }
        func timed(_ fd: Int32, _ tab: BrowserTab, _ name: String, _ extra: [String: Any] = [:]) async -> (text: String, isRefused: Bool) {
            let start = ContinuousClock.now
            let reply = await agentCall(fd, name, extra.merging(["tab": tab.id.uuidString]) { mine, _ in mine })
            let took = start.duration(to: .now)
            return ("\(name) \(took.formatted()) \(reply.text.prefix(70))", reply.failed && reply.text.contains("isn't responding") && took < .seconds(14))
        }
        let acted = await open("127.0.0.1"), pictured = await open("localhost")
        if let profile = acted.profileID { bridge.powers[profile] = AgentPower.stops.last }
        let uid = uidOf("Press", in: await agentCall(first, "take_snapshot", ["tab": acted.id.uuidString]).text)

        let acting = Task { @MainActor in
            stick(acted, for: 27)
            let replies = [await timed(first, acted, "take_snapshot"), await timed(first, acted, "click", ["uid": uid])]
            _ = await holdCall(acted, "return '';")
            let after = await agentCall(first, "take_snapshot", ["tab": acted.id.uuidString])
            return (replies, after)
        }
        let picturing = Task { @MainActor in
            stick(pictured, for: 13)
            let shot = await timed(second, pictured, "screenshot")
            try? await Task.sleep(for: .seconds(4))
            let slow = await agentCall(second, "evaluate_script", [
                "tab": pictured.id.uuidString, "function": "async () => { await new Promise(done => setTimeout(done, 13000)); return 6 * 7; }",
            ])
            return (shot, slow)
        }
        let (replies, after) = await acting.value, (shot, slow) = await picturing.value
        record(
            "agent stuck page: a snapshot and an act on it are refused in time, one after the other", !uid.isEmpty && replies.allSatisfy(\.isRefused),
            replies.map(\.text).joined(separator: " | "))
        record("agent stuck page: agents reach it again once it recovers", !after.failed && after.text.contains("Press"), "\(after.text.prefix(120))")
        record("agent stuck page: it is not pictured", shot.isRefused, shot.text)
        record("agent stuck page: a script that waits longer but lets the page answer is not cut off", !slow.failed && slow.text.contains("42"), "\(slow.text.prefix(120))")

        // the loop is queued behind the reply, and ahead of anything Artemis asks the page next
        let leaving = Task { @MainActor in
            await agentCall(first, "evaluate_script", [
                "tab": acted.id.uuidString,
                "function": """
                    () => {
                      addEventListener('message', () => { const end = Date.now() + 13000; while (Date.now() < end); }, { once: true });
                      postMessage(0);
                      return 'Fake-Read-' + 1;
                    }
                    """,
            ])
        }
        stick(pictured, for: 13)
        let listed = await agentCall(second, "list_tabs"), left = await leaving.value
        let rows = (try? JSONSerialization.jsonObject(with: Data(listed.text.utf8))) as? [[String: Any]] ?? []
        let row = rows.first { $0["id"] as? String == pictured.id.uuidString }
        let title = row?["title"] as? String ?? "", address = row?["url"] as? String ?? "page"
        record(
            "agent stuck page: what a script returned is withheld once the page can't be checked for a filled password, and the tab counts as filled",
            left.failed && left.text.contains("isn't responding") && !left.text.contains("Fake-Read-1") && acted.isBare, "\(acted.isBare) \(left.text.prefix(90))")
        record(
            "agent stuck page: its title and path are hidden from the tab list, and it isn't marked as filled",
            title.contains("isn't responding") && !address.contains("page") && !pictured.isBare, "\(title) \(address)")
        _ = await holdCall(pictured, "return '';")
        let seen = await agentCall(second, "take_snapshot", ["tab": pictured.id.uuidString])
        record("agent stuck page: once it answers, agents read it again", !seen.failed && seen.text.contains("Press"), "\(seen.text.prefix(90))")
    }
}
#endif
