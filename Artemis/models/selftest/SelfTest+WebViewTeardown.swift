// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

/// when each test page last asked the loopback server for its picture
private nonisolated final class Pings: @unchecked Sendable {
    private let lock = NSLock()
    private var last: [String: ContinuousClock.Instant] = [:]
    func note(_ who: String) { lock.withLock { last[who] = .now } }
    func quiet(_ who: String, for time: Duration) -> Bool { lock.withLock { last[who].map { .now - $0 > time } ?? false } }
    func heard(_ who: String) -> Bool { lock.withLock { last[who] != nil } }
}

private struct EditorSwitch: View {
    @Observable final class Model { var language: String? = "css"; var text = "a { }" }
    let source: String
    @Bindable var model: Model
    var body: some View {
        if let language = model.language {
            BoostCodeEditor(source: source, language: language, text: $model.text).id(language)
        } else {
            Color.clear
        }
    }
}

extension SelfTest {
    /// a closed page outside the tabs stops running and lets go of its web view, as a closed tab's does
    static func testWebViewTeardown(manager: TabManager) async {
        let pings = Pings()
        guard
            let server = LiveLoopback(reply: { path, port in
                let who = path.split(separator: "?")[0].split(separator: "/").last.map(String.init) ?? ""
                if path.hasPrefix("/hang/") { Thread.sleep(forTimeInterval: 20) }
                if path.hasPrefix("/ping/") { pings.note(who) }
                let away = path.hasPrefix("/redirect/") ? "setTimeout(() => location = 'https://teardown.invalid/?code=7', 1200);" : ""
                let page = path.hasPrefix("/page/") || path.hasPrefix("/redirect/")
                let body = Data((page ? "<!doctype html><title>t</title><input autofocus><script>\(away)setInterval(() => "
                    + "{ new Image().src = '/ping/\(who)?' + Math.random() }, 200)</script>" : "").utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("teardown: a loopback server starts", false) }
        defer { server.close() }
        NSApp.activate(ignoringOtherApps: true)
        BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)

        var views: [(String, () -> WKWebView?)] = []
        func closed(_ name: String, _ who: String?, _ view: () -> WKWebView?, after close: () async -> Void) async {
            await settle(.seconds(8)) { who.map(pings.heard) ?? (view()?.isLoading == false) }
            try? await Task.sleep(for: .milliseconds(600))
            weak var held = autoreleasepool { view() }
            views.append((name, { [weak held] in held }))
            let pid = autoreleasepool { held?.spiValue(forKey: "_webProcessIdentifier") as? pid_t ?? 0 }
            let ran = held != nil && pid > 0 && who.map(pings.heard) != false
            await close()
            let start = ContinuousClock.now
            var times: [String: Duration] = [:]
            await settle(.seconds(12)) {
                if held == nil, times["view"] == nil { times["view"] = .now - start }
                if who.map({ pings.quiet($0, for: .seconds(2)) }) != false, times["page"] == nil { times["page"] = .now - start }
                if kill(pid, 0) != 0, times["process"] == nil { times["process"] = .now - start }
                return times["page"] != nil && times["process"] != nil
            }
            let told = ["view", "page", "process"].map { "\($0) \(times[$0].map { "gone after \($0.formatted(.units(allowed: [.milliseconds])))" } ?? "STAYS")" }
            let stopped = who == nil ? times["process"] != nil : times["page"] != nil
            record("teardown: \(name)", ran && stopped, "ran \(ran), \(told.joined(separator: ", "))")
        }
        func page(_ kind: String, _ who: String) -> URL { URL(string: "http://127.0.0.1:\(server.port)/\(kind)/\(who)")! }

        for round in 0..<2 {
            var tab: BrowserTab? = manager.newTab(url: page("page", "tab\(round)"), select: true)
            await closed("a closed tab, to compare \(round)", "tab\(round)", { tab?.madeWebView }) {
                tab.map { manager.close($0) }
                tab = nil
                manager.forgetClosed { _, _ in true }
            }
        }

        // the sign-in window
        for (round, kind) in ["page", "page", "redirect"].enumerated() {
            let who = "auth\(round)"
            var flow: AuthFlow? = AuthFlow(
                url: page(kind, who), redirectHost: "teardown.invalid", title: who,
                dataStore: ProfileStore.dataStore(for: Profile.defaultID))
            var answer: URL?, answered = false
            let run = Task { [weak flow] in
                answer = await flow?.run(interactive: true)
                answered = true
            }
            let how = kind == "page" ? "closed by the user" : "that reached its answer"
            await closed("a sign-in window \(how) \(round)", who, { flow?.webView }) {
                if kind == "page" { NSApp.windows.first { $0.title == who }?.performClose(nil) }
                await settle(.seconds(5)) { answered }
                flow = nil
            }
            await run.value
            record(
                "teardown: a sign-in window's answer arrives \(round)", kind == "redirect" ? answer?.query() == "code=7" : answer == nil,
                answer?.absoluteString ?? "nil")
        }
        let quiet = AuthFlow(
            url: page("page", "quiet"), redirectHost: "teardown.invalid", title: "quiet",
            dataStore: ProfileStore.dataStore(for: Profile.defaultID))
        let unasked = await quiet.run(interactive: false)
        let loaded = quiet.webView.url != nil
        let alive = try? await quiet.webView.evaluateJavaScript("1") as? Int
        record(
            "teardown: a sign-in that needed the user answers nothing and ends its page", loaded && unasked == nil && alive == nil,
            "loaded \(loaded), answer \(unasked?.absoluteString ?? "nil"), script \(alive.map(String.init) ?? "refused")")

        // the Boost editor
        let bundle = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "tools/addons/boosts/out")
        let source = (try? FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil))?
            .first { $0.pathExtension == "js" }.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        if let source {
            let model = EditorSwitch.Model()
            let window = NSWindow(
                contentRect: CGRect(x: 200, y: 200, width: 320, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: EditorSwitch(source: source, model: model))
            window.makeKeyAndOrderFront(nil)
            func editor(in view: NSView?) -> WKWebView? {
                (view as? WKWebView) ?? view?.subviews.lazy.compactMap { editor(in: $0) }.first
            }
            for (round, next) in ["javascript", "css", nil, nil].enumerated() {
                await settle(.seconds(3)) { editor(in: window.contentView) != nil }
                await closed("the Boost editor, \(next.map { "switched to \($0)" } ?? "closed") \(round)", nil, { editor(in: window.contentView) }) {
                    window.makeFirstResponder(editor(in: window.contentView))
                    model.language = next
                }
                if next == nil { model.language = "css" }
            }
            window.close()
        } else {
            record("teardown: the Boost editor's bundle is in tools", false)
        }

        // an extension's pages
        let root = FileManager.default.temporaryDirectory.appending(path: "selftest-teardown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
            {"manifest_version": 3, "name": "Artemis Teardown", "version": "1.0", "background": {"service_worker": "bg.js"},
             "permissions": ["offscreen", "sidePanel"], "side_panel": {"default_path": "page.html"}}
            """,
            "page.html": "<!doctype html><title>t</title><input autofocus><script src=\"page.js\"></script>",
            "hang.html": "<!doctype html><script src=\"page.js\"></script><img src=\"http://127.0.0.1:\(server.port)/hang/x\">",
            "page.js": """
            const who = new URLSearchParams(location.search).get("who") || "message";
            setInterval(() => { new Image().src = "http://127.0.0.1:\(server.port)/ping/" + who + "?" + Math.random(); }, 200);
            chrome.runtime.onMessage.addListener((m, s, respond) => { setTimeout(() => respond("late"), 2000); return true; });
            """,
            "bg.js": """
            (async () => {
              const report = { artemisCompat: "probe.report", where: "teardown" };
              try {
                await chrome.offscreen.createDocument({ url: "page.html", reasons: ["DOM_PARSER"], justification: "t" });
                const start = Date.now();
                const reply = chrome.runtime.sendMessage("slow").then((r) => "answered " + r, (e) => "refused " + e.message);
                setTimeout(() => chrome.offscreen.closeDocument(), 400);
                report.reply = await Promise.race([reply, new Promise((r) => setTimeout(() => r("NOTHING"), 9000))]);
                report.ms = Date.now() - start;
              } catch (e) { report.reply = "THREW " + e.message; }
              chrome.runtime.sendNativeMessage("app.artemis.compat", report);
            })();
            """,
        ]
        for (name, text) in files { try? Data(text.utf8).write(to: root.appending(path: name)) }
        let bridge = ExtensionAPIBridge.shared, extensions = ExtensionManager.shared
        guard let ext = try? await extensions.installFromDisk(root) else { return record("teardown: the probe installs", false) }
        var installed = true
        defer { if installed { extensions.remove(ext) } }
        extensions.setEnabled(ext, true)
        func report() -> [String: Any]? { ExtensionProxyBridge.shared.probeReports.first { $0["where"] as? String == "teardown" } }
        await settle(.seconds(25)) { report() != nil }
        record(
            "teardown: closing an offscreen document while it answers a message settles the message",
            report().map { ($0["reply"] as? String)?.hasPrefix("NOTHING") == false } ?? false, "\(report() ?? [:])")

        func address(_ file: String, _ who: String) -> String { ext.context.baseURL.appending(path: file).absoluteString + "?who=\(who)" }
        func send(_ type: String, _ more: [String: Any] = [:]) async -> [String: Any]? {
            await bridge.handle(["artemisCompat": type].merging(more) { $1 }, for: ext.context)
        }
        func offscreen() -> WKWebView? { bridge.offscreenDocuments.values.first?.webView }
        func panel() -> NSWindow? { NSApp.windows.first { $0 is NSPanel && $0.title == ext.name && $0.isVisible } }

        for round in 0..<2 {
            let made = await send("offscreen.create", ["url": address("page.html", "off\(round)")])
            record("teardown: an offscreen document opens \(round)", made?["ok"] as? Bool == true, "\(made ?? [:]), loaded \(ext.context.isLoaded)")
            await closed("an offscreen document \(round)", "off\(round)", offscreen) { _ = await send("offscreen.close") }
        }
        var refused: [String: Any]?, waited: Duration?
        let began = ContinuousClock.now
        let loading = Task {
            refused = await send("offscreen.create", ["url": address("hang.html", "hang")])
            waited = .now - began
        }
        await closed("an offscreen document closed while it loads", "hang", offscreen) { _ = await send("offscreen.close") }
        await loading.value
        record(
            "teardown: closing an offscreen document as it loads answers its create at once",
            refused?["error"] != nil && waited.map { $0 < .seconds(6) } == true, "\(refused ?? [:]) after \(waited.map { "\($0)" } ?? "nil")")

        for (round, way) in ["the extension", "the user", "the user", "a switched-off extension"].enumerated() {
            bridge.gestured(ext.context)
            let made = await send("sidePanel.open", ["path": "page.html?who=panel\(round)"])
            record("teardown: a side panel opens \(round)", made?["ok"] as? Bool == true, "\(made ?? [:])")
            await closed("a side panel closed by \(way) \(round)", "panel\(round)", { panel()?.contentView as? WKWebView }) {
                switch round {
                case 0: _ = await send("sidePanel.close")
                case 3: extensions.setEnabled(ext, false)
                default: panel()?.performClose(nil)
                }
            }
        }
        extensions.setEnabled(ext, true)
        await settle(.seconds(5)) { ext.context.isLoaded }
        _ = await send("offscreen.create", ["url": address("page.html", "gone")])
        await closed("an offscreen document of a removed extension", "gone", offscreen) {
            extensions.remove(ext)
            installed = false
        }

        // the last page closed keeps its shell until another has had the focus
        let next = manager.newTab(url: page("page", "next"), select: true)
        await settle(.seconds(8)) { pings.heard("next") }
        next.madeWebView.map { _ = $0.window?.makeFirstResponder($0) }
        try? await Task.sleep(for: .seconds(2))
        let left = views.filter { view in autoreleasepool { view.1() != nil } }.map(\.0)
        record("teardown: every closed page's web view is gone in the end", left.isEmpty, "\(left.count) of \(views.count): \(left.joined(separator: ", "))")
        manager.close(next)
        manager.forgetClosed { _, _ in true }
    }

    /// a page dropped by sleep, a close or a change of profile takes its login keys with it, and the page that
    /// comes back has keys of its own
    static func testLoginKeysTeardown(manager: TabManager) async {
        let page = """
            <!doctype html><title>keys</title><form><input id=u autocomplete=username>
            <input id=p type=password style="width:240px"><button>Sign in</button></form>
            """
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = Data((path.hasPrefix("/login") ? page : "<!doctype html><title>plain</title><p>plain").utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("login keys: a loopback server starts", false) }
        defer { server.close() }
        let site = "http://127.0.0.1:\(server.port)"
        let defaults = UserDefaults.standard, suggesting = defaults.object(forKey: PasswordStore.fillFromSuggestionsKey)
        defaults.set(true, forKey: PasswordStore.fillFromSuggestionsKey)
        let other = manager.createProfile(name: "SelfTest Keys", icon: "key.fill")
        let logins = [Profile.defaultID, other.id].map {
            PasswordStore.shared.save(origin: site, username: "selftest-keys", password: "k3y", in: $0)
        }
        defer {
            logins.forEach(PasswordStore.shared.delete)
            manager.deleteProfile(other)
            defaults.set(suggesting, forKey: PasswordStore.fillFromSuggestionsKey)
        }
        NSApp.activate(ignoringOtherApps: true)
        BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)

        let front = manager.newTab(url: URL(string: site + "/plain")!, select: true)
        func keys(_ tab: BrowserTab?) -> Int {
            tab?.madeWebView.flatMap { LoginKeys.on($0) }?.subviews.count { $0 is NSButton } ?? 0
        }
        func dropped(_ how: String, _ tab: BrowserTab?, by drop: () async -> Void) async {
            await settle(.seconds(6)) { keys(tab) == 2 }
            try? await Task.sleep(for: .milliseconds(500))
            weak var view = autoreleasepool { tab?.madeWebView as? ArtemisWebView }
            weak var overlay = autoreleasepool { view?.loginKeys }
            let shown = keys(tab)
            await drop()
            let start = ContinuousClock.now
            await settle(.seconds(10)) { overlay == nil }
            // the last page closed keeps its shell until another has had the focus
            record(
                "login keys: \(how)", shown == 2 && overlay == nil,
                "\(shown) keys, page \(view == nil ? "gone" : "STAYS"), overlay \(overlay == nil ? "gone" : "STAYS") "
                    + "after \((.now - start).formatted(.units(allowed: [.milliseconds])))")
        }
        func back(_ how: String, _ tab: BrowserTab?) async {
            await settle(.seconds(8)) { keys(tab) == 2 }
            record("login keys: a page back from \(how) has its keys", keys(tab) == 2, "\(keys(tab)) keys")
        }

        var tab: BrowserTab? = manager.newTab(url: URL(string: site + "/login")!, select: true)
        await dropped("a page put to sleep takes them", tab) {
            manager.focus(front)
            try? await Task.sleep(for: .milliseconds(500))
            tab?.hibernate()
        }
        tab.map(manager.focus)
        await back("sleep", tab)

        await dropped("a page moved to another profile takes them", tab) { tab?.rebuildWebView(with: other.dataStore) }
        await back("a change of profile", tab)
        tab?.rebuildWebView(with: ProfileStore.dataStore(for: Profile.defaultID))
        await back("a second change of profile", tab)

        await dropped("a closed page takes them", tab) {
            tab.map { manager.close($0) }
            tab = nil
        }
        tab = manager.reopenLastClosedTab()
        await back("a close", tab)
        tab.map { manager.close($0) }
        manager.close(front, files: false)
        manager.forgetClosed { _, _ in true }
    }
}
#endif
