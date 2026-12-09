// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit
import SwiftUI

/// an empty animation controller: claiming a force click without WebKit's
/// preview. WebKit only accepts one that conforms to AppKit's (unexported)
/// NSImmediateActionAnimationController, so the conformance is added at runtime
private final class PeekActionController: NSObject {
    private static let conforms: Void = {
        if let p = objc_getProtocol("NSImmediateActionAnimationController") {
            class_addProtocol(PeekActionController.self, p)
        }
    }()

    override init() {
        _ = Self.conforms
        super.init()
    }
}

/// the web view behind every tab: a force click on a link opens Peek, and the
/// context menu gains extension items, which WebKit builds but an embedder must
/// splice in itself from `willOpenMenu`
final class ArtemisWebView: WKWebView {
    /// set by `BrowserTab.configureWebView`; weak, since the tab owns the view
    weak var owningTab: BrowserTab?
    /// the link a force click is pressing on, claimed from WebKit's own
    /// force-click gesture so WebKit also drops the click that ends it
    private var forcedLink: URL?

    /// WebKit SPI: a force click is starting over `hitTestResult`. a link claims
    /// it (opening Peek, not Quick Look); anything else gets the system's (nil)
    @objc(_immediateActionAnimationControllerForHitTestResult:withType:userData:)
    func immediateActionController(_ hitTestResult: NSObject, type: Int, userData: AnyObject?) -> AnyObject? {
        let url = hitTestResult.spiValue(forKey: "absoluteLinkURL") as? URL
        guard let url, url.scheme == "http" || url.scheme == "https" else {
            forcedLink = nil
            return nil
        }
        forcedLink = url
        // WebKit has just drawn its yellow link highlight; clear it before it grows
        dismissLinkHighlight()
        return PeekActionController()
    }

    /// WebKit SPI: the force click went all the way down
    @objc(_completeImmediateActionAnimation)
    func completeImmediateAction() { completeForceClick(held: NSEvent.pressedMouseButtons & 1 != 0) }

    /// Peek opens at once; a press still `held` has its mouse-up handed to this page, which
    /// would otherwise go to the Peek above it and leave the page with its button down
    func completeForceClick(held: Bool) {
        dismissLinkHighlight()
        guard let url = forcedLink else { return }
        forcedLink = nil
        if held {
            var monitor: Any?
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                if let monitor { NSEvent.removeMonitor(monitor) }
                guard let self, event.window === window else { return event }
                mouseUp(with: event)
                return nil
            }
        }
        DispatchQueue.main.async { [weak self] in self?.owningTab?.onOpenLink?(url, .peek) }
    }

    private func dismissLinkHighlight() {
        let dismiss = Selector(("_dismissContentRelativeChildWindows"))
        if responds(to: dismiss) { perform(dismiss) }
    }

    @objc(_cancelImmediateActionAnimation)
    func cancelImmediateAction() { forcedLink = nil }

    /// the login keys over this page, which go wherever a page slot holds it
    var loginKeys: LoginKeys?

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        loginKeys?.mount()
    }

    /// where and when the page was last pressed, in window points: a download flies from the click that started it
    private(set) var lastPress: (point: NSPoint, at: Date)?

    override func mouseDown(with event: NSEvent) {
        guard !isOverSidebar(event) else { return }
        lastPress = (event.locationInWindow, .now)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard !isOverSidebar(event) else { return }
        super.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !isOverSidebar(event) else { return }
        super.rightMouseDown(with: event)
    }

    /// mouse buttons 4 and 5 go back and forward on release, after the page has seen it
    override func otherMouseUp(with event: NSEvent) {
        guard !isOverSidebar(event) else { return }
        super.otherMouseUp(with: event)
        switch event.buttonNumber {
        case 3: owningTab?.goBack()
        case 4: owningTab?.goForward()
        default: break
        }
    }

    /// SwiftUI hands a press the sidebar's host left unhandled on to the page under it
    private func isOverSidebar(_ event: NSEvent) -> Bool {
        guard let frame = window?.contentView?.superview, let hit = frame.hitTest(event.locationInWindow) else { return false }
        return sequence(first: hit, next: \.superview).contains { $0 is PassthroughHostingView<AnyView> }
    }

    /// login keys stand aside while the page moves under them, before WebKit scrolls or zooms it
    override func scrollWheel(with event: NSEvent) {
        loginKeys?.settle()
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        loginKeys?.settle()
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        loginKeys?.settle()
        super.smartMagnify(with: event)
    }

    /// ⇧⌘V the page let through pastes plain here: AppKit gives it to ⌘V's Paste
    /// whenever SwiftUI is mid-rebuild of the Edit menu
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌃⇥ is the text system's next-key-view command: WebKit runs it and never hands the key back
        if event.keyCode == 48, event.modifierFlags.intersection([.control, .command, .option]) == .control {
            return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        }
        if super.performKeyEquivalent(with: event) { return true }
        guard window?.firstResponder === self,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
            event.charactersIgnoringModifiers?.lowercased() == "v"
        else { return false }
        return NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: self, from: nil)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab = owningTab else { return }
        trim(menu)

        // WebKit only offers Copy when there is a selection, so its presence is
        // the signal — the selection itself can only be read asynchronously, and
        // a menu is built synchronously
        if menu.items.contains(where: { $0.identifier?.rawValue.hasSuffix("Copy") == true }) {
            menu.addItem(.separator())
            menu.addItem(item("Translate Selection…", #selector(translateSelection)))
        }

        if let manager = tab.manager, manager.selectedTab === tab, manager.kind != .scout, BoostInjection.isAvailable,
            BoostStore.site(of: tab.url) != nil, !SpaceLock.shared.isLocked(manager.currentSpace)
        {
            menu.addItem(.separator())
            menu.addItem(item("Hide Elements…", #selector(hideElements)))
        }

        if let space = tab.manager?.space(of: tab), let group = space.splitGroup(containing: tab.id) {
            menu.addItem(.separator())
            let others = group.tabIDs.filter { $0 != tab.id }
            if group.isLinked {
                menu.addItem(item("Unlink Panes", #selector(unlinkPanes)))
            } else if others.count == 1 {
                menu.addItem(item("Open Links in Other Pane", #selector(linkPane(_:)), others[0]))
            } else {
                let links = NSMenuItem(title: "Open Links In", action: nil, keyEquivalent: "")
                links.submenu = NSMenu()
                for id in others {
                    let title = space.tabs.first { $0.id == id }?.displayTitle ?? "Pane"
                    links.submenu?.addItem(item(title, #selector(linkPane(_:)), id))
                }
                menu.addItem(links)
            }
            menu.addItem(item("Close Pane", #selector(closePane)))
        }

        let extensionItems = (tab.manager.map(ExtensionManager.shared.enabledExtensions(in:)) ?? [])
            .filter { $0.context.isLoaded }
            .flatMap { $0.context.menuItems(for: tab) }
        if !extensionItems.isEmpty {
            menu.addItem(.separator())
            extensionItems.forEach { menu.addItem($0) }
        }
        var afterSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, afterSeparator { menu.removeItem(item) }
            afterSeparator = item.isSeparatorItem
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    /// WebKit's niche items go, its "New Window" items open tabs here, and its search and PiP use Artemis's own
    private func trim(_ menu: NSMenu) {
        let dropped = Set(
            ["OpenLink", "CopySubject", "RevealImage", "Translate", "SpellingMenu", "SubstitutionsMenu", "SpeechMenu",
             "ShowHideMediaControls", "ToggleVideoViewer"].map { "WKMenuItemIdentifier" + $0 })
        for item in menu.items {
            guard let id = item.identifier?.rawValue else {
                if item.hasSubmenu { menu.removeItem(item) }
                continue
            }
            if dropped.contains(id) { menu.removeItem(item) }
            item.title = item.title.replacingOccurrences(of: "in New Window", with: "in New Tab")
            if id == "WKMenuItemIdentifierSearchWeb" {
                item.title = "Search with \(SearchEngine.current.label)"
                (item.target, item.action) = (self, #selector(searchSelection))
            } else if id == "WKMenuItemIdentifierTogglePictureInPicture" {
                (item.target, item.action) = (self, #selector(pictureInPicture))
            }
        }
    }

    private func item(_ title: String, _ action: Selector, _ represented: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = represented
        return item
    }

    @objc private func searchSelection() {
        let js = "(e => e && 'selectionStart' in e && e.value ? e.value.slice(e.selectionStart, e.selectionEnd) : '')"
            + "(document.activeElement) || getSelection().toString()"
        evaluateJavaScript(js) { [weak self] result, _ in
            guard let text = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                let url = URLInput.searchURL(for: text)
            else { return }
            _ = self?.owningTab?.manager?.newTab(url: url, opensBar: false)
        }
    }

    @objc private func pictureInPicture() {
        guard let tab = owningTab else { return }
        tab.manager?.miniPlayer.toggle(tab)
    }

    @objc private func linkPane(_ sender: NSMenuItem) {
        guard let tab = owningTab, let target = sender.representedObject as? BrowserTab.ID,
            let group = tab.manager?.space(of: tab)?.splitGroup(containing: tab.id)
        else { return }
        tab.manager?.setSplitLink(group, source: tab.id, target: target)
    }

    @objc private func unlinkPanes() {
        guard let tab = owningTab, let group = tab.manager?.space(of: tab)?.splitGroup(containing: tab.id) else { return }
        tab.manager?.clearSplitLink(group)
    }

    @objc private func closePane() {
        guard let tab = owningTab else { return }
        tab.manager?.removeFromSplit(tab)
    }

    @objc private func hideElements() { owningTab?.manager?.zap() }

    @objc private func translateSelection() {
        guard let tab = owningTab else { return }
        Task { @MainActor in await tab.translateSelection() }
    }
}
