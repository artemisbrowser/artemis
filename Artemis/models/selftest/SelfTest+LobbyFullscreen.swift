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
    /// ⌘-Tab back from an app that took the screen lands where macOS would: on a browser window on the Space
    /// shown, else on the fullscreen one's Space
    static func testLobbyFullscreen(manager: TabManager) async {
        let name = "lobby: ⌘-Tab back to a fullscreen window returns to its Space, key, its page drawing"
        let spaces = "lobby: ⌘-Tab back to a Space with a browser window keys that one, leaving the fullscreen one's Space"
        guard let main = BrowserWindows.shared.window(of: manager), let second = await Scripting.openWindow(incognito: false),
            let beside = BrowserWindows.shared.window(of: second)
        else { return record(name, false, "no two browser windows") }
        let tab = manager.newTab(url: nil, select: true)
        await load(tab, html: "<title>fullscreen</title><script>__frames = 0; (function f() { __frames++; requestAnimationFrame(f) })()</script>")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lobby-fullscreen-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("helper.js")
        try? standIn.write(to: script, atomically: true, encoding: .utf8)
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        other.arguments = ["-l", "JavaScript", script.path, "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath, dir.path]
        try? other.run()
        defer {
            other.terminate()
            try? FileManager.default.removeItem(at: dir)
            manager.close(tab)
            if beside.isVisible { beside.performClose(nil) }
        }
        for _ in 0..<150 where NSRunningApplication(processIdentifier: other.processIdentifier)?.activationPolicy != .regular {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var step = 0
        func send(_ command: String) async {
            step += 1
            let file = dir.appendingPathComponent("\(step)")
            if command == "front", let app = NSRunningApplication(processIdentifier: other.processIdentifier) { NSApp.yieldActivation(to: app) }
            try? command.write(to: file, atomically: true, encoding: .utf8)
            for _ in 0..<300 where !FileManager.default.fileExists(atPath: file.path + ".done") {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        /// the stand-in takes the screen from the fullscreen window, to its own window's desktop
        func away(_ what: String) async -> Bool {
            await send("front")
            await settle(.seconds(5)) { !NSApp.isActive && !main.isOnActiveSpace }
            if NSApp.isActive || main.isOnActiveSpace { note("lobby fullscreen: \(what) skipped — the stand-in app never took the screen") }
            return !NSApp.isActive && !main.isOnActiveSpace
        }
        // the stand-in's window opens on the desktop beside the second browser window
        becomeKey(beside)
        await send("front")
        await send("plain")
        try? await Task.sleep(for: .seconds(1))
        becomeKey(main)
        main.toggleFullScreen(nil)
        await settle(.seconds(6)) { main.styleMask.contains(.fullScreen) }
        try? await Task.sleep(for: .seconds(1))

        if await away("two Spaces"), beside.isOnActiveSpace {
            await send("plain")
            await settle(.seconds(5)) { NSApp.isActive && beside.isKeyWindow }
            try? await Task.sleep(for: .milliseconds(500))
            record(spaces, NSApp.isActive && beside.isKeyWindow && beside.isOnActiveSpace && !main.isOnActiveSpace && !Lobby.isHolding,
                "active \(NSApp.isActive), that window key \(beside.isKeyWindow) shown \(beside.isOnActiveSpace), "
                    + "fullscreen one shown \(main.isOnActiveSpace), lobby holding \(Lobby.isHolding)")
        } else if !NSApp.isActive {
            note("lobby fullscreen: two Spaces skipped — the stand-in's window is not beside the second browser window")
            await send("plain")
        }
        beside.performClose(nil)
        await settle { !beside.isVisible }
        becomeKey(main)
        await settle(.seconds(3)) { main.isOnActiveSpace }

        if await away("one Space") {
            await send("plain")
            await settle(.seconds(5)) { NSApp.isActive && main.isKeyWindow && main.isOnActiveSpace }
            try? await Task.sleep(for: .milliseconds(500))
            let start = (try? await tab.webView.evaluateJavaScript("__frames")) as? Int ?? 0
            try? await Task.sleep(for: .milliseconds(500))
            let drawn = ((try? await tab.webView.evaluateJavaScript("__frames")) as? Int ?? 0) - start
            record(name,
                NSApp.isActive && main.isKeyWindow && main.isOnActiveSpace && main.occlusionState.contains(.visible) && drawn > 5
                    && !Lobby.isHolding,
                "active \(NSApp.isActive), key \(main.isKeyWindow), on the shown Space \(main.isOnActiveSpace), "
                    + "visible \(main.occlusionState.contains(.visible)), \(drawn) frames in 0.5 s, lobby holding \(Lobby.isHolding)")
        }
        await send("quit")
        if !main.isOnActiveSpace { main.makeKeyAndOrderFront(nil) }
        if main.styleMask.contains(.fullScreen) {
            main.toggleFullScreen(nil)
            await settle(.seconds(6)) { !main.styleMask.contains(.fullScreen) }
        }
    }
}
#endif
