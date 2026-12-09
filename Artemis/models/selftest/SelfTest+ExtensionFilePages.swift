// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an extension granted file pages by name still reaches none the user opens
    static func testExtensionFilePages(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        for _ in 0..<100 where !extensions.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        defer { extensions.isMasterEnabled = wasOn }
        let disk = FileManager.default
        let root = disk.temporaryDirectory.appendingPathComponent("selftest-filepages-\(UUID().uuidString)", isDirectory: true)
        let pages = disk.temporaryDirectory.appendingPathComponent("selftest-filepages-\(UUID().uuidString)", isDirectory: true)
        defer { for folder in [root, pages] { try? disk.removeItem(at: folder) } }
        for folder in [root, pages] { try? disk.createDirectory(at: folder, withIntermediateDirectories: true) }
        let hosts = ["https://selftest.example/*", "file:///*"]
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis File Page Probe", "version": "1.0", "host_permissions": hosts,
            "content_scripts": [["matches": hosts, "js": ["mark.js"], "run_at": "document_start"]],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? #"document.documentElement.dataset.artemisFileProbe = "ran";"#
            .write(to: root.appendingPathComponent("mark.js"), atomically: true, encoding: .utf8)
        let file = pages.appendingPathComponent("local.html")
        try? "<html><body>local file</body></html>".write(to: file, atomically: true, encoding: .utf8)
        guard let ext = try? await extensions.installFromDisk(root) else {
            return record("extension file pages: the probe installs", false)
        }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true, in: Profile.defaultID)
        try? await Task.sleep(for: .milliseconds(600))

        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        func mark() async -> String {
            (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.artemisFileProbe ?? 'none'")) as? String ?? "?"
        }
        await load(tab, html: "<html><body>web page</body></html>")
        let web = await mark()
        tab.webView.loadFileURL(file, allowingReadAccessTo: pages)
        await settle(.seconds(5)) { tab.webView.url?.isFileURL == true && !tab.webView.isLoading }
        let local = await mark()
        record(
            "extension file pages: a content script matching file pages runs on its web site but never on a file page",
            web == "ran" && local == "none", "web \(web), file \(local)")
    }
}
#endif
