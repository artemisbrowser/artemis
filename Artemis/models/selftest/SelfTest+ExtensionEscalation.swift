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
    /// `permissions.request()` at runtime: what the manifest declared was consented to on
    /// the install sheet; anything else is an escalation the user has never seen
    static func testExtensionEscalation() async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-escalate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Escalation Probe", "version": "1.0",
            "permissions": ["storage"],
            "optional_permissions": ["tabs"],
            "host_permissions": ["https://declared.example/*", "*://*.example.com/"],
            "optional_host_permissions": ["https://sneaky.example/*"],
            "content_scripts": [["matches": ["https://scripted.example/*", "https://example.com/*"], "js": ["cs.js"]]],
        ]
        try? JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("manifest.json"))
        try? "document.documentElement.dataset.escalationProbe = (document.documentElement.dataset.escalationProbe || '') + '1';"
            .write(to: root.appendingPathComponent("cs.js"), atomically: true, encoding: .utf8)
        try? "<!DOCTYPE html><head><title>page</title></head><body></body>"
            .write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)

        guard let ext = try? await manager.installFromDisk(root) else {
            record("escalation: the probe extension installs", false, "install threw")
            return
        }
        defer {
            manager.escalationAnswerForTesting = nil
            manager.remove(ext)
        }
        manager.setEnabled(ext, true)
        record("escalation: the probe extension installs", true)

        let declared = WKWebExtension.Permission.storage
        let optional = WKWebExtension.Permission.tabs
        let declaredSet: Set<WKWebExtension.Permission> = ext.webExtension.requestedPermissions
        record(
            "escalation: the manifest declares one and offers the other",
            declaredSet.contains(declared) && !declaredSet.contains(optional))

        // a request for only what was declared is not an escalation and must not
        // put a sheet in front of anyone — the stub would answer "deny" if it did
        manager.escalationAnswerForTesting = .deny
        var granted = await manager.webExtensionController(
            manager.controller, promptForPermissions: [declared], in: nil, for: ext.context)
        record("escalation: a declared permission is granted silently", granted.0 == [declared])

        // and the optional one, refused, leaves the declared half intact
        granted = await manager.webExtensionController(
            manager.controller, promptForPermissions: [declared, optional], in: nil,
            for: ext.context)
        record(
            "escalation: refusing keeps the declared half and drops the rest",
            granted.0 == [declared], "\(granted.0.map(\.rawValue).sorted())")

        manager.escalationAnswerForTesting = .allow
        granted = await manager.webExtensionController(
            manager.controller, promptForPermissions: [declared, optional], in: nil,
            for: ext.context)
        record("escalation: allowing grants it", granted.0 == [declared, optional])

        manager.escalationAnswerForTesting = .deny
        manager.escalationsAskedForTesting = 0
        granted = await manager.webExtensionController(
            manager.controller, promptForPermissions: [optional], in: nil, for: ext.context)
        record(
            "escalation: an allowed permission is remembered, not asked for again",
            granted.0 == [optional] && manager.escalationsAskedForTesting == 0,
            "\(granted.0.count) granted, \(manager.escalationsAskedForTesting) asked")

        // hosts travel the same road, by url and by match pattern
        let declaredURL = URL(string: "https://declared.example/page")!
        let sneakyURL = URL(string: "https://sneaky.example/page")!
        let strayURL = URL(string: "https://stray.example/page")!
        if let sneaky = try? WKWebExtension.MatchPattern(string: "https://sneaky.example/*") {
            let patterns = await manager.webExtensionController(
                manager.controller, promptForPermissionMatchPatterns: [sneaky], in: nil,
                for: ext.context)
            record("escalation: an undeclared match pattern is refused", patterns.0.isEmpty)
        }

        // another profile's instance never asks, and its silence is not an answer
        let elsewhere = ext.context(in: UUID())
        manager.escalationAnswerForTesting = .allow
        manager.escalationsAskedForTesting = 0
        var urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [sneakyURL], in: nil, for: elsewhere)
        record(
            "escalation: a profile the user isn't in asks nothing and is refused",
            urls.0.isEmpty && manager.escalationsAskedForTesting == 0 && !ext.refusesMoreSites && ext.extraSites.isEmpty,
            "\(urls.0.count) granted, \(manager.escalationsAskedForTesting) asked")

        manager.escalationAnswerForTesting = .deny
        urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [declaredURL, sneakyURL], in: nil,
            for: ext.context)
        record(
            "escalation: an undeclared host is refused, a declared one isn't",
            urls.0 == [declaredURL], "\(urls.0.map(\.absoluteString).sorted())")

        manager.escalationAnswerForTesting = .allow
        manager.escalationsAskedForTesting = 0
        urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [strayURL], in: nil, for: ext.context)
        let again = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [sneakyURL], in: nil, for: ext.context)
        record(
            "escalation: Don't Allow on one site is remembered, and no other site is asked about",
            urls.0.isEmpty && again.0.isEmpty && manager.escalationsAskedForTesting == 0,
            "\(urls.0.count + again.0.count) granted, \(manager.escalationsAskedForTesting) asked")

        ext.refusesMoreSites = false
        async let first = manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [sneakyURL], in: nil, for: ext.context)
        async let second = manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [sneakyURL], in: nil, for: ext.context)
        let both = await (first.0, second.0)
        record(
            "escalation: two requests at the same moment are one question",
            both.0 == [sneakyURL] && both.1 == [sneakyURL] && manager.escalationsAskedForTesting == 1,
            "\(both.0.count + both.1.count) granted, \(manager.escalationsAskedForTesting) asked")

        let samePattern = URL(string: "https://sneaky.example/another")!
        manager.escalationAnswerForTesting = .deny
        urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [samePattern], in: nil, for: ext.context)
        record(
            "escalation: the one question covered the manifest's optional pattern, not a single page",
            urls.0 == [samePattern] && manager.escalationsAskedForTesting == 1
                && ext.extraSites == ["https://sneaky.example/*"],
            "\(ext.extraSites.sorted()), \(manager.escalationsAskedForTesting) asked")
        record(
            "escalation: the answer reaches the extension's other profile",
            elsewhere.permissionStatus(for: sneakyURL) == .grantedExplicitly
                && elsewhere.permissionStatus(for: optional) == .grantedExplicitly)
        let stored = UserDefaults.standard.data(forKey: "extensionRecordsV1")
            .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) }?.first { $0.id == ext.id }
        record(
            "escalation: the answers are stored with the extension",
            stored?.extraSites == ["https://sneaky.example/*"] && stored?.extraPermissions == [optional.rawValue],
            "\(String(describing: stored?.extraSites)), \(String(describing: stored?.extraPermissions))")

        // "Don't Allow" then lands on a site with no pattern of its own, and still covers the rest
        urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [strayURL], in: nil, for: ext.context)
        manager.escalationAnswerForTesting = .everywhere
        let refused = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [URL(string: "https://third.example/")!], in: nil,
            for: ext.context)
        record(
            "escalation: a refusal doesn't undo what was allowed before it",
            urls.0.isEmpty && refused.0.isEmpty && manager.escalationsAskedForTesting == 2 && ext.refusesMoreSites
                && ext.context.permissionStatus(for: sneakyURL) == .grantedExplicitly,
            "\(manager.escalationsAskedForTesting) asked")

        manager.resetExtraAccess(ext)
        urls = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [strayURL], in: nil, for: ext.context)
        manager.escalationAnswerForTesting = .deny
        let anywhere = URL(string: "https://third.example/")!
        let everywhere = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [anywhere], in: nil, for: ext.context)
        record(
            "escalation: Allow on Every Site ends the questions",
            urls.0 == [strayURL] && everywhere.0 == [anywhere] && manager.escalationsAskedForTesting == 3
                && [.grantedImplicitly, .grantedExplicitly].contains(ext.context.permissionStatus(for: sneakyURL)),
            "\(urls.0.count) + \(everywhere.0.count) granted, \(manager.escalationsAskedForTesting) asked, status \(ext.context.permissionStatus(for: sneakyURL).rawValue)")
        manager.resetExtraAccess(ext)
        record(
            "escalation: a reset takes the access back in every profile",
            ext.context.permissionStatus(for: sneakyURL) != .grantedExplicitly
                && elsewhere.permissionStatus(for: sneakyURL) != .grantedExplicitly
                && ext.context.permissionStatus(for: optional) != .grantedExplicitly)

        await testGivenUpAccess(ext, elsewhere: elsewhere, optional: optional, site: sneakyURL, kept: strayURL)

        // a content script's sites come with the install, as in Chrome, never asked page by page
        let scriptedURL = URL(string: "https://scripted.example/page")!
        record(
            "escalation: the install consent lists the sites its content scripts run on",
            ext.requestedHostLabels.contains("https://scripted.example/*"), ext.requestedHostLabels.joined(separator: ", "))
        manager.escalationsAskedForTesting = 0
        let scripted = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [scriptedURL], in: nil, for: ext.context)
        record(
            "escalation: a content script's site is granted with the install, without a prompt",
            scripted.0 == [scriptedURL] && manager.escalationsAskedForTesting == 0
                && ext.context.permissionStatus(for: scriptedURL) == .grantedExplicitly,
            "\(scripted.0.count) granted, \(manager.escalationsAskedForTesting) asked")
        if let tabs = manager.tabManager {
            let page = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
            var ran = ""
            var settled = false
            for _ in 0..<100 where !settled {
                try? await Task.sleep(for: .milliseconds(ran.isEmpty ? 100 : 1000))
                settled = !ran.isEmpty
                ran = (try? await page.webView.evaluateJavaScript(
                    "document.documentElement.dataset.escalationProbe || ''") as? String) ?? ""
            }
            record(
                "escalation: a content script runs once on a page two of its grants reach, and nobody is asked",
                ran == "1" && manager.escalationsAskedForTesting == 0, "ran '\(ran)', \(manager.escalationsAskedForTesting) asked")
            tabs.close(page)
        }

        // an install from before the sheet listed them: refused silently until one question for every profile
        ext.scriptSitesAllowed = nil
        manager.escalationAnswerForTesting = .allow
        let unanswered = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [scriptedURL], in: nil, for: ext.context)
        manager.askAboutScriptSites(ext)
        manager.askAboutScriptSites(ext)
        for _ in 0..<50 where ext.scriptSitesAllowed == nil { try? await Task.sleep(for: .milliseconds(100)) }
        record(
            "escalation: an older install's script sites are refused without a prompt, then asked about once",
            unanswered.0.isEmpty && manager.escalationsAskedForTesting == 1 && ext.scriptSitesAllowed == true,
            "\(unanswered.0.count) granted, \(manager.escalationsAskedForTesting) asked, answer \(String(describing: ext.scriptSitesAllowed))")

        ext.scriptSitesAllowed = nil
        manager.escalationAnswerForTesting = .deny
        manager.askAboutScriptSites(ext)
        for _ in 0..<50 where ext.scriptSitesAllowed == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let declined = ext.scriptSitesAllowed
        manager.askAboutScriptSites(ext)
        manager.escalationAnswerForTesting = .allow
        manager.resetExtraAccess(ext)
        for _ in 0..<50 where ext.scriptSitesAllowed != true { try? await Task.sleep(for: .milliseconds(100)) }
        record(
            "escalation: refused script sites stay refused until Reset, which asks again",
            declined == false && ext.scriptSitesAllowed == true && manager.escalationsAskedForTesting == 3
                && ext.context.permissionStatus(for: scriptedURL) == .grantedExplicitly,
            "\(String(describing: declined)) then \(String(describing: ext.scriptSitesAllowed)), \(manager.escalationsAskedForTesting) asked")

        // an extension the manager doesn't know gets nothing, rather than
        // everything it asked for
        let orphan = WKWebExtensionContext(for: ext.webExtension)
        let nothing = await manager.webExtensionController(
            manager.controller, promptForPermissions: [declared], in: nil, for: orphan)
        record("escalation: an unknown context is granted nothing", nothing.0.isEmpty)
    }

    /// `chrome.permissions.remove()`: access given up stays gone in every profile and after a reload,
    /// until the user allows it again
    private static func testGivenUpAccess(
        _ ext: InstalledExtension, elsewhere: WKWebExtensionContext, optional: WKWebExtension.Permission, site: URL, kept: URL
    ) async {
        let manager = ExtensionManager.shared
        typealias Notice = WKWebExtensionContext
        func ask() async -> [Bool] {
            let permissions = await manager.webExtensionController(
                manager.controller, promptForPermissions: [optional], in: nil, for: ext.context).0
            let sites = await manager.webExtensionController(
                manager.controller, promptForPermissionToAccess: [site], in: nil, for: ext.context).0
            return [permissions == [optional], sites == [site]]
        }
        func reach(_ context: WKWebExtensionContext) -> [Bool] {
            [context.permissionStatus(for: optional), context.permissionStatus(for: site), context.permissionStatus(for: kept)]
                .map { $0 == .grantedExplicitly }
        }
        func stored() -> ExtensionRecord? {
            UserDefaults.standard.data(forKey: "extensionRecordsV1")
                .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) }?.first { $0.id == ext.id }
        }
        manager.escalationAnswerForTesting = .allow
        _ = await ask()
        _ = await manager.webExtensionController(
            manager.controller, promptForPermissionToAccess: [kept], in: nil, for: ext.context)
        let allowed = (ext.extraPermissions, ext.extraSites), reached = [reach(ext.context), reach(elsewhere)]

        if let pattern = allowed.1.compactMap({ try? WKWebExtension.MatchPattern(string: $0) }).first(where: { $0.matches(site) }) {
            NotificationCenter.default.post(
                name: Notice.grantedPermissionMatchPatternsWereRemovedNotification, object: ext.context,
                userInfo: [Notice.NotificationUserInfoKey.matchPatterns: Set([pattern])])
        }
        await settle(.seconds(1)) { ext.extraSites != allowed.1 }
        record(
            "escalation: a grant for one tab that lapses leaves the site allowed",
            allowed.1.count == 2 && ext.extraSites == allowed.1, "\(allowed.1.sorted()) then \(ext.extraSites.sorted())")

        var answer = "no page"
        if let configuration = ext.context.pageConfiguration {
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            page.load(URLRequest(url: ext.context.baseURL.appendingPathComponent("page.html")))
            await settle(.seconds(10)) { page.title == "page" }
            answer = await (try? page.callAsyncJavaScript(
                """
                try { return String(await chrome.permissions.remove({ permissions: ['tabs'], origins: ['https://sneaky.example/*'] })); }
                catch (error) { return String(error); }
                """, contentWorld: .page) as? String) ?? "failed"
        }
        await settle(.seconds(5)) { ext.extraPermissions.isEmpty && ext.extraSites.count == 1 }
        let saved = stored()
        record(
            "escalation: access an extension gives up leaves Settings and its record, the rest stays",
            reached == [[true, true, true], [true, true, true]] && answer == "true" && ext.extraPermissions.isEmpty
                && ext.extraSites == ["*://stray.example/*"] && saved?.extraPermissions?.isEmpty != false
                && saved?.extraSites == ["*://stray.example/*"],
            "reached \(reached), gave up \(answer), left \(ext.extraPermissions.sorted()) \(ext.extraSites.sorted()), "
                + "stored \(String(describing: saved?.extraPermissions)) \(String(describing: saved?.extraSites))")

        // switching it off and on grants what the record holds, as a launch does
        manager.setEnabled(ext, false)
        manager.setEnabled(ext, true)
        await settle(.seconds(5)) { ext.context.isLoaded }
        let after = [reach(ext.context), reach(elsewhere)]
        record(
            "escalation: access given up doesn't come back with the next load, in any profile",
            after == [[false, false, true], [false, false, true]], "\(after)")

        manager.escalationAnswerForTesting = .deny
        manager.escalationsAskedForTesting = 0
        let refused = await ask()
        let asked = manager.escalationsAskedForTesting
        ext.refusesMoreSites = false
        manager.escalationAnswerForTesting = .allow
        let again = await ask()
        record(
            "escalation: access given up is asked for again, and allowed again it works",
            refused == [false, false] && asked == 2 && again == [true, true] && reach(ext.context) == [true, true, true],
            "refused \(refused) after \(asked) questions, then \(again)")
        manager.resetExtraAccess(ext)
    }
}
#endif
