// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an extension's sign-in window ends with its profile or the extension, and a message read after the
    /// extension unloaded changes nothing, the default profile least of all
    static func testLateExtension(manager: TabManager) async {
        let extensions = ExtensionManager.shared, name = "Late Extension Probe"
        for _ in 0..<100 where !extensions.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lateextension-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": name, "version": "1.0", "permissions": ["identity", "proxy"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        guard let server = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 7\r\nConnection: close\r\n\r\nsign in".utf8)
        }), let ext = try? await extensions.installFromDisk(root)
        else { return record("late extension: a loopback server and an extension start", false) }
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        let profile = manager.createProfile(name: "SelfTest Late Extension", icon: "person.fill"), id = profile.id
        let space = Space(name: "SelfTest Late Extension", icon: "star", profileID: id)
        manager.spaces.append(space)
        defer {
            server.close()
            if extensions.installed.contains(where: { $0 === ext }) { extensions.remove(ext) }
            extensions.isMasterEnabled = wasOn
            manager.deleteSpace(space)
        }

        /// the extension on in `profile`, with its sign-in window open
        func signIn(in profile: UUID) async -> Task<[String: Any]?, Never>? {
            _ = WebExtensionRuntime.controller(for: profile)
            extensions.setEnabled(ext, true, in: profile)
            await settle(.seconds(10)) { ext.contexts[profile]?.isLoaded == true }
            guard let context = ext.contexts[profile], context.isLoaded else { return nil }
            let answer = Task {
                await ExtensionAPIBridge.shared.handle(
                    ["artemisCompat": "identity.launch", "url": "http://127.0.0.1:\(server.port)/", "interactive": true], for: context)
            }
            await settle(.seconds(10)) { window() != nil }
            return window() == nil ? nil : answer
        }
        func window() -> NSWindow? { NSApp.windows.first { $0.title == name && $0.isVisible } }
        func onDisk() async -> Bool { await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id) }

        guard let own = await signIn(in: id) else {
            return record("late extension: a sign-in window opens in a profile of its own", false)
        }
        let before = await onDisk()
        let proxy: [String: Any] = [
            "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": 9]],
        ]
        var reply: [String: Any]?
        // weak: a controller holds its profile's jar
        weak var held = ext.contexts[id]?.webExtensionController
        if let context = ext.contexts[id], let controller = held {
            extensions.webExtensionController(
                controller, sendMessage: ["artemisCompat": "setting.set", "name": "proxy", "value": proxy],
                toApplicationWithIdentifier: ExtensionCompat.nativeAppID, for: context
            ) { answer, _ in reply = answer as? [String: Any] ?? [:] }
        }
        // in the turn the message arrived in, so the bridge reads it only after the unload
        manager.deleteProfile(profile)
        let closed = window() == nil
        await settle(.seconds(5)) { reply != nil }
        let landed = ExtensionProxyBridge.shared.activeProxy(in: Profile.defaultID)
        ExtensionProxyBridge.shared.release(owner: ext.id, in: Profile.defaultID)
        record(
            "late extension: a message its profile's deletion overtook is refused, and sets no proxy for the default profile",
            reply?.isEmpty == true && landed == nil, "reply \(reply ?? ["none": true]), proxy \(landed.map { "\($0.host):\($0.port)" } ?? "nil")")
        // past the app's own last try
        await settle(.seconds(14)) { await !onDisk() }
        let gone = await !onDisk(), controllerGone = held == nil
        window()?.performClose(nil)
        let answer = await own.value
        record(
            "late extension: a sign-in window closes as its profile is deleted, and the jar goes",
            before && closed && gone && answer?["url"] == nil,
            "jar before \(before), closed \(closed), jar gone \(gone), controller gone \(controllerGone), answer \(answer ?? [:])")

        guard let other = await signIn(in: Profile.defaultID) else {
            return record("late extension: a sign-in window opens in the default profile", false)
        }
        extensions.remove(ext)
        let ended = window() == nil
        window()?.performClose(nil)
        let last = await other.value
        record("late extension: a sign-in window closes as its extension is removed", ended && last?["url"] == nil, "closed \(ended)")
    }
}
#endif
