// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// opens an incognito window from anywhere; each browses in a jar of its own that
/// goes when it closes
@MainActor
enum IncognitoWindow {
    static let id = "incognito"

    /// the scene opener, captured from the first browser window that appears
    static var openWindow: OpenWindowAction?
    /// whose history the next window reads for suggestions
    fileprivate static var pendingParent: Profile.ID?
    /// the page the next window opens on, instead of the ⌘T bar
    fileprivate static var pendingURL: URL?

    /// `opener` is the menu's own, which works before any browser window has appeared
    static func open(_ opener: OpenWindowAction? = nil) {
        guard let opener = opener ?? openWindow else { return chooseNewWindowItem(.incognito) }
        pendingParent = BrowserWindows.shared.browserScope?.currentProfile.id
        opener(id: id)
    }

    /// `url` in the front incognito window, else in a new one
    static func open(_ url: URL) {
        let windows = BrowserWindows.shared
        if let front = NSApp.orderedWindows.lazy.compactMap(windows.manager(for:)).first(where: { $0.kind == .incognito }) {
            front.revealTab(front.newTab(url: url))
        } else {
            pendingURL = url
            open()
        }
    }

    /// the File menu's item for `command`, found by its title since its key can be rebound or removed.
    /// The browser window it opens keeps its space: only the item chosen by hand starts on the first
    static func chooseNewWindowItem(_ command: ShortcutCommand) {
        let items = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
        guard let item = items.first(where: { $0.title == command.title }), let action = item.action else { return }
        if command == .newWindow { BrowserWindows.shared.isChoosingNewWindow = true }
        NSApp.sendAction(action, to: item.target, from: item)
        if command == .newWindow { BrowserWindows.shared.browserWindowAsked = true }
    }
}

/// one incognito window: its own manager over one private space, never in the
/// shared spaces and never restored
struct IncognitoWindowRoot: View {
    @State private var box = IncognitoManagerBox()

    var body: some View {
        let manager = box.resolve()
        MainView()
            .environment(manager)
            .environment(manager.tooltipState)
            .background(WindowBinder(manager: manager))
    }
}

@MainActor
private final class IncognitoManagerBox {
    private var manager: TabManager?

    func resolve() -> TabManager {
        if let manager { return manager }
        let core = BrowserCore.shared
        let made = TabManager(core: core, kind: .incognito)
        made.openIncognitoSpace(
            parent: core.profile(IncognitoWindow.pendingParent) ?? core.defaultProfile)
        IncognitoWindow.pendingParent = nil
        if let url = IncognitoWindow.pendingURL.take() { made.newTab(url: url) }
        manager = made
        return made
    }
}

/// stands before SwiftUI's own window delegate, which has no say in a close, so an incognito window waits for its
/// pages' leave prompts; everything else goes through to it
final class IncognitoClose: NSObject, NSWindowDelegate {
    private static var key: UInt8 = 0
    private weak var inner: NSWindowDelegate?

    /// the window holds it: a delegate is a weak reference, still called as the window goes
    static func watch(_ window: NSWindow) {
        guard !(window.delegate is IncognitoClose) else { return }
        let close = IncognitoClose()
        close.inner = window.delegate
        objc_setAssociatedObject(window, &key, close, .OBJC_ASSOCIATION_RETAIN)
        window.delegate = close
    }

    func windowShouldClose(_ window: NSWindow) -> Bool {
        guard BrowserWindows.shared.manager(for: window)?.mayClose(window) != false else { return false }
        return inner?.windowShouldClose?(window) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || inner?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { inner }
}
