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
    /// The card's pages share one AppKit stack: the shown page is unhidden and
    /// takes the pointer, and the page it replaced is hidden or let go once the
    /// fade has landed.
    static func testPageStack(manager: TabManager) async {
        let previous = manager.selectedTabID
        let first = manager.newTab(url: nil, select: true)
        await load(first, html: "<html><body>first</body></html>")
        let second = manager.newTab(url: nil, select: true)
        await load(second, html: "<html><body>second</body></html>")
        defer {
            manager.close(first)
            manager.close(second)
            manager.selectedTabID = previous
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard let stack = second.webHost?.superview as? PageStackView else {
            record("page stack: hosts the shown page", false, "no stack")
            return
        }
        // a page with a load error is mounted but not shown, so name it when a check fails
        record("page stack: hosts the shown page", second.webHost?.isHidden == false, second.loadError ?? "")
        record(
            "page stack: the window renders in named Display P3",
            stack.window?.colorSpace == .displayP3, stack.window?.colorSpace?.localizedName ?? "none")

        // as from this page to an empty space: only a page that has shown fades out
        stack.update(tabs: [second], shownID: nil, isCovered: false)
        let leaving = second.webHost?.layer?.animation(forKey: "fade")
        record(
            "page stack: a page fading out alone shows until its fade begins", leaving?.fillMode == .backwards,
            leaving.map { $0.fillMode.rawValue } ?? "no fade")
        stack.update(tabs: [second], shownID: nil, isCovered: false)
        record(
            "page stack: a page fading out alone stays gone when its fade ends", second.webHost?.alphaValue == 0,
            "opacity after its fade \(second.webHost?.alphaValue ?? -1)")
        stack.update(tabs: [second], shownID: second.id, isCovered: false)
        try? await Task.sleep(for: .milliseconds(300))

        manager.selectedTabID = first.id
        try? await Task.sleep(for: .milliseconds(500))
        let host = first.webHost
        record(
            "page stack: the switched-to page is shown in the same stack",
            host?.superview === stack && host?.isHidden == false && first.webView.superview === host,
            first.loadError ?? "")
        record(
            "page stack: the page switched from is hidden or let go",
            second.webHost.map { $0.isHidden || $0.superview == nil } ?? true)
        record(
            "page stack: a page entering the window doesn't hold main until it paints",
            BrowserTab.skipsPaintWait
                && first.webView.configuration.spiValue(forKey: "_waitsForPaintAfterViewDidMoveToWindow") as? Bool == false)
        let centre = stack.convert(NSPoint(x: stack.bounds.midX, y: stack.bounds.midY), to: stack.superview)
        record(
            "page stack: only the shown page takes the pointer",
            host.map { stack.hitTest(centre)?.isDescendant(of: $0) == true } ?? false)

        // a window that turns key before its manager registers, as ⌘N's can, takes the page
        // it shows once it registers; the window it took the page from keeps a still
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true } }
        let opening = KeyWindow(contentRect: stack.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        opening.isReleasedWhenClosed = false
        let slot = WebHostView(frame: stack.bounds)
        slot.tab = first
        opening.contentView?.addSubview(slot)
        let refused = first.webView.window !== opening
        BrowserWindows.shared.register(TabManager(kind: .main, startingOn: manager.selectedSpaceID), for: opening)
        await settle { first.webView.window === opening }
        record(
            "page stack: a key window takes its page once it registers",
            refused && first.webView.window === opening, "refused before \(refused)")
        await settle { first.stillFrame != nil }
        record("page stack: the window it took the page from keeps a still", first.stillFrame != nil)
        slot.removeFromSuperview()
        opening.close()

        // a hidden mount in the key window, as a warm neighbour is, leaves alone a page that
        // another window holds; showing it here takes it
        guard let window = stack.window else { return }
        becomeKey(window)
        guard window.isKeyWindow else {
            return note("page stack: skipped the cross-window claim — the browser window wasn't key")
        }
        let held = manager.newTab(url: nil, select: false)
        await load(held, html: "<html><body>held</body></html>")
        let elsewhere = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        elsewhere.isReleasedWhenClosed = false
        BrowserWindows.shared.register(TabManager(kind: .main, startingOn: manager.selectedSpaceID), for: elsewhere)
        let away = WebHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        away.tab = held
        elsewhere.contentView?.addSubview(away)
        let warm = WebHostView(frame: stack.bounds)
        warm.tab = held
        warm.isHidden = true
        stack.addSubview(warm)
        record(
            "page stack: a hidden mount leaves a page another window holds",
            held.webView.window === elsewhere, String(describing: held.webView.window))
        warm.removeFromSuperview()
        manager.selectedTabID = held.id
        await settle { held.webView.window === window }
        record("page stack: showing it in the key window takes it", held.webView.window === window)
        away.removeFromSuperview()
        elsewhere.close()

        // a new window opens on the page this one shows: it takes the page, this one keeps a still
        guard let opened = await Scripting.openWindow(incognito: false, on: manager.selectedSpaceID),
            let second = BrowserWindows.shared.window(of: opened)
        else {
            manager.close(held)
            return record("page stack: a new window opens", false)
        }
        await settle { held.webView.window === second }
        if second.isKeyWindow {
            record(
                "page stack: a new window on the shown page takes it",
                held.webView.window === second,
                "shows held \(opened.isShowing(held)), in \(String(describing: held.webView.window))")
            await settle { held.stillFrame != nil }
            record("page stack: and the window it left keeps a still of it", held.stillFrame != nil)
        } else {
            note("page stack: skipped the new-window claim — the new window wasn't key")
        }
        second.close()
        becomeKey(window)
        await settle { held.webView.window === window }
        manager.close(held)
    }
}
#endif
