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
    /// a manager's own redirect rule carries a `.user.js` link to its install page, as its rule says and
    /// no further; a web page reaches an extension's page only where the manifest opens it
    static func testUserScriptInstall() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("user script install: a browser window", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-userscript-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Install Route Probe", "version": "1.0",
                 "permissions": ["declarativeNetRequest", "storage"],
                 "host_permissions": ["https://*.example.com/*", "https://example.org/*"],
                 "background": {"service_worker": "background.js"},
                 "web_accessible_resources": [{"resources": ["install.html"], "matches": ["https://www.example.com/*"]}]}
                """,
            "options.html": "<!doctype html><title>Options</title>",
            "install.html": #"<!doctype html><title>Install</title><script src="install.js"></script>"#,
            "install.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const root = document.documentElement;
                root.dataset.carried = JSON.stringify([window.opener === null, document.referrer, window.name, history.length]);
                api.storage.local.get(null).then((all) => { root.dataset.state = JSON.stringify(all); });
                """,
            // the managers' shape: the rule for every site comes first by id and excludes the sites with a rule of their own
            "background.js": ##"""
                const api = globalThis.browser ?? globalThis.chrome;
                const dnr = api.declarativeNetRequest;
                (async () => {
                  let outcome = "ok";
                  try {
                    await dnr.updateSessionRules({ removeRuleIds: [1, 2, 3], addRules: [
                      { id: 1, priority: 3,
                        action: { type: "redirect", redirect: { regexSubstitution: api.runtime.getURL("install.html") + "?url=\\1" } },
                        condition: { excludedRequestDomains: ["example.org"], requestMethods: ["get"], resourceTypes: ["main_frame"],
                          isUrlFilterCaseSensitive: false, regexFilter: "^([^?#]+?\\.user(\\.bg|\\.sub)?\\.js)" } },
                      { id: 2, priority: 3, action: { type: "redirect", redirect: { regexSubstitution: "https://example.com/#url=\\0" } },
                        condition: { requestDomains: ["example.org"], requestMethods: ["get"], resourceTypes: ["main_frame"],
                          regexFilter: "^https?://example\\.org/scripts/[^/]+\\.user\\.js(?:$|\\?|\\#)" } },
                      { id: 3, priority: 4, action: { type: "redirect", redirect: { regexSubstitution: "https://example.com/#everywhere=\\0" } },
                        condition: { requestDomains: ["probe.invalid"], resourceTypes: ["main_frame"], regexFilter: "^https?://.*" } }] });
                  } catch (error) { outcome = String(error && error.message || error); }
                  const held = await dnr.getSessionRules();
                  await api.storage.local.set({ outcome, rules: held.map((rule) => rule.id).sort().join(",") });
                })();
                """##,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("user script install: the probe extension installs", false)
        }
        record("user script install: the consent names the rule permission the manifest asked for, not the one added beside it",
            !ext.requestedPermissionLabels.contains("declarativeNetRequestWithHostAccess"),
            ext.requestedPermissionLabels.joined(separator: ","))
        manager.setEnabled(ext, true, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(3))
        let base = ext.contexts[Profile.defaultID]?.baseURL.absoluteString ?? "no context "

        /// where a tab is once it stops moving
        let settled = { (tab: BrowserTab) async -> String in
            var last = "", still = 0
            for _ in 0..<300 where still < 15 {
                try? await Task.sleep(for: .milliseconds(100))
                let now = tab.webView.url?.absoluteString ?? ""
                still = now == last && !tab.webView.isLoading ? still + 1 : 0
                last = now
            }
            return last
        }
        /// where a tab ends up when the page at `from` sends it to `link`
        let follow = { (tab: BrowserTab, from: String, link: String) async -> String in
            tab.load(URL(string: from)!)
            _ = await settled(tab)
            _ = try? await tab.webView.evaluateJavaScript("window.name = 'left'; location.href = '\(link)'; 0")
            return await settled(tab)
        }
        // the install page opens to www.example.com alone; the rules redirect on example.com and example.org.
        // WebKit ends the web process when a rule returns a page's own navigation to that page's site
        let allowed = "https://www.example.com/", other = "https://example.com/"
        let site = tabs.newTab(url: URL(string: allowed), select: true)

        let handed = await follow(site, "https://example.org/", "https://example.org/scripts/probe.user.js")
        record("user script install: a .user.js link follows the manager's rule for its site, though the rule that excludes the site comes first",
            handed == "https://example.com/#url=https://example.org/scripts/probe.user.js", handed)
        let plain = await follow(site, allowed, "https://example.org/plain")
        record("user script install: a rule whose regexFilter matches any page moves none outside its requestDomains",
            plain == "https://example.org/plain", plain)
        let excluded = await follow(site, allowed, "https://example.org/other/probe.user.js")
        record("user script install: a rule redirects nothing on a site it excludes",
            excluded == "https://example.org/other/probe.user.js", excluded)
        let own = await follow(site, allowed, "https://example.com/scripts/probe.user.sub.js?raw=1")
        record("user script install: a rule sends the link to the manager's own install page, open to the page the link was on",
            own == base + "install.html?url=https://example.com/scripts/probe.user.sub.js", own)
        let read = { (key: String) async -> String in
            (try? await site.webView.evaluateJavaScript("document.documentElement.dataset.\(key) || ''") as? String) ?? ""
        }
        let carried = await read("carried"), state = await read("state")
        record("user script install: the install page gets no opener, referrer, window name or history from the page left",
            carried == #"[true,"","",1]"#, carried)
        record("user script install: the manager's rules are added whole and listed under their own ids",
            state.contains(#""outcome":"ok""#) && state.contains(#""rules":"1,2""#), state)
        let file = folder.appendingPathComponent("options.html")
        let refusals = (try? await site.webView.callAsyncJavaScript("""
            const api = globalThis.browser ?? globalThis.chrome, said = [];
            for (const call of [() => api.tabs.create({ url, active: false }), () => api.tabs.update({ url })]) {
              try { await call(); said.push("done"); } catch (error) { said.push(error.message); }
            }
            return said.join("|");
            """, arguments: ["url": file.absoluteString], contentWorld: .page) as? String) ?? "nil"
        try? await Task.sleep(for: .milliseconds(500))
        let filed = tabs.currentSpace.tabs.filter { $0.lastAttemptedURL?.isFileURL == true }
        record("user script install: tabs.create and tabs.update refuse a file URL as Chrome does, and no tab loads it",
            refusals.components(separatedBy: "|").filter { $0.contains("Cannot navigate to a file URL") }.count == 2
                && filed.isEmpty, "\(refusals), \(filed.count) file tabs")
        for tab in filed where tab !== site { tabs.close(tab) }
        let unnamed = await follow(site, other, "https://www.example.com/scripts/probe.user.js")
        record("user script install: a rule carries no one to the install page from a page the manifest does not open it to",
            !unnamed.hasPrefix(base), unnamed)
        let direct = await follow(site, allowed, base + "install.html?direct")
        let unlisted = await follow(site, allowed, base + "options.html")
        record("user script install: a web page opens the extension page the manifest lists for it, and no other",
            direct == base + "install.html?direct" && !unlisted.hasPrefix(base), "\(direct), \(unlisted)")

        // a modified click and a linked pane route a link before the page's own navigation is judged
        site.load(URL(string: allowed)!)
        _ = await settled(site)
        func shown(_ page: String, in m: TabManager = tabs) -> [BrowserTab] {
            m.currentSpace.tabs.filter { $0.lastAttemptedURL?.absoluteString == base + page }
        }
        let clicks: [(String, LinkClick)] = [("options.html", .backgroundTab), ("options.html?front", .foregroundTab),
            ("options.html?split", .split), ("install.html?behind", .backgroundTab)]
        for (page, click) in clicks { site.onOpenLink?(URL(string: base + page)!, click) }
        try? await Task.sleep(for: .milliseconds(500))
        let clicked = clicks.map { shown($0.0) }
        record("user script install: a ⌘, ⇧⌘ or ⌥ click opens the listed extension page and no other",
            clicked[..<3].allSatisfy(\.isEmpty) && clicked[3].count == 1, "\(clicked.map(\.count))")
        if let group = tabs.currentSpace.splitGroup(containing: site.id) { tabs.dissolveSplit(group) }
        for tab in clicked.joined() { tabs.close(tab) }
        tabs.selectedTabID = site.id
        let pane = tabs.newTab(url: URL(string: other), select: false)
        if let group = tabs.createSplit([site, pane], anchor: site) {
            tabs.setSplitLink(group, source: site.id, target: pane.id)
            let unlistedLink = tabs.routeLinkedNavigation(from: site, to: URL(string: base + "options.html?linked")!)
            let listedLink = tabs.routeLinkedNavigation(from: site, to: URL(string: base + "install.html?linked")!)
            record("user script install: a linked pane is sent the listed extension page and no other",
                !unlistedLink && listedLink && pane.lastAttemptedURL?.absoluteString == base + "install.html?linked",
                "\(unlistedLink), \(listedLink), \(pane.lastAttemptedURL?.absoluteString ?? "nil")")
            tabs.dissolveSplit(group)
        } else {
            record("user script install: a linked split forms", false)
        }
        tabs.close(pane)
        tabs.selectedTabID = site.id

        site.load(URL(string: allowed)!)
        _ = await settled(site)
        let view = site.webView
        _ = try? await view.evaluateJavaScript(
            "const frame = document.createElement('iframe'); frame.src = '\(base)install.html'; document.body.append(frame); 0")
        let framed = await settled(site)
        record("user script install: a frame pointed at the install page moves no tab",
            site.webView === view && framed == allowed, framed)

        var fresh: [BrowserTab] = [], typed: [String] = []
        for from in [allowed, other] {
            fresh.append(tabs.newTab(url: URL(string: from + "scripts/typed.user.js"), select: true))
            typed.append(await settled(fresh[fresh.count - 1]))
        }
        record("user script install: a link opened with no page behind it is judged by the link itself",
            typed[0] == base + "install.html?url=" + allowed + "scripts/typed.user.js" && !typed[1].hasPrefix(base), "\(typed)")
        for tab in fresh { tabs.close(tab) }
        tabs.selectedTabID = site.id

        let foreign = await follow(site, allowed, "https://example.net/scripts/probe.user.js")
        record("user script install: a rule redirects nothing on a site its extension has no access to",
            foreign == "https://example.net/scripts/probe.user.js", foreign)

        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let incognito = makeIncognito(from: tabs)
        if let tab = incognito.currentSpace.tabs.first {
            let before = (at: await follow(tab, allowed, base + "install.html"), says: tab.loadError)
            tab.onOpenLink?(URL(string: base + "install.html?behind")!, .backgroundTab)
            try? await Task.sleep(for: .milliseconds(500))
            let clicked = shown("install.html?behind", in: incognito)
            record("user script install: a ⌘-click in an incognito tab opens no page of an extension not allowed there",
                clicked.isEmpty, "\(clicked.count)")
            for tab in clicked { incognito.close(tab) }
            manager.setAllowsIncognito(ext, true)
            try? await Task.sleep(for: .milliseconds(300))
            let after = (at: await follow(tab, allowed, base + "install.html"), says: tab.loadError)
            record("user script install: an incognito tab refuses the page and says why, its extension allowed there or not",
                [before, after].allSatisfy { $0.at == allowed && $0.says == BrowserTab.incognitoExtensionError }, "\(before), \(after)")
        } else {
            record("user script install: an incognito window opens with a tab", false)
        }
        incognito.windowWillClose()

        manager.setEnabled(ext, false, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(1))
        let off = await follow(site, allowed, "https://example.org/scripts/probe.user.js")
        let shut = await follow(site, allowed, base + "install.html")
        record("user script install: a disabled extension's rule redirects nothing and its page opens for no one",
            off == "https://example.org/scripts/probe.user.js" && !shut.hasPrefix(base), "\(off), \(shut)")
        tabs.close(site)
        manager.remove(ext)
    }
}
#endif
