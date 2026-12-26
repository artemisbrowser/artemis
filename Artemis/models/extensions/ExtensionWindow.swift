// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// a browser window as `chrome.windows` sees it: one for the browser, mapped onto the current
/// space's tabs rather than one per space, and one per incognito window, private to its parent
/// profile's controller
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    weak var tabManager: TabManager?
    /// an incognito window's parent profile; nil for the browser
    private let parent: UUID?

    init(tabManager: TabManager, privateTo parent: UUID? = nil) {
        self.tabManager = tabManager
        self.parent = parent
    }

    /// the controller an incognito window belongs to
    @MainActor
    var controller: WKWebExtensionController? { parent.flatMap { WebExtensionRuntime.controllers[$0] } }

    /// the window the user is in (a Scout's page included), or the browser they
    /// were last in when an incognito one has focus. the runtime attaches to the
    /// first manager built, which outlives its own window and need not be on screen
    @MainActor
    var scope: TabManager? {
        if parent != nil { return tabManager }
        if let current = BrowserWindows.shared.current, current.kind != .incognito { return current }
        return BrowserWindows.shared.browserScope ?? tabManager
    }

    /// what a profile's extensions see of this window: the space you're in when it is theirs, or the page
    /// in front is and no lock hides it, else the first of their own. never a tab browsing in another profile,
    /// and incognito ones only in an incognito window. a locked space shows only its favourites
    @MainActor
    private func space(for context: WKWebExtensionContext) -> (tabs: [BrowserTab], selected: BrowserTab?) {
        guard let scope else { return ([], nil) }
        let lock = SpaceLock.shared
        if parent != nil {
            let space = scope.currentSpace
            return (lock.isLocked(space) ? [] : space.tabs, lock.unlocked(space.selectedTab, in: space))
        }
        let profile = context.webExtensionController.flatMap(WebExtensionRuntime.profile(of:))
            ?? Profile.defaultID
        let own = { (tab: BrowserTab) in tab.profileID == profile }
        let front = lock.unlocked(scope.selectedTab, in: scope.currentSpace)
        let space = scope.currentSpace.profileID == profile || front.map(own) == true
            ? scope.currentSpace : scope.spaces.first { $0.profileID == profile }
        // one made a favourite in another profile's space keeps its own profile
        let essentials = scope.core.profiles.flatMap(\.essentials).filter(own)
        let selected = space.flatMap { scope.essential(in: $0) ?? scope.selectedTab(in: $0) } ?? essentials.first
        let open = space.map(lock.isLocked) == true ? [] : space?.tabs ?? []
        return (open.filter(own) + essentials, lock.unlocked(selected.flatMap { own($0) ? $0 : nil }, in: space))
    }

    /// favourites are open tabs too, and WebKit throws the whole list away when
    /// it doesn't contain `activeTab` — leaving `tabs.query` with nothing
    @MainActor
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        space(for: context).tabs
    }

    @MainActor
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        space(for: context).selected.flatMap { $0.isPrivate == (parent != nil) ? $0 : nil }
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType {
        .normal
    }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = Lobby.keyWindow else { return .normal }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        return window.isMiniaturized ? .minimized : .normal
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { parent != nil }

    func frame(for context: WKWebExtensionContext) -> CGRect {
        Lobby.keyWindow?.frame ?? .zero
    }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        Lobby.keyWindow?.screen?.frame ?? NSScreen.main?.frame ?? .zero
    }

    func focus(for context: WKWebExtensionContext) async throws {
        await MainActor.run {
            let own = parent == nil ? nil : tabManager.flatMap(BrowserWindows.shared.window(of:))
            (own ?? Lobby.keyWindow)?.makeKeyAndOrderFront(nil)
        }
    }
}

/// a window an extension made with `windows.create`. its pages are tabs of the browser window;
/// to the extension it is a window of its own, gone when the last of them closes
final class CreatedExtensionWindow: NSObject, WKWebExtensionWindow {
    var pages: [BrowserTab]
    weak var controller: WKWebExtensionController?
    private let type: WKWebExtension.WindowType

    init(pages: [BrowserTab], type: WKWebExtension.WindowType, controller: WKWebExtensionController) {
        self.pages = pages
        self.type = type
        self.controller = controller
    }

    /// a page whose space has since locked drops out until it opens
    private var shown: [BrowserTab] { pages.filter { !$0.isLockedAway } }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { shown }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { shown.first }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { type }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { pages.contains(where: \.isPrivate) }

    func focus(for context: WKWebExtensionContext) async throws {
        try await MainActor.run {
            guard let page = shown.first else { throw ExtensionManager.tabLocked }
            page.manager?.selectedTabID = page.id
        }
    }

    func close(for context: WKWebExtensionContext) async throws {
        try await MainActor.run {
            if shown.isEmpty { throw ExtensionManager.tabLocked }
            for page in shown { page.manager?.close(page, files: false) }
        }
    }
}
