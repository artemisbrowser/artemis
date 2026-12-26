// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit
import os

extension SelfTest {
    /// what the compat bridge lets an extension do only with the user: downloads, side panel,
    /// proxy login, self-removal, optional permissions, notification sender, app links
    static func testExtensionBridgeGuards(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let bridge = ExtensionAPIBridge.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-guards-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let required = [
            "downloads", "notifications", "sidePanel", "tabCapture", "tts", "declarativeContent", "privacy",
            "system.cpu", "system.memory", "favicon", "tabs",
        ]
        let manifest: [String: Any] = [
            "manifest_version": 3, "version": "1.0",
            "name": "Guard Probe\n · Extension\u{202E}" + String(repeating: "x", count: 60),
            "background": ["service_worker": "bg.js"],
            "permissions": required, "optional_permissions": ["history", "topSites", "power"],
            "side_panel": ["default_path": "panel.html"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? "".write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>".write(
            to: root.appendingPathComponent("panel.html"), atomically: true, encoding: .utf8)

        let ext: InstalledExtension
        do { ext = try await extensions.installFromDisk(root) } catch {
            return record("bridge guards: probe extension installs", false, error.localizedDescription)
        }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true)
        let context = ext.context
        await settle(.seconds(10)) { context.isLoaded }
        func call(_ message: [String: Any], in context: WKWebExtensionContext = context) async -> [String: Any] {
            await bridge.handle(message, for: context) ?? [:]
        }

        let consent = ext.consentLines
        let rows = [
            "Change the volume of tabs it can use", "Speak text aloud", "Change its button depending on the page you're on",
            "Change Artemis's privacy settings", "See your Mac's processor", "See your Mac's memory",
            "See the icons of sites you've visited",
        ]
        record(
            "bridge guards: the consent sheet lists every permission the bridge honours, and no optional one",
            rows.allSatisfy(consent.contains) && !ext.requestedPermissionLabels.contains("history"),
            consent.joined(separator: " | "))

        let suffix = " · Extension"
        let sender = ExtensionAPIBridge.sender(of: context)
        let shownName = sender.hasSuffix(suffix) ? String(sender.dropLast(suffix.count)) : ""
        record(
            "bridge guards: a notification ends with Artemis's own suffix, which the extension's name can't cut or fake",
            !shownName.isEmpty && shownName.count <= 40
                && !sender.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) },
            sender.debugDescription)

        let earlier = Set(DownloadManager.shared.items.map(\.id))
        let fileName = "selftest-guard-\(UUID().uuidString).txt"
        let downloaded = await call([
            "artemisCompat": "downloads.download", "filename": fileName,
            "bytesBase64": Data("guard".utf8).base64EncodedString(),
        ])
        let item = DownloadManager.shared.items.first { !earlier.contains($0.id) }
        let file = item?.destination
        let quarantined = file.map { getxattr($0.path, "com.apple.quarantine", nil, 0, 0, 0) > 0 } ?? false
        let folder = file?.deletingLastPathComponent().resolvingSymlinksInPath().path
        let shelved = DownloadManager.shared.shelf.contains { $0.id == item?.id }
        record(
            "bridge guards: an extension's own bytes land where a user download would, on the shelf, quarantined",
            downloaded["ok"] as? Bool == true && folder == DownloadManager.defaultFolder.resolvingSymlinksInPath().path
                && shelved && quarantined,
            "\(downloaded) in \(folder ?? "nothing"), shelved \(shelved), quarantined \(quarantined)")
        if let item { DownloadManager.shared.remove(item) }
        if let file { try? FileManager.default.removeItem(at: file) }

        let named = Set(DownloadManager.shared.items.map(\.id))
        _ = await call(["artemisCompat": "downloads.download", "filename": "", "bytesBase64": Data("guard".utf8).base64EncodedString()])
        let nameless = DownloadManager.shared.items.first { !named.contains($0.id) }
        let fallback = nameless?.destination?.lastPathComponent
        record(
            "bridge guards: an extension's download with an empty file name names none, so the fallback name stands",
            fallback?.hasPrefix("download") == true, fallback ?? "nothing saved")
        if let nameless { DownloadManager.shared.remove(nameless) }
        if let file = nameless?.destination { try? FileManager.default.removeItem(at: file) }

        // made while an incognito window is in front: kept no longer than the window, its source unrecorded
        let inFront = ExtensionAPIBridge.inPrivateWindow
        ExtensionAPIBridge.inPrivateWindow = { true }
        Diagnostics.privateWindows.withLock { $0 += 1 }
        let unseen = Set(DownloadManager.shared.items.map(\.id))
        let privately = await call([
            "artemisCompat": "downloads.download", "filename": "selftest-guard-\(UUID().uuidString).txt",
            "bytesBase64": Data("guard".utf8).base64EncodedString(),
        ])
        ExtensionAPIBridge.inPrivateWindow = inFront
        let hidden = DownloadManager.shared.items.first { !unseen.contains($0.id) }
        Diagnostics.privateWindows.withLock { $0 -= 1 }
        let source = (try? hidden?.destination?.resourceValues(forKeys: [.quarantinePropertiesKey]))?
            .quarantineProperties?[kLSQuarantineDataURLKey as String]
        record(
            "bridge guards: an extension's bytes saved while incognito is in front are private, with no source kept",
            privately["ok"] as? Bool == true && hidden?.isPrivate == true && source == nil,
            "\(privately), private \(String(describing: hidden?.isPrivate)), source \(String(describing: source))")
        if let hidden { DownloadManager.shared.remove(hidden) }
        if let file = hidden?.destination { try? FileManager.default.removeItem(at: file) }

        // both refusals before any gesture: one lasts 5 s
        let unpressed = await call(["artemisCompat": "sidePanel.open"])
        let ungranted = await call(["artemisCompat": "history.search", "text": ""])
        let refused = await call(["artemisCompat": "permissions.request", "names": ["history"]])
        bridge.gestured(context)
        let pressed = await call(["artemisCompat": "sidePanel.open"])
        _ = await call(["artemisCompat": "sidePanel.close"])
        record(
            "bridge guards: sidePanel.open needs the user's action on that extension, as in Chrome",
            unpressed["ok"] as? Bool == false && (unpressed["error"] as? String)?.contains("user gesture") == true
                && pressed["ok"] as? Bool == true,
            "without \(unpressed), with \(pressed)")

        let removal = ExtensionAPIBridge.confirmsRemoval
        var asked = 0
        ExtensionAPIBridge.confirmsRemoval = { _ in asked += 1; return false }
        let first = await call(["artemisCompat": "management.uninstallSelf"])
        let second = await call(["artemisCompat": "management.uninstallSelf"])
        ExtensionAPIBridge.confirmsRemoval = removal
        record(
            "bridge guards: once the user keeps an extension, its next uninstallSelf is refused unasked",
            first["ok"] as? Bool == false && second["ok"] as? Bool == false && asked == 1
                && extensions.installed.contains { $0 === ext },
            "asked \(asked)")

        let answer = extensions.escalationAnswerForTesting
        extensions.escalationAnswerForTesting = .allow
        bridge.gestured(context)
        let granted = await call(["artemisCompat": "permissions.request", "names": ["history", "tts"]])
        let added = ext.extraPermissions
        let held = await call(["artemisCompat": "permissions.contains", "names": ["history"]])
        let other = await call(["artemisCompat": "permissions.contains", "names": ["topSites"]])
        let unlisted = await call(["artemisCompat": "permissions.request", "names": ["cookies"]])
        extensions.escalationAnswerForTesting = answer
        record(
            "bridge guards: an optional permission works once the user grants it, and not before",
            ungranted["items"] as? [Any] != nil && (ungranted["items"] as? [Any])?.isEmpty == true
                && refused["error"] != nil && granted["ok"] as? Bool == true && held["ok"] as? Bool == true
                && ExtensionData.declares("history", context) && other["ok"] as? Bool == false
                && !ExtensionData.declares("topSites", context) && unlisted["error"] != nil,
            "before \(refused), granted \(granted), topSites \(other), unlisted \(unlisted)")
        record(
            "bridge guards: asked for with one it requires, only the optional permission counts as allowed since the install",
            added == ["history"], "\(added.sorted())")

        ext.extraPermissions.insert("power")
        _ = await call(["artemisCompat": "power.requestKeepAwake", "level": "system"])
        let awake = powerAssertions(named: "Guard Probe")

        var gaveUp = "no page"
        if let configuration = context.pageConfiguration {
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            page.load(URLRequest(url: context.baseURL.appendingPathComponent("panel.html")))
            await settle(.seconds(10)) { !page.isLoading && page.url != nil }
            gaveUp = await (try? page.callAsyncJavaScript(
                """
                const remove = async (name) => {
                  try { return String(await chrome.permissions.remove({ permissions: [name] })); } catch (error) { return "refused"; }
                };
                const seen = () => typeof chrome.history;
                for (let tries = 0; tries < 50 && !chrome.history; tries++) await new Promise((done) => setTimeout(done, 100));
                return [seen(), await remove("history"), seen(), await remove("power"), await remove("tts")].join(" ");
                """, contentWorld: .page) as? String) ?? "failed"
        }
        let left = await call(["artemisCompat": "permissions.contains", "names": ["history"]])
        record(
            "bridge guards: an optional permission the extension gives up is gone, a required one stays",
            gaveUp == "object true undefined true refused" && left["ok"] as? Bool == false && ext.extraPermissions.isEmpty
                && ExtensionData.declares("tts", context),
            "\(gaveUp), held \(left), left \(ext.extraPermissions.sorted())")
        let asleep = powerAssertions(named: "Guard Probe")
        record(
            "bridge guards: an extension that gives up the power permission keeps the Mac awake no longer",
            awake == ["PreventUserIdleSystemSleep"] && asleep.isEmpty, "\(awake), then \(asleep)")
        extensions.resetExtraAccess(ext)

        let scratch = manager.createProfile(name: "SelfTest Bridge Guards", icon: "puzzlepiece")
        let scratchTab = manager.newTab(
            url: nil, configuration: BrowserTab.defaultConfiguration(dataStore: scratch.dataStore), select: false)
        defer {
            manager.close(scratchTab)
            manager.deleteProfile(scratch)
        }
        extensions.setEnabled(ext, true, in: scratch.id)
        let elsewhere = ext.context(in: scratch.id)
        await settle(.seconds(10)) { elsewhere.isLoaded }
        _ = await call(["artemisCompat": "sidePanel.configure", "path": "elsewhere.html"])
        let here = await call(["artemisCompat": "sidePanel.state"])
        let there = await call(["artemisCompat": "sidePanel.state"], in: elsewhere)
        record(
            "bridge guards: side panel settings are kept per profile",
            elsewhere.isLoaded && here["path"] as? String == "elsewhere.html" && there["path"] as? String == "panel.html",
            "loaded \(elsewhere.isLoaded), here \(here["path"] ?? "nil"), there \(there["path"] ?? "nil")")

        let proxies = ExtensionProxyBridge.shared
        let vpn: [String: Any] = [
            "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "https", "host": "vpn.selftest.example", "port": 443]],
        ]
        _ = await proxies.handle(["artemisCompat": "setting.set", "name": "proxy", "value": vpn], from: "selftest-owner", in: scratch.id)
        let stranger = await proxies.handle(
            ["artemisCompat": "proxy.credentials", "username": "intruder", "password": "x"], from: "selftest-other", in: scratch.id)
        let owner = await proxies.handle(
            ["artemisCompat": "proxy.credentials", "username": "owner", "password": "x"], from: "selftest-owner", in: scratch.id)
        proxies.release(owner: "selftest-owner", in: scratch.id)
        record(
            "bridge guards: only the extension whose proxy is on may log in to it",
            stranger["ok"] == nil && owner["ok"] as? Bool == true, "stranger \(stranger), owner \(owner)")

        // app links: a load an extension starts neither rides the site's "always open" nor counts as a press
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        let blank = manager.newTab(url: nil, select: false)
        var made: [BrowserTab] = []
        defer {
            for page in [tab, blank] + made { manager.close(page) }
            manager.selectedTabID = previous
        }
        let site = "launch.selftest.example", mail = "mailto:someone@selftest.example"
        tab.webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://\(site)/"))
        await settle(.seconds(6)) { !tab.webView.isLoading }
        let handOver = ExternalSchemes.open
        var opened: [String] = []
        ExternalSchemes.open = { opened.append($0.absoluteString) }
        defer { ExternalSchemes.open = handOver }
        ExternalSchemes.allow(site: site, scheme: "mailto", in: Profile.defaultID)
        defer { ExternalSchemes.forgetAll(in: Profile.defaultID) }
        /// what an app link left: the question on `page`, if any, answered no
        func outcome(on page: BrowserTab) async -> PageDialogRequest? {
            await settle(.seconds(2)) { !opened.isEmpty || page.pendingDialog != nil }
            let asked = page.pendingDialog
            if asked != nil { page.answerDialog(false) }
            return asked
        }

        try? await tab.loadURL(URL(string: mail)!, for: context)
        let question = await outcome(on: tab)
        record(
            "bridge guards: an extension's load of an app link asks, naming the site, with nothing to trust",
            opened.isEmpty && question?.host == site && question?.checkbox == nil,
            "opened \(opened), asked by \(question?.host ?? "nobody"), checkbox \(String(describing: question?.checkbox))")

        _ = try? await tab.webView.evaluateJavaScript("location.href = '\(mail)'")
        let spent = await outcome(on: tab)
        record(
            "bridge guards: an extension's load leaves no launch owed for the page to spend",
            opened.isEmpty && spent == nil, "opened \(opened), asked \(spent != nil)")

        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.evaluateJavaScript("location.href = '\(mail)'")
        _ = await outcome(on: tab)
        record(
            "bridge guards: a press on the page still opens the app its site is trusted with",
            opened == [mail], "opened \(opened)")
        opened = []

        if let server = LiveLoopback(reply: { _, _ in
            let page = "<html><body><script>setTimeout(() => location.href = '\(mail)', 300)</script></body></html>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
        }) {
            defer { server.close() }
            await pressNatively(on: tab.webView)
            try? await tab.loadURL(URL(string: "http://127.0.0.1:\(server.port)/next")!, for: context)
            let leftover = await outcome(on: tab)
            record(
                "bridge guards: a press made before an extension's load is not spent by the page it loads",
                opened.isEmpty && leftover?.checkbox != .rememberChoice && !server.heads.isEmpty,
                "opened \(opened), asked \(leftover != nil), served \(server.heads.count)")
        } else {
            record("bridge guards: a press made before an extension's load is not spent by the page it loads", false, "no server")
        }

        try? await blank.loadURL(URL(string: mail)!, for: context)
        let unnamed = await outcome(on: blank)
        made += [extensions.openTab(URL(string: mail), for: context, select: false)].compactMap { $0 }
        var created: PageDialogRequest?
        if let first = made.first { created = await outcome(on: first) }
        record(
            "bridge guards: an extension's app link with no site to name is refused unasked, in a new tab too",
            opened.isEmpty && unnamed == nil && made.count == 1 && created == nil,
            "opened \(opened), asked \(unnamed != nil) \(created != nil), tab \(made.count)")

        if let server = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 302 Found\r\nLocation: \(mail)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        }) {
            defer { server.close() }
            try? await tab.loadURL(URL(string: "http://127.0.0.1:\(server.port)/away")!, for: context)
            let redirected = await outcome(on: tab)
            record(
                "bridge guards: an extension's load redirected to an app link stays the extension's",
                opened.isEmpty && redirected?.checkbox == nil && !server.heads.isEmpty,
                "opened \(opened), asked by \(redirected?.host ?? "nobody"), served \(server.heads.count)")
        } else {
            record("bridge guards: an extension's load redirected to an app link stays the extension's", false, "no server")
        }
    }
}
#endif
