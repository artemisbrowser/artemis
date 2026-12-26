// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// session rules written from an extension page and its background at once, a writer that took its turn
    /// and went away, one that keeps it, and a context gone before it asks
    static func testRuleWriters() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        guard let tabs = manager.tabManager else { return record("dnrwriters: a main window", false) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-dnrwriters-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Rule Writers", "version": "1.0",
            "background": ["service_worker": "bg.js"], "permissions": ["declarativeNetRequest"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        let rule = #"""
            const dnr = chrome.declarativeNetRequest;
            const rule = (id) => ({ id, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||writers" + id + ".selftest.example^" } });
            """#
        try? (rule + #"""
            chrome.runtime.onMessage.addListener((message, sender, reply) => {
              (async () => {
                for (const id of message.ids) {
                  await dnr.updateSessionRules(message.add ? { addRules: [rule(id)] } : { removeRuleIds: [id] });
                }
                reply("done");
              })();
              return true;
            });
            chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "dnrwriters" });
            """#).write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)

        guard let ext = try? await manager.installFromDisk(root) else { return record("dnrwriters: the probe installs", false) }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true)
        let ready = { ExtensionProxyBridge.shared.probeReports.contains { $0["where"] as? String == "dnrwriters" } }
        for _ in 0..<100 where !ready() { try? await Task.sleep(for: .milliseconds(100)) }
        guard ready(), let context = ext.contexts[Profile.defaultID] else {
            return record("dnrwriters: the probe's background starts", false)
        }
        let url = context.baseURL.appendingPathComponent("page.html")
        let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
        defer { tabs.close(page) }
        page.load(url)
        for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        let run = { (js: String) async -> String in
            (try? await page.webView.callAsyncJavaScript(rule + js, contentWorld: .page)) as? String ?? "no reply"
        }
        guard await run("return String(globalThis.__artemisCompatReady === true);") == "true" else {
            return record("dnrwriters: the probe page runs the shim", false)
        }
        let ids = #"const ids = async () => (await dnr.getSessionRules()).map((r) => r.id).sort((a, b) => a - b).join(",");"#

        let write = { (add: Bool) async -> String in
            await run(ids + """
                const mine = Array.from({ length: 20 }, (_, n) => 100 + n);
                const background = chrome.runtime.sendMessage({ ids: mine.map((id) => id + 100), add: \(add) });
                for (const id of mine) await dnr.updateSessionRules(\(add) ? { addRules: [rule(id)] } : { removeRuleIds: [id] });
                await background;
                return ids();
                """)
        }
        // read from the database: a row a lost remove leaves stays in force while the shim reads it as gone
        let rows = { storedRules(of: ext, where: "id >= 2000000000").count }
        let added = await write(true), addedRows = rows()
        let removed = await write(false), removedRows = rows()
        let all = ((100..<120).map(String.init) + (200..<220).map(String.init)).joined(separator: ",")
        record("dnrwriters: session rules a page and the background write at once all land, and all their removes stick",
            added == all && addedRows == 40 && removed.isEmpty && removedRows == 0,
            "read \(added), \(addedRows) stored; after the removes read \(removed), \(removedRows) stored")

        // a turn taken and never given back, as by a page closed mid-write
        _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "rules.lock"], for: context)
        let waited = await run(ids + #"""
            const start = Date.now();
            await dnr.updateSessionRules({ addRules: [rule(301), rule(302), rule(303)] });
            return JSON.stringify([Date.now() - start, await ids()]);
            """#)
        let parts = (try? JSONSerialization.jsonObject(with: Data(waited.utf8))) as? [Any]
        let millis = parts?.first as? Int ?? -1
        let stored = rows()
        record("dnrwriters: a writer whose turn was never given back waits out the 30 s drop, no longer, and lands whole",
            (25_000...33_000).contains(millis) && parts?.last as? String == "301,302,303" && stored == 3, "\(waited), \(stored) stored")

        let bridge = ExtensionAPIBridge.shared
        let kept = await bridge.handle(["artemisCompat": "rules.lock"], for: context)?["turn"] as? Int ?? -1
        let keeper = Task { @MainActor in
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(10))
                _ = await bridge.handle(["artemisCompat": "rules.keep", "turn": kept], for: context)
            }
            _ = await bridge.handle(["artemisCompat": "rules.unlock", "turn": kept], for: context)
        }
        // the next writer's write is counted while it waits for the turn, past 30 s
        let waiting = Task { @MainActor in
            try? await Task.sleep(for: .seconds(35))
            return bridge.writesRules(context)
        }
        let next = await run(ids + #"""
            const start = Date.now();
            await dnr.updateSessionRules({ addRules: [rule(304)] });
            return JSON.stringify([Date.now() - start, await ids()]);
            """#)
        await keeper.value
        let counted35 = await waiting.value
        let nextParts = (try? JSONSerialization.jsonObject(with: Data(next.utf8))) as? [Any]
        let nextStored = rows()
        record("dnrwriters: a writer that keeps its turn past 30 s keeps it, and the next writer lands whole once it is given back",
            (38_000...46_000).contains(nextParts?.first as? Int ?? -1) && nextParts?.last as? String == "301,302,303,304"
                && nextStored == 4 && counted35, "\(next), \(nextStored) stored, counted at 35 s \(counted35)")

        manager.setEnabled(ext, false)
        for _ in 0..<100 where context.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let late = await bridge.handle(["artemisCompat": "rules.lock"], for: context)
        record("dnrwriters: a context unloaded before it asks for a turn is given none",
            !context.isLoaded && late?["turn"] == nil, "\(String(describing: late))")

        // a removed instance's late messages reach the bridge under the id a new install of it shares
        manager.setEnabled(ext, true)
        for _ in 0..<100 where !context.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let gone = WKWebExtensionContext(for: ext.webExtension)
        gone.uniqueIdentifier = context.uniqueIdentifier
        let say = { (to: WKWebExtensionContext, type: String, body: [String: Any]) async -> [String: Any]? in
            await bridge.handle(body.merging(["artemisCompat": type]) { $1 }, for: to)
        }
        _ = await say(gone, "rules.writing", ["add": 1])
        _ = await say(gone, "sessionRules.live", ["add": [901]])
        let live = await say(context, "sessionRules.live", [:])?["live"] as? [Int] ?? []
        record("dnrwriters: a gone instance's late write and session rule ids leave a running one of the same id alone",
            context.isLoaded && !bridge.writesRules(context) && !live.contains(901),
            "writing \(bridge.writesRules(context)), live \(live)")
        for add in [Int.max, Int.max, -1, -1, -1, -1] { _ = await say(context, "rules.writing", ["add": add]) }
        let stray = bridge.writesRules(context)
        _ = await say(context, "rules.writing", ["add": 1])
        let counted = bridge.writesRules(context)
        _ = await say(context, "rules.writing", ["add": -1])
        record("dnrwriters: the write count moves one step per message and never below none, so a stray end leaves the next write counted",
            !stray && counted, "after the stray ends \(stray), then \(counted)")

        // a page gone between its write's start and end leaves a count no writer speaks for, whatever other pages say
        let speak = { (writer: String, add: Int) async in _ = await say(context, "rules.writing", ["add": add, "writer": writer]) }
        await speak("kept", 1)
        await speak("gone", 1)
        let fresh = bridge.writesRules(context)
        for _ in 0..<3 {
            try? await Task.sleep(for: .seconds(10))
            await speak("kept", 0)
            await speak("other", 1)
            await speak("other", -1)
        }
        try? await Task.sleep(for: .seconds(5))
        let alive = bridge.writesRules(context)
        await speak("kept", -1)
        let lapsed = bridge.writesRules(context)
        await speak("next", 1)
        await speak("gone", -1)
        let resumed = bridge.writesRules(context)
        await speak("next", -1)
        let after = bridge.writesRules(context)
        record("dnrwriters: a page that keeps speaking for its write stays counted past 30 s, one gone 30 s lapses while others write, and its late end leaves the next write counted",
            fresh && alive && !lapsed && resumed && !after, "\(fresh) \(alive) \(lapsed) \(resumed) \(after)")

        // the bridge reads a message once the main actor is free, so an unload and load of the one context in that
        // turn comes between: the old instance's messages then reach the new one
        guard let controller = context.webExtensionController else { return record("dnrwriters: the probe has a controller", false) }
        var replied = 0
        for body: [String: Any] in [["artemisCompat": "rules.writing", "add": 1], ["artemisCompat": "sessionRules.live", "add": [902]]] {
            manager.webExtensionController(
                controller, sendMessage: body, toApplicationWithIdentifier: ExtensionCompat.nativeAppID, for: context
            ) { _, _ in replied += 1 }
        }
        bridge.tearDown(context)
        for _ in 0..<100 where replied < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        let reloaded = await say(context, "sessionRules.live", [:])?["live"] as? [Int] ?? []
        record("dnrwriters: what an instance sent before an unload and load in one main-actor turn leaves the next instance alone",
            replied == 2 && context.isLoaded && !bridge.writesRules(context) && !reloaded.contains(902),
            "replied \(replied), writing \(bridge.writesRules(context)), live \(reloaded)")
    }
}
#endif
