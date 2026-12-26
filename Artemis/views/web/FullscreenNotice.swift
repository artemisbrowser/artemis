// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// names the site that took the whole screen or the mouse, from a window of the app's above WebKit's:
/// the page draws what it likes under it but can't cover, click or dismiss it
enum FullscreenNotice {
    private static var panel: NSPanel?
    private static weak var owner: BrowserTab?
    private static var dismissal: Task<Void, Never>?
    private static var names = (isFull: false, hasMouse: false)

    /// what the site has taken, as that changes. Over a page still full screen a notice that is up only stays longer
    /// or adds the mouse, so whatever the page does with the mouse can't take it down early or flicker it
    static func update(for tab: BrowserTab) {
        let isFull = tab.madeWebView?.fullscreenState == .inFullscreen, hasMouse = PointerLock.isHeld(by: tab)
        guard isFull || hasMouse || owner === tab else { return }
        if isFull, owner === tab, panel != nil, names.isFull, names.hasMouse || !hasMouse { return dismissLater() }
        hide()
        guard isFull || hasMouse else { return }
        names = (isFull, hasMouse)
        let taken = isFull ? hasMouse ? "full screen and using your mouse" : "full screen" : "using your mouse"
        show("\(name(of: tab)) is \(taken). Press Esc to \(isFull ? "exit" : "get it back").", for: tab)
    }

    private static func name(of tab: BrowserTab) -> String {
        let site = UrlField.displayText(for: tab)
        return site == UrlField.displayText(for: nil) ? "This page" : site
    }

    private static func show(_ text: String, for tab: BrowserTab) {
        guard let window = tab.webView.window else { return }
        CopyNotice.hide()
        panel = NSPanel.notice(text, over: window)
        owner = tab
        dismissLater()
    }

    /// how far down `window` a notice that is up reaches
    static func depth(in window: NSWindow) -> CGFloat {
        panel.flatMap { $0.parent === window ? window.frame.maxY - $0.frame.minY : nil } ?? 0
    }

    private static func dismissLater() {
        dismissal?.cancel()
        dismissal = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { hide() }
        }
    }

    private static func hide() {
        dismissal?.cancel()
        panel?.dropNotice()
        panel = nil
    }
}

/// says which link ⇧⌘C took, below a full-screen notice that is up
enum CopyNotice {
    private(set) static var shown: (text: String, panel: NSPanel)?
    private static var dismissal: Task<Void, Never>?

    static func show(_ text: String, over window: NSWindow) {
        if shown?.text != text || shown?.panel.parent !== window {
            hide()
            shown = (text, NSPanel.notice(text, over: window, below: FullscreenNotice.depth(in: window)))
        }
        AccessibilityNotification.Announcement(text).post()
        dismissal?.cancel()
        dismissal = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { hide() }
        }
    }

    static func hide() {
        dismissal?.cancel()
        shown?.panel.dropNotice()
        shown = nil
    }
}

private extension NSPanel {
    static func notice(_ text: String, over window: NSWindow, below depth: CGFloat = 0) -> NSPanel {
        var notice = Notice(text: text)
        let measure = NSHostingController(rootView: notice)
        var size = measure.sizeThatFits(in: NSSize(width: 10_000, height: 10_000))
        if size.width > 592 {
            notice.wraps = true
            measure.rootView = notice
            size = measure.sizeThatFits(in: NSSize(width: 592, height: 400))
        }
        let shown = NSPanel(
            contentRect: NSRect(
                x: window.frame.midX - size.width / 2, y: window.frame.maxY - size.height - (depth > 0 ? depth + 8 : 24),
                width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.isOpaque = false
        shown.backgroundColor = .clear
        shown.ignoresMouseEvents = true
        shown.animationBehavior = .none
        let host = NSHostingView(rootView: notice)
        host.sizingOptions = []
        shown.contentView = host
        window.addChildWindow(shown, ordered: .above)
        return shown
    }

    func dropNotice() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

private struct Notice: View {
    let text: String
    var wraps = false

    var body: some View {
        Text(text)
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: !wraps, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
    }
}
