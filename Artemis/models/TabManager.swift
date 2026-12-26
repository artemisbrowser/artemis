// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import os
import SwiftUI
import WebKit

/// one window's browser model: routes the tab API to the current space and
/// persists the session (urls only; web views rebuild lazily)
@Observable
final class TabManager {
    /// state every window shares: spaces, favourites, history, the closed tabs
    @ObservationIgnored let core: BrowserCore

    var spaces: [Space] {
        get { core.spaces }
        set { core.spaces = newValue }
    }

    /// which window this manager drives, and so which chrome it wears
    let kind: WindowKind
    /// a window AppKit is restoring: its page waits for the space it showed, known once it registers
    @ObservationIgnored var wakesOnRegister = false

    /// one per window: the bubble draws in this window's own panel
    @ObservationIgnored let tooltipState = TooltipState()

    /// this window's sidebar is unlocked (peeks on hover), and always is with tabs on top.
    /// the last toggle in any window is what the next opens with
    var isSidebarCollapsed: Bool {
        get { isSidebarUnpinned || tabsOnTop }
        set { if !tabsOnTop { isSidebarUnpinned = newValue } }
    }
    private var isSidebarUnpinned = UserDefaults.standard.bool(forKey: TabManager.sidebarCollapsedKey) {
        didSet { UserDefaults.standard.set(isSidebarUnpinned, forKey: Self.sidebarCollapsedKey) }
    }
    private static let sidebarCollapsedKey = "isSidebarCollapsed"
    /// `WindowChrome.tabsOnTopKey`, mirrored by the window's view so the sidebar can observe it
    var tabsOnTop = WindowChrome.allowsTop(UserDefaults.standard.bool(forKey: WindowChrome.tabsOnTopKey)) {
        didSet { if !tabsOnTop { isTabBarHidden = false } }
    }
    /// tabs on top only: this window's bars are put away for the page alone
    var isTabBarHidden = false
    var sidebarToggleTitle: String {
        tabsOnTop ? (isTabBarHidden ? "Show Tab Bar" : "Hide Tab Bar") : (isSidebarCollapsed ? "Show Sidebar" : "Hide Sidebar")
    }

    /// ⌘S: the sidebar, or with tabs on top the bars
    func toggleSidebar() {
        if tabsOnTop { isTabBarHidden.toggle() } else { isSidebarCollapsed.toggle() }
    }

    var selectedSpaceID: Space.ID {
        // a row slid away stays hovered until the pointer moves; a middle click must not close it
        didSet {
            guard selectedSpaceID != oldValue else { return }
            hoveredRow = nil
            dropTopHit()
            tellPanels()
        }
    }

    /// fractional index into `spaces` driving the sidebar pager: 1.2 is 20% of
    /// the way from space 1 to space 2. springs with overshoot on a swipe release
    var spacePagePosition: Double = 0 {
        didSet {
            let rest = spacePagePosition == spacePagePosition.rounded()
            if rest != isPagerAtRest { isPagerAtRest = rest }
        }
    }
    /// `spacePagePosition` sits on a whole page; a swipe flips it twice, not every frame
    private(set) var isPagerAtRest = true

    /// `spacePagePosition` for the backdrop colour: tracks a drag 1:1 but settles
    /// with a plain ease, so no overshoot blends in a third space's colour. equal
    /// to `spacePagePosition` at every rest point
    var backdropPosition: Double = 0 {
        didSet {
            let step = (backdropPosition * Self.tintSteps).rounded()
            if step != tintStep { tintStep = step }
        }
    }

    /// `backdropPosition` in quarters of a space, so swipe-blended colours change
    /// a few times per space rather than on every scroll event
    private(set) var tintStep: Double = 0 {
        didSet { if ink(at: oldValue) != ink(at: tintStep) { inkTurns += 1 } }
    }
    private static let tintSteps = 4.0
    var tintPosition: Double { tintStep / Self.tintSteps }
    /// goes up when `tintStep` changes the ink; between two spaces of one ink it stays
    private var inkTurns = 0

    /// the space strip, while it slides in a layer of its own
    @ObservationIgnored weak var stripLayer: (any CarouselFollower)?
    /// this window's `CarouselFollower` backdrops: under the whole window, and the floating sidebar's
    @ObservationIgnored let backdropLayers = NSHashTable<AnyObject>.weakObjects()

    private var colourLayers: [any CarouselFollower] {
        backdropLayers.allObjects.compactMap { $0 as? any CarouselFollower }
    }

    /// a swipe that begins during a switch's glide: its remainder runs out while the layers follow the finger
    func carryGlide() {
        guard PerfFlags.followsSwipeInLayer, let stripLayer else { return }
        stripLayer.carry(to: spacePagePosition)
        colourLayers.forEach { $0.carry(to: backdropPosition) }
    }

    /// a swipe that catches a settle with the strip drawn at `position`: the colour, which takes longer to get there,
    /// runs out too. next to a glass space it stays with the frost
    func carryColour(to position: Double) {
        guard PerfFlags.followsSwipeInLayer, !showsGlass(at: backdropPosition), !showsGlass(at: position) else { return }
        colourLayers.forEach { $0.carry(to: position) }
    }

    /// a swipe's step, made at `time`; past the last space `position` includes the strip's give, which the colour
    /// doesn't take. the layers move here and the positions change unannounced: what reads them mid-swipe asks for itself
    func followSwipe(to position: Double, at time: TimeInterval) {
        glideStart = nil
        let colour = min(position, Double(spaces.count - 1))
        guard PerfFlags.followsSwipeInLayer, let stripLayer else {
            spacePagePosition = position
            backdropPosition = colour
            return
        }
        if sent != nil { (sent, caughtUp) = (nil, CACurrentMediaTime()) }
        let glass = showsGlass(at: backdropPosition) || showsGlass(at: colour), eases = time < caughtUp
        if eases { stripLayer.carry(to: position) } else { stripLayer.follow(position) }
        for layer in colourLayers {
            if eases, !glass { layer.carry(to: colour) } else { layer.follow(colour) }
        }
        _spacePagePosition = position
        if glass {
            backdropPosition = colour
        } else {
            _backdropPosition = colour
        }
    }

    /// ahead of the switch a swipe makes: the strip and its colour go on at the finger's `speed`, in pages a second,
    /// while the switch holds the main thread, and no further than the next page. the positions stay the finger's
    func runSwipeAhead(at speed: Double) {
        let finger = spacePagePosition
        let ahead = min(max(finger + speed * Motion.swipeAheadDuration, finger.rounded(.down)), finger.rounded(.up))
        guard PerfFlags.runsSwipeAhead, PerfFlags.followsSwipeInLayer, stripLayer != nil, !Motion.reduceMotion,
            ahead != finger, finger < Double(spaces.count - 1)
        else { return CATransaction.flush() }
        send(to: ahead) { $0.runAhead(to: ahead) }
        // a finger at rest sends no move to bring them back to it
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.swipeAheadDuration + 0.04) {
            guard self.sent != nil else { return }
            self.followSwipe(to: self.spacePagePosition, at: 0)
        }
    }

    /// when the first move after a swipe's switch came in: those made before it had waited for the main thread, and
    /// each starts from where the layers are drawn
    @ObservationIgnored private var caughtUp: CFTimeInterval = 0

    /// the spaces with a panel in the strip, laid out; the strip keeps it
    @ObservationIgnored var builtPanels: Set<Space.ID> = []

    /// where a lift, a press or a swipe's switch has sent the layers, for the view updates that run before the
    /// positions say so
    @ObservationIgnored private var sent: (strip: Double, colour: Double)?
    /// when the last lift or press set the colour off, on the media clock, for what joins it late;
    /// kept at most `Motion.carouselSnap.duration`
    @ObservationIgnored private(set) var glideStart: CFTimeInterval?

    /// where the layers' own updates put them; always reads the stored position, which is what those updates hang on
    var stripPosition: Double {
        let stored = spacePagePosition
        return sent?.strip ?? stored
    }
    var colourPosition: Double {
        let stored = backdropPosition
        return sent?.colour ?? stored
    }

    /// `go` takes the strip and its colour to `position` in the render server, whatever the main thread does next.
    /// a glass space's colour stays: SwiftUI blends its frost. `sent` is the caller's to clear
    private func send(to position: Double, _ go: (any CarouselFollower) -> Void) {
        let eases = !showsGlass(at: backdropPosition) && !showsGlass(at: position)
        stripLayer.map(go)
        if eases { colourLayers.forEach(go) }
        sent = (position, eases ? position : backdropPosition)
        CATransaction.flush()
    }

    /// the last slide of a lift or a press, which the ink keeps to
    private func setOff(for position: Double, snaps: Bool) {
        let start = CACurrentMediaTime()
        send(to: position) { $0.settle(to: position, snaps: snaps) }
        glideStart = PerfFlags.joinsInkToGlide && sent?.colour == position ? start : nil
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.carouselSnap.duration) {
            if self.glideStart == start { self.glideStart = nil }
        }
    }

    /// a swipe's lift, before the switch it may make
    func settleSwipe(to position: Double) {
        guard PerfFlags.followsSwipeInLayer, stripLayer != nil else { return }
        setOff(for: position, snaps: true)
        let colour = colourPosition
        sent = nil
        withTransaction(.carouselSettle) { _spacePagePosition = position }
        withAnimation(Motion.swipeColourSettle.joined(at: glideStart, limit: Motion.carouselSnap.duration / 2)) {
            _backdropPosition = colour
        }
    }

    /// a press's glide, before its switch, to a panel already built. to any other, under a finger, during a jump, or
    /// where it would be over before the page has changed, the glide starts with the switch
    private func startGlide(to space: Space) {
        guard PerfFlags.startsGlideFirst, switchDuration >= 0.1, let stripLayer, swipeOrigin == nil, glideOrigin == nil,
            builtPanels.contains(space.id), let from = spaces.firstIndex(where: { $0.id == selectedSpaceID }),
            let to = spaces.firstIndex(where: { $0.id == space.id }), spacePagePosition == Double(from)
        else { return }
        if abs(to - from) > 1 {
            // the strip changes its order under the panel on screen, which has to be the only one there
            guard PerfFlags.hostsPanelsApart, let shown = stripLayer.presentedPosition, abs(shown - Double(from)) < 0.01
            else { return }
            let beside = Double(to > from ? to - 1 : to + 1)
            (glideGoal, glideOrigin) = (space.id, from)
            stripLayer.follow(beside)
            sent = (beside, beside)
            (spacePagePosition, backdropPosition) = (beside, beside)
            CATransaction.flush()
        }
        setOff(for: Double(to), snaps: false)
    }

    /// a swipe's end, on the slot the selection is in. announced even where nothing moved: a view may last have
    /// read a position from the middle of the swipe
    func landSwipe(at slot: Int, colour: Animation) {
        sent = nil
        withAnimation(colour) { withMutation(keyPath: \.backdropPosition) { _backdropPosition = Double(slot) } }
        withTransaction(.carouselSettle) {
            withMutation(keyPath: \.spacePagePosition) { _spacePagePosition = Double(slot) }
        }
    }

    /// SwiftUI blends a glass space's frost, so it has to hear of every step that shows one
    private func showsGlass(at position: Double) -> Bool {
        let strip = stripSpaces, slots = [position.rounded(.down), position.rounded(.up)].map { Int($0) }
        return slots.contains { strip.indices.contains($0) && strip[$0].appearance.fill == .glass }
    }

    /// the profiles every window shares; the default one is always first
    var profiles: [Profile] {
        get { core.profiles }
        set { core.profiles = newValue }
    }

    /// the profile the current space browses as. an incognito window reads its
    /// opener's history for suggestions but never writes to it
    var currentProfile: Profile { core.profile(of: currentSpace) }

    /// the current profile's favourites, the icon grid at the top of the sidebar.
    /// an incognito window has none
    var essentials: [BrowserTab] {
        get { kind == .incognito ? [] : currentProfile.essentials }
        set {
            guard kind != .incognito else { return }
            currentProfile.essentials = newValue
        }
    }
    /// the favourite this window shows over each space's own tab. A window starts
    /// from what each space last showed in any window, then keeps its own
    /// read through each space's `PanelState`, so one space's change re-runs no other's readers
    @ObservationIgnored private var essentialBySpace: [Space.ID: BrowserTab.ID] = [:] { didSet { tellPanels() } }

    /// the favourite this window shows in `space` in place of the space's own tab
    func essential(in space: Space) -> BrowserTab? {
        guard kind != .incognito, let id = panel(space.id).favourite else { return nil }
        return core.profile(of: space).essentials.first { $0.id == id }
    }

    /// when set, this favourite is the active tab, overriding the current
    /// space's own selection for the url bar and web view
    var activeEssentialID: BrowserTab.ID? { essential(in: currentSpace)?.id }

    /// `space`, the current one by default, shows favourite `id`, or its own tab when nil
    /// or when `id` is not one of its profile's favourites
    private func showEssential(_ id: BrowserTab.ID?, in space: Space? = nil) {
        let space = space ?? currentSpace
        let id = id.flatMap { id in core.profile(of: space).essentials.first { $0.id == id }?.id }
        if let shown = essential(in: space), shown.id != id { shown.touch() }
        if essentialBySpace[space.id] != id { essentialBySpace[space.id] = id }
        space.selectedEssentialID = id
    }

    /// `tabs` stopped being favourites or went home: no space in any window lands on them
    func forgetEssentials(_ tabs: [BrowserTab]) {
        let ids = Set(tabs.map(\.id))
        for space in spaces where space.selectedEssentialID.map(ids.contains) == true {
            space.selectedEssentialID = nil
        }
        for manager in mainWindows {
            let shown = manager.essentialBySpace[manager.currentSpace.id]
            manager.essentialBySpace = manager.essentialBySpace.filter { !ids.contains($0.value) }
            guard let shown, ids.contains(shown) else { continue }
            tabs.first { $0.id == shown }?.touch()
            manager.prepareCurrentSpace()
        }
    }

    /// what each space last showed in any window, for a window starting out
    private var rememberedEssentials: [Space.ID: BrowserTab.ID] {
        Dictionary(
            spaces.compactMap { space in space.selectedEssentialID.map { (space.id, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    var history: HistoryStore { currentProfile.history }
    /// auto-archive: stale Today tabs are closed for you and land here
    var archive: ArchiveStore { currentProfile.archive }

    /// tabs you closed, newest first: the undo stack behind ⇧⌘T. keeps each page's
    /// whole session, in memory only; the archive holds tabs Artemis closed for you
    var closedTabs: [ClosedTab] {
        get { core.closedTabs }
        set { core.closedTabs = newValue }
    }
    /// folder shapes removed by "Close Folder", newest first
    var closedFolders: [ClosedFolder] {
        get { core.closedFolders }
        set { core.closedFolders = newValue }
    }
    private static let closedTabLimit = 25

    /// this window's ⌘Z for sidebar acts. text fields, pages and Settings undo on
    /// their window's own stack instead
    @ObservationIgnored let undo: UndoManager = {
        let undo = BrowserUndo()
        undo.levelsOfUndo = 40
        return undo
    }()
    /// above zero while a layout change is recorded or put back: nested calls join it
    @ObservationIgnored private var layoutDepth = 0

    /// pending camera, microphone and location requests, any number at once; each
    /// carries a WebKit handler that must be called exactly once
    var permissionQueue: [PermissionRequest] {
        get { core.permissionQueue }
        set { core.permissionQueue = newValue }
    }

    var isFindBarVisible = false
    var isAgentPanelVisible = false {
        didSet {
            if isAgentPanelVisible { isBoostPanelVisible = false }
            guard oldValue, !isAgentPanelVisible, isAgentFieldFocused else { return }
            // the keyboard the panel's field held goes back to the page
            DispatchQueue.main.async { [weak self] in self?.selectedTab?.webHost?.focusHostedWebView() }
        }
    }
    /// the Boost panel takes the agent panel's place: one shows at a time
    var isBoostPanelVisible = false {
        didSet { if isBoostPanelVisible { isAgentPanelVisible = false } }
    }

    var boostPane = BoostPane.style
    private(set) var isZapping = false

    /// Zap: picks elements in the open page to hide, or ends the picking under way. kept picks go
    /// to the Boost for `host`, the page's own by default; `keep` false hides until reload
    func zap(keep: Bool = true, host: String? = nil) {
        if isZapping { return endZap() }
        guard BoostInjection.isAvailable, !SpaceLock.shared.isLocked(currentSpace), let tab = selectedTab,
            let site = BoostStore.site(of: tab.url)
        else { return }
        (boostPane, isBoostPanelVisible) = (.zap, true)
        guard BoostInjection.isEnabled else { return }
        isZapping = true
        tab.webHost?.focusHostedWebView()
        // incognito leaves a saved Boost as it is: its picks hide until reload
        let store = BoostStore.shared
        let keep = keep && !(tab.isPrivate && store.covering(host ?? site).map(store.isSaved) == true)
        Task {
            await BoostZap.pick(in: tab, keep: keep) { pick in
                guard keep else {
                    if !tab.onceZaps.contains(where: { $0.selector == pick.selector }) { tab.onceZaps.append(pick) }
                    return
                }
                store.edit(store.covering(host ?? site) ?? Boost(host: host ?? site), unsaved: tab.isPrivate) { boost in
                    if boost.zaps?.contains(pick.selector) != true { boost.zaps = (boost.zaps ?? []) + [pick.selector] }
                    boost.zapNames = (boost.zapNames ?? [:]).merging([pick.selector: pick.name]) { $1 }
                    boost.isEnabled = true
                }
            }
            if BoostZap.picking?.manager !== self { isZapping = false }
        }
    }

    /// ends picking now, not when the page it ran in next answers. nothing when no Zap is under way
    func endZap() {
        guard isZapping else { return }
        BoostZap.stop()
        isZapping = false
    }

    /// View › Boost This Site, never over a locked space
    func toggleBoostPanel() {
        isBoostPanelVisible =
            !isBoostPanelVisible && BoostInjection.isAvailable && !SpaceLock.shared.isLocked(currentSpace)
    }

    /// the built-in agent conversation this window's panel shows
    private(set) var agentTask: AgentTask?

    /// the panel's instruction field holds the keyboard
    @ObservationIgnored var isAgentFieldFocused = false
    /// goes up each time the instruction field is asked to take the keyboard
    var agentFocusRequest = 0

    /// shows the agent panel, on a new chat when `fresh` or when none is open; with the
    /// agent off there is none, and the panel offers to turn it on
    func showAgent(fresh: Bool = false, throwaway: Bool = false) {
        if fresh || agentTask == nil {
            agentTask?.close()
            agentTask = AgentTask(in: self, throwaway: throwaway)
        }
        isAgentPanelVisible = agentTask != nil || !AgentTask.isEnabled
        agentFocusRequest += 1
    }

    /// File › Ask Agent: shows the panel with its field focused, never over a locked space; pressed in that field, hides it
    func toggleAgent() {
        if isAgentPanelVisible, isAgentFieldFocused || agentTask == nil {
            isAgentPanelVisible = false
        } else if !SpaceLock.shared.isLocked(currentSpace) {
            showAgent()
        }
    }

    /// a running task is stopped and kept: one task runs per window
    func openAgentChat(_ chat: AgentChat) {
        guard agentTask?.chatID != chat.id, let task = AgentTask(in: self, reopening: chat) else { return }
        agentTask?.close()
        agentTask = task
        isAgentPanelVisible = true
        agentFocusRequest += 1
    }

    /// ends the open chat; the panel, if up, moves on to a new one
    func closeAgentChat() {
        agentTask?.close()
        agentTask = isAgentPanelVisible ? AgentTask(in: self) : nil
    }

    func endAgent() {
        agentTask?.close()
        agentTask = nil
        isAgentPanelVisible = false
    }
    /// the next find bar opens in question mode (⌥⌘F)
    @ObservationIgnored var opensFindBarAsking = false
    var isCommandBarVisible = false {
        didSet {
            guard oldValue, !isCommandBarVisible else { return }
            commandBarEditsAddress = false
            commandBarSeed = nil
            // the keyboard the bar's field held goes back to the page
            DispatchQueue.main.async { [weak self] in self?.selectedTab?.webHost?.focusHostedWebView() }
        }
    }
    /// typed into the new-tab bar, as if the user had typed it; dropped when the bar closes
    var commandBarSeed: String?
    /// the ⌘T bar is open on the page's address, the toolbar's stand-in for
    /// the pill growing into it
    var commandBarEditsAddress = false
    /// ⌘L with the bar already up: it takes the keyboard back, on the address
    var commandBarFocusRequest = 0
    /// what the open command bar is narrowed to; the menu's ⌘1–4 set it
    var commandBarScope: CommandScope?
    /// the command bar is editing the page's address, grown out of this window
    /// rect (.zero: the pill is off screen). outlives the bar while it shrinks back
    var addressBarOrigin: CGRect?
    /// the bar grown from the pill, window coordinates; read only while `addressBarOrigin` is set
    @ObservationIgnored var addressBarFrame: CGRect?
    /// the sidebar url pill's frame, window coordinates, nil while unmounted
    @ObservationIgnored var urlPillFrame: CGRect?
    /// the tab the sidebar's one rename alert is open for
    var renamingTab: BrowserTab?
    /// the new-space creator is up; it is the only way a space is created
    var isSpaceCreatorVisible = false
    /// a window drag is in flight: the floating sidebar must not read the window
    /// moving under a still pointer as the pointer leaving
    var isDraggingWindow = false
    /// the import sheet; nil when closed
    var importer: ImportModel?
    /// the Send Feedback sheet, or nil when it isn't up
    var feedback: FeedbackDraft?
    /// the New Live Folder sheet, or nil when it isn't up
    var liveFolderDraft: LiveFolderDraft?
    /// Watch for Changes…, or nil when it isn't up
    var watchDraft: PageWatchDraft?
    /// Capture to Easel…, or nil when it isn't up
    var easelCaptureDraft: EaselCaptureDraft?
    var card: WindowCard?
    /// Tidy Tabs is planning; another waits for it
    var isTidying = false
    /// what the last Tidy Tabs did, in the sidebar until it times out or stops being the last act
    var tidyNote: TidyNote?
    /// the ⇧-click Peek preview, belonging to no space; nil when closed. its opening or closing
    /// takes down the find bar, which belongs to one page
    var peekTab: BrowserTab? {
        didSet { if peekTab !== oldValue { isFindBarVisible = false } }
    }
    /// the space the open Peek was opened in: it lends its jar, its lock closes the Peek, and the visits are its own
    @ObservationIgnored private(set) var peekSpace: Space?
    /// the link under the pointer, for the status capsule
    var hoveredLinkURL: URL?
    /// the web view whose page reported that link; nil for a link no page reported
    @ObservationIgnored private var hoveredLinkPage: ObjectIdentifier?
    /// where the pointer hovered that link, in the window's top-left coordinates (SwiftUI's .global)
    var hoveredLinkPointer: CGPoint?
    /// the Library panel is open in place of the sidebar's tab list; the window
    /// layout widens the sidebar by its rail meanwhile
    var isLibraryOpen = false {
        didSet { if isLibraryOpen { libraryRequests += 1 } }
    }
    /// every ask to show the Library, so one already open out of sight still comes into view
    private(set) var libraryRequests = 0

    /// only a browser window has a Library: an incognito one has no way back out of it
    func openLibrary(_ mode: LibraryMode, showing list: ArchiveKind? = nil) {
        guard kind == .main else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: LibraryMode.storageKey)
        if let list { UserDefaults.standard.set(list.rawValue, forKey: ArchiveKind.storageKey) }
        isLibraryOpen = true
    }
    /// the space a click-jump is leaving, while the slide runs. a jump of any
    /// length slides one slot: the strip starts one slot short of the
    /// destination with the origin drawn there, so 1 → 10 is drawn as 1 → 2
    var glideOrigin: Int?
    /// where a jump is bound while the selection is still to change; `glideOrigin` changes with it and tells the readers
    @ObservationIgnored private var glideGoal: Space.ID?
    /// goes up with each glide of the strip and colour to a pressed space
    @ObservationIgnored private(set) var glideToken = 0

    /// `spaces` as the filmstrip, backdrop and switcher lay them out — the real
    /// order, except that during a jump the space being left sits in the slot
    /// next to the destination
    var stripSpaces: [Space] {
        if let privateSpace { return [privateSpace] }
        guard let glideOrigin, spaces.indices.contains(glideOrigin) else { return spaces }
        // read with a goal set too, so a reader hears of the next switch, but never at rest
        let selected = selectedSpaceID
        guard let target = spaces.firstIndex(where: { $0.id == glideGoal ?? selected }), abs(target - glideOrigin) > 1
        else { return spaces }
        var strip = spaces
        strip.swapAt(glideOrigin, target - (target > glideOrigin ? 1 : -1))
        return strip
    }
    var urlFieldFocusRequest = 0
    /// ⌘G / ⌘⇧G: bumped by the menu, watched by the find bar, which owns the search
    var findNextRequest = 0
    var findPreviousRequest = 0
    /// a space whose editor the top header opens once that space's header is up;
    /// the header clears it, so it survives a header mounted after it was set
    var editSpacePending: Space.ID?
    /// bumped to peek a collapsed sidebar, as a dwell on the window edge does
    var sidebarPeekRequest = 0
    /// bumped to peek a collapsed sidebar for a moment, long enough to see a tab arrive
    var sidebarGlanceRequest = 0
    /// true while a sidebar-spawned popover (e.g. the space editor) is open,
    /// so the floating overlay sidebar won't dismiss out from under it
    var isSidebarPopoverOpen = false
    /// the sidebar is on screen and done sliding in, so a popover can anchor inside it
    var isSidebarSettled = true
    /// the sidebar shows, pinned or peeked, so a Library open in it is in sight
    var isSidebarInSight = true
    /// a folder's peek panel hangs off the sidebar's trailing edge, over the page
    var isFolderPeekOpen = false
    var isCardVaultOpen = false

    /// the menu, its key and the command bar open the card popover through this; a locked space shows no cards
    func toggleCardVault() {
        guard !isCardVaultOpen else { return isCardVaultOpen = false }
        guard !SpaceLock.shared.isLocked(currentSpace), unlockedContentTab != nil else { return }
        if isSidebarCollapsed, !BrowserToolbar.isShown { sidebarPeekRequest += 1 }
        isCardVaultOpen = true
    }
    /// the live tab list's scrolling, for the sidebar and for what sits beside it
    let sidebarScroll = SidebarScroll()

    /// the space wearing this window's editor's uncommitted theme
    @ObservationIgnored private weak var themeEditSpace: Space?
    @ObservationIgnored private let themeStepStack = {
        let steps = UndoManager()
        steps.groupsByEvent = false
        return steps
    }()
    @ObservationIgnored private var lastThemeStep = Date.distantPast
    /// ⌘Z's stack while the editor wears a theme: one step per change, never on `undo`
    var themeSteps: UndoManager? { themeEditSpace == nil ? nil : themeStepStack }
    /// one per step `themeSteps` replays, for the editor to take what the space now wears
    private(set) var themeReplays = 0

    private var saveTask: Task<Void, Never>? {
        get { core.saveTask }
        set { core.saveTask = newValue }
    }
    private var archiveTimer: Timer? {
        get { core.archiveTimer }
        set { core.archiveTimer = newValue }
    }
    /// fires when the system is short on memory, so idle tabs can be released
    /// before the machine starts swapping
    private var memoryPressureSource: DispatchSourceMemoryPressure? {
        get { core.memoryPressureSource }
        set { core.memoryPressureSource = newValue }
    }
    /// kept alive so the shared content controller's strong ref has a stable owner
    private var linkHoverReporter: LinkHoverReporter? {
        get { core.linkHoverReporter }
        set { core.linkHoverReporter = newValue }
    }
    /// the same, for the media-state reporter behind the speaker indicator
    private var mediaStateReporter: MediaStateReporter? {
        get { core.mediaStateReporter }
        set { core.mediaStateReporter = newValue }
    }
    /// debounces clearing the hovered link so a quick link→link move can't blink
    @ObservationIgnored private var clearHoverTask: Task<Void, Never>?
    var miniPlayer: MiniPlayer { core.miniPlayer }
    /// the pre-Spaces global pinned-tab list, folded into the first space on the
    /// first launch that finds it
    private static let legacyPinnedKey = "pinnedTabURLs"
    /// hours a Today tab can sit untouched before it auto-archives (0 = off)
    static let autoArchiveHoursKey = "autoArchiveHours"
    static let defaultAutoArchiveHours: Double = 12

    /// when on, leaving a tab playing video pops it into Picture in Picture, and
    /// returning to it closes the PiP
    static let autoPictureInPictureKey = "autoPictureInPicture"
    /// two-finger swipes go back and forward, on unless turned off
    static let swipeNavigationKey = "swipeNavigation"
    static var swipesNavigate: Bool { UserDefaults.standard.object(forKey: swipeNavigationKey) as? Bool ?? true }
    /// ⌘T opens a page with its address being edited rather than the command bar, off unless turned on
    static let pinnedLinksPeekKey = "pinnedLinksOpenInPeek"
    static var pinnedLinksPeek: Bool { UserDefaults.standard.object(forKey: pinnedLinksPeekKey) as? Bool ?? true }
    static let newTabOpensPageKey = "newTabOpensPage"
    static var newTabOpensPage: Bool { UserDefaults.standard.bool(forKey: newTabOpensPageKey) }

    static let defaultIcons = [
        "circle.fill", "star.fill", "bolt.fill", "leaf.fill",
        "flame.fill", "moon.fill", "sparkles", "cube.fill",
        "briefcase.fill", "house.fill", "gamecontroller.fill", "book.fill",
    ]

    /// The first manager loads the session and installs the app-wide hooks; every
    /// later window attaches to the core that is already running, choosing only
    /// which space it opens on.
    init(core: BrowserCore = .shared, kind: WindowKind = .main, startingOn space: Space.ID? = nil) {
        self.core = core
        self.kind = kind
        guard !core.isLoaded else {
            selectedSpaceID = space ?? core.persistedSpaceID ?? core.spaces[0].id
            // a Scout or incognito window replaces this the moment it opens its own space
            if kind == .main {
                essentialBySpace = rememberedEssentials
                wakesOnRegister = space == nil && !BrowserWindows.shared.restoredSpaces.isEmpty
                if !wakesOnRegister { prepareCurrentSpace() }
            }
            return
        }
        core.isLoaded = true
        #if ARTEMIS_LAB
            Bench.mark("TabManager.init begin")
        #endif
        // build everything in locals first — stored properties must all be
        // initialized before `self` (and `self.spaces`) can be touched
        let session = SessionStore.load()
        #if ARTEMIS_LAB
            Bench.mark("TabManager: session decoded")
        #endif
        // a lost session's profiles and tabs are unknown, so sweep nothing they own
        let sessionLost = SessionStore.awaitsRecovery()
        let loadedProfiles = session.map { $0.profiles.map(Self.makeProfile(from:)) }
            ?? [Self.makeProfile(from: .makeDefault())]
        #if ARTEMIS_LAB
            Bench.mark("TabManager: profiles made")
        #endif
        let loadedSpaces: [Space]
        if let loaded = session?.spaces, !loaded.isEmpty {
            let stores = TabProfiles.restoredStores(live: Set(loadedProfiles.map(\.id)))
            loadedSpaces = loaded.map { Self.makeSpace(from: $0, tabStores: stores) }
        } else {
            let first = Space(
                name: "Personal", icon: "circle.fill",
                appearance: AppIconChoice.current.spacePreset.appearance)
            // migrate legacy global pinned tabs into the first space
            let legacy = (UserDefaults.standard.array(forKey: Self.legacyPinnedKey) as? [String]) ?? []
            first.tabs = legacy.compactMap(URL.init(string:)).map {
                BrowserTab(restoring: $0, pinned: true)
            }
            UserDefaults.standard.removeObject(forKey: Self.legacyPinnedKey)
            first.normalizeTree()
            loadedSpaces = [first]
        }

        let selected: Space.ID
        if let id = session?.selectedSpaceID, loadedSpaces.contains(where: { $0.id == id }) {
            selected = id
        } else {
            selected = loadedSpaces[0].id
        }

        #if ARTEMIS_LAB
            Bench.mark("TabManager: session loaded")
        #endif
        selectedSpaceID = selected
        core.persistedSpaceID = selected
        profiles = loadedProfiles
        CertificateTrust.seedStrictHosts(into: profiles, complete: !sessionLost)
        SitePermissionStore.copyOwedBlocks(into: profiles)
        spaces = loadedSpaces
        essentialBySpace = rememberedEssentials

        for space in spaces { for tab in space.tabs { wire(tab) } }
        for tab in core.allEssentials {
            wire(tab)
            tab.prefetchFavicon()  // show the real icon before it's ever selected
        }
        // rule lists only reach navigations started after they are installed: the restored
        // tab waits for the already-compiled list (~2ms warm) or, on a miss, the starter list
        ContentBlocker.shared.lookUpEarly()
        asksSpareProcessForLaunchPage()
        Task { @MainActor in
            async let applied: Void = ContentBlocker.shared.apply()
            if PerfFlags.startsLaunchPageEarly { await makeLaunchPageOnceVisible() }
            await ContentBlocker.shared.untilRulesSettled()
            #if ARTEMIS_LAB
                Bench.mark("launch page: rules installed")
            #endif
            let windows = BrowserWindows.shared
            if windows.window(of: self) == nil, !windows.restoredSpaces.isEmpty { wakesOnRegister = true } else { prepareCurrentSpace() }
            await applied
        }
        if kind == .main { currentProfile.preloadHistory() }
        #if ARTEMIS_LAB
            Bench.mark("TabManager: tabs wired")
        #endif
        if !sessionLost {
            // sweep on-disk jars no profile owns — left by a delete whose teardown
            // lost the "still in use" race
            ProfileStore.reconcile(keeping: Set(profiles.map(\.id)))
            // same reconciliation for the per-tab session blobs: a crash between
            // closing a tab and the next save leaves its file behind
            TabStateStore.sweep(keeping: Set((spaces.flatMap(\.tabs) + core.allEssentials).map(\.id)))
            TabStateStore.dropOldSecrets()
            Task { await purgeLockablePageText() }
            Task(priority: .background) { EaselPages.placeOld() }
            // a pinned tab names every page it visits: keep only the names for where tabs are
            let restored = spaces.flatMap(\.tabs) + core.allEssentials
            TabNameStore.shared.clearAllGenerated(keeping: restored.flatMap { [$0.pendingURL, $0.pinnedURL] })
            if session?.namesOnTabs != true {
                TabNameStore.shared.handOverCustomNames(to: restored, archives: profiles.map(\.archive))
            }
        }
        #if ARTEMIS_LAB
            Bench.mark("TabManager: profiles reconciled")
        #endif
        startArchiveSweeps()

        // bring the WebExtensions runtime online and let it drive these tabs
        ExtensionManager.shared.attach(tabManager: self)
        #if ARTEMIS_LAB
            Bench.mark("TabManager: extensions attached")
        #endif
        AgentBridge.shared.start()

        // fingerprint defence, before anything else goes into the shared
        // controller: it has to run at document start, ahead of page scripts
        SharedWebContent.everywhere { ucc in
            FingerprintNoise.install(into: ucc)
            ChromeDisguise.install(into: ucc)
            WebRTCRelay.shared.install(into: ucc)
        }

        // status-capsule link hover, reported from every tab via the shared UCC to
        // the window holding the page
        let reporter = LinkHoverReporter { webView, url in
            let window = webView?.window
            let pointer = window.map { window in
                let point = window.mouseLocationOutsideOfEventStream
                return CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 0) - point.y)
            }
            BrowserWindows.shared.manager(for: window)?.setHoveredLink(url, at: pointer, in: webView)
        }
        SharedWebContent.everywhere { LinkHoverReporter.install(into: $0, handler: reporter) }
        linkHoverReporter = reporter

        // playing-media state, for the sidebar speaker indicator, tab mute and Now Playing
        let media = MediaStateReporter { [weak self] webView, info, frame, playing, audible, pageMedia in
            // the first window's manager installs this for every window, and may close first
            guard let tab = (webView.navigationDelegate as? BrowserTab).flatMap({ $0.madeWebView === webView ? $0 : nil })
                ?? (self ?? BrowserWindows.shared.browserOrSeed)?.tab(hosting: webView)
            else { return }
            tab.setFramePlaying(playing, audible: audible, frame: frame)
            tab.setFrameMedia(pageMedia, frame: frame, info: info)
        }
        SharedWebContent.everywhere { ucc in
            MediaStateReporter.install(into: ucc, handler: media)
            WebNotifications.install(into: ucc)
            PasswordAutofill.install(into: ucc)
            Autofill.install(into: ucc)
            PasskeyBridge.install(into: ucc)
            EditingFocusReporter.install(into: ucc)
            UnsentText.install(into: ucc)
            AgentPage.install(into: ucc)
            ScrollReporter.install(into: ucc)
            HomeEgg.install(into: ucc)
        }
        mediaStateReporter = media

        observeAppFocusForPiP()
        miniPlayer.onReturnToBrowser = { tab in tab.manager?.revealTab(tab) }
        #if ARTEMIS_LAB
            Bench.mark("TabManager.init end")
        #endif
    }

    /// is this window the one showing `tab` right now — the page on screen, a
    /// pane of a shown split, or its Peek preview
    func isShowing(_ tab: BrowserTab) -> Bool {
        if selectedTab === tab || peekTab === tab { return true }
        return displayedSplitTabs.contains { $0 === tab }
    }

    /// the window is going away: let go of anything only it was holding
    func windowWillClose() {
        touchOnScreen()
        agentTask?.close()
        closePeek()
        dropTopHit()
        revertTheme()
        // the manager outlives its window, and ⌘T in the next one toggles the bar
        addressBarOrigin = nil
        isCommandBarVisible = false
        if kind != .main {
            discardPrivateSpace()
            undo.removeAllActions()
            UndoRoute.shared.refresh()
        }
        settleTask?.cancel()
    }

    /// switch to `tab`'s space, select it and front its window, with no bar over it
    func revealTab(_ tab: BrowserTab) {
        focus(tab)
        isCommandBarVisible = false
        NSApp.activate(ignoringOtherApps: true)
        let window = BrowserWindows.shared.window(of: self)
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !Lobby.isLobby($0) }
        window?.makeKeyAndOrderFront(nil)
    }

    /// show `tab`, wherever it lives — switching space first if it's elsewhere,
    /// or activating the favourites layer if it's a favourite
    func focus(_ tab: BrowserTab) {
        if tab.isEssential {
            // another profile's favourite shows from one of that profile's spaces
            if tab.profileID != currentProfile.id {
                guard let home = spaces.first(where: { $0.profileID == tab.profileID }) else { return }
                selectSpace(home)
            }
            selectedTabID = tab.id
        } else if let space = allSpaces.first(where: { $0.tabs.contains(where: { $0.id == tab.id }) }) {
            if space.id != selectedSpaceID { selectSpace(space) }
            selectedTabID = tab.id
        }
    }

    /// every live tab the model owns: all spaces, every profile's favourites, the
    /// Peek preview and any window's own pages (Scout, incognito)
    var allTabs: [BrowserTab] {
        var out = spaces.flatMap(\.tabs)
        out.append(contentsOf: core.allEssentials)
        out.append(contentsOf: core.windowLocal.allObjects)
        return out
    }

    /// the spaces this model can reach: the shared ones and this window's own
    var allSpaces: [Space] {
        guard let privateSpace else { return spaces }
        return spaces + [privateSpace]
    }

    /// the tab owning `webView`, for script-message handlers shared by every tab
    func tab(hosting webView: WKWebView) -> BrowserTab? {
        allTabs.first { $0.madeWebView === webView }
    }

    /// the space a tab lives in — nil for favourites and the Peek preview,
    /// which belong to no space
    func space(of tab: BrowserTab) -> Space? {
        if let privateSpace, privateSpace.tabs.contains(where: { $0.id == tab.id }) {
            return privateSpace
        }
        return spaces.first { space in space.tabs.contains { $0.id == tab.id } }
    }

    /// the space `tab`'s page was opened in, though it may be deleted: a Peek's or a Scout's is its opener's; nil for a favourite's
    private func origin(of tab: BrowserTab) -> Space? {
        if tab === peekTab { return peekSpace }
        guard let space = space(of: tab) else { return nil }
        return space === privateSpace ? scoutOrigin ?? space : space
    }

    /// the space a visit in `tab` is filed under, nil for a favourite's. with the page's own deleted it is the one on
    /// screen, and `isKept` is false if the lost one asked for Touch ID
    func filing(of tab: BrowserTab) -> (space: Space?, isKept: Bool) {
        if tab.isEssential { return (nil, true) }
        guard let origin = origin(of: tab) else { return (currentSpace, true) }
        if let space = allSpaces.first(where: { $0.id == origin.id }) { return (space, true) }
        return (currentSpace, !origin.requiresUnlock)
    }

    /// update the hovered-link capsule; a clear is deferred a beat so moving
    /// straight from one link to another doesn't flash the capsule away
    private func setHoveredLink(_ url: URL?, at pointer: CGPoint?, in page: WKWebView?) {
        clearHoverTask?.cancel()
        if let url {
            hoveredLinkURL = url
            hoveredLinkPointer = pointer
            hoveredLinkPage = page.map(ObjectIdentifier.init)
        } else {
            clearHoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                if !Task.isCancelled { hoveredLinkURL = nil }
            }
        }
    }

    /// a page that loads another, or is no longer on screen, never reports the pointer leaving its link:
    /// drops the capsule's link if `navigating` reported it, or if the page that did is not shown
    func dropStaleHoveredLink(navigating: WKWebView? = nil) {
        guard let page = hoveredLinkPage else { return }
        let shown = onScreenTabIDs
        let onScreen = (allTabs + [peekTab].compactMap { $0 }).contains {
            shown.contains($0.id) && $0.madeWebView.map(ObjectIdentifier.init) == page
        }
        guard navigating.map(ObjectIdentifier.init) == page || !onScreen else { return }
        clearHoverTask?.cancel()
        hoveredLinkURL = nil
        hoveredLinkPage = nil
    }

    /// with auto-PiP on, another app or desktop hiding a window pops its playing video
    /// into the mini-player; the window showing again, or Artemis coming back, closes it
    private func observeAppFocusForPiP() {
        let center = NotificationCenter.default
        let player = miniPlayer
        // only once the window is out of view, never for a switch that leaves the page in view.
        // occlusion can land before the app resigns, and a desktop swipe may not resign it at all
        center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow else { return }
                if window.occlusionState.contains(.visible) {
                    if NSApp.isActive, window.isOnActiveSpace {
                        player.windowDidShow(selecting: BrowserWindows.shared.manager(for: window)?.selectedTab)
                    }
                } else {
                    let now = CACurrentMediaTime()
                    Self.hiddenAt = Self.hiddenAt.filter { now - $0.value < 1 }
                    Self.hiddenAt[ObjectIdentifier(window)] = now
                    Self.parkVideo(of: window, in: player)
                }
            }
        }
        for (source, name) in [
            (center, NSApplication.didResignActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
        ] {
            source.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let now = CACurrentMediaTime()
                    for window in NSApp.windows where now - (Self.hiddenAt[ObjectIdentifier(window)] ?? 0) < 1 {
                        Self.parkVideo(of: window, in: player)
                    }
                }
            }
        }
        center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                player.artemisDidBecomeActive()
                guard UserDefaults.standard.bool(forKey: Self.autoPictureInPictureKey),
                    let tab = BrowserWindows.shared.current?.selectedTab
                else { return }
                player.exitIfActive(for: tab)
            }
        }
    }

    /// when each window last went out of view: a resign or desktop sweep parks only one that
    /// just went, never one Artemis hid itself before
    private static var hiddenAt: [ObjectIdentifier: CFTimeInterval] = [:]

    /// `window` is out of view behind another app or on another desktop: its video moves out
    private static func parkVideo(of window: NSWindow, in player: MiniPlayer) {
        guard UserDefaults.standard.bool(forKey: autoPictureInPictureKey), !window.isMiniaturized,
            !window.occlusionState.contains(.visible), !NSApp.isActive || !window.isOnActiveSpace,
            let manager = BrowserWindows.shared.manager(for: window), manager.kind == .main,
            let tab = manager.selectedTab,
            // a space asking for Touch ID locks as Artemis goes, so its page stays put
            manager.space(of: tab)?.requiresUnlock != true
        else { return }
        player.enterAsHidden(tab)
    }

    var currentSpace: Space {
        if let privateSpace { return privateSpace }
        return spaces.first { $0.id == selectedSpaceID } ?? spaces[0]
    }

    /// a Scout or incognito window's own space: never in `core.spaces`, so no
    /// other window lists it and nothing persists it
    private(set) var privateSpace: Space?
    /// the space a Scout's page was opened from, which its visits belong to; nil for a link from another app
    @ObservationIgnored private var scoutOrigin: Space?
    /// false once a Scout page has left some way other than a close by hand: sent to the browser, or shut by itself
    @ObservationIgnored var filesScoutPage = true
    /// the pages that have let go, or are being asked to, as this Scout or incognito window closes
    @ObservationIgnored private var leftPages: Set<BrowserTab.ID> = []

    /// the installed app a Scout window shows; its links to other sites open in the browser
    var webAppID: UUID?
    var webApp: WebApp? { webAppID.flatMap(WebApps.shared.app) }

    /// an incognito window's jar, or the one a popup took over from an incognito page: every
    /// page it opens browses in it, and it goes when the window does
    @ObservationIgnored private var incognitoStore: WKWebsiteDataStore?

    /// an incognito window, or a popup from an incognito page: what incognito remembers lasts until the last one closes
    @ObservationIgnored private var isIncognito = false

    private func joinIncognito() {
        guard !isIncognito else { return }
        isIncognito = true
        Diagnostics.privateWindows.withLock { $0 += 1 }
    }

    /// the jar a new page in `space` is born in
    func dataStore(for space: Space) -> WKWebsiteDataStore {
        if let incognitoStore, space.id == privateSpace?.id { return incognitoStore }
        return ProfileStore.dataStore(for: space.profileID)
    }

    /// a page here runs in `profile`'s jar or its incognito one; a popup's space is only themed
    /// like its opener, so the pages decide, and an empty window its own space
    func browses(in profile: UUID) -> Bool {
        let tabs = currentSpace.tabs
        let stores = tabs.isEmpty ? [dataStore(for: currentSpace)] : tabs.map(\.dataStore)
        return stores.contains { ProfileStore.proxyProfile(of: $0) == profile }
    }

    /// give this window a throwaway one-page space, themed and profiled like the opener's
    /// space, else the one the link would have landed in; `profile` stands in for the space's. a popup passes the opener's
    /// `configuration` instead of a url, and WebKit loads it into the returned view
    @discardableResult
    func openScoutSpace(
        on url: URL? = nil, like opener: Space? = nil, as profile: Profile.ID? = nil,
        adopting configuration: WKWebViewConfiguration? = nil
    ) -> BrowserTab {
        let theme = opener ?? url.map { preferredSpace(for: $0) }
            ?? BrowserWindows.shared.browserScope?.currentSpace ?? currentSpace
        let space = Space(
            name: "Scout", icon: "binoculars.fill", appearance: theme.appearance,
            profileID: profile ?? theme.profileID)
        (privateSpace, scoutOrigin) = (space, opener)
        if let store = configuration?.websiteDataStore, !store.isPersistent { incognitoStore = store }
        selectedSpaceID = space.id
        let tab = BrowserTab(
            configuration: configuration
                ?? BrowserTab.defaultConfiguration(dataStore: dataStore(for: space)))
        if tab.isPrivate { joinIncognito() }
        wire(tab)
        space.tabs = [tab]
        space.normalizeTree()
        space.selectedTabID = tab.id
        core.windowLocal.add(tab)
        ExtensionManager.shared.tabDidOpen(tab)
        if let url { tab.load(url) }
        return tab
    }

    /// make this an incognito window: one space nobody else sees, over a jar of its
    /// own, empty until its ⌘T bar opens a page. `parent` lends its history to the
    /// command bar, read-only
    func openIncognitoSpace(parent: Profile) {
        let space = Space(
            name: "Incognito", icon: "eyeglasses", appearance: .incognito, profileID: parent.id)
        if UserDefaults.standard.bool(forKey: SpaceLock.incognitoRequiresUnlockKey) {
            SpaceLock.shared.requireUnlock(for: space)
        }
        incognitoStore = ProfileStore.makePrivate(parent: parent.id)
        privateSpace = space
        selectedSpaceID = space.id
        joinIncognito()
        ExtensionManager.shared.openPrivateWindow(of: self)
    }

    /// closing a Scout or incognito window takes its space, its pages and its jar with it
    private func discardPrivateSpace() {
        guard let space = privateSpace else { return }
        for tab in space.tabs {
            if kind == .scout, webAppID == nil, filesScoutPage { file(tab, from: space, byHand: true) }
            // only an incognito page's extension window closes with this one
            ExtensionManager.shared.tabDidClose(tab, windowIsClosing: tab.isPrivate)
            abandonQuestions(of: tab)
            miniPlayer.exitIfActive(for: tab)
            tab.retire()
            tab.stopLoading()
            core.windowLocal.remove(tab)
        }
        ExtensionManager.shared.windowDidClose(self)
        space.tabs = []
        (privateSpace, scoutOrigin) = (nil, nil)
        incognitoStore = nil
        guard isIncognito else { return }
        isIncognito = false
        Diagnostics.privateWindows.withLock { $0 -= 1 }
        guard !BrowserWindows.shared.allManagers.contains(where: \.isIncognito) else { return }
        for profile in core.profiles {
            profile.sitePermissions.forgetEphemeral()
            profile.certificateTrust.forgetEphemeral()
        }
        ExtensionAPIBridge.forgetIncognitoContentSettings()
        ChromeDisguise.forgetEphemeral()
        ContentBlocker.shared.forgetEphemeral()
        FaviconStore.shared.forgetPrivate()
        BoostStore.shared.forgetUnsaved()
        DownloadManager.shared.forgetPrivate()
        BrowserTab.forgetWarmPage { !$0.isPersistent }
    }

    /// the accent cross-faded in step with the backdrop
    var blendedAccent: Color {
        let strip = stripSpaces
        let p = min(max(tintPosition, 0), Double(max(strip.count - 1, 0))), floor = Int(p)
        let a = strip.indices.contains(floor) ? strip[floor] : currentSpace
        let b = strip.indices.contains(floor + 1) ? strip[floor + 1] : a
        return SpaceAppearance.blend(a.appearance.accent, b.appearance.accent, p - Double(floor))
    }

    /// the sidebar ink cross-faded in step with the backdrop; a step that keeps it tells no reader
    var blendedInk: Color {
        _ = inkTurns
        return ink(at: _tintStep)
    }

    /// reads every space's ink: a reader isn't told which two it has come to stand between
    private func ink(at step: Double) -> Color {
        let inks = stripSpaces.map(\.chromeInk)
        let p = min(max(step / Self.tintSteps, 0), Double(max(inks.count - 1, 0))), floor = Int(p)
        guard inks.indices.contains(floor) else { return currentSpace.chromeInk }
        return SpaceAppearance.blend(inks[floor], inks[min(floor + 1, inks.count - 1)], p - Double(floor))
    }

    // MARK: - Tab API (delegates to the current space)

    var tabs: [BrowserTab] { currentSpace.tabs }

    /// every tab ⌘T can switch to: this space, the profile's favourites (which
    /// belong to no space, so no space-scoped list reaches them), then every
    /// other space. An incognito window offers only its own
    var switchableTabs: [BrowserTab] {
        var out = SpaceLock.shared.isLocked(currentSpace) ? [] : currentSpace.tabs
        guard kind == .main else { return out }
        out.append(contentsOf: essentials)
        for space in spaces where space.id != selectedSpaceID && !SpaceLock.shared.isLocked(space) {
            out.append(contentsOf: space.tabs)
        }
        return out
    }
    var pinnedTabs: [BrowserTab] { currentSpace.pinnedTabs }
    var todayTabs: [BrowserTab] { currentSpace.todayTabs }

    /// the active favourite, else the current space's selected tab: what the url
    /// bar and web view show
    var selectedTab: BrowserTab? {
        essential(in: currentSpace) ?? selectedTab(in: currentSpace)
    }

    /// what *this window* has chosen in each space; `Space.selectedTabID` is the shared
    /// default a window starts from and the one the session remembers. One observed box
    /// per space, so a switch in one space re-runs only that space's readers
    @ObservationIgnored private var panels: [Space.ID: PanelState] = [:]
    @Observable fileprivate final class PanelState {
        var id: BrowserTab.ID?
        var favourite: BrowserTab.ID?
        /// the window's selected space, and the one whose panel takes the pointer, keys, drops and VoiceOver
        var isCurrent = false
        var isLive = false
        var drag: PanelDrag?
        var selection: Set<BrowserTab.ID> = []
    }

    private func panel(_ space: Space.ID) -> PanelState {
        if let box = panels[space] { return box }
        let box = PanelState()
        panels[space] = box
        tell(box, of: space)
        return box
    }

    /// runs with every write it copies, so a panel goes live in the same turn as the selection
    private func tellPanels() { for (space, box) in panels { tell(box, of: space) } }

    /// writes only: a read here would tie the view that first asks for a box to all of it. an equal value tells no reader
    private func tell(_ box: PanelState, of space: Space.ID) {
        let live = _swipeOrigin ?? _selectedSpaceID
        box.favourite = essentialBySpace[space]
        box.isCurrent = space == _selectedSpaceID
        box.isLive = space == live
        box.selection = space == _selectedSpaceID ? _selection : []
        // a panel a drag has left keeps the dragged row dimmed until the drop
        if sidebarDrag == nil || space == live { box.drag = sidebarDrag }
    }

    func isLive(_ space: Space) -> Bool { panel(space.id).isLive }
    func isCurrent(_ space: Space) -> Bool { panel(space.id).isCurrent }
    /// what a drag over `space`'s panel, or one that began there, carries
    func drag(in space: Space) -> PanelDrag? { panel(space.id).drag }
    @ObservationIgnored var sidebarDrag: PanelDrag? { didSet { if sidebarDrag != oldValue { tellPanels() } } }

    /// whether `tab` is in the selection. a row asks with its space, so another space's selection doesn't re-run it
    func selects(_ tab: BrowserTab, in space: Space?) -> Bool {
        (space.map { panel($0.id).selection } ?? selection).contains(tab.id)
    }

    /// the split this window shows in `space`, or will on arriving there
    func shownSplit(in space: Space) -> SplitGroup? {
        guard essential(in: space) == nil, let id = selectedTabID(in: space) else { return nil }
        return space.splitGroup(containing: id)
    }

    /// the tab this window shows in `space` — its own choice while that tab still
    /// exists, otherwise the space's own
    func selectedTab(in space: Space) -> BrowserTab? {
        if let id = panel(space.id).id, let tab = space.tabs.first(where: { $0.id == id }) {
            return tab
        }
        return space.selectedTab
    }

    func selectedTabID(in space: Space) -> BrowserTab.ID? { selectedTab(in: space)?.id }

    /// the page this window shows in `space`: its favourite, else its own tab
    func shownPage(in space: Space) -> BrowserTab? {
        essential(in: space) ?? selectedTab(in: space) ?? space.firstOpenTab
    }

    /// this window is now showing `id` in `space`. The space keeps it too, so a
    /// new window opens where you last were and the session restores it
    private func setSelectedTab(_ id: BrowserTab.ID?, in space: Space) {
        holdOtherWindows(on: space)
        panel(space.id).id = id
        space.selectedTabID = id
    }

    /// what this window shows becomes what a new window and the next launch open on
    func claimSharedPicks() {
        let space = currentSpace
        holdOtherWindows(on: space)
        core.persistedSpaceID = space.id
        space.selectedTabID = selectedTab(in: space)?.id
        space.selectedEssentialID = essential(in: space)?.id
        scheduleSave()
    }

    /// other windows showing `space` keep their page when its shared choice moves
    private func holdOtherWindows(on space: Space) {
        for manager in BrowserWindows.shared.allManagers
        where manager !== self && manager.currentSpace.id == space.id && manager.panel(space.id).id == nil {
            manager.panel(space.id).id = manager.selectedTab(in: space)?.id
        }
    }

    /// a tab that no longer exists can't stay any window's choice
    private func forgetSelection(of id: BrowserTab.ID) {
        for box in panels.values where box.id == id { box.id = nil }
        if settledTab?.id == id { settledTab = nil }
    }

    var selectedTabID: BrowserTab.ID? {
        get { selectedTab?.id }
        set {
            let previous = selectedTab
            if previous?.id != newValue {
                closeAddressEdit()
                endZap()
            }
            // the tab being left was in use until now
            previous?.touch()
            let autoPiP = UserDefaults.standard.bool(forKey: Self.autoPictureInPictureKey)
            // before the switch: WebKit only lets the foreground video enter PiP
            if autoPiP, let previous, previous.id != newValue {
                miniPlayer.enterIfPlaying(previous)
            }
            if let newValue, essentials.contains(where: { $0.id == newValue }) {
                showEssential(newValue)
            } else {
                showEssential(nil)
                setSelectedTab(newValue, in: currentSpace)
                // a live folder's item is the user's once looked at
                if let newValue {
                    for folder in currentSpace.folders where folder.live?.items[newValue]?.opened == false {
                        folder.live?.items[newValue]?.opened = true
                        folder.live?.items[newValue]?.unread = false
                    }
                }
                // remember the focused pane so re-opening the split restores it
                if let newValue, let group = currentSpace.splitGroup(containing: newValue) {
                    group.lastFocusedID = newValue
                }
            }
            // warm the focused tab — and, if it's a split, every pane of it — unless a lock hides it
            activateSplit(for: SpaceLock.shared.unlocked(selectedTab, in: currentSpace))
            selectedTab?.touch()
            settleSelection()
            // returning to a tab floating in PiP closes the PiP
            if autoPiP, previous?.id != selectedTab?.id, let active = selectedTab {
                miniPlayer.exitIfActive(for: active)
            }
        }
    }

    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// the space a swipe in progress started from: until its lift, last-visited, the saved space
    /// and extensions hear nothing of the switches it makes, and its sidebar panel stays the live one
    var swipeOrigin: Space.ID? { didSet { if swipeOrigin != oldValue { tellPanels() } } }
    /// the tab extensions were last told this window had active
    @ObservationIgnored private weak var settledTab: BrowserTab?

    /// selection side effects run once the swap has painted, for whatever page
    /// is shown by then; a burst of changes settles once
    private func settleSelection() {
        settleTask?.cancel()
        guard swipeOrigin == nil else { return }
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            self.settleTask = nil
            guard let active = self.selectedTab else { return self.offerHandoff() }
            // a tab a lock hides is probed, and told to extensions, once its space opens and settles again
            if !active.isLockedAway {
                active.probeReaderAvailability()
                if active !== self.settledTab {
                    ExtensionManager.shared.tabDidActivate(active, previous: self.settledTab)
                    self.settledTab = active
                }
            }
            self.offerHandoff()
        }
    }

    /// ⌘T; a Scout window has no tab strip, so it ignores it
    func requestNewTab() {
        guard kind != .scout, !asksToUnlock() else { return }
        // a manager with no window has no bar on screen to close
        if isCommandBarVisible, !Self.newTabOpensPage, BrowserWindows.shared.window(of: self) != nil {
            addressBarOrigin = nil
            isCommandBarVisible = false
        } else {
            openNewTab()
        }
    }

    /// a new tab as the owner chose: the command bar, or a page (an extension's new tab
    /// page when one is on) with its address being edited
    func openNewTab() {
        guard Self.newTabOpensPage, kind != .scout else { return openNewTabBar() }
        let page = ExtensionManager.shared.newTabPage(for: self)
        newTab(url: page?.url, configuration: page?.configuration, opensBar: false)
        editAddress()
    }

    /// the command bar, empty, for a new tab
    func openNewTabBar() {
        guard kind != .scout else { return }
        addressBarOrigin = nil
        commandBarEditsAddress = false
        isCommandBarVisible = true
        BrowserTab.prewarmWebProcess()
        let store = dataStore(for: currentSpace)
        // the bar shows first; its new tab starts in this page's process
        DispatchQueue.main.async { BrowserTab.warmPage(in: store) }
    }

    /// what a window on an empty space or a blank page opens with
    func openNewTabBarIfBlank() {
        if selectedTab?.isBlank ?? true, !SpaceLock.shared.isLocked(currentSpace) { openNewTabBar() }
    }

    /// an address being edited belongs to the page it was opened on
    func closeAddressEdit() {
        if commandBarEditsAddress || addressBarOrigin != nil { isCommandBarVisible = false }
    }

    /// ⌘L or a click on the url pill: the command bar on the page's address,
    /// grown out of the sidebar's pill, or centred like ⌘T under the toolbar
    func editAddress() {
        guard kind != .scout, !asksToUnlock() else { return }
        // a developer page's address grows where it sits, toolbar or not
        let inBar = BrowserToolbar.isShown && unlockedContentTab?.isDevPage != true
        if isCommandBarVisible {
            if inBar { commandBarEditsAddress = true }
            commandBarFocusRequest += 1
            return
        }
        if inBar {
            commandBarEditsAddress = true
        } else {
            addressBarOrigin = urlPillFrame.flatMap { isInWindow($0) ? $0 : nil } ?? .zero
        }
        isCommandBarVisible = true
    }

    /// `frame`, in window points, is inside the window rather than hidden past either edge with the sidebar
    func isInWindow(_ frame: CGRect) -> Bool {
        frame.maxX > 0 && frame.minX < (BrowserWindows.shared.window(of: self)?.frame.width ?? .infinity)
    }

    @discardableResult
    func newTab(
        url: URL? = nil,
        configuration: WKWebViewConfiguration? = nil,
        select: Bool = true,
        in space: Space? = nil,
        opensBar: Bool = true,
        browsingIn store: WKWebsiteDataStore? = nil,
        byExtension: Bool = false
    ) -> BrowserTab {
        let space = space ?? currentSpace
        // a passed-in configuration comes from window.open / target=_blank and
        // already inherits the opener's jar — keep it. otherwise bind the new tab
        // to the space's
        let config = configuration
            ?? BrowserTab.defaultConfiguration(dataStore: store ?? dataStore(for: space))
        let tab = BrowserTab(configuration: config)
        wire(tab)
        insert(tab, into: space, select: select)
        if let url {
            // a page shown at once mounts first and loads after; a popup's load is WebKit's own
            tab.load(
                url, afterMount: select && configuration == nil && space.id == currentSpace.id && showsPagesNow,
                byExtension: byExtension)
        } else if select, configuration == nil, opensBar {
            openNewTabBar()
        }
        return tab
    }

    /// this window is on screen and mounts pages in its card
    var showsPagesNow: Bool {
        guard kind != .scout, let window = BrowserWindows.shared.window(of: self) else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// `announce` is false for a page extensions already know, a promoted Peek
    func insert(_ tab: BrowserTab, into space: Space, select: Bool, announce: Bool = true) {
        space.tabs.append(tab)
        // a window's own pages are reached through the weak registry, as Scout's are
        if space.id == privateSpace?.id { core.windowLocal.add(tab) }
        space.normalizeTree()
        if announce { ExtensionManager.shared.tabDidOpen(tab) }
        if select { selectedTabID = tab.id }
        scheduleSave()
    }

    /// `wakesSuccessor` false leaves the tab chosen in its place asleep: a batch
    /// wakes whatever it leaves selected once, at the end. `files` false keeps it out of the archive
    func close(_ tab: BrowserTab, act: ClosedAct? = nil, wakesSuccessor: Bool = true, files: Bool = true) {
        // a favourite stays in the grid: closing it sends it back to its home
        if tab.isEssential { return closeAndKeepPinned(tab, act: act) }
        if tab === peekTab { return closePeek() }
        // a Scout window *is* its page: closing the page closes the window
        if kind == .scout, currentSpace.tabs.count == 1, currentSpace.tabs[0] === tab,
            let window = BrowserWindows.shared.window(of: self)
        {
            if !files { filesScoutPage = false }
            leftPages.insert(tab.id)
            return window.performClose(nil)
        }
        if tab.id == selectedTab?.id { closeAddressEdit() }
        let space = self.space(of: tab) ?? currentSpace
        guard let index = space.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        var successor = space.successor(of: tab.id)
        // a pair's last pane, rather than the page another window shows or picked here
        if let pair = space.splitGroup(containing: tab.id), pair.leafCount == SplitGroup.minPanes,
            BrowserWindows.shared.allManagers.contains(where: {
                $0 !== self
                    && ($0.panel(space.id).id == successor
                        || $0.currentSpace.id == space.id && $0.selectedTab(in: space)?.id == successor)
            })
        {
            successor = pair.tabIDs.first { $0 != tab.id }
        }
        let shownHere = selectedTab(in: space)?.id == tab.id
        let shownElsewhere = BrowserWindows.shared.allManagers.filter { $0 !== self && $0.panel(space.id).id == tab.id }
        rememberClosed(tab, from: space, act: act ?? ClosedAct(name: tab.closeTitle))
        detachFromSplit(tab)
        if files { file(tab, from: space, byHand: true) }
        space.tabs.remove(at: index)
        space.closes += 1
        space.normalizeTree()
        SpotlightIndex.forget(.items([tab.id]))
        letGo(of: tab)
        for manager in shownElsewhere { manager.panel(space.id).id = successor }
        if space.selectedTabID == tab.id || shownHere {
            if shownHere { setSelectedTab(successor, in: space) } else { space.selectedTabID = successor }
            if wakesSuccessor { space.selectedTab?.activateIfNeeded() }
            settleSelection()
        }
        scheduleSave()
    }

    /// a link dropped into the sidebar: a background tab at the drop position,
    /// pinned when it landed in the pinned section
    @discardableResult
    func addTab(from url: URL, to container: SidebarContainer, at index: Int) -> BrowserTab {
        // a new tab is no move to take back
        layoutDepth += 1
        defer { layoutDepth -= 1 }
        let tab = newTab(url: url, select: false)
        moveTab(tab, to: container, at: index)
        return tab
    }

    /// ⌘W; an open Peek closes first. an open pinned tab goes dormant and keeps its pin, which only ✕ or the
    /// context menu deletes
    func closeSelectedTab() {
        if peekTab != nil { return closePeek() }
        guard !asksToUnlock(), let selectedTab else { return }
        if selectedTab.isPinned, selectedTab.pendingURL == nil {
            if let group = currentSpace.splitGroup(containing: selectedTab.id) {
                requestClose(group, keepingPin: true)
            } else {
                requestClose(selectedTab, keepingPin: true)
            }
        } else {
            requestClose(selectedTab)
        }
    }

    /// a locked space on screen with no favourite open, or `overFavourite`: asks the owner to open it, and the caller acts on nothing
    func asksToUnlock(overFavourite: Bool = false) -> Bool {
        guard overFavourite || activeEssentialID == nil, SpaceLock.shared.isLocked(currentSpace) else { return false }
        let space = currentSpace
        Task { await SpaceLock.shared.unlock(space) }
        return true
    }

    /// the sidebar tab row or favourite under the pointer
    @ObservationIgnored weak var hoveredRow: BrowserTab?
    /// the card's pages, where a swipe's peek shows those it heads for, a split's panes included
    @ObservationIgnored weak var pageStack: PageStackView?

    func hoverRow(_ tab: BrowserTab, _ hovering: Bool) {
        if hovering { hoveredRow = tab } else if hoveredRow === tab { hoveredRow = nil }
    }

    /// what a sidebar row's close button does: an open pinned tab closes and keeps its pin
    func closeRow(_ tab: BrowserTab) {
        requestClose(tab, keepingPin: tab.isPinned && tab.pendingURL == nil)
    }

    /// a middle click on the sidebar closes the hovered row as its close button would; a favourite goes home
    func closeHoveredRow() {
        guard let tab = hoveredRow, allTabs.contains(where: { $0 === tab }) else { return }
        closeRow(tab)
    }

    /// `close` / `closeAndKeepPinned` once the page's `beforeunload` allows it. A page whose
    /// prompt appears is brought on screen (see `BrowserTab`); one that never answers closes after 3s
    func requestClose(_ tab: BrowserTab, keepingPin: Bool = false, act: ClosedAct? = nil) {
        let close = { [weak self, weak tab] in
            guard let self, let tab else { return }
            if keepingPin { closeAndKeepPinned(tab, act: act) } else { self.close(tab, act: act) }
        }
        // its question is up already, and the answer decides
        if tab.pendingDialog?.kind == .leaveConfirm { return focus(tab) }
        if tab.tryClose() { return close() }
        onceLeft(tab, close)
    }

    /// runs `close` when `tab`, just asked to close, lets go; never if the user stays
    private func onceLeft(_ tab: BrowserTab, _ close: @escaping () -> Void) {
        tab.onConfirmedClose = close
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak tab, stays = tab.stays] in
            guard let tab, tab.stays == stays, tab.pendingDialog == nil, let pending = tab.onConfirmedClose else { return }
            tab.onConfirmedClose = nil
            pending()
        }
    }

    /// whether this Scout or incognito window can close now. false: a page has yet to answer its `beforeunload`,
    /// and the window closes once every page has let go, one asked at a time
    func mayClose(_ window: NSWindow) -> Bool {
        let pages = [peekTab].compactMap { $0 } + (privateSpace?.tabs ?? [])
        if let asking = pages.first(where: { $0.onConfirmedClose != nil }) {
            showToAsk(asking)
            return false
        }
        guard let page = pages.first(where: { !leftPages.contains($0.id) && !$0.tryClose() }) else { return true }
        leftPages.insert(page.id)
        onceLeft(page) { [weak window] in window?.performClose(nil) }
        return false
    }

    /// brings `tab` on screen for its leave prompt, out from under a Peek the closing window has already asked
    func showToAsk(_ tab: BrowserTab) {
        if leftPages.contains(tab.id), tab !== peekTab { closePeek() }
        focus(tab)
    }

    /// the user stays on a page: a window closing for it stays too, and asks afresh next time
    func stayOnPage() {
        leftPages = []
        filesScoutPage = true
    }

    /// every pane of a split; `keepingPin` sleeps a pinned split's open panes
    /// at their pins and leaves the split whole
    func requestClose(_ group: SplitGroup, keepingPin: Bool = false) {
        let panes = currentSpace.tabs(in: group)
        let act = ClosedAct(name: !keepingPin && panes.first?.isPinned == true ? "Archive Pinned Split" : "Close Split")
        for pane in panes where !keepingPin || !pane.isDormantPin {
            requestClose(pane, keepingPin: keepingPin, act: act)
        }
    }

    /// ⌘⇧P: pop the focused tab's video into the mini-player, or put it back
    func togglePictureInPicture() {
        guard let tab = unlockedContentTab else { return }
        miniPlayer.toggle(tab)
    }

    // MARK: - Tidy tab titles

    /// ask the on-device model for a short name for a pinned tab or favourite
    /// whose title is a mouthful; never touches a tab you named yourself
    private func tidyTitle(for tab: BrowserTab, url: URL, title: String) {
        guard tab.isPinned || tab.isEssential else { return }
        guard Addons.canRun(IntelligenceKeys.tidyTitles, inPrivate: tab.isPrivate) else {
            tidyBreadcrumb("skip (switch/readiness) \(url.host() ?? "?")")
            return
        }
        guard tab.customName == nil else {
            tidyBreadcrumb("skip (custom name set) \(url.host() ?? "?")")
            return
        }
        guard !title.isEmpty, let key = TabNameStore.key(url) else { return }

        // a loading page's title churns, so ask once it holds still for 1.2s, per
        // tab; a page already loaded asks at once
        let settledAlready = !tab.isLoading && tab.title == title
        tidyDebounce[tab.id]?.cancel()
        tidyDebounce[tab.id] = Task { [weak self, weak tab] in
            if !settledAlready { try? await Task.sleep(for: .milliseconds(1200)) }
            guard !Task.isCancelled, let self, let tab else { return }
            self.tidyDebounce[tab.id] = nil
            // ask about the title as it stands NOW, not as it was 1.2s ago
            let settled = Self.normalisedTitle(tab.title)
            guard !settled.isEmpty, settled != "New Tab" else { return }
            // already named from this exact title, in this launch or an earlier one
            guard TabNameStore.shared.generatedFrom(for: url) != settled else {
                self.tidyBreadcrumb("already named from this title")
                return
            }
            let request = "\(key)\u{1F}\(settled)"
            guard !self.tidyRequested.contains(request) else { return }
            self.tidyRequested.insert(request)
            self.tidyBreadcrumb("asking for: \(settled.prefix(60))")

            // the page's own text, read from the DOM on device, so a title like
            // "Pricing" can be named after whose it is
            let context = await PageText.summaryContext(from: tab.webView)

            // the site's own name suits its front page only
            let isFrontPage = url.path().isEmpty || url.path() == "/"
            var name = await Addons.intelligence?.tidyTitle(
                pageTitle: settled, host: url.host() ?? "", context: context,
                isFrontPage: isFrontPage)
            // the model sometimes declines under back-to-back load
            if name == nil {
                try? await Task.sleep(for: .milliseconds(600))
                name = await Addons.intelligence?.tidyTitle(
                    pageTitle: settled, host: url.host() ?? "", context: context,
                    isFrontPage: isFrontPage)
            }
            // an answer that doesn't land leaves its title askable once more, when the tab shows it again
            let again = { if self.tidyRetried.insert(request).inserted { self.tidyRequested.remove(request) } }
            guard let name else {
                again()
                self.tidyBreadcrumb("model declined twice for: \(settled.prefix(40))")
                return
            }
            // pages rewrite their own url while the model thinks, so the tab need
            // only still be at the name key
            guard TabNameStore.key(tab.url ?? tab.pendingURL) == key else {
                again()
                self.tidyBreadcrumb("tab left \(key) before '\(name)' arrived")
                return
            }
            // an answer counts only for the title the tab shows now
            guard Self.normalisedTitle(tab.title) == settled else {
                again()
                self.tidyBreadcrumb("title moved on before '\(name)' landed")
                return
            }
            TabNameStore.shared.setGenerated(name, from: settled, for: url)
            self.tidyBreadcrumb("named: \(name)")
        }
    }

    /// in-flight debounced rename work, one slot per tab
    @ObservationIgnored private var tidyDebounce: [UUID: Task<Void, Never>] = [:]
    /// `title` without the leading unread counts, like "(14) ", that sites add
    /// and drop as notifications arrive
    static func normalisedTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let match = text.range(of: unreadPrefix, options: .regularExpression) {
            text.removeSubrange(match)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let unreadPrefix = "^\\(\\d+\\)\\s*"

    /// the count a title's leading "(n)" announces; nil for none or zero
    static func unreadCount(in title: String) -> Int? {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.range(of: unreadPrefix, options: .regularExpression),
            let count = Int(text[match].filter(\.isNumber)), count > 0
        else { return nil }
        return count
    }
    /// (name key, title) pairs already asked about, so a page that settles on
    /// the same title twice doesn't queue a second model call
    @ObservationIgnored private var tidyRequested: Set<String> = []
    /// pairs whose answer didn't land and that were let back into the asking once
    @ObservationIgnored private var tidyRetried: Set<String> = []

    /// the tidy pipeline's last 40 decisions, in memory only; ARTEMIS_DIAG=ai prints it
    @ObservationIgnored private(set) var tidyTrail: [String] = []
    private func tidyBreadcrumb(_ line: String) {
        tidyTrail.append(line)
        if tidyTrail.count > 40 { tidyTrail.removeFirst(tidyTrail.count - 40) }
        debugLog("tidy: \(line)")
    }

    /// ask for a tidy name now, from the title the page already has: a page
    /// pinned after loading sees no further title change to trigger `tidyTitle`
    func requestTidyName(for tab: BrowserTab) {
        guard !tab.isPrivate else { return }
        guard let url = tab.url ?? tab.lastAttemptedURL else { return }
        tidyTitle(for: tab, url: url, title: tab.title)
    }

    /// name a tab yourself; an empty name drops the model's name too
    func rename(_ tab: BrowserTab, to name: String?) {
        guard !tab.isPrivate else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return usePageTitle(for: tab) }
        guard trimmed != tab.customName else { return }
        registerName(of: tab, as: "Rename Tab")
        tab.customName = trimmed
        scheduleSave()
    }

    /// drop both names for this tab and show the page's own title again
    func usePageTitle(for tab: BrowserTab) {
        guard !tab.isPrivate else { return }
        let page = tab.url ?? tab.pendingURL
        guard tab.customName != nil || TabNameStore.shared.generated(for: page) != nil else { return }
        registerName(of: tab, as: "Use Page Title")
        tab.customName = nil
        TabNameStore.shared.clearGenerated(for: page)
        scheduleSave()
    }

    /// ⌘Z for a tab's names: puts back both, and registers the rename again as the redo
    private func registerName(of tab: BrowserTab, as action: String) {
        let old = tab.customName
        let page = tab.url ?? tab.pendingURL
        let generated = TabNameStore.shared.generated(for: page).map { ($0, TabNameStore.shared.generatedFrom(for: page)) }
        // by id: a close and its undo bring the tab back as a new object
        let id = tab.id
        undo.registerUndo(withTarget: self) { manager in
            guard let tab = manager.allTabs.first(where: { $0.id == id }) else { return }
            let new = tab.customName
            manager.undo.registerUndo(withTarget: manager) { manager in
                guard let tab = manager.allTabs.first(where: { $0.id == id }) else { return }
                if let new { manager.rename(tab, to: new) } else { manager.usePageTitle(for: tab) }
            }
            manager.undo.setActionName(action)
            tab.customName = old
            if let generated { TabNameStore.shared.setGenerated(generated.0, from: generated.1, for: page) }
            manager.scheduleSave()
        }
        undo.setActionName(action)
    }

    // MARK: - Full-text index

    /// add the page's text to the local search index when that's on, 1.5s after
    /// the load, walking the DOM since `innerText` forces a layout
    private func indexPageText(_ tab: BrowserTab, into index: FullTextIndex, url: URL) {
        guard UserDefaults.standard.bool(forKey: FullTextIndex.enabledKey), !tab.isPrivate else { return }
        guard let scheme = url.scheme, scheme == "http" || scheme == "https" else { return }
        Task { [weak tab] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let tab, tab.url == url, !tab.isBare else { return }
            guard let text = await PageText.extract(from: tab.webView), !tab.isBare else { return }
            await index.record(url: url, title: tab.title, body: text)
        }
    }

    static let lockablePageTextPurgedKey = "pageTextLockablePurged"

    /// at launch: erases the page text an earlier run still owed, and once per install drops text indexed from a space
    /// that now asks for Touch ID
    func purgeLockablePageText() async {
        for profile in profiles { await profile.pageIndex.eraseSaved() }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.lockablePageTextPurgedKey) else { return }
        let lockable = Set(spaces.lazy.filter(\.requiresUnlock).map(\.id))
        if !lockable.isEmpty {
            for profile in profiles { await profile.forgetPageText(visitedIn: lockable) }
        }
        defaults.set(true, forKey: Self.lockablePageTextPurgedKey)
    }

    // MARK: - Recently closed

    /// put a tab on the closed stack on its way out, as part of `act`, before it leaves its split.
    /// no space means a favourite leaving its profile's grid
    private func rememberClosed(_ tab: BrowserTab, from space: Space?, act: ClosedAct, sleeps: Bool = false) {
        // incognito leaves no trace, the undo stack included
        guard !tab.isPrivate else { return }
        guard let url = tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL else { return }
        if let group = space?.splitGroup(containing: tab.id), !act.splits.contains(where: { $0.id == group.id }) {
            act.splits.append(
                .init(id: group.id, root: group.root, linkSourceID: group.linkSourceID, linkTargetID: group.linkTargetID))
        }
        let grid = space == nil ? profiles.first { $0.essentials.contains { $0.id == tab.id } } : nil
        let gridHome = grid.flatMap { grid in
            currentSpace.profileID == grid.id ? currentSpace : spaces.first { $0.profileID == grid.id }
        }
        guard let home = space ?? gridHome ?? spaces.first
        else { return }
        // read the slot while the tree still holds the tab — the caller removes
        // it right after
        let container = space?.parent(of: .tab(tab.id))
        let slot = grid.map { $0.essentials.firstIndex { $0.id == tab.id } ?? 0 }
            ?? container.flatMap { home.entries(in: $0).firstIndex(of: .tab(tab.id)) } ?? 0
        closedTabs.insert(
            ClosedTab(
                id: tab.id,
                url: url,
                title: tab.title.isEmpty ? url.host() ?? url.absoluteString : tab.title,
                spaceID: home.id,
                folderID: { if case .folder(let id) = container { id } else { nil } }(),
                folderName: {
                    if case .folder(let id) = container { home.folder(id)?.name } else { nil }
                }(),
                index: slot,
                isPinned: tab.isPinned,
                pinnedURL: tab.pinnedURL,
                customName: tab.customName,
                // WebKit's session blob: reopening replays the page's back/forward
                // list and scroll position instead of starting a fresh load
                interactionState: tab.persistableInteractionState,
                closedAt: Date(),
                act: act,
                profileID: grid?.id,
                sleeps: sleeps,
                browsedAs: tab.profileID,
                hasOwnProfile: overrideStore(of: tab) != nil,
                keepsLoaded: tab.keepsLoaded,
                homeLanding: tab.homeLanding),
            at: 0)
        if tab.hasLivePage {
            closedTabs[0].closing = tab
            tab.onLastState = { [weak self, id = tab.id] state in
                guard let self, let at = closedTabs.firstIndex(where: { $0.id == id && $0.act === act }) else { return }
                closedTabs[at].interactionState = state
            }
        }
        if !act.isRegistered { registerReopen(act) }
        // the stack drops whole acts, oldest first, and never the one in progress
        while closedTabs.count > Self.closedTabLimit, let last = closedTabs.last, last.act !== act {
            closedTabs.removeAll { $0.act === last.act }
            closedFolders.removeAll { $0.act === last.act }
            forget(last.act)
        }
    }

    /// ⌘Z for a close: reopens the whole act, unless ⇧⌘T got there first
    private func registerReopen(_ act: ClosedAct) {
        act.isRegistered = true
        // the handler holds the act: an undo manager never retains its target
        undo.registerUndo(withTarget: act) { [weak self, act] _ in
            guard let self else { return }
            let from = closedTabs.filter { $0.act === act }.compactMap(\.lockSpaceID)
                + closedFolders.filter { $0.act === act }.map(\.spaceID)
            guard let space = from.lazy.compactMap({ self.owner(of: $0) }).first else {
                _ = reopen(act: act)
                return
            }
            reopenPastOwner(act, from: space)
        }
        undo.setActionName(act.name)
    }

    /// ⌘Z or ⇧⌘Z past the owner: the opposite step stands at once, the act comes back behind it
    /// once they unlock, and a refusal puts the step back as it was, or drops it once the act is spent
    private func reopenPastOwner(_ act: ClosedAct, from space: Space) {
        let pending = PendingReopen()
        let step = (undo as? BrowserUndo)?.takingStep
        // the handler holds the pending step: an undo manager never retains its target
        undo.registerUndo(withTarget: pending) { [weak self, pending] _ in
            pending.settled = true
            guard let self else { return }
            if let again = pending.again {
                again(self)
            } else if isClosed(act) {
                registerReopen(act)
            }
        }
        undo.setActionName(act.name)
        Task { [weak self] in
            let open = await SpaceLock.shared.unlock(space, again: true)
            guard let self, !pending.settled else { return }
            if open { reopen(act: act, behind: pending) }
            guard pending.again == nil else { return }
            if let step, isClosed(act) {
                (undo as? BrowserUndo)?.putBack(step)
            } else {
                undo.removeAllActions(withTarget: pending)
            }
        }
    }

    /// ⌘Z reaches into a locked space only once the owner unlocks it
    private func afterUnlock(_ spaces: [Space], _ act: @escaping () -> Void) {
        guard let space = spaces.first(where: SpaceLock.shared.isLocked) else { return act() }
        Task { if await SpaceLock.shared.unlock(space) { act() } }
    }

    /// the space whose owner is asked before what was closed from `id` comes back: it is locked,
    /// or asks for Touch ID and this window shows another
    private func owner(of id: Space.ID) -> Space? {
        guard let space = allSpaces.first(where: { $0.id == id }) else { return nil }
        return SpaceLock.shared.isLocked(space) || space.requiresUnlock && space !== currentSpace ? space : nil
    }

    /// a reopened or trimmed act leaves every window's ⌘Z
    private func forget(_ act: ClosedAct) {
        guard act.isRegistered else { return }
        for stack in everyUndoStack {
            // a stack mid-undo drops entries once it is done; one dropped inside an open group
            // leaves an empty Undo behind, so that waits for the group to close
            if stack.isUndoing || stack.isRedoing {
                DispatchQueue.main.async { stack.removeAllActions(withTarget: act) }
            } else if stack.groupingLevel > 0 {
                Task {
                    if stack.groupingLevel > 0 {
                        for await _ in NotificationCenter.default.notifications(
                            named: .NSUndoManagerDidCloseUndoGroup, object: stack)
                        where stack.groupingLevel == 0 { break }
                    }
                    stack.removeAllActions(withTarget: act)
                    UndoRoute.shared.refresh()
                }
            } else {
                stack.removeAllActions(withTarget: act)
            }
        }
        UndoRoute.shared.refresh()
    }

    /// every window's ⌘Z stack, and the one the next window takes
    private var everyUndoStack: [UndoManager] {
        ([self] + BrowserWindows.shared.allManagers + [BrowserWindows.shared.seed].compactMap { $0 }).map(\.undo)
    }

    /// empty every window's ⌘Z, Settings' included: what it held no longer matches the spaces or
    /// profiles, or names pages a clear took
    func clearAllUndo() {
        for stack in everyUndoStack { stack.removeAllActions() }
        for window in NSApp.windows { window.undoManager?.removeAllActions(withTarget: ProfilesNavigator.shared) }
        UndoRoute.shared.refresh()
    }

    /// drop the closed tabs and folders that match, and any act they leave empty
    func forgetClosed(where matches: (_ spaceID: Space.ID, _ closedAt: Date) -> Bool) {
        let acts = closedTabs.filter { matches($0.spaceID, $0.closedAt) }.map(\.act)
            + closedFolders.filter { matches($0.spaceID, $0.closedAt) }.map(\.act)
        closedTabs.removeAll { matches($0.spaceID, $0.closedAt) }
        closedFolders.removeAll { matches($0.spaceID, $0.closedAt) }
        for act in acts where !closedTabs.contains(where: { $0.act === act }) && !closedFolders.contains(where: { $0.act === act }) {
            forget(act)
        }
    }

    #if ARTEMIS_LAB
        /// drop the newest entry without reopening it, to reach the empty-stack case
        @discardableResult
        func removeFirstForTesting() -> ClosedTab? {
            closedTabs.isEmpty ? nil : closedTabs.removeFirst()
        }
    #endif

    var reopensFolderNext: Bool { folderNext != nil }

    /// ⇧⌘T has something to bring back
    var canReopenClosed: Bool { folderNext != nil || closedTabs.contains(where: reopens) }

    /// what ⇧⌘T brings back next: a folder deleted more recently than the newest tab it can
    /// reopen, and not as part of the same act, comes back on its own
    private var folderNext: ClosedFolder? {
        guard let folder = closedFolders.first(where: { owner(of: $0.spaceID) == nil }) else { return nil }
        let tab = closedTabs.first(where: reopens)
        return folder.closedAt >= (tab?.closedAt ?? .distantPast) && tab?.act !== folder.act ? folder : nil
    }

    /// ⇧⌘T: bring back what you just closed, in the space and at the position it
    /// was closed from
    @discardableResult
    func reopenLastClosedTab() -> BrowserTab? {
        // a folder deleted with nothing in it has no tab to come back with
        if let folder = folderNext { return reopen(act: folder.act) }
        return reopenable.first.flatMap { reopen(act: $0.act) }
    }

    /// the closed stack as ⇧⌘T and the command bar see it: nothing that asks the owner first or whose
    /// profile is gone, and a pin or favourite that only slept while it still is one, still asleep
    var reopenable: [ClosedTab] { closedTabs.filter(reopens) }

    private func reopens(_ closed: ClosedTab) -> Bool {
        closed.lockSpaceID.flatMap(owner(of:)) == nil && hasProfile(closed) && (TabProfiles.isOn || !losesProfile(closed))
            && (!closed.sleeps || allTabs.contains { $0.id == closed.id && ($0.isPinned || $0.isEssential) && $0.pendingURL != nil })
    }

    private func hasProfile(_ closed: ClosedTab) -> Bool {
        (closed.profileID ?? closed.browsedAs).map { core.profile($0) != nil } ?? true
    }

    /// its space is gone, and the one it would land in browses as another profile
    private func losesProfile(_ closed: ClosedTab) -> Bool {
        closed.profileID == nil && !closed.sleeps && !spaces.contains { $0.id == closed.spaceID }
            && closed.browsedAs.map { $0 != currentSpace.profileID } == true
    }

    /// bring back every tab and folder `act` closed. it leaves ⌘Z either way, and
    /// ⌘Z then closes them again
    @discardableResult
    func reopen(act: ClosedAct, behind pending: PendingReopen? = nil) -> BrowserTab? {
        let shape = closedFolders.first { $0.act === act }
        let records = closedTabs.filter { $0.act === act }
        guard shape != nil || !records.isEmpty else { return nil }
        // the folders they were filed in go back first, so they have somewhere to land
        if let shape { restore(shape) }
        closedFolders.removeAll { $0.act === act }
        // newest first: each slot was read once the act's earlier closes had left,
        // so only the reverse order puts every tab back beside its old neighbours
        let reopened = records.compactMap(reopenTab)
        let asleep = records.filter { closed in closed.sleeps && reopened.contains { $0.id == closed.id } }.map(\.id)
        for split in act.splits { retile(split) }
        forget(act)
        let name = pending != nil || undo.isUndoing || undo.isRedoing ? act.name
            : shape == nil ? "Reopen Closed Tab" : "Reopen Closed Folder"
        let ids = reopened.map(\.id)
        let folder = shape?.nodes.first?.id, home = shape?.spaceID
        let archives = act.archives
        let again = { (manager: TabManager) in
            manager.afterUnlock(manager.allSpaces.filter { $0.id == home || $0.tabs.contains { ids.contains($0.id) } }) {
                manager.closeAgain(ids, folder: folder, asleep: asleep, as: ClosedAct(name: name, archives: archives))
            }
        }
        if let pending {
            pending.again = again
        } else {
            undo.registerUndo(withTarget: self, handler: again)
            undo.setActionName(name)
        }
        return reopened.last
    }

    /// a split a close took panes from, tiled again over whichever of its panes are open
    private func retile(_ split: ClosedAct.Split) {
        guard let space = allSpaces.first(where: { space in space.tabs.contains { split.root.contains($0.id) } })
        else { return }
        let live = space.splitGroups.first { $0.id == split.id }
        let joined = live?.tabIDs.filter { !split.root.contains($0) } ?? []
        let group = live ?? SplitGroup(id: split.id, root: split.root)
        group.root = split.root
        group.linkSourceID = split.linkSourceID
        group.linkTargetID = split.linkTargetID
        // a pane gone since, or tiled elsewhere since, stays out
        for id in group.tabIDs
        where !space.tabs.contains(where: { $0.id == id })
            || space.splitGroups.contains(where: { $0 !== group && $0.contains(id) })
        {
            group.removeLeaf(id)
        }
        // a pane that joined since the close stays, up to the cap
        for id in joined where group.leafCount < SplitGroup.maxPanes { group.appendLeaf(id) }
        space.splitGroups.removeAll { $0 === group }
        if group.leafCount >= SplitGroup.minPanes { space.splitGroups.append(group) }
        regroupContiguous(in: space)
        scheduleSave()
    }

    /// what a reopen brought back, closed again as one act: the folder when there was one; the `asleep`
    /// pins and favourites only sleep again
    private func closeAgain(
        _ ids: [BrowserTab.ID], folder: TabFolder.ID?, asleep: [BrowserTab.ID] = [], as act: ClosedAct
    ) {
        if let folder, let held = allSpaces.lazy.compactMap({ $0.folder(folder) }).first {
            return closeFolder(held, act: act)
        }
        for tab in allTabs where asleep.contains(tab.id) { closeAndKeepPinned(tab, act: act) }
        let tabs = allTabs.filter { ids.contains($0.id) && !asleep.contains($0.id) }
        for tab in tabs where tab.isEssential { removeEssential(tab, act: act) }
        for space in allSpaces {
            let doomed = tabs.filter { tab in space.tabs.contains { $0 === tab } }
            guard !doomed.isEmpty else { continue }
            if act.archives {
                archiveAndClose(doomed, in: space, act: act)
            } else {
                for tab in doomed { close(tab, act: act, wakesSuccessor: false) }
            }
        }
        prepareCurrentSpace()
    }

    /// reopen one closed tab, whatever act it was part of
    @discardableResult
    func reopen(_ closed: ClosedTab) -> BrowserTab? {
        let tab = reopenTab(closed)
        forgetIfSpent(closed.act)
        return tab
    }

    /// a pin or favourite woken some other way has nothing left on the stack to wake
    func forgetSleep(of id: BrowserTab.ID) {
        let acts = closedTabs.filter { $0.id == id && $0.sleeps }.map(\.act)
        closedTabs.removeAll { $0.id == id && $0.sleeps }
        acts.forEach(forgetIfSpent)
    }

    private func forgetIfSpent(_ act: ClosedAct) {
        if !isClosed(act) { forget(act) }
    }

    private func isClosed(_ act: ClosedAct) -> Bool {
        closedTabs.contains { $0.act === act } || closedFolders.contains { $0.act === act }
    }

    private func reopenTab(_ closed: ClosedTab) -> BrowserTab? {
        closedTabs.removeAll { $0.id == closed.id }
        let strays = losesProfile(closed)
        guard hasProfile(closed), TabProfiles.isOn || !strays else { return nil }
        if closed.sleeps {
            guard let kept = allTabs.first(where: { $0.id == closed.id }), kept.isPinned || kept.isEssential
            else { return nil }
            // showing one pane of a slept split wakes them all, so each takes its page back first
            for record in [closed] + closedTabs.filter({ $0.act === closed.act && $0.sleeps }) {
                guard let tab = allTabs.first(where: { $0.id == record.id }), tab.pendingURL != nil else { continue }
                tab.adopt(interactionState: record.interactionState)
                tab.hasUnsavedState = true
            }
            focus(kept)
            return kept
        }
        // the tab takes its own id back, so what ⌘Z holds about where it sat still names it
        let id = allTabs.contains { $0.id == closed.id } ? UUID() : closed.id
        if let profileID = closed.profileID {
            guard let profile = core.profile(profileID) else { return nil }
            let tab = BrowserTab(id: id, restoring: closed.url, pinned: false, dataStore: profile.dataStore)
            tab.isEssential = true
            tab.pinnedURL = closed.pinnedURL ?? closed.url
            tab.homeLanding = closed.homeLanding
            tab.keepsLoaded = closed.keepsLoaded
            tab.customName = closed.customName
            tab.adopt(restoredTitle: closed.title)
            tab.adopt(interactionState: closed.interactionState)
            wire(tab)
            tab.prefetchFavicon()
            profile.essentials.insert(tab, at: min(closed.index, profile.essentials.count))
            ExtensionManager.shared.tabDidOpen(tab)
            // back in the space it was removed from, while that space is still its profile's
            if currentSpace.profileID != profileID,
                let home = spaces.first(where: { $0.id == closed.spaceID && $0.profileID == profileID })
            {
                selectSpace(home)
            }
            focus(tab)
            scheduleSave()
            return tab
        }
        // the space it came from, unless that space is gone too
        let space = spaces.first { $0.id == closed.spaceID } ?? currentSpace
        if space.id != selectedSpaceID { selectSpace(space) }

        let own = (closed.hasOwnProfile || strays) && TabProfiles.isOn ? core.profile(closed.browsedAs)?.dataStore : nil
        let tab = BrowserTab(
            id: id, configuration: BrowserTab.defaultConfiguration(dataStore: own ?? dataStore(for: space)))
        tab.isPinned = closed.isPinned
        tab.pinnedURL = closed.pinnedURL
        tab.homeLanding = closed.homeLanding
        tab.keepsLoaded = closed.keepsLoaded
        tab.customName = closed.customName
        wire(tab)
        space.tabs.append(tab)
        // back into the folder it was filed in, rebuilding that folder if the
        // close took it too (undoing "close folder" gets the folder back)
        var container: SidebarContainer = .section(closed.isPinned ? .pinned : .today)
        if let folderID = closed.folderID {
            if space.folder(folderID) == nil {
                let folder = TabFolder(id: folderID, name: closed.folderName ?? "Folder")
                space.folders.append(folder)
                space.insertEntry(.folder(folderID), into: container, at: space.entries(in: container).count)
            }
            container = .folder(folderID)
        }
        space.insertEntry(.tab(tab.id), into: container, at: closed.index)
        space.normalizeTree()
        // what the close filed in the archive is open again
        core.profile(of: space).archive.forget { $0.id == closed.id }
        ExtensionManager.shared.tabDidOpen(tab)
        selectedTabID = tab.id

        if let closing = closed.closing, closing.closingPage != nil {
            Task { bringBack(closed.url, state: await closing.lastState(), in: tab) }
        } else {
            bringBack(closed.url, state: closed.interactionState, in: tab)
        }
        scheduleSave()
        return tab
    }

    private func bringBack(_ url: URL, state: Any?, in tab: BrowserTab) {
        if let state = SecretText.cleaned(state) {
            // assigning the session blob *is* the navigation — WebKit replays the
            // entry rather than starting a fresh load, so the page comes back
            // where you left it
            tab.webView.interactionState = state
            // …unless WebKit declines a stale blob, in which case fall back to an
            // ordinary load so the tab never comes back blank
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tab] in
                guard let tab, tab.webView.url == nil, !tab.webView.isLoading else { return }
                tab.load(url)
            }
        } else {
            tab.load(url)
        }
    }

    // MARK: - Site permissions

    /// the first queued question from a page this window has on screen, its Peek's aside; a
    /// background tab's waits until it is shown. the queue is shared by every window
    var currentPermissionRequest: PermissionRequest? {
        permissionQueue.first { shows($0.tabID) && !isPeek($0.tabID) }
    }

    /// the open Peek's own question, drawn on the Peek
    var peekPermissionRequest: PermissionRequest? {
        permissionQueue.first { isPeek($0.tabID) }
    }

    /// an outside agent's saved fill the user hasn't answered, over a page this window has on screen
    var currentAgentFill: AgentFillRequest? {
        AgentBridge.shared.fills.first { !$0.isAnswered && shows($0.tabID) && !isPeek($0.tabID) }
    }

    /// the same for the open Peek, drawn on the Peek
    var peekAgentFill: AgentFillRequest? {
        AgentBridge.shared.fills.first { !$0.isAnswered && isPeek($0.tabID) }
    }

    private func isPeek(_ id: BrowserTab.ID?) -> Bool { id != nil && id == peekTab?.id }

    /// a locked space's own page asks nothing on screen until the space opens
    func shows(_ id: BrowserTab.ID?) -> Bool {
        guard let id else { return kind == .main }
        return onScreenTabIDs.contains(id)
            && !(SpaceLock.shared.isLocked(currentSpace) && currentSpace.tabs.contains { $0.id == id })
    }

    /// the remembered answer to all of `permissions`; one "no" is a no, so a page that asked
    /// for camera *and* microphone doesn't get half of it
    private static func remembered(
        _ permissions: [SitePermission], origin: String, in store: SitePermissionStore, ephemeral: Bool
    ) -> PermissionDecision? {
        let decisions = permissions.map { store.decision(for: origin, $0, ephemeral: ephemeral) }
        guard decisions.allSatisfy({ $0 != nil }) else { return nil }
        return decisions.contains(.deny) ? .deny : .allow
    }

    /// A page asked for something. Answer from memory if this site has been
    /// asked before, otherwise put the question to the user; a question already
    /// waiting from the same page gets the one answer
    func requestPermission(
        _ permissions: [SitePermission], origin: String, tab: BrowserTab?,
        decide: @escaping (PermissionDecision) -> Void
    ) {
        let isEphemeral = tab?.isPrivate ?? false
        let store = tab?.sitePermissions ?? currentProfile.sitePermissions
        if let decision = Self.remembered(permissions, origin: origin, in: store, ephemeral: isEphemeral) {
            return decide(decision)
        }
        if let tab, let task = AgentBridge.shared.task(of: tab.id), task.isWorking, task.turnTabs.contains(tab.id) {
            let what = permissions.map(\.request).formatted(.list(type: .and))
            Task { decide(await task.permit(what, from: origin, tabID: tab.id) ? .allow : .deny) }
            return
        }
        if let waiting = permissionQueue.first(where: {
            $0.tabID == tab?.id && $0.origin == origin && $0.permissions == permissions
        }) {
            return waiting.alsoAnswer(decide)
        }
        permissionQueue.append(
            PermissionRequest(
                origin: origin, permissions: permissions, tabID: tab?.id, store: store,
                isEphemeral: isEphemeral, respond: decide))
    }

    /// answer `request`, or nothing once it no longer waits on this window's screen. `remember` is the
    /// "don't ask again for this site" case — an unremembered answer covers this request only
    func answer(_ request: PermissionRequest, _ decision: PermissionDecision, remember: Bool) {
        guard shows(request.tabID), let index = permissionQueue.firstIndex(where: { $0 === request }) else { return }
        permissionQueue.remove(at: index)
        if remember {
            for permission in request.permissions {
                request.store.set(decision, for: request.origin, permission, ephemeral: request.isEphemeral)
            }
        }
        request.answer(decision)
        guard remember else { return }
        // the site's other waiting questions that this answer now settles
        let settled = permissionQueue.compactMap { queued in
            Self.remembered(queued.permissions, origin: queued.origin, in: queued.store, ephemeral: queued.isEphemeral)
                .map { (queued, $0) }
        }
        permissionQueue.removeAll { queued in settled.contains { $0.0 === queued } }
        for (queued, decision) in settled { queued.answer(decision) }
    }

    /// what a tab removed for good still holds: pending permission and dialog callbacks,
    /// the mini-player, its saved page state, extensions' view of it, any window's selection
    func letGo(of tab: BrowserTab) {
        abandonQuestions(of: tab)
        miniPlayer.exitIfActive(for: tab)
        tab.retire()
        tab.stopLoading()
        TabStateStore.remove(tab.id)
        ExtensionManager.shared.tabDidClose(tab)
        for manager in BrowserWindows.shared.allManagers { manager.forgetSelection(of: tab.id) }
    }

    /// a page going away takes its unanswered questions and its notifications with
    /// it — WebKit is still holding a handler for each question, and it has to be called
    private func abandonQuestions(of tab: BrowserTab) {
        denyPermissions(of: tab)
        WebNotifications.shared.forgetPage(in: tab.id)
        PasskeyBridge.shared.answer(nil, for: tab.id)
        tab.abandonDialog()
    }

    /// the document that asked is gone: a new main-frame page never inherits its questions
    func denyPermissions(of tab: BrowserTab) {
        let doomed = permissionQueue.filter { $0.tabID == tab.id }
        if !doomed.isEmpty { permissionQueue.removeAll { $0.tabID == tab.id } }
        for request in doomed { request.abandon() }
        AgentBridge.shared.task(of: tab.id)?.denyPermissions(for: tab.id)
        for fill in AgentBridge.shared.fills where fill.tabID == tab.id { fill.answer(nil) }
    }

    // MARK: - Peek / Glance

    /// open `url` in the floating Peek preview (⇧-click a link). reuses an open preview of the
    /// same space and jar. born in `opener`'s jar, else its space's, so logins carry over.
    func peek(_ url: URL, from opener: BrowserTab? = nil) {
        let space = opener.flatMap(space(of:)) ?? currentSpace
        let store = overrideStore(of: opener) ?? dataStore(for: space)
        if let existing = peekTab, opener === existing || peekSpace === space && existing.dataStore === store {
            // a repeat of the open link must not restart its page
            if existing.url != url, existing.lastAttemptedURL != url { existing.load(url) }
            return
        }
        closePeek()
        peekSpace = space
        let tab = BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: store))
        wire(tab)
        core.windowLocal.add(tab)
        // before the load: an extension can't answer a content script whose tab it was never told of
        ExtensionManager.shared.tabDidOpen(tab)
        tab.load(url)
        peekTab = tab
    }

    /// dismiss the Peek preview; its page falls silent and closes
    func closePeek() {
        guard let peek = peekTab else { return }
        if let window = peek.madeWebView?.window, (window.firstResponder as? NSView)?.isDescendant(of: peek.webView) == true {
            DispatchQueue.main.async { [weak self] in self?.selectedTab?.webHost?.focusHostedWebView() }
        }
        abandonQuestions(of: peek)
        miniPlayer.exitIfActive(for: peek)
        peek.retire()
        peek.stopLoading()
        ExtensionManager.shared.tabDidClose(peek)
        core.windowLocal.remove(peek)
        (peekTab, peekSpace) = (nil, nil)
    }

    /// closes the Peek when `tab` is it, a turn later: its web view is still mid-callback
    private func closePeek(openerOf tab: BrowserTab?) {
        guard let tab, tab === peekTab else { return }
        DispatchQueue.main.async { [weak self, weak tab] in
            if let self, let tab, tab === peekTab { closePeek() }
        }
    }

    /// promote the Peek preview into a real tab in the current space. The live page
    /// moves over (scroll, forms, playback) in the space's jar or a profile of its own, else reloads there
    @discardableResult
    func promotePeek(select: Bool = true) -> BrowserTab? {
        guard let peek = peekTab, let url = peek.url ?? peek.lastAttemptedURL else {
            closePeek()
            return nil
        }
        guard peek.dataStore === overrideStore(of: peek) ?? dataStore(for: currentSpace) else {
            closePeek()
            return newTab(url: url, select: select)
        }
        (peekTab, peekSpace) = (nil, nil)
        core.windowLocal.remove(peek)
        insert(peek, into: currentSpace, select: select, announce: false)
        return peek
    }

    /// promote the Peek preview and tile it beside the selected tab, as ⌥-click does
    func splitPeekWithCurrent() {
        guard let promoted = promotePeek(select: false) else { return }
        openBeside(promoted)
    }

    /// where a modified click from this window really opens. A Scout holds one page
    /// and draws no Peek: ⇧ loads in place (nil), its tabs open in the browser proper.
    /// A private page never reaches Scout, and a private Scout's links load in place
    func destination(of click: LinkClick, isPrivate: Bool) -> LinkClick? {
        switch click {
        case .peek where kind == .scout: nil
        case .peek: .peek
        case _ where kind == .scout && isPrivate: nil
        case .scout: isPrivate ? .backgroundTab : .scout
        case .split where kind == .scout: .backgroundTab
        default: click
        }
    }

    /// a link clicked with modifiers held
    func openLink(_ url: URL, as click: LinkClick, from tab: BrowserTab?) {
        guard tab?.mayOpen(url) != false else { return }
        let to = destination(of: click, isPrivate: tab?.isPrivate == true)
        switch to {
        case nil:
            tab?.load(url)
        case .peek:
            peek(url, from: tab)
        case .scout:
            ScoutWindow.open(
                url, like: tab.flatMap(origin(of:)) ?? currentSpace, as: TabProfiles.isOn ? tab?.profileID : nil)
        case .foregroundTab where kind == .scout, .backgroundTab where kind == .scout:
            let profile = tab?.profileID ?? currentSpace.profileID
            if let browser = BrowserWindows.shared.browserScope {
                let space =
                    browser.currentSpace.profileID == profile
                    ? browser.currentSpace : browser.preferredSpace(for: url, in: profile)
                if to == .foregroundTab {
                    browser.adoptIntoBrowser(url, into: space)
                } else {
                    browser.newTab(url: url, select: false, in: space)
                }
            } else {
                // no browser window: one about to register takes the link, else one opens for it
                Task {
                    let host = await BrowserWindows.shared.registeredBrowser() ?? BrowserWindows.shared.seed
                    if let space = host?.preferredSpace(for: url, in: profile) {
                        await Self.openInBrowser(url, into: space, behind: to == .backgroundTab)
                    }
                }
            }
        case .foregroundTab:
            closePeek(openerOf: tab)
            newTab(url: url, select: true, browsingIn: overrideStore(of: tab))
        case .split:
            openBeside(newTab(url: url, select: false, browsingIn: overrideStore(of: tab)))
        case .backgroundTab:
            newTab(url: url, select: false, browsingIn: overrideStore(of: tab))
        }
    }

    /// tile `tab` beside the focused page: another pane when a split is shown,
    /// else a new split. just shows `tab` when there's nothing to pair it with or no room
    func openBeside(_ tab: BrowserTab) {
        guard let current = selectedTab, current.id != tab.id, !current.isEssential,
            !tab.isEssential
        else {
            focus(tab)
            return
        }
        switch displayedSplitGroup {
        case nil: createSplit([current, tab], anchor: current)
        case let group? where group.tabIDs.count < SplitGroup.maxPanes: addToSplit(group, tab: tab)
        default: focus(tab)
        }
    }

    // MARK: - Scout (external links)

    /// open `url` as a real tab in `space`, switching to that space and bringing
    /// the app forward
    func adoptIntoBrowser(_ url: URL, into space: Space) {
        if space.id != selectedSpaceID { selectSpace(space) }
        revealTab(newTab(url: url))
    }

    /// `adoptIntoBrowser` in the front browser window, else one opened on `space`; `behind` only adds the
    /// tab to `space`. False when no window comes
    @discardableResult
    static func openInBrowser(_ url: URL, into space: Space, behind: Bool = false) async -> Bool {
        var browser = await BrowserWindows.shared.registeredBrowser()
        if browser == nil { browser = await Scripting.openWindow(incognito: false, on: space.id) }
        guard let browser else { return false }
        if behind { browser.newTab(url: url, select: false, in: space) } else { browser.adoptIntoBrowser(url, into: space) }
        return true
    }

    /// the space that best fits `url`: a routing rule's, else one already holding
    /// a tab on the same base domain, else the current space. `profile` keeps the
    /// choice among its own spaces, the first standing in for a current one outside it
    func preferredSpace(for url: URL, in profile: Profile.ID? = nil) -> Space {
        func fits(_ space: Space) -> Bool { profile == nil || space.profileID == profile }
        let home = fits(currentSpace) ? currentSpace : spaces.first(where: fits) ?? currentSpace
        if let routed = routedSpace(for: url), fits(routed) { return routed }
        guard let target = Self.baseDomain(of: url) else { return home }
        // the home space wins ties, so an unrelated link stays put
        if spaceHosts(home).contains(target) { return home }
        return spaces.first { fits($0) && spaceHosts($0).contains(target) } ?? home
    }

    /// the space a routing rule sends this url to, if one claims it and still
    /// names a space that exists
    func routedSpace(for url: URL) -> Space? {
        guard let rule = RoutingStore.shared.rule(for: url) else { return nil }
        return spaces.first { $0.id == rule.spaceID }
    }

    /// base domains of every tab a space holds (pinned + today); none while it is locked
    private func spaceHosts(_ space: Space) -> Set<String> {
        guard !SpaceLock.shared.isLocked(space) else { return [] }
        return Set(space.tabs.compactMap { tab in
            (tab.url ?? tab.lastAttemptedURL ?? tab.pinnedURL).flatMap(Self.baseDomain)
        })
    }

    /// the registrable domain, so subdomains group together (`docs.github.com` →
    /// `github.com`, `bbc.co.uk` stays whole); the host itself for an IP or a bare name
    static func baseDomain(of url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        return PasswordStore.registrableDomain(host) ?? host
    }

    /// the pinned/today split is a position as much as a flag: pinning lands at
    /// the foot of the pins, unpinning at the top of Today
    func togglePin(_ tab: BrowserTab) {
        let pin = !tab.isPinned
        guard let space = allSpaces.first(where: { $0.tabs.contains { $0.id == tab.id } }) else {
            tab.isPinned = pin
            tab.pinnedURL = pin ? (tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL) : nil
            if pin { requestTidyName(for: tab) }
            scheduleSave()
            return
        }
        recordingLayout(pin ? "Pin Tab" : "Unpin Tab") {
            moveTab(
                tab, in: space, to: .section(pin ? .pinned : .today),
                at: pin ? space.pinnedEntries.count : 0)
        }
    }

    /// "–" on an open pinned tab or favourite: the page goes dormant at its pinned url
    /// and the tab stays where it is; selection moves off it as a close would
    func closeAndKeepPinned(_ tab: BrowserTab, act: ClosedAct? = nil) {
        guard tab.isPinned || tab.isEssential else { return }
        // ⇧⌘T and ⌘Z wake it back on the page it was on, until it wakes some other way
        if tab.pendingURL == nil || tab.isHibernated {
            rememberClosed(
                tab, from: tab.isEssential ? nil : space(of: tab), act: act ?? ClosedAct(name: "Close Tab"), sleeps: true)
        }
        if tab.id == selectedTab?.id { closeAddressEdit() }
        if tab.isEssential {
            tab.closeToPinned()
            forgetEssentials([tab])
            scheduleSave()
            return
        }
        let space = self.space(of: tab) ?? currentSpace
        // a pinned split sleeps whole and stays a split: showing any pane wakes them all
        let group = space.splitGroup(containing: tab.id)
        tab.closeToPinned()
        // it is a dormant pin now, not a page: no window should still be on it
        for manager in BrowserWindows.shared.allManagers {
            for id in group?.tabIDs ?? [tab.id] { manager.forgetSelection(of: id) }
        }
        if let selected = space.selectedTabID, selected == tab.id || group?.contains(selected) == true {
            space.selectedTabID = space.successor(of: tab.id, leaving: group)
            space.selectedTab?.activateIfNeeded()
            settleSelection()
        }
        scheduleSave()
    }

    /// a split pins and unpins as one: at the foot of the pins, or the top of Today
    func togglePin(_ group: SplitGroup) {
        let space = currentSpace
        let members = space.tabs(in: group)
        guard let first = members.first else { return }
        let pin = !first.isPinned
        recordingLayout(pin ? "Pin Split" : "Unpin Split") {
            moveGroup(group, to: .section(pin ? .pinned : .today), at: pin ? space.pinnedEntries.count : 0)
        }
        if pin { members.forEach(requestTidyName) }
    }

    // MARK: - Favourites (essentials)

    /// promote a space tab into the profile's favourites grid, or demote a
    /// favourite back into the current space. the tab instance (and its live
    /// web view) is preserved across the move, so nothing reloads
    func toggleEssential(_ tab: BrowserTab) {
        guard kind == .main else { return }
        recordingLayout(tab.isEssential ? "Move to Tabs" : "Add to Favourites") {
            if tab.isEssential {
                essentials.removeAll { $0.id == tab.id }
                tab.isEssential = false
                currentSpace.tabs.append(tab)
                currentSpace.normalizeTree()
                selectedTabID = tab.id  // lands as the current space's selected tab
                forgetEssentials([tab])
            } else {
                // a favourite belongs to no space, so it can't stay tiled in a split
                detachFromSplit(tab)
                // pull it out of whichever space currently holds it
                for space in spaces {
                    space.tabs.removeAll { $0.id == tab.id }
                    space.normalizeTree()
                }
                tab.isEssential = true
                tab.isPinned = false
                tab.pinnedURL = tab.pinnedURL ?? tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL
                essentials.append(tab)
                requestTidyName(for: tab)
                // any space that just lost its selected tab gets a fresh one
                for space in spaces where space.selectedTab == nil {
                    space.selectedTabID = space.firstOpenTab?.id
                }
                showEssential(tab.id)
                tab.activateIfNeeded()
            }
            scheduleSave()
        }
    }

    /// fully remove a favourite from the grid (the ✕ on its tile)
    func removeEssential(_ tab: BrowserTab, act: ClosedAct? = nil) {
        rememberClosed(tab, from: nil, act: act ?? ClosedAct(name: "Delete Favourite"))
        for profile in profiles { profile.essentials.removeAll { $0.id == tab.id } }
        SpotlightIndex.forget(.items([tab.id]))
        letGo(of: tab)
        forgetEssentials([tab])
        scheduleSave()
    }

    /// move a favourite to an absolute slot in the grid (drag-to-reorder, any
    /// position). `index` is the target slot once the tab itself is removed
    func reorderEssential(_ tab: BrowserTab, to index: Int) {
        guard let from = essentials.firstIndex(where: { $0.id == tab.id }) else { return }
        recordingLayout("Move Favourite") {
            let moved = essentials.remove(at: from)
            essentials.insert(moved, at: max(0, min(index, essentials.count)))
        }
        scheduleSave()
    }

    /// promote a space tab into the favourites grid at a specific slot
    func promoteEssential(_ tab: BrowserTab, at index: Int) {
        guard kind == .main else { return }
        guard !tab.isEssential else {
            reorderEssential(tab, to: index)
            return
        }
        recordingLayout("Add to Favourites") {
            detachFromSplit(tab)
            for space in spaces {
                space.tabs.removeAll { $0.id == tab.id }
                space.normalizeTree()
            }
            tab.isEssential = true
            tab.isPinned = false
            tab.pinnedURL = tab.pinnedURL ?? tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL
            essentials.insert(tab, at: max(0, min(index, essentials.count)))
            for space in spaces where space.selectedTab == nil {
                space.selectedTabID = space.firstOpenTab?.id
            }
            showEssential(tab.id)
            tab.activateIfNeeded()
            scheduleSave()
        }
    }

    /// demote a favourite back into the current space's tabs at a chosen spot
    func demoteEssential(_ tab: BrowserTab, to container: SidebarContainer, at index: Int) {
        guard tab.isEssential else { return }
        recordingLayout("Move to Tabs") {
            tab.isEssential = false
            // moveTab adopts it into the current space and slots it in, while it's still a favourite
            moveTab(tab, to: container, at: index)
            essentials.removeAll { $0.id == tab.id }
            selectedTabID = tab.id
            forgetEssentials([tab])
        }
    }

    /// send an off-pinned tab back to its anchored url, and focus it; one at home only gains focus
    func returnToPinnedURL(_ tab: BrowserTab) {
        guard let pinnedURL = tab.pinnedURL else { return }
        selectedTabID = tab.id
        if tab.isOffPinnedURL { tab.load(pinnedURL) }
        isCommandBarVisible = false
    }

    /// split an off-pinned tab into the page you navigated to and its pinned
    /// anchor, kept and placed per the user's settings; focus follows the page
    func separateFromPinned(_ tab: BrowserTab) {
        guard tab.isOffPinnedURL, let deviated = tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL,
            let pinnedURL = tab.pinnedURL
        else { return }
        recordingLayout("Separate from Pinned") {
            let separatedURL: URL
            let deviationStaysInPinned: Bool
            switch PinnedSeparationKeep.current {
            case .pinnedStays:
                // the existing pinned tab snaps back to its anchor; the page you
                // navigated to splits off
                tab.load(pinnedURL)
                separatedURL = deviated
                deviationStaysInPinned = false
            case .deviationStays:
                // the page you navigated to becomes the pinned tab, re-anchored here;
                // the original pinned url splits off
                tab.pinnedURL = deviated
                separatedURL = pinnedURL
                deviationStaysInPinned = true
            }

            let separated = newTab(url: separatedURL, select: false, browsingIn: overrideStore(of: tab))
            place(separated, at: PinnedSeparationDestination.current, near: tab)

            // keep viewing the page you'd navigated to, wherever it now lives
            selectedTabID = deviationStaysInPinned ? tab.id : separated.id
            isCommandBarVisible = false
            scheduleSave()
        }
    }

    /// "Make This the Pinned Page" and the favourite's: the tab's home becomes `url`
    func rehome(_ tab: BrowserTab, at url: URL) {
        recordingLayout(tab.isEssential ? "Change Favourite's Page" : "Change Pinned Page") { tab.pinnedURL = url }
        scheduleSave()
    }

    func toggleKeepsLoaded(_ tab: BrowserTab) {
        let id = tab.id
        undo.registerUndo(withTarget: self) { manager in
            if let tab = manager.allTabs.first(where: { $0.id == id }) { manager.toggleKeepsLoaded(tab) }
        }
        // an undo's redo is the act it undid
        undo.setActionName(tab.keepsLoaded != undo.isUndoing ? "Stop Keeping Loaded" : "Keep Loaded")
        tab.keepsLoaded.toggle()
        scheduleSave()
    }

    /// move a freshly-created split-off tab to its destination — beside its
    /// anchor, in whatever folder the anchor is in, or at either end of Today
    private func place(_ tab: BrowserTab, at destination: PinnedSeparationDestination, near anchor: BrowserTab) {
        let space = currentSpace
        space.removeEntry(.tab(tab.id))
        switch destination {
        case .pinnedAbove, .pinnedBelow:
            tab.isPinned = true
            if tab.pinnedURL == nil {
                tab.pinnedURL = tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL
            }
            requestTidyName(for: tab)
            let container = space.parent(of: .tab(anchor.id)) ?? .section(.pinned)
            let anchorIndex =
                space.entries(in: container).firstIndex(of: .tab(anchor.id))
                ?? space.entries(in: container).count - 1
            space.insertEntry(
                .tab(tab.id), into: container,
                at: destination == .pinnedAbove ? anchorIndex : anchorIndex + 1)
        case .todayTop:
            tab.isPinned = false
            space.insertEntry(.tab(tab.id), into: .section(.today), at: 0)
        case .todayBottom:
            tab.isPinned = false
            space.insertEntry(.tab(tab.id), into: .section(.today), at: space.todayEntries.count)
        }
        space.normalizeTree()
    }

    /// drag-to-reorder within a space: `index` is a slot among `container`'s own
    /// children, once the tab has been lifted out of where it was. dragging a
    /// split pane's row out in the sidebar pulls it from the split
    func moveTab(
        _ tab: BrowserTab, in target: Space? = nil, to container: SidebarContainer, at index: Int
    ) {
        // a tab closed while it was being dragged stays closed
        guard core.allEssentials.contains(where: { $0.id == tab.id }) || allSpaces.contains(where: { $0.tabs.contains { $0.id == tab.id } })
        else { return }
        recordingLayout("Move Tab") {
            let space = target ?? currentSpace
            let wasLoose = !tab.isPinned && space.tabs.contains { $0.id == tab.id } && !space.isFoldered(tab.id)
                && space.splitGroup(containing: tab.id) == nil
            // a tab another space still holds (a drag carried across a space switch) moves over
            if !tab.isEssential, !space.tabs.contains(where: { $0.id == tab.id }) {
                moveTab(tab, toSpace: space)
                if space.id == currentSpace.id { selectedTabID = tab.id }
            }
            detachFromSplit(tab)
            // a favourite dragged back into the list joins the space here
            if !space.tabs.contains(where: { $0.id == tab.id }) { space.tabs.append(tab) }
            let pinned = space.section(of: container) == .pinned
            let becamePinned = pinned && !tab.isPinned
            tab.isPinned = pinned
            // becoming pinned anchors to the current spot; leaving drops the anchor
            if pinned, tab.pinnedURL == nil {
                tab.pinnedURL = tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL
            }
            // pinning by drag asks for a tidy name
            if becamePinned { requestTidyName(for: tab) }
            space.moveEntry(.tab(tab.id), to: container, at: index)
            space.normalizeTree()
            // a reorder can land a tab amid another group's run — pull groups back
            // together so each stays one contiguous block
            regroupContiguous(in: space)
            // a tab let loose in Today from a pin, folder, split or favourite starts its archive clock there
            if !wasLoose, !tab.isPinned, !space.isFoldered(tab.id) { tab.touch() }
            scheduleSave()
        }
    }

    func selectNextTab() { shiftSelection(by: 1) }
    func selectPreviousTab() { shiftSelection(by: -1) }

    /// ⌘1–⌘8: jump to the Nth row of the sidebar, favourites first — the order
    /// you see, not the order the model happens to store
    func selectSidebarItem(at index: Int) {
        guard index < essentials.count || !asksToUnlock(overFavourite: true) else { return }
        // the rows on screen: a collapsed folder or a split is one of them, and
        // what a folder hides is not there to be jumped to
        let rows = essentials.map(SidebarRowKind.tab) + currentSpace.visibleRows.map(\.kind).filter {
            if case .folder = $0 { false } else { true }
        }
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .group(let group, _): showSplit(group)
        case .tab(let tab): selectedTabID = tab.id
        case .folder: break
        }
        isCommandBarVisible = false
    }

    /// a split row picked: its last-used pane, unless that split is already on screen
    func showSplit(_ group: SplitGroup) {
        guard displayedSplitGroup?.id != group.id else { return }
        selectedTabID = group.lastFocusedID.flatMap { group.contains($0) ? $0 : nil } ?? group.tabIDs.first
    }

    /// ⌃⇥'s order: every other tab this window reaches, in any space or profile that is not locked, most recently used first
    var recentTabs: [BrowserTab] {
        let shut: (Space) -> Bool = SpaceLock.shared.isLocked
        let reachable = core.allEssentials.filter { tab in spaces.contains { $0.profileID == tab.profileID } }
        let pool =
            kind == .main ? reachable + spaces.filter { !shut($0) }.flatMap(\.tabs) : shut(currentSpace) ? [] : currentSpace.tabs
        return pool
            .filter { $0.id != selectedTabID }
            .sorted { $0.lastAccessed > $1.lastAccessed }
    }

    /// ⌃⇥ held: the recent tabs as cards
    @ObservationIgnored lazy var tabSwitcher = TabSwitcher(manager: self)

    /// ⌘⇧K: archive the space's Today tabs, keeping whatever any window or the
    /// mini-player shows and tabs in a split or a folder
    func clearTodayTabs() {
        let space = currentSpace
        if SpaceLock.shared.isLocked(space) {
            Task { await SpaceLock.shared.unlock(space) }
            return
        }
        let keep = visibleTabIDs
        let doomed = space.todayTabs.filter {
            !keep.contains($0.id) && space.splitGroup(containing: $0.id) == nil
                && !space.isFoldered($0.id)
        }
        guard !doomed.isEmpty else { return }
        archiveAndClose(doomed, in: space, act: ClosedAct(name: "Clear Unpinned Tabs", archives: true))
    }

    /// file `doomed` in the archive and close them as `act`
    private func archiveAndClose(_ doomed: [BrowserTab], in space: Space, act: ClosedAct) {
        SpotlightIndex.forget(.items(Set(doomed.map(\.id))))
        for tab in doomed {
            file(tab, from: space, byHand: true)
            rememberClosed(tab, from: space, act: act)
            detachFromSplit(tab)
            letGo(of: tab)
            space.tabs.removeAll { $0.id == tab.id }
        }
        space.normalizeTree()
        if space.selectedTab == nil { space.selectedTabID = space.firstOpenTab?.id }
        prepareCurrentSpace()
        scheduleSave()
    }

    /// a second copy of a page, where the original stays put
    @discardableResult
    func duplicateTab(_ tab: BrowserTab) -> BrowserTab? {
        guard let url = tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL else { return nil }
        return newTab(url: url, browsingIn: overrideStore(of: tab))
    }

    /// from the row on screen to the next of those ⌘1–9 counts, favourites first
    private func shiftSelection(by offset: Int) {
        guard !asksToUnlock(), let id = selectedTabID else { return }
        // a locked space shows none of its rows
        let own = SpaceLock.shared.isLocked(currentSpace) ? [] : currentSpace.visibleRows.map(\.tabs).filter { !$0.isEmpty }
        let rows = essentials.map { [$0] } + own
        guard !rows.isEmpty else { return }
        // a tab in the hidden pinned section sits between the favourites and today
        let next = rows.firstIndex { $0.contains { $0.id == id } }.map { $0 + offset }
            ?? (offset > 0 ? essentials.count : essentials.count - 1)
        selectSidebarItem(at: (next + rows.count) % rows.count)
    }

    /// whole points of the page area this window's card last laid out; a web view in no window has it
    @ObservationIgnored var pageSize = BrowserTab.unseenSize

    /// the command bar's top hit, loading unseen until plain Return shows it; see `holdTopHit`
    @ObservationIgnored var heldTopHit: (host: String, url: URL, tab: BrowserTab, expiry: Timer)?

    /// every callback acts on `tab.manager` when it fires: a shared tab's window
    /// is whichever has it then, not the one that made it
    func wire(_ tab: BrowserTab) {
        tab.maker = self
        tab.isShared = kind == .main
        if let view = tab.madeWebView, view.window == nil { view.setFrameSize(pageSize) }
        tab.onRequestNewTab = { [weak tab] configuration, features in
            guard let tab, let owner = tab.manager else { return nil }
            // nothing an incognito page opens may keep what it saves
            if tab.isPrivate, configuration.websiteDataStore.isPersistent { return nil }
            // an app's plain new-tab link is a tab in the browser, in the app's jar
            if let app = owner.webApp, !ScoutWindow.wantsOwnWindow(features),
                let browser = BrowserWindows.shared.browserScope
            {
                let opened = browser.newTab(configuration: configuration, in: app.space(in: browser.spaces))
                browser.revealTab(opened)
                return opened.webView
            }
            // a page that asked for a sized window (a sign-in flow) gets one, and
            // so does anything opened from a Scout window — it has no tab strip
            // to put a second page in. the configuration carries the opener's jar
            if owner.kind == .scout || ScoutWindow.wantsOwnWindow(features) {
                return ScoutWindow.openPopup(
                    configuration: configuration, features: features, like: owner.origin(of: tab) ?? owner.currentSpace)
            }
            // beside its opener, whose jar it carries; shown only where that space is
            let home = owner.space(of: tab) ?? owner.currentSpace
            owner.closePeek(openerOf: tab)
            return owner.newTab(configuration: configuration, select: home === owner.currentSpace, in: home).webView
        }
        tab.onRequestClose = { [weak tab] in
            guard let tab, let owner = tab.manager else { return }
            if tab.isPinned {
                owner.closeAndKeepPinned(tab)
            } else {
                owner.close(tab, files: false)
            }
        }
        tab.onOpenLink = { [weak tab] url, click in
            tab?.manager?.openLink(url, as: click, from: tab)
        }
        // renaming keys off the settled title: at `didFinish` it is often still empty
        tab.onDidSettleTitle = { [weak tab] url, title in
            guard let tab, !tab.isPrivate else { return }
            tab.manager?.tidyTitle(for: tab, url: url, title: title)
            if tab.pushedURL == url, let profile = tab.manager?.core.profile(tab.profileID) {
                profile.history.retitle(url, title)
            }
        }
        tab.onDidNavigate = { [weak tab] url, title in
            guard let tab, let owner = tab.manager else { return }
            owner.scheduleSave()
            if tab.id == owner.selectedTabID { owner.offerHandoff() }
            #if ARTEMIS_LAB
                // a diagnostic run's pages stay out of history; a self-test's land in its lab copy's own data
                if !SelfTest.isRequested, ProcessInfo.processInfo.environment["ARTEMIS_DIAG"] != nil { return }
            #endif
            guard let profile = owner.core.profile(tab.profileID) else { return }
            let (space, isKept) = owner.filing(of: tab)
            guard isKept else { return }
            ContentBlocker.shared.unlessAdult(url) { [weak owner, weak tab] in
                profile.history.record(url: url, title: title, space: space?.id)
                if space?.requiresUnlock != true, let owner, let tab { owner.indexPageText(tab, into: profile.pageIndex, url: url) }
            }
        }
    }

    /// advertise the page on screen to the user's other devices. a locked space
    /// shows none of its pages, so it offers none either
    func offerHandoff() {
        guard let tab = selectedTab, activeEssentialID != nil || !SpaceLock.shared.isLocked(currentSpace)
        else { return continuity.withdraw() }
        continuity.offer(tab.url ?? tab.pendingURL, title: tab.displayTitle, isPrivate: tab.isPrivate)
    }

    var continuity: Continuity { core.continuity }

    // MARK: - Auto-archive

    /// sweep once now, then every 5 minutes, for stale Today tabs — and for
    /// background tabs worth putting to sleep
    private func startArchiveSweeps() {
        archiveStaleTabs()
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let manager = self ?? BrowserWindows.shared.browserOrSeed else { return }
                manager.archiveStaleTabs()
            }
        }
        watchMemoryPressure()
    }

    // MARK: - Hibernation

    /// minutes a background tab may idle before its web view is released (0 = never)
    static let hibernateAfterMinutesKey = "hibernateAfterMinutes"
    static let defaultHibernateAfterMinutes: Double = 30

    private static var isLowPower: Bool {
        PerfFlags.sleepsHarderOnLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// background tabs past this many, most recently used first, sleep after a third of the wait
    static var awakeTabCount: Int { isLowPower ? 3 : 5 }

    private var hibernateInterval: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: Self.hibernateAfterMinutesKey) as? Double
            ?? Self.defaultHibernateAfterMinutes
        return minutes * 60 / (Self.isLowPower ? 2 : 1)
    }

    @ObservationIgnored private static var sleepTimer: Timer?
    @ObservationIgnored private static var watchesLastWindow = false

    /// tabs that must stay awake no matter how long they've idled: whatever is
    /// on screen right now (including every pane of a shown split), the focused
    /// favourite, the Peek preview and the mini-player's page
    private var visibleTabIDs: Set<BrowserTab.ID> {
        // every window's page counts, not just this one's: a sweep run from one
        // window must not release the page another window is showing
        var ids = onScreenTabIDs
        for manager in BrowserWindows.shared.allManagers { ids.formUnion(manager.onScreenTabIDs) }
        if let playing = miniPlayer.tab { ids.insert(playing.id) }
        // each space keeps the page it shows live, so switching back is instant
        for space in spaces { ids.formUnion([space.selectedTabID, space.selectedEssentialID].compactMap { $0 }) }
        return ids
    }

    /// the archive clock of each page this window shows starts now, as when a pick moves off it
    func touchOnScreen() {
        let shown = onScreenTabIDs
        for tab in allTabs where shown.contains(tab.id) { tab.touch() }
    }

    /// what this window has on screen right now — its page, every pane of a shown
    /// split, its Peek preview, its Scout page
    var onScreenTabIDs: Set<BrowserTab.ID> {
        var ids: Set<BrowserTab.ID> = []
        if let selected = selectedTab { ids.insert(selected.id) }
        if let peekTab { ids.insert(peekTab.id) }
        if let group = displayedSplitGroup { ids.formUnion(group.tabIDs) }
        if let privateSpace { ids.formUnion(privateSpace.tabs.map(\.id)) }
        return ids
    }

    /// the spaces some window shows
    private var shownSpaceIDs: Set<Space.ID> {
        Set(([self] + BrowserWindows.shared.allManagers).map(\.selectedSpaceID))
    }

    /// what sleep never takes: every window's page, the mini-player's, and each space's own page,
    /// which with `sleepsFarKeepers` stays awake only in and beside a space some window shows
    private var awakeTabIDs: Set<BrowserTab.ID> {
        guard PerfFlags.sleepsFarKeepers else { return visibleTabIDs }
        var ids = onScreenTabIDs
        for manager in BrowserWindows.shared.allManagers { ids.formUnion(manager.onScreenTabIDs) }
        if let playing = miniPlayer.tab { ids.insert(playing.id) }
        let shown = shownSpaceIDs
        let shownAt = spaces.indices.filter { shown.contains(spaces[$0].id) }
        for index in spaces.indices where shownAt.contains(where: { abs($0 - index) <= 1 }) {
            ids.formUnion([spaces[index].selectedTabID, spaces[index].selectedEssentialID].compactMap { $0 })
        }
        return ids
    }

    /// background tabs sleep may take, most recently used first. a pin sleeps only outside every
    /// shown space, and a favourite only off screen, both with `sleepsFarKeepers`
    func sleepCandidates() -> [BrowserTab] {
        let awake = awakeTabIDs
        let far = PerfFlags.sleepsFarKeepers
        let shown = far ? shownSpaceIDs : []
        let shownPins = Set(spaces.filter { shown.contains($0.id) }.flatMap(\.pinnedTabs).map(\.id))
        return allTabs.filter { tab in
            if awake.contains(tab.id) { return false }
            if tab.isEssential { return far }
            if tab.isPinned { return far && !shownPins.contains(tab.id) }
            return true
        }
        .sorted { $0.lastAccessed > $1.lastAccessed }
    }

    /// one at a time, each checked again as its turn comes. when memory is `critical` all are asked at once
    /// whether they may, so stuck pages cost one wait between them
    private func putToSleep(_ tabs: [BrowserTab], critical: Bool = false) async {
        func isIdle(_ tab: BrowserTab) -> Bool { !awakeTabIDs.contains(tab.id) }
        guard critical else {
            for tab in tabs { await tab.sleepIfIdle { isIdle(tab) } }
            return
        }
        let answers = tabs.map { tab in Task { await tab.maySleep(critical: true) { isIdle(tab) } } }
        for (tab, answer) in zip(tabs, answers) {
            if await answer.value { await tab.sleep { isIdle(tab) } }
        }
    }

    /// sleep every background tab untouched past the idle wait, or past a third of it beyond the
    /// newest few. selecting one restores its scroll and form state from its interaction blob
    func hibernateIdleTabs() async {
        let interval = hibernateInterval
        guard interval > 0 else { return }
        let now = Date()
        let tired = sleepCandidates().enumerated().filter { rank, tab in
            let wait = PerfFlags.keepsNewestAwake && rank >= Self.awakeTabCount ? interval / 3 : interval
            return now.timeIntervalSince(tab.lastAccessed) >= wait
        }
        await putToSleep(tired.map(\.element))
    }

    /// critical pressure sleeps every background tab that may sleep; a warning, those past the newest few
    func relieveMemoryPressure(critical: Bool = true) async {
        let candidates = sleepCandidates()
        await putToSleep(critical ? candidates : Array(candidates.dropFirst(Self.awakeTabCount)), critical: critical)
    }

    private func watchMemoryPressure() {
        let events: DispatchSource.MemoryPressureEvent = PerfFlags.sleepsOnWarning ? [.warning, .critical] : .critical
        let source = DispatchSource.makeMemoryPressureSource(eventMask: events, queue: .main)
        source.setEventHandler { [weak self, weak source] in
            let critical = source?.data.contains(.critical) ?? true
            Task { @MainActor in
                guard let manager = self ?? BrowserWindows.shared.browserOrSeed else { return }
                await manager.relieveMemoryPressure(critical: critical)
            }
        }
        source.resume()
        memoryPressureSource = source
        Self.sleepTimer?.invalidate()
        Self.sleepTimer = Timer.scheduledTimer(
            withTimeInterval: PerfFlags.keepsNewestAwake ? 60 : 300, repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let manager = self ?? BrowserWindows.shared.browserOrSeed else { return }
                Task { await manager.hibernateIdleTabs() }
            }
        }
        watchLastWindow()
    }

    /// with no browser window left, every tab that may sleep does, but those another window shows
    private func watchLastWindow() {
        guard PerfFlags.sleepsWithNoWindow, !Self.watchesLastWindow else { return }
        Self.watchesLastWindow = true
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // after BrowserWindows' own observer of the same close has unregistered the window
            DispatchQueue.main.async {
                guard !BrowserWindows.shared.hasMainWindow, let manager = BrowserWindows.shared.seed else { return }
                Task { await manager.releaseWithNoWindow() }
            }
        }
    }

    func releaseWithNoWindow() async {
        let playing = miniPlayer.tab?.id
        for tab in allTabs where tab.id != playing {
            await tab.sleepIfIdle {
                let windows = BrowserWindows.shared
                return !windows.hasMainWindow && !windows.allManagers.contains { $0.onScreenTabIDs.contains(tab.id) }
            }
        }
    }

    /// file every Today tab untouched past its profile's threshold in the archive.
    /// nothing a window or the mini-player shows, and no space's selected tab, is touched
    func archiveStaleTabs() {
        let now = Date()
        let keep = visibleTabIDs
        var didChange = false

        // each space ages out on its own profile's clock
        for space in spaces {
            let interval = core.profile(of: space).archiveAfterHours * 3600
            guard interval > 0 else { continue }
            let stale = space.todayTabs.filter { tab in
                !keep.contains(tab.id)
                    // a tab tiled in a split is in active use — never auto-archive it
                    && space.splitGroup(containing: tab.id) == nil
                    // a tab filed in a folder was put there on purpose
                    && !space.isFoldered(tab.id)
                    // nor one still playing, capturing or driven by the agent
                    && !tab.isPlayingMediaContent && !tab.isCapturing && tab.agentName == nil
                    && now.timeIntervalSince(tab.lastAccessed) >= interval
            }
            guard !stale.isEmpty else { continue }
            SpotlightIndex.forget(.items(Set(stale.map(\.id))))
            for tab in stale {
                file(tab, from: space, byHand: false)
                letGo(of: tab)
                space.tabs.removeAll { $0.id == tab.id }
            }
            space.normalizeTree()
            if space.selectedTab == nil {
                space.selectedTabID = space.firstOpenTab?.id
            }
            didChange = true
        }

        if didChange {
            prepareCurrentSpace()
            scheduleSave()
        }
    }

    /// `tab` in its profile's archive, unless it is incognito or never had a page. a Scout's goes under the space it was
    /// opened from, with no id if that was another app
    private func file(_ tab: BrowserTab, from space: Space, byHand: Bool) {
        guard !tab.isPrivate, let url = tab.pinnedURL ?? tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL, url.scheme != "about"
        else { return }
        let own = space === privateSpace ? filing(of: tab) : (space, true)
        guard own.isKept else { return }
        core.profile(of: space).archive.add(
            id: tab.id, url: url, title: tab.displayTitle, spaceName: space.name,
            space: own.space === privateSpace ? nil : own.space?.id, name: tab.customName, isManual: byHand)
    }

    /// a page picked in the Library, in a new tab; a locked space asks to be opened first, and nothing opens
    @discardableResult func openFromLibrary(_ url: URL) -> BrowserTab? {
        asksToUnlock(overFavourite: true) ? nil : newTab(url: url)
    }

    /// reopen an archived tab in the current space and drop it from the archive
    func restoreFromArchive(_ entry: ArchiveEntry) {
        guard let tab = openFromLibrary(entry.url) else { return }
        if !tab.isPrivate { tab.customName = entry.name }
        archive.remove(entry)
    }

    /// drops an archived tab and the visit its row stood for; one made since, or seen only in a locked space, stays
    func deleteFromArchive(_ entry: ArchiveEntry) {
        let profile = currentProfile, locked = SpaceLock.shared.lockedIDs
        let isItsVisit = { (page: HistoryEntry) in
            page.url == entry.url && page.lastVisited <= entry.archivedAt && !page.isHidden(by: locked)
        }
        profile.archive.remove(entry)
        guard profile.history.entries.contains(where: isItsVisit) else { return }
        profile.history.forget(where: isItsVisit)
        // the command bar lists a page's indexed text as history
        Task { await profile.pageIndex.forget([entry.url]) }
    }

    // MARK: - Spaces

    /// true when the last switch moved to a space further right in the row, so
    /// the sidebar can push the tab list the matching way (carousel)
    private(set) var spaceSwitchForward = true
    /// whether the last switch slid the strip to its space; a committed swipe
    /// arrives with the strip already there
    @ObservationIgnored private(set) var switchSlides = false

    func selectSpace(_ space: Space, animatePosition: Bool = true) {
        guard kind == .main, space.id != selectedSpaceID, spaces.contains(where: { $0.id == space.id }) else { return }
        // ahead of every write below: its flush runs the views those would make stale
        if animatePosition { startGlide(to: space) }
        switchSlides = false
        let held = swipeOrigin != nil
        if !held { selectedTab?.touch() }
        if let from = spaces.firstIndex(where: { $0.id == selectedSpaceID }),
            let to = spaces.firstIndex(where: { $0.id == space.id })
        {
            spaceSwitchForward = to >= from
        }
        selectedSpaceID = space.id
        // where the next launch — and the next window — starts
        if !held { core.persistedSpaceID = space.id }
        // a staged split selection is per-space; leaving the space discards it
        clearSelection()
        closeAddressEdit()
        endZap()
        if !held { scheduleSave() }
        // lands on what this window last showed here: a favourite or the space's own tab
        prepareCurrentSpace()
        if !held { selectedTab?.touch() }
        // the switch, not the sidebar's pager, drives the backdrop cross-fade, so it
        // runs with the sidebar collapsed; a live swipe drives the position itself
        if animatePosition {
            animateSpacePosition(to: spaces.firstIndex(where: { $0.id == selectedSpaceID }))
        }
    }

    /// Switching speed, in seconds
    private var switchDuration: Double {
        UserDefaults.standard.object(forKey: "spaceTransitionDuration") as? Double ?? 0.2
    }

    /// glide both positions to a space index at the sidebar pager's pace (same
    /// key), so a shown filmstrip slides in step with the backdrop
    private func animateSpacePosition(to index: Int?) {
        let hasSetOff = sent != nil, goal = glideGoal
        glideGoal = nil
        if sent?.colour != index.map(Double.init) { glideStart = nil }
        // a view that re-runs while the positions are announced below still reads the old ones
        defer { sent = nil }
        // a jump whose switch ended on another space than it set off for: back on the one it left, in the real order
        if let goal, goal != selectedSpaceID, let origin = glideOrigin.map(Double.init) {
            (glideOrigin, glideStart) = (nil, nil)
            stripLayer?.follow(origin)
            sent = (origin, origin)
            (spacePagePosition, backdropPosition) = (origin, origin)
        }
        guard let index else { return }
        let target = Double(index)
        // a switch that ended back where it began still has layers to call back
        guard target != spacePagePosition || hasSetOff else { return }
        let duration = switchDuration
        // a jump of any length slides one slot (see `stripSpaces`): start one
        // slot short, with the origin drawn there
        let from = Int(spacePagePosition.rounded())
        if abs(index - from) > 1 {
            glideOrigin = from
            let start = target - (index > from ? 1 : -1)
            // ahead of the views' updates: the strip's own may run before the one that brings it the position,
            // and any may run while the position is announced
            stripLayer?.follow(start)
            sent = (start, start)
            spacePagePosition = start
            backdropPosition = start
        } else if goal == nil, glideOrigin != nil {
            glideOrigin = nil
        }
        switchSlides = true
        glideToken += 1
        let token = glideToken
        // eased, not sprung, so the two positions move together without overshoot
        let glide = Animation.easeInOut(duration: duration).joined(at: glideStart, limit: duration / 2)
        withAnimation(glide) {
            spacePagePosition = target
            backdropPosition = target
        }
        // a view re-run for the switch while the write above is announced reads the old
        // position and is not told again: announce both once more, next turn
        DispatchQueue.main.async {
            guard token == self.glideToken else { return }
            withAnimation(glide) {
                self.withMutation(keyPath: \.spacePagePosition) {}
                self.withMutation(keyPath: \.backdropPosition) {}
            }
            // the slide runs in Core Animation, which no SwiftUI completion waits on
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                if token == self.glideToken { self.glideOrigin = nil }
            }
        }
    }

    /// a swipe's lift: what its switches held back is told once, for the space it ends on
    func endSwipe() {
        guard let origin = swipeOrigin else { return }
        swipeOrigin = nil
        settleSelection()
        guard selectedSpaceID != origin else { return }
        core.persistedSpaceID = selectedSpaceID
        scheduleSave()
        selectedTab?.touch()
    }

    func selectSpace(at index: Int, animatePosition: Bool = true) {
        guard spaces.indices.contains(index) else { return }
        selectSpace(spaces[index], animatePosition: animatePosition)
    }

    /// step to an adjacent space (clamped at the ends), for swipe navigation
    func cycleSpace(by delta: Int) {
        guard let i = spaces.firstIndex(where: { $0.id == selectedSpaceID }) else { return }
        selectSpace(at: min(max(i + delta, 0), spaces.count - 1))
    }

    /// put `space` at `index` in the row swipes and ⌃1–⌃9 follow. every window
    /// keeps its space, so its positions snap to that space's new slot
    func moveSpace(_ space: Space, to index: Int) {
        guard let from = spaces.firstIndex(where: { $0.id == space.id }), spaces.indices.contains(index),
            index != from
        else { return }
        spaces.move(fromOffsets: [from], toOffset: index > from ? index + 1 : index)
        for window in mainWindows {
            window.glideOrigin = nil
            if let i = spaces.firstIndex(where: { $0.id == window.selectedSpaceID }) {
                window.spacePagePosition = Double(i)
                window.backdropPosition = Double(i)
            }
        }
        scheduleSave()
    }

    /// materialise a configured space — the creator dialog's "Create" (every
    /// value was chosen there first), and the only way a space comes to exist
    @discardableResult
    func createSpace(
        name: String, icon: String, appearance: SpaceAppearance, profileID: Profile.ID
    ) -> Space {
        let space = Space(name: name, icon: icon, appearance: appearance, profileID: profileID)
        spaces.append(space)
        selectSpace(space)
        newTab()  // start it with a fresh tab + url focus
        scheduleSave()
        registerDeleting(space.id, as: "New Space")
        return space
    }

    /// a bookmarks file as one collapsed folder pinned in the profile's first space, nesting kept, as a
    /// browser's bookmarks land; favourites join the profile's. Nothing opens, and the same file twice adds
    /// nothing. Returns the space holding the folder
    @discardableResult
    func importBookmarks(_ result: BookmarkImport.Result, from file: String, into profileID: Profile.ID? = nil) -> Space? {
        let profile = core.profile(profileID) ?? currentProfile
        let source = ImportedProfile(
            id: UUID(), key: "\(profile.id)/\(result.tree)", name: file, folder: URL(filePath: "/"),
            bookmarks: result.tree.map { ImportedItem($0, named: true) })
        let browser = ImportedBrowser(name: file, bundleID: "file", family: .safari, root: URL(filePath: "/"), profiles: [source])
        let haul = ImportBuilder.haul(browser, into: [source.id: profile.id], taking: [.bookmarks], names: [])
        importBrowser(haul)
        addFavourites(result.favourites, to: profile)
        let folder = haul.bookmarks.first?.pinnedEntries.first?.id
        return spaces.first { space in folder.map { space.folder($0) != nil } ?? false }
    }

    /// appends the links not already favourites to the profile's grid, unloaded
    func addFavourites(_ links: [BookmarkImport.Link], to profile: Profile) {
        var known = Self.favouriteLinks(in: profile)
        for link in links where known.insert(link.url.absoluteString).inserted {
            let tab = BrowserTab(restoring: link.url, pinned: false, dataStore: profile.dataStore)
            tab.isEssential = true
            tab.pinnedURL = link.url
            tab.adopt(restoredTitle: link.title)
            wire(tab)
            tab.prefetchFavicon()
            profile.essentials.append(tab)
            ExtensionManager.shared.tabDidOpen(tab)
        }
    }

    /// the links an import counts as already a favourite: each one's home and the page it is on
    private static func favouriteLinks(in profile: Profile) -> Set<String> {
        Set(profile.essentials.flatMap { [$0.pinnedURL, $0.url ?? $0.pendingURL] }.compactMap { $0?.absoluteString })
    }

    /// Land another browser's import: its profiles, then its spaces beside the ones here with
    /// folders, splits and pins intact, its bookmarks as a folder in the first space it lands in, its
    /// favourites and its archive. A space or bookmarks folder an earlier import made is left as it is.
    @discardableResult
    func importBrowser(
        _ haul: ImportHaul
    ) -> (spaces: [Space], merged: Int, bookmarks: Int, extensions: Int, favourites: Int, archived: Int) {
        undo.disableUndoRegistration()
        defer { undo.enableUndoRegistration() }
        adoptProfiles(haul.profiles)
        // a fresh install's lone Personal, never touched, gives way to spaces landing in its profile
        let untouched = spaces.count == 1 ? spaces.first.flatMap { only in
            only.name == "Personal" && only.icon == "circle.fill" && SpacePreset.all.contains { $0.appearance == only.appearance }
                && only.tabs.isEmpty && only.folders.isEmpty && !only.requiresUnlock ? only : nil
        } : nil
        let made = haul.spaces.filter { data in !spaces.contains { $0.id == data.id } }.map { data in
            var data = data
            // a destination profile deleted mid-import: the space lands in the default one, as its cookies do
            if core.profile(data.profileID) == nil { data.profileID = Profile.defaultID }
            return Self.makeSpace(from: data)
        }
        var merged = 0
        for data in haul.spaces {
            guard let target = spaces.first(where: { $0.id == data.id }) else { continue }
            var data = data
            data.profileID = target.profileID
            merged += merge(Self.makeSpace(from: data), into: target, titles: haul.titles)
        }
        for space in made {
            for tab in space.tabs {
                wire(tab)
                ExtensionManager.shared.tabDidOpen(tab)
                if let url = tab.pendingURL?.absoluteString, let title = haul.titles[url] {
                    tab.adopt(restoredTitle: title)
                }
            }
        }
        spaces.append(contentsOf: made)
        if let untouched, made.contains(where: { $0.profileID == untouched.profileID }) { deleteSpace(untouched) }

        var bookmarks = 0
        var extensions = 0
        var marked: Space?
        for carrier in haul.bookmarks {
            guard let folder = carrier.pinnedEntries.first else { continue }
            if let holder = spaces.first(where: { $0.folder(folder.id) != nil }) {
                var data = carrier
                data.profileID = holder.profileID
                let added = merge(Self.makeSpace(from: data), into: holder, titles: haul.titles)
                if haul.extensionFolders.contains(folder.id) { extensions += added } else { bookmarks += added }
                continue
            }
            var own = made.first(where: { $0.profileID == carrier.profileID })
                ?? spaces.first(where: { $0.profileID == carrier.profileID })
            if own == nil, let profile = core.profile(carrier.profileID) {
                // a profile that receives only bookmarks gets a space to hold them
                let space = Self.makeSpace(
                    from: SpaceData(
                        id: UUID(), name: profile.name, icon: "bookmark", appearance: SpaceAppearance(), profileID: profile.id,
                        tabs: [], pinnedEntries: []))
                spaces.append(space)
                own = space
            }
            guard let target = own ?? made.first ?? spaces.first else { continue }
            var data = carrier
            data.profileID = target.profileID
            let loose = Self.makeSpace(from: data)
            for tab in loose.tabs {
                wire(tab)
                ExtensionManager.shared.tabDidOpen(tab)
                if let url = tab.pendingURL?.absoluteString, let title = haul.titles[url] {
                    tab.adopt(restoredTitle: title)
                }
            }
            target.tabs += loose.tabs
            target.folders += loose.folders
            target.pinnedEntries += loose.pinnedEntries
            target.normalizeTree()
            if haul.extensionFolders.contains(folder.id) { extensions += loose.tabs.count } else { bookmarks += loose.tabs.count }
            marked = marked ?? target
        }

        var favourites = 0
        for (id, links) in haul.favourites {
            let home = core.profile(id) ?? core.defaultProfile
            for link in links {
                let known = Self.favouriteLinks(in: home)
                guard let page = URL(string: link.url), let homeURL = URL(string: link.home ?? link.url),
                    !known.contains(homeURL.absoluteString), !known.contains(page.absoluteString)
                else { continue }
                let tab = BrowserTab(restoring: page, pinned: false, dataStore: home.dataStore)
                tab.isEssential = true
                tab.pinnedURL = homeURL
                tab.customName = link.name
                if let title = link.title, !title.isEmpty { tab.adopt(restoredTitle: title) }
                wire(tab)
                ExtensionManager.shared.tabDidOpen(tab)
                tab.prefetchFavicon()
                home.essentials.append(tab)
                favourites += 1
            }
        }
        let archived = haul.archive.reduce(0) { total, group in
            total + (core.profile(group.key) ?? core.defaultProfile).archive.merge(group.value)
        }
        if let first = made.first ?? marked { selectSpace(first) }
        scheduleSave()
        return (made, merged, bookmarks, extensions, favourites, archived)
    }

    /// what an import added, gone without an archive entry, a reopen or an undo step
    func forgetImported(spaces gone: [Space], tabs: Set<UUID>, folders: Set<UUID>) {
        undo.disableUndoRegistration()
        defer { undo.enableUndoRegistration() }
        for space in gone { deleteSpace(space) }
        for space in spaces where space.tabs.contains(where: { tabs.contains($0.id) }) || space.folders.contains(where: { folders.contains($0.id) }) {
            for tab in space.tabs where tabs.contains(tab.id) {
                detachFromSplit(tab)
                letGo(of: tab)
            }
            space.tabs.removeAll { tabs.contains($0.id) }
            space.folders.removeAll { folders.contains($0.id) }
            space.normalizeTree()
        }
        let favourites = profiles.flatMap(\.essentials).filter { tabs.contains($0.id) }
        for profile in profiles { profile.essentials.removeAll { tabs.contains($0.id) } }
        for tab in favourites { letGo(of: tab) }
        forgetEssentials(favourites)
        SpotlightIndex.forget(.items(tabs))
        scheduleSave()
    }

    /// `source`'s pinned tabs whose pages no space of `target`'s profile holds, added to `target`. A folder
    /// joins the one with its id, or one of its name at the same level, else comes new. Returns how many came
    private func merge(_ source: Space, into target: Space, titles: [String: String]) -> Int {
        let held = Set(
            spaces.filter { $0.profileID == target.profileID }.flatMap(\.tabs).flatMap {
                [$0.pinnedURL, $0.url ?? $0.pendingURL].compactMap { $0?.absoluteString }
            })
        let byID = Dictionary(source.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var added: [BrowserTab] = []
        // the fold's new folders join `target.folders` once it ends; till then `madeByID` finds them
        var made: [TabFolder] = [], madeByID: [TabFolder.ID: TabFolder] = [:]
        func fold(_ entries: [SidebarEntry], into list: inout [SidebarEntry]) {
            for entry in entries {
                switch entry {
                case .tab(let id):
                    guard let tab = byID[id],
                        let page = (tab.pinnedURL ?? tab.pendingURL)?.absoluteString, !held.contains(page)
                    else { continue }
                    added.append(tab)
                    list.append(entry)
                case .folder(let id):
                    guard let folder = source.folder(id) else { continue }
                    let named = list.lazy.compactMap { entry -> TabFolder? in
                        if case .folder(let id) = entry { target.folder(id) ?? madeByID[id] } else { nil }
                    }.first { $0.name == folder.name }
                    if let home = target.folder(id) ?? named {
                        fold(folder.children, into: &home.children)
                        continue
                    }
                    let before = added.count
                    let home = TabFolder(name: folder.name, isExpanded: folder.isExpanded)
                    fold(folder.children, into: &home.children)
                    if added.count > before {
                        made.append(home)
                        madeByID[home.id] = home
                        list.append(.folder(home.id))
                    }
                }
            }
        }
        fold(source.pinnedEntries, into: &target.pinnedEntries)
        target.folders += made
        for tab in added {
            wire(tab)
            ExtensionManager.shared.tabDidOpen(tab)
            if let url = tab.pendingURL?.absoluteString, let title = titles[url] { tab.adopt(restoredTitle: title) }
        }
        target.tabs += added
        target.normalizeTree()
        return added.count
    }

    func deleteSpace(_ space: Space) {
        guard spaces.count > 1,
            let index = spaces.firstIndex(where: { $0.id == space.id })
        else { return }
        // what ⌘Z rebuilds it from: letting go deletes each tab's saved session
        let data = spaceData(of: space)
        let pages = Dictionary(
            space.tabs.map { tab in
                let own = tab.profileID.flatMap { $0 == space.profileID ? nil : $0 }
                return (tab.id, SavedPage(state: tab.persistableInteractionState, title: tab.title, profile: own))
            },
            uniquingKeysWith: { first, _ in first })
        spaces.remove(at: index)
        SpotlightIndex.forget(.items(Set([space.id] + space.tabs.map(\.id))))
        for tab in space.tabs { letGo(of: tab) }
        let rules = RoutingStore.shared.forget(spaceID: space.id)
        // only New Space's ⌘Z deletes while undoing
        let name = undo.isUndoing ? "New Space" : "Delete Space"
        undo.registerUndo(withTarget: self) { $0.restoreSpace(data, at: index, pages: pages, rules: rules, as: name) }
        undo.setActionName(name)
        let fallback = spaces[min(index, spaces.count - 1)].id
        if core.persistedSpaceID == space.id { core.persistedSpaceID = fallback }
        for window in mainWindows {
            // a glide in flight names a slot by its old index
            window.glideOrigin = nil
            window.essentialBySpace[space.id] = nil
            if window.selectedSpaceID == space.id {
                window.closeAddressEdit()
                window.selectedSpaceID = fallback
                window.prepareCurrentSpace()
            }
            // removal reindexes the row: snap both positions to the selected slot
            if let i = spaces.firstIndex(where: { $0.id == window.selectedSpaceID }) {
                window.spacePagePosition = Double(i)
                window.backdropPosition = Double(i)
            }
        }
        scheduleSave()
    }

    /// a deleted space's tab as ⌘Z brings it back
    private struct SavedPage {
        let state: Any?
        let title: String
        /// its own profile, when not the space's
        let profile: Profile.ID?
    }

    private func restoreSpace(
        _ data: SpaceData, at index: Int, pages: [BrowserTab.ID: SavedPage], rules: [(Int, RoutingRule)],
        as name: String
    ) {
        guard !spaces.contains(where: { $0.id == data.id }) else { return }
        var data = data
        if core.profile(data.profileID) == nil { data.profileID = Profile.defaultID }
        let own = TabProfiles.isOn ? pages.compactMapValues { core.profile($0.profile)?.dataStore } : [:]
        let space = Self.makeSpace(from: data, tabStores: own)
        showEssential(data.selectedEssentialID, in: space)
        for tab in space.tabs {
            if let page = pages[tab.id] {
                tab.adopt(interactionState: page.state)
                tab.hasUnsavedState = true
                tab.adopt(restoredTitle: page.title)
            }
            wire(tab)
            ExtensionManager.shared.tabDidOpen(tab)
        }
        spaces.insert(space, at: min(index, spaces.count))
        RoutingStore.shared.reinsert(rules)
        for window in mainWindows {
            window.glideOrigin = nil
            if let i = spaces.firstIndex(where: { $0.id == window.selectedSpaceID }) {
                window.spacePagePosition = Double(i)
                window.backdropPosition = Double(i)
            }
        }
        selectSpace(space)
        LiveRefresh.shared.reschedule()
        scheduleSave()
        registerDeleting(space.id, as: name)
    }

    /// ⌘Z for New Space and the redo of Delete Space. a locked space is deleted only once
    /// its owner opens it, as the Delete menu item asks
    private func registerDeleting(_ id: Space.ID, as name: String) {
        undo.registerUndo(withTarget: self) { manager in
            guard let space = manager.spaces.first(where: { $0.id == id }) else { return }
            guard SpaceLock.shared.isLocked(space) else { return manager.deleteSpace(space) }
            Task {
                guard await SpaceLock.shared.unlock(space, to: "delete the \u{201C}\(space.name)\u{201D} space")
                else { return }
                manager.deleteSpace(space)
            }
        }
        undo.setActionName(name)
    }

    /// every browser window's model, this one first whether or not its window registered
    private var mainWindows: [TabManager] {
        [self] + BrowserWindows.shared.mainManagers.filter { $0 !== self }
    }

    /// a fresh install's lone space, still in the previous icon's preset, takes on the new icon's
    func followIcon(from old: AppIconChoice) {
        guard spaces.count == 1, let only = spaces.first, only.appearance == old.spacePreset.appearance else { return }
        updateSpace(only, appearance: AppIconChoice.current.spacePreset.appearance)
    }

    func updateSpace(
        _ space: Space, name: String? = nil, icon: String? = nil,
        appearance: SpaceAppearance? = nil
    ) {
        let change: String? =
            if let name, name != space.name { "Rename Space" }
            else if let icon, icon != space.icon { "Change Space Icon" }
            else if let appearance, appearance != space.appearance { "Change Space Theme" }
            else { nil }
        if let change {
            let (id, oldName, oldIcon, oldAppearance) = (space.id, space.name, space.icon, space.appearance)
            undo.registerUndo(withTarget: self) { manager in
                guard let space = manager.allSpaces.first(where: { $0.id == id }) else { return }
                manager.updateSpace(
                    space, name: name.map { _ in oldName }, icon: icon.map { _ in oldIcon },
                    appearance: appearance.map { _ in oldAppearance })
            }
            undo.setActionName(change)
        }
        if let name { space.name = name }
        if let icon { space.icon = icon }
        if let appearance { space.appearance = appearance }
        scheduleSave()
    }

    /// the editor's working theme, shown live on the space: no save, a step on `themeSteps` only
    func wearTheme(_ appearance: SpaceAppearance, on space: Space) {
        if themeEditSpace !== space { revertTheme() }
        let worn = space.appearance
        if appearance != worn {
            // changes under 0.5 s apart, as in a drag, are one step
            let replaying = themeStepStack.isUndoing || themeStepStack.isRedoing
            if replaying || lastThemeStep.timeIntervalSinceNow < -0.5 {
                themeStepStack.beginUndoGrouping()
                themeStepStack.registerUndo(withTarget: self) { $0.wearTheme(worn, on: space) }
                themeStepStack.setActionName("Theme Change")
                themeStepStack.endUndoGrouping()
            }
            lastThemeStep = replaying ? .distantPast : .now
            if replaying { themeReplays += 1 }
        }
        let committed = space.persistedAppearance
        space.committedAppearance = appearance == committed ? nil : committed
        themeEditSpace = space
        space.appearance = appearance
    }

    /// the tick: the worn theme becomes the space's own, as one undoable change
    func commitTheme() {
        themeStepStack.removeAllActions()
        guard let space = themeEditSpace else { return }
        themeEditSpace = nil
        guard let committed = space.committedAppearance else { return }
        let worn = space.appearance
        (space.appearance, space.committedAppearance) = (committed, nil)
        updateSpace(space, appearance: worn)
    }

    /// the space takes back its committed theme
    func revertTheme() {
        if let space = themeEditSpace, let committed = space.committedAppearance {
            (space.appearance, space.committedAppearance) = (committed, nil)
        }
        themeEditSpace = nil
        themeStepStack.removeAllActions()
    }

    /// move a space to another profile, rebuilding its tabs' web views in that
    /// profile's jar. the pages reload signed in as the new profile
    /// `kept` tabs browse in their own profile, as do those already on another than the space's
    func setProfile(_ profileID: Profile.ID, for space: Space, keeping kept: [BrowserTab.ID: Profile.ID] = [:]) {
        guard space.profileID != profileID, let profile = core.profile(profileID) else { return }
        let (id, old, shown) = (space.id, space.profileID, essential(in: space)?.id)
        var own: [BrowserTab.ID: Profile.ID] = [:]
        if TabProfiles.isOn {
            for tab in space.tabs {
                let mine = kept[tab.id] ?? tab.profileID.flatMap { $0 == old ? nil : $0 }
                if let mine, core.profile(mine) != nil { own[tab.id] = mine }
            }
        }
        undo.registerUndo(withTarget: self) { [own] manager in
            guard let space = manager.spaces.first(where: { $0.id == id }) else { return }
            manager.setProfile(old, for: space, keeping: own)
            manager.showEssential(shown, in: space)
            if manager.currentSpace === space { manager.prepareCurrentSpace() }
        }
        // an undo's redo moves the space back to where it is now
        let target = undo.isUndoing ? core.profile(old) ?? profile : profile
        undo.setActionName("Move Space to \(target.name)")
        space.profileID = profileID
        let store = dataStore(for: space)
        for tab in space.tabs { tab.rebuildWebView(with: own[tab.id].map(ProfileStore.dataStore(for:)) ?? store) }
        // the favourite it showed belongs to the profile it left
        space.selectedEssentialID = nil
        for manager in mainWindows {
            manager.essentialBySpace[space.id] = nil
            if manager.currentSpace === space { manager.prepareCurrentSpace() }
        }
        scheduleSave()
    }

    // MARK: - Profiles

    @discardableResult
    func createProfile(name: String, icon: String) -> Profile {
        let profile = Profile(name: name, icon: icon)
        profiles.append(profile)
        scheduleSave()
        return profile
    }

    /// another browser's profiles, keeping the ids their spaces already name
    func adoptProfiles(_ incoming: [ProfileData]) {
        undo.disableUndoRegistration()
        defer { undo.enableUndoRegistration() }
        for data in incoming where core.profile(data.id) == nil && !ProfileStore.isDeleted(data.id) {
            profiles.append(Self.makeProfile(from: data))
        }
        SitePermissionStore.copyOwedBlocks(into: profiles)
        scheduleSave()
    }

    func updateProfile(_ profile: Profile, name: String? = nil, icon: String? = nil) {
        if let name { profile.name = name }
        if let icon { profile.icon = icon }
        scheduleSave()
    }

    /// delete a profile and everything it holds. its spaces move to the default
    /// profile first, so no tab is lost with it
    func deleteProfile(_ profile: Profile) {
        guard !profile.isDefault else { return }
        // its incognito and Scout windows close before the jar goes: a page rebuilt in one
        // rebuilds the jar through the profile's extension controller
        for manager in BrowserWindows.shared.allManagers
        where manager.kind != .main && manager.browses(in: profile.id) {
            BrowserWindows.shared.window(of: manager)?.close()
        }
        for manager in mainWindows where manager.peekTab?.profileID == profile.id { manager.closePeek() }
        for space in spaces where space.profileID != profile.id {
            for tab in space.tabs where tab.profileID == profile.id { tab.rebuildWebView(with: dataStore(for: space)) }
        }
        for space in spaces where space.profileID == profile.id {
            setProfile(Profile.defaultID, for: space)
        }
        forgetEssentials(profile.essentials)
        for tab in profile.essentials {
            letGo(of: tab)
            tab.stopLoading()
        }
        profile.essentials = []
        profiles.removeAll { $0.id == profile.id }
        SpotlightIndex.forget(.profile(profile.id))
        LiveSource.forget(profile.id)
        PasswordStore.shared.deleteAll(in: profile.id)
        AutofillStore.shared.deleteAll(in: profile.id)
        AgentBridge.shared.powers[profile.id] = nil
        // before the jar goes: an extension controller still holding it keeps it on disk
        ExtensionManager.shared.profileDeleted(profile.id)
        SitePermissionStore.forgetOwedBlocks(of: profile.id)
        profile.discardFiles()
        ProfileStore.destroy(profile.id)
        // what ⌘Z holds could name its tabs and jar
        clearAllUndo()
        scheduleSave()
    }

    /// `selectedTab`, but nil while that is a locked space's own page
    var unlockedContentTab: BrowserTab? {
        SpaceLock.shared.unlocked(selectedTab, in: currentSpace)
    }

    /// the open Peek, or the page behind it
    var frontPage: BrowserTab? { peekTab ?? unlockedContentTab }

    /// the current space and its neighbours, the only spaces whose pages stay
    /// mounted; each web view costs 200 MB+
    func neighborSpaceIDs() -> Set<Space.ID> {
        guard let i = spaces.firstIndex(where: { $0.id == selectedSpaceID }) else { return [] }
        var ids: Set<Space.ID> = [spaces[i].id]
        for j in [i - 1, i + 1] where spaces.indices.contains(j) { ids.insert(spaces[j].id) }
        return ids
    }

    /// load the neighbouring spaces' active pages once a switch settles, so a
    /// later swipe mounts nothing mid-transition
    func hydrateNeighbors() {
        guard let i = spaces.firstIndex(where: { $0.id == selectedSpaceID }) else { return }
        for j in [i - 1, i + 1] where spaces.indices.contains(j) {
            activateSplit(for: shownPage(in: spaces[j]), in: spaces[j])
        }
    }

    /// returns once one of this manager's windows is on screen, or after 1 s
    func untilWindowVisible() async {
        let start = ContinuousClock.now
        while !NSApp.windows.contains(where: { $0.occlusionState.contains(.visible) && BrowserWindows.shared.manager(for: $0) === self }),
            ContinuousClock.now - start < .seconds(1) {
            try? await Task.sleep(for: .milliseconds(4))
        }
        #if ARTEMIS_LAB
            if ContinuousClock.now - start >= .seconds(1) { Bench.markOnce("window never reported visible") }
        #endif
    }

    /// the page `makeLaunchPageOnceVisible` makes takes this process for its first load
    func asksSpareProcessForLaunchPage() {
        guard PerfFlags.startsLaunchPageEarly, PerfFlags.startsLaunchProcessEarly, kind == .main,
            SpaceLock.shared.unlocked(selectedTab ?? currentSpace.firstOpenTab, in: currentSpace) != nil
        else { return }
        BrowserTab.prewarmWebProcess()
        #if ARTEMIS_LAB
            Bench.mark("launch: spare web process asked")
        #endif
    }

    /// the page launch will show gets its web view, unloaded, once a window is on screen (or
    /// after 1 s), so building it never delays the window and overlaps the rule-list lookup
    private func makeLaunchPageOnceVisible() async {
        await untilWindowVisible()
        #if ARTEMIS_LAB
            Bench.mark("launch page: window visible")
        #endif
        guard let tab = selectedTab ?? currentSpace.firstOpenTab else { return }
        _ = tab.webView
    }

    /// give the current space a valid selection and warm it. a closed Scout or
    /// incognito window falls back onto the shared spaces, which it must leave alone
    func prepareCurrentSpace() {
        guard kind == .main || privateSpace != nil else { return }
        let space = currentSpace
        if space.selectedTab == nil, let first = space.firstOpenTab {
            space.selectedTabID = first.id
        }
        // warm what the space shows: its favourite, or its focused tab and every pane of its split
        // once no lock hides it; unlocking prepares the space again
        activateSplit(for: SpaceLock.shared.unlocked(selectedTab, in: space))
        settleSelection()
    }

    /// load every lazy pane of the split `tab` belongs to, or just `tab`; `space`
    /// is the one holding `tab`, the current one by default
    private func activateSplit(for tab: BrowserTab?, in space: Space? = nil) {
        guard let tab else { return }
        let space = space ?? currentSpace
        if let group = space.splitGroup(containing: tab.id) {
            for pane in space.tabs(in: group) { pane.activateIfNeeded() }
        } else {
            tab.activateIfNeeded()
        }
    }

    // MARK: - Split view

    /// the split shown in the content area, or nil for the single-tab view. shown
    /// only when the focused space tab belongs to a group and no favourite is focused
    var displayedSplitGroup: SplitGroup? {
        shownSplit(in: currentSpace)
    }


    /// `displayedSplitGroup`, but nil while it is a locked space's
    var unlockedSplitGroup: SplitGroup? { unlockedContentTab == nil ? nil : displayedSplitGroup }

    /// the live tabs of the shown split, in pane order
    private var displayedSplitTabs: [BrowserTab] {
        guard let group = displayedSplitGroup else { return [] }
        return currentSpace.tabs(in: group)
    }

    /// tabs marked with ⌘/⇧-click in the sidebar, the target of every bulk action
    var selection: Set<BrowserTab.ID> = [] { didSet { if selection != oldValue { tellPanels() } } }

    /// the selected tabs in list order, so a bulk action happens top to bottom; none while the space is locked
    var selectedTabs: [BrowserTab] {
        SpaceLock.shared.isLocked(currentSpace) ? [] : currentSpace.tabs.filter { selection.contains($0.id) }
    }

    /// ⌘-click toggles a tab in the selection, seeding it with the focused
    /// tab so the first ⌘-click already pairs two tabs
    func toggleSelection(_ tab: BrowserTab) {
        if selection.isEmpty, let sel = selectedTabID, sel != tab.id,
            currentSpace.tabs.contains(where: { $0.id == sel })
        {
            selection.insert(sel)
        }
        if selection.contains(tab.id) {
            selection.remove(tab.id)
        } else {
            selection.insert(tab.id)
        }
    }

    /// ⇧-click selects the range from the focused tab to `tab` (in list order)
    func extendSelection(to tab: BrowserTab) {
        // the range spans what you can see: a shift-click must never reach into
        // a folded folder and stage tabs for a bulk close you can't look at
        let ordered = currentSpace.visibleRows.flatMap(\.tabs)
        guard let target = ordered.firstIndex(where: { $0.id == tab.id }) else { return }
        guard let anchorID = selectedTabID,
            let anchor = ordered.firstIndex(where: { $0.id == anchorID })
        else {
            toggleSelection(tab)
            return
        }
        for i in min(anchor, target)...max(anchor, target) {
            selection.insert(ordered[i].id)
        }
    }

    func clearSelection() {
        if !selection.isEmpty { selection = [] }
    }

    // MARK: Acting on the selection

    /// close every selected tab as one act, so one ⇧⌘T brings them all back
    func closeSelection() {
        let doomed = selectedTabs
        guard !doomed.isEmpty else { return }
        let act = ClosedAct(name: doomed.count == 1 ? "Close Tab" : "Close \(doomed.count) Tabs")
        for tab in doomed { close(tab, act: act, wakesSuccessor: false) }
        prepareCurrentSpace()
        clearSelection()
    }

    /// the space's other Today tabs, or only those below `tab`, reopened together by ⌘⇧T
    func closeTodayTabs(besides tab: BrowserTab, onlyBelow: Bool) {
        let today = currentSpace.todayTabs
        guard let index = today.firstIndex(where: { $0.id == tab.id }) else { return }
        let doomed = onlyBelow ? Array(today[(index + 1)...]) : today.filter { $0.id != tab.id }
        let act = ClosedAct(name: onlyBelow ? "Close Tabs Below" : "Close Other Unpinned Tabs")
        for other in doomed { close(other, act: act, wakesSuccessor: false) }
        prepareCurrentSpace()
    }

    func setPinnedForSelection(_ pinned: Bool) {
        let moving = selectedTabs.filter { $0.isPinned != pinned }
        let noun = moving.count == 1 ? "Tab" : "\(moving.count) Tabs"
        recordingLayout(pinned ? "Pin \(noun)" : "Unpin \(noun)") {
            // pinning appends each at the foot of the pins, unpinning puts each at the top of Today
            for tab in pinned ? moving : moving.reversed() { togglePin(tab) }
        }
        clearSelection()
    }

    func setMutedForSelection(_ muted: Bool) {
        for tab in selectedTabs where tab.isMuted != muted { tab.toggleMuted() }
        clearSelection()
    }

    /// put the selection to sleep now, sparing whatever is on screen or in use; what stays awake stays selected
    func hibernateSelection() {
        let tabs = selectedTabs
        Task {
            for tab in tabs {
                await tab.sleepIfIdle(asked: true) { [weak self] in self?.visibleTabIDs.contains(tab.id) == false }
                if tab.pendingURL != nil { selection.remove(tab.id) }
            }
        }
    }

    func moveSelection(to space: Space) {
        let moving = selectedTabs
        recordingLayout(moving.count == 1 ? "Move Tab" : "Move \(moving.count) Tabs") {
            for tab in moving { moveTab(tab, toSpace: space) }
        }
        clearSelection()
    }

    /// tile every tab in the split selection together, focusing the one that was
    /// already focused (or the first)
    func createSplitFromSelection() {
        let chosen = selectedTabs
        guard chosen.count >= SplitGroup.minPanes else { return }
        let anchor = chosen.first { $0.id == selectedTabID } ?? chosen.first
        createSplit(chosen, anchor: anchor)
        clearSelection()
    }

    /// tile `tabs` as a new split in the current space around `anchor`, which keeps
    /// its slot, section and focus; the rest join beside it in that section. nil
    /// if fewer than two valid panes
    @discardableResult
    func createSplit(
        _ tabs: [BrowserTab], anchor: BrowserTab? = nil,
        orientation: SplitOrientation? = nil
    ) -> SplitGroup? {
        recordingLayout("Split View") { () -> SplitGroup? in
            let space = currentSpace
            // de-dupe, keep order, only this space's own non-favourite tabs
            var members: [BrowserTab] = []
            for tab in tabs where !tab.isEssential
                && space.tabs.contains(where: { $0.id == tab.id })
                && !members.contains(where: { $0.id == tab.id }) {
                members.append(tab)
            }
            guard members.count >= SplitGroup.minPanes else { return nil }
            var members4 = Array(members.prefix(SplitGroup.maxPanes))
            let anchorTab = anchor.flatMap { a in members.first { $0.id == a.id } } ?? members4[0]
            // past the cap the anchor still takes the last place
            if !members4.contains(where: { $0.id == anchorTab.id }) { members4[members4.count - 1] = anchorTab }

            // members leave their old splits, which keep any two panes left behind
            for member in members4 { detachFromSplit(member) }
            gather(members4, anchor: anchorTab, in: space)
            // an anchor that was a middle pane leaves its old split's panes apart
            regroupContiguous(in: space)
            let group = SplitGroup(
                tabIDs: members4.map(\.id),
                orientation: orientation ?? SplitOrientation.defaultForNewSplits)
            // opt-in: new splits can start in linked mode (first pane's links open in
            // the second), set in Customization
            if UserDefaults.standard.bool(forKey: "defaultSplitLinked"), group.tabIDs.count >= 2 {
                group.linkSourceID = group.tabIDs[0]
                group.linkTargetID = group.tabIDs[1]
            }
            space.splitGroups.append(group)
            for member in members4 { member.activateIfNeeded() }
            selectedTabID = anchorTab.id
            scheduleSave()
            return group
        }
    }

    /// add `tab` as another pane in `group` at `index` (default: end), keeping
    /// the run contiguous at the group's current spot, and focus it. no-op past
    /// the pane cap
    func addToSplit(_ group: SplitGroup, tab: BrowserTab, at index: Int? = nil) {
        recordingLayout("Add to Split") {
            let space = currentSpace
            guard !tab.isEssential, !group.contains(tab.id),
                group.tabIDs.count < SplitGroup.maxPanes,
                space.tabs.contains(where: { $0.id == tab.id }),
                let anchor = space.tabs(in: group).first
            else { return }
            // pull it out of any other split first
            if let other = space.splitGroup(containing: tab.id), other.id != group.id {
                other.removeLeaf(tab.id)
                if other.leafCount < SplitGroup.minPanes { dissolveSplit(other) }
            }
            let slot = max(0, min(index ?? group.leafCount, group.leafCount))
            var members = space.tabs(in: group)
            members.insert(tab, at: min(slot, members.count))
            // anchor stays an existing pane, so the run keeps its place in the list
            gather(members, anchor: anchor, in: space)
            group.appendLeaf(tab.id, at: slot)
            tab.activateIfNeeded()
            selectedTabID = tab.id
            scheduleSave()
        }
    }

    /// drop `tab` into `group` beside a pane or at the group's outer edge, keeping
    /// the run contiguous, and focus it; no-op past the pane cap
    func addPane(_ tab: BrowserTab, to group: SplitGroup, target: SplitDropTarget) {
        recordingLayout("Add to Split") {
            let space = currentSpace
            guard !tab.isEssential, !group.contains(tab.id),
                group.leafCount < SplitGroup.maxPanes,
                space.tabs.contains(where: { $0.id == tab.id })
            else { return }
            // pull it out of any other split first
            if let other = space.splitGroup(containing: tab.id), other.id != group.id {
                other.removeLeaf(tab.id)
                if other.leafCount < SplitGroup.minPanes { dissolveSplit(other) }
            }
            switch target {
            case .paneEdge(let leaf, let edge):
                guard group.contains(leaf) else { return }
                group.insertLeaf(tab.id, beside: leaf, axis: edge.axis, before: edge.before)
            case .outerEdge(let edge):
                group.insertLeaf(tab.id, atOuterEdge: edge.axis, before: edge.before)
            }
            if UserDefaults.standard.autoResizeSplitOnDrag {
                group.root = group.root.balancedRatios()
            }
            // keep the group's panes contiguous in the tab list (anchor on an existing
            // pane, so the run keeps its place)
            let members = space.tabs(in: group)
            if let anchor = members.first(where: { $0.id != tab.id }) { gather(members, anchor: anchor, in: space) }
            tab.activateIfNeeded()
            selectedTabID = tab.id
            scheduleSave()
        }
    }

    /// start a split by dropping `tab` against the lone focused page on a given
    /// edge (the side + axis come from the edge) — the single-page content drop
    @discardableResult
    func createSplit(
        dropping tab: BrowserTab, onto focused: BrowserTab, edge: SplitBoxEdge
    ) -> SplitGroup? {
        let members = edge.before ? [tab, focused] : [focused, tab]
        return createSplit(members, anchor: focused, orientation: edge.axis)
    }

    /// remove a single pane from its split, keeping the tab open in the space.
    /// dissolves the split if it falls below two panes; a focused pane hands focus
    /// to the pane that stays, so what is left of the split stays on screen
    func removeFromSplit(_ tab: BrowserTab) {
        recordingLayout("Remove from Split") {
            let space = currentSpace
            guard let group = space.splitGroup(containing: tab.id) else { return }
            let survivor = selectedTabID == tab.id ? group.follower(of: tab.id) : nil
            group.removeLeaf(tab.id)
            tab.touch()
            if group.leafCount < SplitGroup.minPanes {
                dissolveSplit(group)
            } else {
                // the removed pane still sits between the survivors in the tab order
                regroupContiguous(in: space)
            }
            if let survivor { selectedTabID = survivor }
            scheduleSave()
        }
    }

    /// disband a split — its tabs stay open and where they are, just no longer
    /// tiled. focus is untouched (still on a former pane → single view)
    func dissolveSplit(_ group: SplitGroup) {
        recordingLayout("Unsplit") {
            for space in allSpaces { space.splitGroups.removeAll { $0.id == group.id } }
        }
        // its panes start their archive clock as loose tabs
        for tab in allTabs where group.contains(tab.id) { tab.touch() }
        scheduleSave()
    }

    /// move a whole split (all panes, kept contiguous) to a new spot in the tab
    /// list — reordering it as a unit, like dragging a single tab. panes are
    /// coerced into the target pinned/today section
    func moveGroup(_ group: SplitGroup, to container: SidebarContainer, at index: Int) {
        recordingLayout("Move Split") {
            let space = currentSpace
            let members = group.tabIDs.compactMap { id in space.tabs.first { $0.id == id } }
            guard !members.isEmpty else { return }
            let pinned = space.section(of: container) == .pinned
            for member in members where pinned && member.pinnedURL == nil {
                member.pinnedURL = member.url ?? member.lastAttemptedURL ?? member.pendingURL
            }
            for member in members { space.removeEntry(.tab(member.id)) }
            var list = space.entries(in: container)
            list.insert(
                contentsOf: members.map { SidebarEntry.tab($0.id) },
                at: max(0, min(index, list.count)))
            space.setEntries(list, in: container)
            space.normalizeTree()
            scheduleSave()
        }
    }

    /// reorder a lifted pane back into its own split at a new slot, keeping the
    /// sidebar run contiguous and the pane focused — the drop end of pulling a
    /// single pane out and sliding it left/right within the split
    func movePaneInSplit(_ group: SplitGroup, tab: BrowserTab, to index: Int) {
        var order = group.tabIDs
        guard let from = order.firstIndex(of: tab.id), from != index else { return }
        // sidebar reordering is a 1-D gesture, so it flattens the (possibly 2-D)
        // tiling back to a single flat split in the new pane order
        order.remove(at: from)
        order.insert(tab.id, at: max(0, min(index, order.count)))
        recordingLayout("Rearrange Split") {
            group.flatten(order: order)
            let space = currentSpace
            let members = space.tabs(in: group)
            if let anchor = members.first { gather(members, anchor: anchor, in: space) }
        }
        selectedTabID = tab.id
        scheduleSave()
    }

    /// keep each split group's members contiguous in the tab order so the sidebar
    /// renders one unbroken block. pulls every group's tabs together at the
    /// position of its earliest member, preserving pane order
    private func regroupContiguous(in space: Space) {
        for group in space.splitGroups {
            let members = group.tabIDs.compactMap { id in space.tabs.first { $0.id == id } }
            guard members.count == group.tabIDs.count, let anchor = members.first else { continue }
            gather(members, anchor: anchor, in: space)
        }
    }

    /// a divider drag ended: its ratios land on the split's tree and are saved
    func commitSplitLayout(_ group: SplitGroup) {
        group.endResize()
        scheduleSave()
    }

    /// rearrange a split's panes by dropping one beside another (`axis`/`before`),
    /// against a whole-group outer edge, or onto another pane's centre to swap.
    /// the dragged pane stays focused
    func rearrangeSplit(_ group: SplitGroup, _ action: SplitRearrange) {
        // a pane closed while the drag was in flight is no longer a place to drop or a pane to move
        guard group.contains(action.draggedID) else { return }
        if case .besideLeaf(_, let target, _, _) = action, !group.contains(target) { return }
        recordingLayout("Rearrange Split") {
            // linking points at tab ids, so it survives a move — but `removeLeaf` drops
            // it when an endpoint is the moved pane; restore both ends after
            let savedSource = group.linkSourceID
            let savedTarget = group.linkTargetID
            switch action {
            case .besideLeaf(let dragged, let target, let axis, let before):
                guard dragged != target else { return }
                // pull the pane out first, then drop it into the new half — otherwise
                // it'd be duplicated (it's still in the tree)
                group.removeLeaf(dragged)
                group.insertLeaf(dragged, beside: target, axis: axis, before: before)
            case .outerEdge(let dragged, let axis, let before):
                group.removeLeaf(dragged)
                group.insertLeaf(dragged, atOuterEdge: axis, before: before)
            }
            if group.linkSourceID == nil, let savedSource, let savedTarget,
                group.contains(savedSource), group.contains(savedTarget)
            {
                group.linkSourceID = savedSource
                group.linkTargetID = savedTarget
            }
            // re-even every split level so the panes stay balanced (Settings toggle)
            if UserDefaults.standard.autoResizeSplitOnDrag {
                group.root = group.root.balancedRatios()
            }
            // the sidebar row lists the panes in the tiling's order, which a sidebar drop counts slots by
            regroupContiguous(in: currentSpace)
            selectedTabID = action.draggedID
            scheduleSave()
        }
    }

    /// link `source`'s plain link clicks to open in the chosen `target` pane
    func setSplitLink(_ group: SplitGroup, source: BrowserTab.ID, target: BrowserTab.ID) {
        guard source != target, group.contains(source), group.contains(target) else { return }
        recordingLayout("Link Panes") {
            group.linkSourceID = source
            group.linkTargetID = target
        }
        scheduleSave()
    }

    /// drop a split's linking entirely
    func clearSplitLink(_ group: SplitGroup) {
        recordingLayout("Unlink Panes") {
            group.linkSourceID = nil
            group.linkTargetID = nil
        }
        scheduleSave()
    }

    /// off → the focused pane feeds its `follower`; on → independent again
    func toggleSplitLinked(_ group: SplitGroup) {
        if group.isLinked {
            clearSplitLink(group)
        } else if let leader = [selectedTabID, group.lastFocusedID, group.tabIDs.first].compactMap({ $0 }).first(where: group.contains),
            let follower = group.follower(of: leader)
        {
            setSplitLink(group, source: leader, target: follower)
        }
    }

    /// route a plain link click off an app's site to the browser, or from a split's
    /// link-source pane into its target pane. returns true when it consumed the
    /// navigation (the caller cancels the in-pane load)
    func routeLinkedNavigation(from tab: BrowserTab, to url: URL) -> Bool {
        guard tab.mayOpen(url) else { return false }
        if let webApp, !webApp.keepsLinks, !webApp.covers(url), let space = webApp.space(in: spaces) {
            Task { await Self.openInBrowser(url, into: space) }
            return true
        }
        guard let space = space(of: tab), let group = space.splitGroup(containing: tab.id),
            ExternalSchemes.isInternal(url.scheme), group.isLinked, group.linkSourceID == tab.id,
            let targetID = group.linkTargetID,
            let target = space.tabs.first(where: { $0.id == targetID })
        else { return false }
        target.load(url)  // focus stays on the source so you can keep clicking
        return true
    }

    /// keyboard/menu split toggle: unsplit if a split is shown, otherwise tile
    /// the focused tab with a partner: the next tab round from it in no split, in its
    /// section where there is one, or a fresh tab when there's none
    func toggleSplit() {
        let staged = selectedTabs.count >= SplitGroup.minPanes
        recordingLayout(staged || displayedSplitGroup == nil ? "Split View" : "Unsplit") {
            // a staged multi-selection wins — tile exactly those
            if staged {
                createSplitFromSelection()
                return
            }
            if let group = displayedSplitGroup {
                dissolveSplit(group)
                return
            }
            // a favourite on screen can't tile, and the tab under it may be a pane
            guard activeEssentialID == nil,
                let focused = selectedTab(in: currentSpace), !focused.isEssential
            else { return }
            let tabs = currentSpace.tabs
            let at = tabs.firstIndex { $0.id == focused.id } ?? 0
            let free = (tabs[(at + 1)...] + tabs[..<at]).filter { currentSpace.splitGroup(containing: $0.id) == nil }
            let partner = free.first { $0.isPinned == focused.isPinned }
                ?? free.first
                ?? newTab(select: false)
            createSplit([focused, partner], anchor: focused)
        }
    }

    /// cycle focus to the next/previous pane within the shown split (⌥⌘] / ⌥⌘[)
    func focusAdjacentPane(_ offset: Int) {
        guard let group = displayedSplitGroup,
            let sel = selectedTabID(in: currentSpace),
            let i = group.tabIDs.firstIndex(of: sel)
        else { return }
        let next = (i + offset + group.tabIDs.count) % group.tabIDs.count
        selectedTabID = group.tabIDs[next]
    }

    /// ⌃⇧1…4: focus a split pane by its position, left to right
    func focusPane(at index: Int) {
        guard let group = displayedSplitGroup, group.tabIDs.indices.contains(index)
        else { return }
        selectedTabID = group.tabIDs[index]
    }

    /// pull `members` together as consecutive siblings at `anchor`'s slot, in the
    /// given order, so the split draws as one unbroken row. members are coerced
    /// into the anchor's container — a split lives in exactly one of them
    private func gather(_ members: [BrowserTab], anchor: BrowserTab, in space: Space) {
        for member in members where member.id != anchor.id {
            space.removeEntry(.tab(member.id))
        }
        guard let (container, index) = space.removeEntry(.tab(anchor.id)) else { return }
        if space.section(of: container) == .pinned {
            for member in members where member.pinnedURL == nil {
                member.pinnedURL = member.url ?? member.lastAttemptedURL ?? member.pendingURL
            }
        }
        var list = space.entries(in: container)
        list.insert(contentsOf: members.map { SidebarEntry.tab($0.id) }, at: min(index, list.count))
        space.setEntries(list, in: container)
        space.normalizeTree()
    }

    // MARK: - Folders

    /// a new, empty folder in `space`, else the current one, or nil at the nesting cap.
    /// `live` makes it a live folder
    @discardableResult
    func newFolder(
        named name: String = "New Folder", in container: SidebarContainer = .section(.today),
        at index: Int? = nil, space: Space? = nil, live: LiveFolder? = nil
    ) -> TabFolder? {
        let space = space ?? currentSpace
        guard space.canNestFolder(in: container) else { return nil }
        return recordingLayout(live == nil ? "New Folder" : "New Live Folder") { () -> TabFolder in
            let folder = TabFolder(name: name)
            folder.live = live
            space.folders.append(folder)
            space.insertEntry(
                .folder(folder.id), into: container,
                at: index ?? space.entries(in: container).count)
            space.normalizeTree()
            scheduleSave()
            return folder
        }
    }

    /// "New Folder with N Tabs": the folder takes the topmost tab's slot, and the
    /// tabs move into it in the order they were shown
    @discardableResult
    func newFolder(with tabs: [BrowserTab]) -> TabFolder? {
        recordingLayout("New Folder") { () -> TabFolder? in
            let space = currentSpace
            let members = tabs.filter { tab in space.tabs.contains { $0.id == tab.id } }
            guard let first = members.first else { return nil }
            let container = space.parent(of: .tab(first.id)) ?? .section(.today)
            let index = space.entries(in: container).firstIndex(of: .tab(first.id)) ?? 0
            guard let folder = newFolder(in: container, at: index) else { return nil }
            for member in members {
                space.moveEntry(
                    .tab(member.id), to: .folder(folder.id), at: folder.children.count)
            }
            space.normalizeTree()
            clearSelection()
            scheduleSave()
            return folder
        }
    }

    func rename(_ folder: TabFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = folder.name
        folder.name = trimmed.isEmpty ? "New Folder" : trimmed
        guard folder.name != old else { return }
        let id = folder.id
        undo.registerUndo(withTarget: self) { manager in
            guard let folder = manager.allSpaces.lazy.compactMap({ $0.folder(id) }).first else { return }
            manager.rename(folder, to: old)
        }
        undo.setActionName("Rename Folder")
        scheduleSave()
    }

    /// "Stop Updating": the folder keeps its rows as plain tabs
    func stopUpdating(_ folder: TabFolder) {
        recordingLayout("Stop Updating") { folder.live = nil }
        scheduleSave()
    }

    /// opening a live folder refreshes it, unless it was tried in the last two minutes
    func setExpanded(_ folder: TabFolder, _ expanded: Bool) {
        folder.isExpanded = expanded
        scheduleSave()
        if expanded, let live = folder.live,
            -(live.attempted ?? live.fetched ?? .distantPast).timeIntervalSinceNow > 120,
            let space = spaces.first(where: { $0.folder(folder.id) === folder })
        {
            Task { await refreshLive(folder, in: space) }
        }
    }

    func setPinnedCollapsed(_ space: Space, _ collapsed: Bool) {
        space.pinnedCollapsed = collapsed
        scheduleSave()
    }

    /// move a folder — its whole subtree travels with it. a folder can't be
    /// dropped inside itself, which is the one move that would make the tree a cycle
    func moveFolder(_ folder: TabFolder, to container: SidebarContainer, at index: Int) {
        let space = currentSpace
        guard !space.container(container, isWithin: folder.id),
            space.canNest(folder, in: container)
        else { return }
        recordingLayout("Move Folder") {
            space.moveEntry(.folder(folder.id), to: container, at: index)
            space.normalizeTree()
        }
        scheduleSave()
    }

    /// dissolve the folder, its children rising into the folder's own slot
    func ungroup(_ folder: TabFolder) {
        let space = currentSpace
        let filed = space.tabIDs(under: .folder(folder.id))
        recordingLayout("Ungroup Folder") {
            guard let (container, index) = space.removeEntry(.folder(folder.id)) else { return }
            var list = space.entries(in: container)
            list.insert(contentsOf: folder.children, at: min(index, list.count))
            space.setEntries(list, in: container)
            space.folders.removeAll { $0.id == folder.id }
            space.normalizeTree()
            for tab in space.tabs where filed.contains(tab.id) && !tab.isPinned && !space.isFoldered(tab.id) { tab.touch() }
        }
        scheduleSave()
    }

    /// close everything filed under the folder and delete it as one act, so ⇧⌘T or ⌘Z
    /// brings back the whole thing, nested and empty folders included
    func closeFolder(_ folder: TabFolder, act: ClosedAct? = nil) {
        let space = allSpaces.first { $0.folder(folder.id) === folder } ?? currentSpace
        let act = act ?? ClosedAct(name: "Delete Folder")
        let container = space.parent(of: .folder(folder.id)) ?? .section(.today)
        let index = space.entries(in: container).firstIndex(of: .folder(folder.id)) ?? 0

        var nodes = [
            ClosedFolder.Node(
                id: folder.id, name: folder.name, isExpanded: folder.isExpanded, parent: nil, live: folder.live)
        ]
        func walk(_ parent: TabFolder) {
            for case .folder(let id) in parent.children {
                guard let child = space.folder(id) else { continue }
                nodes.append(
                    ClosedFolder.Node(
                        id: id, name: child.name, isExpanded: child.isExpanded, parent: parent.id,
                        live: child.live))
                walk(child)
            }
        }
        walk(folder)

        // close the tabs while the tree still says where each one lived
        let doomed = space.tabIDs(under: .folder(folder.id))
            .compactMap { id in space.tabs.first { $0.id == id } }
        for tab in doomed { close(tab, act: act, wakesSuccessor: false) }
        prepareCurrentSpace()

        space.removeEntry(.folder(folder.id))
        space.folders.removeAll { removed in nodes.contains { $0.id == removed.id } }
        space.normalizeTree()
        // incognito leaves no trace, the undo stack included
        if kind != .incognito {
            closedFolders.insert(
                ClosedFolder(
                    act: act, spaceID: space.id, container: container, index: index,
                    nodes: nodes, closedAt: Date()),
                at: 0)
            while closedFolders.count > Self.closedTabLimit {
                let dropped = closedFolders.removeLast()
                if !closedTabs.contains(where: { $0.act === dropped.act }) { forget(dropped.act) }
            }
            if !act.isRegistered { registerReopen(act) }
        }
        scheduleSave()
    }

    /// put a removed folder shape back, parents before children
    private func restore(_ closed: ClosedFolder) {
        guard let space = spaces.first(where: { $0.id == closed.spaceID }) else { return }
        for node in closed.nodes where space.folder(node.id) == nil {
            let folder = TabFolder(id: node.id, name: node.name, isExpanded: node.isExpanded)
            folder.live = node.live
            space.folders.append(folder)
            if let parent = node.parent, space.folder(parent) != nil {
                space.insertEntry(
                    .folder(node.id), into: .folder(parent),
                    at: space.entries(in: .folder(parent)).count)
            } else {
                // the folder it hung in may itself be gone by now
                var container = closed.container
                if case .folder(let id) = container, space.folder(id) == nil {
                    container = .section(.today)
                }
                space.insertEntry(.folder(node.id), into: container, at: closed.index)
            }
        }
        space.normalizeTree()
        LiveRefresh.shared.reschedule()
        scheduleSave()
    }

    /// drop a tab from whatever split it's in, in whichever space holds it (used
    /// when a tab leaves a space's tab list — closed, promoted to a favourite,
    /// archived). dissolves a split that falls below two panes
    private func detachFromSplit(_ tab: BrowserTab) {
        for space in allSpaces {
            guard let group = space.splitGroup(containing: tab.id) else { continue }
            group.removeLeaf(tab.id)
            if group.leafCount < SplitGroup.minPanes {
                space.splitGroups.removeAll { $0.id == group.id }
                // the pane left behind starts its archive clock as a loose tab
                for left in space.tabs where group.contains(left.id) { left.touch() }
            }
            return
        }
    }

    // MARK: - Undoing layout

    /// runs `body` as one ⌘Z named `action` that puts back whatever it moved, pinned,
    /// filed or tiled; a call inside another joins it, and a change to nothing registers nothing
    @discardableResult
    func recordingLayout<T>(_ action: String, _ body: () -> T) -> T {
        guard layoutDepth == 0, undo.isUndoRegistrationEnabled else { return body() }
        layoutDepth += 1
        let before = sidebarLayout()
        let result = body()
        layoutDepth -= 1
        registerLayout(LayoutChange(from: sidebarLayout(), to: before), as: action)
        return result
    }

    private func registerLayout(_ change: LayoutChange, as action: String) {
        guard !change.isEmpty else { return }
        undo.registerUndo(withTarget: self) { manager in
            let locked = manager.allSpaces.filter { SpaceLock.shared.isLocked($0) && change.spaces.contains($0.id) }
            guard !locked.isEmpty else { return manager.apply(change, as: action) }
            // past the prompt the redo lands on the undo stack, so a second ⌘Z puts it back
            Task {
                for space in locked {
                    guard await SpaceLock.shared.unlock(space, to: "undo \(action.lowercased())") else { return }
                }
                manager.apply(change, as: action)
            }
        }
        undo.setActionName(action)
    }

    /// every space and favourites grid this window reaches, by id
    private func sidebarLayout() -> SidebarLayout {
        var layout = SidebarLayout()
        for space in allSpaces {
            layout.lists[.init(owner: space.id, container: .section(.pinned))] = space.pinnedEntries
            layout.lists[.init(owner: space.id, container: .section(.today))] = space.todayEntries
            for folder in space.folders {
                layout.lists[.init(owner: space.id, container: .folder(folder.id))] = folder.children
                layout.folders[folder.id] = .init(
                    space: space.id, name: folder.name, isExpanded: folder.isExpanded, live: folder.live)
            }
            for group in space.splitGroups {
                layout.splits[group.id] = .init(
                    space: space.id, root: group.root, linkSourceID: group.linkSourceID,
                    linkTargetID: group.linkTargetID)
            }
            for tab in space.tabs { layout.anchors[tab.id] = tab.pinnedURL }
            layout.selections[space.id] = selectedTabID(in: space)
            layout.favourites[space.id] = essential(in: space)?.id
        }
        for profile in profiles {
            layout.lists[.init(owner: profile.id, container: nil)] = profile.essentials.map { .tab($0.id) }
            for tab in profile.essentials { layout.anchors[tab.id] = tab.pinnedURL }
        }
        return layout
    }

    /// bring back `change.to` wherever the change differs, leaving what moved elsewhere since
    /// alone, and register the way back as the redo
    private func apply(_ change: LayoutChange, as action: String) {
        layoutDepth += 1
        defer { layoutDepth -= 1 }
        let (from, to, moved) = (change.from, change.to, change.moved)
        let spaces = allSpaces
        var live: [BrowserTab.ID: BrowserTab] = [:]
        for tab in spaces.flatMap(\.tabs) + core.allEssentials where live[tab.id] == nil { live[tab.id] = tab }

        func discard(_ tab: BrowserTab) {
            detachFromSplit(tab)
            for space in spaces { space.tabs.removeAll { $0 === tab } }
            live[tab.id] = nil
            SpotlightIndex.forget(.items([tab.id]))
            letGo(of: tab)
        }
        // a tab the change opened closes, and the redo opens it again
        var closed: [BrowserTab.ID: LayoutChange.Page] = [:]
        for id in from.tabIDs.subtracting(to.tabIDs) {
            guard let tab = live[id] else { continue }
            if !tab.isPrivate {
                closed[id] = .init(
                    url: tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL, title: tab.title, name: tab.customName,
                    state: tab.persistableInteractionState,
                    profile: overrideStore(of: tab) == nil ? nil : tab.profileID, keepsLoaded: tab.keepsLoaded,
                    homeLanding: tab.homeLanding)
            }
            discard(tab)
        }
        for (id, page) in change.opened where live[id] == nil {
            let own = TabProfiles.isOn ? page.profile : nil
            guard let owner = to.lists.first(where: { $0.value.contains(.tab(id)) })?.key.owner,
                let store = own.map({ core.profile($0)?.dataStore })
                    ?? spaces.first(where: { $0.id == owner }).map(dataStore(for:))
                    ?? core.profile(owner)?.dataStore
            else { continue }
            let tab =
                page.url.map { BrowserTab(id: id, restoring: $0, pinned: false, dataStore: store) }
                ?? BrowserTab(id: id, configuration: BrowserTab.defaultConfiguration(dataStore: store))
            tab.customName = page.name
            tab.keepsLoaded = page.keepsLoaded
            // the anchor first: setting it clears the landing
            tab.pinnedURL = to.anchors[id]
            tab.homeLanding = page.homeLanding
            tab.adopt(restoredTitle: page.title)
            tab.adopt(interactionState: page.state)
            tab.hasUnsavedState = true
            wire(tab)
            ExtensionManager.shared.tabDidOpen(tab)
            live[id] = tab
        }

        // lift what moved. a folder the change made goes, and what was filed in it since stays
        // where it sat, all but a live folder's own rows
        for space in spaces {
            for entry in moved where space.parent(of: entry) != nil {
                guard case .folder(let id) = entry, to.folders[id] == nil, let folder = space.folder(id),
                    let (container, index) = space.removeEntry(entry)
                else {
                    space.removeEntry(entry)
                    continue
                }
                var slot = index
                for child in folder.children where !moved.contains(child) {
                    if case .tab(let tab) = child, folder.live?.items[tab] != nil, let tab = live[tab] {
                        discard(tab)
                        continue
                    }
                    space.insertEntry(child, into: container, at: slot)
                    slot += 1
                }
                folder.live?.items = [:]
                folder.live?.fetched = nil
                space.folders.removeAll { $0 === folder }
            }
        }
        var lifted: [(Profile, BrowserTab)] = []
        for profile in profiles {
            lifted += profile.essentials.filter { moved.contains(.tab($0.id)) }.map { (profile, $0) }
            profile.essentials.removeAll { moved.contains(.tab($0.id)) }
        }

        // each moved entry goes in after the nearest of its old neighbours still there
        func slot(after list: ArraySlice<SidebarEntry>, in here: [SidebarEntry]) -> Int {
            list.last { here.contains($0) }.flatMap { here.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        }
        for space in spaces {
            func adopt(_ entry: SidebarEntry) -> Bool {
                switch entry {
                case .tab(let id):
                    guard let tab = live[id] else { return false }
                    guard !space.tabs.contains(where: { $0 === tab }) else { return true }
                    let own = change.opened[id]?.profile == nil ? overrideStore(of: tab) : tab.dataStore
                    for other in spaces { other.tabs.removeAll { $0 === tab } }
                    lifted.removeAll { $0.1 === tab }
                    tab.isEssential = false
                    tab.rebuildWebView(with: own ?? dataStore(for: space))
                    space.tabs.append(tab)
                    return true
                case .folder(let id):
                    if space.folder(id) != nil { return true }
                    guard let shape = to.folders[id], shape.space == space.id else { return false }
                    let folder = TabFolder(id: id, name: shape.name, isExpanded: shape.isExpanded)
                    folder.live = shape.live
                    space.folders.append(folder)
                    return true
                }
            }
            func place(_ container: SidebarContainer) {
                let list = to.lists[.init(owner: space.id, container: container)] ?? []
                for (i, entry) in list.enumerated() {
                    if moved.contains(entry), space.parent(of: entry) == nil, adopt(entry) {
                        let at = slot(after: list[..<i], in: space.entries(in: container))
                        space.insertEntry(entry, into: container, at: at)
                    }
                    if case .folder(let id) = entry, space.folder(id) != nil { place(.folder(id)) }
                }
            }
            place(.section(.pinned))
            place(.section(.today))
        }
        for profile in profiles {
            let list = to.lists[.init(owner: profile.id, container: nil)] ?? []
            for (i, entry) in list.enumerated() where moved.contains(entry) {
                guard case .tab(let id) = entry, let tab = live[id],
                    !profile.essentials.contains(where: { $0 === tab })
                else { continue }
                for space in spaces {
                    space.removeEntry(entry)
                    space.tabs.removeAll { $0 === tab }
                }
                lifted.removeAll { $0.1 === tab }
                tab.isEssential = true
                tab.isPinned = false
                tab.rebuildWebView(with: profile.dataStore)
                let at = slot(after: list[..<i], in: profile.essentials.map { .tab($0.id) })
                profile.essentials.insert(tab, at: at)
            }
        }
        // a favourite with nowhere to go stays a favourite
        for (profile, tab) in lifted { profile.essentials.append(tab) }

        for (id, shape) in to.folders where from.folders[id] != shape {
            guard let folder = spaces.lazy.compactMap({ $0.folder(id) }).first else { continue }
            folder.name = shape.name
            folder.isExpanded = shape.isExpanded
            if folder.live !== shape.live { folder.live = shape.live }
        }
        for id in Set(from.splits.keys).union(to.splits.keys) where from.splits[id] != to.splits[id] {
            let shape = to.splits[id]
            for space in spaces where space.id != shape?.space { space.splitGroups.removeAll { $0.id == id } }
            guard let shape, let space = spaces.first(where: { $0.id == shape.space }) else { continue }
            let group = space.splitGroups.first { $0.id == id } ?? SplitGroup(id: id, root: shape.root)
            if !space.splitGroups.contains(where: { $0 === group }) { space.splitGroups.append(group) }
            group.root = shape.root
            group.linkSourceID = shape.linkSourceID
            group.linkTargetID = shape.linkTargetID
        }
        for id in Set(from.anchors.keys).union(to.anchors.keys) where from.anchors[id] != to.anchors[id] {
            live[id]?.pinnedURL = to.anchors[id]
        }

        for space in spaces {
            // every pane is its space's own, and in one split only
            var tiled = Set<BrowserTab.ID>()
            for group in space.splitGroups {
                for id in group.tabIDs
                where !space.tabs.contains(where: { $0.id == id }) || !tiled.insert(id).inserted {
                    group.removeLeaf(id)
                }
            }
            space.splitGroups.removeAll { $0.leafCount < SplitGroup.minPanes }
            space.normalizeTree()
            regroupContiguous(in: space)
            if let id = to.selections[space.id], id != from.selections[space.id],
                space.tabs.contains(where: { $0.id == id })
            {
                setSelectedTab(id, in: space)
            } else if space.selectedTab == nil {
                space.selectedTabID = space.firstOpenTab?.id
            }
            if to.favourites[space.id] != from.favourites[space.id] { showEssential(to.favourites[space.id], in: space) }
        }
        let favourites = Set(profiles.flatMap(\.essentials).map(\.id))
        for space in spaces where space.selectedEssentialID.map(favourites.contains) == false {
            space.selectedEssentialID = nil
        }
        for window in mainWindows {
            window.essentialBySpace = window.essentialBySpace.filter { favourites.contains($0.value) }
            window.prepareCurrentSpace()
        }
        // a live folder back from a ⌘Z fills again
        for (id, shape) in to.folders where shape.live != nil && from.folders[id] == nil {
            guard let space = spaces.first(where: { $0.id == shape.space }), let folder = space.folder(id) else {
                continue
            }
            Task { await refreshLive(folder, in: space) }
        }
        LiveRefresh.shared.reschedule()
        scheduleSave()
        registerLayout(LayoutChange(from: to, to: from, opened: closed), as: action)
    }

    // MARK: - Persistence

    /// persist the session. the disk write happens off the main thread — this is
    /// called on every navigation, tab move and space switch
    func save() {
        SessionStore.saveInBackground(sessionSnapshot())
        EaselPages.notePlaces()
        if TabProfiles.isOn { TabProfiles.save(profileOverrides()) }
        saveTabStates()
        SpotlightIndex.scheduleRefresh()
    }

    /// persist synchronously, for app termination, where a background write dies
    /// with the process
    func saveNow() {
        SessionStore.save(sessionSnapshot())
        if TabProfiles.isOn { TabProfiles.save(profileOverrides(), now: true) }
        saveTabStates(immediately: true)
    }

    /// rebuild every space from `session.json` through the launch path, once a
    /// backup restore has written it, in every browser window
    func reloadFromDisk() {
        guard let session = SessionStore.load(), !session.spaces.isEmpty else { return }
        let stores = TabProfiles.restoredStores(live: Set(session.profiles.map(\.id)))
        let rebuilt = session.spaces.map { Self.makeSpace(from: $0, tabStores: stores) }
        let old = spaces.flatMap(\.tabs) + core.allEssentials
        if let shown = miniPlayer.tab, old.contains(where: { $0 === shown }) { miniPlayer.dismiss() }
        // a close's teardown, less TabStateStore.remove: a restored tab can carry the same id
        for tab in old {
            abandonQuestions(of: tab)
            ExtensionManager.shared.tabDidClose(tab)
            tab.retire()
            tab.stopLoading()
        }

        profiles = session.profiles.map(Self.makeProfile(from:))
        SitePermissionStore.copyOwedBlocks(into: profiles)
        spaces = rebuilt
        selectedSpaceID = session.selectedSpaceID.flatMap { id in
            rebuilt.contains { $0.id == id } ? id : nil
        } ?? rebuilt[0].id
        core.persistedSpaceID = selectedSpaceID

        let restored = spaces.flatMap(\.tabs) + core.allEssentials
        if !session.namesOnTabs {
            TabNameStore.shared.handOverCustomNames(to: restored, archives: profiles.map(\.archive))
        }
        for tab in restored { wire(tab) }
        for tab in core.allEssentials { tab.prefetchFavicon() }
        TabStateStore.sweep(keeping: Set((spaces.flatMap(\.tabs) + core.allEssentials).map(\.id)))
        for tab in restored { ExtensionManager.shared.tabDidOpen(tab) }
        for window in mainWindows {
            window.closeAddressEdit()
            window.essentialBySpace = rememberedEssentials
            for box in window.panels.values { box.id = nil }
            if !spaces.contains(where: { $0.id == window.selectedSpaceID }) { window.selectedSpaceID = selectedSpaceID }
            // nothing animates a restore, so the carousel and the backdrop have to be
            // put on the restored slot by hand or they park on the old one
            if let i = spaces.firstIndex(where: { $0.id == window.selectedSpaceID }) {
                window.spacePagePosition = Double(i)
                window.backdropPosition = Double(i)
            }
            window.prepareCurrentSpace()
        }
        if !SessionStore.awaitsRecovery() { ProfileStore.reconcile(keeping: Set(profiles.map(\.id))) }
        LiveRefresh.shared.reschedule()
        clearAllUndo()
    }

    /// move a tab into another space (a drag onto its icon), which then opens on it in this window;
    /// the live page moves as is within a profile and rebuilds in the new jar across profiles
    func moveTab(_ tab: BrowserTab, toSpace destination: Space) {
        guard !tab.isEssential,
            let source = spaces.first(where: { space in space.tabs.contains { $0.id == tab.id } }),
            source.id != destination.id
        else { return }
        let own = overrideStore(of: tab)
        recordingLayout("Move Tab") {
            // windows that showed it land where closing it would leave them: by their own pick,
            // or through the space's shared one
            let successor = source.successor(of: tab.id)
            let shownHere = selectedTab(in: source)?.id == tab.id
            let shownElsewhere = BrowserWindows.shared.allManagers.filter { $0 !== self && $0.panel(source.id).id == tab.id }
            detachFromSplit(tab)
            let wasSelected = source.selectedTabID == tab.id
            source.tabs.removeAll { $0.id == tab.id }
            for manager in shownElsewhere { manager.panel(source.id).id = successor }
            if shownHere { setSelectedTab(successor, in: source) } else if wasSelected { source.selectedTabID = successor }

            // a pinned tab lands in the destination's pinned run
            source.normalizeTree()
            destination.tabs.insert(
                tab, at: tab.isPinned ? destination.pinnedTabs.count : destination.tabs.count)
            destination.normalizeTree()
            showEssential(nil, in: destination)
            setSelectedTab(tab.id, in: destination)
            tab.rebuildWebView(with: own ?? dataStore(for: destination))
            tab.touch()
            if selectedSpaceID == source.id { prepareCurrentSpace() }
            scheduleSave()
        }
    }

    /// one space as the session stores it
    private func spaceData(of space: Space) -> SpaceData {
        // a tab with no url yet (a command bar left open) is not persistable.
        // Both the records and the split pane indices come off this one
        // filtered list, or a dropped tab shifts every pane index by one
        let saved = (space.pinnedTabs + space.todayTabs).filter { tabURL($0) != nil }
        let slot = Dictionary(saved.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = saved.map { tab in
            let url = tabURL(tab) ?? ""
            return TabRecord(
                id: tab.id, url: url,
                pinnedURL: tab.isPinned ? (tab.pinnedURL?.absoluteString ?? url) : nil,
                landing: tab.isPinned ? tab.homeLanding?.absoluteString : nil,
                isPinned: tab.isPinned, lastAccessed: tab.lastAccessed,
                keepsLoaded: tab.keepsLoaded, name: tab.customName, title: tab.title)
        }
        // splits store their tiling tree, with each pane as an index into the
        // same list; the flat fields are kept too for downgrade safety
        let splitData = space.splitGroups.compactMap { group -> SplitGroupData? in
            let indexOf: (BrowserTab.ID) -> Int? = { slot[$0] }
            guard let tree = group.root.toData(indexOf: indexOf) else { return nil }
            let indices = group.tabIDs.compactMap(indexOf)
            guard indices.count >= SplitGroup.minPanes else { return nil }
            let srcIndex = group.linkSourceID.flatMap(indexOf)
            let dstIndex = group.linkTargetID.flatMap(indexOf)
            return SplitGroupData(
                id: group.id, tree: tree,
                tabIDs: group.tabIDs.filter { indexOf($0) != nil }, tabIndices: indices,
                orientation: group.primaryAxis, ratios: [],
                linkSourceID: srcIndex == nil ? nil : group.linkSourceID,
                linkTargetID: dstIndex == nil ? nil : group.linkTargetID,
                linkSourceIndex: srcIndex, linkTargetIndex: dstIndex)
        }
        // an empty folder is written out — unlike a split, which is dropped
        // once it falls below two panes
        func entryData(_ list: [SidebarEntry], depth: Int) -> [EntryData] {
            guard depth <= Space.maxFolderDepth else { return [] }
            return list.compactMap { entry -> EntryData? in
                switch entry {
                case .tab(let id):
                    return slot[id] != nil ? EntryData(kind: "tab", id: id) : nil
                case .folder(let id):
                    guard let folder = space.folder(id) else { return nil }
                    return EntryData(
                        kind: "folder", id: id, name: folder.name,
                        expanded: folder.isExpanded,
                        children: entryData(folder.children, depth: depth + 1),
                        live: folder.live?.data(for: folder, in: space))
                }
            }
        }
        return SpaceData(
            id: space.id, name: space.name, icon: space.icon,
            appearance: space.persistedAppearance, profileID: space.profileID,
            splitGroups: splitData, tabs: records,
            selectedTabID: saved.first { $0.id == space.selectedTabID }?.id,
            selectedEssentialID: space.selectedEssentialID,
            pinnedEntries: entryData(space.pinnedEntries, depth: 0),
            todayEntries: entryData(space.todayEntries, depth: 0),
            requiresUnlock: space.requiresUnlock, pinnedCollapsed: space.pinnedCollapsed)
    }

    /// the session exactly as it stands — the shape both the on-disk save and the
    /// export file are built from
    func sessionSnapshot() -> BrowsingSession {
        let data = spaces.map { spaceData(of: $0) }
        return BrowsingSession(
            profiles: profiles.map { profile in
                ProfileData(
                    id: profile.id, name: profile.name, icon: profile.icon,
                    favourites: profile.essentials.compactMap { tab in
                        tabURL(tab).map { url in
                            TabRecord(
                                id: tab.id, url: url, pinnedURL: tab.pinnedURL?.absoluteString ?? url,
                                landing: tab.homeLanding?.absoluteString, lastAccessed: tab.lastAccessed, keepsLoaded: tab.keepsLoaded, name: tab.customName,
                                title: tab.title)
                        }
                    },
                    searchEngine: profile.isDefault ? nil : profile.searchEngine.rawValue,
                    searchSuggestions: profile.isDefault ? nil : profile.suggestsSearches,
                    archiveAfterHours: profile.isDefault ? nil : profile.archiveAfterHours)
            },
            spaces: data,
            essentialURLs: core.defaultProfile.essentials.compactMap { tab in
                tabURL(tab).map { tab.pinnedURL?.absoluteString ?? $0 }
            },
            selectedSpaceID: core.persistedSpaceID ?? selectedSpaceID)
    }

    /// write each shared-space tab's and favourite's `interactionState` to its own file, so a
    /// restored tab keeps its scroll position, back/forward list and form
    /// contents; an incognito window's blobs are never written
    private func saveTabStates(immediately: Bool = false) {
        for tab in spaces.flatMap(\.tabs) + core.allEssentials where tabURL(tab) != nil && (immediately || tab.hasUnsavedState) {
            tab.hasUnsavedState = false
            TabStateStore.save(tab.persistableInteractionState, for: tab.id, immediately: immediately)
        }
    }

    #if ARTEMIS_LAB
    /// scheduleSave calls, each a disk and sync write
    @ObservationIgnored var saveRequests = 0
    #endif

    func scheduleSave() {
        #if ARTEMIS_LAB
        saveRequests += 1
        #endif
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func tabURL(_ tab: BrowserTab) -> String? {
        (tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL)?.absoluteString
    }

    private static func makeProfile(from data: ProfileData) -> Profile {
        // the default profile's settings are the app-wide keys, which it reads itself
        let own = data.id != Profile.defaultID
        let profile = Profile(
            id: data.id, name: data.name, icon: data.icon,
            searchEngine: own ? data.searchEngine.flatMap(SearchEngine.init) : nil,
            suggestsSearches: own ? data.searchSuggestions : nil,
            archiveAfterHours: own ? data.archiveAfterHours : nil)
        profile.essentials = data.favourites.compactMap { record in
            guard let url = URL(string: record.url) else { return nil }
            let tab = BrowserTab(
                id: record.id, restoring: url, pinned: false, lastAccessed: record.lastAccessed,
                dataStore: profile.dataStore)
            tab.isEssential = true
            tab.pinnedURL = record.pinnedURL.flatMap(URL.init(string:)) ?? url
            tab.homeLanding = record.landing.flatMap(URL.init(string:))
            tab.keepsLoaded = record.keepsLoaded
            tab.customName = record.name
            tab.adopt(restoredTitle: record.title ?? "")
            tab.adopt(interactionState: TabStateStore.load(tab.id))
            return tab
        }
        return profile
    }

    /// `tabStores` holds the jars of tabs browsing in another profile than the space's
    static func makeSpace(from data: SpaceData, tabStores: [UUID: WKWebsiteDataStore] = [:]) -> Space {
        // resolve the space's jar up front so its restored tabs are born in it
        let profileID = data.profileID ?? Profile.defaultID
        let store = ProfileStore.dataStore(for: profileID)
        // pinned first, then today: the order the split pane indices are relative to
        let ordered = data.tabs.filter(\.isPinned) + data.tabs.filter { !$0.isPinned }
        let tabs = ordered.compactMap { record -> BrowserTab? in
            guard let url = URL(string: record.url) else { return nil }
            let tab = BrowserTab(
                id: record.id, restoring: url, pinned: record.isPinned,
                pinnedURL: record.pinnedURL.flatMap(URL.init(string:)),
                lastAccessed: record.lastAccessed, dataStore: tabStores[record.id] ?? store)
            if record.isPinned { tab.homeLanding = record.landing.flatMap(URL.init(string:)) }
            tab.keepsLoaded = record.keepsLoaded
            tab.customName = record.name
            tab.adopt(restoredTitle: record.title ?? "")
            return tab
        }
        for tab in tabs { tab.adopt(interactionState: TabStateStore.load(tab.id)) }
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let space = Space(
            id: data.id, name: data.name, icon: data.icon,
            appearance: data.appearance, tabs: tabs, profileID: profileID)
        space.requiresUnlock = data.requiresUnlock
        space.pinnedCollapsed = data.pinnedCollapsed
        // the folder tree, deduped as it is read: a file can carry the same id
        // twice, or under itself, and the flatten would then never terminate
        var folders: [TabFolder] = []
        var seen = Set<UUID>()
        func tree(_ list: [EntryData], depth: Int) -> [SidebarEntry] {
            guard depth <= Space.maxFolderDepth else { return [] }
            return list.compactMap { node -> SidebarEntry? in
                guard seen.insert(node.id).inserted else { return nil }
                switch node.kind {
                case "tab":
                    return byID[node.id] != nil ? .tab(node.id) : nil
                case "folder":
                    let folder = TabFolder(
                        id: node.id, name: node.name ?? "Folder", isExpanded: node.expanded ?? true,
                        children: tree(node.children ?? [], depth: depth + 1))
                    folder.live = node.live.flatMap(LiveFolder.init)
                    for item in folder.live.map({ Array($0.items.values) }) ?? [] {
                        byID[item.tab]?.adopt(restoredTitle: item.title)
                    }
                    folders.append(folder)
                    return .folder(node.id)
                default:
                    return nil
                }
            }
        }
        let pinnedEntries = tree(data.pinnedEntries, depth: 0)
        let todayEntries = tree(data.todayEntries, depth: 0)
        space.folders = folders
        space.pinnedEntries = pinnedEntries
        space.todayEntries = todayEntries
        // a file with no tree at all leaves the tabs flat, in the order read
        space.normalizeTree()
        space.selectedTabID = tabs.first { $0.id == data.selectedTabID }?.id ?? space.firstOpenTab?.id
        space.selectedEssentialID = data.selectedEssentialID
        // rebuild splits from the tiling tree (or legacy flat fields), resolving
        // pane indices into the same [pinned…, today…] order
        space.splitGroups = data.splitGroups.compactMap { groupData -> SplitGroup? in
            // the id is authoritative; the index is what pre-id files carry, and
            // it means nothing once the flat order stops being a simple partition
            let known: (UUID?) -> BrowserTab.ID? = { id in
                id.flatMap { byID[$0] != nil ? $0 : nil }
            }
            let resolve: (UUID?, Int) -> BrowserTab.ID? = { id, index in
                if let id { return known(id) }
                return tabs.indices.contains(index) ? tabs[index].id : nil
            }
            guard let root = groupData.effectiveRoot(resolve: resolve),
                root.leafCount >= SplitGroup.minPanes
            else { return nil }
            let source = known(groupData.linkSourceID)
                ?? groupData.linkSourceIndex.flatMap { resolve(nil, $0) }
            let target = known(groupData.linkTargetID)
                ?? groupData.linkTargetIndex.flatMap { resolve(nil, $0) }
            return SplitGroup(
                id: groupData.id, root: root, linkSourceID: source, linkTargetID: target)
        }
        return space
    }
}

/// a site's question nobody has answered yet; its WebKit handler must be called
/// exactly once
@MainActor
final class PermissionRequest: Identifiable {
    let id = UUID()
    let origin: String
    let permissions: [SitePermission]
    let tabID: BrowserTab.ID?
    let store: SitePermissionStore
    /// asked from incognito: the answer is remembered in memory only
    let isEphemeral: Bool
    private var respond: ((PermissionDecision) -> Void)?

    init(
        origin: String, permissions: [SitePermission], tabID: BrowserTab.ID?, store: SitePermissionStore,
        isEphemeral: Bool, respond: @escaping (PermissionDecision) -> Void
    ) {
        self.origin = origin
        self.permissions = permissions
        self.tabID = tabID
        self.store = store
        self.isEphemeral = isEphemeral
        self.respond = respond
    }

    /// answer WebKit. safe to call more than once — the handler is dropped after
    /// the first, because calling a WKPermissionDecision handler twice traps
    func answer(_ decision: PermissionDecision) {
        let respond = self.respond
        self.respond = nil
        respond?(decision)
    }

    /// the tab went away with the question still on screen
    func abandon() { answer(.deny) }

    /// `decide` hears whatever this question is answered
    func alsoAnswer(_ decide: @escaping (PermissionDecision) -> Void) {
        respond = { [respond] in
            respond?($0)
            decide($0)
        }
    }

    var summary: String {
        permissions.map(\.request).formatted(.list(type: .and))
    }
}

/// the order and nesting of spaces and favourites grids, by id, so a ⌘Z can put a
/// move back without holding any page
private struct SidebarLayout {
    /// one list of a space's tree, or a profile's favourites grid when `container` is nil
    struct Slot: Hashable {
        let owner: UUID
        let container: SidebarContainer?
    }

    struct FolderShape: Equatable {
        let space: Space.ID
        let name: String
        let isExpanded: Bool
        let live: LiveFolder?

        static func == (a: Self, b: Self) -> Bool {
            a.space == b.space && a.name == b.name && a.isExpanded == b.isExpanded && a.live === b.live
        }
    }

    struct SplitShape: Equatable {
        let space: Space.ID
        let root: SplitNode
        let linkSourceID: BrowserTab.ID?
        let linkTargetID: BrowserTab.ID?
    }

    var lists: [Slot: [SidebarEntry]] = [:]
    var folders: [TabFolder.ID: FolderShape] = [:]
    var splits: [UUID: SplitShape] = [:]
    /// each pinned tab's and favourite's home
    var anchors: [BrowserTab.ID: URL] = [:]
    /// not compared: choosing a tab is no change to take back
    var selections: [Space.ID: BrowserTab.ID] = [:]
    /// the favourite this window shows over each space's own tab, not compared either
    var favourites: [Space.ID: BrowserTab.ID] = [:]

    var tabIDs: Set<BrowserTab.ID> {
        Set(lists.values.joined().compactMap { if case .tab(let id) = $0 { id } else { nil } })
    }
}

/// one act's layout as it left it (`from`) and as its ⌘Z puts it back (`to`)
private struct LayoutChange {
    /// a tab only `to` holds, closed by the ⌘Z this change is the redo of
    struct Page {
        let url: URL?
        let title: String
        let name: String?
        let state: Any?
        /// its own profile, when not its space's
        let profile: Profile.ID?
        let keepsLoaded: Bool
        let homeLanding: URL?
    }

    let from: SidebarLayout
    let to: SidebarLayout
    var opened: [BrowserTab.ID: Page] = [:]

    var isEmpty: Bool {
        from.lists == to.lists && from.folders == to.folders && from.splits == to.splits && from.anchors == to.anchors
    }

    /// every space whose tree, folders or splits differ between the two
    var spaces: Set<UUID> {
        var out = Set<UUID>()
        for slot in Set(from.lists.keys).union(to.lists.keys) where from.lists[slot] != to.lists[slot] {
            out.insert(slot.owner)
        }
        for id in Set(from.folders.keys).union(to.folders.keys) where from.folders[id] != to.folders[id] {
            [from.folders[id]?.space, to.folders[id]?.space].compactMap { $0 }.forEach { out.insert($0) }
        }
        for id in Set(from.splits.keys).union(to.splits.keys) where from.splits[id] != to.splits[id] {
            [from.splits[id]?.space, to.splits[id]?.space].compactMap { $0 }.forEach { out.insert($0) }
        }
        return out
    }

    /// the entries `to` places differently: whatever keeps its order in a list stays put
    var moved: Set<SidebarEntry> {
        var out = Set<SidebarEntry>()
        for slot in Set(from.lists.keys).union(to.lists.keys) {
            for step in (to.lists[slot] ?? []).difference(from: from.lists[slot] ?? []) {
                switch step {
                case .insert(_, let entry, _), .remove(_, let entry, _): out.insert(entry)
                }
            }
        }
        return out
    }
}

/// a ⌘Z waiting on the owner: what its ⇧⌘Z does once the act is back, nil until then
final class PendingReopen {
    var again: ((TabManager) -> Void)?
    var settled = false
}
