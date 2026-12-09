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
    /// the real field, typed into a character at a time
    static func testCommandBarAutofill(manager: TabManager) async {
        let host = "kvasirfill.selftest.example"
        let tab = manager.newTab(url: URL(string: "https://\(host)/")!, select: false)
        defer { manager.close(tab) }
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("autofill field: the window is up", false)
        }
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(300))
        manager.openNewTabBar()
        await settle(.seconds(6)) { barHasKeyboard(window) }
        // insertText skips the host's hold on keys typed before a fresh field has taken its first update
        try? await Task.sleep(for: .milliseconds(150))
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        guard barHasKeyboard(window) else {
            manager.isCommandBarVisible = false
            return note("autofill field: skipped, the bar's field never took the keyboard (key window \(window.isKeyWindow))")
        }
        func type(_ text: String) async {
            guard let field = field() else { return }
            field.insertText(text, replacementRange: field.selectedRange())
            try? await Task.sleep(for: .milliseconds(150))
        }
        func key(_ code: UInt16, _ scalar: Int, _ flags: NSEvent.ModifierFlags = []) async {
            let characters = String(Character(UnicodeScalar(scalar)!))
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(150))
        }
        func state() -> String { "\(field()?.string ?? "no field") \(field().map { NSStringFromRange($0.selectedRange()) } ?? "")" }
        func shows(_ text: String, selectedFrom start: Int) -> Bool {
            field()?.string == text && field()?.selectedRange() == NSRange(location: start, length: text.count - start)
        }

        await type("k")
        // the first character folds the scope buttons away, which re-hosts the field
        await settle { field()?.string == "k" }
        try? await Task.sleep(for: .milliseconds(600))
        await type("v")
        await settle { shows(host, selectedFrom: 2) }
        record("autofill field: typing finishes a worn-in host, the rest selected", shows(host, selectedFrom: 2), state())
        await type("a")
        record("autofill field: typing over the completion completes again", shows(host, selectedFrom: 3), state())
        field()?.deleteBackward(nil)
        try? await Task.sleep(for: .milliseconds(150))
        record("autofill field: delete takes only the completion", shows("kva", selectedFrom: 3), state())
        await type("s")
        record("autofill field: the next character completes again", shows(host, selectedFrom: 4), state())
        await key(53, 0x1B)
        record("autofill field: esc drops the completion", shows("kvas", selectedFrom: 4), state())
        await type("i")
        await key(48, 0x09)
        let end = host.count
        record("autofill field: ⇥ accepts the completion", shows(host, selectedFrom: end), state())
        field().map { $0.insertText("kvasi", replacementRange: NSRange(location: 0, length: ($0.string as NSString).length)) }
        try? await Task.sleep(for: .milliseconds(150))
        record("autofill field: pasted text is never completed", shows("kvasi", selectedFrom: 5), state())

        await type("r")
        let tabs = manager.currentSpace.tabs.count
        field()?.insertNewline(nil)
        await settle { manager.currentSpace.tabs.count > tabs }
        let opened = manager.selectedTab
        record(
            "autofill field: ↵ opens the completed host",
            opened !== tab && opened?.lastAttemptedURL?.host() == host,
            opened?.lastAttemptedURL?.absoluteString ?? "none")
        if let opened, opened !== tab { manager.close(opened) }
        manager.isCommandBarVisible = false
        await testFillHighlight(manager: manager, window: window)
    }

    /// the window's field editor answers for the ⌘T bar's own field, not one an earlier bar or test left it on
    static func barHasKeyboard(_ window: NSWindow) -> Bool {
        guard let field = (window.firstResponder as? NSTextView)?.delegate as? NSView else { return false }
        return field.window === window && sequence(first: field, next: \.superview).contains { $0 is CommandBarHost }
    }

    /// the completion's highlight is drawn in one colour from the first fill on
    private static func testFillHighlight(manager: TabManager, window: NSWindow) async {
        let host = "rubricfill.selftest.example"
        let tab = manager.newTab(url: URL(string: "https://\(host)/")!, select: false)
        defer { manager.close(tab) }
        try? await Task.sleep(for: .milliseconds(300))
        manager.openNewTabBar()
        await settle(.seconds(6)) { barHasKeyboard(window) }
        // insertText skips the host's hold on keys typed before a fresh field has taken its first update
        try? await Task.sleep(for: .milliseconds(150))
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        // the field editor's own pixels mid-run, and the blend its layer composites with
        func highlight() -> String {
            guard let field = field(), field.selectedRange().length > 0,
                let layout = field.layoutManager, let container = field.textContainer,
                let rep = field.bitmapImageRepForCachingDisplay(in: field.bounds)
            else { return "none \(field()?.string ?? "-") \(field().map { NSStringFromRange($0.selectedRange()) } ?? "")" }
            let glyphs = layout.glyphRange(forCharacterRange: field.selectedRange(), actualCharacterRange: nil)
            let run = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: field.textContainerOrigin.x, dy: field.textContainerOrigin.y)
            field.cacheDisplay(in: field.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / field.bounds.width
            let c = rep.colorAt(x: Int((run.minX + 2) * scale), y: Int((run.minY + 2) * scale))?.usingColorSpace(.sRGB)
            return String(
                format: "%.2f %.2f %.2f blend %@", c?.redComponent ?? -1, c?.greenComponent ?? -1, c?.blueComponent ?? -1,
                sequence(first: field as NSView, next: \.superview).prefix { $0 !== (field.delegate as? NSView)?.superview }
                    .lazy.compactMap { $0.layer?.compositingFilter }.first.map { "\($0)" } ?? "none")
        }
        var seen: [String] = []
        for letter in "rubricf" {
            field().map { $0.insertText(String(letter), replacementRange: $0.selectedRange()) }
            try? await Task.sleep(for: .milliseconds(180))
            seen.append(highlight())
        }
        try? await Task.sleep(for: .milliseconds(800))
        seen.append(highlight())
        let fills = seen.filter { !$0.hasPrefix("none") }
        // a blended selection changes colour on screen as the glass under it settles
        record(
            "autofill field: the completion's highlight keeps one colour while you type",
            fills.count > 2 && Set(fills).count == 1 && fills[0].hasSuffix("blend none"),
            seen.joined(separator: " | "))
        manager.isCommandBarVisible = false
    }
}
#endif
