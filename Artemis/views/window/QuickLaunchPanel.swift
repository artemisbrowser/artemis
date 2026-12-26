// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// ⌘⌥N from anywhere: the command bar in a panel over whatever app is in front,
/// opening what you pick in a Scout window, never in the browser's tabs
@MainActor
enum QuickLaunch {
    private(set) static var panel: NSPanel?
    private static var host: CommandBarHost?
    private static var resignObserver: NSObjectProtocol?
    /// the app the keyboard was in: a close that opened nothing hands it back, a Scout opened
    /// returns to it on closing, and a pick that opens another app gives it up
    static var previousApp: NSRunningApplication?
    private static weak var previousKey: NSWindow?
    private static var opening = 0
    private static let tooltips = TooltipState()

    static var isShown: Bool { host?.shown == true }

    static func toggle() {
        if isShown { close() } else { show() }
    }

    private static func show() {
        // the profile ⌘T would search in the browser window focused last; never incognito's
        guard let manager = BrowserWindows.shared.browserOrSeed else { return }
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let area = area(under: NSEvent.mouseLocation, screens: screens) else { return }
        let (window, host) = panel.flatMap { panel in self.host.map { (panel, $0) } } ?? make(manager)
        window.setFrame(area, display: false)
        // reopened mid-close, it keeps the keyboard's owner from the first open
        if NSApp.keyWindow !== window {
            previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
            previousKey = NSApp.isActive ? NSApp.keyWindow : nil
        }

        // from another app: main and key before activating, as activation raises both and
        // the browser window would otherwise be main; activating while already frontmost
        // hands key straight back to the browser window, closing the panel on the spot
        let fromAnotherApp = previousApp != nil
        (window as? LauncherPanel)?.takesMain = fromAnotherApp
        // over Artemis the bar sits where ⌘T's would in a window filling this screen; over another app, top right
        host.corner = fromAnotherApp
        window.makeKeyAndOrderFront(nil)
        if fromAnotherApp {
            window.makeMain()
            NSApp.activate(ignoringOtherApps: true)
        }
        host.update(shown: true, address: false, environment: environment(manager), animated: true)
        // after the focus settles: the shuffle of becoming key is itself a
        // resign for whatever held it, and it lands before the panel is up
        opening += 1
        let open = opening
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard isShown, open == opening else { return }
            guard window.isKeyWindow else { return close() }
            // main only to settle the activation; after that nothing should pick it as one
            (window as? LauncherPanel)?.takesMain = false
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { close() }
            }
        }
    }

    /// the visible frame of the screen under `point`, else of the menu bar's; global coordinates
    static func area(under point: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        (screens.first { NSMouseInRect(point, $0.frame, false) } ?? screens.first)?.visible
    }

    static func close() {
        guard let host, host.shown, let panel else { return }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if panel.isKeyWindow {
            if let previousApp { previousApp.activate(from: .current, options: []) } else { previousKey?.makeKey() }
        }
        host.update(shown: false, address: false, environment: host.rootView.environment, animated: true)
    }

    private static func make(_ manager: TabManager) -> (NSPanel, CommandBarHost) {
        let window = LauncherPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = CommandBarHost(rootView: CommandBarRoot(environment: environment(manager)))
        host.launcher = true
        host.holdEarlyKeys()
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.isHidden = true
        host.onHidden = { [weak window] in window?.orderOut(nil) }
        window.contentView = host
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        // it fades over the app the keyboard went back to
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        // reachable from any desktop, and over a fullscreen app rather than sending you back to another one
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel = window
        self.host = host
        return (window, host)
    }

    private static func environment(_ manager: TabManager) -> CommandBarRoot.Environment {
        .init(
            tabManager: manager, tooltipState: tooltips,
            colorScheme: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light,
            layoutDirection: NSApp.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight)
    }
}

/// borderless panels don't take the keyboard unless they say they can; a click
/// beside the bar closes it, as one on the page closes ⌘T's
private final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// only when opened from another app; see `QuickLaunch.show`
    var takesMain = false
    override var canBecomeMain: Bool { takesMain }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown, let content = contentView,
            content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) == nil
        {
            return QuickLaunch.close()
        }
        super.sendEvent(event)
    }

    /// a menu's key would act on a browser window out of sight, so only text editing keys reach the menus
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard !event.modifierFlags.isDisjoint(with: [.command, .control]), let combo = KeyCombo(event),
            let menu = NSApp.mainMenu, !Self.editing.contains(combo), combo != Shortcuts.shared.combo(.pasteMatch)
        else { return false }
        return AppDelegate.menus(in: menu).contains { $0.items.contains { KeyCombo($0) == combo } }
    }

    private static let editing = ["⌘Z", "⇧⌘Z", "⌘X", "⌘C", "⌘V", "⌘A"].compactMap(KeyCombo.init)
}
