// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// a back or forward button's history: right-click, control-click, VoiceOver's menu action or a
/// 0.4 s hold opens the tab's list at the button. A sleeping tab's list stays unread until it wakes
@MainActor
final class HistoryMenu {
    let isForward: Bool
    fileprivate weak var tab: BrowserTab?
    fileprivate weak var manager: TabManager?
    fileprivate weak var anchor: NSView?
    /// a hold opened the menu during the current press, so its release doesn't navigate
    private var held = false
    /// the menu on screen, for self-tests
    private(set) static weak var shown: NSMenu?

    init(forward: Bool) { isForward = forward }

    /// true once per press that opened the menu
    func takeHeld() -> Bool {
        defer { held = false }
        return held
    }

    fileprivate func press() { held = false }

    func show(fromHold: Bool = false) {
        guard let anchor, let tab, let manager, let menu = Self.menu(for: tab, forward: isForward, in: manager)
        else { return }
        held = fromHold
        Self.shown = menu
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY - 4), in: anchor)
    }

    /// most recent first, at most 15, then Show Full History. nil when there's nowhere to go
    static func menu(for tab: BrowserTab, forward: Bool, in manager: TabManager) -> NSMenu? {
        guard let list = tab.madeWebView?.backForwardList else { return nil }
        let items = forward ? Array(list.forwardList.prefix(15)) : Array(list.backList.reversed().prefix(15))
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        for item in items {
            let row = NSMenuItem(title: title(of: item), action: #selector(NativeMenu.Item.fire), keyEquivalent: "")
            let target = NativeMenu.Item { [weak tab, weak manager] in
                guard let tab else { return }
                if let click = NSApp.currentEvent.flatMap({ LinkClick.route($0.modifierFlags) }), let manager {
                    manager.openLink(item.url, as: click, from: tab)
                } else {
                    tab.go(to: item)
                }
            }
            row.target = target
            row.representedObject = target
            row.image = icon(for: item.url)
            row.toolTip = item.url.absoluteString
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let full = NativeMenu.Item { [weak manager] in
            (manager?.kind == .main ? manager : BrowserWindows.shared.browserScope)?.openLibrary(.archive, showing: .history)
        }
        let history = NSMenuItem(title: "Show Full History", action: #selector(NativeMenu.Item.fire), keyEquivalent: "")
        history.target = full
        history.representedObject = full
        menu.addItem(history)
        return menu
    }

    private static func title(of item: WKBackForwardListItem) -> String {
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = title.isEmpty ? (item.url.host() ?? item.url.absoluteString) : title
        return text.count > 60 ? String(text.prefix(59)) + "…" : text
    }

    private static func icon(for url: URL) -> NSImage? {
        let image = FaviconStore.shared.icon(for: url.host())?.copy() as? NSImage
            ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        image?.size = NSSize(width: 16, height: 16)
        return image
    }
}

extension View {
    /// `menu` opens over this button; see `HistoryMenu`
    func historyMenu(_ menu: HistoryMenu, tab: BrowserTab?) -> some View {
        background(HistoryMenuAnchor(menu: menu, tab: tab))
            .accessibilityAction(.showMenu) { menu.show() }
    }
}

private struct HistoryMenuAnchor: NSViewRepresentable {
    let menu: HistoryMenu
    let tab: BrowserTab?
    @Environment(TabManager.self) private var manager

    func makeNSView(context: Context) -> HistoryMenuAnchorView { HistoryMenuAnchorView(menu: menu) }

    func updateNSView(_ view: HistoryMenuAnchorView, context: Context) {
        menu.tab = tab
        menu.manager = manager
        menu.anchor = view
    }
}

/// the button's frame; clicks pass through to it, and a window-scoped monitor sees them first
final class HistoryMenuAnchorView: NSView {
    let history: HistoryMenu
    private var monitor: Any?
    /// a run-loop timer, not the main queue, so main-queue work goes on while the menu tracks
    private var hold: Timer?

    init(menu: HistoryMenu) {
        history = menu
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hold?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window === window, !isHiddenOrHasHiddenAncestor else { return event }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        switch event.type {
        case .leftMouseUp:
            hold?.invalidate()
        case .rightMouseDown where inside:
            history.show()
            return nil
        case .leftMouseDown where inside && event.modifierFlags.contains(.control):
            history.show()
            return nil
        case .leftMouseDown where inside:
            history.press()
            hold?.invalidate()
            let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.history.show(fromHold: true) }
            }
            RunLoop.main.add(timer, forMode: .common)
            hold = timer
        default:
            break
        }
        return event
    }
}
