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
    static func testPrivacyCleaner(manager: TabManager) async {
        await PrivacyCleaner.clear([.cache], range: .hour, in: manager.currentProfile, manager: manager)
        record("privacy: cache clear completes", true)
        let count = await PrivacyCleaner.siteRecordCount(in: manager.currentProfile)
        record("privacy: can count stored sites", count >= 0, "\(count) sites")

        // a profile's clear reaches its own history and no other's
        let other = manager.createProfile(name: "SelfTest Clear", icon: "trash")
        let mine = URL(string: "https://clear-mine.selftest.example/")!
        let theirs = URL(string: "https://clear-theirs.selftest.example/")!
        manager.currentProfile.history.record(url: mine, title: "Mine")
        other.history.record(url: theirs, title: "Theirs")
        func closed(_ url: URL, in space: UUID, at date: Date) -> ClosedTab {
            ClosedTab(
                id: UUID(), url: url, title: "Closed", spaceID: space, folderID: nil, folderName: nil, index: 0,
                isPinned: false, pinnedURL: nil, customName: nil, interactionState: nil, closedAt: date,
                act: ClosedAct(name: "Close Tab"))
        }
        let closedMine = closed(mine, in: manager.currentSpace.id, at: .now)
        let closedGone = closed(theirs, in: UUID(), at: .now)
        let closedOld = closed(theirs, in: UUID(), at: .now - 7200)
        manager.closedTabs.insert(contentsOf: [closedMine, closedGone, closedOld], at: 0)
        let chats = AgentChats.folder(other)
        try? Data("{ torn".utf8).write(to: chats.appending(path: "\(UUID().uuidString).json"))
        _ = AgentChats.shared.chats(in: other)
        let inChats = { ((try? FileManager.default.contentsOfDirectory(atPath: chats.path)) ?? []).count }
        let chatsBefore = inChats()
        await PrivacyCleaner.clear([.agentChats], range: .all, in: other, manager: manager)
        AppStorageLocation.enqueueDurableNow {}
        record("privacy: clearing all chats takes one that couldn't be read", chatsBefore > 0 && inChats() == 0, "\(chatsBefore) files, then \(inChats())")
        other.inputHistory.recordSearch("selftest symptoms")
        await other.pageIndex.record(url: theirs, title: "Theirs", body: "selftest zanzibar ledger")
        let found = await other.pageIndex.search("zanzibar").count
        // Clear Browsing Data's default ticks History and leaves the Archive
        func filed(_ byHand: Bool) -> UUID {
            let id = UUID()
            other.archive.add(
                id: id, url: URL(string: "https://clear-archive.selftest.example/\(byHand)")!, title: "Archived",
                spaceName: "SelfTest", name: nil, isManual: byHand)
            return id
        }
        let (shut, aged) = (filed(true), filed(false))
        let archiveBefore = other.archive.entries.filter { [shut, aged].contains($0.id) }.count
        await PrivacyCleaner.clear([.history], range: .hour, in: other, manager: manager)
        let archiveAfter = other.archive.entries.map(\.id)
        record(
            "privacy: clearing History takes the tabs closed by hand, and leaves those aged out",
            archiveBefore == 2 && !archiveAfter.contains(shut) && archiveAfter.contains(aged),
            "\(archiveBefore) filed, then by hand \(archiveAfter.contains(shut)), aged \(archiveAfter.contains(aged))")
        other.archive.forget { $0.id == aged }
        let indexed = await other.pageIndex.search("zanzibar")
        record(
            "privacy: clearing history takes the page text the command bar searches", found > 0 && indexed.isEmpty,
            "\(found) → \(indexed.count) hits")
        await other.pageIndex.record(url: theirs, title: "Theirs", body: "selftest wombat ledger")
        FullTextIndex.clearFails = true
        let failed = await PrivacyCleaner.clear([.pageText], range: .hour, in: other, manager: manager)
        FullTextIndex.clearFails = false
        let stayed = await other.pageIndex.search("wombat").count
        let retried = await PrivacyCleaner.clear([.pageText], range: .hour, in: other, manager: manager)
        let gone = await other.pageIndex.search("wombat").count
        let (failedLine, retriedLine) = (PrivacyCleaner.outcome(of: failed, at: .now, keepsCopy: false), PrivacyCleaner.outcome(of: retried, at: .now, keepsCopy: false))
        record(
            "privacy: a page-text clear that fails says so, not \"Cleared\", finds none of the text, and a retry takes it",
            stayed == 0 && !failedLine.hasPrefix("Cleared") && gone == 0 && retriedLine.hasPrefix("Cleared"),
            "\(failedLine) \(stayed) hits · \(retriedLine) \(gone) hits")
        let both = PrivacyCleaner.outcome(of: [.history, .pageText], at: .now, keepsCopy: true)
        record(
            "privacy: a clear that failed names only what is left, and says it goes on trying",
            both == "Couldn't clear history yet. Artemis will keep trying until you quit. "
                + "Page text is still on this Mac, hidden from search. Artemis will try again next time it opens.", both)

        record(
            "privacy: clearing the last hour takes the recent searches the empty command bar lists",
            other.inputHistory.searches.isEmpty, other.inputHistory.searches.joined(separator: ", "))
        record(
            "privacy: clearing one profile leaves the others' history",
            HistoryStore.search("clear-theirs", in: [other.history]).isEmpty
                && !HistoryStore.search("clear-mine", in: [manager.currentProfile.history]).isEmpty)
        let stillClosed = Set(manager.closedTabs.map(\.id))
        record(
            "privacy: a history clear takes recently closed tabs in its range, and no other profile's",
            !stillClosed.contains(closedGone.id) && stillClosed.contains(closedMine.id)
                && stillClosed.contains(closedOld.id))
        manager.closedTabs.removeAll { $0.id == closedMine.id || $0.id == closedOld.id }

        // a damaged copy can't be searched for the last hour's part
        let damaged = other.history.fileURL.appendingPathExtension("unreadable")
        try? Data("{ torn".utf8).write(to: damaged)
        var lines: [String] = []
        for range in [ClearRange.hour, .all] {
            let failed = await PrivacyCleaner.clear([.history], range: range, in: other, manager: manager)
            lines.append(PrivacyCleaner.outcome(of: failed, at: .now, keepsCopy: PrivacyCleaner.keepsCopy(of: [.history], range: range, in: other)))
        }
        record(
            "privacy: clearing an hour says a damaged file's copy may still hold it; clearing all time deletes the copy",
            lines[0].hasPrefix("Cleared ") && lines[0].hasSuffix(", except in the copy kept of a damaged file.")
                && lines[1].hasPrefix("Cleared ") && !lines[1].contains("copy") && !FileManager.default.fileExists(atPath: damaged.path),
            lines.joined(separator: " · "))

        manager.currentProfile.history.forget { $0.url == mine }
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-clearprobe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Clear Probe", "version": "1.0", "permissions": ["history", "browsingData"],
        ]).write(to: probe.appendingPathComponent("manifest.json"))
        if let ext = try? await ExtensionManager.shared.installFromDisk(probe) {
            let wasOn = ExtensionManager.shared.isMasterEnabled
            ExtensionManager.shared.isMasterEnabled = true
            _ = WebExtensionRuntime.controller(for: other.id)
            ExtensionManager.shared.setEnabled(ext, true, in: other.id)
            let context = ext.context(in: other.id)
            await settle { context.isLoaded }
            let ask = { (type: String, message: [String: Any]) in
                await ExtensionAPIBridge.shared.handleBrowserData(type, message, for: context) ?? [:]
            }
            other.history.record(url: theirs, title: "Theirs")
            FullTextIndex.clearFails = true
            let reply = await ask("history.delete", ["all": true])
            let all = reply["error"] as? String
            let reached = HistoryStore.search("clear-theirs", in: [other.history]).isEmpty
            let data = await ask("browsingData.remove", ["types": ["history"], "since": 0.0])["ok"] as? Bool
            FullTextIndex.clearFails = false
            // the shim given that reply: what the extension's own deleteAll sees
            let shim = JSContext()!
            let answer = (try? JSONSerialization.data(withJSONObject: reply)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            shim.evaluateScript("""
                globalThis.chrome = { runtime: { sendNativeMessage: () => Promise.resolve(\(answer)),
                  getManifest: () => ({ permissions: ["history"] }) } };
                """)
            shim.evaluateScript(ExtensionCompat.compatJS)
            shim.evaluateScript(#"chrome.history.deleteAll().then(() => { globalThis.seen = "resolved"; }, (e) => { globalThis.seen = e.message; });"#)
            let thrown = shim.evaluateScript("globalThis.seen")?.toString()
            record(
                "privacy: an extension's deleteAll and browsingData.remove fail when the page text stays",
                reached && all != nil && data == false && thrown == "Some of history could not be cleared.",
                "visits cleared \(reached), deleteAll error \(all ?? "none"), browsingData ok \(data.map(String.init) ?? "nil"), "
                    + "its own deleteAll \(thrown ?? "no answer")")

            // calls Chrome refuses, for a key missing or a type it can't filter by origin, remove nothing
            let kept = URL(string: "https://clear-kept.selftest.example/")!
            other.history.record(url: kept, title: "Kept")
            other.inputHistory.recordSearch("selftest kept query")
            manager.closedTabs.insert(closed(kept, in: UUID(), at: .now), at: 0)
            defer { manager.closedTabs.removeAll { $0.url == kept } }
            let counts = { "\(other.history.entries.count) visits, \(manager.closedTabs.count) closed, \(other.inputHistory.searches.count) typed" }
            let start = counts()
            let site = "https://clear-kept.selftest.example"
            let cookies = other.dataStore.httpCookieStore
            let keptCookie = HTTPCookie(properties: [
                .domain: "kept-cookie.example", .path: "/", .name: "selftest-kept", .value: "1", .expires: Date() + 3600,
            ])!
            await cookies.setCookie(keptCookie)
            let cookieKept = { await cookies.allCookies().contains { $0.name == "selftest-kept" } }
            var answers: [String] = []
            for message: [String: Any] in [
                ["types": ["history", "cookies"], "since": 0.0, "origins": [site]],
                ["types": ["history"], "since": 0.0, "excludeOrigins": ["https://elsewhere.selftest.example"]],
                ["types": ["cookies"], "since": 0.0, "origins": ["clear-kept.selftest.example"]],
                ["types": ["cookies"], "since": 0.0, "origins": [String]()],
                ["types": ["cookies"], "since": 0.0, "origins": [site]],
            ] {
                let reply = await ask("browsingData.remove", message)
                answers.append(reply["ok"] as? Bool == true ? "ok" : reply["error"] as? String ?? "no error")
            }
            let cookieStayed = await cookieKept()
            let afterData = counts()
            var refusals: [String] = []
            for message: [String: Any] in [[:], ["start": 0.0], ["end": Date().timeIntervalSince1970 * 1000]] {
                let reply = await ask("history.delete", message)
                refusals.append(reply["error"] as? String ?? "deleted \((reply["urls"] as? [String] ?? []).count)")
            }
            let afterHistory = counts()
            let named = await ask("history.delete", ["url": kept.absoluteString])["urls"] as? [String] ?? []
            let ranged = URL(string: "https://clear-ranged.selftest.example/")!
            other.history.record(url: ranged, title: "Ranged")
            let now = Date().timeIntervalSince1970 * 1000
            let spanned = await ask("history.delete", ["start": now - 60_000, "end": now + 60_000])["urls"] as? [String] ?? []
            let vault = Space(name: "SelfTest Vault", icon: "lock.fill", profileID: other.id)
            manager.spaces.append(vault)
            vault.requiresUnlock = true
            let shutID = filed(true), agedID = filed(false), vaultedID = UUID()
            other.archive.add(
                id: vaultedID, url: URL(string: "https://clear-vaulted.selftest.example/")!, title: "Vaulted",
                spaceName: vault.name, space: vault.id, name: nil, isManual: true)
            let names = [shutID: "by hand", agedID: "aged", vaultedID: "locked away"]
            let left = { Set(other.archive.entries.map(\.id)).intersection(names.keys).map { names[$0]! }.sorted() }
            let archiveBefore = left()
            _ = await ask("browsingData.remove", ["types": ["history"], "since": now - 60_000])
            let archiveRanged = left()
            _ = await ask("browsingData.remove", ["types": ["history"], "since": 0.0])
            let archiveAll = left()
            vault.requiresUnlock = false
            other.archive.forget { names.keys.contains($0.id) }
            manager.spaces.removeAll { $0 === vault }
            record(
                "privacy: an extension's history clear takes the tabs closed by hand, but not those aged out or in a locked space",
                archiveBefore.count == 3 && archiveRanged == ["aged", "locked away"] && archiveAll == archiveRanged,
                "\(archiveBefore), after a ranged clear \(archiveRanged), after a whole clear \(archiveAll)")
            record(
                "privacy: an extension's browsingData.remove refuses origins with history or a bad origin, and removes nothing",
                answers == [
                    "At least one data type doesn't support filtering by origin.",
                    "At least one data type doesn't support filtering by origin.",
                    "'clear-kept.selftest.example' is not a valid origin.", "ok", "ok",
                ] && cookieStayed && afterData == start,
                "\(answers); another site's cookie kept \(cookieStayed); \(start) then \(afterData)")
            record(
                "privacy: an extension's history delete with no url and no whole range is refused, and a named or ranged one works",
                !refusals.contains { $0.hasPrefix("deleted") } && afterHistory == start
                    && named == [kept.absoluteString] && spanned.contains(ranged.absoluteString),
                "\(refusals); \(start) then \(afterHistory); named \(named), ranged \(spanned.count)")
            // the shim refuses the same calls before asking native, and passes the well-formed ones on
            let calls = JSContext()!
            calls.evaluateScript("""
                globalThis.chrome = { runtime: { sendNativeMessage: (id, message) => {
                    globalThis.sent.push(message.artemisCompat); return Promise.resolve({ ok: true, urls: [] }); },
                  getManifest: () => ({ permissions: ["history", "browsingData"] }) } };
                globalThis.sent = [];
                """)
            calls.evaluateScript(ExtensionCompat.compatJS)
            calls.evaluateScript(#"""
                sent = []; globalThis.outcomes = [];
                const site = "https://a.example", data = chrome.browsingData, history = chrome.history;
                [
                  () => data.remove({ origins: [site] }, { history: true, cookies: true }),
                  () => data.remove({ excludeOrigins: [site] }, { downloads: true }),
                  () => data.removeHistory({ origins: [site] }),
                  () => data.remove({ origins: ["a.example"] }, { cookies: true }),
                  () => history.deleteUrl({}),
                  () => history.deleteUrl(),
                  () => history.deleteRange({ startTime: 0 }),
                  () => history.deleteRange({ endTime: 1 }),
                  () => history.getVisits({}),
                  () => history.deleteUrl({ url: site + "/" }),
                  () => history.deleteRange({ startTime: 0, endTime: 1 }),
                  () => data.remove({ origins: [site] }, { cookies: true }),
                  () => data.remove({ origins: [] }, { cookies: true }),
                  () => data.remove({ since: 0 }, { history: true }),
                ].forEach((run, n) => {
                  let pending;
                  try { pending = Promise.resolve(run()); } catch (e) { pending = Promise.reject(e); }
                  pending.then(() => { outcomes[n] = "ok"; }, (e) => { outcomes[n] = "refused"; });
                });
                """#)
            let outcomes = calls.evaluateScript("outcomes.join(',')")?.toString() ?? ""
            let sent = calls.evaluateScript("sent.join(',')")?.toString() ?? ""
            record(
                "privacy: the shim refuses those calls before native, and sends the well-formed ones",
                outcomes == Array(repeating: "refused", count: 9).joined(separator: ",") + ",ok,ok,ok,ok,ok"
                    && sent == "history.delete,history.delete,browsingData.remove,browsingData.remove,browsingData.remove",
                "\(outcomes); sent \(sent)")

            // a `since` that is no time, a site in capitals or a Firefox host never widens a removal past what was named
            await cookies.setCookie(HTTPCookie(properties: [
                .domain: "www.kept-cookie.example", .path: "/", .name: "selftest-sibling", .value: "1", .expires: Date() + 3600,
            ])!)
            let beforeWidened = counts()
            var widened: [String] = []
            for message: [String: Any] in [
                ["types": ["cookies"], "since": "2026-01-01T00:00:00Z"],
                ["types": ["history"], "since": NSNull()],
                ["types": ["cookies"], "since": 0.0, "excludeOrigins": ["https://kept-cookie.example"]],
                ["types": ["cookies"], "since": 0.0, "excludeOrigins": ["https://Kept-Cookie.EXAMPLE"]],
                ["types": ["cookies"], "since": 0.0, "hostnames": ["Kept-Cookie.example"]],
                ["types": ["localStorage"], "since": 0.0, "hostnames": ["kept-cookie.example"]],
            ] {
                await cookies.setCookie(keptCookie)
                let reply = await ask("browsingData.remove", message)
                let answer = reply["ok"] as? Bool == true ? "ok" : reply["error"] as? String ?? "no error"
                widened.append(answer + (await cookieKept() ? "" : ", cookie gone"))
            }
            let afterWidened = counts()
            let siblingKept = await cookies.allCookies().contains { $0.name == "selftest-sibling" }
            let firefox = JSContext()!
            firefox.evaluateScript("""
                globalThis.chrome = { runtime: { sendNativeMessage: (id, m) => {
                    globalThis.sent.push(JSON.stringify({ c: m.artemisCompat, since: m.since, origins: m.origins,
                      hostnames: m.hostnames, start: m.start, end: m.end })); return Promise.resolve({ ok: true, urls: [] }); },
                  getManifest: () => ({ permissions: ["history", "browsingData"] }) } };
                globalThis.sent = [];
                """)
            firefox.evaluateScript(ExtensionCompat.compatJS)
            firefox.evaluateScript(#"""
                sent = []; globalThis.outcomes = [];
                const data = chrome.browsingData;
                [
                  () => data.remove({ since: "not a date" }, { cookies: true }),
                  () => data.remove({ cookieStoreId: "firefox-private" }, { cookies: true }),
                  () => data.remove({ since: new Date(5000) }, { cookies: true }),
                  () => data.removeCookies({ hostnames: ["a.example"] }),
                  () => data.removeLocalStorage({ hostnames: [] }),
                  () => chrome.history.deleteRange({ startTime: new Date(0), endTime: new Date(1) }),
                  () => data.remove({ cookieStoreId: "firefox-default" }, { cookies: true }),
                  () => chrome.history.deleteRange({ startTime: "0", endTime: "2026" }),
                  () => data.removeCookies({ hostnames: ["a.example"], since: 1 }),
                ].forEach((run, n) => {
                  let pending;
                  try { pending = Promise.resolve(run()); } catch (e) { pending = Promise.reject(e); }
                  pending.then(() => { outcomes[n] = "ok"; }, (e) => { outcomes[n] = "refused"; });
                });
                """#)
            let badSince = "Error at property 'since': expected a time."
            let dated = firefox.evaluateScript("outcomes.join(',')")?.toString() ?? ""
            let datedSent = firefox.evaluateScript("sent.join(' ')")?.toString() ?? ""
            record(
                "privacy: a browsingData.remove with a bad since, a site in capitals or a Firefox host or store removes only what it names",
                widened == [badSince, badSince, "ok", "ok", "ok, cookie gone", "no error"]
                    && siblingKept && afterWidened == beforeWidened
                    && dated == "refused,refused,ok,ok,refused,ok,ok,ok,refused"
                    && datedSent == #"{"c":"browsingData.remove","since":5000} "#
                    + #"{"c":"browsingData.remove","since":0,"hostnames":["a.example"]} "#
                    + #"{"c":"history.delete","start":0,"end":1} {"c":"browsingData.remove","since":0} "#
                    + #"{"c":"history.delete","start":0,"end":2026}"#,
                "\(widened); www sibling kept \(siblingKept); \(beforeWidened) then \(afterWidened); shim \(dated); sent \(datedSent)")

            // the page text a history delete or a ranged clear covers goes with it; older text stays
            let textNamed = URL(string: "https://text-named.selftest.example/")!
            let textNear = URL(string: "https://text-near.selftest.example/")!
            let textOld = URL(string: "https://text-old.selftest.example/")!
            for url in [textNamed, textNear] {
                other.history.record(url: url, title: "Pangolin")
                await other.pageIndex.record(url: url, title: "Pangolin", body: "selftest pangolin ledger")
            }
            await other.pageIndex.record(url: textOld, title: "Pangolin", body: "selftest pangolin ledger", visited: .now - 7200)
            let texts = { await other.pageIndex.search("pangolin").map { $0.url.host() ?? "" }.sorted() }
            let textBefore = await texts()
            _ = await ask("history.delete", ["url": textNamed.absoluteString])
            let afterDelete = await texts()
            let rangeCleared = await ask("browsingData.remove",
                ["types": ["history"], "since": (Date().timeIntervalSince1970 - 60) * 1000])["ok"] as? Bool
            let afterRange = await texts()
            await other.pageIndex.forget([textNamed, textNear, textOld])
            record(
                "privacy: an extension's history delete and ranged clear take the page text they cover, and no older",
                textBefore.count == 3 && afterDelete == ["text-near.selftest.example", "text-old.selftest.example"]
                    && rangeCleared == true && afterRange == ["text-old.selftest.example"],
                "\(textBefore.count) indexed; after the delete \(afterDelete); ranged ok \(rangeCleared.map(String.init) ?? "nil"), "
                    + "then \(afterRange)")

            // downloads, form data and passwords stay, and are neither offered nor reported removed
            await cookies.setCookie(keptCookie)
            var keptTypes: [String] = []
            for types in [["downloads"], ["cookies", "passwords"], ["formData"]] {
                let reply = await ask("browsingData.remove", ["types": types, "since": 0.0])
                keptTypes.append(reply["ok"] as? Bool == true ? "ok" : reply["error"] as? String ?? "no error")
            }
            let cookieSpared = await cookieKept()
            calls.evaluateScript(#"""
                chrome.browsingData.settings().then((s) => { globalThis.permitted = ["downloads", "formData", "passwords",
                  "cookies", "history"].map((type) => s.dataRemovalPermitted[type]).join(","); });
                """#)
            let permitted = calls.evaluateScript("globalThis.permitted")?.toString() ?? ""
            record(
                "privacy: an extension's browsingData offers no downloads, form data or passwords, and refuses to remove them",
                keptTypes == ["Removing downloads is not permitted.", "Removing passwords is not permitted.",
                    "Removing formData is not permitted."] && cookieSpared && permitted == "false,false,false,true,true",
                "\(keptTypes); cookie kept \(cookieSpared); permitted \(permitted)")

            // a site named in Unicode is the one its records hold in punycode
            await cookies.setCookie(HTTPCookie(properties: [
                .domain: "xn--bcher-kva.example", .path: "/", .name: "selftest-idn", .value: "1", .expires: Date() + 3600,
            ])!)
            let idnKept = { await cookies.allCookies().contains { $0.name == "selftest-idn" } }
            _ = await ask("browsingData.remove", ["types": ["cookies"], "since": 0.0, "excludeOrigins": ["https://bücher.example"]])
            let idnSpared = await idnKept()
            _ = await ask("browsingData.remove", ["types": ["cookies"], "since": 0.0, "origins": ["https://BÜCHER.example"]])
            let idnNamed = !(await idnKept())
            record(
                "privacy: an extension's browsingData.remove matches a site named in Unicode to its punycode records",
                idnSpared && idnNamed, "excluded kept \(idnSpared), named removed \(idnNamed)")
            ExtensionManager.shared.remove(ext)
            ExtensionManager.shared.isMasterEnabled = wasOn
        } else {
            record("privacy: the clear probe installs", false)
        }
        try? FileManager.default.removeItem(at: probe)

        // a full clear empties the back list each of the profile's tabs holds in memory too, or the
        // next save writes it back (two file loads: an HTML-string load or a pushState leaves no back item)
        let pages = ["first", "later"].map { AppStorageLocation.file("selftest-cleared-\($0).html") }
        for page in pages { try? "<html><body>page</body></html>".write(to: page, atomically: true, encoding: .utf8) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let browsed = BrowserTab()
        for page in pages {
            browsed.load(page)
            await settle(.seconds(6)) { browsed.webView.url?.lastPathComponent == page.lastPathComponent && !browsed.webView.isLoading }
        }
        let hadHistory = browsed.canGoBack
        let lazy = BrowserTab(restoring: URL(string: "https://lazy.selftest.example/")!, pinned: false)
        lazy.adopt(interactionState: Data([1, 2, 3]))
        let home = manager.currentSpace
        let scratch = manager.createSpace(
            name: "SelfTest Clear", icon: "trash", appearance: SpacePreset.all[1].appearance, profileID: other.id)
        manager.selectSpace(home)
        scratch.tabs += [browsed, lazy]
        scratch.normalizeTree()

        let (autofill, restore) = scratchAutofill()
        autofill.save(SavedAddress(givenName: "Mine", street: "1 Mine Street", profileID: PasswordStore.stored(manager.currentProfile.id)))
        autofill.save(SavedAddress(givenName: "Theirs", street: "2 Their Street", profileID: other.id))
        let card = SavedCard(holder: "Theirs", expiryMonth: 1, expiryYear: 2030, brand: .other, last4: "", profileID: other.id)
        autofill.save(card, number: "4242424242424242")
        await PrivacyCleaner.clear([.history, .cache], range: .all, in: other, manager: manager)
        let kept = autofill.cards(in: other.id).count == 1 && autofill.addresses(in: other.id).count == 1
        await settle { !browsed.canGoBack }
        record(
            "privacy: a full history clear empties a live tab's back list and keeps its page",
            hadHistory && !browsed.canGoBack && browsed.webView.url?.lastPathComponent == pages[1].lastPathComponent,
            "had=\(hadHistory) back=\(browsed.canGoBack) \(browsed.webView.url?.lastPathComponent ?? "nil")")
        record(
            "privacy: and a lazy tab's held session, so it wakes with no history",
            lazy.persistableInteractionState == nil)
        await PrivacyCleaner.clear([.autofill], range: .all, in: other, manager: manager)
        record(
            "privacy: autofill goes only when chosen, taking that profile's addresses, cards and card numbers",
            kept && autofill.cards(in: other.id).isEmpty && autofill.addresses(in: other.id).isEmpty
                && autofill.number(for: card) == nil && autofill.addresses(in: manager.currentProfile.id).count == 1)
        manager.deleteSpace(scratch)
        manager.deleteProfile(other)
        restore()
    }
}
#endif
