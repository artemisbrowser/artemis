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
    static func testAgentComposer(manager: TabManager) async {
        let name = "agent panel: Return makes a new line where the cursor is and sends nothing; Command-Return sends"
        let program = AgentTask.program
        AgentTask.program = nil
        manager.showAgent(fresh: true)
        defer {
            AgentTask.program = program
            manager.endAgent()
        }
        try? await Task.sleep(for: .milliseconds(700))
        guard let task = manager.agentTask, let window = BrowserWindows.shared.window(of: manager),
            let editor = window.firstResponder as? NSTextView
        else { return record(name, false, "the field has no focus") }
        // posted keys reach only the active app's key window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle { NSApp.isActive && window.isKeyWindow }
        editor.insertText("ab", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        func press(_ flags: NSEvent.ModifierFlags) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        await press([])
        let typed = editor.string, early = task.entries.count
        let keys = "active \(NSApp.isActive), key \(window.isKeyWindow) of \(NSApp.keyWindow.map { "\(type(of: $0)) \($0.title)" } ?? "none"), field \(window.firstResponder === editor)"
        await press(.command)
        record(
            name, typed == "a\nb" && early == 0 && task.entries.first?.kind == .user && task.entries.first?.text == "a\nb",
            "\(typed.debugDescription) \(early) \(task.entries.map(\.text)); \(keys)")
    }
}
#endif
