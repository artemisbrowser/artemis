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
    /// under the toolbar the pill opens the centred ⌘T bar on the whole address,
    /// selected, rather than growing into it
    static func testToolbarAddress(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("toolbar address: the browser window is up", false)
        }
        let shown = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(true, forKey: BrowserToolbar.shownKey)
        let previous = manager.selectedTab
        // not selected on creation: a blank selected tab opens the bar by itself
        let tab = manager.newTab(select: false)
        await load(tab, html: "<html><body>toolbar</body></html>")
        manager.focus(tab)
        manager.isCommandBarVisible = false
        becomeKey(window)

        manager.editAddress()
        let url = tab.url?.absoluteString ?? ""
        await settle { (window.firstResponder as? NSTextView)?.string == url }
        let editor = window.firstResponder as? NSTextView
        record(
            "toolbar address: the pill opens the ⌘T bar, not the morph",
            manager.isCommandBarVisible && manager.commandBarEditsAddress && manager.addressBarOrigin == nil)
        if window.isKeyWindow, let editor {
            record(
                "toolbar address: the bar holds the full url, all of it selected",
                !url.isEmpty && editor.string == url
                    && editor.selectedRange() == NSRange(location: 0, length: (url as NSString).length),
                "text \(editor.string), selected \(NSStringFromRange(editor.selectedRange()))")

            // something else took the keyboard: ⌘L hands it back to the bar
            window.makeFirstResponder(tab.webView)
            manager.editAddress()
            await settle { window.firstResponder is NSTextView }
            let took = (window.firstResponder as? NSTextView)?.string == url
            let holder = String(describing: window.firstResponder.map { type(of: $0) })
            // a miss waits 5 s more, telling a late focus from a lost one
            if !took { await settle(.seconds(5)) { window.firstResponder is NSTextView } }
            record(
                "toolbar address: ⌘L with the bar up takes the keyboard back",
                took, "\(holder); 5 s later the field \(window.firstResponder is NSTextView ? "has it" : "still hasn't")")

            // typed over and submitted through the field itself, in one burst
            let next = "https://toolbartest.selftest.example/next"
            let tabCount = manager.currentSpace.tabs.count
            var typed = "no field"
            if let field = window.firstResponder as? NSTextView {
                field.insertText(next, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
                typed = field.string
                field.insertNewline(nil)
            }
            await settle { tab.lastAttemptedURL?.absoluteString == next }
            record(
                "address bar: ↵ loads in this tab, not a new one",
                manager.currentSpace.tabs.count == tabCount && tab.lastAttemptedURL?.absoluteString == next,
                "typed \(typed); \(manager.currentSpace.tabs.count - tabCount) new, loaded \(tab.lastAttemptedURL?.absoluteString ?? "none")")
            // that load never finishes, so only the bar's closing can hand the page the keyboard
            func pageHasKeyboard() -> Bool {
                (window.firstResponder as? NSView)?.isDescendant(of: tab.webView) == true
            }
            await settle { pageHasKeyboard() }
            record(
                "address bar: the page takes the keyboard back when the bar closes",
                pageHasKeyboard(), String(describing: window.firstResponder.map { type(of: $0) }))
        } else {
            note("toolbar address: skipped the field checks — the window wasn't key")
        }

        manager.isCommandBarVisible = false
        record("toolbar address: closing the bar drops the address flag", !manager.commandBarEditsAddress)

        // the address belongs to the page it was opened on
        let sibling = manager.newTab(select: false)
        manager.editAddress()
        manager.focus(sibling)
        record("toolbar address: switching tab closes the bar", !manager.isCommandBarVisible)
        manager.focus(tab)
        manager.close(sibling)
        let home = manager.currentSpace
        if let other = manager.spaces.first(where: { $0.id != home.id }) {
            // unanimated: a glide leaves the strip reordered for the tests after this
            manager.editAddress()
            manager.selectSpace(other, animatePosition: false)
            record("toolbar address: switching space closes the bar", !manager.isCommandBarVisible)
            manager.selectSpace(home, animatePosition: false)
        }
        // so does deleting the space on screen, as its context menu's Delete Space… does
        let doomed = manager.createSpace(name: "Toolbar Address", icon: "star", appearance: home.appearance, profileID: home.profileID)
        if let page = manager.selectedTab { await load(page, html: "<html><body>doomed</body></html>") }
        manager.isCommandBarVisible = false
        manager.editAddress()
        let editing = manager.isCommandBarVisible && manager.commandBarEditsAddress
        manager.deleteSpace(doomed)
        record(
            "toolbar address: deleting the space on screen closes the bar", editing && !manager.isCommandBarVisible,
            "editing \(editing), bar up after \(manager.isCommandBarVisible)")
        manager.isCommandBarVisible = false
        manager.selectSpace(home, animatePosition: false)
        // the delete snapped both positions to its fallback's slot
        manager.spacePagePosition = Double(manager.spaces.firstIndex { $0.id == home.id } ?? 0)
        manager.backdropPosition = manager.spacePagePosition
        manager.focus(tab)
        manager.editAddress()
        manager.close(tab)
        record("toolbar address: closing the page closes the bar", !manager.isCommandBarVisible)
        if let previous { manager.focus(previous) }
        // so does a backup restore, which rebuilds every page under the bar
        let before = manager.sessionSnapshot()
        manager.editAddress()
        let restoring = manager.isCommandBarVisible && manager.commandBarEditsAddress
        SessionStore.save(before)
        manager.reloadFromDisk()
        record(
            "toolbar address: a backup restore closes the bar", restoring && !manager.isCommandBarVisible,
            "editing \(restoring), bar up after \(manager.isCommandBarVisible)")
        manager.isCommandBarVisible = false
        UserDefaults.standard.set(shown, forKey: BrowserToolbar.shownKey)
    }
}
#endif
