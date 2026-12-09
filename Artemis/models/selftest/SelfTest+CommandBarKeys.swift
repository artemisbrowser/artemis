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
    /// keys typed with no gap between them, from the moment ⌘T opens the bar, all land in order
    static func testCommandBarKeys(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("command bar keys: the window is up", false)
        }
        let shown = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        defer { UserDefaults.standard.set(shown, forKey: BrowserToolbar.shownKey) }
        // US keycodes; ":" is ⇧;
        let codes: [Character: UInt16] = [
            "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
            ".": 47, "/": 44, ":": 41, "x": 7, "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "k": 40, "s": 1, "y": 16,
        ]
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        func post(_ text: String, then submit: Bool) {
            for character in text {
                key(String(character), codes[character] ?? 0, character == ":" ? .shift : [])
            }
            if submit { key("\r", 36, []) }
        }
        func fieldText() -> String? { (window.firstResponder as? NSTextView)?.string }
        /// at a typist's pace, so each key's rows are up before the next
        func type(_ text: String) async {
            for character in text {
                post(String(character), then: false)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        for (label, delay) in [("150 ms after ⌘T", 150), ("at once after ⌘T", 0)] {
            manager.isCommandBarVisible = false
            becomeKey(window)
            try? await Task.sleep(for: .milliseconds(600))
            let tabs = manager.currentSpace.tabs.count
            let text = "127.0.0.1:9/keys/\(String(UUID().uuidString.prefix(6)).lowercased())"
                .map { codes[$0] == nil ? "a" : String($0) }.joined()
            manager.openNewTabBar()
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            post(text, then: false)
            await settle(.seconds(2)) { fieldText()?.hasPrefix(text) == true }
            let typed = fieldText() ?? "none"
            post("", then: true)
            await settle(.seconds(2)) { !manager.isCommandBarVisible }
            let opened = manager.selectedTab
            let landed = opened?.lastAttemptedURL?.absoluteString ?? opened?.url?.absoluteString ?? "none"
            record(
                "command bar keys: typed with no gap \(label), every key lands and ↵ opens it",
                typed.hasPrefix(text) && landed.contains(text) && manager.currentSpace.tabs.count == tabs + 1,
                "field \(typed), opened \(landed)")
            if let opened, manager.currentSpace.tabs.count > tabs { manager.close(opened) }
        }

        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-commandbarkeys"))
        CommandBarEngine.pasteboard = board
        let shared = NSPasteboard.general.changeCount
        defer {
            CommandBarEngine.pasteboard = .general
            board.releaseGlobally()
        }
        func copied() -> String { board.string(forType: .string) ?? "" }
        // a missed ↓ turns these into searches the lab profile would keep
        for text in ["0x10", "45x8"] { manager.currentProfile.inputHistory.forgetSearch(text) }
        defer { for text in ["0x10", "45x8"] { manager.currentProfile.inputHistory.forgetSearch(text) } }
        let searchesBefore = manager.currentProfile.inputHistory.searches
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        becomeKey(window)
        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(300))
        await type("0x10")
        await settle(.seconds(2)) { fieldText() == "0x10" }
        try? await Task.sleep(for: .milliseconds(300))
        board.clearContents()
        key("c", 8, .command)
        try? await Task.sleep(for: .milliseconds(300))
        let offRow = copied()
        key("\t", 48, [])
        try? await Task.sleep(for: .milliseconds(300))
        let tabbedOff = fieldText() ?? "none"
        record(
            "command bar keys: off an answer ⌘C copies nothing of it and Tab fills nothing",
            offRow.isEmpty && tabbedOff == "0x10", "⌘C \(offRow), Tab \(tabbedOff)")
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))
        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(300))
        await type("0x10")
        await settle(.seconds(2)) { fieldText() == "0x10" }
        try? await Task.sleep(for: .milliseconds(300))
        key(down, 125, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        (window.firstResponder as? NSTextView)?.selectAll(nil)
        // the field's own Copy writes the shared pasteboard, so the menu's ⌘C is off while the bar passes it on
        let copyItem = NSApp.mainMenu?.items.lazy.compactMap { $0.submenu?.items.first { $0.action == #selector(NSText.copy(_:)) } }.first
        copyItem?.keyEquivalent = ""
        key("c", 8, .command)
        try? await Task.sleep(for: .milliseconds(300))
        copyItem?.keyEquivalent = "c"
        let overText = copied()
        (window.firstResponder as? NSTextView).map { $0.setSelectedRange(NSRange(location: $0.string.count, length: 0)) }
        key("c", 8, .command)
        await settle(.seconds(2)) { copied() == "16" }
        let onRow = copied()
        key("\t", 48, [])
        await settle(.seconds(2)) { fieldText() == "16" }
        record(
            "command bar keys: on a maths answer ⌘C copies its value unless text is selected, and Tab puts it in the bar",
            overText.isEmpty && onRow == "16" && fieldText() == "16" && manager.isCommandBarVisible,
            "⌘C over text \(overText), ⌘C \(onRow), Tab \(fieldText() ?? "none")")
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))

        // ↵ on the answer copies it; with ⌘C and Tab above, none of the three is a search that was run
        let pages = manager.currentSpace.tabs.count
        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(300))
        await type("0x10")
        await settle(.seconds(2)) { fieldText() == "0x10" }
        try? await Task.sleep(for: .milliseconds(300))
        key(down, 125, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        board.clearContents()
        post("", then: true)
        await settle(.seconds(2)) { !manager.isCommandBarVisible }
        let habits = manager.currentProfile.inputHistory
        record(
            "command bar keys: an answer copied or filled is no search: nothing joins the recent searches and nothing is learned",
            copied() == "16" && habits.searches == searchesBefore && habits.boosts(for: "0x10").isEmpty
                && manager.currentSpace.tabs.count == pages,
            "↵ copied \(copied()), searches \(habits.searches.count) of \(searchesBefore.count), learned \(habits.boosts(for: "0x10").count)")

        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(300))
        await type("45x8")
        await settle(.seconds(2)) { fieldText() == "45x8" }
        try? await Task.sleep(for: .milliseconds(300))
        board.clearContents()
        post("", then: true)
        await settle(.seconds(2)) { !manager.isCommandBarVisible }
        record(
            "command bar keys: ↵ straight after a plain sum copies its result: nothing is searched and no tab opens",
            copied() == "360" && habits.searches == searchesBefore && manager.currentSpace.tabs.count == pages,
            "↵ copied \(copied()), searches \(habits.searches.count) of \(searchesBefore.count)")

        manager.isCommandBarVisible = false
        await settle { manager.addressBarOrigin == nil }
        try? await Task.sleep(for: .milliseconds(500))
        manager.editAddress()
        await settle(.seconds(2)) { manager.isCommandBarVisible && window.firstResponder is NSTextView }
        try? await Task.sleep(for: .milliseconds(500))
        (window.firstResponder as? NSTextView)?.selectAll(nil)
        await type("0x10")
        await settle(.seconds(2)) { fieldText() == "0x10" }
        try? await Task.sleep(for: .milliseconds(300))
        key(down, 125, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        board.clearContents()
        key("c", 8, .command)
        await settle(.seconds(2)) { copied() == "16" }
        let addressCopied = copied()
        key("\t", 48, [])
        await settle(.seconds(2)) { fieldText() == "16" }
        record(
            "command bar keys: the ⌘L bar answers as ⌘T does: ⌘C copies the answer and Tab fills it",
            addressCopied == "16" && fieldText() == "16", "⌘C \(addressCopied), Tab \(fieldText() ?? "none")")
        manager.isCommandBarVisible = false
        await settle { manager.addressBarOrigin == nil }

        manager.openNewTabBar()
        await settle(.seconds(2)) { manager.isCommandBarVisible && window.firstResponder is NSTextView }
        await type("1920x1080")
        await settle(.seconds(2)) { fieldText() == "1920x1080" }
        try? await Task.sleep(for: .milliseconds(300))
        let (left, right) = (String(UnicodeScalar(NSLeftArrowFunctionKey)!), String(UnicodeScalar(NSRightArrowFunctionKey)!))
        // → before the answer row arrives moves the caret instead, so wait until ⌘C finds the row
        for _ in 0..<20 where copied() != "2073600" {
            key("c", 8, .command)
            try? await Task.sleep(for: .milliseconds(100))
        }
        board.clearContents()
        key(right, 124, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        key("c", 8, .command)
        await settle(.seconds(2)) { copied() == "16:9" }
        let ratioCopied = copied()
        key(left, 123, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        key("c", 8, .command)
        await settle(.seconds(2)) { copied() != ratioCopied }
        let productCopied = copied()
        key(right, 124, [.numericPad, .function])
        try? await Task.sleep(for: .milliseconds(300))
        board.clearContents()
        key("\r", 36, [])
        await settle(.seconds(2)) { !manager.isCommandBarVisible }
        record(
            "command bar keys: → and ← move along an answer's boxes; ⌘C and ↵ copy the one chosen",
            ratioCopied == "16:9" && productCopied == "2073600" && copied() == "16:9" && !manager.isCommandBarVisible,
            "→⌘C \(ratioCopied), ←⌘C \(productCopied), →↵ \(copied())")

        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))
        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(300))
        await type("seconds since 9am")
        await settle(.seconds(2)) { fieldText() == "seconds since 9am" }
        try? await Task.sleep(for: .milliseconds(300))
        func seconds() async -> Int {
            board.clearContents()
            key("c", 8, .command)
            try? await Task.sleep(for: .milliseconds(200))
            return Int(copied().filter(\.isNumber)) ?? 0
        }
        let first = await seconds()
        try? await Task.sleep(for: .milliseconds(2200))
        let later = await seconds()
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(600))
        let closedAt = CommandBar.ticks
        try? await Task.sleep(for: .milliseconds(1500))
        record(
            "command bar keys: `seconds since` counts on each second while the bar is open, and nothing ticks once it closes",
            first > 0 && (2...4).contains(later - first) && CommandBar.ticks == closedAt,
            "\(first) → \(later), \(CommandBar.ticks - closedAt) ticks after close")

        // Scout's address field is a plain field over one page: no results list, so no answers
        func barHost(in view: NSView) -> Bool { view is CommandBarHost || view.subviews.contains { barHost(in: $0) } }
        let scoutWindow = ScoutWindow.open(URL(string: "https://answers.selftest.example/")!)
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "command bar keys: a Scout window carries no command bar, where the browser window does",
            scoutWindow.contentView.map { !barHost(in: $0) } == true && window.contentView.map { barHost(in: $0) } == true)
        scoutWindow.close()
        record(
            "command bar keys: the lab copies only to its own pasteboard, never the one the user copies to",
            copyItem != nil && NSPasteboard.general.changeCount == shared, "Copy item \(copyItem != nil), \(NSPasteboard.general.changeCount - shared) writes")
    }
}
#endif
