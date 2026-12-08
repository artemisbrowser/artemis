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
    /// a new incognito window, like any window opening on an empty space, shows the
    /// bar ⌘T shows and its first pick opens there; ⌘L still grows out of the pill
    static func testIncognitoBar(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        let toolbar = defaults.object(forKey: BrowserToolbar.shownKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: BrowserToolbar.shownKey)
        defer {
            defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
            defaults.set(toolbar, forKey: BrowserToolbar.shownKey)
        }
        func barState(_ m: TabManager) -> String {
            "visible \(m.isCommandBarVisible) address \(m.commandBarEditsAddress) "
                + "origin \(String(describing: m.addressBarOrigin)) tabs \(m.currentSpace.tabs.count)"
        }
        func showsNewTabBar(_ m: TabManager) -> Bool {
            m.isCommandBarVisible && !m.commandBarEditsAddress && m.addressBarOrigin == nil
        }

        guard let incognito = await Scripting.openWindow(incognito: true),
            let window = BrowserWindows.shared.window(of: incognito)
        else { return record("incognito bar: a new incognito window opens", false) }
        await settle { incognito.isCommandBarVisible }
        record(
            "incognito bar: a new window opens on no page, straight to the ⌘T bar",
            showsNewTabBar(incognito) && incognito.currentSpace.tabs.isEmpty, barState(incognito))
        record(
            "incognito bar: a window with no page yet is announced to extensions",
            ExtensionManager.shared.privateWindow(of: incognito) != nil)

        // a url, so no engine suggestions go out
        let url = URL(string: "https://incognito-bar.selftest.example/")!
        becomeKey(window)
        await settle { window.firstResponder is NSTextView }
        // the window's first responder: a window that isn't key hands it the keyboard once it is
        let field = window.firstResponder as? NSTextView
        record(
            "incognito bar: the ⌘T bar's field has the window's keyboard", field != nil,
            "first responder \(window.firstResponder.map { "\(type(of: $0))" } ?? "none") key \(window.isKeyWindow)")
        if let field {
            field.insertText(url.absoluteString, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
            // typing folds the scope buttons away, which re-hosts the field
            try? await Task.sleep(for: .milliseconds(600))
            (window.firstResponder as? NSTextView)?.insertNewline(nil)
            await settle { !incognito.isCommandBarVisible }
            record("incognito bar: ↵ closes the bar", !incognito.isCommandBarVisible, barState(incognito))
        }
        await settle { incognito.selectedTab != nil }
        let page = incognito.selectedTab
        record(
            "incognito bar: a pick opens the window's first page there, privately",
            incognito.currentSpace.tabs.count == 1 && page?.isPrivate == true
                && page?.lastAttemptedURL?.host() == url.host()
                && !manager.spaces.contains { $0.tabs.contains { $0 === page } },
            "\(barState(incognito)) loaded \(page?.lastAttemptedURL?.absoluteString ?? "none")")

        incognito.urlFieldFocusRequest += 1
        await settle { incognito.isCommandBarVisible }
        record(
            "incognito bar: ⌘L on its page still grows the address bar out of the pill",
            incognito.isCommandBarVisible && !incognito.commandBarEditsAddress && incognito.addressBarOrigin != nil,
            barState(incognito))
        incognito.isCommandBarVisible = false
        await settle { incognito.addressBarOrigin == nil }
        window.close()

        let empty = Space(name: "SelfTest Empty", icon: "circle.fill")
        manager.spaces.append(empty)
        if let opened = await Scripting.openWindow(incognito: false, on: empty.id) {
            await settle { opened.isCommandBarVisible }
            record(
                "incognito bar: a new window onto an empty space opens the same ⌘T bar",
                showsNewTabBar(opened) && opened.selectedSpaceID == empty.id, barState(opened))
            let blank = URL(string: "about:blank")!
            opened.adoptIntoBrowser(blank, into: empty)
            record(
                "incognito bar: a page handed to that window shows, the bar closed over it",
                !opened.isCommandBarVisible && opened.selectedTab?.lastAttemptedURL == blank, barState(opened))
            let fresh = opened.newTab()
            await settle { opened.isCommandBarVisible }
            record(
                "incognito bar: a blank new tab opens the full ⌘T bar, not the address bar",
                showsNewTabBar(opened), barState(opened))
            let count = opened.currentSpace.tabs.count
            let pick = URL(string: "https://blank-tab.selftest.example/")!
            let engine = CommandBarEngine(manager: opened)
            if let first = engine.items(input: pick.absoluteString, scope: nil, textHits: [], suggestions: []).first {
                engine.run(first, input: pick.absoluteString, launch: engine.launch(for: [], address: false))
            }
            record(
                "incognito bar: its pick loads in that blank tab rather than beside it",
                opened.currentSpace.tabs.count == count && fresh.lastAttemptedURL?.host() == pick.host(),
                "tabs \(count) → \(opened.currentSpace.tabs.count), loaded \(fresh.lastAttemptedURL?.absoluteString ?? "none")")
            BrowserWindows.shared.window(of: opened)?.close()
        } else {
            record("incognito bar: a new window opens", false)
        }
        manager.deleteSpace(empty)
        if let main = mainWindow() { becomeKey(main) }
    }

    // MARK: - chrome.proxy compat layer
}
#endif
