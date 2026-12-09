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
    /// relaunches recompile no rule list once installed: uBlock Origin Lite's first at most once, and none
    /// for an extension that rewrites its dynamic rules at startup beside a session rule, Surfshark's way
    static func testDiskWrites() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let folder = { (ext: InstalledExtension) in FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebExtensions/Default/\(ext.id)") }
        let written = { () -> UInt64 in
            var usage = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            return usage.ri_logical_writes
        }
        // until rule lists stop compiling: under 1 MB written in 2 s, for at most a minute
        let quiet = { () async in
            var last = written()
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(2))
                let now = written()
                if now - last < 1_000_000 { return }
                last = now
            }
        }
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
        // the rules held at ids from 2e9, read straight from WebKit's store
        let held = { (ext: InstalledExtension) -> [String] in
            var db: OpaquePointer?, statement: OpaquePointer?, rows: [String] = []
            defer { sqlite3_finalize(statement); sqlite3_close(db) }
            let path = folder(ext).appendingPathComponent("DeclarativeNetRequestRules.db").path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, sqlite3_prepare_v2(db,
                "SELECT CAST(rule AS TEXT) FROM dynamic_rules WHERE id >= 2000000000", -1, &statement, nil) == SQLITE_OK
            else { return ["unreadable"] }
            while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
            return rows
        }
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
                return (try? await page.webView.callAsyncJavaScript(js, contentWorld: .page)) as? String ?? "no reply"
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
                await settle(.seconds(40)) { !context.isLoaded }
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
        guard let probe = try? await manager.installFromDisk(root) else { return record("diskwrites: the rewrite probe installs", false) }
        defer { manager.remove(probe) }
        manager.setEnabled(probe, true, in: Profile.defaultID)
        let reports = { ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "rewrite" } }
        for _ in 0..<100 where reports().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        await quiet()
        let installed = held(probe)
        let runs = [await relaunch(probe), await relaunch(probe)]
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
        let written = { () -> UInt64 in
            var usage = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            return usage.ri_logical_writes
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
    }

    /// a durable save of a history-sized file writes it once: the `.bak` keeps the replaced file without copying it
    static func testDurableWrites() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "selftest-durablewrites-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "history.json")
        let written = { () -> UInt64 in
            var usage = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            return usage.ri_logical_writes
        }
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
