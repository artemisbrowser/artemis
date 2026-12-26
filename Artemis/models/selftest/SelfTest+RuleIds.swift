// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SQLite3
import WebKit

extension SelfTest {
    /// own rule ids past those the shim numbers its pieces under, and rules an earlier shim stored, read after an upgrade
    static func testRuleIds() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        guard let tabs = manager.tabManager else { return record("dnrids: a main window", false) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-dnrids-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Rule Ids", "version": "1.0",
            "background": ["service_worker": "bg.js"], "permissions": ["declarativeNetRequest"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? #"chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "dnrids" });"#
            .write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)

        guard let ext = try? await manager.installFromDisk(root) else { return record("dnrids: the probe installs", false) }
        defer { manager.remove(ext) }
        let starts = { ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "dnrids" }.count }
        manager.setEnabled(ext, true)
        for _ in 0..<100 where starts() < 1 { try? await Task.sleep(for: .milliseconds(100)) }
        guard starts() == 1, let context = ext.contexts[Profile.defaultID] else {
            return record("dnrids: the probe's background starts", false)
        }
        // `js` run in a page of the extension, beside `dnr`, `rule` and `read`: ids, then rules held under 1e9 as JSON
        let ask = { (js: String) async -> String in
            let url = context.baseURL.appendingPathComponent("page.html")
            let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
            defer { tabs.close(page) }
            page.load(url)
            for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            return (try? await page.webView.callAsyncJavaScript(#"""
                const dnr = chrome.declarativeNetRequest;
                const rule = (id, condition) => ({ id, priority: 1, action: { type: "block" },
                  condition: condition || { urlFilter: "||r" + id + ".selftest.example^" } });
                const read = async () => {
                  const rules = (await dnr.getDynamicRules()).sort((a, b) => a.id - b.id);
                  return rules.map((r) => r.id).join(",") + " " + JSON.stringify(rules.filter((r) => r.id < 1e9));
                };
                """# + js, contentWorld: .page)) as? String ?? "no reply"
        }
        guard await ask("return String(globalThis.__artemisCompatReady === true);") == "true" else {
            return record("dnrids: the probe page runs the shim", false)
        }
        let rows = { storedRules(of: ext) }
        let keyed = { rows().filter { $0.contains("artemisOwnId") }.count }

        let far = #"""
            const far = [rule(5), rule(700000000, { urlFilter: "||far.selftest.example^", excludedRequestDomains: ["ex.selftest.example"] }),
              rule(1200000000), rule(1200000001, { regexFilter: "^https?://(a|b)\\.far\\.selftest\\.example/" }),
              rule(1600000000), rule(2000000005)];
            """#
        let farIds = "5,700000000,1200000000,1200000001,1600000000,2000000005"
        let added = await ask(far + "await dnr.updateDynamicRules({ addRules: far }); return read();")
        let addedRows = rows().count, addedKeyed = keyed()
        let top = storedRules(of: ext, where: "id >= 2100000000")
        let again = await ask("await dnr.updateDynamicRules({ addRules: [rule(1200000000)] }); return read();")
        let againRows = rows().count
        let cleared = await ask(#"""
            await dnr.updateDynamicRules({ removeRuleIds: (await dnr.getDynamicRules()).map((r) => r.id) });
            return read();
            """#)
        let clearedRows = rows().count
        let readded = await ask(far + "await dnr.updateDynamicRules({ addRules: far }); return read();")
        let readdedRows = rows().count
        let session = await ask(#"""
            await dnr.updateSessionRules({ addRules: [rule(1200000000)] });
            const held = (await dnr.getSessionRules()).map((r) => r.id).join(",");
            await dnr.updateSessionRules({ removeRuleIds: [1200000000] });
            return held + " then " + (await dnr.getSessionRules()).length;
            """#)
        let starting = { (read: String) in read.split(separator: " ").first.map(String.init) ?? "" }
        let farHeld: [Bool] = [
            starting(added) == farIds, addedRows == 7, addedKeyed == 6, top.count == 1, top.first?.contains("ex.selftest.example") == true,
            starting(again) == farIds, againRows == 7, cleared == " []", clearedRows == 0,
            starting(readded) == farIds, readdedRows == 7, session == "1200000000 then 0",
        ]
        record("dnrids: own rule ids from 1e9 read back, remove and re-add whole, a split part each", farHeld.allSatisfy { $0 },
            "added \(starting(added)), \(addedRows) stored, \(addedKeyed) keyed, \(top.count) above all; added again "
                + "\(starting(again)), \(againRows) stored; cleared '\(cleared)', \(clearedRows) stored; readded "
                + "\(starting(readded)), \(readdedRows) stored; session \(session)")
        _ = await ask("await dnr.updateDynamicRules({ removeRuleIds: [\(farIds)] }); return '';")

        // rules held as shim 87 and before numbered them, own ids past 1e9 as those shims held them (as is), and a split
        // part of rule 1 WebKit kept without its first
        let earlier = #"""
            const earlier = [rule(5), rule(6, { regexFilter: "^https?://(a|b|c)\\.up\\.selftest\\.example/" }),
              rule(7, { urlFilter: "||up.selftest.example^", excludedRequestDomains: ["ex.selftest.example"] }),
              rule(8, { regexFilter: "^https?://(x|y)\\.up\\.selftest\\.example/", excludedRequestDomains: ["ex.selftest.example"] })];
            """#
        let before = await ask(earlier + "await dnr.updateDynamicRules({ addRules: earlier }); return read();")
        let numbered = rows()
        let parsed = { (rows: [String]) in
            rows.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }
        let numbering = parsed(numbered).compactMap { $0["id"] as? Int }
        let excluding = #","excludedRequestDomains":["ex.selftest.example"]"#
        let asIs = [1_200_000_000: "", 1_200_000_016: excluding, 1_300_000_001: "", 1_500_000_016: "", 1_500_000_017: excluding,
                    1_600_000_000: "", 2_000_000_005: ""]
        let orphan = #"(1000000017, '{"id":1000000017,"priority":1,"action":{"type":"block"},"#
            + #""condition":{"regexFilter":"^https?://b[.]one[.]selftest[.]example/"}}')"#
        manager.setEnabled(ext, false, in: Profile.defaultID)
        for _ in 0..<300 where context.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        var db: OpaquePointer?
        let planted = !context.isLoaded && sqlite3_open_v2(rulesFile(of: ext), &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
            && sqlite3_busy_timeout(db, 5000) == SQLITE_OK
            && sqlite3_exec(db, "INSERT INTO dynamic_rules (id, rule) VALUES " + asIs.map { row -> String in
                #"(\#(row.key), '{"id":\#(row.key),"priority":1,"action":{"type":"block"},"#
                    + #""condition":{"urlFilter":"||r\#(row.key).selftest.example^"\#(row.value)}}')"#
            }.joined(separator: ",") + "," + orphan, nil, nil, nil) == SQLITE_OK
        sqlite3_close(db)
        let package = await ExtensionCompat.prepare(storedID: ext.id)?.appendingPathComponent("manifest.json")
        var stamped = package.flatMap { try? Data(contentsOf: $0) }
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        stamped[ExtensionCompat.markerKey] = 87
        if let package { try? JSONSerialization.data(withJSONObject: stamped).write(to: package) }
        let upgraded = package.map { ExtensionCompat.patchIfNeeded(packageRoot: $0.deletingLastPathComponent()) } ?? false
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<100 where starts() < 2 { try? await Task.sleep(for: .milliseconds(100)) }
        let after = await ask("return read();")
        let afterRows = rows()
        let wrote = await ask("await dnr.updateDynamicRules({ addRules: [rule(9)] }); return read();")
        let wroteRows = rows()
        let gone = await ask(#"""
            await dnr.updateDynamicRules({ removeRuleIds: (await dnr.getDynamicRules()).map((r) => r.id).concat(1) });
            return read();
            """#)
        let goneRows = rows().count
        let wroteKeyed = wroteRows.filter { $0.contains("artemisOwnId") }.count
        let held = parsed(wroteRows).map {
            ($0["id"] as? Int ?? 0, ($0["condition"] as? [String: Any])?["excludedRequestDomains"] != nil)
        }
        let excludingLast = (held.filter { !$0.1 }.map(\.0).max() ?? 0) < (held.filter { $0.1 }.map(\.0).min() ?? .max)
        let own = { (read: String) in read.split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" }
        let upgradeHeld: [Bool] = [
            numbering == [5, 6, 1_000_000_097, 1_000_000_098, 1_500_000_112, 1_500_000_128, 1_500_000_129], planted, upgraded,
            starts() == 2, own(after) == own(before), Set(numbered).isSubset(of: afterRows), afterRows.count == 15,
            starting(after) == "5,6,7,8,1200000000,1200000016,1300000001,1500000016,1500000017,1600000000,2000000005",
            starting(wrote) == "5,6,7,8,9,1200000000,1200000016,1300000001,1500000016,1500000017,1600000000,2000000005",
            Set(numbered).isSubset(of: wroteRows), wroteRows.count == 16, wroteKeyed == 7, excludingLast, gone == " []", goneRows == 0,
        ]
        record("dnrids: rules an earlier shim stored read the same after an upgrade, its own ids from 1e9 too, and move "
            + "to keyed rows whole on the next write, those excluding domains still after the rest", upgradeHeld.allSatisfy { $0 },
            "numbered \(numbering), planted \(planted), upgraded \(upgraded), \(starts()) starts; read \(starting(after)), "
                + "own \(own(after) == own(before) ? "same" : own(after)), \(afterRows.count) stored; after a write \(starting(wrote)), "
                + "\(wroteRows.count) stored, \(wroteKeyed) keyed, excluding last \(excludingLast); cleared '\(gone)', \(goneRows) stored")

        // redirects as stored for a WebKit that runs one priority in id order: the one excluding a site last
        manager.setEnabled(ext, false, in: Profile.defaultID)
        for _ in 0..<300 where context.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        db = nil
        let redirects = [20: "", 1_500_000_336: excluding]
        let replanted = !context.isLoaded && sqlite3_open_v2(rulesFile(of: ext), &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
            && sqlite3_busy_timeout(db, 5000) == SQLITE_OK
            && sqlite3_exec(db, "INSERT INTO dynamic_rules (id, rule) VALUES " + redirects.map { row -> String in
                #"(\#(row.key), '{"id":\#(row.key),"priority":1,"action":{"type":"redirect","redirect":{"url":"https://example.com/"}},"#
                    + #""condition":{"urlFilter":"||r\#(row.key).selftest.example^"\#(row.value)}}')"#
            }.joined(separator: ","), nil, nil, nil) == SQLITE_OK
        sqlite3_close(db)
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let expected = ExtensionCompat.laterRedirectsFirst ? [21, 1_500_000_320] : [20, 1_500_000_336]
        let storedIDs = { parsed(rows()).compactMap { $0["id"] as? Int }.sorted() }
        for _ in 0..<300 where starts() < 3 || storedIDs() != expected { try? await Task.sleep(for: .milliseconds(100)) }
        let moved = storedIDs(), movedRead = await ask("return read();")
        record("dnrids: redirects stored before a macOS update are held in the order this WebKit runs them, with no write by their extension",
            replanted && moved == expected && starting(movedRead) == "20,21",
            "planted \(replanted), stored \(moved), read \(starting(movedRead)), later first \(ExtensionCompat.laterRedirectsFirst)")
    }
}
#endif
