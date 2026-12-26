// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// Which `TabManager` belongs to which window, and which one a menu command
/// acts on. The menu bar is app-wide while the managers are per window, so
/// without this every shortcut lands on the first window's page.
@Observable
@MainActor
final class BrowserWindows {
    static let shared = BrowserWindows()

    /// the manager of the window that last had focus — what ⌘R, ⌘F and the rest
    /// act on
    private(set) var current: TabManager? {
        didSet { if current?.kind == .main { lastBrowser = current } }
    }

    @ObservationIgnored private weak var lastBrowser: TabManager?

    private var registry: [ObjectIdentifier: (window: NSWindow, manager: TabManager)] = [:]
    @ObservationIgnored private var launchWorkClaimed = false

    /// the space a window about to open should land on, read by the root view as it
    /// builds its manager
    @ObservationIgnored var pendingSpaceID: Space.ID?

    /// New Window was chosen: the window about to open lands on the first space, the seed's included
    @ObservationIgnored var opensOnFirstSpace = false
    /// the app is choosing New Window for itself; its item may run, and its window build, at once or later
    @ObservationIgnored var isChoosingNewWindow = false

    /// the manager the next browser window takes rather than making one: the
    /// app's first, built before any window exists, or the last browser window's
    /// once every one has closed, so what was done meanwhile shows up in it
    @ObservationIgnored var seed: TabManager?

    /// posted with the window once its manager is registered, which can come after it turns key
    static let didRegisterNotification = Notification.Name("dev.findles.Artemis.browserWindowDidRegister")

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) {
            [weak self] note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow else { return }
                if let manager = self?.registry[ObjectIdentifier(window)]?.manager {
                    self?.current = manager
                    ExtensionManager.shared.windowDidFocus(manager)
                }
            }
        }
        // app-wide, so the registry entry is a window's only strong reference here
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) {
            [weak self] note in
            MainActor.assumeIsolated {
                if let window = note.object as? NSWindow { self?.unregister(window) }
            }
        }
    }

    func register(_ manager: TabManager, for window: NSWindow) {
        registry[ObjectIdentifier(window)] = (window, manager)
        if manager.kind == .incognito { IncognitoClose.watch(window) }
        showRestoredSpace(manager, in: window)
        UndoRoute.shared.watch(window)
        if window.isKeyWindow || current == nil { current = manager }
        NotificationCenter.default.post(name: Self.didRegisterNotification, object: window)
        LiveRefresh.shared.reschedule()
        PageWatcher.shared.reschedule()
    }

    private func unregister(_ window: NSWindow) {
        guard let entry = registry.removeValue(forKey: ObjectIdentifier(window)) else { return }
        UndoRoute.shared.unwatch(window)
        entry.manager.windowWillClose()
        if current === entry.manager { current = openBrowser ?? registry.values.first?.manager }
        if entry.manager.kind == .main, mainManagers.isEmpty { seed = entry.manager }
        if entry.manager.kind == .main {
            if !quitting { browserScope?.claimSharedPicks() }
            // the saved window spaces name only open windows
            NSApp.invalidateRestorableState()
        }
    }

    /// true once per launch: the first window to ask runs the app-wide warm-ups
    func claimLaunchWork() -> Bool {
        guard !launchWorkClaimed else { return false }
        launchWorkClaimed = true
        return true
    }

    /// the manager driving `window`, if it is one of ours
    func manager(for window: NSWindow?) -> TabManager? {
        guard let window else { return nil }
        return registry[ObjectIdentifier(window)]?.manager
    }

    func window(of manager: TabManager) -> NSWindow? {
        registry.values.first { $0.manager === manager }?.window
    }

    /// every window showing the full browser chrome
    var mainManagers: [TabManager] {
        registry.values.map(\.manager).filter { $0.kind == .main }
    }

    /// a browser window is open, or one has taken the seed and not yet registered
    var hasMainWindow: Bool { seed == nil || !mainManagers.isEmpty }

    /// set as didFinishLaunching ends, by which time windows the launch restores or opens by default exist
    @ObservationIgnored var launchFinished = false
    /// the New Window item has been chosen, so a browser window may be on its way without existing yet
    @ObservationIgnored var browserWindowAsked = false

    /// each restored window's space by window identifier, from the app state AppKit restores; read during launch
    @ObservationIgnored var restoredSpaces: [String: Space.ID] = [:]

    /// set once the app is quitting: the windows it closes then leave the saved pick as it was saved
    @ObservationIgnored var quitting = false

    /// the space each browser window shows, by window identifier, for the app state AppKit saves
    var spacesByWindow: [String: String] {
        Dictionary(
            mainManagers.compactMap { manager in window(of: manager)?.identifier.map { ($0.rawValue, manager.selectedSpaceID.uuidString) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// `saved` shown in each window it names: now for windows already registered, else as each registers
    func restoreSpaces(_ saved: [String: Space.ID]) {
        restoredSpaces = saved
        for manager in mainManagers { if let window = window(of: manager) { showRestoredSpace(manager, in: window) } }
    }

    private func showRestoredSpace(_ manager: TabManager, in window: NSWindow) {
        let wakes = manager.wakesOnRegister
        manager.wakesOnRegister = false
        if let key = window.identifier?.rawValue, let id = restoredSpaces.removeValue(forKey: key),
            id != manager.selectedSpaceID, manager.spaces.contains(where: { $0.id == id }) {
            // the saved pick stays as it was; the page wakes behind the rule lists, as the launch page does
            manager.selectedSpaceID = id
            if let slot = manager.spaces.firstIndex(where: { $0.id == id }) {
                // nothing animates this, so the carousel and the backdrop go to the slot by hand
                manager.spacePagePosition = Double(slot)
                manager.backdropPosition = Double(slot)
            }
        } else if !wakes {
            return
        }
        Task { await ContentBlocker.shared.untilRulesSettled(); manager.prepareCurrentSpace() }
    }

    /// the launch has ended with no browser window made, restored, asked for or on its way
    var launchMadeNoBrowserWindow: Bool {
        launchFinished && !browserWindowAsked
            && !NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("\(ArtemisApp.browserWindowID)-") == true }
    }

    /// `browserScope`, after waiting up to 5 s for a browser window that has taken the seed to register
    func registeredBrowser() async -> TabManager? {
        let deadline = ContinuousClock.now + .seconds(5)
        while browserScope == nil, hasMainWindow, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return browserScope
    }

    /// every open window's manager, Scout windows included
    var allManagers: [TabManager] { registry.values.map(\.manager) }

    /// the window a command only the full browser can answer belongs to — a new
    /// tab, the Library, the spaces. The focused window when it is one, else the
    /// browser window focused last
    var browserScope: TabManager? {
        if let current, current.kind == .main { return current }
        return openBrowser
    }

    /// the browser window focused last while it is open, else any
    private var openBrowser: TabManager? {
        let browsers = mainManagers
        return browsers.first { $0 === lastBrowser } ?? browsers.first
    }

    /// `browserScope`, or the seed while no browser window is open
    var browserOrSeed: TabManager? { browserScope ?? seed }
}

/// registers the window's manager so menu commands can find it
struct WindowBinder: NSViewRepresentable {
    let manager: TabManager

    func makeNSView(context: Context) -> BinderView {
        let view = BinderView()
        view.manager = manager
        return view
    }

    func updateNSView(_ nsView: BinderView, context: Context) {}

    /// AppKit can move it into its window several runloop turns after SwiftUI makes it
    final class BinderView: NSView {
        var manager: TabManager?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let manager else { return }
            // never inside SwiftUI's own update, which observes `BrowserWindows`
            DispatchQueue.main.async {
                if BrowserWindows.shared.manager(for: window) !== manager {
                    BrowserWindows.shared.register(manager, for: window)
                }
            }
        }
    }
}

extension BrowserWindows {
    /// the manager for a window that is opening: the app's seed for the first
    /// window, a fresh one on `space` after that
    func nextManager(startingOn space: Space.ID?) -> TabManager {
        let first = opensOnFirstSpace ? BrowserCore.shared.spaces.first : nil
        opensOnFirstSpace = false
        if let seed {
            self.seed = nil
            if let first {
                seed.selectSpace(first, animatePosition: false)
                seed.spacePagePosition = 0
                seed.backdropPosition = 0
            }
            // pages slept while no window showed them wake in this one
            let shown = seed.onScreenTabIDs
            if seed.allTabs.contains(where: { $0.isHibernated && shown.contains($0.id) }) { seed.prepareCurrentSpace() }
            return seed
        }
        return TabManager(kind: .main, startingOn: first?.id ?? space)
    }
}

extension SearchEngine {
    /// the engine of the profile in the window you're in
    static var current: SearchEngine {
        let windows = BrowserWindows.shared
        return (windows.current ?? windows.browserScope)?.currentProfile.searchEngine ?? stored
    }
}
