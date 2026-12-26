// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// a turn-off unloads at once, as a rule write slower than its wait leaves it
    static var cutsRuleWait = false

    /// bytes this process has written
    private static func written() -> UInt64 {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return usage.ri_logical_writes
    }

    /// once rule lists stop compiling: under 1 MB written in 2 s, for at most a minute
    private static func quiet() async {
        var last = written()
        for _ in 0..<30 {
            try? await Task.sleep(for: .seconds(2))
            let now = written()
            if now - last < 1_000_000 { return }
            last = now
        }
    }

    /// `ext`'s rules database in the default profile's WebKit store
    static func rulesFile(of ext: InstalledExtension) -> String {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions/Default/\(ext.id)/DeclarativeNetRequestRules.db").path
    }

    /// `ext`'s dynamic rules in the default profile's WebKit store, as stored, in id order
    static func storedRules(of ext: InstalledExtension, where filter: String = "1") -> [String] {
        var db: OpaquePointer?, statement: OpaquePointer?, rows: [String] = []
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(rulesFile(of: ext), &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, sqlite3_prepare_v2(db,
            "SELECT CAST(rule AS TEXT) FROM dynamic_rules WHERE \(filter) ORDER BY id", -1, &statement, nil) == SQLITE_OK
        else { return ["unreadable"] }
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }

    /// what `js` returns in `page`, or "no reply" once 20 s pass without an answer
    private static func answer(_ js: String, in page: WKWebView) async -> String {
        let bounded = "return await Promise.race([(async () => {\n\(js)\n})(), new Promise((done) => setTimeout(() => done(\"no reply\"), 20000))]);"
        return (try? await page.callAsyncJavaScript(bounded, contentWorld: .page)) as? String ?? "no reply"
    }

    /// relaunches recompile no rule list once installed: uBlock Origin Lite's first at most once, and none
    /// for an extension that rewrites its dynamic rules at startup beside a session rule, Surfshark's way
    static func testDiskWrites() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let folder = { (ext: InstalledExtension) in FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions/Default/\(ext.id)") }
        // each compile replaces the list file, so its inode changes once per compile; the window
        // spans the shim's purge 20 s after load and ends once writes go quiet, by 40 s
        let relaunch = { (ext: InstalledExtension) async -> (megabytes: UInt64, compiles: Int) in
            let list = folder(ext).appendingPathComponent("DeclarativeNetRequestContentRuleList.data").path
            let inode = { (try? FileManager.default.attributesOfItem(atPath: list))?[.systemFileNumber] as? Int }
            let before = written()
            var seen = [inode()]
            manager.setEnabled(ext, false, in: Profile.defaultID)
            try? await Task.sleep(for: .seconds(2))
            manager.setEnabled(ext, true, in: Profile.defaultID)
            var mark = written()
            for step in 1...800 {
                try? await Task.sleep(for: .milliseconds(50))
                if let now = inode(), now != seen.last { seen.append(now) }
                guard step % 40 == 0 else { continue }
                let now = written()
                if step >= 420, now - mark < 1_000_000 { break }
                mark = now
            }
            return ((written() - before) / 1_000_000, seen.count - 1)
        }
        // a write transaction open on the rules database: a WebKit update in flight past its first delete
        let locked = { (ext: InstalledExtension) -> Bool in
            var db: OpaquePointer?
            defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil); sqlite3_close(db) }
            let path = folder(ext).appendingPathComponent("DeclarativeNetRequestRules.db").path
            return sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
                && sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_BUSY
        }
        // the rules held at ids from 2e9
        let held = { (ext: InstalledExtension) in storedRules(of: ext, where: "id >= 2000000000") }
        let refused = { (ext: InstalledExtension) in
            ExtensionProxyBridge.shared.consoleLog.contains { $0.hasPrefix("[dnr] \(ext.id)") && $0.contains(" failed") }
        }

        let key = "blockerProfilesV1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        await manager.preinstallBlocker()
        if let blocker = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }) {
            // the strict-block session rules arrive with uBlock's first ruleset sync
            for _ in 0..<600 where !ExtensionProxyBridge.shared.consoleLog.contains(where: {
                $0.contains(blocker.id) && $0.contains("rules whose regexFilter would match")
            }) { try? await Task.sleep(for: .milliseconds(100)) }
            await quiet()
            // answers `js` run in uBlock's dashboard
            let ask = { (ext: InstalledExtension, js: String) async -> String in
                guard let tabs = manager.tabManager, let context = ext.contexts[Profile.defaultID] else { return "no dashboard" }
                let page = tabs.newTab(url: context.baseURL.appendingPathComponent("dashboard.html"),
                    configuration: context.pageConfiguration)
                defer { tabs.close(page) }
                for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return await answer(js, in: page.webView)
            }
            let state = { (ext: InstalledExtension) in await ask(ext, """
                const dnr = chrome.declarativeNetRequest;
                return JSON.stringify([(await dnr.getEnabledRulesets()).join(","), (await chrome.permissions.getAll()).origins.join(","),
                    (await dnr.getSessionRules()).length, (await dnr.getDynamicRules()).length]);
                """) }
            // the session rules reach WebKit's store seconds after the writes go quiet; a relaunch before then drops them
            for _ in 0..<300 where held(blocker).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            await quiet()
            let installed = held(blocker).count, before = await state(blocker)
            let first = await relaunch(blocker)
            let after = await state(blocker)
            let second = await relaunch(blocker)
            let settled = held(blocker).count
            let detail = "\(installed) held at install, \(settled) after; \(before) then \(after); relaunches "
                + [first, second].map { "\($0.compiles) compiles \($0.megabytes) MB" }.joined(separator: ", ")
            record("diskwrites: uBlock Origin Lite's first relaunch after install keeps every rule and compiles at most once",
                installed > 0 && before == after && first.compiles <= 1, detail)
            record("diskwrites: a relaunch of uBlock Origin Lite keeps its rules, recompiles none and writes under 20 MB",
                second.compiles == 0 && second.megabytes < 20 && settled > 0
                    && !refused(blocker), detail + (refused(blocker) ? ", an update refused" : ""))
            // a site set to no filtering adds a second session rule, set apart from the strict-block ones
            let modes = await ask(blocker, """
                return JSON.stringify(await chrome.runtime.sendMessage({ what: "setFilteringModeDetails",
                    modes: { none: ["example.com"], basic: [], optimal: ["all-urls"], complete: [] } }));
                """)
            await quiet()
            let set = held(blocker).count
            let run = await relaunch(blocker)
            record("diskwrites: with a site left unfiltered, a relaunch of uBlock Origin Lite recompiles none",
                set == settled + 1 && run.compiles == 0 && held(blocker).count == set,
                "\(modes); \(set) held, \(held(blocker).count) after; \(run.compiles) compiles \(run.megabytes) MB")
            manager.remove(blocker)

            // turned off just after a fresh install's first rule sync, mid-write, and on again once it has stopped
            let syncs = { ExtensionProxyBridge.shared.consoleLog.filter { $0.contains("rules whose regexFilter would match") }.count }
            for delay in [500, 1500] {
                let synced = syncs()
                UserDefaults.standard.removeObject(forKey: key)
                await manager.preinstallBlocker()
                guard let fresh = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }),
                    let context = fresh.contexts[Profile.defaultID]
                else { record("diskwrites: uBlock Origin Lite installs again", false); break }
                for _ in 0..<600 where syncs() == synced { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(delay))
                let early = held(fresh).count
                manager.setEnabled(fresh, false, in: Profile.defaultID)
                await settle(.seconds(70)) { !context.isLoaded }
                let stopped = !context.isLoaded
                manager.setEnabled(fresh, true, in: Profile.defaultID)
                for _ in 0..<600 where held(fresh).count < installed { try? await Task.sleep(for: .milliseconds(100)) }
                await quiet()
                try? await Task.sleep(for: .seconds(25))
                let kept = await state(fresh), stored = held(fresh).count
                record("diskwrites: uBlock Origin Lite turned off \(delay) ms after its first rule sync has all its rules once back on",
                    early < installed && stopped && kept == before && stored == installed && !refused(fresh),
                    "\(early) held when turned off, stopped \(stopped), \(stored) after; \(kept), settled install \(before)"
                        + (refused(fresh) ? ", an update refused" : ""))
                manager.remove(fresh)
            }

            // the turn-off's wait cut to nothing, as a write slower than the cap leaves it: unloaded mid-write
            let starts = { (ext: InstalledExtension) in
                ext.contexts[Profile.defaultID].map { ExtensionLab.shimStarts[$0.uniqueIdentifier] ?? 0 } ?? -1
            }
            let reinstall = { () async -> InstalledExtension? in
                let synced = syncs()
                UserDefaults.standard.removeObject(forKey: key)
                await manager.preinstallBlocker()
                guard let fresh = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }) else { return nil }
                for _ in 0..<600 where syncs() == synced { try? await Task.sleep(for: .milliseconds(100)) }
                return fresh
            }
            if let fresh = await reinstall(), let context = fresh.contexts[Profile.defaultID] {
                var writing = false
                for _ in 0..<600 where !writing {
                    writing = ExtensionAPIBridge.shared.writesRules(context) && locked(fresh)
                    if !writing { try? await Task.sleep(for: .milliseconds(50)) }
                }
                let early = held(fresh).count
                SelfTest.cutsRuleWait = true
                manager.setEnabled(fresh, false, in: Profile.defaultID)
                await settle(.seconds(40)) { !context.isLoaded }
                let cut = !context.isLoaded
                SelfTest.cutsRuleWait = false
                // the cut write resolves while the context stays unloaded: WebKit rolls it back whole
                var free = 0
                for _ in 0..<600 where free < 10 {
                    try? await Task.sleep(for: .milliseconds(100))
                    free = locked(fresh) ? 0 : free + 1
                }
                let rolled = storedRules(of: fresh).count
                ExtensionLab.shimStarts = [:]
                manager.setEnabled(fresh, true, in: Profile.defaultID)
                for _ in 0..<600 where held(fresh).count < installed { try? await Task.sleep(for: .milliseconds(100)) }
                await quiet()
                try? await Task.sleep(for: .seconds(25))
                let ran = starts(fresh), stored = held(fresh).count
                let back = await state(fresh)
                _ = await relaunch(fresh)
                let reloaded = await state(fresh), reloadedHeld = held(fresh).count
                manager.remove(fresh)
                ExtensionLab.shimStarts = [:]
                let again = await reinstall()
                var (againRan, againStored, againState) = (-1, -1, "not installed")
                if let again {
                    await quiet()
                    try? await Task.sleep(for: .seconds(25))
                    (againRan, againStored) = (starts(again), held(again).count)
                    againState = await state(again)
                }
                record("diskwrites: uBlock Origin Lite turned off mid-write, the wait cut short and the write rolled back, has its rules on again and reinstalled",
                    writing && early < installed && cut && free == 10 && rolled == 0 && ran > 0 && stored == installed && back == before && reloaded == before
                        && againRan > 0 && againStored == installed && againState == before,
                    "\(early) held and a write holding the database \(writing) when turned off, unloaded \(cut), \(rolled) rows once free; back on: shim ran \(ran), "
                        + "\(stored) held, \(back); reloaded: \(reloadedHeld) held, \(reloaded); reinstalled: shim ran \(againRan), \(againStored) held, \(againState); "
                        + "settled install \(installed) held, \(before); refused: "
                        + ExtensionProxyBridge.shared.consoleLog.filter { $0.contains(" failed") }.suffix(3).joined(separator: " | "))
                if let again { manager.remove(again) }
            } else { record("diskwrites: uBlock Origin Lite installs again", false) }
        } else { record("diskwrites: uBlock Origin Lite installs", false) }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("selftest-rewrite-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Rewrite Probe", "version": "1.0",
            "permissions": ["declarativeNetRequest"], "background": ["service_worker": "background.js"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        // Surfshark's startup: a fresh-session sentinel rule, and each id range replaced by what getDynamicRules returns;
        // a second session rule set only at install is gone after a relaunch
        try? """
            const dnr = chrome.declarativeNetRequest, high = 1e7;
            const ids = async (keep) => (await dnr.getDynamicRules()).filter((rule) => keep(rule.id)).map((rule) => rule.id);
            const rule = (id, type, host, priority) => ({ id, priority, action: { type },
              condition: { urlFilter: "||" + host + ".invalid^", resourceTypes: ["main_frame", "sub_frame"] } });
            (async () => {
              const seen = (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
              let fresh = false;
              await Promise.all([
                dnr.getSessionRules({ ruleIds: [1] }).then((rules) => (fresh = !rules.some((rule) => rule.id === 1))
                  && dnr.updateSessionRules({ addRules: [{ id: 1, action: { type: "block" }, condition: { initiatorDomains: ["."] } }]
                    .concat(seen ? [] : [rule(2, "block", "once", 1)]) })),
                ids((id) => id < high).then((old) => dnr.updateDynamicRules({ removeRuleIds: old,
                  addRules: Array.from({ length: 20 }, (_, n) => rule(n + 1, "block", "fix" + n, 1)) })),
                ids((id) => id >= high).then((old) => dnr.updateDynamicRules({ removeRuleIds: old,
                  addRules: Array.from({ length: 10 }, (_, n) => rule(high + n, "allowAllRequests", "allow" + n, 2e6)) })),
              ]);
              const after = (await dnr.getDynamicRules()).map((rule) => rule.id).sort((a, b) => a - b).join(",");
              const session = (await dnr.getSessionRules()).map((rule) => rule.id).join(",");
              chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "rewrite",
                seen, fresh, after, session });
            })();
            """.write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>"
            .write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let probe = try? await manager.installFromDisk(root) else { return record("diskwrites: the rewrite probe installs", false) }
        defer { manager.remove(probe) }
        manager.setEnabled(probe, true, in: Profile.defaultID)
        let reports = { ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "rewrite" } }
        for _ in 0..<100 where reports().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        await quiet()
        let installed = held(probe)
        let runs = [await relaunch(probe), await relaunch(probe)]
        // the purge of a session row not set since load runs 20 s after the background starts
        for _ in 0..<600 where held(probe).count > 1 { try? await Task.sleep(for: .milliseconds(100)) }
        let expected = (Array(1...20) + (0..<10).map { 10_000_000 + $0 }).map(String.init).joined(separator: ",")
        let all = reports()
        let clean = all.count == 3 && all.allSatisfy { report in
            report["after"] as? String == expected
                && ((report["seen"] as? String) ?? "").split(separator: ",").allSatisfy { (Int($0) ?? .max) < 1_000_000_000 }
        }
        let sessions = all.map { $0["session"] as? String ?? "" }, now = held(probe)
        record("diskwrites: an extension rewriting its dynamic rules at startup never sees or removes its held session rule",
            clean && sessions == ["1,2", "1", "1"] && all.allSatisfy { $0["fresh"] as? Bool == true } && installed.count == 2
                && now.count == 1 && now[0].contains(#""id":2000000001"#) && now[0].contains(#""artemisSessionId":1"#)
                && !refused(probe),
            "held \(installed) then \(now); "
                + all.map { "\($0["seen"] ?? "") to \($0["after"] ?? ""), session \($0["session"] ?? ""), fresh \($0["fresh"] ?? "")" }
                    .joined(separator: " | "))
        record("diskwrites: its relaunches recompile at most its own small list, twice and under 5 MB",
            runs.allSatisfy { $0.compiles <= 2 && $0.megabytes < 5 }, runs.map { "\($0.compiles) compiles \($0.megabytes) MB" }.joined(separator: ", "))

        // `meanwhile` runs once the page has begun `js`
        let ask = { (js: String, meanwhile: () async -> Void) async -> String in
            guard let tabs = manager.tabManager, let context = probe.contexts[Profile.defaultID] else { return "no page" }
            let url = context.baseURL.appendingPathComponent("page.html")
            let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
            defer { tabs.close(page) }
            page.load(url)
            for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            let reply = Task { await answer(js, in: page.webView) }
            await meanwhile()
            return await reply.value
        }
        let add = #"""
            const dnr = chrome.declarativeNetRequest;
            await dnr.updateDynamicRules({ addRules: [{ id: 30, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||locked.invalid^", resourceTypes: ["main_frame"] } }] });
            return (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
            """#
        // a write while another connection holds the write lock past the shim's 2 s of retries: WebKit waits
        // on no busy lock, so the write is refused whole
        let has30 = { (read: String) in read.split(separator: ",").contains("30") }
        let stored = storedRules(of: probe)
        var lock: OpaquePointer?
        let holding = sqlite3_open_v2(folder(probe).appendingPathComponent("DeclarativeNetRequestRules.db").path, &lock,
            SQLITE_OPEN_READWRITE, nil) == SQLITE_OK && sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK
        let whileHeld = await ask(add, {}), heldStored = storedRules(of: probe), told = refused(probe)
        sqlite3_exec(lock, "ROLLBACK", nil, nil, nil)
        sqlite3_close(lock)
        manager.setEnabled(probe, false, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(2))
        manager.setEnabled(probe, true, in: Profile.defaultID)
        for _ in 0..<100 where reports().count < 4 { try? await Task.sleep(for: .milliseconds(100)) }
        await quiet()
        let reloaded = storedRules(of: probe), landed = await ask(add, {}), after = storedRules(of: probe)
        record("diskwrites: a rule write while another connection holds the rules database past the shim's 2 s of retries is refused whole and told; reloaded, the store reads as before and the next write lands",
            holding && !has30(whileHeld) && told && heldStored == stored && reloaded == stored && has30(landed)
                && after.count == stored.count + 1 && after.contains { $0.contains("locked.invalid") },
            "held \(holding), told \(told); read \(whileHeld), then \(landed); stored \(stored.count), \(heldStored.count) "
                + "while held, \(reloaded.count) reloaded, \(after.count) after")

        // a write the lock refused leaves WebKit's store open on it, and what lands after is lost when it closes;
        // the shim rewrites the store whole, which WebKit answers by closing it. read on our own connection once
        // unloaded, the write after the refused one guards that. `commits` nil holds no lock; `told` counts refusals
        let failures = { ExtensionProxyBridge.shared.consoleLog.filter { $0.hasPrefix("[dnr] \(probe.id)") && $0.contains(" failed") }.count }
        let rewriting = { (js: String, commits: Bool?) async -> (holding: Bool, read: String, waited: Bool, told: Int, kept: [String]) in
            guard let context = probe.contexts[Profile.defaultID] else { return (false, "no context", false, 0, []) }
            var lock: OpaquePointer?
            let failed = failures()
            let holding = commits != nil && sqlite3_open_v2(folder(probe).appendingPathComponent("DeclarativeNetRequestRules.db").path, &lock,
                SQLITE_OPEN_READWRITE, nil) == SQLITE_OK && sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK
            var waited = false
            let read = await ask(js) {
                guard let commits else { return }
                try? await Task.sleep(for: .milliseconds(500))
                waited = ExtensionAPIBridge.shared.writesRules(context)
                // a commit, however empty, leaves WebKit's open store reading from before it
                sqlite3_exec(lock, commits ? "INSERT INTO dynamic_rules VALUES (-1, x'00'); DELETE FROM dynamic_rules WHERE id = -1; COMMIT"
                    : "ROLLBACK", nil, nil, nil)
                sqlite3_close(lock)
                lock = nil
            }
            sqlite3_close(lock)
            let told = failures() - failed
            manager.setEnabled(probe, false, in: Profile.defaultID)
            await settle(.seconds(40)) { !context.isLoaded }
            try? await Task.sleep(for: .seconds(2))
            let kept = storedRules(of: probe), started = reports().count
            manager.setEnabled(probe, true, in: Profile.defaultID)
            for _ in 0..<100 where reports().count == started { try? await Task.sleep(for: .milliseconds(100)) }
            await quiet()
            return (holding, read, waited, told, kept)
        }
        let cured = await rewriting(#"""
            const dnr = chrome.declarativeNetRequest, start = Date.now();
            const rule = (id) => ({ id, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||stuck" + id + ".invalid^", resourceTypes: ["main_frame"] } });
            let waited = -1;
            const first = dnr.updateDynamicRules({ addRules: [rule(31)] }).then(() => { waited = Date.now() - start; });
            await new Promise((next) => setTimeout(next, 2500));
            await dnr.updateDynamicRules({ addRules: [rule(32)] });
            await first;
            return waited + " ms, then " + (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
            """#, false)
        let has = { (id: Int) in cured.kept.contains { $0.contains("stuck\(id).invalid") } }
        record("diskwrites: a write the lock refused lands once it frees, and the write after it is stored once unloaded, read on our own connection; guards WebKit closing its rules store when a write empties it",
            cured.holding && cured.waited && has(31) && has(32),
            "held \(cured.holding), waited \(cured.waited), told \(cured.told); first resolved after \(cured.read); "
                + "\(cured.kept.count) stored once unloaded, 31 \(has(31)), 32 \(has(32))")

        let parsed = { (rows: [String]) in Set(rows.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary }) }
        let pinnedPrior = storedRules(of: probe)
        let pinned = await rewriting(#"""
            const dnr = chrome.declarativeNetRequest, start = Date.now();
            const rule = (id) => ({ id, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||pinned" + id + ".invalid^", resourceTypes: ["main_frame"] } });
            await dnr.updateDynamicRules({ addRules: [rule(34)] });
            const first = Date.now() - start;
            await dnr.updateDynamicRules({ addRules: [rule(35)] });
            const ids = (await dnr.getDynamicRules()).map((rule) => rule.id);
            return [first, Date.now() - start - first, ids.includes(34) || ids.includes(35)].join(",");
            """#, true)
        let timed = pinned.read.split(separator: ",").map(String.init)
        record("diskwrites: a write refused while another connection commits is told refused within the shim's 2 s, the write after it at once, neither reading as stored; unloaded, the store is as before",
            pinned.holding && pinned.told > 0 && timed.count == 3 && (Int(timed[0]) ?? .max) < 3000 && (Int(timed[1]) ?? .max) < 1000
                && timed[2] == "false" && parsed(pinned.kept) == parsed(pinnedPrior),
            "held \(pinned.holding), told \(pinned.told); first, second ms and read stored: \(pinned.read); "
                + "\(pinnedPrior.count) stored before, \(pinned.kept.count) once unloaded")

        // one rule per request domain past WebKit's 150,000 fails its compile after the rewrite's delete has landed
        let prior = storedRules(of: probe)
        let bombed = await rewriting(#"""
            const dnr = chrome.declarativeNetRequest;
            const requestDomains = Array.from({ length: 150001 }, (_, n) => "d" + n + ".invalid");
            await dnr.updateDynamicRules({ addRules: [{ id: 33, priority: 1, action: { type: "block" },
              condition: { requestDomains, resourceTypes: ["image"] } }] });
            return (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
            """#, false)
        record("diskwrites: a rewrite of a refused store that WebKit cannot compile puts back exactly the rules stored before it, and tells the write refused",
            bombed.holding && !prior.isEmpty && parsed(bombed.kept) == parsed(prior) && bombed.told > 0,
            "held \(bombed.holding), waited \(bombed.waited), told \(bombed.told); read \(bombed.read); \(prior.count) stored before, "
                + "\(bombed.kept.count) once unloaded, same \(parsed(bombed.kept) == parsed(prior))")

        // a rule replaced under its own id fails the same compile on a store nobody holds; WebKit rolls back to the
        // old rule, reports the write landed and leaves its store open on it
        let unreplaced = storedRules(of: probe)
        let replaced = await rewriting(#"""
            const dnr = chrome.declarativeNetRequest;
            const requestDomains = Array.from({ length: 150001 }, (_, n) => "d" + n + ".invalid");
            await dnr.updateDynamicRules({ removeRuleIds: [1], addRules: [{ id: 1, priority: 1, action: { type: "block" },
              condition: { requestDomains, resourceTypes: ["image"] } }] });
            await dnr.updateDynamicRules({ addRules: [{ id: 36, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||replaced36.invalid^", resourceTypes: ["main_frame"] } }] });
            return (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
            """#, nil)
        let added = replaced.kept.filter { $0.contains("replaced36.invalid") }
        record("diskwrites: a rule replaced under its own id that WebKit cannot compile is told refused, and the write after it is stored once unloaded with the old rule kept",
            parsed(unreplaced).contains { $0["id"] as? Int == 1 } && replaced.told == 1 && added.count == 1
                && parsed(replaced.kept.filter { !added.contains($0) }) == parsed(unreplaced),
            "told \(replaced.told); read \(replaced.read); \(unreplaced.count) stored before, \(replaced.kept.count) once unloaded, "
                + "36 \(added.count), rest same \(parsed(replaced.kept.filter { !added.contains($0) }) == parsed(unreplaced))")

        // emptied, the store is left open and reading empty by an add that fails its compile; a cure whose every
        // rule WebKit's validator refuses writes nothing, so the store is still open for the write after it
        let emptied = await rewriting(#"""
            const dnr = chrome.declarativeNetRequest;
            const rule = (id, type, condition) => ({ id, priority: 1, action: { type },
              condition: condition || { urlFilter: "||emptied" + id + ".invalid^", resourceTypes: ["main_frame"] } });
            const own = (await dnr.getDynamicRules()).map((rule) => rule.id);
            await Promise.all([dnr.updateDynamicRules({ removeRuleIds: own }), dnr.updateSessionRules({ removeRuleIds: [1, 2] })]);
            const requestDomains = Array.from({ length: 150001 }, (_, n) => "d" + n + ".invalid");
            await dnr.updateDynamicRules({ addRules: [rule(37, "block", { requestDomains, resourceTypes: ["image"] })] });
            await dnr.updateDynamicRules({ addRules: [rule(38, "nonsense")] });
            await dnr.updateDynamicRules({ addRules: [rule(39, "block")] });
            return (await dnr.getDynamicRules()).map((rule) => rule.id).join(",");
            """#, nil)
        let has39 = emptied.kept.contains { $0.contains("emptied39.invalid") }
        record("diskwrites: on an emptied store left open by a write WebKit cannot compile, a write whose every rule WebKit refuses leaves the store to the cure, and the write after it is stored once unloaded",
            has39 && emptied.kept.count == 1, "told \(emptied.told); read \(emptied.read); \(emptied.kept.count) stored once unloaded, 39 \(has39)")
    }

    /// uBlock Origin Lite in three profiles: each store compiles its list at install; windows, spaces, pages,
    /// reloads of the unchanged extension, an unchanged update and an idle spell compile at most once a store
    static func testDNRProfiles() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        guard let tabs = manager.tabManager else { return record("dnrprofiles: a main window", false) }
        let home = tabs.currentSpace
        let made = ["A", "B"].map { tabs.createProfile(name: "SelfTest DNR \($0)", icon: "person") }
        let spaces = [home] + made.map {
            tabs.createSpace(name: $0.name, icon: "circle", appearance: home.appearance, profileID: $0.id)
        }
        tabs.selectSpace(home)
        let key = "blockerProfilesV1"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let blocker = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }) { manager.remove(blocker) }
            tabs.selectSpace(home)
            for space in spaces.dropFirst() { tabs.deleteSpace(space) }
            for profile in made { tabs.deleteProfile(profile) }
            UserDefaults.standard.set(previous, forKey: key)
        }
        await manager.preinstallBlocker()
        guard let installed = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }) else {
            return record("dnrprofiles: uBlock Origin Lite installs", false)
        }
        let stores = [Profile.defaultID] + made.map(\.id)
        let root = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions")
        let names = stores.map { $0 == Profile.defaultID ? "default" : $0.uuidString.lowercased() }
        // a compile replaces the list file with a new inode
        final class Tally { var stamps: [String] = [], compiles: [Int] = [] }
        let tally = Tally()
        tally.stamps = stores.map { _ in "" }
        tally.compiles = stores.map { _ in 0 }
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                let dirs = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
                for (n, name) in names.enumerated() {
                    guard let dir = dirs.first(where: { $0.lowercased() == name }) else { continue }
                    let path = root.appendingPathComponent("\(dir)/\(installed.id)/DeclarativeNetRequestContentRuleList.data").path
                    guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
                    let stamp = "\(a[.systemFileNumber] ?? 0)"
                    if stamp != tally.stamps[n] { tally.stamps[n] = stamp; tally.compiles[n] += 1 }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { watch.cancel() }
        // past the shim's purge 20 s after a context starts, then until under 1 MB is written in 2 s
        let settled = { () async in
            try? await Task.sleep(for: .seconds(25))
            await quiet()
        }
        let measure = { (work: () async -> Void) async -> (counts: [Int], megabytes: UInt64) in
            let before = tally.compiles, bytes = written()
            await work()
            await settled()
            return (zip(tally.compiles, before).map { $0 - $1 }, (written() - bytes) / 1_000_000)
        }
        let say = { (run: (counts: [Int], megabytes: UInt64)) in "compiles \(run.counts) a store, \(run.megabytes) MB" }
        let blocker = { manager.installed.first { $0.id == ExtensionManager.blockerID } ?? installed }

        let install = await measure { await settled() }
        record("dnrprofiles: each of three profiles' stores compiles uBlock Origin Lite's list at install",
            install.counts.allSatisfy { $0 >= 1 }, say(install))
        let windows = await measure {
            var opened: [TabManager] = []
            for space in spaces { if let window = await Scripting.openWindow(incognito: false, on: space.id) { opened.append(window) } }
            try? await Task.sleep(for: .seconds(3))
            for window in opened { BrowserWindows.shared.window(of: window)?.close() }
        }
        record("dnrprofiles: a window opened on each profile's space compiles nothing", windows.counts.allSatisfy { $0 == 0 }, say(windows))
        let switching = await measure {
            for _ in 0..<3 {
                for space in spaces { tabs.selectSpace(space); try? await Task.sleep(for: .seconds(1)) }
            }
        }
        record("dnrprofiles: switching spaces and profiles compiles nothing", switching.counts.allSatisfy { $0 == 0 }, say(switching))
        let pages = await measure {
            for space in spaces {
                for site in ["https://example.com/", "https://en.wikipedia.org/wiki/Web_browser"] {
                    let tab = tabs.newTab(url: URL(string: site), select: false, in: space)
                    await tab.settle()
                    tabs.close(tab)
                }
            }
        }
        record("dnrprofiles: pages loaded in each profile compile nothing", pages.counts.allSatisfy { $0 == 0 }, say(pages))
        let reloads = await measure {
            for profile in stores {
                for _ in 0..<3 {
                    manager.setEnabled(blocker(), false, in: profile)
                    try? await Task.sleep(for: .seconds(2))
                    manager.setEnabled(blocker(), true, in: profile)
                    try? await Task.sleep(for: .seconds(4))
                }
            }
        }
        record("dnrprofiles: three loads of the unchanged extension in each profile compile at most once a store",
            reloads.counts.allSatisfy { $0 <= 1 }, say(reloads))
        // answers `js` run in uBlock's dashboard, in the default profile
        let ask = { (js: String) async -> String in
            guard let context = blocker().contexts[Profile.defaultID] else { return "no dashboard" }
            let page = tabs.newTab(url: context.baseURL.appendingPathComponent("dashboard.html"),
                configuration: context.pageConfiguration, select: false, in: home)
            defer { tabs.close(page) }
            for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return await answer(js, in: page.webView)
        }
        let unfiltered = """
            return JSON.stringify(await chrome.runtime.sendMessage({ what: "setFilteringModeDetails",
                modes: { none: ["example.org"], basic: [], optimal: ["all-urls"], complete: [] } }));
            """
        let change = await measure { _ = await ask(unfiltered) }
        let again = await measure { _ = await ask(unfiltered) }
        record("dnrprofiles: uBlock's own rule change compiles its profile's store only, and once",
            change.counts[0] <= 1 && change.counts.dropFirst().allSatisfy { $0 == 0 } && again.counts.allSatisfy { $0 == 0 },
            "changed: " + say(change) + "; same again: " + say(again))
        // writes from the dashboard on ids uBlock leaves alone; a turn's writes go to WebKit as one
        let prelude = """
            const dnr = chrome.declarativeNetRequest;
            const rule = (id, host) => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: "||" + host + "^" } });

            """
        let read = """

            return JSON.stringify([(await dnr.getDynamicRules({ ruleIds: [999000001] })).map((r) => r.condition.urlFilter),
                (await dnr.getSessionRules({ ruleIds: [999000002] })).length]);
            """
        _ = await ask(prelude + #"await dnr.updateDynamicRules({ addRules: [rule(999000001, "first.selftest.invalid")] }); return "";"#)
        await settled()
        var shown = ""
        let burst = await measure { shown = await ask(prelude + """
            await Promise.all([dnr.updateDynamicRules({ removeRuleIds: [999000001] }),
                dnr.updateDynamicRules({ addRules: [rule(999000001, "second.selftest.invalid")] }),
                dnr.updateSessionRules({ addRules: [rule(999000002, "session.selftest.invalid")] })]);
            """ + read) }
        record("dnrprofiles: a remove, an add of the same id and a session rule in one turn compile once and end with the add",
            burst.counts == [1, 0, 0] && shown == #"[["||second.selftest.invalid^"],1]"#, shown + "; " + say(burst))
        let noop = await measure { _ = await ask(prelude + """
            await Promise.all([dnr.updateDynamicRules({}), dnr.updateSessionRules({})]);
            const d = await dnr.getDynamicRules({ ruleIds: [999000001] }), s = await dnr.getSessionRules({ ruleIds: [999000002] });
            await Promise.all([dnr.updateDynamicRules({ removeRuleIds: [999000001], addRules: d }),
                dnr.updateSessionRules({ removeRuleIds: [999000002], addRules: s })]);
            return "";
            """) }
        record("dnrprofiles: writes that leave the rules as they are compile nothing", noop.counts.allSatisfy { $0 == 0 }, say(noop))
        let told = {
            ExtensionProxyBridge.shared.consoleLog.filter {
                $0.hasPrefix("[dnr] \(installed.id)") && ($0.contains("updateDynamicRules failed") || $0.contains("updateDynamicRules dropped"))
            }.count
        }
        let toldBefore = told()
        let refused = await measure { shown = await ask(prelude + """
            await Promise.all([dnr.updateDynamicRules({ addRules: [rule(999000001, "third.selftest.invalid")] }),
                dnr.updateSessionRules({ removeRuleIds: [999000002] }), dnr.updateDynamicRules({ removeRuleIds: [999000001] })]);
            """ + read) }
        record("dnrprofiles: an add of an id still held fails alone and changes nothing, and the turn's later remove of it lands",
            told() - toldBefore == 1 && shown == "[[],0]" && refused.counts == [1, 0, 0],
            "\(told() - toldBefore) told; " + shown + "; " + say(refused))
        _ = await ask(prelude + #"await dnr.updateDynamicRules({ removeRuleIds: [999000001] }); return "";"#)
        await settled()
        let toldUnheld = told()
        let unheld = await measure { _ = await ask(prelude + #"""
            await dnr.updateDynamicRules({ addRules: [{ id: 999000003, priority: 1, action: { type: "block" },
                condition: { regexFilter: "^https?://(.+?\\.)?(a|b)+\\.selftest\\.invalid/" } }] });
            return "";
            """#) }
        record("dnrprofiles: a write whose only rule WebKit refuses is dropped and compiles nothing",
            told() - toldUnheld == 1 && unheld.counts.allSatisfy { $0 == 0 }, "\(told() - toldUnheld) told; " + say(unheld))
        let reenabled = await measure { shown = await ask(prelude + """
            const on = await dnr.getEnabledRulesets();
            await dnr.updateEnabledRulesets({ enableRulesetIds: on, disableRulesetIds: on });
            const after = await dnr.getEnabledRulesets();
            return String(on.length > 0 && after.length === on.length && on.every((id) => after.includes(id)));
            """) }
        record("dnrprofiles: disabling and enabling the enabled rulesets in one call keeps them and compiles nothing",
            reenabled.counts.allSatisfy { $0 == 0 } && shown == "true", shown + "; " + say(reenabled))
        // a whole rewrite empties a store, so WebKit deletes its database and opens a new file
        let databases = { () -> [Int?] in
            let dirs = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            return names.map { name in
                dirs.first { $0.lowercased() == name }.flatMap { dir in
                    let path = root.appendingPathComponent("\(dir)/\(installed.id)/DeclarativeNetRequestRules.db").path
                    return (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? Int
                }
            }
        }
        // uBlock's own passes rewrite dynamic ids under 5,000,000 and from 8,000,000; ids under 31,250,000 can be spelt out
        let mine = "[6000100, 6000101, 6000102, 6000103]"
        let asked = prelude + #"""
            const plain = rule(6000101, "plain.selftest.invalid"), session = rule(6000104, "session.selftest.invalid");
            const bare = { id: 6000102, action: { type: "block" },
              condition: { resourceTypes: ["script", "image"], urlFilter: "||bare.selftest.invalid^" } };
            const spelt = { id: 6000103, priority: 1, action: { type: "block" },
              condition: { regexFilter: "^https://(a|b)\\.selftest\\.invalid/" } };

            """#
        shown = await ask(asked + """
            await dnr.updateDynamicRules({ addRules: [rule(6000100, "kept.selftest.invalid"), plain, bare, spelt] });
            await dnr.updateSessionRules({ addRules: [session] });
            return String((await dnr.getDynamicRules({ ruleIds: \(mine) })).length
              + (await dnr.getSessionRules({ ruleIds: [6000104] })).length);
            """)
        await settled()
        let files = databases()
        let plainAgain = await measure { _ = await ask(asked + """
            await dnr.updateDynamicRules({ removeRuleIds: [6000101, 6000102], addRules: [plain, bare] }); return "";
            """) }
        let speltAgain = await measure { _ = await ask(asked + #"await dnr.updateDynamicRules({ removeRuleIds: [6000103], addRules: [spelt] }); return "";"#) }
        let sessionAgain = await measure { _ = await ask(asked + #"""
            await dnr.updateSessionRules({ removeRuleIds: [6000104], addRules: [session] }); return "";
            """#) }
        let kept = files[0] != nil && databases() == files
        let repeats = [plainAgain, speltAgain, sessionAgain]
        record("dnrprofiles: rules re-added as the extension first asked them, plain, spelt out or as session rules, "
            + "send no write and never rewrite a store whole",
            shown == "5" && kept && repeats.allSatisfy { $0.counts.allSatisfy { $0 == 0 } },
            "\(shown) set; plain " + say(plainAgain) + "; spelt " + say(speltAgain) + "; session " + say(sessionAgain)
                + "; databases \(files) then \(databases())")
        _ = await ask(prelude + #"await dnr.updateSessionRules({ removeRuleIds: [6000104] }); return "";"#)
        await settled()
        // an update to the same package, the way an update held back while in use is retried
        let update = await measure {
            let copy = "selftest-dnr-\(UUID().uuidString)"
            try? FileManager.default.copyItem(
                at: ExtensionInstaller.storageRoot.appendingPathComponent(installed.id, isDirectory: true),
                to: ExtensionInstaller.storageRoot.appendingPathComponent(copy, isDirectory: true))
            try? ExtensionInstaller.stage(copy, for: installed.id)
            _ = await manager.update(blocker())
        }
        record("dnrprofiles: an update to the same package compiles at most once a store", update.counts.allSatisfy { $0 <= 1 }, say(update))
        // a newer version with one rule more in its first enabled ruleset
        let changed = await measure {
            let copy = ExtensionInstaller.storageRoot.appendingPathComponent("selftest-dnr-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.copyItem(
                at: ExtensionInstaller.storageRoot.appendingPathComponent(installed.id, isDirectory: true), to: copy)
            guard let root = ExtensionInstaller.manifestRoot(under: copy),
                case let manifestURL = root.appending(path: "manifest.json"),
                var manifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL))) as? [String: Any],
                let version = manifest["version"] as? String,
                let resources = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]],
                let path = resources.first(where: { $0["enabled"] as? Bool == true })?["path"] as? String,
                case let rulesURL = root.appending(path: String(path.trimmingPrefix("/"))),
                var rules = (try? JSONSerialization.jsonObject(with: Data(contentsOf: rulesURL))) as? [[String: Any]]
            else { return }
            rules.append(["id": (rules.compactMap { $0["id"] as? Int }.max() ?? 0) + 1, "priority": 1,
                "action": ["type": "block"], "condition": ["urlFilter": "||update.selftest.invalid^"]])
            manifest["version"] = version + ".1"
            try? JSONSerialization.data(withJSONObject: rules).write(to: rulesURL)
            try? JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
            try? ExtensionInstaller.stage(copy.lastPathComponent, for: installed.id)
            _ = await manager.update(blocker())
            await settled()
        }
        record("dnrprofiles: an update with changed rules compiles once a store, under 200 MB a store",
            changed.counts.allSatisfy { $0 == 1 } && changed.megabytes < 200 * UInt64(stores.count), say(changed))
        // a new version starts uBlock's pass over all its dynamic rules in every profile
        shown = await ask(#"return String((await chrome.declarativeNetRequest.getDynamicRules({ ruleIds: \#(mine) })).length);"#)
        record("dnrprofiles: uBlock's pass on a new version keeps others' rules and rewrites no store whole",
            shown == "4" && databases() == files, "\(shown) kept; databases \(files) then \(databases())")
        let idle = await measure { try? await Task.sleep(for: .seconds(180)) }
        record("dnrprofiles: three idle minutes compile nothing", idle.counts.allSatisfy { $0 == 0 }, say(idle))
        _ = await ask("await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: \(mine) }); return \"\";")
        await settled()
    }

    /// a VPN-shaped extension: two 30,000-rule static rulesets, and a background that sets its 114 dynamic
    /// rules to 5 and back on every load. What its writes in a load's first 5 s compile, and when they land
    static func testDNRHold() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("dnrhold: a main window", false) }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("selftest-dnrhold-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        for set in 0..<2 {
            let rules = (1...30_000).map { id -> [String: Any] in
                ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||s\(set)r\(id).selftest.invalid^"]]
            }
            try? JSONSerialization.data(withJSONObject: rules).write(to: root.appendingPathComponent("rules\(set).json"))
        }
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Hold Probe", "version": "1.0",
            "permissions": ["declarativeNetRequest", "storage"], "background": ["service_worker": "background.js"],
            "options_page": "options.html",
            "declarative_net_request": ["rule_resources": (0..<2).map { ["id": "set\($0)", "enabled": true, "path": "rules\($0).json"] }],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? "<!doctype html><html><head><title>Options</title></head><body></body></html>".write(
            to: root.appendingPathComponent("options.html"), atomically: true, encoding: .utf8)
        let helpers = """
            const dnr = chrome.declarativeNetRequest, ids = (count) => Array.from({ length: count }, (_, n) => n + 1);
            const rule = (id, host = "d" + id) => ({ id, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||" + host + ".selftest.invalid^" } });

            """
        // a VPN's wake, each write awaited: its rules under 900 set to 5, read, then to 114 and the stored `extra`
        try? (helpers + """
            (async () => {
              const { extra = 0 } = await chrome.storage.local.get("extra");
              await dnr.updateDynamicRules({ removeRuleIds: ids(200), addRules: ids(5).map((id) => rule(id)) });
              const between = (await dnr.getDynamicRules()).filter((r) => r.id < 900).length;
              await dnr.updateDynamicRules({ removeRuleIds: ids(5), addRules: ids(114 + extra).map((id) => rule(id)) });
              chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "dnrhold", between });
            })();
            """).write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        guard let probe = try? await manager.installFromDisk(root) else { return record("dnrhold: the probe installs", false) }
        defer { manager.remove(probe) }
        let context = probe.context(in: Profile.defaultID)
        let list = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions/Default/\(probe.id)/DeclarativeNetRequestContentRuleList.data").path
        // each compile replaces the list file with a new inode; `lands` holds each instant a held batch starts landing
        final class Compiles { var inode: Int?, at: [ContinuousClock.Instant] = [], landing = false, lands: [ContinuousClock.Instant] = [] }
        let compiles = Compiles()
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                let landing = ExtensionAPIBridge.shared.lands(context)
                if landing, !compiles.landing { compiles.lands.append(.now) }
                compiles.landing = landing
                if let inode = (try? FileManager.default.attributesOfItem(atPath: list))?[.systemFileNumber] as? Int,
                    inode != compiles.inode {
                    compiles.inode = inode
                    compiles.at.append(.now)
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { watch.cancel() }
        let reports = { ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "dnrhold" } }
        let clashes = { ExtensionProxyBridge.shared.consoleLog.filter { $0.hasPrefix("[dnr] \(probe.id)") && $0.contains("unique ID") }.count }
        // `js` run in the background: its answer, and the compiles seen until 150 ms after it
        let inBackground = { (js: String) async -> (answer: Any?, compiled: Int) in
            let before = compiles.at.count
            let answer = (try? await (context.value(forKey: "_backgroundWebView") as? WKWebView)?
                .callAsyncJavaScript(helpers + js, contentWorld: .page)) ?? nil
            try? await Task.sleep(for: .milliseconds(150))
            return (answer, compiles.at.count - before)
        }
        // off, then on until its wake reports: the instant it came on, the compiles before, and the report
        let relaunch = { () async -> (on: ContinuousClock.Instant, before: Int, report: [String: Any]) in
            let count = reports().count
            manager.setEnabled(probe, false, in: Profile.defaultID)
            await settle(.seconds(70)) { !context.isLoaded }
            let before = compiles.at.count, on = ContinuousClock.now
            manager.setEnabled(probe, true, in: Profile.defaultID)
            await settle(.seconds(60)) { reports().count > count }
            return (on, before, reports().last ?? [:])
        }
        let measure = { (work: () async -> Void) async -> (compiles: Int, megabytes: UInt64) in
            let (before, bytes) = (compiles.at.count, written())
            await work()
            try? await Task.sleep(for: .seconds(4))
            await quiet()
            return (compiles.at.count - before, (written() - bytes) / 1_000_000)
        }
        // ms from `since` to the first compile after it
        let compiledAfter = { (since: ContinuousClock.Instant) async -> Int in
            await settle(.seconds(15)) { compiles.at.contains { $0 > since } }
            return compiles.at.first { $0 > since }.map { Int(($0 - since) / .milliseconds(1)) } ?? -1
        }
        // `js` in the background, then until compiles stop: ms to its first compile
        let timed = { (js: String) async -> Int in
            let start = ContinuousClock.now
            _ = await inBackground(js)
            let took = await compiledAfter(start)
            try? await Task.sleep(for: .seconds(2))
            await quiet()
            return took
        }

        manager.setEnabled(probe, true, in: Profile.defaultID)
        await settle(.seconds(30)) { !reports().isEmpty }
        try? await Task.sleep(for: .seconds(4))
        await quiet()

        var pingPong = true, readsHeld = true, wakes: [String] = []
        for _ in 0..<2 {
            var woke: (on: ContinuousClock.Instant, before: Int, report: [String: Any]) = (.now, 0, [:])
            var early = 0
            let run = await measure {
                woke = await relaunch()
                try? await Task.sleep(for: .milliseconds(150))
                early = compiles.at.count - woke.before
            }
            let between = woke.report["between"] as? Int ?? -1
            pingPong = pingPong && run.compiles == 0
            readsHeld = readsHeld && between == 5 && early == 0
            wakes.append("\(run.compiles) compiles \(run.megabytes) MB, read \(between) with \(early) compiled by then")
        }
        record("dnrhold: a load that sets its 114 dynamic rules to 5 and back compiles nothing",
            pingPong, wakes.joined(separator: "; "))
        record("dnrhold: a read between a load's held writes answers them before anything compiles",
            readsHeld, wakes.joined(separator: "; "))

        _ = await inBackground(#"await chrome.storage.local.set({ extra: 1 });"#)
        let net = await measure { _ = await relaunch() }
        let heldRows = storedRules(of: probe)
        let reset = await timed("await dnr.updateDynamicRules({ removeRuleIds: [115] });")
        let replay = await measure { _ = await inBackground("""
            await dnr.updateDynamicRules({ removeRuleIds: ids(200), addRules: ids(5).map((id) => rule(id)) });
            await dnr.getDynamicRules();
            await dnr.updateDynamicRules({ removeRuleIds: ids(5), addRules: ids(115).map((id) => rule(id)) });
            """) }
        let unheldRows = storedRules(of: probe)
        record("dnrhold: a load that changes its rules compiles once and stores what the same writes store unheld",
            net.compiles == 1 && replay.compiles == 2 && heldRows.count == 115 && heldRows == unheldRows,
            "held \(net.compiles) compiles \(net.megabytes) MB, unheld \(replay.compiles) compiles \(replay.megabytes) MB, "
                + "\(heldRows.count) and \(unheldRows.count) rules, the same \(heldRows == unheldRows)")

        _ = await inBackground(#"await chrome.storage.local.set({ extra: 2 });"#)
        _ = await relaunch()
        let pending = ExtensionAPIBridge.shared.writesRules(context)
        manager.setEnabled(probe, false, in: Profile.defaultID)
        let turnedOff = ContinuousClock.now
        // the unload waits up to 60 s for a held write to land
        await settle(.seconds(70)) { !context.isLoaded }
        let offAfter = context.isLoaded ? -1 : Int((ContinuousClock.now - turnedOff) / .milliseconds(1))
        let kept = storedRules(of: probe).count
        _ = await measure { _ = await relaunch() }
        record("dnrhold: turned off while a load's writes are held, the extension keeps the rules it last set",
            pending && offAfter >= 0 && kept == 116, "writing when turned off \(pending), off after \(offAfter) ms, \(kept) rules stored once off")

        _ = await inBackground(#"await chrome.storage.local.set({ extra: 3 });"#)
        _ = await relaunch()
        let holding = ExtensionAPIBridge.shared.writesRules(context)
        manager.isMasterEnabled = false
        await settle(.seconds(70)) { !context.isLoaded }
        let switchedOff = !context.isLoaded, stayed = storedRules(of: probe).count
        let back = reports().count
        manager.isMasterEnabled = true
        await settle(.seconds(20)) { reports().count > back }
        _ = await measure { _ = await relaunch() }
        if holding {
            record("dnrhold: extensions switched off while a load's writes are held, the extension keeps the rules it last set",
                switchedOff && stayed == 117, "unloaded \(switchedOff), \(stayed) rules stored once off")
        } else {
            record("dnrhold: a load's writes are still held when extensions are switched off", false)
        }

        _ = await relaunch()
        // a held write, then the background's script busy for 35 s: none of its timers or pushes run until then
        let busy = await inBackground("""
            await dnr.updateDynamicRules({ addRules: [rule(904)] });
            setTimeout(() => { const end = Date.now() + 35000; while (Date.now() < end) {} }, 0);
            """)
        let starved = ExtensionAPIBridge.shared.writesRules(context)
        manager.setEnabled(probe, false, in: Profile.defaultID)
        await settle(.seconds(70)) { !context.isLoaded }
        let outlived = storedRules(of: probe, where: "id = 904").count
        _ = await measure { _ = await relaunch() }
        if busy.compiled == 0 && starved {
            record("dnrhold: turned off while a held write's background is too busy to land it for 35 s, the extension keeps it",
                outlived == 1, "kept \(outlived == 1)")
        } else {
            record("dnrhold: a write in a load's first 5 s is still held when its background turns busy", false,
                "\(busy.compiled) compiled by its answer, writing when turned off \(starved)")
        }

        _ = await relaunch()
        let count = reports().count
        let reloading = await inBackground("""
            await dnr.updateDynamicRules({ addRules: [rule(900)] });
            setTimeout(() => chrome.runtime.reload(), 0);
            """)
        await settle(.seconds(20)) { reports().count > count }
        try? await Task.sleep(for: .seconds(4))
        await quiet()
        let reloaded = storedRules(of: probe, where: "id = 900").count
        record("dnrhold: reloaded by runtime.reload while a write is held, the extension keeps it",
            reloading.compiled == 0 && reloaded == 1, "\(reloading.compiled) compiled by its answer, kept \(reloaded == 1)")

        _ = await relaunch()
        let restarts = reports().count
        _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "rules.held", "add": 1], for: context)
        let (left, counted) = (ContinuousClock.now, ExtensionAPIBridge.shared.writesRules(context))
        _ = await inBackground("setTimeout(() => chrome.runtime.reload(), 0);")
        await settle(.seconds(8)) { reports().count > restarts && !ExtensionAPIBridge.shared.writesRules(context) }
        let (restarted, still) = (reports().count > restarts, ExtensionAPIBridge.shared.writesRules(context))
        let clearedIn = Int((ContinuousClock.now - left) / .milliseconds(1))
        record("dnrhold: a background started again holds nothing the one before it left counted",
            counted && restarted && !still && clearedIn < 9000,
            "counted \(counted), restarted \(restarted), still counted \(still) after \(clearedIn) ms")

        let loaded = await relaunch()
        let opener = tabs.newTab(url: context.baseURL.appendingPathComponent("options.html"), configuration: context.pageConfiguration)
        for _ in 0..<100 where opener.webView.url == nil || opener.webView.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        let (shown, reported) = (Int((ContinuousClock.now - loaded.on) / .milliseconds(1)), reports().count)
        let heldThen = await inBackground("await dnr.updateDynamicRules({ addRules: [rule(903)] });")
        _ = try? await opener.webView.callAsyncJavaScript("setTimeout(() => chrome.runtime.reload(), 0);", contentWorld: .page)
        await settle(.seconds(20)) { reports().count > reported }
        try? await Task.sleep(for: .seconds(4))
        await quiet()
        if tabs.allTabs.contains(where: { $0 === opener }) { tabs.close(opener) }
        let survived = storedRules(of: probe, where: "id = 903").count
        record("dnrhold: reloaded by its options page while the background holds a write, the extension keeps it",
            heldThen.compiled == 0 && survived == 1, "page open \(shown) ms after load, \(heldThen.compiled) compiled by its answer, kept \(survived == 1)")

        let woke = await relaunch()
        let page = tabs.newTab(url: context.baseURL.appendingPathComponent("options.html"), configuration: context.pageConfiguration)
        for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        let (clashed, opened) = (clashes(), Int((ContinuousClock.now - woke.on) / .milliseconds(1)))
        let fromBackground = await inBackground(#"await dnr.updateDynamicRules({ addRules: [rule(901, "background")] });"#)
        let seen = (try? await page.webView.callAsyncJavaScript(helpers + """
            const seen = (await dnr.getDynamicRules({ ruleIds: [901] })).map((r) => r.condition.urlFilter).join();
            await dnr.updateDynamicRules({ removeRuleIds: [901], addRules: [rule(901, "page")] });
            return seen;
            """, contentWorld: .page)) as? String ?? "no reply"
        tabs.close(page)
        try? await Task.sleep(for: .seconds(2))
        await quiet()
        let landed = storedRules(of: probe, where: "id = 901")
        record("dnrhold: the extension's page reads a write its background holds, and its own write lands after",
            fromBackground.compiled == 0 && seen == "||background.selftest.invalid^"
                && landed.count == 1 && landed[0].contains("page.selftest") && clashes() == clashed,
            "page open \(opened) ms after load, \(fromBackground.compiled) compiled by the background's answer, page read \(seen), "
                + "stored \(landed.map { $0.contains("page.selftest") ? "page's" : "other" }), \(clashes() - clashed) clashes")

        // ms from `since` to the last landing before the first compile after it: a wake's batch that changes nothing
        // and lands before the write arrives compiles nothing
        let landedAfter = { (since: ContinuousClock.Instant) in
            let compiled = compiles.at.first { $0 > since } ?? .now
            return compiles.lands.last { $0 > since && $0 < compiled }.map { Int(($0 - since) / .milliseconds(1)) } ?? -1
        }
        _ = await relaunch()
        let loneAt = ContinuousClock.now
        let lone = await timed("await dnr.updateDynamicRules({ addRules: [rule(902)] });")
        _ = await relaunch()
        let runAt = ContinuousClock.now
        let run = await timed("""
            (async () => { for (let n = 0; n < 16; n++) {
              await dnr.updateDynamicRules({ addRules: [rule(910 + n)] });
              await new Promise((done) => setTimeout(done, 250)); } })();
            """)
        let again = await timed("await dnr.updateDynamicRules({ removeRuleIds: ids(30).map((n) => 899 + n) });")
        let (loneLands, runLands) = (landedAfter(loneAt), landedAfter(runAt))
        record("dnrhold: a lone held write lands 500 ms after it and a run of them 3 s after the first",
            (400...1500).contains(loneLands) && (2500...3800).contains(runLands),
            "to its landing: lone \(loneLands) ms, run \(runLands) ms; to the first compile: lone \(lone) ms, run \(run) ms, "
                + "unheld writes \(reset) and \(again) ms")

        _ = await relaunch()
        let session = await inBackground(#"await dnr.updateSessionRules({ addRules: [rule(1, "session")] });"#)
        record("dnrhold: a session write in a load's first 5 s lands before it resolves",
            session.compiled >= 1, "\(session.compiled) compiled by its answer")

        _ = await relaunch()
        _ = try? await (context.value(forKey: "_backgroundWebView") as? WKWebView)?.callAsyncJavaScript(helpers
            + #"dnr.updateDynamicRules({ addRules: [rule(970)] }); await dnr.updateSessionRules({ addRules: [rule(2)] });"#,
            contentWorld: .page)
        let answered = storedRules(of: probe)
        let (first, then) = (answered.contains { $0.contains(#""id":970"#) }, answered.contains { $0.contains(#""artemisSessionId":2"#) })
        record("dnrhold: a session write asked after a held dynamic one finds it stored when it resolves",
            first && then, "dynamic stored \(first), session stored \(then)")

        let marked = Data("held-page".utf8)
        guard let server = serveFiles(["/open.html": marked, "/held960.html": marked, "/held961.html": marked])
        else { return record("dnrhold: a loopback page is served", false) }
        defer { close(server.socket) }
        let url = { (name: String) in "http://127.0.0.1:\(server.port)/\(name).html" }
        let block = { (id: Int) in #"await dnr.updateDynamicRules({ addRules: [{ id: \#(id), priority: 1, action: { type: "block" }, "#
            + #"condition: { urlFilter: ":\#(server.port)/held\#(id).html", resourceTypes: ["main_frame"] } }] });"# }
        let shows = { (tab: BrowserTab) async -> Bool in
            let text = (try? await tab.webView.callAsyncJavaScript("return document.body ? document.body.innerText : ''", contentWorld: .page)) as? String
            return text?.contains("held-page") == true
        }
        let loads = { (tab: BrowserTab) async in
            try? await Task.sleep(for: .milliseconds(300))
            for _ in 0..<100 where tab.webView.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        }
        let plain = tabs.newTab(url: URL(string: url("open")), select: true)
        await loads(plain)
        let control = await shows(plain)
        tabs.close(plain)

        _ = await relaunch()
        let before = Set(tabs.allTabs.map(ObjectIdentifier.init))
        let since = { (on: ContinuousClock.Instant) in Int((ContinuousClock.now - on) / .milliseconds(1)) }
        // the background, and the pages sharing its process, stay busy 1.5 s after each held write: 960's
        // tabs.create reaches the gate while the write is held, 961's page call while it lands
        let stall = "setTimeout(() => { const end = Date.now() + 1500; while (Date.now() < end) {} }, 0);"
        let held = { (sent: (answer: Any?, compiled: Int)) in sent.compiled == 0 && ExtensionAPIBridge.shared.writesRules(context) }
        let asked960 = ContinuousClock.now
        let held960 = held(await inBackground(block(960) + #"chrome.tabs.create({ url: "\#(url("held960"))" });"# + stall))
        let appeared = { tabs.allTabs.first { !before.contains(ObjectIdentifier($0)) } }
        // the tab waits while its background can still land the write, up to 60 s
        for _ in 0..<650 where appeared() == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let created = appeared(), opened960 = since(asked960)
        var createdShows = true
        if let created {
            await loads(created)
            createdShows = await shows(created)
            tabs.close(created)
        }

        // a relaunch and `count` of its options pages, opened again if loading them spent 3 s of the hold's first 5
        let optionsAfterRelaunch = { (count: Int) async -> (pages: [BrowserTab], on: ContinuousClock.Instant) in
            var opened: (pages: [BrowserTab], on: ContinuousClock.Instant) = ([], .now)
            for _ in 0..<3 {
                for page in opened.pages { tabs.close(page) }
                opened.on = await relaunch().on
                opened.pages = (0..<count).map { _ in
                    tabs.newTab(url: context.baseURL.appendingPathComponent("options.html"), configuration: context.pageConfiguration)
                }
                for page in opened.pages { await loads(page) }
                if ContinuousClock.now - opened.on < .seconds(3) { break }
            }
            return opened
        }
        let single = await optionsAfterRelaunch(1)
        let sender = single.pages[0], late961 = since(single.on)
        let sent961 = await inBackground(block(961) + stall)
        let held961 = held(sent961)
        let send = { (tab: BrowserTab, name: String) async in
            _ = try? await tab.webView.callAsyncJavaScript(
                #"await chrome.tabs.update((await chrome.tabs.getCurrent()).id, { url: "\#(url(name))" });"#, contentWorld: .page)
            await loads(tab)
        }
        let asked961 = ContinuousClock.now
        await send(sender, "held961")
        let sentShows = await shows(sender), loaded961 = since(asked961)
        tabs.close(sender)
        let unruled = tabs.newTab(url: context.baseURL.appendingPathComponent("options.html"), configuration: context.pageConfiguration)
        await loads(unruled)
        await send(unruled, "open")
        let sentControl = await shows(unruled)
        tabs.close(unruled)
        if held960 && held961 {
            record("dnrhold: a tab the extension opens or sends somewhere right after a held write loads under that write's rule",
                control && sentControl && created != nil && !createdShows && !sentShows,
                "unruled page shown \(control), sent there \(sentControl); created by the background \(created != nil), "
                    + "shown \(createdShows) after \(opened960) ms; sent by its page, shown \(sentShows) after \(loaded961) ms")
        } else {
            record("dnrhold: a write right after a load is still held when the extension's tab call runs", false,
                "960 \(held960), 961 \(held961) \(late961) ms after its background came on, \(sent961.compiled) compiled")
        }

        let second = await optionsAfterRelaunch(2)
        let targets = second.pages
        var targetIDs: [Int] = []
        for target in targets {
            targetIDs.append((try? await target.webView.callAsyncJavaScript(
                "return (await chrome.tabs.getCurrent()).id", contentWorld: .page)) as? Int ?? -1)
        }
        // both reloads wait on the held write; the first tab closes meanwhile
        let late962 = since(second.on)
        let sent962 = await inBackground(block(962) + #"globalThis.reloaded = Promise.all(\#(targetIDs)"#
            + #".map((id) => chrome.tabs.reload(id).then(() => "done", () => "refused")));"# + stall)
        let closing = held(sent962)
        tabs.close(targets[0])
        let reloads = await inBackground("return (await globalThis.reloaded).join(',');").answer as? String
        tabs.close(targets[1])
        if closing && !targetIDs.contains(-1) {
            record("dnrhold: a tab closed while its reload waits for a held write fails the extension's call; one left open reloads",
                reloads == "refused,done", reloads ?? "no answer")
        } else {
            record("dnrhold: a write right after a load is still held when the extension reloads its tabs", false,
                "held \(closing) \(late962) ms after its background came on, \(sent962.compiled) compiled, tabs \(targetIDs)")
        }

        let home = tabs.currentSpace
        let elsewhere = tabs.createProfile(name: "SelfTest Hold Elsewhere", icon: "person")
        let away = tabs.createSpace(name: elsewhere.name, icon: "circle", appearance: home.appearance, profileID: elsewhere.id)
        _ = await relaunch()
        let present = Set(tabs.allTabs.map(ObjectIdentifier.init))
        // the turn-off's own wait ends first and unloads the extension while its tab and window calls still wait
        let asking = held(await inBackground(block(963) + #"chrome.tabs.create({ url: "\#(url("open"))" }); "#
            + #"chrome.windows.create({ url: "\#(url("open"))" });"# + stall))
        SelfTest.cutsRuleWait = true
        manager.setEnabled(probe, false, in: Profile.defaultID)
        await settle(.seconds(10)) { !context.isLoaded }
        SelfTest.cutsRuleWait = false
        try? await Task.sleep(for: .seconds(4))
        let strays = tabs.allTabs.filter { !present.contains(ObjectIdentifier($0)) }
        record("dnrhold: a tab or window an extension asks for while a write is held opens nowhere once it is turned off",
            asking && !context.isLoaded && strays.isEmpty,
            "held \(asking), unloaded \(!context.isLoaded), opened \(strays.map { $0.profileID == elsewhere.id ? "elsewhere" : "own" })")
        for tab in strays { tabs.close(tab) }
        tabs.selectSpace(home)
        tabs.deleteSpace(away)
        tabs.deleteProfile(elsewhere)
    }

    /// a scripted blocker session once its lists are in: a relaunch, two refreshes with current copies, and a site
    /// switching cookie banners on in a normal and an incognito window then forgetting it. Budget: no compile, 10 MB
    static func testBlockerWrites() async {
        let blocker = ContentBlocker.shared, site = "example.com"
        let wasEnabled = blocker.isEnabled, wereOn = ContentBlocker.catalog.filter(blocker.isOn)
        defer {
            blocker.forgetSite(site)
            blocker.isEnabled = wasEnabled
            for list in ContentBlocker.catalog { blocker.setList(list, enabled: wereOn.contains(list)) }
        }
        func settle() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }
        func cookiesOnThenForgotten() async {
            blocker.setBlocks(.cookies, true, on: site, ephemeral: false)
            await settle()
            blocker.forgetSite(site)
            await settle()
            blocker.setBlocks(.cookies, true, on: site, ephemeral: true)
            await settle()
            blocker.forgetEphemeral()
            await settle()
        }
        blocker.isEnabled = true
        for list in ContentBlocker.catalog { blocker.setList(list, enabled: false) }
        await settle()
        await blocker.updateLists(force: false)
        await cookiesOnThenForgotten()

        let store = ContentBlocker.storeDirectory?.path ?? ""
        let files = { () -> [String: Int] in
            ((try? FileManager.default.contentsOfDirectory(atPath: store)) ?? []).reduce(into: [:]) { files, name in
                files[name] = (try? FileManager.default.attributesOfItem(atPath: store + "/" + name))?[.systemFileNumber] as? Int
            }
        }
        let before = files(), bytes = written(), compiles = ContentBlocker.compilesToday.values.reduce(0, +)

        let reused = await blocker.installPreviouslyCompiled()
        await blocker.updateLists(force: false)
        await blocker.updateLists(force: false)
        await cookiesOnThenForgotten()

        let fresh = files().filter { before[$0.key] != $0.value }
        let compiled = ContentBlocker.compilesToday.values.reduce(0, +) - compiles
        let megabytes = (written() - bytes) / 1_000_000
        record("blockerwrites: a session with its lists in compiles nothing and writes under 10 MB",
            reused && compiled == 0 && fresh.isEmpty && megabytes < 10,
            "reused \(reused), \(compiled) compiles, new in store \(fresh.keys.sorted()), \(megabytes) MB written")

        await settle()
        let again = await blocker.reinstallsLikeLaunchForTesting()
        record("blockerwrites: a later launch installs the lists it asked for before the window, asking the store once",
            again.reused && again.prefetched && again.lookUps == 1,
            "reused \(again.reused), asked early \(again.prefetched), \(again.lookUps) lookups")
    }

    /// a durable save of a history-sized file writes it once: the `.bak` keeps the replaced file without copying it
    static func testDurableWrites() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "selftest-durablewrites-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "history.json")
        let size = 4 << 20, saves = 5
        let versions = (0...saves).map { Data(repeating: UInt8($0), count: size) }
        AppStorageLocation.writeDurableNow(versions[0], to: url)
        let before = written()
        for version in versions.dropFirst() { AppStorageLocation.writeDurableNow(version, to: url) }
        let megabytes = Double(written() - before) / 1_048_576
        let backup = try? Data(contentsOf: url.appendingPathExtension("bak"))
        let primary = try? Data(contentsOf: url)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        record("durablewrites: five 4 MB saves write about 20 MB, and the backup still holds the save before",
            megabytes < 26 && primary == versions[saves] && backup == versions[saves - 1]
                && leftovers == ["history.json", "history.json.bak"],
            "\(Int(megabytes)) MB written, primary current \(primary == versions[saves]), "
                + "backup previous \(backup == versions[saves - 1]), files \(leftovers)")
    }
}
#endif
