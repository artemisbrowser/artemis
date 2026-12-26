// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import WebKit

extension SelfTest {
    /// scripts an extension registered run on the sites it may reach now: on one allowed since, and no
    /// longer on one taken back, whether the user or the extension gives it up
    static func testUserScriptSites() async {
        let manager = ExtensionManager.shared, profile = manager.currentProfile
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-scriptsites-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Script Sites Probe", "version": "1.0", "permissions": ["userScripts"],
            "host_permissions": ["https://declared.selftest.example/*"], "optional_host_permissions": ["http://127.0.0.1/*"],
            "background": ["service_worker": "background.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? """
            chrome.userScripts.register([{ id: "mine", matches: ["<all_urls>"], js: [{ code: "document.documentElement.dataset.mine = 1;" }] }]);
            """.write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try? "<!doctype html><title>page</title>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let server = LiveLoopback(reply: { _, _ in
            let body = "<!doctype html><title>site</title>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        }) else { return record("user script sites: a server", false) }
        defer { server.close() }
        guard let ext = try? await manager.installFromDisk(root),
            let site = try? WKWebExtension.MatchPattern(string: "http://127.0.0.1/*")
        else { return record("user script sites: the probe installs", false) }
        defer {
            manager.escalationAnswerForTesting = nil
            manager.remove(ext)
        }
        manager.setEnabled(ext, true)
        let context = ext.context(in: profile)
        let registry = ExtensionInstaller.resourceURL(forStoredID: ext.id)?.appendingPathComponent("__artemis/userscripts/registry.json")
        await settle(.seconds(20)) {
            context.isLoaded && registry.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.contains("\"mine\"") == true
        }

        func ran(_ script: String = scriptMarks) async -> String { await scriptsRun(on: server, in: profile, reading: script) }
        func register() -> Bool {
            UserScriptWorld.contentScript(
                "contentScripts.register", ["id": "listed", "code": "document.documentElement.dataset.listed = 1;", "matches": ["*://*/*"]],
                for: context, in: profile)["ok"] as? Bool == true
        }
        func allow() async {
            manager.escalationAnswerForTesting = .allow
            _ = await manager.webExtensionController(
                WebExtensionRuntime.controller(for: profile), promptForPermissionMatchPatterns: [site], in: nil, for: context)
            await settle { ext.extraSites.contains(site.string) }
        }

        let early = register(), before = await ran()
        await allow()
        let allowed = await ran()
        record(
            "user script sites: a script runs on a site allowed after it was registered",
            early && before.isEmpty && allowed == "listed mine", "registered \(early), before [\(before)], after [\(allowed)]")

        // built afresh with the site allowed, so what follows doesn't rest on the check above
        UserScriptWorld.sync(context, in: profile)
        _ = register()
        let rebuilt = await ran()
        manager.resetExtraAccess(ext)
        let reset = await ran()
        record(
            "user script sites: Reset takes every script off the site", rebuilt == "listed mine" && reset.isEmpty,
            "before [\(rebuilt)], after [\(reset)]")

        for step in 0..<8 {
            _ = UserScriptWorld.contentScript(
                "contentScripts.register",
                [
                    "id": "step\(step)", "matches": ["*://*/*"],
                    "code": "const page = document.documentElement; page.lang += '\(step)';",
                ], for: context, in: profile)
        }
        await allow()
        let order = await ran("document.documentElement.lang")
        record("user script sites: registered scripts keep their order when the sites change", order == "01234567", order)
        UserScriptWorld.sync(context, in: profile)
        _ = register()
        let again = await ran()
        var gaveUp = "no page"
        if let configuration = context.pageConfiguration {
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            page.load(URLRequest(url: context.baseURL.appendingPathComponent("page.html")))
            await settle(.seconds(10)) { page.title == "page" }
            gaveUp = await (try? page.callAsyncJavaScript(
                "return String(await chrome.permissions.remove({ origins: ['http://127.0.0.1/*'] }));", contentWorld: .page) as? String) ?? "failed"
        }
        let given = await ran()
        record(
            "user script sites: a site the extension gives up loses its scripts", again == "listed mine" && gaveUp == "true" && given.isEmpty,
            "before [\(again)], gave up \(gaveUp), after [\(given)]")

        // one it can't do without, saved among the answers since the install
        ext.extraSites = []
        context.setPermissionStatus(.grantedExplicitly, for: site)
        UserScriptWorld.sync(context, in: profile)
        let running = await ran()
        ext.extraPermissions = ["userScripts"]
        manager.resetExtraAccess(ext)
        let kept = await ran()
        record(
            "user script sites: Reset leaves the scripts of an extension that requires the permission",
            running.contains("mine") && kept.contains("mine"), "before [\(running)], after [\(kept)]")

        manager.setEnabled(ext, false)
        await testOptionalUserScripts(server: server)
        await testScriptsOfOlderShims(server: server)
    }

    private static let scriptMarks = "Object.keys(document.documentElement.dataset).sort().join(' ')"

    /// what the scripts of a fresh page of the site left on it, as `script` reads it, once it is `wanted` or 5 s have passed
    private static func scriptsRun(
        on server: LiveLoopback, in profile: UUID, isPrivate: Bool = false, until wanted: String? = nil,
        reading script: String = scriptMarks
    ) async -> String {
        try? await Task.sleep(for: .milliseconds(300))
        let page = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 200, height: 200),
            configuration: BrowserTab.defaultConfiguration(
                dataStore: isPrivate ? ProfileStore.makePrivate(parent: profile) : ProfileStore.dataStore(for: profile)))
        page.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/")!))
        await settle(.seconds(10)) { page.title == "site" && !page.isLoading }
        var left = "no page"
        for _ in 0..<50 {
            left = await (try? page.evaluateJavaScript(script) as? String) ?? "no page"
            if wanted == nil || left == wanted { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return left
    }

    /// `userScripts` asked for later: given up or taken back it stops the scripts of both worlds, and allowed again
    /// they run as before, heard by the page that listened all along
    private static func testOptionalUserScripts(server: LiveLoopback) async {
        let manager = ExtensionManager.shared, profile = manager.currentProfile
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-optionalscripts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Optional Scripts Probe", "version": "1.0", "permissions": ["scripting"],
            "optional_permissions": ["userScripts"], "host_permissions": ["http://127.0.0.1/*"],
            "optional_host_permissions": ["*://*/*"], "background": ["service_worker": "background.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? "".write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try? "<!doctype html><head><title>page</title></head>".write(
            to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await manager.installFromDisk(root), let everywhere = try? WKWebExtension.MatchPattern(string: "*://*/*")
        else { return record("user script permission: the probe installs", false) }
        defer {
            manager.escalationAnswerForTesting = nil
            manager.remove(ext)
        }
        manager.setEnabled(ext, true)
        manager.setAllowsIncognito(ext, true)
        let context = ext.context(in: profile)
        await settle(.seconds(10)) { context.isLoaded }
        guard let configuration = context.pageConfiguration else { return record("user script permission: a page of its own", false) }
        var page: WKWebView? = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
        page?.load(URLRequest(url: context.baseURL.appendingPathComponent("page.html")))
        await settle(.seconds(10)) { page?.title == "page" }
        func run(_ script: String) async -> String {
            await (try? page?.callAsyncJavaScript(
                "try { \(script) } catch (error) { return String(error); }", contentWorld: .page) as? String) ?? "failed"
        }
        func request() async -> String {
            manager.escalationAnswerForTesting = .allow
            ExtensionAPIBridge.shared.gestured(context)
            return await run("return String(await chrome.permissions.request({ permissions: ['userScripts'] }));")
        }

        _ = await run(
            "chrome.runtime.onUserScriptMessage.addListener((message, sender, reply) => { reply('heard'); return true; }); return '';")
        let asked = await request()
        let registered = await run(
            """
            await chrome.userScripts.configureWorld({ messaging: true });
            const mark = "document.documentElement.dataset.";
            await chrome.userScripts.register([
              { id: "main", world: "MAIN", matches: ["<all_urls>"], js: [{ code: mark + "main = 1;" }] },
              { id: "own", matches: ["<all_urls>"],
                js: [{ code: mark + "own = 1; chrome.runtime.sendMessage('hi').then((heard) => { if (heard) " + mark + "reply = 1; });" }] },
            ]);
            return "yes";
            """)
        let all = "main own reply"
        let first = await scriptsRun(on: server, in: profile, until: all)
        record(
            "user script permission: allowed later, scripts of both worlds run and a page that listened before hears them",
            asked == "true" && registered == "yes" && first == all, "asked \(asked), registered \(registered), ran [\(first)]")

        let gaveUp = await run("return String(await chrome.permissions.remove({ permissions: ['userScripts'] }));")
        // WebKit gives an incognito window's first page every script it still holds
        let none = await scriptsRun(on: server, in: profile), hidden = await scriptsRun(on: server, in: profile, isPrivate: true)
        record(
            "user script permission: given up, the scripts of both worlds are off once the call returns",
            first == all && gaveUp == "true" && none.isEmpty && hidden.isEmpty,
            "gave up \(gaveUp), ran [\(none)], incognito [\(hidden)]")

        let again = await request(), back = await scriptsRun(on: server, in: profile, until: all)
        let hiddenBack = await scriptsRun(on: server, in: profile, isPrivate: true, until: all)
        record(
            "user script permission: allowed again, they run and are heard as before",
            again == "true" && back == all && hiddenBack == all, "asked \(again), ran [\(back)], incognito [\(hiddenBack)]")

        let turns = "['main', 'changed'].map((name) => document.documentElement.dataset[name] || '-').join(' ')"
        func ran() async -> [String] {
            [await scriptsRun(on: server, in: profile, reading: turns),
                await scriptsRun(on: server, in: profile, isPrivate: true, reading: turns)]
        }
        let changed = await run(
            """
            const code = "const marks = document.documentElement.dataset; marks.changed = +(marks.changed || 0) + 1;";
            await chrome.userScripts.update([{ id: "main", js: [{ code }] }]);
            return "yes";
            """)
        let updated = await ran()
        let dropped = await run("await chrome.userScripts.unregister({ ids: ['main'] }); return 'yes';"), without = await ran()
        record(
            "user script permission: a page's-world script changed runs its new code once, and taken off runs no more",
            changed == "yes" && updated == ["- 1", "- 1"] && dropped == "yes" && without == ["- -", "- -"],
            "changed \(changed) \(updated), taken off \(dropped) \(without)")
        _ = await run(
            """
            await chrome.userScripts.register([{ id: "main", world: "MAIN", matches: ["<all_urls>"],
              js: [{ code: "document.documentElement.dataset.main = 1;" }] }]);
            return "yes";
            """)

        // all sites, allowed and given up: the site it was installed with stays
        _ = await manager.webExtensionController(
            WebExtensionRuntime.controller(for: profile), promptForPermissionMatchPatterns: [everywhere], in: nil, for: context)
        let site = URL(string: "http://127.0.0.1:\(server.port)/")!, other = URL(string: "https://stray.selftest.example/")!
        // WebKit calls a site under an all-sites grant implicitly granted
        func reach() -> [Bool] {
            [site, other].map { [.grantedImplicitly, .grantedExplicitly].contains(context.permissionStatus(for: $0)) }
        }
        await settle { ext.extraSites.contains(everywhere.string) }
        let wide = reach(), narrowed = await run("return String(await chrome.permissions.remove({ origins: ['*://*/*'] }));")
        await settle(.seconds(5)) { ext.extraSites.isEmpty && reach() == [true, false] }
        record(
            "user script permission: giving up all sites leaves the site it was installed with",
            wide == [true, true] && narrowed == "true" && ext.extraSites.isEmpty && reach() == [true, false],
            "\(wide), gave up \(narrowed), then \(reach()), left \(ext.extraSites.sorted())")

        page = nil
        // the site it was installed with, whatever the checks above left
        ext.extraSites = []
        for pattern in ext.consentedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
        UserScriptWorld.sync(context, in: profile)
        let before = await scriptsRun(on: server, in: profile)
        manager.resetExtraAccess(ext)
        var after = "not run"
        for _ in 0..<10 {
            after = await scriptsRun(on: server, in: profile)
            if after.isEmpty { break }
            try? await Task.sleep(for: .seconds(1))
        }
        record(
            "user script permission: Reset stops the scripts of both worlds with no page of the extension open",
            before.contains("main own") && after.isEmpty, "before [\(before)], after [\(after)]")
    }

    /// WebKit keeps the registrations of shims that ran page's-world scripts through it: once the package is patched
    /// again those run nothing, and what the extension registered itself stays
    private static func testScriptsOfOlderShims(server: LiveLoopback) async {
        let manager = ExtensionManager.shared, profile = manager.currentProfile, fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("selftest-oldscripts-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let count = { (name: String) in
            "document.documentElement.dataset.\(name) = +(document.documentElement.dataset.\(name) || 0) + 1;"
        }
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Old Scripts Probe", "version": "1.0", "permissions": ["scripting", "userScripts"],
            "host_permissions": ["http://127.0.0.1/*"], "background": ["service_worker": "background.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        for (name, text) in [
            "background.js": """
                chrome.userScripts.register([{ id: "main", world: "MAIN", matches: ["<all_urls>"], js: [{ code: "\(count("main"))" }] }])
                  .catch(() => {});
                """,
            "theirs.js": count("theirs"), "page.html": "<!doctype html><title>page</title>",
        ] { try? text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        guard let id = try? await manager.installFromDisk(root).id, let package = ExtensionInstaller.resourceURL(forStoredID: id)
        else { return record("old user scripts: the probe installs", false) }
        var ext: InstalledExtension? { manager.installed.first { $0.id == id } }
        defer { if let ext { manager.remove(ext) } }
        if let ext {
            manager.setEnabled(ext, true)
            manager.setAllowsIncognito(ext, true)
        }
        let scripts = package.appendingPathComponent("__artemis/userscripts"), old = package.appendingPathComponent("__artemis/user")
        await settle(.seconds(20)) { fm.fileExists(atPath: scripts.appendingPathComponent("registry.json").path) }
        func ask(_ script: String) async -> String {
            guard let context = ext?.context(in: profile), let configuration = context.pageConfiguration else { return "no page" }
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            page.load(URLRequest(url: context.baseURL.appendingPathComponent("page.html")))
            await settle(.seconds(10)) { page.title == "page" }
            return await (try? page.callAsyncJavaScript(
                "try { \(script) } catch (error) { return String(error); }", contentWorld: .page) as? String) ?? "failed"
        }
        let listed = "return (await chrome.scripting.getRegisteredContentScripts()).map((script) => script.id).sort().join(' ');"
        let marks = "Object.entries(document.documentElement.dataset).sort().map((mark) => mark.join('')).join(' ')"

        try? fm.copyItem(at: scripts, to: old)
        let file = (try? fm.contentsOfDirectory(atPath: old.path))?.first { $0.hasSuffix(".js") } ?? "none"
        let held = await ask(
            """
            const all = { matches: ["<all_urls>"], world: "MAIN", persistAcrossSessions: true };
            await chrome.scripting.registerContentScripts([
              { ...all, id: "artemis-user:main", js: ["__artemis/user/\(file)"] }, { ...all, id: "theirs", js: ["theirs.js"] }]);
            \(listed)
            """)
        let twice = await scriptsRun(on: server, in: profile, reading: marks)

        try? fm.removeItem(at: scripts)
        let manifest = package.appendingPathComponent("manifest.json")
        if var stored = (try? Data(contentsOf: manifest)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
            stored[ExtensionCompat.markerKey] = ExtensionCompat.shimVersion - 1
            try? JSONSerialization.data(withJSONObject: stored).write(to: manifest)
        }
        await manager.relaunchForTesting(id)
        await settle(.seconds(10)) { ext?.context(in: profile).isLoaded == true }
        let once = [
            await scriptsRun(on: server, in: profile, reading: marks),
            await scriptsRun(on: server, in: profile, isPrivate: true, reading: marks),
        ]
        var left = ""
        for _ in 0..<20 where left != "theirs" {
            left = await ask(listed)
            if left != "theirs" { try? await Task.sleep(for: .milliseconds(500)) }
        }
        record(
            "old user scripts: one an older shim registered runs once after the update, and the extension's own registration stays",
            held == "artemis-user:main theirs" && twice == "main2 theirs1" && once == ["main1 theirs1", "main1 theirs1"] && left == "theirs",
            "held [\(held)], before [\(twice)], after \(once), left [\(left)]")
    }
}
#endif
