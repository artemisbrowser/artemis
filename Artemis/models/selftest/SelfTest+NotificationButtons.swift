// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import JavaScriptCore
import UserNotifications
import WebKit

extension SelfTest {
    /// an extension notification's buttons: shown as Notification Center actions, a press heard as onButtonClicked
    static func recordNotificationButtons() async {
        let js = JSContext()!
        js.evaluateScript("""
            globalThis.setTimeout = () => 0;
            globalThis.shown = [];
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: (_, m) => {
                    if (m.artemisCompat === "notifications.show") shown.push(m.buttons || null);
                    return Promise.resolve({});
                },
                getManifest: () => ({ permissions: ["notifications"] }),
                connectNative: () => ({ postMessage() {}, disconnect() {},
                    onMessage: { addListener: (fn) => { globalThis.deliver = fn; } }, onDisconnect: { addListener() {} } }) } };
            """)
        js.evaluateScript(ExtensionCompat.compatJS)
        let heard = js.evaluateScript("""
            (() => {
              const heard = [];
              chrome.notifications.onButtonClicked.addListener((id, index) => heard.push([id, index]));
              chrome.notifications.onClosed.addListener((id) => heard.push(["closed", id]));
              chrome.notifications.create("pw", { type: "basic", title: "t", message: "m",
                buttons: [{ title: "Copy" }, { title: "Open" }, { title: "Third" }] });
              chrome.notifications.create("plain", { type: "basic", title: "t", message: "m" });
              deliver({ event: "notifications.buttonClicked", id: "pw", buttonIndex: 1, seq: 31 });
              return JSON.stringify([shown, heard]);
            })()
            """).toString()
        record("compat: a notification's first two buttons go to native, and a press is heard as onButtonClicked with its index",
            heard == #"[[["Copy","Open"],null],[["pw",1]]]"#, heard ?? "nil")

        guard let context = await throwawayContext(["permissions": ["notifications"]], running: true) else {
            return record("bridge: an extension notification's buttons are Notification Center actions", false, "no context")
        }
        defer { stopThrowaway(context) }
        let titles = ["Copy \(UUID().uuidString.prefix(6))", "Open"]
        _ = await ExtensionAPIBridge.shared.handle(
            ["artemisCompat": "notifications.show", "id": "nb", "title": "t", "body": "m", "buttons": titles], for: context)
        func actions() async -> [String] {
            await UNUserNotificationCenter.current().notificationCategories()
                .first { $0.actions.map(\.title) == titles }?.actions.map(\.identifier) ?? []
        }
        var shown: [String] = []
        await settle(.seconds(2)) { shown = await actions(); return !shown.isEmpty }
        let flood = (0..<6).map { WebNotifications.shared.category(showing: ["flood \($0)", "x\u{1f}y"], for: "selftest-flood@x") }
        var kept: [String] = []
        await settle(.seconds(2)) {
            kept = await actions()
            return await UNUserNotificationCenter.current().notificationCategories().contains { $0.identifier == flood[5] }
        }
        record("bridge: another extension's many button sets push out only its own",
            kept == ["button-0", "button-1"] && !flood[5].contains("x\u{1f}y"), "kept=\(kept)")
        let page = await UNUserNotificationCenter.current().notificationCategories()
            .first { $0.identifier == WebNotificationPage.category }
        record("bridge: an extension notification's buttons are Notification Center actions, beside the pages' category",
            shown == ["button-0", "button-1"] && page?.options.contains(.customDismissAction) == true,
            "\(shown) page=\(page != nil)")
        let key = ExtensionAPIBridge.key(of: context, in: Profile.defaultID)
        let pressed = ExtensionAPIBridge.shared.notificationResponded("extension/\(key)/nb", clicked: false, button: 1)
        let left = await ExtensionAPIBridge.shared.handle(["artemisCompat": "notifications.list"], for: context)
        record("bridge: a button pressed in Notification Center reaches the extension as that button, not a close",
            pressed?["event"] as? String == "notifications.buttonClicked" && pressed?["buttonIndex"] as? Int == 1
                && (left?["ids"] as? [String])?.contains("nb") == false,
            "\(pressed ?? [:]) left=\(left?["ids"] ?? "nil")")
    }
}
#endif
