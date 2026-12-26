// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import SwiftUI
import UserNotifications

/// `Artemis mcp` is the agents' stdio server, and must branch before SwiftUI builds
/// the app — the app's `@State` alone loads the whole session
@main
enum Launch {
    static func main() {
        let command = CommandLine.arguments.dropFirst().first
        if command == "mcp" { AgentStdio.run() }
        if command == ContentBlocker.helperArgument { ContentBlocker.runHelper() }
        ArtemisApp.main()
    }
}

struct ArtemisApp: App {
    /// first: stored properties initialise in order, and the session loads below
    private let containerMigration: Void = ContainerMigration.run()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    /// the manager that loads the session; the first window takes it
    @State private var seedManager: TabManager
    @State private var windows = BrowserWindows.shared
    /// the focused window's manager, mirrored into `@State`: menu items refresh
    /// only against `@State`, never against `windows.current`. Weak: a menu keeps
    /// its last build, and the window it was built for, until it next opens
    @State private var focus = Focus()
    private var focusedManager: TabManager? { focus.manager }

    private final class Focus {
        weak var manager: TabManager?
        init(_ manager: TabManager? = nil) { self.manager = manager }
    }
    /// the Edit menu's Undo and Redo, which `UndoRoute` names and routes
    @State private var undoRoute = UndoRoute.shared
    @State private var plugins = AddonPlugins.shared
    @State private var shortcuts = Shortcuts.shared
    @State private var addons = Addons.shared
    /// which pinned extension ⌘E reaches next
    @State private var extensionCycleIndex = 0
    @AppStorage(BrowserToolbar.shownKey) private var showsToolbar = false
    @AppStorage(LinkCopy.swappedKey) private var copiesLinksClean = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
    private var tabsOnTop: Bool { WindowChrome.allowsTop(storedTabsOnTop) }
    @AppStorage(WindowChrome.sidebarOnRightKey) private var sidebarOnRight = false
    // owns external links, so the WindowGroup never spawns a window per URL
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// the window a menu command belongs to: whichever browser window has focus,
    /// else the manager the next window takes
    private var tabManager: TabManager { focusedManager ?? windows.seed ?? seedManager }

    /// commands only the full browser can answer — a new tab, the Library, the
    /// spaces — belong to a browser window even when a Scout window has focus
    private var browser: TabManager {
        if let focusedManager, focusedManager.kind == .main { return focusedManager }
        return windows.browserOrSeed ?? seedManager
    }

    /// `manager`, its browser window brought forward: with every browser window
    /// closed the next one takes it
    private func shown(_ manager: TabManager) -> TabManager {
        guard manager.kind == .main else { return manager }
        if let window = windows.window(of: manager) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: Self.browserWindowID)
        }
        return manager
    }

    /// the focused window's own tabs, sidebar and splits; a Scout window has none
    private var strip: TabManager? { tabManager.kind == .scout ? nil : tabManager }

    /// the browser window group, by name — New Window opens another one
    static let browserWindowID = "browser"

    init() {
        #if ARTEMIS_LAB
            LabClipboard.install()
            // an exception crashes at its raise: one caught by AppKit leaves Swift concurrency's state stale
            UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
            Bench.mark("ArtemisApp.init")
            if Bench.isLaunchRequested {
                Bench.launchBusy.start()
                for (name, note) in [("will finish launching", NSApplication.willFinishLaunchingNotification), ("did become active", NSApplication.didBecomeActiveNotification), ("window did update", NSWindow.didUpdateNotification), ("app will update", NSApplication.willUpdateNotification), ("windows restored", NSApplication.didFinishRestoringWindowsNotification), ("window became key", NSWindow.didBecomeKeyNotification)] {
                    NotificationCenter.default.addObserver(forName: note, object: nil, queue: nil) { _ in Bench.markOnce(name) }
                }
                DispatchQueue.main.async { Bench.markOnce("main queue: first turn") }
                let entered = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, activity in
                    Bench.markOnce(activity == .entry ? "run loop: first entry" : "run loop: first wake")
                }
                CFRunLoopAddObserver(CFRunLoopGetMain(), entered, .commonModes)
            }
        #endif
        // before anything saves a session, which would read as an existing install
        _ = Onboarding.isDue
        UserDefaults.standard.register(defaults: [IntelligenceKeys.sortTabs: true])
        SpaceHeaderStyle.adoptSwitch()
        FaviconStore.adoptGoogleSwitch()
        WindowChrome.clampStoredEdgeInset()
        // before any window exists, or AppKit's window-tab items stay in the menus
        NSWindow.allowsAutomaticWindowTabbing = false
        let seed = TabManager()
        _seedManager = State(initialValue: PerfFlags.buildsOneSeed ? seed : TabManager())
        BrowserWindows.shared.seed = seed
    }

    var body: some Scene {
        #if ARTEMIS_LAB
            let _ = Bench.markOnce("ArtemisApp: body")
        #endif
        // menu items track app state only while they hang off a group with a window
        WindowGroup(id: Self.browserWindowID) {
            BrowserWindowRoot()
                .environment(ExtensionManager.shared)
                .navigationTitle("")
        }
        // external URL events belong to the delegate, never this group
        .handlesExternalEvents(matching: ["artemis-main"])
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { seedManager.save() }
        }
        .onChange(of: windows.current.map(ObjectIdentifier.init), initial: true) { _, _ in
            focus = Focus(windows.current)
        }
        .defaultSize(width: 1000, height: 640)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentMinSize)
        .commands {
            #if ARTEMIS_LAB
                let _ = Bench.markOnce("ArtemisApp: commands")
            #endif
            // the standard Close (⌘W) item would race our Close Tab — remove it
            CommandGroup(replacing: .saveItem) {}

            CommandGroup(replacing: .appInfo) {
                Button("About Artemis") { SettingsView.open(.about) }
                    .keyboardShortcut(shortcuts[.about])
                if Updates.shared.isEnabled {
                    Button("Check for Updates…") { Updates.shared.checkNow() }
                        .keyboardShortcut(shortcuts[.checkUpdates])
                }
                Button("\(Gift.title)…") { Gift.open(in: strip ?? browser) }
                    .keyboardShortcut(shortcuts[.gift])
            }

            // replaces `.newItem` so the group's own New Window item isn't shown too
            CommandGroup(replacing: .newItem) {
                Button("New Tab…") {
                    shown(tabManager).requestNewTab()
                }
                .keyboardShortcut(shortcuts[.newTab])
                .disabled(tabManager.kind == .scout)

                Button("New Window") {
                    let windows = BrowserWindows.shared
                    windows.opensOnFirstSpace = !windows.isChoosingNewWindow
                    windows.isChoosingNewWindow = false
                    openWindow(id: Self.browserWindowID)
                }
                .keyboardShortcut(shortcuts[.newWindow])

                Button("New Incognito Window") {
                    IncognitoWindow.open(openWindow)
                }
                .keyboardShortcut(shortcuts[.incognito])

                Button(strip == nil ? "Close Window" : "Close Tab") {
                    handleCloseShortcut()
                }
                .keyboardShortcut(shortcuts[.close])

                // hidden in Scout, where ⌘W itself says "Close Window"
                if strip != nil {
                    Button("Close Window") {
                        NSApp.keyWindow?.performClose(nil)
                    }
                    .keyboardShortcut(shortcuts[.closeWindow])
                }

                Button(browser.reopensFolderNext ? "Reopen Closed Folder" : "Reopen Closed Tab") {
                    shown(browser).reopenLastClosedTab()
                }
                .keyboardShortcut(shortcuts[.reopenClosed])
                // incognito keeps no closed tabs, and never reopens the browser's
                .disabled(windows.current?.kind == .incognito || !browser.canReopenClosed)

                Button((strip?.unlockedContentTab?.isPinned ?? false) ? "Unpin Tab" : "Pin Tab") {
                    if let strip, let tab = strip.unlockedContentTab { strip.togglePin(tab) }
                }
                .keyboardShortcut(shortcuts[.pin])
                .disabled(strip?.unlockedContentTab == nil)

                Button("Duplicate Tab") {
                    if let strip, let tab = strip.unlockedContentTab { strip.duplicateTab(tab) }
                }
                .keyboardShortcut(shortcuts[.duplicate])
                .disabled(strip?.unlockedContentTab?.url == nil)

                Button("Clear Unpinned Tabs") {
                    strip?.clearTodayTabs()
                }
                .keyboardShortcut(shortcuts[.clearToday])
                .disabled((strip?.currentSpace.todayTabs.count ?? 0) < 2)

                Button("Tidy Tabs") {
                    strip?.tidyTabs()
                }
                .keyboardShortcut(shortcuts[.sortTabs])
                .disabled(strip?.kind != .main || (strip?.currentSpace.todayTabs.count ?? 0) < 2)

                Button("Open Anything…") {
                    GlobalHotkey.shared.fire()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])

                Button("Open File…") {
                    openLocalFile()
                }
                .keyboardShortcut(shortcuts[.openFile])

                Divider()

                Button(LinkCopy.title(shift: true, swapped: copiesLinksClean)) {
                    let tab = tabManager.frontPage
                    Task { await LinkCopy.copyHighlighted(or: tab) }
                }
                .keyboardShortcut(shortcuts[.copyURL])
                .disabled(tabManager.frontPage == nil && !tabManager.isCommandBarVisible)

                Button("Copy Page Link as Markdown") {
                    tabManager.frontPage?.copyMarkdownLink()
                }
                .keyboardShortcut(shortcuts[.copyMarkdown])
                .disabled(tabManager.frontPage?.url == nil)

                Divider()

                Button("Open Location…") {
                    shown(tabManager).urlFieldFocusRequest += 1
                }
                .keyboardShortcut(shortcuts[.openLocation])

                Button("Find…") {
                    tabManager.opensFindBarAsking = false
                    tabManager.isFindBarVisible = true
                }
                .keyboardShortcut(shortcuts[.find])

                Button("Find Next") {
                    tabManager.findNextRequest += 1
                }
                .keyboardShortcut(shortcuts[.findNext])
                .disabled(!tabManager.isFindBarVisible)

                Button("Find Previous") {
                    tabManager.findPreviousRequest += 1
                }
                .keyboardShortcut(shortcuts[.findPrevious])
                .disabled(!tabManager.isFindBarVisible)

                Button("Ask About This Page…") {
                    guard addons.installed.contains(.intelligence) else { return tabManager.card = .addon(.intelligence) }
                    tabManager.opensFindBarAsking = true
                    tabManager.isFindBarVisible = true
                }
                .keyboardShortcut(shortcuts[.askPage])
                .disabled(
                    addons.installed.contains(.intelligence)
                        && (tabManager.unlockedContentTab?.url == nil || !Addons.canRun(IntelligenceKeys.askPage)))

                Button(tabManager.isAgentPanelVisible ? "Hide Agent" : "Ask Agent…") {
                    guard addons.installed.contains(.agent) else { return tabManager.card = .addon(.agent) }
                    strip?.toggleAgent()
                }
                .keyboardShortcut(shortcuts[.agent])
                .disabled(tabManager.kind != .main || SpaceLock.shared.isLocked(tabManager.currentSpace))

                Divider()

                Button("Export Backup…") { Task { await BackupIO.export(from: browser) } }
                    .keyboardShortcut(shortcuts[.exportBackup])
                Button("Restore from Backup…") { BackupIO.chooseAndRestore(into: browser) }
                    .keyboardShortcut(shortcuts[.restoreBackup])
                if Addons.ID.offered.contains(.easels), addons.arcEaselImport {
                    Button("Import Arc Easels…") { tabManager.chooseArcEasels() }
                        .disabled(tabManager.kind != .main)
                }
                Button("Import from Browser…") { ImportModel.open(in: browser) }
                    .keyboardShortcut(shortcuts[.importBrowser])
                    .disabled(browser.importer != nil)

                Divider()

                Button("Print…") {
                    tabManager.unlockedContentTab?.printPage()
                }
                .keyboardShortcut(shortcuts[.print])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Menu("Export Page") {
                    Button("PDF") { exportPage(.pdf) }
                        .keyboardShortcut(shortcuts[.exportPDF])
                    Button("Web Archive") { exportPage(.webArchive) }
                        .keyboardShortcut(shortcuts[.exportArchive])
                }
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Menu("Capture") {
                    Button("Element or Area…") { capture(nil) }
                        .keyboardShortcut(shortcuts[.capture])
                    Button("Visible Area") { capture(.visible) }
                        .keyboardShortcut(shortcuts[.captureVisible])
                    Button("Full Page") { capture(.fullPage) }
                        .keyboardShortcut(shortcuts[.captureFull])
                }
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Install as App…") {
                    guard addons.installed.contains(.webApps) else { return tabManager.card = .addon(.webApps) }
                    if let tab = tabManager.unlockedContentTab { WebApps.shared.askToInstall(tab) }
                }
                .keyboardShortcut(shortcuts[.installApp])
                .disabled(addons.installed.contains(.webApps) && !(tabManager.unlockedContentTab.map(WebApps.canInstall) ?? false))
            }

            CommandGroup(replacing: .undoRedo) {
                Button(undoRoute.undoTitle) { undoRoute.perform(redo: false) }
                    .keyboardShortcut("z")
                    .disabled(!undoRoute.canUndo)
                Button(undoRoute.redoTitle) { undoRoute.perform(redo: true) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!undoRoute.canRedo)
            }

            CommandGroup(after: .pasteboard) {
                Button("Paste and Match Style") {
                    NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
                }
                .keyboardShortcut(shortcuts[.pasteMatch])
                Button("Payment Card Vault…") { strip?.toggleCardVault() }
                    .keyboardShortcut(shortcuts[.cardVault])
                    .disabled(strip == nil || SpaceLock.shared.isLocked(tabManager.currentSpace))
            }

            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .help) {
                Button("Send Feedback…") { FeedbackDraft.open(in: strip ?? browser) }
                    .keyboardShortcut(shortcuts[.feedback])
            }

            CommandGroup(before: .toolbar) {
                Button("Zoom In") {
                    tabManager.unlockedContentTab?.zoomIn()
                }
                .keyboardShortcut(shortcuts[.zoomIn])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Zoom Out") {
                    tabManager.unlockedContentTab?.zoomOut()
                }
                .keyboardShortcut(shortcuts[.zoomOut])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Actual Size") {
                    tabManager.unlockedContentTab?.resetZoom()
                }
                .keyboardShortcut(shortcuts[.zoomReset])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Divider()

                Button((tabManager.unlockedContentTab?.isReaderMode ?? false) ? "Hide Reader" : "Show Reader") {
                    let tab = tabManager.unlockedContentTab
                    Task { await tab?.toggleReader() }
                }
                .keyboardShortcut(shortcuts[.reader])
                .disabled(
                    !(tabManager.unlockedContentTab?.isReaderAvailable ?? false)
                        && !(tabManager.unlockedContentTab?.isReaderMode ?? false))

                Button("Translate Selection…") {
                    let tab = tabManager.unlockedContentTab
                    Task { await tab?.translateSelection() }
                }
                .keyboardShortcut(shortcuts[.translateSelection])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button(tabManager.unlockedContentTab?.pageTranslation.isActive == true ? "Show Original" : "Translate Page") {
                    let tab = tabManager.unlockedContentTab
                    Task { await tab?.toggleTranslation() }
                }
                .keyboardShortcut(shortcuts[.translatePage])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Watch for Changes…") { strip?.watchForChanges() }
                    .disabled(strip?.watchableSpace(for: strip?.unlockedContentTab) == nil)
                if Addons.ID.offered.contains(.easels) {
                    Button("Capture to Easel…") { strip?.captureToEasel() }
                        .disabled(strip?.canCaptureToEasel(strip?.unlockedContentTab) != true)
                }

                Divider()

                Button((tabManager.unlockedContentTab?.isMuted ?? false) ? "Unmute Tab" : "Mute Tab") {
                    tabManager.unlockedContentTab?.toggleMuted()
                }
                .keyboardShortcut(shortcuts[.mute])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Divider()

                Button(strip?.sidebarToggleTitle ?? "Hide Sidebar") {
                    strip?.toggleSidebar()
                }
                .keyboardShortcut(shortcuts[.sidebar])
                .disabled(strip == nil)

                Button(showsToolbar ? "Hide Toolbar" : "Show Toolbar") { showsToolbar.toggle() }
                    .keyboardShortcut(shortcuts[.toolbar])
                    .disabled(strip == nil || tabsOnTop)

                if BoostInjection.isAvailable {
                    Button(tabManager.isBoostPanelVisible ? "Hide Boost" : "Boost This Site") { strip?.toggleBoostPanel() }
                        .keyboardShortcut(shortcuts[.boostSite])
                        .disabled(strip == nil || SpaceLock.shared.isLocked(tabManager.currentSpace))
                    Button(tabManager.isZapping ? "Stop Hiding Elements" : "Hide Elements…") { strip?.zap() }
                        .keyboardShortcut(shortcuts[.boostZap])
                        .disabled(
                            strip == nil || SpaceLock.shared.isLocked(tabManager.currentSpace)
                                || BoostStore.site(of: tabManager.selectedTab?.url) == nil)
                }

                Picker("Tab Layout", selection: TabLayout.binding(onTop: $storedTabsOnTop, onRight: $sidebarOnRight)) {
                    ForEach(TabLayout.offered, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)

                Divider()

                Button(strip?.unlockedSplitGroup == nil ? "Split View" : "Unsplit") {
                    strip?.toggleSplit()
                }
                .keyboardShortcut(shortcuts[.split])
                .disabled(strip?.unlockedContentTab == nil)

                Button("Add Split Pane") {
                    guard let strip else { return }
                    let pane = strip.newTab(select: false)
                    strip.openBeside(pane)
                    strip.selectedTabID = pane.id
                    strip.urlFieldFocusRequest += 1
                }
                .keyboardShortcut(shortcuts[.addPane])
                .disabled(
                    strip?.unlockedContentTab == nil
                        || (strip?.unlockedSplitGroup?.leafCount ?? 0) >= SplitGroup.maxPanes)

                Button("Close Split Pane") {
                    if let strip, let tab = strip.unlockedContentTab, strip.unlockedSplitGroup != nil {
                        strip.removeFromSplit(tab)
                    }
                }
                .keyboardShortcut(shortcuts[.closePane])
                .disabled(strip?.unlockedSplitGroup == nil)

                Button(strip?.unlockedSplitGroup?.isLinked == true ? "Unlink Panes" : "Open Links in Other Pane") {
                    if let strip, let group = strip.unlockedSplitGroup { strip.toggleSplitLinked(group) }
                }
                .disabled(strip?.unlockedSplitGroup == nil)

                Button("Focus Next Pane") {
                    strip?.focusAdjacentPane(1)
                }
                .keyboardShortcut(shortcuts[.nextPane])
                .disabled(strip?.unlockedSplitGroup == nil)

                Button("Focus Previous Pane") {
                    strip?.focusAdjacentPane(-1)
                }
                .keyboardShortcut(shortcuts[.previousPane])
                .disabled(strip?.unlockedSplitGroup == nil)

                // ⌃⇧1…4: focus a pane by number, as Arc does
                ForEach(0..<SplitGroup.maxPanes, id: \.self) { index in
                    Button("Focus Pane \(index + 1)") {
                        strip?.focusPane(at: index)
                    }
                    .keyboardShortcut(
                        KeyEquivalent(Character("\(index + 1)")), modifiers: [.control, .shift])
                    .disabled(strip?.unlockedSplitGroup == nil)
                }

                Divider()

                Button("Mini-Player") {
                    tabManager.togglePictureInPicture()
                }
                .keyboardShortcut(shortcuts[.pip])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                ForEach(plugins.commands) { plugin in
                    let page = tabManager.unlockedContentTab
                    ForEach(Array(plugin.command.keys.enumerated()), id: \.offset) { index, key in
                        // only the first key's item shows a title of its own
                        Button(plugin.command.title(page?.madeWebView) + (index == 0 ? "" : " ")) {
                            if let page { plugin.command.run(page.webView) }
                        }
                        .keyboardShortcut(KeyEquivalent(key.key), modifiers: EventModifiers(key.modifiers))
                        .disabled(page?.url == nil)
                    }
                }
                if !addons.installed.contains(.devTools) {
                    Button("Show Web Inspector") { tabManager.card = .addon(.devTools) }
                        .keyboardShortcut("i", modifiers: [.command, .option])
                }
                Button("Toggle Developer Mode for This Site") {
                    if let page = tabManager.unlockedContentTab { DevMode.toggle(for: page) }
                }
                .keyboardShortcut(shortcuts[.developerMode])
                .disabled(tabManager.unlockedContentTab?.url?.scheme?.hasPrefix("http") != true)
                Button("Show Page Console") { tabManager.unlockedContentTab?.devOpen = .console }
                    .keyboardShortcut(shortcuts[.devConsole])
                    .disabled(tabManager.unlockedContentTab?.isDevPage != true)
                Button("Toggle Responsive Viewport") {
                    if let page = tabManager.unlockedContentTab { DevMode.toggleViewport(for: page) }
                }
                .keyboardShortcut(shortcuts[.devViewport])
                .disabled(tabManager.unlockedContentTab?.isDevPage != true)

                Divider()

                Button("Next Extension") {
                    cycleExtensions()
                }
                .keyboardShortcut(shortcuts[.nextExtension])
                .disabled(!ExtensionManager.shared.enabledExtensions(in: tabManager).contains(where: \.isPinned))
            }

            CommandMenu("Navigate") {
                Button("Reload Page") {
                    tabManager.unlockedContentTab?.reload()
                }
                .keyboardShortcut(shortcuts[.reload])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Reload from Origin") {
                    tabManager.unlockedContentTab?.reloadFromOrigin()
                }
                .keyboardShortcut(shortcuts[.reloadFromOrigin])
                .disabled(tabManager.unlockedContentTab?.url == nil)

                Button("Back") {
                    tabManager.unlockedContentTab?.goBack()
                }
                .keyboardShortcut(shortcuts[.back])
                .disabled(tabManager.unlockedContentTab?.canGoBack != true)

                Button("Forward") {
                    tabManager.unlockedContentTab?.goForward()
                }
                .keyboardShortcut(shortcuts[.forward])
                .disabled(tabManager.unlockedContentTab?.canGoForward != true)

                // a second key for the same two, listed only while it has one
                if let key = shortcuts[.backAlternate] {
                    Button("Back ") {
                        if !textFieldTookKey() { tabManager.unlockedContentTab?.goBack() }
                    }
                    .keyboardShortcut(key)
                    .disabled(tabManager.unlockedContentTab?.canGoBack != true)
                }
                if let key = shortcuts[.forwardAlternate] {
                    Button("Forward ") {
                        if !textFieldTookKey() { tabManager.unlockedContentTab?.goForward() }
                    }
                    .keyboardShortcut(key)
                    .disabled(tabManager.unlockedContentTab?.canGoForward != true)
                }

                Divider()

                Button("Next Tab") {
                    strip?.selectNextTab()
                }
                .keyboardShortcut(shortcuts[.nextTab])
                .disabled(strip == nil)

                Button("Previous Tab") {
                    strip?.selectPreviousTab()
                }
                .keyboardShortcut(shortcuts[.previousTab])
                .disabled(strip == nil)

                if let key = shortcuts[.nextTabAlternate] {
                    Button("Next Tab ") {
                        strip?.selectNextTab()
                    }
                    .keyboardShortcut(key)
                    .disabled(strip == nil)
                }
                if let key = shortcuts[.previousTabAlternate] {
                    Button("Previous Tab ") {
                        strip?.selectPreviousTab()
                    }
                    .keyboardShortcut(key)
                    .disabled(strip == nil)
                }

                Button("Recent Tab") {
                    strip?.tabSwitcher.begin()
                }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(strip == nil)

                Button("Tab Before Last") {
                    strip?.tabSwitcher.begin(offset: 2)
                }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(strip == nil)

                Divider()

                Button("History") {
                    shown(browser).openLibrary(.archive, showing: .history)
                }
                .keyboardShortcut(shortcuts[.history])

                Button("Archive") {
                    shown(browser).openLibrary(.archive, showing: .tabs)
                }
                .keyboardShortcut(shortcuts[.archive])

                Button("Downloads") {
                    shown(browser).openLibrary(.downloads)
                }
                .keyboardShortcut(shortcuts[.downloads])

                Button("Library") {
                    // from another window, or with the sidebar out of sight, it opens, never closes unseen
                    let hidden = windows.window(of: browser)?.isKeyWindow != true || !browser.isSidebarInSight
                    shown(browser).isLibraryOpen = hidden || !browser.isLibraryOpen
                }
                .keyboardShortcut(shortcuts[.library])

                Divider()

                // the Nth sidebar row, favourites first; while the command bar
                // is up the first four pick its scope instead
                Menu("Go to Tab") {
                    ForEach(0..<8, id: \.self) { index in
                        Button("Tab \(index + 1)") {
                            guard let strip else { return }
                            if strip.isCommandBarVisible, CommandScope.allCases.indices.contains(index) {
                                let mode = CommandScope.allCases[index]
                                strip.commandBarScope = strip.commandBarScope == mode ? nil : mode
                            } else {
                                strip.selectSidebarItem(at: index)
                            }
                        }
                        .keyboardShortcut(
                            KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    }
                }
                .disabled(strip == nil)
            }

            // spaces
            CommandMenu("Spaces") {
                #if ARTEMIS_LAB
                    let _ = Bench.markOnce("ArtemisApp: last menu")
                #endif
                Button("New Space…") {
                    shown(browser).isSpaceCreatorVisible = true
                }
                .keyboardShortcut(shortcuts[.newSpace])
                .disabled(tabManager.kind != .main)

                Divider()

                Button("Previous Space") {
                    shown(browser).cycleSpace(by: -1)
                }
                .keyboardShortcut(shortcuts[.previousSpace])
                .disabled(tabManager.kind != .main)

                Button("Next Space") {
                    shown(browser).cycleSpace(by: 1)
                }
                .keyboardShortcut(shortcuts[.nextSpace])
                .disabled(tabManager.kind != .main)

                Divider()

                // ⌃1–⌃9, the way Arc does it — ⌘1–⌘8 walks the sidebar's rows
                ForEach(Array(browser.spaces.prefix(9).enumerated()), id: \.element.id) {
                    index, space in
                    Button(space.name) {
                        shown(browser).selectSpace(space)
                    }
                    .keyboardShortcut(
                        KeyEquivalent(Character("\(index + 1)")), modifiers: .control)
                    .disabled(tabManager.kind != .main)
                }
            }
        }

        // incognito: never restored, opened at launch, or handed an external link
        WindowGroup(id: IncognitoWindow.id) {
            IncognitoWindowRoot()
                .environment(ExtensionManager.shared)
                .navigationTitle("")
        }
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 1000, height: 640)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentMinSize)
        // a scene's own Close (⌘W) shows while its window has focus and would close it outright
        .commands { CommandGroup(replacing: .saveItem) {} }

        Settings {
            SettingsView()
                .environment(browser)
                .environment(ExtensionManager.shared)
        }
    }

    /// ⌘O: each picked file opens in a tab
    private func openLocalFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose a file to open in Artemis."
        guard panel.runModal() == .OK else { return }
        let target = shown(strip ?? browser)
        let opened = panel.urls.map { target.newTab(url: $0, select: false) }
        if let first = opened.first { target.revealTab(first) }
    }

    /// main-menu key equivalents beat the field editor: a focused text field gets
    /// ⌘← and ⌘→ back for its own line, through the user's key bindings
    private func textFieldTookKey() -> Bool {
        guard let field = NSApp.keyWindow?.firstResponder as? NSTextView,
            let event = NSApp.currentEvent, event.type == .keyDown,
            event.specialKey == .leftArrow || event.specialKey == .rightArrow
        else { return false }
        field.interpretKeyEvents([event])
        return true
    }

    /// ⌘W closes a browser window's tab and never the window itself, which ⇧⌘W closes; Scout and
    /// every other window close
    private func handleCloseShortcut() {
        guard let window = NSApp.keyWindow else { return }
        guard let manager = BrowserWindows.shared.manager(for: window), manager.kind != .scout
        else { return window.performClose(nil) }
        manager.closeSelectedTab()
    }

    private func exportPage(_ kind: BrowserTab.PageExport) {
        guard let tab = tabManager.unlockedContentTab else { return }
        Task { await tab.export(kind) }
    }

    /// nil picks an element or area
    private func capture(_ area: CaptureArea?) {
        guard addons.installed.contains(.capture) else { return tabManager.card = .addon(.capture) }
        guard let tab = tabManager.unlockedContentTab else { return }
        guard let area else {
            Addons.capture?.pick(on: tab.webView)
            return
        }
        Task { await Addons.capture?.take(area, of: tab.webView) }
    }

    /// ⌘E: step through the pinned extensions, running each one's action
    private func cycleExtensions() {
        let pinned = ExtensionManager.shared.enabledExtensions(in: tabManager).filter(\.isPinned)
        guard !pinned.isEmpty else { return }
        let next = extensionCycleIndex % pinned.count
        extensionCycleIndex = next + 1
        ExtensionManager.shared.performAction(for: pinned[next])
    }
}

/// routes links opened from other apps into Scout windows, which are plain
/// `NSWindow`s rather than SwiftUI scenes
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// SwiftUI wraps its own delegate around this one, so `NSApp.delegate` is
    /// never it. the command bar needs the real instance to open a Scout window
    static private(set) weak var shared: AppDelegate?

    /// the app icon follows light/dark when the icon style is automatic
    private var iconAppearance: NSKeyValueObservation?

    override init() {
        super.init()
        Self.shared = self
    }

    /// a quit first lands the rule writes extension backgrounds hold while they start, waiting up to 5 s
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let waits = ExtensionManager.shared.landHeldWrites { NSApp.reply(toApplicationShouldTerminate: self.mayQuit()) }
        return waits ? .terminateLater : mayQuit() ? .terminateNow : .terminateCancel
    }

    /// saves everything while nothing is torn down yet; the user decides when a write can't land.
    /// AppKit drops ⌘Q and quit events meanwhile, but a direct `NSApp.terminate` closes at once
    private func mayQuit() -> Bool {
        saveStores()
        let unsaved = UnsavedAtQuit.afterTrying()
        guard !unsaved.isNothing else { return true }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (unsaved.title, unsaved.message)
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        // a button holds one key: Return here, Esc on an unseen one that presses it
        cancel.keyEquivalent = "\r"
        let escape = NSButton(title: "", target: cancel, action: #selector(NSButton.performClick(_:)))
        escape.frame = .zero
        escape.keyEquivalent = "\u{1B}"
        escape.isTransparent = true
        escape.setAccessibilityElement(false)
        alert.layout()
        alert.window.contentView?.addSubview(escape)
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else {
            Updates.shared.quitCancelled()
            return false
        }
        // pages kept running behind the question
        saveStores()
        return true
    }

    /// every debounced or queued store write, made synchronously: a quit from
    /// the front never leaves `.active`, so `scenePhase` alone misses it
    private func saveStores() {
        for manager in BrowserWindows.shared.mainManagers { manager.touchOnScreen() }
        // the archive clock of an agent's tab starts when the agent lets go, which a quit makes it do
        for tab in BrowserCore.shared.spaces.flatMap(\.tabs) where tab.agentName != nil { tab.touch() }
        BrowserWindows.shared.browserOrSeed?.saveNow()
        TabNameStore.shared.saveNow()
        for profile in BrowserCore.shared.profiles { profile.saveNow() }
        ZoomStore.shared.saveNow()
        RoutingStore.shared.saveNow()
        WebApps.shared.saveNow()
        AutofillStore.shared.saveNow()
    }

    /// `mayQuit` has saved the stores
    func applicationWillTerminate(_ notification: Notification) {
        BrowserWindows.shared.quitting = true
        ExtensionManager.shared.keepRulesJournals()
        for manager in BrowserWindows.shared.mainManagers {
            manager.endAgent()
            manager.dropTopHit()
        }
        AgentBridge.shared.closeRepls()
        DownloadManager.shared.cancelRunning()
        PasswordStore.saveNow()
        Addons.capture?.flushAll()
        Addons.easels?.flushAll()
        AppStorageLocation.retryUnsavedNow()
        FullTextIndex.settleNow()
        // a page's notifications die with its document
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// opens a window if neither a browser nor a Scout window was made well after a restore
    /// would have landed: restoration keys off the scene's view type, which a new build can change
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if ARTEMIS_LAB
            Bench.mark("didFinishLaunching")
        #endif
        ScoutWindow.watchActivation()
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Shortcuts.shared.record(event) || Self.tiles(event) || Shortcuts.shared.runBarAction(event) { return nil }
            if KeyCombo(event) == KeyCombo("c", .command) { LinkCopy.cleanNextCopy() }
            // under keyboard navigation SwiftUI's own Tab skips the sidebar's nested hosting views; AppKit's
            // key-view loop holds every sidebar control in reading order
            if event.keyCode == 48, NSApp.isFullKeyboardAccessEnabled,
                event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                let window = event.window, let focus = window.firstResponder as? NSView, !(focus is NSText),
                sequence(first: focus, next: \.superview).contains(where: { $0 is PassthroughHostingView<AnyView> })
            {
                event.modifierFlags.contains(.shift) ? window.selectPreviousKeyView(nil) : window.selectNextKeyView(nil)
                return nil
            }
            let fKey = event.charactersIgnoringModifiers?.unicodeScalars.first.map { (0xF704...0xF726).contains($0.value) } == true
            guard fKey || !event.modifierFlags.isDisjoint(with: [.command, .control]), let menu = NSApp.mainMenu else { return event }
            if let (holder, index) = Self.keyItem(in: Self.refresh(menu, for: event), for: event) {
                holder.performActionForItem(at: index)
                return nil
            }
            return Self.selectSpace(for: event) ? nil : event
        }
        Lobby.install()
        // ⌘⌥N from any app
        GlobalHotkey.shared.register(.commandOptionN) { QuickLaunch.toggle() }
        AppIconChoice.apply()
        WebApps.shared.start()
        SpotlightIndex.scheduleRefresh()
        // Safari exports a quit or crash left unpacked
        try? FileManager.default.removeItem(at: SafariImport.exports)
        UnfinishedDownloads.clear()
        if AppStorageLocation.reportsAndUpdates() {
            Diagnostics.watchExceptions()
            Task { await Reports.run() }
            Updates.shared.start()
        }
        iconAppearance = NSApp.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in AppIconChoice.apply() }
        }
        BrowserWindows.shared.launchFinished = true
        #if ARTEMIS_LAB
            Bench.mark("didFinishLaunching end")
            SelfTest.openAtLaunch(isDefault: notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false)
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let windows = BrowserWindows.shared
            if !windows.hasMainWindow, !windows.browserWindowAsked, !ScoutWindow.isShowing { self.openBrowserWindow() }
            windows.restoredSpaces = [:]
        }
    }

    func application(_ app: NSApplication, willEncodeRestorableState coder: NSCoder) {
        coder.encode(BrowserWindows.shared.spacesByWindow as NSDictionary, forKey: "windowSpaces")
    }

    func application(_ app: NSApplication, didDecodeRestorableState coder: NSCoder) {
        let saved = coder.decodeObject(of: [NSDictionary.self, NSString.self], forKey: "windowSpaces") as? [String: String]
        BrowserWindows.shared.restoreSpaces((saved ?? [:]).compactMapValues(UUID.init(uuidString:)))
    }

    /// clicking the Dock icon with no browser window open brings one back. Returning
    /// true with nothing visible makes SwiftUI open a second one of its own
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if BrowserWindows.shared.hasMainWindow { return true }
        openBrowserWindow()
        return false
    }

    private func openBrowserWindow() { IncognitoWindow.chooseNewWindowItem(.newWindow) }

    /// what opening `menu` does: SwiftUI writes its items' enabled state only then, so a shortcut
    /// refreshes first or finds an item as it was when its menu was last open
    static func refresh(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for case let submenu? in menu.items.map(\.submenu) { refresh(submenu) }
    }

    private static let keyModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// the menus holding an item for the key and its modifiers, each after the menus above it, as a submenu's
    /// items are written from its parent's last update; every menu when none does, as an item may only
    /// appear once its menu updates. Keys are read through ⌘'s layout, as AppKit matches them
    static func refresh(_ menu: NSMenu, for event: NSEvent) -> [NSMenu] {
        let keys = Set([event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: .command)].compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
        let modifiers = event.modifierFlags.intersection(keyModifiers)
        let holders = menus(in: menu).filter {
            $0.items.contains { item in
                let shift: NSEvent.ModifierFlags = item.keyEquivalent == item.keyEquivalent.lowercased() ? [] : .shift
                return keys.contains(item.keyEquivalent.lowercased())
                    && item.keyEquivalentModifierMask.intersection(keyModifiers).union(shift) == modifiers
            }
        }
        guard !holders.isEmpty else {
            refresh(menu)
            return []
        }
        var updated = Set<ObjectIdentifier>()
        for holder in holders {
            for level in sequence(first: holder, next: \.supermenu).prefix(while: { $0 !== menu }).reversed()
            where updated.insert(ObjectIdentifier(level)).inserted {
                level.delegate?.menuNeedsUpdate?(level)
                level.update()
            }
        }
        return holders
    }

    /// the system's tiling keys (fn⌃F Fill, fn⌃C Center): AppKit offers them only to a window
    /// that `isMovable`, which a browser window isn't while it drags itself
    private static func tiles(_ event: NSEvent) -> Bool {
        let menuSelector = NSSelectorFromString("_windowTilingMenu")
        guard event.modifierFlags.contains([.control, .function]), event.specialKey == nil,
            let window = NSApp.keyWindow, !window.isMovable, window.responds(to: menuSelector)
        else { return false }
        window.isMovable = true
        defer { window.isMovable = false }
        let menu = window.perform(menuSelector)?.takeUnretainedValue() as? NSMenu
        return menu?.performKeyEquivalent(with: event) == true
    }

    /// Next Tab and Previous Tab's keys, and ⌃ with a digit, fire their own item from the key monitor: before the page, and
    /// before AppKit's search of every menu, where ⌃⇧3 takes ⌃3. Not under a modal panel, nor in the Web Inspector, whose
    /// own panels switch on them, nor over the launcher
    static func keyItem(in menus: [NSMenu], for event: NSEvent) -> (NSMenu, Int)? {
        guard ownsKeys(event), let combo = KeyCombo(event),
            combo.key.isNumber && combo.modifiers.contains(.control) || PerfFlags.reservesTabKeys
                && [ShortcutCommand.nextTab, .previousTab].contains(where: { Shortcuts.shared.combo($0) == combo })
        else { return nil }
        for menu in menus {
            if let index = menu.items.firstIndex(where: { $0.isEnabled && KeyCombo($0) == combo }) { return (menu, index) }
        }
        return nil
    }

    /// ⌃N with no enabled item to answer it selects space N, as the item would: the Spaces menu keeps the items of its
    /// last build until it next updates, which a key's refresh does not always finish
    private static func selectSpace(for event: NSEvent) -> Bool {
        guard ownsKeys(event), let combo = KeyCombo(event), combo.modifiers == .control, let digit = combo.key.wholeNumberValue,
            let manager = BrowserWindows.shared.manager(for: event.window), manager.kind == .main,
            manager.spaces.indices.contains(digit - 1)
        else { return false }
        manager.selectSpace(at: digit - 1)
        return true
    }

    private static func ownsKeys(_ event: NSEvent) -> Bool {
        NSApp.modalWindow == nil && !inInspector(event.window) && event.window !== QuickLaunch.panel
    }

    private static func inInspector(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        let named = { (object: AnyObject) in NSStringFromClass(type(of: object)).contains("Inspector") }
        let responders = (window.firstResponder as? NSView).map { sequence(first: $0, next: \.superview) }
        return named(window) || responders?.contains { named($0) } == true
    }

    static func menus(in menu: NSMenu) -> [NSMenu] {
        [menu] + menu.items.compactMap(\.submenu).flatMap(menus(in:))
    }

    /// a page handed off from another device opens in a tab, not a Scout window
    func application(
        _ application: NSApplication, continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb,
            let url = userActivity.webpageURL
        else { return false }
        Task {
            await openInBrowser([url])
            Lobby.settle()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // an app's launcher opens the app, a Boost asks to import, other files get tabs, all in one window;
        // a web link gets a Scout window
        let boosts = urls.filter(BoostFile.claims)
        let files = urls.filter { $0.isFileURL && !boosts.contains($0) && !WebApps.shared.open(launcher: $0) }
        if !files.isEmpty {
            Task {
                await openInBrowser(files)
                Lobby.settle()
            }
        }
        for url in urls where url.scheme == "http" || url.scheme == "https" { openScoutWindow(url) }
        if files.isEmpty { Lobby.settle() }
        if !boosts.isEmpty { Task { for url in boosts { BoostFile.open(url) } } }
    }

    /// a tab per url in the front browser window, else in one opened for them, else in
    /// the manager the next window takes
    private func openInBrowser(_ urls: [URL]) async {
        let windows = BrowserWindows.shared
        var manager = await windows.registeredBrowser()
        if manager == nil { manager = await Scripting.openWindow(incognito: false) ?? windows.seed }
        guard let manager else { return }
        for url in urls { manager.revealTab(manager.newTab(url: url, select: true)) }
    }

    /// a Scout window on `url`, or a tab in its routed space when routing is direct
    /// and a browser window is open. needs no manager: the Scout window builds its own
    func openScoutWindow(_ url: URL) {
        if UserDefaults.standard.externalLinkRouting == .direct,
            let manager = BrowserWindows.shared.browserScope,
            let destination = manager.routedSpace(for: url)
        {
            manager.selectSpace(destination)
            let tab = manager.newTab(url: url, select: true)
            manager.revealTab(tab)
            NSApp.activate(ignoringOtherApps: true)
            BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
            return
        }
        ScoutWindow.open(url)
    }
}
