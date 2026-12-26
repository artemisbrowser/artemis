// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import JavaScriptCore
import SQLite3
import WebKit

extension SelfTest {
    /// the app keeps no answer to a rule write in its journal, as when the unload comes between the two
    static var dropsJournalAnswers = false

    /// rule writes an unload cuts short: unloaded, WebKit rolls them back, and the next background replays them
    static func testRulesJournal() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("selftest-rulesjournal-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        // two big static sets hold each compile, and the write transaction around it, open for seconds
        for set in 0..<2 {
            let rules = (1...30_000).map { id -> [String: Any] in
                ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||j\(set)r\(id).selftest.invalid^"]]
            }
            try? JSONSerialization.data(withJSONObject: rules).write(to: root.appendingPathComponent("rules\(set).json"))
        }
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Journal Probe", "version": "1.0",
            "permissions": ["declarativeNetRequest"], "background": ["service_worker": "background.js"],
            "declarative_net_request": ["rule_resources": (0..<2).map { ["id": "set\($0)", "enabled": true, "path": "rules\($0).json"] }],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        // the background never touches rules itself
        try? """
            chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "rulesjournal" });
            """.write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        guard let probe = try? await manager.installFromDisk(root) else { return record("rulesjournal: the probe installs", false) }
        defer { manager.remove(probe) }
        let context = probe.context(in: Profile.defaultID)
        let folder = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions/Default/\(probe.id)", isDirectory: true)
        let database = folder.appendingPathComponent("DeclarativeNetRequestRules.db").path
        let journal = folder.appendingPathComponent("ArtemisRulesJournal.json")
        let reports = { ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "rulesjournal" }.count }
        let failures = { ExtensionProxyBridge.shared.consoleLog.filter { $0.hasPrefix("[dnr] \(probe.id)") && $0.contains(" failed") } }
        let count = { (filter: String) in storedRules(of: probe, where: filter).filter { $0 != "unreadable" }.count }
        let locked = { () -> Bool in
            var db: OpaquePointer?
            defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil); sqlite3_close(db) }
            return sqlite3_open_v2(database, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
                && sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_BUSY
        }
        // an idle background is unloaded: woken first, so `js` always runs; nil while the probe is off
        let inBackground = { (js: String) async -> Any? in
            guard context.isLoaded else { return nil }
            await withCheckedContinuation { done in context.loadBackgroundContent { _ in done.resume() } }
            let helpers = """
                const dnr = chrome.declarativeNetRequest, ids = (from, to) => Array.from({ length: to - from + 1 }, (_, n) => from + n);
                const rule = (id) => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: "||journal" + id + ".selftest.invalid^" } });

                """
            return (try? await (context.value(forKey: "_backgroundWebView") as? WKWebView)?
                .callAsyncJavaScript(helpers + js, contentWorld: .page)) ?? nil
        }
        let writing = { ExtensionAPIBridge.shared.writesRules(context) && locked() }
        // the probe turned off once `js` has a write holding the database, the wait for it cut; true when the write
        // was caught, the probe unloaded, and the database then went a second without a write transaction
        let cut = { (js: String?, inside: () -> Bool) async -> Bool in
            if let js { _ = await inBackground(js) }
            var caught = false
            for _ in 0..<800 where !caught {
                caught = inside()
                if !caught { try? await Task.sleep(for: .milliseconds(25)) }
            }
            SelfTest.cutsRuleWait = true
            manager.setEnabled(probe, false, in: Profile.defaultID)
            await settle(.seconds(20)) { !context.isLoaded }
            SelfTest.cutsRuleWait = false
            var free = 0
            for _ in 0..<600 where free < 10 {
                try? await Task.sleep(for: .milliseconds(100))
                free = locked() ? 0 : free + 1
            }
            return caught && !context.isLoaded && free == 10
        }
        let on = { () async -> Bool in
            let started = reports()
            manager.setEnabled(probe, true, in: Profile.defaultID)
            await settle(.seconds(70)) { context.isLoaded && reports() > started }
            return context.isLoaded && reports() > started
        }

        guard await on() else { return record("rulesjournal: the probe turns on", false) }
        let before = failures().count
        let first = await cut("dnr.updateDynamicRules({ addRules: ids(1, 50).map(rule) }); return 1;", writing)
        let rolled = count("id < 1000")
        let started = await on()
        await settle(.seconds(40)) { count("id < 1000") == 50 && !writing() }
        record(
            "rulesjournal: a write cut short is rolled back, and the next background, which never touches rules, has it replayed",
            first && rolled == 0 && started && count("id < 1000") == 50 && failures().count == before,
            "caught and rolled back \(first), \(rolled) rows once free, started \(started), \(count("id < 1000")) after; refused: "
                + failures().dropFirst(before).suffix(2).joined(separator: " | "))

        let second = await cut("dnr.updateDynamicRules({ addRules: ids(51, 60).map(rule) }); return 1;", writing)
        manager.setEnabled(probe, true, in: Profile.defaultID)
        var replaying = false
        for _ in 0..<800 where !replaying {
            replaying = context.isLoaded && writing()
            if !replaying { try? await Task.sleep(for: .milliseconds(25)) }
        }
        var again = false
        if replaying { again = await cut(nil, writing) }
        let restarted = await on()
        await settle(.seconds(40)) { count("id < 1000") == 60 && !writing() }
        record(
            "rulesjournal: a replay cut short is replayed again",
            second && replaying && again && restarted && count("id < 1000") == 60,
            "first cut \(second), replay caught \(replaying) and cut \(again), started \(restarted), \(count("id < 1000")) after")

        let clashes = failures().count
        SelfTest.dropsJournalAnswers = true
        _ = await inBackground("""
            dnr.updateDynamicRules({ addRules: [rule(70)] });
            dnr.updateDynamicRules({ removeRuleIds: [70], addRules: [rule(71)] });
            return 1;
            """)
        await settle(.seconds(30)) { count("id = 71") == 1 && !writing() }
        let landed = count("id = 70") == 0 && count("id = 71") == 1
        let third = await cut("dnr.updateDynamicRules({ addRules: [rule(72)] }); return 1;", writing)
        SelfTest.dropsJournalAnswers = false
        manager.setEnabled(probe, true, in: Profile.defaultID)
        var rereplaying = false
        for _ in 0..<800 where !rereplaying {
            rereplaying = context.isLoaded && writing()
            if !rereplaying { try? await Task.sleep(for: .milliseconds(25)) }
        }
        var recut = false
        if rereplaying { recut = await cut(nil, writing) }
        let back = await on()
        await settle(.seconds(40)) { count("id = 72") == 1 && !writing() }
        record(
            "rulesjournal: a burst that landed unanswered and a later write cut short come back as asked, its replay cut short too, "
                + "no rule resurrected or refused",
            landed && third && rereplaying && recut && back && count("id = 70") == 0 && count("id = 71") == 1 && count("id = 72") == 1
                && failures().count == clashes,
            "burst landed \(landed), cut \(third), replay caught \(rereplaying) and cut \(recut), started \(back); "
                + "70: \(count("id = 70")), 71: \(count("id = 71")), 72: \(count("id = 72")); refused: "
                + failures().dropFirst(clashes).suffix(2).joined(separator: " | "))

        // a rulesets change cut short, its compile writing no rules row
        let fourth = await cut("dnr.updateEnabledRulesets({ disableRulesetIds: ['set1'] }); return 1;") {
            ExtensionAPIBridge.shared.writesRules(context)
        }
        let fourthOn = await on()
        try? await Task.sleep(for: .seconds(3))
        let enabled = await inBackground("return JSON.stringify(await dnr.getEnabledRulesets());") as? String ?? "no reply"
        record(
            "rulesjournal: a rulesets change cut short holds once back on",
            fourth && fourthOn && enabled == "[\"set0\"]",
            "cut \(fourth), started \(fourthOn), enabled \(enabled)")

        // a cut journal kept by an older version of the package
        manager.setEnabled(probe, false, in: Profile.defaultID)
        await settle(.seconds(20)) { !context.isLoaded }
        let older: [String: Any] = ["version": 1, "extension": probe.id, "package": "0.9", "entries": [
            "1.0.u": ["rulesets": true, "options": ["enableRulesetIds": ["set1"]]],
            "1.1.u": ["rulesets": false, "options": ["addRules": [
                ["id": 4343, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||u4343.selftest.invalid^"]],
            ]]],
        ]]
        try? JSONSerialization.data(withJSONObject: older).write(to: journal)
        let olderOn = await on()
        await settle(.seconds(30)) { count("id = 4343") == 1 && !fm.fileExists(atPath: journal.path) }
        try? await Task.sleep(for: .seconds(2))
        let updated = await inBackground("return JSON.stringify(await dnr.getEnabledRulesets());") as? String ?? "no reply"
        let added = count("id = 4343")
        _ = await inBackground("await dnr.updateDynamicRules({ removeRuleIds: [4343] }); return 1;")
        await settle(.seconds(20)) { count("id = 4343") == 0 && !writing() }
        record(
            "rulesjournal: a cut journal from before an update replays its rule calls but not its rulesets calls, which an update resets",
            olderOn && added == 1 && updated.hasPrefix("[") && !updated.contains("set1"),
            "started \(olderOn), 4343 added \(added), enabled \(updated)")

        let rows = count("id < 1000")
        let foreign: [String: Any] = ["version": 1, "extension": "someone-else", "entries": ["target": [] as [Any]]]
        let misshapen: [String: Any] = ["version": 1, "extension": probe.id,
            "entries": ["target": [] as [Any], "1.0.a": ["rulesets": false, "options": ["addRules": [:] as [String: Any]]]]]
        var dropped: [String] = []
        for content in [Data("{\"version\": 1, \"entries\": ".utf8)] + [foreign, misshapen].compactMap({ try? JSONSerialization.data(withJSONObject: $0) }) {
            manager.setEnabled(probe, false, in: Profile.defaultID)
            await settle(.seconds(20)) { !context.isLoaded }
            let reported = Diagnostics.recent.filter { $0.message.contains(probe.id) && $0.message.contains("journal") }.count
            try? content.write(to: journal)
            let started = await on()
            try? await Task.sleep(for: .seconds(3))
            let noted = Diagnostics.recent.filter { $0.message.contains(probe.id) && $0.message.contains("journal") }.count > reported
            dropped.append("started \(started), file left \(fm.fileExists(atPath: journal.path)), reported \(noted), \(count("id < 1000")) rows")
        }
        try? fm.removeItem(at: journal)
        record(
            "rulesjournal: a journal file not whole, not this extension's or with a call of the wrong shape is deleted, reported and never replayed",
            dropped.count == 3 && dropped.allSatisfy { $0.hasPrefix("started true, file left false, reported true, \(rows) rows") } && rows > 0,
            "\(rows) rows before; truncated, another extension's, wrong shape: " + dropped.joined(separator: "; "))

        // a page's write while a cut journal waits, before a quit and after it
        let bridge = ExtensionAPIBridge.shared
        bridge.forgetRulesJournal(of: probe.id)
        let noop: [String: Any] = ["1.0.r": ["rulesets": true, "options": [:] as [String: Any]] as [String: Any]]
        try? JSONSerialization.data(withJSONObject: ["version": 1, "extension": probe.id, "entries": noop] as [String: Any]).write(to: journal)
        let waits = bridge.restoreRulesJournal(context, in: Profile.defaultID, from: journal)
        let pageRule: [String: Any] = ["id": 78, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||p78.selftest.invalid^"]]
        let pageCall: [String: Any] = ["rulesets": false, "options": ["removeRuleIds": [77], "addRules": [pageRule]] as [String: Any]]
        _ = await bridge.handle(["artemisCompat": "rules.journal", "page": true, "put": ["1.0.p": pageCall]], for: context)
        manager.keepRulesJournals()
        bridge.forgetRulesJournal(of: probe.id)
        let reread = bridge.restoreRulesJournal(context, in: Profile.defaultID, from: journal)
        let later = await bridge.handle(["artemisCompat": "rules.journal", "start": true], for: context)?["later"] as? [Int]
        bridge.forgetRulesJournal(of: probe.id)
        try? fm.removeItem(at: journal)
        record(
            "rulesjournal: the rules a page writes while a cut journal waits are named to its replay, after a quit too",
            waits && reread && Set(later ?? []) == [77, 78],
            "cut \(waits), read back \(reread), named \(later?.sorted().description ?? "none")")

        let quitting = failures().count
        _ = await inBackground("dnr.updateDynamicRules({ addRules: ids(80, 879).map(rule) }); return 1;")
        var flying = false
        for _ in 0..<4000 where !flying {
            flying = writing()
            if !flying { try? await Task.sleep(for: .milliseconds(5)) }
        }
        manager.keepRulesJournals()
        let saved = (try? Data(contentsOf: journal)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let entries = saved?["entries"] as? [String: Any] ?? [:]
        let target = (entries["target"] as? [[String: Any]])?.compactMap { $0["id"] as? Int }
        let asked = entries.values.contains {
            ((($0 as? [String: Any])?["options"] as? [String: Any])?["addRules"] as? [[String: Any]])?.contains { $0["id"] as? Int == 80 } == true
        }
        await settle(.seconds(30)) { count("id BETWEEN 80 AND 879") == 800 && !writing() }
        // a relaunch: only the file is left
        ExtensionAPIBridge.shared.forgetRulesJournal(of: probe.id)
        manager.setEnabled(probe, false, in: Profile.defaultID)
        await settle(.seconds(20)) { !context.isLoaded }
        let relaunched = await on()
        await settle(.seconds(30)) { !fm.fileExists(atPath: journal.path) && !writing() }
        let left = fm.fileExists(atPath: journal.path)
        record(
            "rulesjournal: a quit during a rule write leaves its journal on disk, and the next launch replays it with nothing doubled",
            flying && saved?["extension"] as? String == probe.id && target.map { !$0.contains(80) } == true && asked && relaunched
                && !left && count("id BETWEEN 80 AND 879") == 800 && count("id < 1000") == rows + 800 && failures().count == quitting,
            "caught \(flying), saved for \(saved?["extension"] as? String ?? "none"), target \(target.map { "\($0.count) rows, 80 in it \($0.contains(80))" } ?? "none"), "
                + "call kept \(asked); started \(relaunched), file left \(left), \(count("id < 1000")) rows, \(rows) before; refused: "
                + failures().dropFirst(quitting).suffix(2).joined(separator: " | "))

        // a module background runs its whole top level before any microtask; its first write, held, is told stored
        let modular = fm.temporaryDirectory.appendingPathComponent("selftest-rulesjournal-module-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: modular) }
        try? fm.createDirectory(at: modular, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Journal Module Probe", "version": "1.0", "permissions": ["declarativeNetRequest"],
            "background": ["service_worker": "background.js", "type": "module"],
        ] as [String: Any]).write(to: modular.appendingPathComponent("manifest.json"))
        try? """
            chrome.declarativeNetRequest.updateDynamicRules({ addRules: [{ id: 4242, priority: 1, action: { type: "block" }, condition: { urlFilter: "||module4242.selftest.invalid^" } }] });
            """.write(to: modular.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        guard let module = try? await manager.installFromDisk(modular) else { return record("rulesjournal: the module probe installs", false) }
        defer { manager.remove(module) }
        let worker = module.context(in: Profile.defaultID)
        manager.setEnabled(module, true, in: Profile.defaultID)
        var holding = false
        for step in 0..<4000 where !holding {
            if step % 200 == 0 { worker.loadBackgroundContent { _ in } }
            holding = ExtensionAPIBridge.shared.writesRules(worker)
            if !holding { try? await Task.sleep(for: .milliseconds(5)) }
        }
        try? await Task.sleep(for: .milliseconds(100))
        manager.keepRulesJournals()
        let kept = (try? Data(contentsOf: folder.deletingLastPathComponent().appendingPathComponent("\(module.id)/ArtemisRulesJournal.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let calls = (kept?["entries"] as? [String: Any] ?? [:]).values.compactMap { ($0 as? [String: Any])?["options"] as? [String: Any] }
        let topLevel = calls.contains { ($0["addRules"] as? [[String: Any]])?.contains { $0["id"] as? Int == 4242 } == true }
        record(
            "rulesjournal: a module background's top-level write, held, is in the journal a quit keeps",
            holding && topLevel,
            "held \(holding), journal \(kept == nil ? "none" : "\(calls.count) calls"), top-level call kept \(topLevel)")

        let deadRoot = root.appendingPathComponent("dead", isDirectory: true)
        try? fm.createDirectory(at: deadRoot, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Journal Dead Probe", "version": "1.0", "permissions": ["declarativeNetRequest"],
            "background": ["service_worker": "gone.js"],
        ] as [String: Any]).write(to: deadRoot.appendingPathComponent("manifest.json"))
        try? "<html><head></head><body></body></html>".write(to: deadRoot.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let dead = try? await manager.installFromDisk(deadRoot) else { return record("rulesjournal: the dead probe installs", false) }
        defer { manager.remove(dead) }
        let deadContext = dead.context(in: Profile.defaultID)
        let deadJournal = folder.deletingLastPathComponent().appendingPathComponent("\(dead.id)/ArtemisRulesJournal.json")
        try? fm.createDirectory(at: deadJournal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "version": 1, "extension": deadContext.uniqueIdentifier,
            "entries": ["target": [["id": 77, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||dead77.selftest.invalid^"]]]],
        ] as [String: Any]).write(to: deadJournal)
        manager.setEnabled(dead, true, in: Profile.defaultID)
        await settle(.seconds(20)) { deadContext.isLoaded }
        final class Load: @unchecked Sendable { var failed: Bool? }
        let load = Load()
        deadContext.loadBackgroundContent { load.failed = $0 != nil }
        await settle(.seconds(10)) { load.failed != nil }
        var waited = "no page"
        if let tabs = manager.tabManager {
            let url = deadContext.baseURL.appendingPathComponent("page.html")
            let page = tabs.newTab(url: url, configuration: deadContext.webViewConfiguration, select: true)
            page.load(url)
            for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            let timed = """
                if (globalThis.__artemisCompatReady !== true) return "no shim";
                const began = performance.now();
                await Promise.race([chrome.declarativeNetRequest.getDynamicRules(), new Promise((done) => setTimeout(done, 90000))]);
                return String(Math.round(performance.now() - began));
                """
            waited = (try? await page.webView.callAsyncJavaScript(timed, contentWorld: .page)) as? String ?? "no reply"
            tabs.close(page)
        }
        let stale = fm.fileExists(atPath: deadJournal.path)
        // WebKit never answering is kept for a later start; a failed load is dropped
        record(
            "rulesjournal: a cut journal whose background does not load holds a page's rule call no longer than the 10 s wake",
            load.failed != false && Int(waited).map { $0 < 15_000 } == true && (load.failed == nil || !stale),
            "background failed \(load.failed.map(String.init) ?? "unanswered after 10 s"), page call waited \(waited) ms, journal left \(stale)")

        // the background shim alone: rule 2's call was cut after it landed, the cut lost rule 4, and a page then removed
        // rule 3 and wrote rule 9
        let replay = JSContext()!
        replay.evaluateScript("""
            const r = (id, tag) => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: "||" + tag + id + ".example^" } });
            globalThis.store = [r(1, "a"), r(2, "b"), r(9, "page")];
            const entries = { target: [r(1, "a"), r(3, "c"), r(4, "d")], "100.0.x": { rulesets: false, options: { addRules: [r(2, "b")] } } };
            globalThis.sent = [];
            globalThis.chrome = { runtime: {
                sendNativeMessage: (id, m) => {
                  sent.push(m.artemisCompat + (m.start ? ".start" : m.replayed ? ".replayed" : ""));
                  return Promise.resolve(m.artemisCompat === "rules.journal" && m.start ? { entries, later: [3, 9] } : { ok: true });
                },
                getManifest: () => ({ manifest_version: 3, permissions: ["declarativeNetRequest"] }) },
              declarativeNetRequest: {
                getEnabledRulesets: () => Promise.resolve([]), getSessionRules: () => Promise.resolve([]),
                getDynamicRules: () => Promise.resolve(JSON.parse(JSON.stringify(store))),
                updateDynamicRules: (o) => {
                  store = store.filter((x) => !(o.removeRuleIds || []).includes(x.id)).concat(o.addRules || []);
                  return Promise.resolve();
                },
                updateSessionRules: () => Promise.resolve(), updateEnabledRulesets: () => Promise.resolve() } };
            globalThis.setTimeout = (fn) => Promise.resolve().then(fn);
            globalThis.clearTimeout = () => {};
            globalThis.importScripts = () => {};
            """)
        replay.evaluateScript(ExtensionCompat.compatJS.replacingOccurrences(of: "const holdRules = false,", with: "const holdRules = true,"))
        let replayed = replay.evaluateScript("""
            store.sort((a, b) => a.id - b.id).map((x) => x.id + ":" + x.condition.urlFilter).join(" ") + " | " + sent.filter((s) => s.startsWith("rules.journal")).join(",")
            """).toString() ?? ""
        record(
            "rulesjournal: a replay puts the store back as the target held it, but for the rules a page wrote after the cut",
            replayed == "1:||a1.example^ 2:||b2.example^ 4:||d4.example^ 9:||page9.example^ | rules.journal.start,rules.journal.replayed",
            replayed)
    }
}
#endif
