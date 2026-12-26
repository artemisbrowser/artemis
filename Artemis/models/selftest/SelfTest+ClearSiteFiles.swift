// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import WebKit

extension SelfTest {
    /// clearing cookies and site data takes a site's own files and the salt behind its device ids, in the range
    /// chosen; clearing the cache and history leaves both
    static func testClearSiteFiles(manager: TabManager) async {
        guard let server = LiveLoopback(reply: { _, _ in
            let body = "<!doctype html><title>site</title>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        }) else { return record("clear site files: a server", false) }
        defer { server.close() }
        let profile = manager.createProfile(name: "SelfTest Site Files", icon: "trash")
        defer { manager.deleteProfile(profile) }
        let store = profile.dataStore

        /// `script` in a fresh page of the site, `files` being its private file system
        func onSite(_ script: String) async -> String {
            let configuration = BrowserTab.defaultConfiguration(dataStore: store)
            // the lab switches device lists off; WebKit's stand-in devices make a salt and touch no hardware
            for name in ["_setMockCaptureDevicesEnabled:", "_setMediaDevicesEnabled:"] {
                let setter = NSSelectorFromString(name)
                guard let method = configuration.preferences.method(for: setter), configuration.preferences.responds(to: setter) else { return "no \(name)" }
                unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)(configuration.preferences, setter, true)
            }
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            page.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/")!))
            await settle(.seconds(10)) { page.title == "site" }
            do {
                return try await page.callAsyncJavaScript(
                    "const files = await navigator.storage.getDirectory(); \(script)", contentWorld: .page) as? String ?? "no text"
            } catch { return "failed: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)" }
        }
        func write() async -> String {
            await onSite(
                """
                await files.getFileHandle("selftest-mark", { create: true });
                localStorage.setItem("mark", "1");
                return await Promise.race([
                  navigator.mediaDevices.enumerateDevices().then(() => "written"),
                  new Promise((done) => setTimeout(done, 5000, "no device list in 5 s"))]);
                """)
        }
        /// what of the site is left, in one line
        func left() async -> String {
            let page = await onSite(
                """
                const file = await files.getFileHandle("selftest-mark").then(() => "file", (error) => error.name === "NotFoundError" ? "" : String(error));
                return [file, localStorage.getItem("mark") ? "storage" : ""].filter(Boolean).join(" ");
                """)
            let salts = await store.dataRecords(ofTypes: [WKWebsiteDataTypeHashSalt]).count
            return [page, salts > 0 ? "salt" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
        func clear(_ targets: ClearTargets, _ range: ClearRange) async {
            await PrivacyCleaner.clear(targets, range: range, in: profile, manager: manager)
        }

        let written = await write(), before = await left()
        await clear([.cache, .history], .all)
        let kept = await left()
        record(
            "clear site files: clearing the cache and history leaves a site's files and its device-id salt",
            written == "written" && before == "file storage salt" && kept == before, "\(written): [\(before)], then [\(kept)]")
        await clear([.siteData], .hour)
        let after = await left()
        record(
            "clear site files: clearing cookies and site data takes both", before.hasPrefix("file") && after.isEmpty,
            "before [\(before)], after [\(after)]")

        _ = await write()
        let jar = URL.libraryDirectory.appending(path: "WebKit/\(Bundle.main.bundleIdentifier ?? "none")")
        let file = FileManager.default.enumerator(at: jar, includingPropertiesForKeys: nil)?.lazy.compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "selftest-mark" }
        let aged: ()? = file.flatMap { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: $0.path) }
        await clear([.siteData], .hour)
        let old = await left()
        await clear([.siteData], .day)
        let day = await left()
        record(
            "clear site files: the last hour leaves a file two hours old, and the last day takes it",
            aged != nil && old == "file" && day.isEmpty, "aged \(aged != nil), after an hour's clear [\(old)], a day's [\(day)]")
    }
}
#endif
