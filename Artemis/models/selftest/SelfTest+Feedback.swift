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
    /// everything ticked: a private window still sends neither its page nor a
    /// screenshot, and an ordinary one sends both
    static func testFeedback(manager: TabManager) {
        func report(private isPrivate: Bool) -> [String: Any]? {
            let draft = FeedbackDraft(page: URL(string: "https://example.com/secret"), isPrivate: isPrivate)
            draft.message = "it broke"
            draft.includesPage = true
            draft.includesScreenshot = true
            draft.screenshot = Data([0xFF, 0xD8, 0xFF])
            return draft.body(email: "", diagnostics: nil, events: [])
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let hidden = report(private: true)
        let hiddenFeedback = hidden?["feedback"] as? [String: Any]
        record(
            "feedback: a private window sends no page or screenshot",
            hiddenFeedback?["message"] as? String == "it broke" && hiddenFeedback?["page"] == nil
                && hidden?["attachments"] == nil)
        let shown = report(private: false)
        record(
            "feedback: an ordinary window sends what was ticked",
            (shown?["feedback"] as? [String: Any])?["page"] as? String == "https://example.com/secret"
                && (shown?["attachments"] as? [[String: Any]])?.first?["type"] as? String == "image/jpeg")

        let long = FeedbackDraft(
            page: URL(string: "https://example.com/" + String(repeating: "a", count: 3000)), isPrivate: false)
        long.message = "x" + String(repeating: "😀", count: 5000)
        long.includesPage = true
        let capped = long.body(email: "", diagnostics: nil, events: [])
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["feedback"] as? [String: Any]
        record(
            "feedback: message and address stay within the server's limits",
            (capped?["message"] as? String)?.utf16.count == 7999 && (capped?["page"] as? String)?.count == 2048)

        let refused = FeedbackDraft(page: nil, isPrivate: false)
        refused.phase = .refused
        let hosting = NSHostingView(rootView: FeedbackSheet(draft: refused).environment(manager))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 520)
        hosting.layoutSubtreeIfNeeded()
        record(
            "feedback: the sheet builds and lays out",
            hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0,
            "\(Int(hosting.fittingSize.height)) pt")
    }

    /// a sheet opened over an open Touch ID space, which then locks and opens again
    static func testFeedbackLock(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("feedback lock: a window to open the sheet over", false)
        }
        // a locked space shown in the key window asks by itself, and the suite's owner check says yes
        let home = manager.currentSpace, check = OwnerUnlock.check
        var asks = 0, passes = false
        OwnerUnlock.check = { _ in
            asks += 1
            return passes
        }
        let profile = manager.createProfile(name: "SelfTest Feedback Lock", icon: "lock.fill")
        let vault = Space(name: "SelfTest Feedback Lock", icon: "lock.fill", profileID: profile.id)
        let open = Space(name: "SelfTest Feedback Open", icon: "lock.open.fill", profileID: home.profileID)
        manager.spaces += [vault, open]
        var rows: [BrowserTab] = []
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        defer {
            manager.feedback = nil
            manager.selectSpace(home, animatePosition: false)
            for tab in rows { manager.close(tab, files: false) }
            manager.spaces.removeAll { $0 === vault || $0 === open }
            manager.deleteProfile(profile)
            manager.isSidebarCollapsed = wasCollapsed
            OwnerUnlock.check = check
        }
        for name in ["Feedback Lock A", "Feedback Lock B"] {
            let tab = manager.newTab(url: nil, select: false, in: open, opensBar: false)
            tab.customName = name
            tab.webView.loadHTMLString("<html><body>\(name)</body></html>", baseURL: URL(string: "https://feedback-lock.selftest.example/"))
            await settle { tab.url != nil && !tab.isLoading }
            rows.append(tab)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        let typed = "typed before the lock"
        /// the sheet's last checkbox or its message as typed, however AppKit names them
        func holdsSheet(_ e: NSObject, depth: Int = 0) -> Bool {
            let named = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].map { ax(e, $0) as? String }
            if named.contains("Keep this private") || named.contains(typed) { return true }
            guard depth < 60 else { return false }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).contains { ($0 as? NSObject).map { holdsSheet($0, depth: depth + 1) } == true }
        }
        /// whether the sheet is on screen, given the window a moment to get to `expected`
        func isUp(_ expected: Bool) async -> Bool {
            await settle(.seconds(5)) { holdsSheet(content) == expected }
            return holdsSheet(content)
        }
        /// where on screen the window shows an element whose label and frame `fits`
        func place(_ e: NSObject, depth: Int = 0, where fits: (String, CGRect) -> Bool) -> CGRect? {
            if let label = ax(e, "accessibilityLabel") as? String, let frame = (ax(e, "accessibilityFrame") as? NSValue)?.rectValue,
                window.frame.contains(frame), fits(label, frame)
            {
                return frame
            }
            guard depth < 60, !(e is WKWebView) else { return nil }
            for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                if let found = place(child, depth: depth + 1, where: fits) { return found }
            }
            return nil
        }
        /// a real click on the middle of the element that `fits`, once it has come to rest; false with none on screen
        func click(where fits: (String, CGRect) -> Bool) async -> Bool {
            manager.isCommandBarVisible = false
            var last = CGRect.null, at = CGRect.null
            await settle(.seconds(5)) {
                try? await Task.sleep(for: .milliseconds(150))
                last = at
                at = place(content, where: fits) ?? .null
                return !at.isNull && at == last
            }
            guard !at.isNull, at == last else { return false }
            let spot = window.convertPoint(fromScreen: NSPoint(x: at.midX, y: at.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                ).map(NSApp.sendEvent)
                try? await Task.sleep(for: .milliseconds(80))
            }
            return true
        }
        func dot(_ space: Space) async -> Bool {
            let clicked = await click { label, frame in frame.width < 60 && (label == space.name || label.hasPrefix(space.name + " · ")) }
            await settle { manager.currentSpace === space }
            return clicked && manager.currentSpace === space
        }
        /// a click on the row of a tab of the open space that isn't the one showing
        func row() async -> Bool {
            guard let tab = rows.first(where: { $0.id != manager.selectedTabID }) else { return false }
            let clicked = await click { label, frame in frame.width > 120 && label == tab.customName }
            await settle { manager.selectedTabID == tab.id }
            return clicked && manager.selectedTabID == tab.id
        }
        /// a click on the lock screen's button, which asks the owner once
        func unlock() async -> Bool {
            let before = asks
            let clicked = await click { label, _ in label == "Unlock \(vault.name)" }
            await settle { asks > before }
            return clicked && asks == before + 1
        }
        manager.selectSpace(vault, animatePosition: false)
        SpaceLock.shared.requireUnlock(for: vault)
        manager.feedback = nil
        FeedbackDraft.open(in: manager)
        manager.feedback?.message = typed
        let shown = await isUp(true)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        let whileLocked = await isUp(false)
        SpaceLock.shared.requireUnlock(for: vault)
        let back = await isUp(true)
        record(
            "feedback lock: the sheet is off screen while its space is locked, and back as it was typed once that opens",
            shown && !whileLocked && back && manager.feedback?.message == typed,
            "shown \(shown), while locked \(whileLocked), after \(back), text \(manager.feedback?.message ?? "nil")")

        // off screen, the sheet takes no click from the window under it
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        becomeKey(window)
        await settle(.seconds(10)) { window.isKeyWindow }
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        var hidden = !(await isUp(false))
        var clicks = [await unlock(), await dot(open), await row()]
        record(
            "feedback lock: with the sheet off screen the lock's button, a space and a tab take their clicks",
            hidden && clicks == [true, true, true] && !holdsSheet(content) && manager.feedback?.message == typed,
            "sheet hidden \(hidden); button, space, tab \(clicks)")

        // the same where the window moved on to an open space with the sheet up, and locked there
        manager.selectSpace(vault, animatePosition: false)
        SpaceLock.shared.requireUnlock(for: vault)
        let again = await isUp(true)
        manager.selectSpace(open, animatePosition: false)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        hidden = !(await isUp(false))
        clicks = [await row(), await dot(vault), await unlock()]
        record(
            "feedback lock: and the same once the window has moved on to an open space with the sheet up",
            again && hidden && clicks == [true, true, true] && !holdsSheet(content) && manager.feedback?.message == typed,
            "sheet up \(again) then hidden \(hidden); tab, space, button \(clicks)")

        // Send Feedback while the draft waits off screen asks for its space, and shows the draft only once that opens
        let kept = manager.feedback
        asks = 0
        FeedbackDraft.open(in: manager)
        await settle { asks > 0 }
        try? await Task.sleep(for: .milliseconds(300))
        let refused = asks == 1 && SpaceLock.shared.isLocked(vault) && !holdsSheet(content)
        passes = true
        FeedbackDraft.open(in: manager)
        let returned = await isUp(true)
        passes = false
        record(
            "feedback lock: Send Feedback with a draft off screen asks to open its space: refused nothing changes, passed the draft is back",
            kept != nil && refused && asks == 2 && returned && manager.feedback === kept && kept?.message == typed,
            "refused \(refused), \(asks) asks, back \(returned), text \(manager.feedback?.message ?? "nil")")

        // asked for over a space that is already locked, it has nothing of that space to hide
        manager.feedback = nil
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        FeedbackDraft.open(in: manager)
        manager.feedback?.message = typed
        let overLock = await isUp(true)
        record("feedback lock: Send Feedback over a locked space still opens", SpaceLock.shared.isLocked(vault) && overLock)
    }
}
#endif
