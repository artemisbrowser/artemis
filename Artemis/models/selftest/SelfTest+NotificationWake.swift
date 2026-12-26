// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// responses to an extension's notifications once its background has gone idle: each wakes it and is heard once
    static func recordNotificationWake() async {
        let manager = ExtensionManager.shared
        let name = "extensions: a notification click or dismissal after the background unloaded wakes it and is heard once"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-notifywake-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Notification Wake Probe", "version": "1.0",
            "permissions": ["notifications", "nativeMessaging"], "background": ["service_worker": "bg.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? """
            const report = (what, id) => chrome.runtime.sendNativeMessage("app.artemis.compat",
              { artemisCompat: "probe.report", where: "notifywake", what, id });
            chrome.notifications.onClicked.addListener((id) => report("clicked", id));
            chrome.notifications.onClosed.addListener((id) => report("closed", id));
            report("started");
            """.write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        guard let ext = try? await manager.installFromDisk(root) else { return record(name, false, "install failed") }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let heard = { (what: String) in
            ExtensionProxyBridge.shared.probeReports.filter {
                $0["where"] as? String == "notifywake" && $0["what"] as? String == what
            }.map { $0["id"] as? String ?? "" }
        }
        await settle(.seconds(20)) { !heard("started").isEmpty }
        let context = ext.context(in: Profile.defaultID)
        let asleep = { context.spiValue(forKey: "_backgroundWebView") == nil }
        let note = { (id: String, clicked: Bool) in
            _ = ExtensionAPIBridge.shared.notificationResponded(
                "extension/" + ExtensionAPIBridge.key(of: context, in: Profile.defaultID) + "/" + id, clicked: clicked)
        }

        await settle(.seconds(180), until: asleep)
        let slept = asleep()
        note("body", true)
        note("dismissed", false)
        await settle(.seconds(20)) { !heard("clicked").isEmpty && !heard("closed").isEmpty }

        // a click landing while the background is starting
        await settle(.seconds(180), until: asleep)
        let sleptAgain = asleep()
        context.loadBackgroundContent { _ in }
        note("starting", true)
        await settle(.seconds(20)) { heard("clicked").count > 1 }

        // switched off: dropped, and not heard once switched back on
        manager.setEnabled(ext, false, in: Profile.defaultID)
        let starts = heard("started").count
        note("off", true)
        try? await Task.sleep(for: .seconds(3))
        let startedWhileOff = heard("started").count > starts
        manager.setEnabled(ext, true, in: Profile.defaultID)
        await settle(.seconds(20)) { heard("started").count > starts }
        try? await Task.sleep(for: .seconds(3))

        let clicked = heard("clicked"), closed = heard("closed")
        record(name, slept && sleptAgain && !startedWhileOff
            && clicked == ["body", "starting"] && closed == ["dismissed"] && heard("started").count == 4,
            "slept \(slept)/\(sleptAgain) started \(heard("started").count) whileOff \(startedWhileOff) "
                + "clicked \(clicked) closed \(closed)")
    }
}
#endif
