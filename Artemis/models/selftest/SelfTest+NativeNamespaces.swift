// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// namespaces WebKit has and the shim only adds members to
    private static let sharedNamespaces: Set<String> = [
        "action", "alarms", "browserAction", "commands", "contextMenus", "cookies", "declarativeNetRequest",
        "extension", "menus", "pageAction", "permissions", "runtime", "scripting", "storage", "tabs",
        "webNavigation", "webRequest", "windows",
    ]

    /// a namespace the shim fills that WebKit has too: the shim steps aside for it, and calls that
    /// still go to Artemis's bridge no longer agree with it
    static func recordNativeNamespaces() async {
        let gaps = Bundle.main.url(forResource: "compat-gaps", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let assigned = ExtensionCompat.compatJS.matches(of: #/\bapi\.([A-Za-z]+) = /#).map { String($0.1) }
        let filled = Set(assigned + gaps.keys.map { String($0.prefix { $0 != "." }) })
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-namespaces-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        /// what a page of an extension without the shim sees, nil when it has no API at all
        func offered(manifest version: Int, by controller: WKWebExtensionController) async -> Set<String>? {
            let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: [
                "manifest_version": version, "name": "Artemis Namespace Probe", "version": "1.0",
                "permissions": filled.sorted(), version == 2 ? "browser_action" : "action": [String: Any](),
                "side_panel": ["default_path": "page.html"], "sidebar_action": ["default_panel": "page.html"],
                "omnibox": ["keyword": "probe"],
            ] as [String: Any]).write(to: folder.appendingPathComponent("manifest.json"))
            try? "<!doctype html>".write(to: folder.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
            guard let package = try? await WKWebExtension(resourceBaseURL: folder) else { return nil }
            let context = WKWebExtensionContext(for: package)
            for name in filled { context.setPermissionStatus(.grantedExplicitly, for: .init(rawValue: name)) }
            guard (try? controller.load(context)) != nil, let configuration = context.webViewConfiguration else { return nil }
            defer { try? controller.unload(context) }
            let page = WKWebView(frame: .zero, configuration: configuration)
            page.load(URLRequest(url: context.baseURL.appendingPathComponent("page.html")))
            await settle(.seconds(10)) { !page.isLoading && page.url != nil }
            let seen = try? await page.callAsyncJavaScript(
                """
                const apis = [globalThis.chrome, globalThis.browser].filter(Boolean);
                if (!apis.length || apis.some((api) => api.__artemisCompat)) return null;
                return names.filter((name) => apis.some((api) => api[name] !== undefined));
                """, arguments: ["names": filled.sorted()], contentWorld: .page) as? [String]
            return seen.map(Set.init)
        }

        let ours = WebExtensionRuntime.controller(for: Profile.defaultID)
        let stock = WKWebExtensionController(configuration: .nonPersistent())
        for version in [2, 3] {
            let native = await offered(manifest: version, by: ours)
            let untouched = await offered(manifest: version, by: stock)
            let new = (native ?? []).subtracting(sharedNamespaces).sorted()
            record("shim: WebKit has none of the namespaces the shim fills (manifest v\(version))",
                native?.isSuperset(of: ["runtime", "storage", "tabs"]) == true && filled.contains("offscreen") && new.isEmpty,
                "now native: \(new); with WebKit's own settings: \((untouched ?? []).subtracting(sharedNamespaces).sorted()); "
                    + "\(filled.count) names, \(native?.count ?? -1) native")
        }
    }

    /// a click and a button press reach listeners added through `browser.notifications` alone
    static func recordBrowserNotifications() async {
        // ExtensionCompat keeps a background a worker when it listens for `install`; any other runs as a document
        await recordBrowserNotifications(background: "worker", #"self.addEventListener("install", () => self.skipWaiting());"#)
        await recordBrowserNotifications(background: "document", "")
    }

    private static func recordBrowserNotifications(background kind: String, _ opening: String) async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-browsernotes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let probe = """
            const place = location.pathname === "/page.html" ? "page"
              : typeof document === "undefined" ? "worker" : "document";
            const report = (what, detail) => chrome.runtime.sendNativeMessage("app.artemis.compat",
              { artemisCompat: "probe.report", where: "browsernotes \(kind) " + place, what, detail: String(detail) });
            (async () => {
              try {
                const notes = globalThis.browser.notifications;
                notes.onClicked.addListener((id) => report("clicked", id));
                notes.onButtonClicked.addListener((id, index) => report("pressed", id + " " + index));
                await notes.create(place, { type: "basic", title: "t", message: "m", buttons: [{ title: "Open" }] });
                report("ready", notes.onClicked === chrome.notifications.onClicked);
              } catch (e) { report("ready", "threw " + e.message); }
            })();
            """
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Browser Notification Probe", "version": "1.0",
                 "permissions": ["notifications"], "background": {"service_worker": "bg.js"}}
                """,
            "bg.js": opening + probe, "page.js": probe, "page.html": #"<!doctype html><script src="page.js"></script>"#,
        ]
        for (name, body) in files {
            try? body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let tabs = manager.tabManager, let ext = try? await manager.installFromDisk(root) else {
            return record("notifications: the browser.notifications probe installs", false)
        }
        defer { manager.remove(ext) }
        let heard = { (place: String, what: String) in
            ExtensionProxyBridge.shared.probeReports.filter {
                $0["where"] as? String == "browsernotes \(kind) " + place && $0["what"] as? String == what
            }.map { $0["detail"] as? String ?? "" }
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        await settle(.seconds(15)) { !heard(kind, "ready").isEmpty }
        let context = ext.context(in: Profile.defaultID)
        let url = context.baseURL.appendingPathComponent("page.html")
        let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
        defer { tabs.close(page) }
        page.load(url)
        await settle(.seconds(15)) { !heard("page", "ready").isEmpty }
        let prefix = "extension/" + ExtensionAPIBridge.key(of: context, in: Profile.defaultID) + "/"
        _ = ExtensionAPIBridge.shared.notificationResponded(prefix + "body", clicked: true)
        _ = ExtensionAPIBridge.shared.notificationResponded(prefix + "button", clicked: false, button: 0)
        for place in [kind, "page"] {
            await settle(.seconds(5)) { !heard(place, "clicked").isEmpty && !heard(place, "pressed").isEmpty }
            let (clicked, pressed) = (heard(place, "clicked"), heard(place, "pressed"))
            record("notifications: a click and a button press reach listeners on browser.notifications (\(place)\(place == kind ? "" : " beside a \(kind)"))",
                clicked == ["body"] && pressed == ["button 0"],
                "clicked \(clicked) pressed \(pressed), same event as chrome's: \(heard(place, "ready"))")
        }
    }
}
#endif
