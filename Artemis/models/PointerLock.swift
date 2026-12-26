// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// the page that has taken the mouse, as games do. WebKit itself gives it back when the page
/// is hidden, loses focus or navigates, or its window stops being key
enum PointerLock {
    private static weak var holder: BrowserTab?
    private static var prompts: Task<Void, Never>?
    private static var escape: Any?
    static var isHeld: Bool { holder != nil }
    static func isHeld(by tab: BrowserTab) -> Bool { holder === tab }

    /// whether `tab` may have the mouse: only after a click in this page since it loaded, and since the last Esc
    static func take(for tab: BrowserTab) -> Bool {
        guard let page = tab.madeWebView as? ArtemisWebView, let press = page.lastPress?.at, press > tab.committedAt,
            let window = page.window, window.isKeyWindow, window.attachedSheet == nil, !tab.isMiniPlayerActive,
            AgentBridge.shared.task(of: tab.id)?.isWorking != true, isClear(for: tab)
        else { return false }
        end()
        holder = tab
        prompts = Task { [weak tab] in
            for await clear in Observations({ tab.map(isClear) ?? false }) where !clear { free() }
        }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak page] event in
            guard event.keyCode == 53 else { return event }
            page?.forgetPress()
            // a page that hangs never handles the Esc itself
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if let page, page.lastPress == nil, holder?.madeWebView === page { free() }
            }
            return event
        }
        FullscreenNotice.update(for: tab)
        return true
    }

    /// WebKit has given the mouse back
    static func lost(by tab: BrowserTab) {
        guard holder === tab else { return }
        end()
        FullscreenNotice.update(for: tab)
        DispatchQueue.main.async { [weak tab] in
            guard let page = tab?.madeWebView, let window = page.window, window.firstResponder === window else { return }
            window.makeFirstResponder(page)
        }
    }

    /// WebKit has no call to give the mouse back, but does so at once, even from a hung page, when the page loses focus
    private static func free() { holder?.madeWebView?.window?.makeFirstResponder(nil) }

    private static func end() {
        holder = nil
        prompts?.cancel()
        escape.map(NSEvent.removeMonitor)
        escape = nil
    }

    /// `tab` is on screen in an open space, with no question over it or beside it
    private static func isClear(for tab: BrowserTab) -> Bool {
        let windows = BrowserWindows.shared.allManagers.filter { $0.shows(tab.id) }
        return !windows.isEmpty && tab.pendingDialog == nil
            && windows.allSatisfy { window in
                window.currentPermissionRequest == nil && window.currentAgentFill == nil
                    && !window.tabs.contains { $0.pendingDialog != nil && window.shows($0.id) }
            }
    }
}

/// WebKit asks for these at run time and refuses every lock without them
extension BrowserTab {
    @objc(_webViewDidRequestPointerLock:completionHandler:)
    func _webViewDidRequestPointerLock(_ webView: WKWebView, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(!refusesHeld() && PointerLock.take(for: self))
    }

    @objc(_webViewDidLosePointerLock:)
    func _webViewDidLosePointerLock(_ webView: WKWebView) { PointerLock.lost(by: self) }
}
