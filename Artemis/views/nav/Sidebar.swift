// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import QuartzCore
import SwiftUI

/// a tab row's position within the drag coordinate space
private struct SidebarRowFrame: Equatable {
    /// the entry the row draws: a split reports one frame per pane, all naming
    /// their own tab, so the merge math still sees the panes individually
    let entry: SidebarEntry
    /// the folder (or section) the row is a child of, and how deep that sits
    let container: SidebarContainer
    let section: SidebarSection
    let depth: Int
    let rect: CGRect
    var token: UUID? = nil

    var tabID: BrowserTab.ID? {
        if case .tab(let id) = entry { return id }
        return nil
    }
}

/// what heads a space's tabs; an incognito window always shows the name
nonisolated enum SpaceHeaderStyle: String, CaseIterable {
    case name, line, nothing

    static let storageKey = "sidebarSpaceHeader"

    var label: String {
        switch self {
        case .name: "Name"
        case .line: "Line"
        case .nothing: "Nothing"
        }
    }

    /// carries over the show/hide switch this replaced: hidden becomes `.nothing`
    static func adoptSwitch() {
        let defaults = UserDefaults.standard, legacy = "sidebarShowsSpaceHeader"
        guard let shown = defaults.object(forKey: legacy) as? Bool else { return }
        defaults.removeObject(forKey: legacy)
        if !shown { defaults.set(nothing.rawValue, forKey: storageKey) }
    }
}

/// the sidebar's section hairline: between pinned and today, under a scrolled header, and as the space header's line
private struct SectionRule: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        Rectangle().fill(ink.opacity(0.12)).frame(height: 1).padding(.horizontal, 4)
    }
}

/// where a drop would land: a slot among a container's own children (the line
/// shows it, indented to that container's depth), or inside a folder's row
private enum DropResolution: Equatable {
    case list(container: SidebarContainer, index: Int, lineY: CGFloat, depth: Int)
    case intoFolder(TabFolder.ID)
}

private enum HorizontalSide { case left, right }

/// how a press on a split row resolved: still deciding, moving the whole split,
/// or having lifted a single pane out to drag alone
private enum SplitGestureMode { case undecided, group, pane }

/// the live preview while a dragged tab dwells over another: which tab it's over,
/// the side it'll land on (single-tab target), and the slot it'll take (split
/// target). drives the shrink/grey-half and insertion-gap previews
private struct MergePreview: Equatable {
    let targetID: BrowserTab.ID
    let side: HorizontalSide
    let insertIndex: Int
}

/// the sidebar — artemis has no top toolbar; navigation, url and tabs all live here
/// equal on its inputs, so a parent re-render skips the body; its own state and observation still update it
struct Sidebar: View, Equatable {
    @Environment(TabManager.self) private var tabManager
    private var isSidebarCollapsed: Bool { tabManager.isSidebarCollapsed }
    /// the window rim, read here (not via WindowChrome's static) so dragging the
    /// thickness slider re-lays out the sidebar's trailing margin as it moves
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    /// the url pill and navigation live in the toolbar instead
    @AppStorage(BrowserToolbar.shownKey) private var showsToolbarSetting = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
    private var tabsOnTop: Bool { WindowChrome.allowsTop(storedTabsOnTop) }
    private var showsToolbar: Bool { showsToolbarSetting || tabsOnTop }
    @AppStorage(SpaceHeaderStyle.storageKey) private var headerStyle = SpaceHeaderStyle.name
    @Environment(\.layoutDirection) private var layoutDirection

    private let metrics = SidebarMetrics.standard
    /// the settled space's ink, not the blended one: the tab lists slide away with
    /// their own space, so re-tinting per frame would invalidate every mounted row.
    /// chrome over the backdrop takes `BlendedInk` instead
    private var ink: Color { tabManager.currentSpace.appearance.chromeInk }
    @State private var isPeekVisible = false
    @State private var peekFiles: [DownloadFile] = []
    @State private var isPeekHovered = false
    @State private var peekTask: Task<Void, Never>?
    /// the folded folder whose contents hang beside the list, if any
    @State private var peekedFolder: TabFolder.ID?
    @State private var isFolderPeekHovered = false
    @State private var folderPeekTask: Task<Void, Never>?

    @State private var clickMonitor: Any?

    /// shared with the content area (MainView owns it), so a tab dragged out of
    /// the sidebar can be dropped onto the page to split
    @Environment(SidebarDragState.self) private var drag
    /// the content-area tiling drag: over the page a sidebar tab becomes its
    /// "incoming" ghost, and the drop reads its target
    @Environment(RearrangeDragState.self) private var rearrange
    /// frames the drag and peek logic hit-test against, in an unobserved box as
    /// they move on every frame of a swipe; their readers redraw on drag or peek
    /// changes
    @State private var measured = SidebarGeometry()
    private var scroll: SidebarScroll { tabManager.sidebarScroll }
    /// the pointer's last spot in the tab area, where a context-menu folder lands.
    /// an unobserved box: written on every mouse move, read only by the menu
    @State private var menuPoint = LastPoint()
    /// the spaces whose tab list is scrolled under its header, each panel keeping its own
    @State private var scrolledSpaces: Set<Space.ID> = []
    /// the Library is built only while open or sliding out
    @State private var isLibraryMounted = false
    /// the slide's only driver: `isLibraryOpen` one commit late, since a list mounted mid-slide starts at its final spot
    @State private var isLibrarySlidIn = false
    /// the strip's latest slide is still running
    @State private var isLibrarySliding = false
    @State private var renameDraft = ""
    /// the name the dialog opened with: confirming it untouched renames nothing
    @State private var renameOrigin = ""

    private var renamingBinding: Binding<Bool> {
        Binding(
            get: { tabManager.renamingTab != nil },
            set: { if !$0 { tabManager.renamingTab = nil } })
    }

    // drag-to-split: dwelling a dragged tab over another (~mergeDwellMS) previews
    // merging them into one split row. `mergeAnchorRect` locks detection to the
    // target's original bounds so the shrink/gap preview can't make it oscillate
    @State private var merge: MergePreview?
    @State private var dwellRowID: BrowserTab.ID?
    @State private var dwellTask: Task<Void, Never>?
    @State private var mergeAnchorRect: CGRect = .zero
    // gap between panes once a split is focused; an unfocused split sits flush
    // with a hairline divider instead
    private static let splitSegmentGap: CGFloat = 3
    private static let mergeDwellMS = 360
    // which unfocused split row the cursor is over, for its whole-row hover
    @State private var hoveredSplitID: SplitGroup.ID?

    // split-row gesture: a quick drag moves the whole split; pressing and holding
    // (~paneLiftHoldMS) on a pane lifts just that one out to drag alone; a click
    // re-opens the split. one drag at a time, so one set of state suffices
    @State private var splitGestureGroupID: SplitGroup.ID?
    @State private var splitGestureMode: SplitGestureMode = .undecided
    @State private var splitGesturePaneID: BrowserTab.ID?
    @State private var splitHoldTask: Task<Void, Never>?
    @State private var splitGestureLocation: CGPoint = .zero
    @State private var liftedPaneID: BrowserTab.ID?
    // a lifted pane floats as the ghost, leaving a grey gap at `liftSlot` (nil once
    // the cursor pulls clear of the row); `liftAnchorRect` locks the slot math to
    // the split's original bounds so the gap doesn't oscillate as the row reflows
    @State private var liftSlot: Int?
    @State private var liftAnchorRect: CGRect = .zero
    private static let paneLiftHoldMS = 350
    private static let splitMoveThreshold: CGFloat = 6

    // with no favourites yet, the drop zone stays closed until a dragged tab is
    // pulled up past the space header — then it opens (latched for the drag) so
    // the space name doesn't jump down the moment any drag starts
    @State private var revealEmptyEssentials = false

    // the pager's centred position is `tabManager.spacePagePosition`, in page
    // units; a click animates it, a swipe drives it by hand. isSwiping/isSettling
    // keep the two drivers apart; panelWidth feeds the pitch and snap threshold
    @State private var isSwiping = false
    @State private var isSettling = false
    // the position the carousel is settling toward, and a token so an in-flight
    // settle's completion bails if a newer swipe has superseded it — together
    // these make the settle interruptible
    @State private var pendingTarget: Int?
    /// the uncommitted target a run of quick swipes is carrying on from
    @State private var chainBase: Int?
    @State private var settleToken = 0
    // where the in-flight settle started, where it is headed, and when it began —
    // enough to ask `Motion.carouselSpring` where the strip is on screen right
    // now, which the stored position cannot answer mid-animation
    @State private var settleFrom: Double = 0
    @State private var settleStart: CFTimeInterval = 0
    // where the carousel sat when the current swipe began (may be mid-settle, so
    // fractional) — the drag is measured from here so a chained swipe continues
    // seamlessly instead of snapping to an integer
    @State private var swipeAnchor: Double = 0
    @State private var panelWidth: CGFloat = 0
    /// the folder a drop would file into, kept as state so rows redraw when it
    /// changes rather than on every move of the drag
    @State private var folderTarget: TabFolder.ID?
    /// the spaces the pager last came to rest on; the built panels trail a switch
    @State private var settledSpace: Space.ID?
    @State private var previousSettledSpace: Space.ID?
    /// false until the window is on screen: its first frame builds only the shown panel
    @State private var buildsNeighbours = false
    @State private var pointerInTabs = false
    /// the space whose rule outlives its Tidy while the pointer stays over the tabs, so rows don't jump under it
    @State private var heldRule: Space.ID?
    @State private var selectionBoxes = SpaceSelectionBoxes()
    @State private var liveFlags = SpaceLiveFlags()
    @State private var closeTracker = TabCloseTracker()
    @State private var isAnimatingTabClose = false
    @State private var closingShiftedIDs: Set<BrowserTab.ID> = []
    @State private var closingSlidePitch: CGFloat = 0
    @State private var closeSettleTask: Task<Void, Never>?

    var width: Double = WindowChrome.sidebarDefaultWidth
    /// the discrete stepped Spaces sidebar width driven by `SidebarRigContent`
    var spacesWidth: CGFloat? = nil
    /// true when the Library side of the pager is active
    var isLibraryWide: Bool = false
    /// bumped when a cancelled docked Library close should finish unmounting
    var libraryCancelTick: Int = 0
    /// the rig's width as its page-side edge heads, when a render-server mask draws that edge;
    /// the top row and bottom bar glide to it, while the frame stays as wide as the slide reaches
    var edgeWidth: CGFloat?
    /// live discrete width & chrome thresholds driven by `BrowserShell`
    var liveSidebarWidth: SidebarLiveWidth? = nil
    /// notifies `MainView` once a Library close slide finishes resting in the render server
    var onLibraryCloseRest: (() -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.width == rhs.width
            && lhs.spacesWidth == rhs.spacesWidth
            && lhs.isLibraryWide == rhs.isLibraryWide
            && lhs.libraryCancelTick == rhs.libraryCancelTick
            && lhs.edgeWidth == rhs.edgeWidth
            && lhs.liveSidebarWidth === rhs.liveSidebarWidth
    }

    private var effectiveWidth: Double { Double(spacesWidth ?? CGFloat(width)) }

    /// below this width traffic lights slide out and the toggle glides flush left
    private var hidesTrafficLights: Bool { !showsToolbar && !tabsOnTop && effectiveWidth < 240 }

    /// the sidebar's own margin: how far its content sits from the panel edge.
    /// the leading side is exactly this; the trailing side is this *minus*
    /// whatever the window rim already contributes (see `trailingInset`)
    static let contentInset: CGFloat = 12

    /// what follows the sidebar's frame is rim (the resize grip, or the overlay's
    /// overhang) and reads as part of its right margin, so the padding here only
    /// makes up the difference
    private var trailingInset: CGFloat {
        Self.trailingInset(rim: edgeInset, collapsed: isSidebarCollapsed)
    }

    /// how much space follows the sidebar's frame: floating, the overlay's
    /// overhang, always the full rim; pinned, the resize grip, which isn't laid
    /// out below the minimum grab width
    static func rimContribution(rim: Double, collapsed: Bool) -> CGFloat {
        if collapsed { return rim }
        return rim >= WindowChrome.minGrabWidth ? rim : 0
    }

    /// static so the suite can check the margin lands evenly at every rim
    static func trailingInset(rim: Double, collapsed: Bool) -> CGFloat {
        max(0, contentInset - rimContribution(rim: rim, collapsed: collapsed))
    }

    private static let contentSpace = SidebarDragState.contentSpace

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("Sidebar")
        #endif
        VStack(alignment: .leading, spacing: 10) {
            // top row sits on the traffic lights' line:
            // traffic lights stay mounted for window/fullscreen plumbing and slide/fade out at narrow steps,
            // letting the toggle glide flush left while Back and Reload remain visible
            ZStack(alignment: .leading) {
                Live {
                    let hidesLights = !showsToolbar && !tabsOnTop && (liveSidebarWidth?.hidesTrafficLights ?? hidesTrafficLights)
                    // the traffic lights, laid out here so they move with the
                    // sidebar (see TrafficLightMount); they sit 9pt into the mount,
                    // so leading 3pt inside the window-edge clip (-contentInset) lands
                    // the close button at window x=12 and clips hidden lights cleanly at x=0
                    TrafficLightMount(isHidden: hidesLights)
                        .frame(width: TrafficLightMount.width, height: TrafficLightMount.height)
                        .padding(.leading, 12 - 9)
                        .offset(x: hidesLights ? -TrafficLightMount.slideDistance : 0)
                        .opacity(hidesLights ? 0 : 1)
                        .allowsHitTesting(!hidesLights)
                        .animation(.spring(Motion.trafficLightSlideSpring), value: hidesLights)
                }
                .frame(width: TrafficLightMount.width + 12, height: TrafficLightMount.height, alignment: .leading)
                .clipped()
                .padding(.leading, -Self.contentInset)

                HStack(spacing: 0) {
                    if !tabsOnTop {
                        Live {
                            let hidesLights = !showsToolbar && (liveSidebarWidth?.hidesTrafficLights ?? hidesTrafficLights)
                            SidebarToggleButton()
                                .offset(x: hidesLights ? 0 : TrafficLightMount.slideDistance)
                                .animation(.spring(Motion.trafficLightSlideSpring), value: hidesLights)
                        }
                    }
                    Spacer(minLength: 0)
                    if !showsToolbar {
                        Live {
                            let hideFwd = liveSidebarWidth?.hideForward ?? (effectiveWidth < 190)
                            NavigationControls(isCompact: false, hideForward: hideFwd) {
                                tabManager.isSidebarCollapsed.toggle()
                            }
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
            }
            // glass buttons are url-bar tall, so their row is too, sitting
            // BrowserToolbar.top from the window top; the lights ride its centre
            .frame(height: SidebarMetrics.glassSide)
            // the bar the row sits in is the sidebar's top inset plus the gap
            // below; the drag has to cover all of it or only the middle band
            // moves the window
            .background(WindowDragStrip().padding(.top, -BrowserToolbar.top).padding(.bottom, -Self.dragBarOverhang))
            .modifier(BlendedInk())
            .modifier(EdgeRow(width: rowWidth, out: (edgeWidth ?? 0) > effectiveWidth))

            // library and spaces as a two-page strip in its own host, slid in the render server
            // like the space pager. content widths are fixed, so as the sidebar widens to the
            // Library's width the rows never re-truncate
            GeometryReader { geo in
                let lib = libraryContentWidth
                let bleed = RowHighlight.glassBleed
                let page = isLibrarySlidIn ? 0 : 1
                let strip = HStack(alignment: .top, spacing: Self.libraryGutter) {
                    Group {
                        if isLibraryMounted { LibrarySidebar() } else { Color.clear }
                    }
                    .frame(width: lib)
                    spaceContent
                        .frame(width: baseContentWidth)
                }
                .frame(height: geo.size.height, alignment: .topLeading)
                // a pressed glass control on the Library's first row swells past its frame
                .padding(.top, bleed)
                .environment(\.chromeInk, ink)
                .environment(\.spaceAccent, tabManager.currentSpace.appearance.accent)
                PagerHost(page: page, count: 2, width: geo.size.width, pitch: lib + Self.libraryGutter, followsSpaces: false, content: strip) {
                    isLibrarySliding = false
                    if $0 == 1, !tabManager.isLibraryOpen {
                        isLibraryMounted = false
                        onLibraryCloseRest?()
                    }
                }
                .frame(width: geo.size.width + 2 * bleed, height: geo.size.height + bleed)
                .padding(.horizontal, -bleed)
                .padding(.top, -bleed)
            }
            .onChange(of: tabManager.isLibraryOpen, initial: true) { _, open in
                if open { isLibraryMounted = true }
                DispatchQueue.main.async(execute: slideLibrary)
            }
            .onChange(of: libraryCancelTick) { _, _ in
                if !tabManager.isLibraryOpen, !isLibraryWide, !isLibrarySliding {
                    isLibraryMounted = false
                    onLibraryCloseRest?()
                }
            }
            .frame(maxHeight: .infinity)
            .overlay { folderPeekOverlay.environment(\.layoutDirection, .leftToRight) }
            .onChange(of: drag.dropTick) { _, _ in commitDrop() }
            .background {
                Live {
                    Color.clear.onChange(of: drag.location) { _, _ in
                        updateDwell()
                        updateLift()
                        updateEmptyEssentialsReveal()
                        let target = folderDropTarget
                        if target != folderTarget { folderTarget = target }
                    }
                }
            }

            // the card sits flush on the bar, so an absent card leaves no gap
            VStack(spacing: 0) {
                NowPlayingCard()
                bottomBar
            }
            .modifier(BlendedInk())
            .modifier(EdgeRow(width: rowWidth, out: (edgeWidth ?? 0) > effectiveWidth))
        }
        // one coordinate space over favourites, tabs and the space icons: every
        // drag frame is reported into it, and the ghost and insertion line draw in it.
        // its frames are physical, so whatever draws by them is laid out left to right
        .coordinateSpace(.named(Self.contentSpace))
        .overlay {
            GutterScroller(
                scroll: scroll, gutter: trailingInset + Self.rimContribution(rim: edgeInset, collapsed: isSidebarCollapsed),
                onLeft: layoutDirection == .rightToLeft)
            .environment(\.layoutDirection, .leftToRight)
        }
        // what follows the cursor lives in a leaf of its own, so a drag re-runs
        // it rather than this whole body on every move
        .overlay { Live { dragOverlay }.environment(\.layoutDirection, .leftToRight) }
        .onAppear {
            // each step re-posts the pointer, so the drop line follows the rows scrolling under it
            drag.onMove = { [weak scroll, weak drag] point in
                scroll?.follow(point) { if let drag { drag.location = drag.location } }
            }
        }
        .onDisappear {
            drag.onMove = nil
            closeSettleTask?.cancel()
            closeSettleTask = nil
        }
        .onChange(of: tabManager.renamingTab) { _, tab in
            if let tab {
                renameDraft = tab.displayTitle
                renameOrigin = renameDraft
            }
        }
        .alert("Rename Tab", isPresented: renamingBinding) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let tab = tabManager.renamingTab, renameDraft != renameOrigin {
                    tabManager.rename(tab, to: renameDraft)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it empty to go back to the page's own title.")
        }
        .environment(\.chromeInk, ink)
        .environment(\.spaceAccent, tabManager.currentSpace.appearance.accent)
        .padding(.leading, Self.contentInset)
        .padding(.trailing, trailingInset)
        .padding(.top, BrowserToolbar.top)
        .padding(.bottom, 10)
        .background {
            if liveSidebarWidth?.isResizing != true {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
                        drag.sidebarFrame = f
                    }
            }
        }
        // two-finger horizontal swipe anywhere on the sidebar drags the next
        // space's tabs in gradually, then snaps on release
        .background {
            SpaceSwipeDetector(
                onChanged: { handleSwipeChanged($0) },
                onEnded: { handleSwipeEnded($0) })
        }
        .overlay(alignment: .bottom) {
            // recent downloads peek while hovering the inbox
            if isPeekVisible, !tabManager.isLibraryOpen {
                RecentDownloadsPeek(files: peekFiles)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.leading, Self.contentInset)
                    .padding(.trailing, trailingInset)
                    // the bottom bar's 10pt margin and its buttons, then the gap the buttons keep between them
                    .padding(.bottom, 10 + SidebarMetrics.glassSide + 8)
                    .transition(Motion.slide(.bottom))
                    .onHover { hovering in
                        isPeekHovered = hovering
                        if !hovering {
                            setPeek(visible: false)
                        }
                    }
            }
        }
        .animation(Motion.pop, value: isPeekVisible)
        .onAppear { startClickMonitor() }
        .onDisappear { stopClickMonitor() }
    }

    /// how far the top row's window-drag bar reaches below the row
    private static let dragBarOverhang: CGFloat = 8

    /// a press that lands on this window's sidebar closes the command bar and
    /// blurs before its target sees it, so a sidebar field still focuses; the
    /// top row's window chrome (lights, toggle, nav, drag bar) leaves both alone
    private func startClickMonitor() {
        stopClickMonitor()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let window = event.window, BrowserWindows.shared.manager(for: window) === tabManager,
                let hit = window.contentView?.hitTest(event.locationInWindow),
                let host = sequence(first: hit, next: \.superview).first(where: {
                    $0 is PassthroughHostingView<AnyView>
                })
            else { return event }
            let chrome = BrowserToolbar.top + SidebarMetrics.glassSide + Self.dragBarOverhang
            if host.convert(event.locationInWindow, from: nil).y > chrome {
                tabManager.isCommandBarVisible = false
                window.makeFirstResponder(nil)
            }
            return event
        }
    }

    private func stopClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// the folder whose panel belongs on screen: hovered, and still folded —
    /// opening it puts the tabs in the list, so the panel has nothing to add
    private var peekingFolder: TabFolder? {
        guard let id = peekedFolder, let folder = tabManager.currentSpace.folder(id),
            !folder.isExpanded
        else { return nil }
        return folder
    }

    /// the hovered folder's contents, hanging off the row's page-side edge. it
    /// lives above the list's clip, so it can reach past the sidebar
    @ViewBuilder private var folderPeekOverlay: some View {
        GeometryReader { proxy in
            if let folder = peekingFolder,
                let row = measured.rowFrames.first(where: { $0.entry == .folder(folder.id) })
            {
                // the row is in the shared drag space; the panel is clamped to this overlay
                let origin = proxy.frame(in: .named(Self.contentSpace)).origin
                let height = min(FolderPeek.maxHeight, proxy.size.height)
                FolderPeek(folder: folder) { dismissFolderPeek() }
                    .fixedSize()
                    .onHover { hovering in
                        isFolderPeekHovered = hovering
                        if !hovering { setFolderPeek(nil, visible: false) }
                    }
                    .position(
                        x: layoutDirection == .rightToLeft
                            ? row.rect.minX - origin.x - 10 - FolderPeek.width / 2
                            : row.rect.maxX - origin.x + 10 + FolderPeek.width / 2,
                        y: min(max(row.rect.midY - origin.y, height / 2), proxy.size.height - height / 2))
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(peekingFolder != nil)
        .animation(Motion.fade, value: peekingFolder?.id)
        .onChange(of: peekingFolder?.id) { _, showing in
            if showing == nil, peekedFolder != nil { dismissFolderPeek() }
        }
    }

    private func dismissFolderPeek() {
        folderPeekTask?.cancel()
        peekedFolder = nil
        isFolderPeekHovered = false
        tabManager.isSidebarPopoverOpen = false
        tabManager.isFolderPeekOpen = false
    }

    /// debounced show/hide, and never for a folder that is already open — its
    /// tabs are on screen already
    private func setFolderPeek(_ folder: TabFolder?, visible: Bool) {
        folderPeekTask?.cancel()
        let id = folder?.id
        folderPeekTask = Task {
            try? await Task.sleep(for: .milliseconds(visible ? 320 : 180))
            guard !Task.isCancelled else { return }
            if visible, let folder, !folder.isExpanded, !drag.isDragging,
                !tabManager.currentSpace.tabIDs(under: .folder(folder.id)).isEmpty
            {
                peekedFolder = id
                tabManager.isSidebarPopoverOpen = true
                tabManager.isFolderPeekOpen = true
            } else if !isFolderPeekHovered, peekedFolder != nil {
                // only release the hold this peek took, never another popover's
                peekedFolder = nil
                tabManager.isSidebarPopoverOpen = false
                tabManager.isFolderPeekOpen = false
            }
        }
    }

    /// how long the pointer rests on the Library button before its recent downloads show
    private static let peekDelay: Duration = .seconds(1)

    /// debounced show/hide so cursor trips between button and peek don't flicker
    private func setPeek(visible: Bool) {
        peekTask?.cancel()
        peekTask = Task {
            async let recent = visible ? await DownloadFile.recent(4, in: DownloadManager.folder) : []
            try? await Task.sleep(for: visible ? Self.peekDelay : .milliseconds(200))
            guard !Task.isCancelled else { return }
            if visible {
                let files = await recent
                guard !files.isEmpty, !Task.isCancelled else { return }
                peekFiles = files
                isPeekVisible = true
            } else if !isPeekHovered {
                isPeekVisible = false
            }
        }
    }

    /// the full tab area: pinned section, divider, New Tab, today section. a
    /// neighbour's panel is the same view, so it becomes live without a rebuild;
    /// only the live one reports frames and pointer to the shared state.
    /// Per-row selection flags keep tab switches scoped to the two changed rows.
    private func tabArea(_ space: Space, liveFlag: PanelLiveFlag) -> some View {
        let selectionBox = selectionBoxes.box(for: space.id)
        let pinnedRows = space.pinnedCollapsed ? [] : space.rows(in: .pinned)
        let todayRows = space.rows(in: .today)
        let tidies = tabManager.kind == .main && space.looseTodayCount >= TabManager.sortOfferCount
        let closeUpdate: TabCloseTracker.StepResult
        if let cached = closeTracker.fastMatch(
            spaceID: space.id,
            pinnedRows: pinnedRows,
            todayRows: todayRows,
            pinnedCollapsed: space.pinnedCollapsed,
            folders: space.folders,
            rowHeight: metrics.rowHeight
        ) {
            closeUpdate = cached
            if selectionBox.tabFlagCount > space.tabs.count
                || selectionBox.splitFlagCount > space.splitGroups.count
            {
                selectionBox.prune(
                    liveTabIDs: Set(space.tabs.map(\.id)),
                    liveSplitIDs: Set(space.splitGroups.map(\.id))
                )
            }
        } else {
            let allSpaceTabIDs = Set(space.tabs.map(\.id))
            selectionBox.prune(
                liveTabIDs: allSpaceTabIDs,
                liveSplitIDs: Set(space.splitGroups.map(\.id))
            )
            closeUpdate = closeTracker.observe(
                spaceID: space.id,
                live: liveFlag.isLiveSnapshot,
                pinned: pinnedRows.map { rowSnapshot(for: $0) },
                today: todayRows.map { rowSnapshot(for: $0) },
                allSpaceTabIDs: allSpaceTabIDs,
                allSpaceFolderIDs: Set(space.folders.map(\.id)),
                pinnedCollapsed: space.pinnedCollapsed,
                expandedFolders: Set(space.folders.filter(\.isExpanded).map(\.id)),
                isDragging: drag.isDragging,
                tabSpacing: metrics.tabSpacing
            )
        }
        return ScrollView {
            VStack(spacing: metrics.tabSpacing) {
                if !space.pinnedCollapsed {
                    ForEach(pinnedRows) { row in
                        liveRow(row, in: space, selectionBox: selectionBox, liveFlag: liveFlag)
                            .zIndex(-Double(row.depth))
                            .transition(.tabRowRemoval(
                                fullHeight: metrics.rowHeight,
                                spacing: metrics.tabSpacing,
                                insertion: row.depth > 0 ? .folderUnfurl : .identity,
                                baseZIndex: -Double(row.depth)
                            ))
                    }
                }

                // with no pinned tabs the rule is there only to carry Tidy, which a Line header carries instead
                if !space.pinnedTabs.isEmpty || headerStyle != .line && (tidies || liveFlag.isLiveSnapshot && heldRule == space.id) {
                    HStack(spacing: 0) {
                        SectionRule()
                            // the only mark between pinned and today tabs, so VoiceOver hears it as a heading
                            .accessibilityElement()
                            .accessibilityLabel("Today")
                            .accessibilityAddTraits(.isHeader)
                        if liveFlag.isLiveSnapshot, tidies {
                            TidyOffer().transition(.opacity.combined(with: .scale(scale: 0.8)))
                        }
                    }
                    .animation(Motion.pop, value: tidies)
                    // equal breathing room on both sides of the divider,
                    // independent of the uniform tab-to-tab spacing
                    .padding(.vertical, metrics.pinnedDividerGap - metrics.tabSpacing)
                    // above both neighbours, which Tidy's hit area overlaps
                    .zIndex(1)
                }

                NewTabRow(suppressHover: drag.isDragging)
                    .background(boundaryReader)

                VStack(spacing: metrics.tabSpacing) {
                    ForEach(todayRows) { row in
                        liveRow(row, in: space, selectionBox: selectionBox, liveFlag: liveFlag)
                            .zIndex(-Double(row.depth))
                            .transition(.tabRowRemoval(
                                fullHeight: metrics.rowHeight,
                                spacing: metrics.tabSpacing,
                                insertion: row.depth > 0 ? .folderUnfurl : .identity,
                                baseZIndex: -Double(row.depth)
                            ))
                    }
                }
                .animation(Motion.tabRemove, value: closeUpdate.todayRemoveGen)
            }
            .animation(Motion.tabRemove, value: closeUpdate.pinnedRemoveGen)
            .background {
                LivePanelOnly { ScrollViewProbe(scroll: scroll) }
            }
        }
        .onHover { inside in
            guard liveFlag.isLiveSnapshot else { return }
            pointerInTabs = inside
            if !inside { heldRule = nil }
        }
        .onChange(of: tidies) { _, due in
            if liveFlag.isLiveSnapshot, !due { heldRule = pointerInTabs ? space.id : nil }
        }
        // the scroll view clips too: it is wider than its rows by the glass's bleed
        .contentMargins(.horizontal, RowHighlight.glassBleed, for: .scrollContent)
        .padding(.horizontal, -RowHighlight.glassBleed)
        // `GutterScroller` stands in, out in the margin
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0.5 } action: {
            _, scrolled in
            withAnimation(Motion.fade) {
                if scrolled { scrolledSpaces.insert(space.id) } else { scrolledSpaces.remove(space.id) }
            }
        }
        // a rebuilt list starts at the top and reports no change
        .onDisappear { scrolledSpaces.remove(space.id) }
        // the empty room below the rows is still the sidebar, and a right-click
        // there is how a folder gets made. rows are hit first, so their own
        // menus still win
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .named(Self.contentSpace)) { phase in
            if liveFlag.isLiveSnapshot, case .active(let point) = phase { menuPoint.value = point }
        }
        .contextMenu { sidebarMenu }
        // a link dragged in from a page or another app becomes a tab where it
        // lands; above the New Tab row it arrives pinned
        .dropDestination(for: URL.self, action: { urls, location -> Bool in
            guard let url = urls.first,
                let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
            else { return false }
            // the ScrollView's own space, lifted into the shared one the
            // resolver works in
            let list = measured.tabContentRect
            let point = CGPoint(x: location.x + list.minX, y: location.y + list.minY)
            let row = measured.rowFrames.first { $0.rect.insetBy(dx: 0, dy: $0.rect.height / 4).contains(point) }
            if case .tab(let id) = row?.entry, tabManager.dropLink(url, onRowOf: tabManager.currentSpace.tabs.first { $0.id == id }) { return true }
            switch resolveDrop(at: point, excluding: []) {
            case .list(let container, let index, _, _):
                tabManager.addTab(from: url, to: container, at: index)
            case .intoFolder(let id):
                tabManager.addTab(from: url, to: .folder(id), at: 0)
            case nil:
                tabManager.addTab(from: url, to: .section(.today), at: 0)
            }
            return true
        }, isTargeted: { _ in })
        // the tab list's bounds in the shared space, so the insertion line spans
        // the right width when a favourite (with no row frame) is dragged in
        .background {
            LivePanelOnly {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { f in
                        measured.tabContentRect = f
                        scroll.track = f
                    }
            }
        }
        // a hairline under the header, fading in once tabs scroll beneath it; a line header is one already
        .overlay(alignment: .top) {
            SectionRule()
                .opacity(scrolledSpaces.contains(space.id) && !(headerStyle == .line && tabManager.kind == .main) ? 1 : 0)
        }
        .background {
            SelectionSyncDriver(space: space, liveFlag: liveFlag, box: selectionBox)
        }
        .onChange(of: closeUpdate.totalGen) { _, _ in
            guard liveFlag.isLiveSnapshot else { return }
            syncCloseAnimationState(
                shiftedIDs: closeTracker.activeShiftedIDs,
                pitch: closeTracker.activeMaxPitch
            )
        }
        .environment(\.panelLiveFlag, liveFlag)
    }

    private func rowSnapshot(for row: SidebarRow) -> TabCloseTracker.RowSnapshot {
        let folderID: TabFolder.ID? =
            if case .folder(let folder) = row.kind { folder.id } else { nil }
        return TabCloseTracker.RowSnapshot(
            id: row.id,
            tabIDs: row.tabs.map(\.id),
            folderID: folderID,
            height: metrics.rowHeight
        )
    }

    private func initialSlideY(for tabID: BrowserTab.ID, liveFlag: PanelLiveFlag) -> CGFloat {
        guard liveFlag.isLiveSnapshot else { return 0 }
        return closeTracker.activeSlide(for: tabID)
    }

    private func closeTab(_ tab: BrowserTab, in space: Space) {
        let willRemoveRow = !(tab.isPinned && tab.pendingURL == nil)
        if willRemoveRow && !drag.isDragging {
            let section: SidebarSection = tab.isPinned ? .pinned : .today
            let rows = section == .pinned ? (space.pinnedCollapsed ? [] : space.rows(in: .pinned)) : space.rows(in: .today)
            var foundTarget = false
            var slides: [BrowserTab.ID: CGFloat] = [:]
            let pitch = metrics.rowHeight + metrics.tabSpacing
            for row in rows {
                if row.tabs.contains(where: { $0.id == tab.id }) {
                    foundTarget = true
                    continue
                }
                if foundTarget {
                    for rowTab in row.tabs {
                        slides[rowTab.id] = pitch
                    }
                }
            }
            if !slides.isEmpty {
                closeTracker.armManualClose(shiftedIDs: Set(slides.keys), pitch: pitch, slideByTabID: slides)
                syncCloseAnimationState(shiftedIDs: Set(slides.keys), pitch: pitch)
            }
        }
        withAnimation(Motion.tabRemove) {
            tabManager.closeRow(tab)
        }
    }

    private func syncCloseAnimationState(shiftedIDs: Set<BrowserTab.ID>, pitch: CGFloat) {
        isAnimatingTabClose = true
        closingShiftedIDs = shiftedIDs
        closingSlidePitch = pitch
        closeSettleTask?.cancel()
        let settleMS = Int(Motion.tabRemoveSpring.settlingDuration * 1000) + 40
        closeSettleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(settleMS))
            guard !Task.isCancelled else { return }
            closeTracker.clearExpired(force: true)
            isAnimatingTabClose = false
            closingShiftedIDs.removeAll()
            closingSlidePitch = 0
        }
    }

    /// right-clicking the sidebar where no row is: the other way a folder is
    /// made. it appears exactly where the click landed, pinned section included,
    /// resolved the same way a drop at that point would be
    @ViewBuilder
    private var sidebarMenu: some View {
        Button {
            let slot = menuSlot()
            tabManager.newFolder(in: slot.container, at: slot.index)
        } label: {
            Label("New Folder", systemImage: "folder.badge.plus").labelStyle(.titleAndIcon)
        }
        if tabManager.kind == .main {
            Button {
                let slot = menuSlot()
                tabManager.liveFolderDraft = LiveFolderDraft(
                    in: slot.container, at: slot.index, page: tabManager.unlockedContentTab?.url)
            } label: {
                Label("New Live Folder…", systemImage: "antenna.radiowaves.left.and.right").labelStyle(.titleAndIcon)
            }
            if Addons.ID.offered.contains(.easels) {
                Button {
                    tabManager.newEasel()
                } label: {
                    Label("New Easel", systemImage: "rectangle.3.group").labelStyle(.titleAndIcon)
                }
            }
            Divider()
            MenuEntriesView(entries: Self.headerMenuEntries(tabManager.currentSpace, in: tabManager))
        }
    }

    /// the space header's own actions, on the sidebar's menu in every header style
    static func headerMenuEntries(_ space: Space, in tabManager: TabManager) -> [MenuEntry] {
        var entries: [MenuEntry] = [.button("Edit Space…", "pencil") { tabManager.editSpacePending = space.id }]
        if !space.pinnedTabs.isEmpty {
            entries.append(
                .button(space.pinnedCollapsed ? "Show Pinned Tabs" : "Hide Pinned Tabs", space.pinnedCollapsed ? "pin" : "pin.slash") {
                    withAnimation(Motion.pop) { tabManager.setPinnedCollapsed(space, !space.pinnedCollapsed) }
                })
        }
        // only the tab count: the menu is built with the body, and reading every tab's address would redraw it on each load
        if space.todayTabs.count > 1 {
            entries.append(.button("Tidy Tabs", "wind") { tabManager.tidyTabs() })
            entries.append(.button("Close Duplicate Tabs", "square.on.square") { tabManager.closeDuplicateTabs() })
        }
        return entries
    }

    /// where the click that opened the menu landed. read in the action: the menu's content is built
    /// with the body, and hovering moves `menuPoint` without redrawing it
    private func menuSlot() -> (container: SidebarContainer, index: Int?) {
        switch menuPoint.value.flatMap({ resolveDrop(at: $0, excluding: []) }) {
        case .list(let container, let index, _, _): (container, index)
        case .intoFolder(let id): (.folder(id), 0)
        case nil: (.section(.today), nil)
        }
    }

    /// how far a row at this depth is inset. the indent is part of the row's
    /// reported frame, so hit-testing and the insertion line agree with it
    private static let folderIndent: CGFloat = 12

    private func indent(_ depth: Int) -> CGFloat { CGFloat(depth) * Self.folderIndent }

    private func draggableRow(
        _ tab: BrowserTab, in row: SidebarRow, in space: Space, selectionBox: TabSelectionBox, liveFlag: PanelLiveFlag
    ) -> some View {
        let folder: TabFolder? =
            if case .folder(let id) = row.container { space.folder(id) } else { nil }
        return ObservedTabRow(
            flag: selectionBox.tabFlag(for: tab.id),
            tab: tab,
            dragInProgress: drag.isDragging,
            folder: folder?.name,
            liveFolder: folder?.live,
            initialSlideY: initialSlideY(for: tab.id, liveFlag: liveFlag),
            onClose: { target in closeTab(target, in: space) }
        )
        // source slot stays in place, dimmed, while it's being dragged
        .opacity(drag.tab?.id == tab.id ? 0.6 : 1)
        .background { rowFrameReporter(.tab(tab.id), in: row) }
        .padding(.leading, indent(row.depth))
        .gesture(dragGesture(tab))
    }

    private func rowFrameReporter(_ entry: SidebarEntry, in row: SidebarRow) -> some View {
        LivePanelOnly {
            RowFrameReporterView(
                entry: entry,
                container: row.container,
                section: row.section,
                depth: row.depth,
                isGated: isAnimatingTabClose || closeTracker.isGatingFrames || liveSidebarWidth?.isResizing == true,
                measured: measured
            )
        }
    }

    /// a live tab-list entry: a folder header, a draggable row, a split's merged
    /// segment row, or, while a dragged tab dwells over a single tab, the merge
    /// preview (the tab shrunk to one half, a grey drop highlight on the other)
    @ViewBuilder
    private func liveRow(_ row: SidebarRow, in space: Space, selectionBox: TabSelectionBox, liveFlag: PanelLiveFlag) -> some View {
        switch row.kind {
        case .folder(let folder):
            ObservedFolderRow(
                space: space,
                selectionBox: selectionBox,
                folder: folder,
                isDropTarget: folderTarget == folder.id,
                dragInProgress: drag.isDragging,
                onHoverChanged: { setFolderPeek(folder, visible: $0) }
            )
            .opacity(drag.folder?.id == folder.id ? 0.6 : 1)
            .background { rowFrameReporter(.folder(folder.id), in: row) }
            .padding(.leading, indent(row.depth))
            .gesture(folderDragGesture(folder))
        case .tab(let tab):
            if let merge, merge.targetID == tab.id,
                tabManager.currentSpace.splitGroup(containing: tab.id) == nil
            {
                mergePreviewRow(tab, in: row, side: merge.side)
            } else {
                draggableRow(tab, in: row, in: space, selectionBox: selectionBox, liveFlag: liveFlag)
            }
        case .group(let group, let members):
            // the grey gap is a merge (another tab coming in) or a lift (a pane of
            // this split). one stable liveSplitRow call either way: branching the
            // view shape here would tear out the row's in-flight drag gesture
            let liftedHere = liftedPaneID.flatMap { group.contains($0) ? $0 : nil }
            let gap = liftedHere != nil
                ? liftSlot
                : merge.flatMap { group.contains($0.targetID) ? $0.insertIndex : nil }
            ObservedSplitRow(flag: selectionBox.splitFlag(for: group.id)) { isShown in
                liveSplitRow(group: group, members: members, insertIndex: gap, isShown: isShown, in: row)
            }
        }
    }

    /// a split as one row: panes as pills while shown or previewing a drop, else
    /// flush with hairline dividers. a quick drag moves the whole split, a
    /// press-and-hold lifts one pane out, a click re-opens it
    private func liveSplitRow(
        group: SplitGroup, members allMembers: [BrowserTab], insertIndex: Int?, isShown: Bool, in row: SidebarRow
    ) -> some View {
        // a lifted pane leaves the row (it floats as the ghost); the segments
        // still slide, their identities being tab ids
        let members = allMembers.filter { $0.id != liftedPaneID }
        let pills = isShown || insertIndex != nil
        let groupDragging = drag.group?.id == group.id
        let control = splitControl(group, members: allMembers)
        let gap: CGFloat = pills ? Self.splitSegmentGap : 0
        return HStack(spacing: gap) {
            ForEach(Array(members.enumerated()), id: \.element.id) { i, tab in
                if insertIndex == i { greyPlaceholder }
                splitSegment(tab, pill: pills, control: control(tab), in: row)
                if !pills, i < members.count - 1 {
                    Rectangle().fill(ink.opacity(0.18)).frame(width: 1, height: 16)
                }
            }
            if insertIndex == members.count { greyPlaceholder }
        }
        .frame(height: metrics.rowHeight)
        // unshown split lights as one row on hover, like a normal tab
        .background(
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(ink.opacity(!pills && hoveredSplitID == group.id && !drag.isDragging ? 0.09 : 0)))
        .padding(.leading, indent(row.depth))
        .opacity(groupDragging ? 0.6 : 1)
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering in
            if hovering { hoveredSplitID = group.id }
            else if hoveredSplitID == group.id { hoveredSplitID = nil }
        }
        .gesture(splitRowGesture(group: group, members: members))
        .contextMenu { MenuEntriesView(entries: Self.splitRowMenuEntries(group, in: tabManager)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(allMembers.map(\.displayTitle).joined(separator: ", "))
        .accessibilityValue(isShown ? "split view, selected" : "split view")
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { focusSplitAsWhole(group) }
        .accessibilityActions { MenuEntryActions(entries: Self.splitRowMenuEntries(group, in: tabManager)) }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in
            focusSplitAsWhole(group)
            return .handled
        }
        .animation(Motion.pop, value: insertIndex)
        .animation(Motion.hover, value: hoveredSplitID == group.id)
    }

    /// one pane of a split row. the row owns the gestures, so a lifted pane can
    /// leave the layout without cancelling the row's in-flight drag
    private func splitSegment(
        _ tab: BrowserTab, pill: Bool, control: SplitSegmentCell.Control?, in row: SidebarRow
    ) -> some View {
        SplitSegmentCell(tab: tab, plain: !pill, lit: pill, control: drag.isDragging ? nil : control)
            .background { rowFrameReporter(.tab(tab.id), in: row) }
    }

    /// a pane's hover control, the tab row's one slot: an open pinned split
    /// offers − for the whole split; otherwise ✕ closes (or archives) that pane
    private func splitControl(
        _ group: SplitGroup, members: [BrowserTab]
    ) -> (BrowserTab) -> SplitSegmentCell.Control {
        let pinned = members.first?.isPinned == true
        let keepsPin = pinned && members.contains { $0.pendingURL == nil }
        return { tab in
            keepsPin
                ? .init(isCross: false, help: "Close Split and Keep Pinned", keys: ["⌘", "W"]) {
                    tabManager.requestClose(group, keepingPin: true)
                }
                : .init(
                    isCross: true, help: tab.closeTitle,
                    keys: pinned ? [] : ["⌘", "W"]
                ) { tabManager.requestClose(tab) }
        }
    }

    /// re-open a split from the sidebar — restoring its last-focused pane (or the
    /// first). a no-op when it's already the shown split, so a click can't sneak
    /// a pane-focus change (that's the content window's job)
    private func focusSplitAsWhole(_ group: SplitGroup) {
        guard tabManager.displayedSplitGroup?.id != group.id else { return }
        tabManager.clearSelection()
        tabManager.showSplit(group)
        tabManager.isCommandBarVisible = false
    }

    /// the split row's context menu, which VoiceOver also offers as actions
    static func splitRowMenuEntries(_ group: SplitGroup, in tabManager: TabManager) -> [MenuEntry] {
        let members = tabManager.currentSpace.tabs(in: group)
        let pinned = members.first?.isPinned == true
        var entries: [MenuEntry] = [
            .button(pinned ? "Unpin Split" : "Pin Split", pinned ? "pin.slash" : "pin") { tabManager.togglePin(group) },
            .divider,
            .button(group.isLinked ? "Unlink Panes" : "Open Links in Other Pane", "link") {
                tabManager.toggleSplitLinked(group)
            },
            .button("Unsplit", "rectangle") { tabManager.dissolveSplit(group) },
            .divider,
        ]
        if pinned, members.contains(where: { $0.pendingURL == nil }) {
            entries.append(.button("Close Split and Keep Pinned", "minus") {
                tabManager.requestClose(group, keepingPin: true)
            })
        }
        entries.append(.button(pinned ? "Archive Pinned Split" : "Close Split", "xmark") { tabManager.requestClose(group) })
        return entries
    }

    // MARK: - Split row gesture (click re-opens / drag moves whole / hold lifts one)

    private func splitRowGesture(group: SplitGroup, members: [BrowserTab]) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.contentSpace))
            .onChanged { onSplitDragChanged(group, members, $0) }
            .onEnded { onSplitDragEnded(group, $0) }
    }

    private func onSplitDragChanged(_ group: SplitGroup, _ members: [BrowserTab], _ value: DragGesture.Value) {
        splitGestureLocation = value.location
        // press start: note the pane under the cursor and arm the lift timer
        if splitGestureGroupID != group.id {
            splitGestureGroupID = group.id
            splitGestureMode = .undecided
            liftedPaneID = nil
            splitGesturePaneID = members.first { member in
                measured.rowFrames.first(where: { $0.tabID == member.id })?.rect.contains(value.startLocation)
                    ?? false
            }?.id
            splitHoldTask?.cancel()
            splitHoldTask = Task {
                try? await Task.sleep(for: .milliseconds(Self.paneLiftHoldMS))
                guard !Task.isCancelled, splitGestureMode == .undecided,
                    splitGestureGroupID == group.id,
                    let paneID = splitGesturePaneID,
                    let pane = members.first(where: { $0.id == paneID })
                else { return }
                // held in place → lift this pane out: it floats as the ghost and
                // its slot becomes the grey gap (seeded where it sat). lock the slot
                // math to the row's current bounds so the gap can't oscillate
                splitGestureMode = .pane
                liftedPaneID = paneID
                let memberRects = members.compactMap { m in measured.rowFrames.first { $0.tabID == m.id }?.rect }
                liftAnchorRect = unionRect(memberRects) ?? .zero
                liftSlot = members.firstIndex { $0.id == paneID }
                let paneRect = measured.rowFrames.first { $0.tabID == paneID }?.rect
                let grab = paneRect.map {
                    CGSize(
                        width: value.startLocation.x - $0.minX,
                        height: value.startLocation.y - $0.minY)
                } ?? .zero
                drag.begin(pane, fromEssentials: false, at: splitGestureLocation, grab: grab)
            }
            return
        }
        let moved = hypot(
            value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
        switch splitGestureMode {
        case .undecided:
            // moved before the hold fired → move the whole split as a unit
            if moved > Self.splitMoveThreshold {
                splitHoldTask?.cancel()
                splitGestureMode = .group
                let rowRect = unionRect(members.compactMap { m in measured.rowFrames.first { $0.tabID == m.id }?.rect })
                let grab = rowRect.map {
                    CGSize(width: value.startLocation.x - $0.minX, height: value.startLocation.y - $0.minY)
                } ?? .zero
                drag.beginGroup(group, representative: members[0], at: value.location, grab: grab)
            }
        case .group, .pane:
            drag.location = value.location
        }
    }

    private func onSplitDragEnded(_ group: SplitGroup, _ value: DragGesture.Value) {
        let mode = splitGestureMode
        let moved = hypot(value.translation.width, value.translation.height)
        splitHoldTask?.cancel()
        splitHoldTask = nil
        splitGestureGroupID = nil
        splitGestureMode = .undecided
        splitGesturePaneID = nil

        switch mode {
        case .undecided:
            // a click (no drag, no lift) → re-open the split if it isn't shown
            liftedPaneID = nil
            focusSplitAsWhole(group)
        case .group:
            liftedPaneID = nil
            drag.end()
        case .pane:
            withAnimation(Motion.pop) { liftedPaneID = nil }
            // lifted but barely moved → cancel; the pane stays in the split
            if moved < 10 {
                withAnimation(Motion.pop) { drag.clear() }
                resetMerge()
                resetLift()
            } else {
                drag.end()
            }
        }
    }

    /// the merge preview over a single tab: the tab in one half, a grey drop
    /// highlight in the other. reports the *full*-row frame (not the shrunk cell)
    /// so the dwell stays locked while the cursor is anywhere over the row
    private func mergePreviewRow(_ tab: BrowserTab, in row: SidebarRow, side: HorizontalSide) -> some View {
        HStack(spacing: Self.splitSegmentGap) {
            if side == .left { greyPlaceholder }
            SplitSegmentCell(tab: tab)
            if side == .right { greyPlaceholder }
        }
        .background { rowFrameReporter(.tab(tab.id), in: row) }
        .padding(.leading, indent(row.depth))
        .animation(Motion.pop, value: side)
    }

    private var greyPlaceholder: some View {
        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
            .fill(ink.opacity(0.12))
            .frame(maxWidth: .infinity)
            .frame(height: metrics.rowHeight)
    }

    // MARK: - Drag-to-split (dwell-over-tab)

    /// called as the drag moves: hold a merge preview while the cursor stays over
    /// its locked target, otherwise look for a new tab to dwell on
    private func updateDwell() {
        guard drag.isDragging, let dragged = drag.tab, !dragged.isEssential,
            drag.group == nil,  // moving a whole split never merges
            drag.folder == nil,  // nor does moving a folder
            !essentialZoneActive, !drag.isOverContent, drag.spaceDropTarget == nil
        else { resetMerge(); return }

        // locked onto a target: keep it while the cursor stays within its row
        if merge != nil, mergeAnchorRect.insetBy(dx: -4, dy: -4).contains(drag.location) {
            refreshMerge()
            return
        }

        // find a fresh tab/segment under the cursor to dwell on. nested rows
        // overlap, so the deepest hit wins — the first one is undefined
        let hits = measured.rowFrames.filter {
            $0.tabID != nil && $0.tabID != dragged.id && $0.rect.contains(drag.location)
        }
        guard let frame = hits.max(by: { $0.depth < $1.depth }), let frameTabID = frame.tabID
        else {
            resetMerge()
            return
        }
        // only the middle vertical third of a tab is the merge zone — the top and
        // bottom thirds stay reorder zones (insert above / below)
        let third = frame.rect.height / 3
        guard drag.location.y > frame.rect.minY + third,
            drag.location.y < frame.rect.maxY - third
        else {
            resetMerge()
            return
        }
        // can't merge a tab into a split it's already part of
        if let group = tabManager.currentSpace.splitGroup(containing: frameTabID),
            group.contains(dragged.id)
        {
            resetMerge()
            return
        }
        if dwellRowID != frameTabID {
            dwellRowID = frameTabID
            merge = nil
            dwellTask?.cancel()
            let targetID = frameTabID
            dwellTask = Task {
                try? await Task.sleep(for: .milliseconds(Self.mergeDwellMS))
                guard !Task.isCancelled, dwellRowID == targetID, drag.isDragging else { return }
                fireMerge(targetID)
            }
        }
    }

    /// the dwell fired — capture the target's full-row bounds and show the preview
    private func fireMerge(_ targetID: BrowserTab.ID) {
        let space = tabManager.currentSpace
        if let group = space.splitGroup(containing: targetID) {
            let rects = group.tabIDs.compactMap { id in measured.rowFrames.first { $0.tabID == id }?.rect }
            guard group.tabIDs.count < SplitGroup.maxPanes, let rect = unionRect(rects) else {
                resetMerge()
                return
            }
            mergeAnchorRect = rect
            merge = MergePreview(
                targetID: targetID, side: .left,
                insertIndex: slotIndex(drag.location.x, in: rect, slots: group.tabIDs.count + 1))
        } else {
            guard let rect = measured.rowFrames.first(where: { $0.tabID == targetID })?.rect else { return }
            mergeAnchorRect = rect
            merge = MergePreview(
                targetID: targetID,
                side: drag.location.x < rect.midX ? .left : .right, insertIndex: 0)
        }
    }

    /// recompute side / insertion slot from the cursor while the target is locked
    private func refreshMerge() {
        guard let current = merge else { return }
        if let group = tabManager.currentSpace.splitGroup(containing: current.targetID) {
            let idx = slotIndex(drag.location.x, in: mergeAnchorRect, slots: group.tabIDs.count + 1)
            if idx != current.insertIndex {
                merge = MergePreview(targetID: current.targetID, side: .left, insertIndex: idx)
            }
        } else {
            let side: HorizontalSide = drag.location.x < mergeAnchorRect.midX ? .left : .right
            if side != current.side {
                merge = MergePreview(targetID: current.targetID, side: side, insertIndex: 0)
            }
        }
    }

    private func resetMerge() {
        dwellTask?.cancel()
        dwellTask = nil
        if dwellRowID != nil { dwellRowID = nil }
        if merge != nil { merge = nil }
        if mergeAnchorRect != .zero { mergeAnchorRect = .zero }
    }

    // MARK: - Lift-out (pane pulled from its own split)

    /// while a pane is lifted out, track the slot it'd drop back into over its
    /// source row, or clear it once the cursor pulls clear and the list's
    /// insertion line takes over
    private func updateLift() {
        guard let lifted = liftedPaneID, liftAnchorRect != .zero,
            let group = tabManager.currentSpace.splitGroup(containing: lifted)
        else {
            if liftSlot != nil { liftSlot = nil }
            return
        }
        guard liftAnchorRect.insetBy(dx: 0, dy: -6).contains(drag.location) else {
            if liftSlot != nil { withAnimation(Motion.pop) { liftSlot = nil } }
            return
        }
        let slot = slotIndex(drag.location.x, in: liftAnchorRect, slots: group.tabIDs.count)
        if liftSlot != slot { withAnimation(Motion.pop) { liftSlot = slot } }
    }

    private func resetLift() {
        if liftSlot != nil { liftSlot = nil }
        if liftAnchorRect != .zero { liftAnchorRect = .zero }
    }

    /// open the empty-favourites drop zone while a dragged tab is held above the
    /// space header. opening pushes the header down, so the close threshold sits
    /// a zone's height below the open one
    private func updateEmptyEssentialsReveal() {
        // non-empty grids are always shown; an incognito window has none to drop into
        guard tabManager.kind == .main, tabManager.essentials.isEmpty else { return }
        let shouldReveal =
            drag.isDragging && drag.group == nil && drag.folder == nil
            && measured.spaceHeaderRect != .zero && drag.location.y < measured.spaceHeaderRect.midY
        if shouldReveal != revealEmptyEssentials {
            withAnimation(Motion.pop) { revealEmptyEssentials = shouldReveal }
        }
    }

    private func slotIndex(_ x: CGFloat, in rect: CGRect, slots: Int) -> Int {
        guard rect.width > 0, slots > 0 else { return 0 }
        let raw = Int((x - rect.minX) / rect.width * CGFloat(slots))
        return min(max(raw, 0), slots - 1)
    }

    private func unionRect(_ rects: [CGRect]) -> CGRect? {
        guard var u = rects.first else { return nil }
        for r in rects.dropFirst() { u = u.union(r) }
        return u
    }

    /// drop while a merge preview is up: tile the dragged tab with the target
    private func commitMergeDrop(_ tab: BrowserTab, _ preview: MergePreview) {
        let space = tabManager.currentSpace
        if let group = space.splitGroup(containing: preview.targetID) {
            tabManager.addToSplit(group, tab: tab, at: preview.insertIndex)
        } else if let target = space.tabs.first(where: { $0.id == preview.targetID }),
            target.id != tab.id
        {
            let members = preview.side == .left ? [tab, target] : [target, tab]
            tabManager.createSplit(members, anchor: target)
        }
    }

    private var boundaryReader: some View {
        LivePanelOnly {
            BoundaryReporterView(measured: measured)
        }
    }

    private func dragGesture(_ tab: BrowserTab) -> some Gesture {
        // instant drag; a small threshold keeps plain clicks selecting.
        // on macOS, scrolling is wheel/trackpad — no conflict with click-drag
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.contentSpace))
            .onChanged { value in
                if drag.tab == nil {
                    let origin = measured.rowFrames.first { $0.tabID == tab.id }?.rect.origin ?? value.startLocation
                    let grab = CGSize(
                        width: value.startLocation.x - origin.x,
                        height: value.startLocation.y - origin.y)
                    drag.begin(tab, fromEssentials: false, at: value.location, grab: grab)
                } else {
                    drag.location = value.location
                }
            }
            .onEnded { value in
                drag.location = value.location
                drag.end()
            }
    }

    /// a folder is dragged whole — press-drag on its header row, exactly like a
    /// tab row, and its subtree travels with it
    private func folderDragGesture(_ folder: TabFolder) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.contentSpace))
            .onChanged { value in
                if drag.folder == nil {
                    let origin =
                        measured.rowFrames.first { $0.entry == .folder(folder.id) }?.rect.origin
                        ?? value.startLocation
                    drag.beginFolder(
                        folder, at: value.location,
                        grab: CGSize(
                            width: value.startLocation.x - origin.x,
                            height: value.startLocation.y - origin.y))
                } else {
                    drag.location = value.location
                }
            }
            .onEnded { value in
                drag.location = value.location
                drag.end()
            }
    }

    /// the drag is over the favourites. the border is the space name's midline
    /// rather than the grid's own edge: one landmark you can aim at, with the
    /// pinned section owning everything below it. a folder or a whole split is
    /// never a favourite
    private var essentialZoneActive: Bool {
        guard drag.isDragging, drag.folder == nil, drag.group == nil, measured.essentialsFrame != .zero
        else { return false }
        guard measured.spaceHeaderRect != .zero else { return measured.essentialsFrame.contains(drag.location) }
        return drag.location.y < measured.spaceHeaderRect.midY
    }

    /// the favourites grid's analytic geometry (the dragged tile excluded from
    /// the count, since it's pulled out of the layout while dragging)
    private var essentialsMath: EssentialsGridMath {
        EssentialsGridMath(
            width: measured.essentialsFrame.width, origin: measured.essentialsFrame.origin,
            spacing: metrics.tabSpacing, tileHeight: metrics.essentialTileHeight,
            minTileWidth: metrics.essentialTileMin)
    }

    /// the favourites laid out while dragging (the dragged one removed)
    private var essentialBaseCount: Int {
        tabManager.essentials.count - (drag.fromEssentials ? 1 : 0)
    }

    /// row-major insertion slot among the favourites for the current cursor,
    /// derived analytically so it tracks the cursor cleanly without glitching
    private var essentialDropIndex: Int {
        essentialsMath.insertionIndex(at: drag.location, count: essentialBaseCount)
    }

    /// the folder the drop would file into, so its row can show it
    private var folderDropTarget: TabFolder.ID? {
        if case .intoFolder(let id) = dropTarget { return id }
        return nil
    }

    @ViewBuilder
    private var dragOverlay: some View {
        if drag.isDragging {
            // the insertion line — only when the drop lands in the tab list: the
            // favourites grid opens a gap instead, and a dwell shows the merge
            // preview. its indent is what names the container it resolved to
            if merge == nil, liftSlot == nil, !essentialZoneActive,
                !drag.isOverContent,  // over the content → the card overlay owns the preview
                case .list(_, _, let lineY, let depth) = dropTarget
            {
                let inset = indent(depth)
                Capsule()
                    .fill(ink.opacity(0.85))
                    .frame(width: max(measured.tabContentRect.width - inset - 8, 0), height: 3)
                    .position(x: measured.tabContentRect.midX + inset / 2, y: lineY)
            }

            // one ghost following the cursor: a split as its pill row, a tab as a
            // row that morphs to a tile over the favourites. over the content the
            // content area's own ghost takes over
            if rearrange.incoming {
                EmptyView()
            } else if let folder = drag.folder {
                FolderDragGhost(folder: folder, rowSize: ghostRowSize)
                    .position(ghostCenter(size: ghostRowSize))
                    .allowsHitTesting(false)
            } else if let group = drag.group {
                SplitDragGhost(
                    members: tabManager.currentSpace.tabs(in: group),
                    gap: Self.splitSegmentGap, rowSize: ghostRowSize)
                    .position(ghostCenter(size: ghostRowSize))
                    .allowsHitTesting(false)
            } else if let tab = drag.tab {
                DragGhost(
                    tab: tab, overEssentials: essentialZoneActive,
                    tileSize: ghostTileSize, rowSize: ghostRowSize)
                    .position(ghostCenter(size: essentialZoneActive ? ghostTileSize : ghostRowSize))
                    .allowsHitTesting(false)
            }
        }
    }

    private func commitDrop() {
        // a folder drag carries no tab, and lands only in the list
        if let folder = drag.folder {
            if case .list(let container, let index, _, _) = dropTarget {
                tabManager.moveFolder(folder, to: container, at: index)
            } else if case .intoFolder(let id) = dropTarget {
                tabManager.moveFolder(folder, to: .folder(id), at: 0)
            }
            withAnimation(Motion.pop) { drag.clear() }
            resetMerge()
            resetLift()
            return
        }
        guard let tab = drag.tab else { return }
        let pendingMerge = merge
        // a pane lifted from its split and released back over that row → reorder it
        // to the gap's slot rather than treating it as a list move
        let liftReorder: (SplitGroup, Int)? = liftSlot.flatMap { slot in
            tabManager.currentSpace.splitGroup(containing: tab.id).map { ($0, slot) }
        }
        defer {
            withAnimation(Motion.pop) { drag.clear() }
            resetMerge()
            resetLift()
            if revealEmptyEssentials { withAnimation(Motion.pop) { revealEmptyEssentials = false } }
        }

        // dropped on a space icon → move the tab into that space
        if let spaceID = drag.spaceDropTarget,
            let destination = tabManager.spaces.first(where: { $0.id == spaceID })
        {
            tabManager.moveTab(tab, toSpace: destination)
            return
        }

        // moving a whole split as a unit → reorder all its panes together
        if let group = drag.group {
            switch dropTarget {
            case .list(let container, let index, _, _):
                tabManager.moveGroup(group, to: container, at: index)
            case .intoFolder(let id):
                tabManager.moveGroup(group, to: .folder(id), at: 0)
            case nil:
                break
            }
            return
        }

        // lifted a pane back into its own split at a new slot → reorder it there
        if let (group, slot) = liftReorder {
            tabManager.movePaneInSplit(group, tab: tab, to: slot)
            return
        }

        // dropped onto the content area → tile into a split
        if drag.isOverContent {
            commitContentSplit(tab)
            return
        }

        // released while dwelling over a tab → merge them into a split
        if let pendingMerge {
            commitMergeDrop(tab, pendingMerge)
            return
        }

        // dropped in the favourites grid → reorder there, or promote into it
        if essentialZoneActive {
            if tab.isEssential {
                tabManager.reorderEssential(tab, to: essentialDropIndex)
            } else {
                tabManager.promoteEssential(tab, at: essentialDropIndex)
            }
            return
        }
        // dropped in the tab list
        let container: SidebarContainer
        let index: Int
        switch dropTarget {
        case .list(let resolved, let slot, _, _): (container, index) = (resolved, slot)
        case .intoFolder(let id): (container, index) = (.folder(id), 0)
        case nil: return
        }
        if tab.isEssential {
            tabManager.demoteEssential(tab, to: container, at: index)
        } else {
            tabManager.moveTab(tab, to: container, at: index)
        }
    }

    /// a tab dropped on the content area, at the rearrange overlay's target: into
    /// the shown split, else tiled with the lone focused page on that side;
    /// without a resolved target, appended to the split or tiled on the right
    private func commitContentSplit(_ tab: BrowserTab) {
        guard !tab.isEssential else { return }
        let target = rearrange.target
        if let group = tabManager.displayedSplitGroup,
            group.leafCount < SplitGroup.maxPanes, !group.contains(tab.id)
        {
            if let target { tabManager.addPane(tab, to: group, target: target) }
            else { tabManager.addToSplit(group, tab: tab) }
        } else if let focused = tabManager.selectedTab, focused.id != tab.id,
            !focused.isEssential,
            tabManager.currentSpace.tabs.contains(where: { $0.id == focused.id }),
            tabManager.currentSpace.splitGroup(containing: tab.id) == nil
        {
            tabManager.createSplit(
                dropping: tab, onto: focused, edge: target?.edge ?? .right)
        }
    }

    /// the entries the current drag carries — a folder's whole subtree, a split's
    /// every pane, or the one tab. They're excluded from the insertion maths, and
    /// no resolution may land inside them
    private var draggedEntries: Set<SidebarEntry> {
        let space = tabManager.currentSpace
        if let folder = drag.folder {
            var carried: Set<SidebarEntry> = [.folder(folder.id)]
            for id in space.tabIDs(under: .folder(folder.id)) { carried.insert(.tab(id)) }
            for id in space.folderIDs(under: .folder(folder.id)) { carried.insert(.folder(id)) }
            return carried
        }
        if let group = drag.group { return Set(group.tabIDs.map { SidebarEntry.tab($0) }) }
        return drag.tab.map { [.tab($0.id)] } ?? []
    }

    /// where the current drag would land
    private var dropTarget: DropResolution? {
        // a lit space icon owns the drop; resolveDrop would still name a row beneath it
        guard drag.isDragging, drag.spaceDropTarget == nil else { return nil }
        // a folder has nowhere to go outside the sidebar, so a release there
        // cancels instead of filing it wherever the cursor's y happened to point
        if drag.folder != nil, drag.location.x > measured.tabContentRect.maxX + metrics.rowTrailingPadding {
            return nil
        }
        return resolveDrop(at: drag.location, excluding: draggedEntries)
    }

    /// resolve a point in the sidebar's shared space to a drop position. A gap
    /// between two rows names as many candidate parents as the deeper row has
    /// ancestors, and the cursor's x picks between them by indent.
    private func resolveDrop(at point: CGPoint, excluding excluded: Set<SidebarEntry>)
        -> DropResolution?
    {
        guard let boundary = measured.newTabBoundaryY else { return nil }
        let space = tabManager.currentSpace
        let section: SidebarSection = point.y < boundary ? .pinned : .today
        let rows =
            measured.rowFrames
            .filter { $0.section == section && !excluded.contains($0.entry) }
            .sorted { $0.rect.midY < $1.rect.midY }

        // over a folder's own row: its middle band files the drop *into* it,
        // which is the only way a tab joins a folder
        if let folder = rows.last(where: { frame in
            if case .folder = frame.entry { return frame.rect.contains(point) }
            return false
        }), case .folder(let id) = folder.entry {
            let edge = folder.rect.height / 4
            if point.y > folder.rect.minY + edge, point.y < folder.rect.maxY - edge {
                return .intoFolder(id)
            }
        }

        let above = rows.last { $0.rect.midY < point.y }
        let below = rows.first { $0.rect.midY >= point.y }

        // the containers this gap could belong to: everything from the deepest
        // side up to the shallower one
        var candidates: [SidebarContainer] = []
        if let above {
            // just under an *expanded* folder's header, the first candidate is
            // inside it — that gap is its first child slot
            if case .folder(let id) = above.entry, space.folder(id)?.isExpanded == true,
                !excluded.contains(.folder(id))
            {
                candidates.append(.folder(id))
            }
            var current: SidebarContainer? = above.container
            while let container = current {
                candidates.append(container)
                if case .folder(let id) = container { current = space.parent(of: .folder(id)) }
                else { current = nil }
            }
        }
        let floor = below?.container ?? .section(section)
        // never resolve above the row below's own container — a drop between two
        // siblings can't land outside them
        if let cut = candidates.firstIndex(of: floor) {
            candidates = Array(candidates.prefix(through: cut))
        } else if candidates.isEmpty {
            candidates = [floor]
        }
        // deepest first is the order the cursor reads left-to-right in reverse
        let chosen =
            candidates.first { space.depth(of: $0) <= depthFor(x: point.x) }
            ?? candidates.last ?? .section(section)
        // a resolution inside the dragged folder would make the tree a cycle
        if case .folder(let id) = chosen, excluded.contains(.folder(id)) { return nil }

        var index = rows.filter { $0.container == chosen && $0.rect.midY < point.y }.count
        // a folded folder draws only the tab you are on, which may sit deeper in
        // it: count from that tab's slot among the folder's own children
        if index > 0, let above, case .folder(let id) = chosen, space.folder(id)?.isExpanded == false {
            var entry = above.entry
            while let up = space.parent(of: entry), up != chosen, case .folder(let parentID) = up {
                entry = .folder(parentID)
            }
            let siblings = space.entries(in: chosen).filter { !excluded.contains($0) }
            index = siblings.firstIndex(of: entry).map { $0 + 1 } ?? siblings.count
        }
        return .list(
            container: chosen, index: index,
            lineY: lineY(above: above, below: below, in: section, boundary: boundary),
            depth: space.depth(of: chosen))
    }

    /// the indent level the drag aims at, read from the ghost's leading edge —
    /// the cursor's own x carries the grab offset, which would pick the parent.
    /// each level is a band centred on its indent, so straight down keeps depth
    private func depthFor(x: CGFloat) -> Int {
        guard drag.isDragging else {
            return max(0, Int((x - measured.tabContentRect.minX - metrics.rowLeadingPadding) / Self.folderIndent))
        }
        let lead = x - min(max(drag.grabOffset.width, 0), ghostRowSize.width) - measured.tabContentRect.minX
        return max(0, Int(lead / Self.folderIndent + 0.5))
    }

    private func lineY(
        above: SidebarRowFrame?, below: SidebarRowFrame?, in section: SidebarSection,
        boundary: CGFloat
    ) -> CGFloat {
        let spacing = metrics.tabSpacing
        switch (above, below) {
        case (nil, nil): return section == .pinned ? boundary - 22 : boundary + 22
        case (nil, .some(let b)): return b.rect.minY - spacing / 2
        case (.some(let a), nil): return a.rect.maxY + spacing / 2
        case (.some(let a), .some(let b)): return (a.rect.maxY + b.rect.minY) / 2
        }
    }

    /// the ghost's centre for a rendered `size`, keeping the cursor on the spot it
    /// grabbed; the grab offset is clamped so a ghost morphed smaller than its
    /// source stays under the cursor
    private func ghostCenter(size: CGSize) -> CGPoint {
        let gx = min(max(drag.grabOffset.width, 0), size.width)
        let gy = min(max(drag.grabOffset.height, 0), size.height)
        return CGPoint(
            x: drag.location.x - gx + size.width / 2,
            y: drag.location.y - gy + size.height / 2)
    }

    /// the ghost's size over the tab list — a full-width tab row
    private var ghostRowSize: CGSize {
        CGSize(width: max(measured.tabContentRect.width, 120), height: metrics.rowHeight)
    }

    /// the ghost's size over the favourites — the exact width of the slot it'll
    /// land in, i.e. the gap's row in the previewed (count + the gap) layout
    private var ghostTileSize: CGSize {
        let w = essentialsMath.tileWidth(forSlot: essentialDropIndex, count: essentialBaseCount + 1)
        let width = (w.isFinite && w > 0) ? w : (measured.essentialsFrame.width > 0 ? measured.essentialsFrame.width : measured.tabContentRect.width)
        return CGSize(width: width, height: metrics.essentialTileHeight)
    }

    // MARK: - Space carousel

    /// empty gutter between panels in the swipe filmstrip, so the next space's
    /// tabs arrive after a window-edge gap rather than flush against the last
    private static let spaceGutter: CGFloat = 14

    /// same window-edge gap, but between the library panel and the spaces, so
    /// neither shows while the other is centred
    private static let libraryGutter: CGFloat = 14

    private var rowWidth: CGFloat? {
        edgeWidth.map { Self.contentWidth(sidebarWidth: $0, rim: edgeInset, collapsed: isSidebarCollapsed) }
    }

    /// the content column's fixed width with the library closed: exactly what the
    /// margins leave, so rows don't re-truncate while the sidebar animates
    private var baseContentWidth: CGFloat {
        Self.contentWidth(sidebarWidth: effectiveWidth, rim: edgeInset, collapsed: isSidebarCollapsed)
    }

    /// static so the suite can check the content fits between the margins
    static func contentWidth(sidebarWidth: Double, rim: Double, collapsed: Bool) -> CGFloat {
        CGFloat(sidebarWidth) - contentInset - trailingInset(rim: rim, collapsed: collapsed)
    }
    /// fixed, so the list doesn't reflow while the sidebar animates to the Library's width
    private var libraryContentWidth: CGFloat {
        Self.contentWidth(sidebarWidth: LibrarySidebar.width(over: effectiveWidth), rim: edgeInset, collapsed: isSidebarCollapsed)
    }

    /// the normal sidebar contents — url field, fixed favourites, and the space
    /// carousel — i.e. everything shown when the library is closed. lives beside
    /// the library panel so the pair can slide between the two
    private var spaceContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !showsToolbar {
                UrlField()
                    .modifier(BlendedInk())
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.bottom, metrics.urlToTabsGap)
            }
            // the favourites sit above the swiping space pager. with none yet, the drop
            // zone opens only once a dragged tab is pulled up past the space header
            Live {
                if tabManager.essentials.isEmpty && drag.isDragging && revealEmptyEssentials {
                    favouritesGrid([]).padding(.bottom, metrics.urlToTabsGap)
                } else {
                    SwitchingFavourites(gap: metrics.urlToTabsGap) { favouritesGrid($0) }
                }
            }
            spacePager
        }
    }

    private func favouritesGrid(_ tabs: [BrowserTab]) -> some View {
        let gridWidth = baseContentWidth
        let targetCols = EssentialsGridMath.columns(
            for: gridWidth, spacing: metrics.tabSpacing, minTileWidth: metrics.essentialTileMin)
        return EssentialsGrid(
            tabs: tabs,
            previewIndex: essentialZoneActive ? essentialDropIndex : nil,
            hiddenID: drag.fromEssentials ? drag.tab?.id : nil,
            dragActive: drag.isDragging,
            availableWidth: gridWidth,
            targetColumns: targetCols,
            liveSidebarWidth: liveSidebarWidth)
            .modifier(BlendedInk())
            .environment(\.layoutDirection, .leftToRight)
            .background {
                if liveSidebarWidth?.isResizing != true {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { f in
                            measured.essentialsFrame = f
                        }
                }
            }
    }

    private var currentIndex: Int {
        tabManager.stripSpaces.firstIndex { $0.id == tabManager.selectedSpaceID } ?? 0
    }

    /// where a swipe starts from: the current space, or the uncommitted target
    /// of a run of quick swipes
    private var swipeBase: Int { chainBase ?? currentIndex }

    /// a space's header and tab list. The current space's is live (drag to
    /// reorder, selection, rename, edit); a neighbour's is the same tab list,
    /// parked, so switching only changes which one is interactive
    private func panel(_ space: Space, liveFlag: PanelLiveFlag) -> some View {
        VStack(alignment: .leading, spacing: metrics.headerToTabsGap) {
            PanelSpaceHeaderSlot(space: space, liveFlag: liveFlag, measured: measured)
            if SpaceLock.shared.isLocked(space) {
                LockedTabsNote(space: space)
            } else {
                tabArea(space, liveFlag: liveFlag)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.chromeInk, space.appearance.chromeInk)
        .environment(\.spaceAccent, space.appearance.accent)
        .environment(\.layoutDirection, .leftToRight)
        .modifier(PanelLiveInteractionModifier(liveFlag: liveFlag))
    }

    /// space switching as a filmstrip: every built space side by side, scrolled
    /// to the selected one. only the current space's panel is live
    private var spacePager: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let pitch = w + Self.spaceGutter
            let built = builtSlots
            let slots = tabManager.stripSpaces.enumerated().filter {
                !PerfFlags.windowsFilmstripPanels || built.contains($0.offset)
            }
            let selectedID = tabManager.selectedSpaceID
            let strip = ZStack(alignment: .topLeading) {
                ForEach(slots, id: \.element.id) { i, space in
                    let flag = liveFlags.flag(for: space.id, initiallyLive: space.id == selectedID)
                    PanelSlot(
                        space: space,
                        liveFlag: flag,
                        headerStyle: headerStyle,
                        folderTarget: folderTarget,
                        merge: merge,
                        liftedPaneID: liftedPaneID,
                        liftSlot: liftSlot,
                        hoveredSplitID: hoveredSplitID,
                        isAnimatingTabClose: isAnimatingTabClose,
                        closingShiftedIDs: closingShiftedIDs,
                        closingSlidePitch: closingSlidePitch
                    ) { panel(space, liveFlag: flag) }
                        .equatable()
                        .frame(width: w)
                        .offset(x: CGFloat(i) * pitch)
                }
            }
            Group {
                if PerfFlags.slidesPagerInLayer {
                    PagerHost(page: currentIndex, count: tabManager.stripSpaces.count, width: w, pitch: pitch, followsSpaces: true, content: strip)
                        .frame(width: w + 2 * RowHighlight.glassBleed, height: geo.size.height)
                        .padding(.horizontal, -RowHighlight.glassBleed)
                } else {
                    strip
                        .modifier(PagerOffset(pitch: pitch))
                        .frame(width: w, height: geo.size.height, alignment: .topLeading)
                        .clippedPastSides()
                }
            }
            .onChange(of: selectedID, initial: true) { _, next in
                liveFlags.update(selectedSpaceID: next)
                let liveSpaceIDs = Set(tabManager.stripSpaces.map(\.id))
                liveFlags.prune(liveSpaceIDs: liveSpaceIDs)
                selectionBoxes.prune(liveSpaceIDs: liveSpaceIDs)
                closeTracker.prune(liveSpaceIDs: liveSpaceIDs)
            }
            .onAppear {
                panelWidth = w
                tabManager.spacePagePosition = Double(currentIndex)
                tabManager.backdropPosition = Double(currentIndex)
            }
            .onChange(of: w) { _, new in panelWidth = new }
            .task {
                await tabManager.untilWindowVisible()
                buildsNeighbours = true
            }
            .task(id: currentIndex) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, settledSpace != tabManager.selectedSpaceID else { return }
                previousSettledSpace = settledSpace
                settledSpace = tabManager.selectedSpaceID
            }
        }
    }

    /// panels kept built: the current slot, the slot it slid in from, the settled
    /// space and its neighbours, and the space settled before. a run of quick
    /// swipes keeps only the live panel and the run's own reach
    private var builtSlots: Set<Int> {
        guard buildsNeighbours || !PerfFlags.buildsShownPanelFirst else { return [currentIndex] }
        if let chainBase { return [currentIndex, chainBase - 1, chainBase, chainBase + 1] }
        let strip = tabManager.stripSpaces
        let from = currentIndex + (tabManager.spaceSwitchForward ? -1 : 1)
        var built: Set<Int> = [currentIndex, from]
        // settled spaces by identity: a jump's glide swaps which space sits in which slot
        let order = tabManager.spaces
        if let settled = settledSpace.flatMap({ id in order.firstIndex { $0.id == id } }) {
            for space in order[max(settled - 1, 0)...min(settled + 1, order.count - 1)] {
                if let slot = strip.firstIndex(where: { $0.id == space.id }) { built.insert(slot) }
            }
        } else {
            built.formUnion([currentIndex - 1, currentIndex + 1])
        }
        if !tabManager.switchSlides { built.formUnion([currentIndex - 1, currentIndex + 1]) }
        if let slot = previousSettledSpace.flatMap({ id in strip.firstIndex { $0.id == id } }) { built.insert(slot) }
        return built
    }

    /// finger travel needed to move one full page, as a multiple of the page
    /// pitch — above 1 makes the swipe less sensitive (drag further per space)
    private static let swipeResistance: CGFloat = 1.3

    private func handleSwipeChanged(_ translation: CGFloat) {
        // library sits left of the first space but isn't in the pager strip;
        // leave the (hidden) pager parked so it doesn't switch spaces behind it.
        // the open/close decision lands on release. an incognito window has one space
        guard tabManager.kind == .main, !tabManager.isLibraryOpen else { return }
        let travel = (panelWidth + Self.spaceGutter) * Self.swipeResistance
        guard travel > 0 else { return }

        // a new swipe (even one starting mid-settle) takes over the carousel,
        // anchored to the live position so it continues seamlessly
        if !isSwiping { beginInteractiveSwipe() }

        // finger right (positive) reveals the previous (left) space, so the
        // position decreases. cap at the immediate neighbours and the row ends
        let base = Double(swipeBase)
        var pos = swipeAnchor - Double(translation) / Double(travel)
        pos = max(base - 1, min(base + 1, pos))
        pos = max(0, min(Double(tabManager.spaces.count - 1), pos))
        tabManager.spacePagePosition = pos
        tabManager.backdropPosition = pos  // colour tracks the drag 1:1
    }

    /// take over the carousel for a freshly-started swipe. a settle in flight
    /// hands its target over as the chain's base: the switch commits only when a
    /// settle finishes undisturbed
    private func beginInteractiveSwipe() {
        isSwiping = true
        scroll.rest()
        settleToken += 1  // invalidate any in-flight settle's completion
        if isSettling, let pending = pendingTarget {
            chainBase = pending
            pendingTarget = nil
        }
        swipeAnchor = onScreenPosition
        isSettling = false
        // the drag writes the position un-animated from here, which cancels the
        // spring — so hand it the value the spring was actually showing, or the
        // strip jumps from mid-flight to wherever the model had already landed
        tabManager.spacePagePosition = swipeAnchor
    }

    /// where the filmstrip is on screen: `withAnimation` stores the destination at
    /// once and interpolates only the rendered `.offset`
    private var onScreenPosition: Double {
        guard isSettling else { return tabManager.spacePagePosition }
        let target = tabManager.spacePagePosition - settleFrom
        let elapsed = CACurrentMediaTime() - settleStart
        return settleFrom + Motion.carouselSpring.value(target: target, time: elapsed)
    }

    private func handleSwipeEnded(_ translation: CGFloat) {
        // released now, not at settle, so the next swipe can take over at once
        let wasSwiping = isSwiping
        isSwiping = false
        guard tabManager.kind == .main else { return }
        let travel = (panelWidth + Self.spaceGutter) * Self.swipeResistance
        let threshold = travel * 0.25  // a quarter-page of finger travel commits

        // library behaves like the page left of space 0: swipe left (finger
        // left, negative) slides back out to the spaces
        if tabManager.isLibraryOpen {
            if translation < -threshold {
                withAnimation(Motion.panel) {
                    tabManager.isLibraryOpen = false
                }
            }
            return
        }

        guard wasSwiping else { return }
        // spaces can go mid-swipe (a sync, a shortcut), so a chained base may be past the end
        let last = tabManager.stripSpaces.count - 1
        guard last >= 0 else { return }
        let base = min(swipeBase, last)

        // already at the leftmost space and swiping further right → open the
        // Library (Archive/Downloads/History), arc's "swipe past the edge" feel
        if translation > threshold, base == 0 {
            // a run of quick swipes lands on the first space before the Library covers it
            if chainBase != nil {
                if base != currentIndex {
                    settledSpace = tabManager.stripSpaces[base].id
                    previousSettledSpace = nil
                    tabManager.selectSpace(tabManager.stripSpaces[base], animatePosition: false)
                } else {
                    tabManager.endContentSwitch()
                }
                chainBase = nil
            }
            withAnimation(Motion.spaceColorSettle) { tabManager.backdropPosition = Double(base) }
            withAnimation(Motion.carousel) { tabManager.spacePagePosition = Double(base) }
            withAnimation(Motion.panel) {
                tabManager.isLibraryOpen = true
            }
            return
        }

        // commit relative to where the carousel actually sits now (a chained
        // swipe may have started mid-settle), not the raw finger translation
        var target = base
        if tabManager.spacePagePosition < Double(base) - 0.25, base - 1 >= 0 {
            target = base - 1
        } else if tabManager.spacePagePosition > Double(base) + 0.25, base + 1 <= last {
            target = base + 1
        }

        // at release: show the target space's (already-mounted) page now, so the
        // content crossfades in lockstep with the slide instead of snapping in
        // when the carousel settles. the pager's own reslot stays at completion
        // slots are `stripSpaces` order, which a click-jump's glide reorders
        let landing = tabManager.stripSpaces[target]
        if target != base, let index = tabManager.spaces.firstIndex(where: { $0.id == landing.id }) {
            tabManager.beginContentSwitch(toSpaceAt: index)
        }

        isSettling = true
        pendingTarget = target
        settleFrom = tabManager.spacePagePosition
        settleStart = CACurrentMediaTime()
        settleToken += 1
        let token = settleToken
        let origin = tabManager.selectedSpaceID
        // the colour eases straight to the target with no overshoot, so the
        // spring's bounce can't flash the next space's colour mid-settle
        withAnimation(Motion.spaceColorSettle) {
            tabManager.backdropPosition = Double(target)
        }
        withAnimation(Motion.carousel) {
            tabManager.spacePagePosition = Double(target)
        } completion: {
            // bail if a newer swipe superseded this settle (it carries on the chain)
            guard token == settleToken else { return }
            // a click or shortcut during the settle has already chosen the space
            if tabManager.selectedSpaceID == origin {
                if target != currentIndex {
                    if chainBase != nil {
                        settledSpace = landing.id
                        previousSettledSpace = nil
                    }
                    tabManager.selectSpace(landing)  // model catches up; panel reslots
                } else {
                    tabManager.endContentSwitch()
                }
            }
            chainBase = nil
            isSettling = false
            pendingTarget = nil
        }
    }

    /// the Library unmounts when its strip's latest slide, a slide out, comes to rest;
    /// an open undone before this ran starts no slide, so a strip at rest unmounts here
    private func slideLibrary() {
        guard isLibrarySlidIn != tabManager.isLibraryOpen else {
            if !isLibrarySlidIn, !isLibrarySliding {
                isLibraryMounted = false
                onLibraryCloseRest?()
            }
            return
        }
        isLibrarySliding = true
        withAnimation(Motion.library) { isLibrarySlidIn = tabManager.isLibraryOpen }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            TidyPill()
            DownloadPill()
            AgentPill()
            StoragePill()
            UpdatePill()
            bottomRow
        }
        .modifier(PillMotion())
    }

    private var bottomRow: some View {
        HStack(spacing: 8) {
            if tabManager.kind == .incognito {
                IncognitoBadge()
                Spacer(minLength: 0)
            } else if tabManager.isLibraryOpen {
                HoverIconButton("chevron.backward", size: 14, weight: .semibold, standalone: true) {
                    tabManager.isLibraryOpen = false
                }
                .tooltip("Back to Spaces")
                HoverIconButton("gift", size: 14, weight: .semibold, standalone: true) { Gift.open(in: tabManager) }
                    .tooltip(Gift.title)
                    .accessibilityLabel(Gift.title)
                Spacer(minLength: 0)
            } else {
                LibraryButton {
                    peekTask?.cancel()
                    isPeekVisible = false
                    tabManager.isLibraryOpen = true
                } onHoverChanged: { hovering in
                    setPeek(visible: hovering)
                }

                // spaces fill the middle, between the library and the profile
                SpaceSwitcher()

                ProfileButton()
            }
        }
        .animation(Motion.panel, value: tabManager.isLibraryOpen)
    }
}

/// current space name + icon, aligned to the tab rows. hovering highlights the
/// row and reveals an edit button on the right that opens the space editor
private struct SpaceHeader: View {
    let space: Space
    @Environment(TabManager.self) private var tabManager
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    // suppress hover affordances while a tab is being dragged, so the icon stays
    // put (no chevron swap / pencil) and slides with the row as the layout shifts
    @Environment(SidebarDragState.self) private var drag
    @State private var isHovering = false
    @State private var isEditing = false
    @State private var isRenaming = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool
    @State private var row = RowAnchor.Box()
    @State private var clickMonitor: Any?
    @State private var editHover = false
    @State private var chevronHover = false
    @FocusState private var lineFocus: LineControl?
    @AppStorage(SpaceHeaderStyle.storageKey) private var style = SpaceHeaderStyle.name

    private enum LineControl { case chevron, edit }

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SpaceHeader")
        #endif
        Group {
            switch tabManager.kind == .main ? style : .name {
            case .name: header
            case .line: line
            // a zero-height strip stays as the editor's anchor and the favourites drop landmark
            case .nothing: Color.clear.frame(height: 0)
            }
        }
        // the bottom icons' "Edit Space…" routes here so there's only ever one editor
        .onAppear { takePendingEdit(space) }
        .onChange(of: tabManager.editSpacePending) { takePendingEdit(space) }
        // anchored to the stable row, not the hover-only button, so moving onto
        // the popover doesn't unhover and dismiss it
        .popover(isPresented: $isEditing) {
            SpaceEditor(space: space)
        }
    }

    @ViewBuilder private var header: some View {
        // a drag passing over the header must not trigger hover UI, and an
        // incognito window's space is not one you edit
        let hoverActive = isHovering && !drag.isDragging && tabManager.kind == .main
        let active = hoverActive || isEditing || isRenaming
        HStack(spacing: 8) {
            // hovering swaps the space icon for a chevron that folds the pinned
            // section away; it points down when open, right (−90°) when collapsed
            if hoverActive {
                Button {
                    withAnimation(Motion.pop) { tabManager.setPinnedCollapsed(space, !space.pinnedCollapsed) }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ink.opacity(chevronHover ? 0.95 : 0.7))
                        .rotationEffect(.degrees(space.pinnedCollapsed ? -90 : 0))
                        .frame(width: 16, height: 16)
                        // 22pt highlight centred on the 16pt glyph, so it reads
                        // like the other buttons without shifting the name
                        .background(
                            Capsule()
                                .fill(ink.opacity(chevronHover ? 0.12 : 0))
                                .frame(width: 22, height: 22))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { chevronHover = $0 }
                .animation(Motion.hover, value: chevronHover)
                .tooltip(space.pinnedCollapsed ? "Show pinned tabs" : "Hide pinned tabs")
                .transition(.opacity)
            } else {
                SpaceGlyph(icon: space.icon, size: 13)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(space.appearance.accent)
                    .transition(.opacity)
            }

            if isRenaming {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: metrics.fontSize, weight: .bold))
                    .foregroundStyle(ink)
                    .focused($nameFocused)
                    .onSubmit { commitRename(space) }
                    .onExitCommand { isRenaming = false }  // esc discards
                    .onChange(of: nameFocused) { _, focused in
                        if !focused { commitRename(space) }  // click-away commits
                    }
            } else {
                Text(space.name)
                    .font(.system(size: metrics.fontSize, weight: .bold))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if active, !isRenaming {
                Button {
                    isEditing = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ink.opacity(editHover ? 0.95 : 0.7))
                        .frame(width: 22, height: 22)
                        .background(
                            Capsule()
                                .fill(ink.opacity(editHover ? 0.13 : 0)))
                        .animation(Motion.hover, value: editHover)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { editHover = $0 }
                .tooltip("Edit Space…")
            }
        }
        // reserve the edit button's height so the row doesn't grow on hover
        .frame(height: 22)
        .padding(.leading, metrics.rowLeadingPadding)
        .padding(.trailing, metrics.rowTrailingPadding)
        .padding(.vertical, metrics.headerVPadding)  // 22 + padding = rowHeight, matching a tab row
        .background(
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(ink.opacity(active ? 0.08 : 0))
        )
        .animation(Motion.hover, value: active)
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        // its buttons only appear on hover, so they're offered as actions instead
        .accessibilityElement(children: isRenaming ? .contain : .ignore)
        .accessibilityLabel(space.name)
        .accessibilityValue(space.pinnedCollapsed ? "pinned tabs hidden" : "")
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions {
            if tabManager.kind == .main {
                Button(space.pinnedCollapsed ? "Show Pinned Tabs" : "Hide Pinned Tabs") {
                    withAnimation(Motion.pop) { tabManager.setPinnedCollapsed(space, !space.pinnedCollapsed) }
                }
                Button("Rename Space") { beginRename(space) }
                Button("Edit Space…") { isEditing = true }
            }
        }
        .onHover { isHovering = $0 }
        // tap the row (not the edit button) to rename inline
        .onTapGesture { if !isRenaming, tabManager.kind == .main { beginRename(space) } }
        .background(RowAnchor(box: row))
        // while renaming, any mouse-down outside the row commits (like Return),
        // since macOS won't resign the field's focus on a plain background click
        .onChange(of: isRenaming) { _, renaming in
            renaming ? startClickMonitor(space) : stopClickMonitor()
        }
        .onDisappear { stopClickMonitor() }
    }

    /// the pinned/today rule in the header's place, `pinnedDividerGap` clear of what's above and below;
    /// its controls stay in the accessibility tree and key loop, drawn only on hover or focus
    private var line: some View {
        let shown = (isHovering && !drag.isDragging) || isEditing || lineFocus != nil
        let top = metrics.pinnedDividerGap - metrics.urlToTabsGap
        // the only rule over Today when nothing is pinned, so Tidy sits here, past the pencil
        let tidies = space.pinnedTabs.isEmpty && !SpaceLock.shared.isLocked(space) && space.looseTodayCount >= TabManager.sortOfferCount
        return HStack(alignment: .top, spacing: 0) {
            SectionRule()
                .padding(.horizontal, shown ? Self.lineControlWidth + 4 : 0)
                .padding(.top, top)
                .padding(.bottom, metrics.pinnedDividerGap)
                .overlay(alignment: .top) {
                    HStack(spacing: 0) {
                        lineButton(
                            "chevron.down", rotation: space.pinnedCollapsed ? -90 : 0,
                            label: space.pinnedCollapsed ? "Show Pinned Tabs" : "Hide Pinned Tabs", shown: shown,
                            hover: $chevronHover, focus: .chevron
                        ) {
                            withAnimation(Motion.pop) { tabManager.setPinnedCollapsed(space, !space.pinnedCollapsed) }
                        }
                        Spacer(minLength: 0)
                        lineButton("pencil", label: "Edit Space…", shown: shown, hover: $editHover, focus: .edit) { isEditing = true }
                    }
                    .padding(.horizontal, 4)
                    // centred on the rule
                    .offset(y: top + 0.5 - Self.lineControlHeight / 2)
                }
            if tidies {
                TidyOffer()
                    .padding(.top, top)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(Motion.pop, value: tidies)
        .animation(Motion.hover, value: shown)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(space.name)
        .accessibilityValue(space.pinnedCollapsed ? "pinned tabs hidden" : "")
        .accessibilityAddTraits(.isHeader)
    }

    private static let lineControlWidth: CGFloat = 20
    private static let lineControlHeight: CGFloat = 16

    private func lineButton(
        _ symbol: String, rotation: Double = 0, label: String, shown: Bool, hover: Binding<Bool>, focus: LineControl,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(ink.opacity(hover.wrappedValue ? 0.95 : 0.55))
                .rotationEffect(.degrees(rotation))
                .frame(width: Self.lineControlWidth, height: Self.lineControlHeight)
                .background(Capsule().fill(ink.opacity(hover.wrappedValue ? 0.12 : 0)))
                .opacity(shown ? 1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($lineFocus, equals: focus)
        .onHover { hover.wrappedValue = $0 }
        .animation(Motion.hover, value: hover.wrappedValue)
        .tooltip(label)
        .accessibilityLabel(label)
    }

    private func takePendingEdit(_ space: Space) {
        guard tabManager.editSpacePending == space.id else { return }
        tabManager.editSpacePending = nil
        isEditing = true
    }

    private func startClickMonitor(_ space: Space) {
        stopClickMonitor()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let anchor = row.view, anchor.window === event.window,
                anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
            else {
                commitRename(space)
                return event
            }
            return event  // let the click still do its thing
        }
    }

    private func stopClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func beginRename(_ space: Space) {
        draftName = space.name
        isRenaming = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitRename(_ space: Space) {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != space.name {
            tabManager.updateSpace(space, name: trimmed)
        }
        isRenaming = false
    }
}

/// full-width "+ new tab" row with hover highlight
private struct NewTabRow: View {
    @Environment(TabManager.self) private var tabManager
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    var suppressHover = false
    @State private var isHovering = false

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("NewTabRow")
        #endif
        Button {
            tabManager.openNewTab()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                Text("New Tab")
                    .font(.system(size: metrics.fontSize))
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink.opacity(0.7))
            .padding(.leading, metrics.rowLeadingPadding)
            .padding(.trailing, metrics.rowTrailingPadding)
            .padding(.vertical, metrics.rowVPadding)
            .background(RowHighlight(opacity: isHovering && !suppressHover ? 0.09 : 0))
            .animation(Motion.hover, value: isHovering)
            .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Tidy Tabs at the right end of the rule over Today, once Today's loose tabs pile up; a click files them at once.
/// lays out as the rule's 1pt line, its row-height hit area spilling over both neighbours
private struct TidyOffer: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(SidebarDragState.self) private var drag
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    @State private var isHovering = false

    var body: some View {
        Button {
            tabManager.tidyTabs()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "wind")
                Text("Tidy")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink.opacity(isHovering ? 0.9 : 0.6))
            .padding(.horizontal, metrics.rowTrailingPadding)
            .frame(height: metrics.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover {
            isHovering = $0 && !drag.isDragging
            if isHovering, Addons.canRun(IntelligenceKeys.sortTabs) { Task { await Addons.intelligence?.prewarmSorting() } }
        }
        .animation(Motion.hover, value: isHovering)
        .disabled(tabManager.isTidying)
        .tooltip("Tidy Tabs")
        .accessibilityLabel("Tidy Tabs")
        .frame(height: 1)
    }
}

/// one tab inside a split's merged sidebar row: favicon + title in a rounded
/// pill. the focused pane (the one the url bar drives) is brighter; the others
/// carry a standing light-grey highlight. tapping a pane focuses it
private struct SplitSegmentCell: View {
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    /// no pill background — for an unshown split, where the row carries the
    /// highlight and hairline dividers separate the panes. the cell is purely
    /// visual: the split row owns all gestures (tap / move-whole / lift-one)
    var plain: Bool = false
    /// a pane of the shown split in the list: wears the selected tab's look
    var lit: Bool = false
    /// shown on hover; nil in ghosts, previews and mid-drag
    var control: Control?
    @State private var isHovering = false

    struct Control {
        let isCross: Bool
        let help: String
        let keys: [String]
        let action: () -> Void
    }

    var body: some View {
        let shown = isHovering ? control : nil
        HStack(spacing: 6) {
            favicon
            Text(tab.displayTitle)
                .font(.system(size: metrics.fontSize))
                .lineLimit(1)
                .foregroundStyle(ink)
                .fadesWhenTooLong(tab.displayTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let shown {
                HoverIconButton(boxSize: metrics.closeBoxSize, inRow: true, action: shown.action) {
                    MinusCrossGlyph(isCross: shown.isCross)
                }
                .frame(height: 16)
                .tooltip(shown.help, keys: shown.keys)
            }
        }
        .padding(.leading, 8)
        // the control as far from the title (the stack's spacing) as from the pane's end
        .padding(.trailing, shown == nil ? 8 : 6)
        .frame(height: metrics.rowHeight)
        .background(RowHighlight(opacity: plain ? 0 : 0.12, isSelected: lit && !plain))
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: shown == nil)
    }

    @ViewBuilder
    private var favicon: some View {
        if let icon = tab.favicon {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph))
        } else {
            Image(systemName: tab.glyph)
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.6))
                .frame(width: 16, height: 16)
        }
    }
}

/// single tab row: favicon, title, loading spinner / close-on-hover. internal so
/// the self-test can render a real row
struct TabRow: View {
    @Environment(TabManager.self) private var tabManager
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    let isSelected: Bool
    var dragInProgress = false
    /// the folder the row is filed under, for VoiceOver
    var folder: String?
    /// the live folder holding the row's tab, which marks it while it's new
    var liveFolder: LiveFolder?
    /// upward slide offset applied to a newly mounted `LitPane` after a tab close above it
    var initialSlideY: CGFloat = 0
    /// optional close callback wired by `Sidebar` for animated row removal
    var onClose: ((BrowserTab) -> Void)? = nil
    @State private var isHovering = false
    @State private var iconHovering = false
    @State private var textHovering = false
    @State private var cmdHeld = false
    @State private var flagsMonitor: Any?
    @State private var draftName = ""
    /// the name the field opened with: committing it untouched renames nothing
    @State private var nameAtEdit = ""
    /// renaming inline, in the row itself — click the tab you're already on
    @State private var isEditing = false
    @FocusState private var nameFocused: Bool
    /// the off-pinned favicon square has the keyboard; the row's key handler acts for it
    @FocusState private var squareFocused: Bool
    /// true for two seconds once the dust has settled, so the hint can point
    /// out that the name you were just given is yours to change
    @State private var justRenamed = false
    @State private var hintTask: Task<Void, Never>?

    /// commit an inline rename once, whether it ended by Enter or by clicking
    /// away (both paths fire, and the second must not re-apply a stale draft)
    private func commitInlineRename() {
        guard isEditing else { return }
        isEditing = false
        guard draftName != nameAtEdit else { return }
        // an emptied field means "back to the page's own title" — the policy
        // lives in rename(_:to:) so the menu's dialog behaves the same way
        tabManager.rename(tab, to: draftName)
    }

    /// hover affordances are suppressed while a drag is happening, so other
    /// rows don't light up as the ghost passes over them
    private var showsHover: Bool { isHovering && !dragInProgress }

    /// "Click to rename" shows only just after a rename lands, and only on the
    /// selected tab — on any other row a click selects instead
    private var showsRenameHint: Bool {
        isSelected && !isEditing && justRenamed
    }
    /// a pinned tab sitting somewhere other than its saved page
    private var offPinned: Bool { tab.isOffPinnedURL }
    private var shownTitle: String { tab.badgedTitle }
    /// the page's own count, else a dot on a live folder's new item
    private var badge: AppBadge? {
        tab.unread ?? (liveFolder?.isUnread(tab) == true ? .flag : nil)
    }
    /// staged for a split via ⌘/⇧-click
    private var multiSelected: Bool { tabManager.selection.contains(tab.id) }
    /// the accent of the space this row is drawn for — a neighbour panel in the
    /// carousel is not the current space
    @Environment(\.spaceAccent) private var accent
    private var highlightOpacity: Double {
        if isSelected { return 0.22 }
        if multiSelected { return 0.16 }
        if showsHover { return 0.09 }
        return 0
    }

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("TabRow")
        #endif
        Group {
            if offPinned { splitRow } else { plainRow }
        }
        .contentShape(Rectangle())
        // one element to VoiceOver, not a favicon plus a label plus two hover
        // buttons: the row *is* the control, and its name is the tab's name
        .accessibilityElement(children: .combine)
        .accessibilityLabel(shownTitle)
        .accessibilityValue(accessibilityState)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select() }
        .accessibilityActions { TabRowMenu(row: self, spoken: true) }
        .focusable(interactions: .activate)
        // SwiftUI's key-view cache keeps a removed row's handler, so it holds no page; the copied
        // `FocusState` reads the square's live focus, where `$squareFocused` reads false
        .onKeyPress(keys: [.return, .space]) { [weak tab, manager = tabManager, square = _squareFocused] _ in
            guard let tab else { return .ignored }
            if square.wrappedValue { manager.returnToPinnedURL(tab) } else { Self.select(tab, in: manager) }
            return .handled
        }
        // ⌘-click stages this tab for a split; ⇧-click extends the range; a plain
        // click selects it (and clears any staging)
        .overlay {
            if multiSelected {
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(accent.opacity(0.85), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            if flags.contains(.command) {
                tabManager.toggleSelection(tab)
            } else if flags.contains(.shift) {
                tabManager.extendSelection(to: tab)
            } else if isSelected && !dragInProgress && !isEditing && !tab.isPrivate {
                // clicking the tab you're already on renames it in place —
                // no menu, no dialog. Finder's rename gesture, on a tab
                draftName = tab.displayTitle
                nameAtEdit = draftName
                isEditing = true
            } else {
                select()
            }
        }
        // a tab you've navigated away from is no longer the one you were naming
        .onChange(of: isSelected) { _, selected in
            if !selected { isEditing = false }
        }
        // the off-pinned layout leaves under the pointer, so it never sees the hover end
        .onChange(of: offPinned) { _, off in
            if !off {
                setIconHover(false)
                textHovering = false
            }
        }
        // a name that changed by itself: point out that it's yours to change.
        // keyed off the stored *name*, not the displayed text — a page
        // retitling itself mid-load is not a rename
        .onChange(of: tab.name ?? "") { old, new in
            guard isSelected, !isEditing, !old.isEmpty, old != new else { return }
            hintTask?.cancel()
            hintTask = Task { @MainActor in
                // wait for the dust to settle, then show it for two seconds
                try? await Task.sleep(for: .seconds(RenamingTitle.duration))
                guard !Task.isCancelled else { return }
                justRenamed = true
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                justRenamed = false
            }
        }
        .onDisappear {
            hintTask?.cancel()
            justRenamed = false
        }
        .onHover(perform: Self.hover(tab, in: tabManager, setting: $isHovering))
        .modifier(TabPreviewHover(tab: tab))
        .onDisappear { stopFlagsMonitor() }
        .contextMenu { TabRowMenu(row: self) }
    }

    /// picking a tab is a decision: it also dismisses the command bar
    private func select() { Self.select(tab, in: tabManager) }

    private static func select(_ tab: BrowserTab, in manager: TabManager) {
        manager.clearSelection()
        manager.selectedTabID = tab.id
        manager.isCommandBarVisible = false
    }

    /// SwiftUI's hover responders keep a removed row's handler, so it holds no page. a binding, as a
    /// copied `State` written from it never reaches the row
    private static func hover(_ tab: BrowserTab, in manager: TabManager, setting hovered: Binding<Bool>) -> (Bool) -> Void {
        { [weak tab] hovering in
            hovered.wrappedValue = hovering
            if let tab { manager.hoverRow(tab, hovering) }
        }
    }

    /// the ordinary row: favicon, title and accessory under one full-width highlight
    private var plainRow: some View {
        HStack(spacing: 8) {
            faviconView

            // the name, and — on the tab you're already on — the hint that says
            // what clicking it again does. the hint slides up from under the
            // name exactly as the pinned row's "Back to pinned URL" does
            VStack(alignment: .leading, spacing: 1) {
                titleText
                if showsRenameHint {
                    Text("Click to rename")
                        .font(.caption)
                        .foregroundStyle(ink.opacity(0.3))
                        .lineLimit(1)
                        .transition(Motion.slide(.bottom))
                }
            }
            .animation(Motion.pop, value: showsRenameHint)
            .frame(maxWidth: .infinity, alignment: .leading)
            // hovered, the ✕ sits as far from the title's end as from the row's end (8: the stack's spacing)
            .padding(.trailing, showsHover ? metrics.rowTrailingPadding - 8 : 3)

            accessory(visible: showsHover)
        }
        .padding(.leading, metrics.rowLeadingPadding)
        .padding(.trailing, metrics.rowTrailingPadding)  // frames the ✕ box
        // a fixed height rather than padding around the content: the hint makes
        // the column taller while it's showing, and the row must not grow with
        // it (the same reason the off-pinned row is a fixed height)
        .frame(height: metrics.rowHeight)
        .background(RowHighlight(opacity: highlightOpacity, isSelected: isSelected, initialSlideY: initialSlideY))
        .overlay { if tab.isDevPage { HazardEdge() } }
        // hover, selection and multi-select all land in one number, so one
        // animation covers them; the split row already eases its own
        .animation(Motion.hover, value: highlightOpacity)
    }

    /// an off-pinned row: separate hover highlights for the favicon square and the
    /// text, one continuous highlight once focused. the text's leading inset
    /// mirrors the close button's gap to the row's right edge
    private var splitRow: some View {
        HStack(spacing: 0) {
            faviconView
                .frame(width: metrics.rowHeight, height: metrics.rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        // shows on hover whether or not the tab is focused; when
                        // focused it layers over the full-width highlight, reading
                        // as extra ink on the favicon
                        .fill(ink.opacity(iconHovering && !dragInProgress ? 0.09 : 0)))
                .animation(Motion.hover, value: iconHovering)
                .contentShape(Rectangle())
                .onHover { setIconHover($0) }
                .focusable(interactions: .activate)
                .focused($squareFocused)
                .onTapGesture {
                    // cmd forks the current page into a new normal tab; a plain tap
                    // returns the pinned tab to its anchor
                    if NSEvent.modifierFlags.contains(.command) {
                        tabManager.separateFromPinned(tab)
                    } else {
                        tabManager.returnToPinnedURL(tab)
                    }
                }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    titleText
                    if iconHovering && !dragInProgress {
                        // hint sliding up into the highlight while the favicon is
                        // hovered; cmd swaps it to describe the fork action
                        Text(cmdHeld ? "Separate from pinned tab" : "Back to pinned URL")
                            .font(.caption)
                            .foregroundStyle(ink.opacity(0.3))
                            .lineLimit(1)
                            .transition(Motion.slide(.bottom))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory(visible: textHovering && !dragInProgress)
            }
            .animation(Motion.pop, value: iconHovering)
            .padding(.leading, metrics.rowTrailingPadding)
            .padding(.trailing, metrics.rowTrailingPadding)
            .frame(height: metrics.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .fill(ink.opacity(!isSelected && textHovering && !dragInProgress ? 0.09 : 0))
                    // reaches 3pt over the favicon square for an 8pt inset without
                    // moving the text; hover keeps the un-extended bounds, so the
                    // favicon wins where the two overlap
                    .padding(.leading, -3))
            .animation(Motion.hover, value: textHovering)
            .contentShape(Rectangle())
            .onHover { textHovering = $0 }
        }
        // focused: a single continuous highlight across the whole row, like a
        // normal tab — sits behind the (now transparent) per-zone highlights
        .background(RowHighlight(opacity: isSelected ? 0.22 : 0, isSelected: isSelected, initialSlideY: initialSlideY))
        .animation(Motion.hover, value: isSelected)
        .overlay { if tab.isDevPage { HazardEdge() } }
        // slash centred near the seam (favicon square is rowHeight wide). hovering
        // the favicon always hides it (the hint takes over); a focused tab keeps it
        // even while the text is hovered
        .overlay {
            if !iconHovering && (isSelected || !textHovering) {
                GeometryReader { geo in
                    OffHomeSlash().position(x: metrics.rowHeight - 2, y: geo.size.height / 2)  // 2pt left of the seam
                }
                .allowsHitTesting(false)
            }
        }
    }

    // non-breaking spaces force character-level truncation
    // ("Hello at Du…", not "Hello at…")
    @ViewBuilder
    private var titleText: some View {
        if isEditing {
            // the row's own name becomes the field, so the text neither moves nor
            // restyles; enter or click-away commits, escape discards
            TextField("Name", text: $draftName)
                .textFieldStyle(.plain)
                .font(.system(size: metrics.fontSize))
                .foregroundStyle(ink)
                .focused($nameFocused)
                .onSubmit { commitInlineRename() }
                .onExitCommand { isEditing = false }
                .onChange(of: nameFocused) { _, focused in
                    if !focused { commitInlineRename() }
                }
                .onAppear {
                    nameFocused = true
                    // the whole name arrives selected, so typing replaces it
                    // (SwiftUI won't do this on programmatic focus; the field
                    // editor is the first responder by the next runloop turn)
                    DispatchQueue.main.async {
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                    }
                }
        } else {
            // what you called the tab, else what the model called it, else the
            // page's title; it sparkles when it changes on the same page. no I-beam
            // here: that belongs to the field
            RenamingTitle(
                title: shownTitle,
                // the stored name, not the text on screen: a page retitling
                // itself is not a rename
                renameToken: tab.name ?? "",
                identity: (tab.url ?? tab.pendingURL)?.absoluteString ?? "",
                fontSize: metrics.fontSize,
                ink: ink)
        }
    }

    @ViewBuilder
    private var faviconView: some View {
        if let favicon = tab.favicon {
            Image(nsImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph))
        } else {
            Image(systemName: tab.glyph)
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.6))
                .frame(width: 16, height: 16)
        }
    }

    /// what a sighted user reads off the row's own decoration — pin, sound,
    /// sleep — said out loud instead
    private var accessibilityState: String {
        var parts: [String] = []
        if isSelected { parts.append("selected") }
        if tab.isDevPage { parts.append("Developer Mode") }
        if tab.isPinned { parts.append("pinned") }
        if let folder { parts.append("in folder \(folder)") }
        if tab.isMuted { parts.append("muted") }
        else if tab.isPlayingMediaContent { parts.append("playing audio") }
        if tab.isHibernated { parts.append("asleep") }
        if let badge { parts.append(UnreadBadge.spoken(badge)) }
        if let host = (tab.url ?? tab.pendingURL)?.host() { parts.append(host) }
        return parts.joined(separator: ", ")
    }

    /// track favicon hover, watching the cmd key (so the hint can switch between
    /// "back to pinned URL" and "separate from pinned tab") only while hovering
    private func setIconHover(_ hovering: Bool) {
        iconHovering = hovering
        stopFlagsMonitor()
        guard hovering else { return }
        cmdHeld = NSEvent.modifierFlags.contains(.command)
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            cmdHeld = event.modifierFlags.contains(.command)
            return event
        }
    }

    private func stopFlagsMonitor() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        cmdHeld = false
    }

    private var advancedNote: String {
        tab.profileID.flatMap { AgentBridge.shared.powers[$0] }?.isEmpty == false ? ", with advanced agent tools on" : ""
    }

    @ViewBuilder
    private func accessory(visible: Bool) -> some View {
        HStack(spacing: 2) {
            if AgentDriving.shared.driven.contains(tab.id) {
                AgentMarkFace()
                    .frame(width: 14, height: 14)
                    .frame(height: 16)
                    .tooltip("\(tab.agentName ?? "An agent") is working here" + advancedNote)
                    .transition(Motion.grow(from: 0.4))
            } else if let agent = tab.agentName {
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                    .foregroundStyle(advancedNote.isEmpty ? AnyShapeStyle(ink.opacity(0.6)) : AnyShapeStyle(.warning))
                    .frame(height: 16)
                    .tooltip("Used by \(agent)" + advancedNote)
            }
            if PageWatcher.isWatched(tab) {
                Image(systemName: "eye")
                    .font(.system(size: 10))
                    .foregroundStyle(ink.opacity(0.5))
                    .frame(height: 16)
                    .tooltip("Watching for changes")
            }
            if tab.isCapturing {
                HoverIconButton(
                    tab.usesCamera ? "video.fill" : "mic.fill",
                    boxSize: metrics.closeBoxSize, inRow: true
                ) {
                    tab.stopCapture()
                }
                .frame(height: 16)
                .tooltip(tab.usesCamera
                    ? "Using Your Camera — Click to Stop" : "Using Your Microphone — Click to Stop")
                .transition(.opacity)
            }
            // the speaker rides alongside the ✕ rather than replacing it, so a
            // noisy tab can be muted without losing the close button — and stays
            // put when the row isn't hovered, which is how you *find* the noise
            if showsAudioControl {
                HoverIconButton(
                    tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    boxSize: metrics.closeBoxSize, inRow: true
                ) {
                    tab.toggleMuted()
                }
                .frame(height: 16)
                .tooltip(tab.isMuted ? "Unmute Tab" : "Mute Tab", keys: ["⌘", "⇧", "M"])
                .transition(.opacity)
            }
            // the ✕ takes the badge's place while hovered
            if !visible, let badge {
                UnreadBadge(badge: badge)
                    .frame(height: 16)
                    .transition(.opacity)
            }
            if visible {
                // a pinned tab's one slot: "–" while open closes the page and
                // keeps the pin; once dormant "✕" archives it. never both at once
                let keepsPin = tab.isPinned && tab.pendingURL == nil
                // one button for both, so the – can turn into the ✕ in place
                HoverIconButton(boxSize: metrics.closeBoxSize, inRow: true) {
                    if let onClose { onClose(tab) } else { tabManager.closeRow(tab) }
                } icon: {
                    MinusCrossGlyph(isCross: !keepsPin)
                }
                .frame(height: 16)  // keep the row height stable on hover
                .tooltip(
                    keepsPin ? "Close and Keep Pinned"
                        : tab.closeTitle,
                    keys: tab.isPinned && !keepsPin ? [] : ["⌘", "W"])
            }
        }
        .animation(Motion.hover, value: showsAudioControl)
        .animation(Motion.hover, value: tab.isCapturing)
        .animation(Motion.hover, value: badge)
        // the ✕ takes width from the title as it appears; easing it means the
        // name reflows rather than snapping to a new truncation mid-hover
        .animation(Motion.hover, value: visible)
    }

    /// only while it plays, muted or not; a muted tab's speaker returns the moment it plays again
    private var showsAudioControl: Bool { tab.isPlayingMediaContent }
}

/// a pinned tab's mark beside its favicon while it is off its home: a slim
/// capsule leaning less than a "/" would, in a disabled nav arrow's grey
struct OffHomeSlash: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        Capsule()
            .fill(ink.opacity(0.3))
            .frame(width: 2.5, height: 16)
            .rotationEffect(.degrees(10))
    }
}

/// a tab's or favourite's unread mark: a count in a circle, or a dot for a bare flag
struct UnreadBadge: View {
    @Environment(\.chromeInk) private var ink
    let badge: AppBadge

    var body: some View {
        switch badge {
        case .flag:
            Circle()
                .fill(ink.opacity(0.55))
                .frame(width: 6, height: 6)
        case .count(let count):
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(ink.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 1.5)
                .frame(width: 16, height: 16)
                .background(Circle().fill(ink.opacity(0.13)))
        }
    }

    static func spoken(_ badge: AppBadge) -> String {
        switch badge {
        case .flag: "unread"
        case .count(let count): "\(count) unread"
        }
    }
}

/// the floating ghost for a whole-split drag: every pane as a merged row of
/// segment pills, matching the sidebar block
private struct SplitDragGhost: View {
    let members: [BrowserTab]
    let gap: CGFloat
    let rowSize: CGSize

    var body: some View {
        HStack(spacing: gap) {
            ForEach(members) { tab in
                SplitSegmentCell(tab: tab)
            }
        }
        .frame(width: rowSize.width, height: rowSize.height)
        .opacity(0.6)
    }
}

/// the floating drag ghost, morphing between the zones: over the favourites a
/// centred favicon, over the tabs the favicon at the leading edge with the name
private struct DragGhost: View {
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    let overEssentials: Bool
    let tileSize: CGSize
    let rowSize: CGSize

    private var size: CGSize { overEssentials ? tileSize : rowSize }
    /// leading offset that lines the name up after the favicon in row mode
    private var titleInset: CGFloat { metrics.rowLeadingPadding + 16 + 8 }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(ink.opacity(0.14))

            // the name — leading-aligned after the favicon, faded out on a tile.
            // its fade is shorter than the morph, so it's gone before the favicon slides over its spot
            HStack(spacing: 0) {
                Text(tab.displayTitle)
                    .font(.system(size: metrics.fontSize))
                    .lineLimit(1)
                    .foregroundStyle(ink)
                    .fadesWhenTooLong(tab.displayTitle)
                Spacer(minLength: 0)
            }
            .padding(.leading, titleInset)
            .padding(.trailing, 8)
            .opacity(overEssentials ? 0 : 1)
            .animation(Motion.hover, value: overEssentials)

            // the favicon — slides from the leading edge (row) to centre (tile)
            favicon
                .padding(.leading, overEssentials ? 0 : metrics.rowLeadingPadding)
                .frame(maxWidth: .infinity, alignment: overEssentials ? .center : .leading)
        }
        .frame(width: size.width, height: size.height)
        .opacity(0.6)
        .animation(Motion.morph, value: overEssentials)
    }

    @ViewBuilder
    private var favicon: some View {
        if let f = tab.favicon {
            Image(nsImage: f)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
        } else {
            Image(systemName: tab.glyph)
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.6))
                .frame(width: 16, height: 16)
        }
    }
}

/// the backdrop's blended ink and accent, for chrome over the window backdrop.
/// a modifier of its own because it reads the carousel position: inline, the
/// sidebar's whole body would re-run on every frame of a swipe
private struct BlendedInk: ViewModifier {
    @Environment(TabManager.self) private var tabManager

    func body(content: Content) -> some View {
        content
            .environment(\.chromeInk, tabManager.blendedInk)
            .environment(\.spaceAccent, tabManager.blendedAccent)
    }
}

/// a tab's context menu as entries, shared by the sidebar row and the top strip
struct TabMenu {
    let tab: BrowserTab
    let tabManager: TabManager
    /// renames in place where the host can; otherwise the sidebar's alert asks
    var rename: (() -> Void)?

    /// true when this row is part of a multi-selection worth acting on as one
    private var isMultiSelected: Bool {
        tabManager.selection.count > 1 && tabManager.selection.contains(tab.id)
    }

    /// several selected tabs get the bulk verbs; VoiceOver offers the same entries as actions
    var entries: [MenuEntry] { isMultiSelected ? bulkMenuEntries : singleTabMenuEntries }

    private var bulkMenuEntries: [MenuEntry] {
        let chosen = tabManager.selectedTabs
        let count = chosen.count
        let allPinned = chosen.allSatisfy(\.isPinned)
        let allMuted = chosen.allSatisfy(\.isMuted)
        var entries: [MenuEntry] = [
            MenuEntry(title: "\(count) tabs selected", kind: .header),
            .button("New Folder with \(count) Tabs", "folder.badge.plus") { tabManager.newFolder(with: chosen) },
            .button(allPinned ? "Unpin \(count) Tabs" : "Pin \(count) Tabs", allPinned ? "pin.slash" : "pin") {
                tabManager.setPinnedForSelection(!allPinned)
            },
            .button(
                allMuted ? "Unmute \(count) Tabs" : "Mute \(count) Tabs",
                allMuted ? "speaker.wave.2" : "speaker.slash"
            ) { tabManager.setMutedForSelection(!allMuted) },
            .button("Put \(count) Tabs to Sleep", "moon.zzz") { tabManager.hibernateSelection() },
        ]
        if tabManager.kind == .main, tabManager.spaces.count > 1 {
            entries.append(MenuEntry(
                title: "Move \(count) Tabs to Space", systemImage: "arrow.right.square",
                kind: .submenu(
                    otherSpaces { tabManager.moveSelection(to: $0) }, spokenPrefix: "Move \(count) Tabs to")))
        }
        entries += [.divider] + splitMenuEntries + [.divider]
        entries.append(.button("Close \(count) Tabs", "xmark") { tabManager.closeSelection() })
        return entries
    }

    private var singleTabMenuEntries: [MenuEntry] {
        let isIncognito = tabManager.kind == .incognito
        var entries: [MenuEntry] = []
        if !isIncognito {
            entries.append(.button("Add to Favourites", "star") { tabManager.toggleEssential(tab) })
        }
        entries.append(
            .button(tab.isPinned ? "Unpin Tab" : "Pin Tab", tab.isPinned ? "pin.slash" : "pin") {
                tabManager.togglePin(tab)
            })
        if tab.isOffPinnedURL, let here = tab.url {
            entries.append(.button("Make This the Pinned Page", "pin.circle") { tabManager.rehome(tab, at: here) })
        }
        entries.append(
            .button(tab.isMuted ? "Unmute Tab" : "Mute Tab", tab.isMuted ? "speaker.wave.2" : "speaker.slash") {
                tab.toggleMuted()
            })
        if tab.isCapturing {
            entries.append(.button("Stop Camera and Microphone", "video.slash") { tab.stopCapture() })
        }
        entries += [
            .divider,
            .button("Copy Link", "link") { tab.copyLink() },
            .button("Duplicate Tab", "plus.square.on.square") { tabManager.duplicateTab(tab) },
        ]
        if !isIncognito, tabManager.spaces.count > 1 {
            entries.append(MenuEntry(
                title: "Move to Space", systemImage: "arrow.right.square",
                kind: .submenu(otherSpaces { tabManager.moveTab(tab, toSpace: $0) }, spokenPrefix: "Move to")))
        }
        entries.append(.divider)
        // a name is remembered on disk, so incognito tabs keep the page's own
        if !isIncognito {
            entries.append(.button("Rename Tab…", "pencil") { [rename] in rename?() ?? (tabManager.renamingTab = tab) })
            if tab.name != nil {
                entries.append(.button("Use Page Title", "arrow.uturn.backward") { tabManager.usePageTitle(for: tab) })
            }
        }
        entries += [.divider] + splitMenuEntries + [.divider]
        if tab.isPinned, tab.pendingURL == nil {
            entries.append(.button("Close and Keep Pinned", "minus") { tabManager.requestClose(tab, keepingPin: true) })
        }
        entries.append(.button(tab.closeTitle, "xmark") { tabManager.requestClose(tab) })
        if !tab.isPinned {
            entries += [
                .button(
                    tabManager.tabsOnTop ? "Close Tabs to the Right" : "Close Tabs Below",
                    tabManager.tabsOnTop ? "arrow.right.to.line" : "arrow.down.to.line"
                ) {
                    tabManager.closeTodayTabs(besides: tab, onlyBelow: true)
                },
                .button("Close Other Unpinned Tabs", "xmark.square") {
                    tabManager.closeTodayTabs(besides: tab, onlyBelow: false)
                },
            ]
        }
        return entries
    }

    /// every space but the current one, each moving the tab(s) there
    private func otherSpaces(_ move: @escaping (Space) -> Void) -> [MenuEntry] {
        tabManager.spaces.filter { $0.id != tabManager.selectedSpaceID }.map { space in
            .button(space.name) { move(space) }
        }
    }

    /// split-view actions, contextual to whether this tab is already a pane, a
    /// split is currently shown, or there's a focused tab to split alongside
    private var splitMenuEntries: [MenuEntry] {
        let space = tabManager.currentSpace
        if tabManager.selection.count >= SplitGroup.minPanes, tabManager.selection.contains(tab.id) {
            return [
                .button("Open \(min(tabManager.selection.count, SplitGroup.maxPanes)) Tabs in Split View", "rectangle.split.2x1") {
                    tabManager.createSplitFromSelection()
                }
            ]
        } else if let group = space.splitGroup(containing: tab.id) {
            return [
                .button("Remove from Split", "rectangle.split.2x1.slash") { tabManager.removeFromSplit(tab) },
                .button("Unsplit", "rectangle") { tabManager.dissolveSplit(group) },
            ]
        } else if let group = tabManager.displayedSplitGroup, group.tabIDs.count < SplitGroup.maxPanes {
            return [.button("Add to Split View", "plus.rectangle") { tabManager.addToSplit(group, tab: tab) }]
        } else if let focused = tabManager.selectedTab, focused.id != tab.id,
            !focused.isEssential, space.tabs.contains(where: { $0.id == focused.id })
        {
            return [
                .button("Open in Split View", "rectangle.split.2x1") {
                    tabManager.createSplit([focused, tab], anchor: focused)
                }
            ]
        }
        return []
    }
}

/// a tab row's context menu, or the same entries as accessibility actions. a
/// view of its own so it is handed a value to resolve when asked, instead of the
/// entries being built on every one of the row's body passes
private struct TabRowMenu: View {
    @Environment(TabManager.self) private var tabManager
    let row: TabRow
    var spoken = false

    var body: some View {
        let entries = TabMenu(tab: row.tab, tabManager: tabManager).entries
        if spoken {
            MenuEntryActions(entries: entries)
        } else {
            MenuEntriesView(entries: entries)
        }
    }
}

/// a mutable spot to stash the pointer's last location. deliberately a plain
/// class and not `@Observable`: the point is to be written at pointer rate
/// without invalidating anything that reads it
private final class LastPoint {
    var value: CGPoint?
}

/// covers the row, so a window point is tested in whichever host the row lives in
private struct RowAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    final class Passive: NSView { override func hitTest(_: NSPoint) -> NSView? { nil } }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let view = Passive()
        box.view = view
        return view
    }

    func updateNSView(_: NSView, context: Context) {}
}

private final class SidebarGeometry {
    var rowFramesByKey: [SidebarEntry: SidebarRowFrame] = [:]
    var rowFrames: [SidebarRowFrame] { Array(rowFramesByKey.values) }
    var essentialsFrame: CGRect = .zero
    var tabContentRect: CGRect = .zero
    var spaceHeaderRect: CGRect = .zero
    var newTabBoundaryY: CGFloat?
    var newTabBoundaryToken: UUID?
}

/// O(1) row-frame updater replacing permanent GeometryReader + PreferenceKey reductions
private struct RowFrameReporterView: View {
    let entry: SidebarEntry
    let container: SidebarContainer
    let section: SidebarSection
    let depth: Int
    let isGated: Bool
    let measured: SidebarGeometry
    @State private var token = UUID()

    private struct Metadata: Equatable {
        let container: SidebarContainer
        let section: SidebarSection
        let depth: Int
    }

    var body: some View {
        let meta = Metadata(container: container, section: section, depth: depth)
        if !isGated {
            Color.clear
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(SidebarDragState.contentSpace))
                } action: { rect in
                    measured.rowFramesByKey[entry] = SidebarRowFrame(
                        entry: entry, container: container, section: section,
                        depth: depth, rect: rect, token: token)
                }
                .onChange(of: meta) { _, next in
                    if let existing = measured.rowFramesByKey[entry], existing.token == token {
                        measured.rowFramesByKey[entry] = SidebarRowFrame(
                            entry: entry, container: next.container, section: next.section,
                            depth: next.depth, rect: existing.rect, token: token)
                    }
                }
                .onDisappear {
                    if measured.rowFramesByKey[entry]?.token == token {
                        measured.rowFramesByKey.removeValue(forKey: entry)
                    }
                }
        }
    }
}

private struct BoundaryReporterView: View {
    let measured: SidebarGeometry
    @State private var token = UUID()

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(SidebarDragState.contentSpace)).midY
            } action: { midY in
                measured.newTabBoundaryY = midY
                measured.newTabBoundaryToken = token
            }
            .onDisappear {
                if measured.newTabBoundaryToken == token {
                    measured.newTabBoundaryY = nil
                    measured.newTabBoundaryToken = nil
                }
            }
    }
}

@MainActor
@Observable
private final class RowSelectionFlag {
    var isSelected: Bool
    init(_ isSelected: Bool) { self.isSelected = isSelected }
}

@MainActor
@Observable
private final class SelectedIDCell {
    var value: BrowserTab.ID?
}

@MainActor
private final class TabSelectionBox {
    private var tabFlags: [BrowserTab.ID: RowSelectionFlag] = [:]
    private var splitFlags: [SplitGroup.ID: RowSelectionFlag] = [:]
    private var activeTabID: BrowserTab.ID?
    private var activeSplitID: SplitGroup.ID?
    let foldedSelectedID = SelectedIDCell()

    func tabFlag(for id: BrowserTab.ID) -> RowSelectionFlag {
        if let existing = tabFlags[id] { return existing }
        let created = RowSelectionFlag(activeTabID == id)
        tabFlags[id] = created
        return created
    }

    func splitFlag(for id: SplitGroup.ID) -> RowSelectionFlag {
        if let existing = splitFlags[id] { return existing }
        let created = RowSelectionFlag(activeSplitID == id)
        splitFlags[id] = created
        return created
    }

    func update(selectedID: BrowserTab.ID?) {
        guard activeTabID != selectedID else { return }
        if let old = activeTabID {
            tabFlags[old]?.isSelected = false
        }
        activeTabID = selectedID
        if let new = selectedID {
            tabFlags[new]?.isSelected = true
        }
        if foldedSelectedID.value != selectedID {
            foldedSelectedID.value = selectedID
        }
    }

    var tabFlagCount: Int { tabFlags.count }
    var splitFlagCount: Int { splitFlags.count }

    func update(displayedSplitID: SplitGroup.ID?) {
        guard activeSplitID != displayedSplitID else { return }
        if let old = activeSplitID {
            splitFlags[old]?.isSelected = false
        }
        activeSplitID = displayedSplitID
        if let new = displayedSplitID {
            splitFlags[new]?.isSelected = true
        }
    }

    func prune(liveTabIDs: Set<BrowserTab.ID>, liveSplitIDs: Set<SplitGroup.ID>) {
        if !tabFlags.isEmpty {
            var staleTabs: [BrowserTab.ID]?
            for id in tabFlags.keys where !liveTabIDs.contains(id) {
                if staleTabs == nil { staleTabs = [] }
                staleTabs?.append(id)
            }
            if let staleTabs {
                for id in staleTabs {
                    tabFlags.removeValue(forKey: id)
                }
            }
        }
        if !splitFlags.isEmpty {
            var staleSplits: [SplitGroup.ID]?
            for id in splitFlags.keys where !liveSplitIDs.contains(id) {
                if staleSplits == nil { staleSplits = [] }
                staleSplits?.append(id)
            }
            if let staleSplits {
                for id in staleSplits {
                    splitFlags.removeValue(forKey: id)
                }
            }
        }
    }
}

@MainActor
private final class SpaceSelectionBoxes {
    private var boxes: [Space.ID: TabSelectionBox] = [:]

    func box(for spaceID: Space.ID) -> TabSelectionBox {
        if let existing = boxes[spaceID] { return existing }
        let created = TabSelectionBox()
        boxes[spaceID] = created
        return created
    }

    func prune(liveSpaceIDs: Set<Space.ID>) {
        var stale: [Space.ID]?
        for id in boxes.keys where !liveSpaceIDs.contains(id) {
            if stale == nil { stale = [] }
            stale?.append(id)
        }
        guard let stale else { return }
        for id in stale {
            boxes.removeValue(forKey: id)
        }
    }
}

@MainActor
@Observable
fileprivate final class PanelLiveFlag {
    var isLive: Bool {
        didSet { isLiveSnapshot = isLive }
    }
    /// Untracked mirror read inside closures and close-tracker snapshots without subscribing `tabArea`
    @ObservationIgnored var isLiveSnapshot: Bool

    init(_ isLive: Bool) {
        self.isLive = isLive
        self.isLiveSnapshot = isLive
    }
}

@MainActor
private final class SpaceLiveFlags {
    private var flags: [Space.ID: PanelLiveFlag] = [:]
    private var activeSpaceID: Space.ID?

    func flag(for spaceID: Space.ID, initiallyLive: Bool) -> PanelLiveFlag {
        if let existing = flags[spaceID] { return existing }
        let live = activeSpaceID.map { $0 == spaceID } ?? initiallyLive
        let created = PanelLiveFlag(live)
        flags[spaceID] = created
        return created
    }

    func update(selectedSpaceID: Space.ID) {
        guard activeSpaceID != selectedSpaceID else { return }
        if let old = activeSpaceID, let oldFlag = flags[old], oldFlag.isLive {
            oldFlag.isLive = false
        }
        activeSpaceID = selectedSpaceID
        if let nextFlag = flags[selectedSpaceID], !nextFlag.isLive {
            nextFlag.isLive = true
        }
    }

    func prune(liveSpaceIDs: Set<Space.ID>) {
        var stale: [Space.ID]?
        for id in flags.keys where !liveSpaceIDs.contains(id) {
            if stale == nil { stale = [] }
            stale?.append(id)
        }
        if let activeSpaceID, !liveSpaceIDs.contains(activeSpaceID) {
            self.activeSpaceID = nil
        }
        guard let stale else { return }
        for id in stale {
            flags.removeValue(forKey: id)
        }
    }
}

private struct PanelSpaceHeaderSlot: View {
    let space: Space
    let liveFlag: PanelLiveFlag
    let measured: SidebarGeometry

    var body: some View {
        if liveFlag.isLive {
            SpaceHeader(space: space)
                // track the header's position so a drag pulled up past it can open
                // the (empty) favourites drop zone
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.contentSpace)) } action: { f in
                    measured.spaceHeaderRect = f
                }
        } else {
            ParkedSpaceHeader(space: space)
        }
    }
}

private struct PanelLiveInteractionModifier: ViewModifier {
    let liveFlag: PanelLiveFlag

    func body(content: Content) -> some View {
        let live = liveFlag.isLive
        content
            .allowsHitTesting(live)
            .accessibilityHidden(!live)
    }
}

/// Observes selection changes outside `tabArea` so only the two rows whose boolean flipped re-evaluate
private struct SelectionSyncDriver: View {
    @Environment(TabManager.self) private var tabManager
    let space: Space
    let liveFlag: PanelLiveFlag
    let box: TabSelectionBox

    var body: some View {
        let live = liveFlag.isLive
        let selectedID = live ? tabManager.selectedTabID : tabManager.shownPage(in: space)?.id
        let splitID = live ? tabManager.displayedSplitGroup?.id : nil
        Color.clear
            .onChange(of: selectedID, initial: true) { _, next in
                box.update(selectedID: next)
            }
            .onChange(of: splitID, initial: true) { _, next in
                box.update(displayedSplitID: next)
            }
    }
}

private struct ObservedTabRow: View {
    let flag: RowSelectionFlag
    let tab: BrowserTab
    var dragInProgress = false
    var folder: String? = nil
    var liveFolder: LiveFolder? = nil
    var initialSlideY: CGFloat = 0
    var onClose: ((BrowserTab) -> Void)? = nil

    var body: some View {
        TabRow(
            tab: tab,
            isSelected: flag.isSelected,
            dragInProgress: dragInProgress,
            folder: folder,
            liveFolder: liveFolder,
            initialSlideY: initialSlideY,
            onClose: onClose
        )
    }
}

private struct ObservedFolderRow: View {
    let space: Space
    let selectionBox: TabSelectionBox
    let folder: TabFolder
    let isDropTarget: Bool
    let dragInProgress: Bool
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let selectedID = folder.isExpanded ? nil : selectionBox.foldedSelectedID.value
        FolderRow(
            space: space,
            selectedID: selectedID,
            folder: folder,
            isDropTarget: isDropTarget,
            dragInProgress: dragInProgress,
            onHoverChanged: onHoverChanged
        )
    }
}

private struct ObservedSplitRow<Content: View>: View {
    let flag: RowSelectionFlag
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(flag.isSelected)
    }
}

/// a parked panel's header: the space header's look without its hover, rename
/// or edit machinery
private struct ParkedSpaceHeader: View {
    let space: Space
    private let metrics = SidebarMetrics.standard
    @AppStorage(SpaceHeaderStyle.storageKey) private var style = SpaceHeaderStyle.name

    var body: some View {
        switch style {
        case .name:
            HStack(spacing: 8) {
                SpaceGlyph(icon: space.icon, size: 13)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(space.appearance.accent)
                Text(space.name)
                    .font(.system(size: metrics.fontSize, weight: .bold))
                    .foregroundStyle(space.appearance.chromeInk.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            .padding(.leading, metrics.rowLeadingPadding)
            .padding(.trailing, metrics.rowTrailingPadding)
            .padding(.vertical, metrics.headerVPadding)  // matches SpaceHeader's row
        case .line:
            SectionRule()  // matches SpaceHeader's line at rest
                .padding(.top, metrics.pinnedDividerGap - metrics.urlToTabsGap)
                .padding(.bottom, metrics.pinnedDividerGap)
        case .nothing:
            EmptyView()
        }
    }
}

private struct PanelLiveFlagKey: EnvironmentKey {
    static let defaultValue: PanelLiveFlag? = nil
}

extension EnvironmentValues {
    /// per-space live flag reference (stable across space switches so panel environments never churn)
    fileprivate var panelLiveFlag: PanelLiveFlag? {
        get { self[PanelLiveFlagKey.self] }
        set { self[PanelLiveFlagKey.self] = newValue }
    }
}

/// content that exists only in the live panel, so a parked one feeds nothing
/// into the shared drag geometry
private struct LivePanelOnly<Content: View>: View {
    @Environment(\.panelLiveFlag) private var liveFlag
    @ViewBuilder let content: Content

    var body: some View {
        if liveFlag?.isLive ?? true { content }
    }
}

/// springs the bottom bar's pills in and out. reads the update flow, the shelf and the sort note in a
/// body of its own, so a download's progress never rebuilds the sidebar
private struct PillMotion: ViewModifier {
    @Environment(TabManager.self) private var tabManager

    func body(content: Content) -> some View {
        content
            .animation(Motion.pop, value: tabManager.tidyNote)
            .animation(Motion.pop, value: tabManager.isTidying)
            .animation(Motion.pop, value: Updates.shared.flow.showsPill)
            .animation(Motion.pop, value: StorageNotice.shared.failure)
            .animation(Motion.pop, value: AgentBridge.shared.connectedTitle)
            .animation(Motion.pop, value: DownloadManager.shared.shelf.map(\.id))
    }
}

/// a row as wide as the sidebar's live content edge, smoothly interpolating width on
/// `Motion.library` during Library slides while inheriting parent resize transactions
private struct EdgeRow: ViewModifier {
    let width: CGFloat?
    let out: Bool

    func body(content: Content) -> some View {
        Group {
            if let width {
                content.modifier(AnimatableEdgeWidth(width: width))
            } else {
                content
            }
        }
        .animation(Motion.library, value: out)
    }
}

private struct AnimatableEdgeWidth: ViewModifier, Animatable {
    var width: CGFloat

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(width: max(0, width), alignment: .leading)
    }
}

/// the filmstrip's scroll: the only pager piece that reads the per-frame
/// position, so a swipe re-runs this modifier and not the panels it moves
private struct PagerOffset: ViewModifier {
    @Environment(TabManager.self) private var tabManager
    let pitch: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: -tabManager.spacePagePosition * pitch)
    }
}

/// the filmstrip in its own hosting view, framed so the selected page sits in the clip:
/// a glide or swipe moves only the clip's `sublayerTransform`, so nothing in the strip
/// updates per frame. `contentSpace` is re-declared inside at the sidebar's origin
private struct PagerHost<Content: View>: View {
    let page: Int
    let count: Int
    let width: CGFloat
    let pitch: CGFloat
    /// rides the space carousel's live position; otherwise the strip rests on `page`
    let followsSpaces: Bool
    let content: Content
    /// the page the strip's latest slide has come to rest on, in the render server
    var onRest: ((Int) -> Void)? = nil
    @State private var box = PagerHostBox()
    @Environment(\.layoutDirection) private var direction
    @Environment(TabManager.self) private var tabManager
    @Environment(TooltipState.self) private var tooltip: TooltipState?
    @Environment(SidebarDragState.self) private var drag: SidebarDragState?
    @Environment(RearrangeDragState.self) private var rearrange: RearrangeDragState?

    var body: some View {
        let mirrored = direction == .rightToLeft
        let shift = PagerHostView.hostingX(page: page, width: width, pitch: pitch, count: count, mirrored: mirrored)
        // a copied `EnvironmentValues` never compares equal and would re-run every panel
        let root = content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.layoutDirection, direction)
            .modifier(PagerContentSpace(box: box, shift: shift - RowHighlight.glassBleed))
            .ignoresSafeArea()
            .environment(tabManager)
            .environment(tooltip)
            .environment(ExtensionManager.shared)
            .environment(drag)
            .environment(rearrange)
        PagerHostRepresentable(
            box: box, root: AnyView(root), page: page, count: count, width: width, pitch: pitch, mirrored: mirrored, followsSpaces: followsSpaces,
            onRest: onRest)
            .background {
                if followsSpaces {
                    PagerSlideDriver(box: box, page: page, pitch: pitch, followsSpaces: true)
                } else {
                    PagerSlideDriver(box: box, page: page, pitch: pitch, followsSpaces: false)
                        .animation(Motion.library, value: page)
                }
            }
            .onGeometryChange(for: CGPoint.self) {
                let f = $0.frame(in: .named(SidebarDragState.contentSpace))
                return CGPoint(x: f.minX + RowHighlight.glassBleed, y: f.minY)
            } action: { box.origin = $0 }
    }
}

@Observable private final class PagerHostBox {
    @ObservationIgnored weak var view: PagerHostView?
    /// the clip's inner top-left in the sidebar's `contentSpace`
    var origin = CGPoint.zero
}

/// the hosted root sits `shift` from the clip's inner edge; only this modifier reads the origin
private struct PagerContentSpace: ViewModifier {
    let box: PagerHostBox
    let shift: CGFloat

    func body(content: Content) -> some View {
        let x = box.origin.x + shift
        let y = box.origin.y
        content
            .offset(x: x, y: y)
            .coordinateSpace(.named(SidebarDragState.contentSpace))
            .offset(x: -x, y: -y)
    }
}

private struct PagerHostRepresentable: NSViewRepresentable {
    let box: PagerHostBox
    let root: AnyView
    let page: Int
    let count: Int
    let width: CGFloat
    let pitch: CGFloat
    let mirrored: Bool
    let followsSpaces: Bool
    let onRest: ((Int) -> Void)?

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PagerHostView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeNSView(context: Context) -> PagerHostView {
        let view = PagerHostView()
        box.view = view
        #if ARTEMIS_LAB
            if followsSpaces, Bench.isRequested { Bench.stripShown = { [weak view] in view?.presentedPosition } }
        #endif
        return view
    }

    func updateNSView(_ view: PagerHostView, context: Context) {
        view.onRest = onRest
        view.arrange(
            page: page, count: count, width: width, pitch: pitch, mirrored: mirrored, followsSpaces: followsSpaces)
        view.show(root, page: page)
    }
}

/// the only piece that reads the per-frame position
private struct PagerSlideDriver: View {
    @Environment(TabManager.self) private var tabManager
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let followsSpaces: Bool

    var body: some View {
        let position = followsSpaces ? tabManager.spacePagePosition : Double(page)
        PagerSlideRepresentable(box: box, page: page, pitch: pitch, position: position)
            .modifier(PositionTicker(animatableData: position))
    }
}

private struct PagerSlideRepresentable: NSViewRepresentable {
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let position: Double

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        box.view?.slide(to: position, page: page, pitch: pitch, animation: context.transaction.animation)
    }
}

private final class PagerHostView: NSView {
    let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var count = 1
    private var mirrored = false
    private var followsSpaces = false
    private var page = 0
    private var contentWidth: CGFloat = 0
    private var pitch: CGFloat = 0
    private var shown: Double?
    private var serial = 0
    var onRest: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        addSubview(hosting)
    }

    /// the position the strip shows on screen now, in pages
    fileprivate var presentedPosition: Double? {
        guard pitch > 0, let shown = layer?.presentation()?.sublayerTransform.m41 ?? layer?.sublayerTransform.m41
        else { return nil }
        return Double(page) - Double(shown / ((mirrored ? -1 : 1) * pitch))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var rootPage: Int?
    private var pendingRoot: AnyView?
    private var nextFrame: CADisplayLink?

    /// a page change renders on the next frame, so the slide it starts commits without waiting on the strip
    func show(_ root: AnyView, page: Int, forceLayout: Bool = false) {
        if pendingRoot != nil || rootPage.map({ $0 != page }) == true {
            pendingRoot = root
            rootPage = page
            guard window != nil else {
                applyPending()
                return
            }
            if nextFrame == nil {
                let link = displayLink(target: self, selector: #selector(showPending))
                link.add(to: .main, forMode: .common)
                nextFrame = link
            }
            nextFrame?.isPaused = false
            return
        }
        let isInitialMount = rootPage == nil
        rootPage = page
        hosting.rootView = root
        hosting.needsLayout = true
        // force synchronous layout only on initial mount or page switch; continuous resize
        // updates coalesce into AppKit's single top-down layout pass per vsync
        if isInitialMount || forceLayout {
            hosting.layoutSubtreeIfNeeded()
        }
    }

    private func applyPending() {
        guard let root = pendingRoot else { return }
        pendingRoot = nil
        show(root, page: rootPage ?? 0, forceLayout: followsSpaces)
    }

    @objc private func showPending() {
        nextFrame?.invalidate()
        nextFrame = nil
        applyPending()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        nextFrame?.invalidate()
        nextFrame = nil
        applyPending()
    }

    override func layout() {
        super.layout()
        place()
    }

    /// the hosting view's x in the clip that puts `page` at the clip's inner edge; it is `count` pitches wide
    static func hostingX(page: Int, width: CGFloat, pitch: CGFloat, count: Int, mirrored: Bool) -> CGFloat {
        let bleed = RowHighlight.glassBleed
        let p = CGFloat(page) * pitch
        return mirrored ? bleed + width + p - CGFloat(max(count, 1)) * pitch : bleed - p
    }

    /// `page` and `pitch` seed the rest placement; at rest (`shown == Double(page)`), a resize
    /// updates `width` and `pitch` before `place()` so Space 2+ stays locked to the clip without 1-frame jitter
    func arrange(page: Int, count: Int, width: CGFloat, pitch: CGFloat, mirrored: Bool, followsSpaces: Bool) {
        self.followsSpaces = followsSpaces
        let widthChanged = abs(self.contentWidth - width) > 0.001
        self.contentWidth = width
        if shown == nil {
            shown = Double(page)
            self.page = page
            self.pitch = pitch
        } else if shown == Double(page), self.page == page, self.pitch != pitch {
            self.pitch = pitch
        }
        guard count != self.count || mirrored != self.mirrored || widthChanged else { return place() }
        self.count = count
        self.mirrored = mirrored
        place()
    }

    /// the selected page lands in the clip by frame, so hit-testing at rest needs no transform
    private func place() {
        let width = contentWidth > 0 ? contentWidth : max(bounds.width - 2 * RowHighlight.glassBleed, 0)
        let x = Self.hostingX(page: page, width: width, pitch: pitch, count: count, mirrored: mirrored)
        let frame = CGRect(x: x, y: 0, width: CGFloat(max(count, 1)) * pitch, height: bounds.height)
        if hosting.frame != frame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosting.frame = frame
            CATransaction.commit()
        }
    }

    /// moves the strip to `position` (in pages) on the transaction's curve; each slide is additive in points,
    /// so a page change or retarget mid-flight leaves running slides valid
    func slide(to position: Double, page: Int, pitch: CGFloat, animation: Animation?) {
        guard let layer, shown != position || self.page != page || self.pitch != pitch else { return }
        let sign: CGFloat = mirrored ? -1 : 1
        let gap = shown.map { sign * CGFloat(position - $0) * pitch } ?? 0
        shown = position
        self.page = page
        self.pitch = pitch
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        serial += 1
        let latest = serial
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.serial == latest else { return }
                self.onRest?(page)
            }
        }
        place()
        layer.sublayerTransform = CATransform3DMakeTranslation(sign * CGFloat(Double(page) - position) * pitch, 0, 0)
        if gap != 0 {
            if let animation {
                let curve: CABasicAnimation
                if animation == Motion.carousel {
                    curve = CASpringAnimation(Motion.carouselSpring)
                } else if animation == Motion.library {
                    curve = CASpringAnimation(Motion.librarySpring)
                } else if animation == Motion.panel {
                    curve = CASpringAnimation(Motion.panelSpring)
                } else {
                    curve = CABasicAnimation()
                    curve.duration = UserDefaults.standard.object(forKey: "spaceTransitionDuration") as? Double ?? 0.2
                    curve.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                }
                layer.addSlide("sublayerTransform.translation.x", gap: gap, curve: curve, key: "slide\(serial)")
            } else {
                for key in layer.animationKeys() ?? [] where key.hasPrefix("slide") { layer.removeAnimation(forKey: key) }
            }
        }
        CATransaction.commit()
    }
}

/// keeps a `withAnimation` of the position running its full length, so its completion lands at rest
private struct PositionTicker: ViewModifier, Animatable {
    var animatableData: Double
    func body(content: Content) -> some View { content }
}

/// a pager slot. skips re-evaluation when neither its identity nor sidebar-owned
/// drag/close state changed, still updating through its own body's `@Observable` reads
private struct PanelSlot<Content: View>: View, Equatable {
    let space: Space
    let liveFlag: PanelLiveFlag
    let headerStyle: SpaceHeaderStyle
    let folderTarget: TabFolder.ID?
    let merge: MergePreview?
    let liftedPaneID: BrowserTab.ID?
    let liftSlot: Int?
    let hoveredSplitID: SplitGroup.ID?
    let isAnimatingTabClose: Bool
    let closingShiftedIDs: Set<BrowserTab.ID>
    let closingSlidePitch: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("PanelSlot")
            let _ = Bench.tick("PanelSlot \(space.name)")
        #endif
        content()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.liveFlag === rhs.liveFlag
            && lhs.space === rhs.space
            && lhs.headerStyle == rhs.headerStyle
            && lhs.folderTarget == rhs.folderTarget
            && lhs.merge == rhs.merge
            && lhs.liftedPaneID == rhs.liftedPaneID
            && lhs.liftSlot == rhs.liftSlot
            && lhs.hoveredSplitID == rhs.hoveredSplitID
            && lhs.isAnimatingTabClose == rhs.isAnimatingTabClose
            && lhs.closingShiftedIDs == rhs.closingShiftedIDs
            && lhs.closingSlidePitch == rhs.closingSlidePitch
    }
}

/// the favourites, grown and shrunk with the strip's position wherever it passes between a
/// profile with favourites and one without: in step with a swipe, and with a switch's glide
private struct SwitchingFavourites<Grid: View>: View {
    @Environment(TabManager.self) private var tabManager
    let gap: CGFloat
    let grid: ([BrowserTab]) -> Grid
    /// what was last drawn, kept to shrink away once nothing around the strip has favourites
    @State private var lastDrawn: Profile.ID?

    var body: some View {
        let position = tabManager.backdropPosition
        let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
        let below = favoured(lower), above = favoured(upper)
        let reveal: Double = upper == lower
            ? (below == nil ? 0 : 1)
            : (below == nil ? 0 : Double(upper) - position) + (above == nil ? 0 : position - Double(lower))
        let current = tabManager.essentials.isEmpty ? nil : tabManager.currentProfile
        if let drawn = current ?? below ?? above ?? tabManager.profiles.first(where: { $0.id == lastDrawn }) {
            let live = drawn === current && reveal == 1
            RevealLayout(amount: reveal, gap: gap) {
                grid(drawn.essentials)
                    .scaleEffect(reveal, anchor: .top)
                    .opacity(reveal)
            }
            .allowsHitTesting(live)
            .accessibilityHidden(!live)
            .onChange(of: drawn.id, initial: true) { _, id in lastDrawn = id }
        }
    }

    /// the profile of the strip's slot, when it has favourites to show
    private func favoured(_ slot: Int) -> Profile? {
        let strip = tabManager.stripSpaces
        guard tabManager.kind != .incognito, strip.indices.contains(slot) else { return nil }
        let profile = tabManager.core.profile(of: strip[slot])
        return profile.essentials.isEmpty ? nil : profile
    }
}

/// its content at full width, taking `amount` of the content's height plus `gap`
private struct RevealLayout: Layout {
    var amount: Double
    let gap: CGFloat
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: (size.height + gap) * max(amount, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
    }
}

/// builds its content in its own body, so whatever that content reads
/// invalidates this leaf rather than the view that declared it
private struct Live<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// where an incognito window's profile button would be: it says what the window
/// is, and closing it is the only thing left to do
private struct IncognitoBadge: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "eyeglasses")
                .font(.system(size: 13, weight: .semibold))
            Text("Incognito")
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(ink.opacity(0.7))
        .padding(.leading, 6)
        .frame(height: 28)
        .tooltip("Nothing from this window is saved. Closing it erases its cookies.")
    }
}

// MARK: - Tab Removal Motion & Close-Shift Tracking

/// Zero-overlap height-collapsing removal transition: front-loads opacity so the
/// exiting row fades completely before its height gets thin, collapses both row
/// height and VStack spacing cleanly with zero end pop, and unmounts LitPane via
/// `isRowClosing` on frame 0 so glass never distorts or bleeds.
private struct TabRowRemovalModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let fullHeight: CGFloat
    let spacing: CGFloat
    let isExiting: Bool
    let baseZIndex: Double

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(max(progress, 0), 1)
        let opacity = isExiting ? Double(max(0, (clamped - 0.35) / 0.65)) : 1.0
        let scale: CGFloat = (isExiting && !Motion.reduceMotion) ? (0.98 + 0.02 * clamped) : 1.0
        let targetHeight = fullHeight * clamped
        let bottomGapCompensation = isExiting ? ((clamped - 1) * spacing) : 0
        let clipBleed: CGFloat = isExiting ? 0 : RowHighlight.glassBleed

        content
            .environment(\.isRowClosing, isExiting)
            .scaleEffect(scale, anchor: .center)
            .opacity(opacity)
            .frame(height: isExiting ? targetHeight : nil, alignment: .top)
            .padding(clipBleed)
            .clipped()
            .padding(-clipBleed)
            .padding(.bottom, bottomGapCompensation)
            .allowsHitTesting(!isExiting)
            .zIndex(isExiting ? -10 : baseZIndex)
    }
}

private extension AnyTransition {
    static func tabRowRemoval(
        fullHeight: CGFloat,
        spacing: CGFloat,
        insertion: AnyTransition = .identity,
        baseZIndex: Double = 0
    ) -> AnyTransition {
        .asymmetric(
            insertion: insertion,
            removal: .modifier(
                active: TabRowRemovalModifier(
                    progress: 0,
                    fullHeight: fullHeight,
                    spacing: spacing,
                    isExiting: true,
                    baseZIndex: baseZIndex
                ),
                identity: TabRowRemovalModifier(
                    progress: 1,
                    fullHeight: fullHeight,
                    spacing: spacing,
                    isExiting: false,
                    baseZIndex: baseZIndex
                )
            )
        )
    }
}

/// Tracks per-space row snapshots across renders so every close path (close button,
/// Cmd+W, menu bar, middle-click) animates with `Motion.tabRemove`, gates
/// `RowFrameReporterView`, and feeds upward slide pitches to newly mounted `LitPane`s.
@MainActor
private final class TabCloseTracker {
    struct RowSnapshot: Equatable {
        let id: String
        let tabIDs: [BrowserTab.ID]
        let folderID: TabFolder.ID?
        let height: CGFloat
    }

    struct SpaceSnapshot {
        var pinned: [RowSnapshot] = []
        var today: [RowSnapshot] = []
        var pinnedCollapsed = false
        var expandedFolders: Set<TabFolder.ID> = []
        var pinnedRemoveGen = 0
        var todayRemoveGen = 0
    }

    struct StepResult {
        let pinnedRemoveGen: Int
        let todayRemoveGen: Int

        var totalGen: Int { pinnedRemoveGen + todayRemoveGen }
    }

    private var spaces: [Space.ID: SpaceSnapshot] = [:]
    private(set) var activeSlideByTabID: [BrowserTab.ID: CGFloat] = [:]
    private(set) var activeShiftedIDs: Set<BrowserTab.ID> = []
    private(set) var activeMaxPitch: CGFloat = 0
    private(set) var activeSlideUntil: CFTimeInterval = 0
    private(set) var frameGateUntil: CFTimeInterval = 0

    var isGatingFrames: Bool {
        CACurrentMediaTime() < frameGateUntil
    }

    func activeSlide(for tabID: BrowserTab.ID) -> CGFloat {
        guard CACurrentMediaTime() < activeSlideUntil else { return 0 }
        return activeSlideByTabID[tabID] ?? 0
    }

    func armManualClose(
        shiftedIDs: Set<BrowserTab.ID>,
        pitch: CGFloat,
        slideByTabID: [BrowserTab.ID: CGFloat]
    ) {
        let now = CACurrentMediaTime()
        activeSlideByTabID = slideByTabID
        activeShiftedIDs = shiftedIDs
        activeMaxPitch = pitch
        activeSlideUntil = now + 0.20
        frameGateUntil = now + 0.18
    }

    func clearExpired(force: Bool = false) {
        let now = CACurrentMediaTime()
        if force || now >= activeSlideUntil {
            activeSlideByTabID.removeAll(keepingCapacity: true)
            activeShiftedIDs.removeAll(keepingCapacity: true)
            activeMaxPitch = 0
            activeSlideUntil = 0
        }
        if force || now >= frameGateUntil {
            frameGateUntil = 0
        }
    }

    func prune(liveSpaceIDs: Set<Space.ID>) {
        var stale: [Space.ID]?
        for id in spaces.keys where !liveSpaceIDs.contains(id) {
            if stale == nil { stale = [] }
            stale?.append(id)
        }
        guard let stale else { return }
        for id in stale {
            spaces.removeValue(forKey: id)
        }
    }

    func fastMatch(
        spaceID: Space.ID,
        pinnedRows: [SidebarRow],
        todayRows: [SidebarRow],
        pinnedCollapsed: Bool,
        folders: [TabFolder],
        rowHeight: CGFloat
    ) -> StepResult? {
        guard let prev = spaces[spaceID], prev.pinnedCollapsed == pinnedCollapsed else { return nil }
        var expandedCount = 0
        for folder in folders where folder.isExpanded {
            if !prev.expandedFolders.contains(folder.id) { return nil }
            expandedCount += 1
        }
        guard expandedCount == prev.expandedFolders.count else { return nil }

        func rowsMatch(_ snapshots: [RowSnapshot], _ rows: [SidebarRow]) -> Bool {
            guard snapshots.count == rows.count else { return false }
            for i in rows.indices {
                let snap = snapshots[i]
                let row = rows[i]
                guard snap.id == row.id, snap.height == rowHeight else { return false }
                let rowFolderID: TabFolder.ID? =
                    if case .folder(let folder) = row.kind { folder.id } else { nil }
                guard snap.folderID == rowFolderID else { return false }
                let rowTabs = row.tabs
                guard snap.tabIDs.count == rowTabs.count else { return false }
                for j in rowTabs.indices where snap.tabIDs[j] != rowTabs[j].id {
                    return false
                }
            }
            return true
        }

        guard rowsMatch(prev.pinned, pinnedRows),
              rowsMatch(prev.today, todayRows)
        else { return nil }

        return StepResult(
            pinnedRemoveGen: prev.pinnedRemoveGen,
            todayRemoveGen: prev.todayRemoveGen
        )
    }

    func observe(
        spaceID: Space.ID,
        live: Bool,
        pinned: [RowSnapshot],
        today: [RowSnapshot],
        allSpaceTabIDs: Set<BrowserTab.ID>,
        allSpaceFolderIDs: Set<TabFolder.ID>,
        pinnedCollapsed: Bool,
        expandedFolders: Set<TabFolder.ID>,
        isDragging: Bool,
        tabSpacing: CGFloat
    ) -> StepResult {
        guard var prev = spaces[spaceID] else {
            spaces[spaceID] = SpaceSnapshot(
                pinned: pinned,
                today: today,
                pinnedCollapsed: pinnedCollapsed,
                expandedFolders: expandedFolders
            )
            return StepResult(pinnedRemoveGen: 0, todayRemoveGen: 0)
        }

        if prev.pinned == pinned && prev.today == today {
            prev.pinnedCollapsed = pinnedCollapsed
            prev.expandedFolders = expandedFolders
            spaces[spaceID] = prev
            return StepResult(
                pinnedRemoveGen: prev.pinnedRemoveGen,
                todayRemoveGen: prev.todayRemoveGen
            )
        }

        let folderOrPinToggled = prev.pinnedCollapsed != pinnedCollapsed
            || prev.expandedFolders != expandedFolders

        var didClose = false
        var combinedSlides: [BrowserTab.ID: CGFloat] = [:]
        var maxPitch: CGFloat = 0

        if live && !folderOrPinToggled && !isDragging {
            if let shift = Self.computeCloseShift(
                old: prev.pinned, new: pinned,
                stillInSpaceTabs: allSpaceTabIDs,
                stillInSpaceFolders: allSpaceFolderIDs,
                tabSpacing: tabSpacing
            ) {
                prev.pinnedRemoveGen += 1
                didClose = true
                for (id, dy) in shift.slideByTabID { combinedSlides[id] = dy }
                maxPitch = max(maxPitch, shift.pitch)
            }
            if let shift = Self.computeCloseShift(
                old: prev.today, new: today,
                stillInSpaceTabs: allSpaceTabIDs,
                stillInSpaceFolders: allSpaceFolderIDs,
                tabSpacing: tabSpacing
            ) {
                prev.todayRemoveGen += 1
                didClose = true
                for (id, dy) in shift.slideByTabID { combinedSlides[id] = dy }
                maxPitch = max(maxPitch, shift.pitch)
            }
        }

        prev.pinned = pinned
        prev.today = today
        prev.pinnedCollapsed = pinnedCollapsed
        prev.expandedFolders = expandedFolders
        spaces[spaceID] = prev

        if didClose {
            let now = CACurrentMediaTime()
            activeSlideByTabID = combinedSlides
            activeShiftedIDs = Set(combinedSlides.keys)
            activeMaxPitch = maxPitch
            activeSlideUntil = combinedSlides.isEmpty ? 0 : (now + 0.20)
            frameGateUntil = now + 0.18
        }

        return StepResult(
            pinnedRemoveGen: prev.pinnedRemoveGen,
            todayRemoveGen: prev.todayRemoveGen
        )
    }

    private static func computeCloseShift(
        old: [RowSnapshot],
        new: [RowSnapshot],
        stillInSpaceTabs: Set<BrowserTab.ID>,
        stillInSpaceFolders: Set<TabFolder.ID>,
        tabSpacing: CGFloat
    ) -> (slideByTabID: [BrowserTab.ID: CGFloat], pitch: CGFloat)? {
        guard new.count < old.count else { return nil }
        let newIDs = Set(new.map(\.id))
        var removedHeightAbove: CGFloat = 0
        var removedAnyEntry = false
        var slideByTabID: [BrowserTab.ID: CGFloat] = [:]

        for row in old {
            if !newIDs.contains(row.id) {
                let rowRemoved: Bool
                if let folderID = row.folderID {
                    rowRemoved = !stillInSpaceFolders.contains(folderID)
                } else {
                    rowRemoved = !row.tabIDs.isEmpty && row.tabIDs.allSatisfy { !stillInSpaceTabs.contains($0) }
                }
                if rowRemoved {
                    removedAnyEntry = true
                    removedHeightAbove += row.height + tabSpacing
                }
            } else if removedHeightAbove > 0 {
                for tabID in row.tabIDs {
                    slideByTabID[tabID] = removedHeightAbove
                }
            }
        }

        guard removedAnyEntry else { return nil }
        return (slideByTabID, removedHeightAbove)
    }
}
