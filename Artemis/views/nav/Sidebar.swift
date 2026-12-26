// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import QuartzCore
import SwiftUI

/// a tab row's position within the drag coordinate space
nonisolated private struct SidebarRowFrame: Equatable {
    /// the entry the row draws — a split reports one frame per pane, all naming
    /// their own tab, so the merge math still sees the panes individually
    let entry: SidebarEntry
    /// the folder (or section) the row is a child of, and how deep that sits
    let container: SidebarContainer
    let section: SidebarSection
    let depth: Int
    let rect: CGRect

    var tabID: BrowserTab.ID? {
        if case .tab(let id) = entry { return id }
        return nil
    }

    /// a split's panes share a height, so they go by x
    static func inReadingOrder(_ a: Self, _ b: Self) -> Bool {
        (a.rect.midY, a.rect.minX) < (b.rect.midY, b.rect.minX)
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

#if ARTEMIS_LAB
/// the first window's sidebar drag, its rows in `contentSpace`, and which drop mark it draws; keeps none of them alive
enum DragBackProbe {
    fileprivate static weak var manager: TabManager?
    fileprivate static weak var geometry: SidebarGeometry?
    static weak var drag: SidebarDragState?
    static var rows: [SidebarEntry: CGRect] {
        guard let manager, let geometry else { return [:] }
        return Dictionary(uniqueKeysWithValues: geometry.rows(in: manager.selectedSpaceID).all.map { ($0.entry, $0.rect) })
    }
    /// what each panel, and the live-only leaves in it, last drew themselves as
    static var panels: [Space.ID: Bool] = [:], leaves: [Space.ID: Bool] = [:]
    static func isLive(_ space: Space) -> Bool { manager?.isLive(space) == true }
    static var line = false
    static var lineY: CGFloat = 0
    static var outline = false
}
#endif

/// where a release would land, in `commitDrop`'s order of precedence and without the insertion
/// line's height: a reorder tap marks each change
private enum DropSlot: Equatable {
    case space(UUID), lift(Int), content(SplitDropTarget?), merge(MergePreview), favourite(Int), list(DropResolution?)
}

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
    /// the selected space's ink, for the drop marks; chrome over the backdrop takes `BlendedInk`
    private var ink: Color { tabManager.currentSpace.chromeInk }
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
    @State private var libraryPull = LibraryPull()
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
    @State private var columnsBox = PagerHostBox()
    @State private var stripBox = PagerHostBox()

    @State private var swipe = SwipeRun()
    /// the slot a run of quick swipes is carrying on from
    @State private var chainBase: Int?
    /// what a swipe's marks and travel are measured by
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

    var width: Double = 250
    /// the rig's width as its page-side edge heads, when a render-server mask draws that edge;
    /// the top row and bottom bar glide to it, while the frame stays as wide as the slide reaches
    var edgeWidth: CGFloat?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.width == rhs.width && lhs.edgeWidth == rhs.edgeWidth }

    /// too narrow for the traffic lights beside the toggle and the nav group: they slide out past the window's
    /// edge and the toggle takes their place. with tabs on top there is no toggle to make room for
    private var hidesLights: Bool { width < 240 && !showsToolbar && !tabsOnTop }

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
            // sidebar toggle right of the lights, nav buttons right-aligned
            HStack(spacing: 0) {
                // the traffic lights, laid out here so they move with the
                // sidebar (see TrafficLightMount); they sit 9pt into the mount,
                // so −9 lands the close button at window x=12
                TrafficLightMount()
                    .frame(width: TrafficLightMount.width, height: TrafficLightMount.height)
                    .frame(width: hidesLights ? 0 : TrafficLightMount.width, alignment: .trailing)
                    .opacity(hidesLights ? 0 : 1)
                    .allowsHitTesting(!hidesLights)
                    .padding(.leading, -9)
                if !tabsOnTop {
                    // clears the zoom button by one light gap
                    SidebarToggleButton()
                        .padding(.leading, 9)
                }
                Spacer(minLength: 0)
                if !showsToolbar {
                    NavigationControls(showsForward: width >= 190)
                        .environment(\.layoutDirection, .leftToRight)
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
            .modifier(EdgeRow(width: rowWidth, out: (edgeWidth ?? 0) > width))

            // library and spaces as a two-page strip in its own host, slid in the render server
            // like the space pager. content widths are fixed, so as the sidebar widens to the
            // Library's width the rows never re-truncate
            GeometryReader { geo in
                let lib = libraryContentWidth
                let bleed = RowHighlight.glassBleed
                let page = isLibrarySlidIn ? 0 : 1
                let strip = HStack(alignment: .top, spacing: Self.libraryGutter) {
                    Group {
                        if isLibraryMounted { LibrarySidebar().modifier(SpaceInk()) } else { Color.clear }
                    }
                    .frame(width: lib)
                    spaceContent
                        .frame(width: baseContentWidth)
                }
                .frame(height: geo.size.height, alignment: .topLeading)
                // a pressed glass control on the Library's first row swells past its frame
                .padding(.top, bleed)
                .modifier(InkAroundPagers())
                PagerHost(
                    box: columnsBox, page: page, count: 2, width: geo.size.width, pitch: lib + Self.libraryGutter, followsSpaces: false, content: strip,
                    pull: libraryPull
                ) {
                    isLibrarySliding = false
                    if $0 == 1, !tabManager.isLibraryOpen, libraryPull.position == nil { isLibraryMounted = false }
                }
                .frame(width: geo.size.width + 2 * bleed, height: geo.size.height + bleed)
                .padding(.horizontal, -bleed)
                .padding(.top, -bleed)
            }
            .onChange(of: tabManager.isLibraryOpen, initial: true) { _, open in
                if open { isLibraryMounted = true }
                DispatchQueue.main.async(execute: slideLibrary)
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
            .modifier(EdgeRow(width: rowWidth, out: (edgeWidth ?? 0) > width))
        }
        // one coordinate space over favourites, tabs and the space icons: every
        // drag frame is reported into it, and the ghost and insertion line draw in it.
        // its frames are physical, so whatever draws by them is laid out left to right
        .coordinateSpace(.named(Self.contentSpace))
        .overlay {
            GutterScroller(
                scroll: scroll, gutter: trailingInset + Self.rimContribution(rim: edgeInset, collapsed: isSidebarCollapsed),
                onLeft: layoutDirection == .rightToLeft)
            .modifier(SpaceInk())
            .environment(\.layoutDirection, .leftToRight)
        }
        // what follows the cursor lives in a leaf of its own, so a drag re-runs
        // it rather than this whole body on every move
        .overlay {
            Live {
                ZStack { dragOverlay }
                    .modifier(SpaceInk())
                    .onChange(of: dropSlot) { old, new in if old != nil, new != nil { Haptics.reorder() } }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .onAppear {
            #if ARTEMIS_LAB
            if DragBackProbe.manager == nil || DragBackProbe.manager === tabManager {
                (DragBackProbe.manager, DragBackProbe.geometry, DragBackProbe.drag) = (tabManager, measured, drag)
            }
            #endif
            drag.manager = tabManager
            // each step re-posts the pointer, so the drop line follows the rows scrolling under it
            drag.onMove = { [weak scroll, weak drag] point in
                scroll?.follow(point) { if let drag { drag.location = drag.location } }
            }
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
        .modifier(InkAroundPagers())
        .padding(.leading, Self.contentInset)
        .padding(.trailing, trailingInset)
        .padding(.top, BrowserToolbar.top)
        .padding(.bottom, 10)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        drag.sidebarFrame = proxy.frame(in: .global)
                    }
                    .onChange(of: proxy.frame(in: .global)) { _, f in
                        drag.sidebarFrame = f
                    }
            }
        }
        // two-finger horizontal swipe anywhere on the sidebar drags the next
        // space's tabs in gradually, then snaps on release
        .background {
            SpaceSwipeDetector(
                onChanged: { handleSwipeChanged($0) },
                onEnded: { handleSwipeEnded($0, velocity: $1) })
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
                let row = rowFrames[.folder(folder.id)]
            {
                // the row is in the shared drag space; the panel is clamped to this overlay
                let origin = proxy.frame(in: .named(Self.contentSpace)).origin
                let height = min(FolderPeek.maxHeight, proxy.size.height)
                FolderPeek(folder: folder) { dismissFolderPeek() }
                    .modifier(SpaceInk())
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

    @AppStorage(Space.foldKeepsAwakeKey) private var foldKeepsAwake = false

    /// the panel that takes the pointer: the current space's, or through a swipe its origin's.
    /// read in leaves and handlers only, so a space switch rebuilds no list
    private func isLive(_ space: Space) -> Bool { tabManager.isLive(space) }

    /// the full tab area: pinned section, divider, New Tab, today section. a
    /// neighbour's panel is the same view, so it becomes live without a rebuild;
    /// only the live one reports frames and pointer to the shared state
    private func tabArea(_ space: Space) -> some View {
        let tidies = tabManager.kind == .main && space.looseTodayCount >= TabManager.sortOfferCount
        return ScrollView {
            VStack(spacing: metrics.tabSpacing) {
                if !space.pinnedCollapsed || foldKeepsAwake {
                    ForEach(space.shownPinnedRows(keepingAwake: foldKeepsAwake)) { row in
                        liveRow(row, in: space)
                            .zIndex(-Double(row.depth))
                            .transition(row.depth > 0 ? .folderUnfurl : .closedRow)
                    }
                }

                // with no pinned tabs the rule is there only to carry Tidy, which a Line header carries instead
                if !space.pinnedTabs.isEmpty || headerStyle != .line && (tidies || heldRule == space.id && isLive(space)) {
                    HStack(spacing: 0) {
                        SectionRule()
                            // the only mark between pinned and unpinned tabs, so VoiceOver hears it as a heading
                            .accessibilityElement()
                            .accessibilityLabel("Unpinned")
                            .accessibilityAddTraits(.isHeader)
                        Live {
                            if tidies, isLive(space) {
                                TidyOffer().transition(.opacity.combined(with: .scale(scale: 0.8)))
                            }
                        }
                    }
                    .animation(Motion.pop, value: tidies)
                    // equal breathing room on both sides of the divider,
                    // independent of the uniform tab-to-tab spacing
                    .padding(.vertical, metrics.pinnedDividerGap - metrics.tabSpacing)
                    // above both neighbours, which Tidy's hit area overlaps
                    .zIndex(1)
                }

                NewTabRow(suppressHover: tabManager.drag(in: space) != nil)
                    .background(boundaryReader(space))

                ForEach(space.rows(in: .today)) { row in
                    liveRow(row, in: space)
                        .zIndex(-Double(row.depth))
                        .transition(row.depth > 0 ? .folderUnfurl : .closedRow)
                }
            }
            .animation(Motion.tabClose, value: space.closes)
            .background {
                LivePanelOnly(space: space) { ScrollViewProbe(scroll: scroll) }
            }
        }
        .onHover { inside in
            guard isLive(space) else { return }
            pointerInTabs = inside
            if !inside { heldRule = nil }
        }
        .onChange(of: tidies) { _, due in
            if isLive(space), !due { heldRule = pointerInTabs ? space.id : nil }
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
            if isLive(space), case .active(let point) = phase { menuPoint.value = point }
        }
        .contextMenu { sidebarMenu(space) }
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
            let row = rowFrames.all.first { $0.rect.insetBy(dx: 0, dy: $0.rect.height / 4).contains(point) }
            if case .tab(let id) = row?.entry, let tab = tabManager.currentSpace.tabs.first(where: { $0.id == id }) {
                if tabManager.dropLink(url, onRowOf: tab) { return true }
                if tab.easelID != nil, EaselPages.dropsFromIncognito { return false }
            }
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
            LivePanelOnly(space: space) {
                PanelFrame {
                    measured.tabContentRect = $0
                    scroll.track = $0
                }
            }
        }
        // a hairline under the header, fading in once tabs scroll beneath it; a line header is one already
        .overlay(alignment: .top) {
            SectionRule()
                .opacity(scrolledSpaces.contains(space.id) && !(headerStyle == .line && tabManager.kind == .main) ? 1 : 0)
        }
    }

    /// right-clicking the sidebar where no row is: the other way a folder is
    /// made. it appears exactly where the click landed, pinned section included,
    /// resolved the same way a drop at that point would be
    @ViewBuilder
    private func sidebarMenu(_ space: Space) -> some View {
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
            MenuEntriesView(entries: Self.headerMenuEntries(space, in: tabManager))
        }
    }

    /// the space header's own actions, on the sidebar's menu in every header style
    static func headerMenuEntries(_ space: Space, in tabManager: TabManager) -> [MenuEntry] {
        var entries: [MenuEntry] = [.button("Edit Space…", "pencil") { tabManager.editSpacePending = space.id }]
        if !space.pinnedTabs.isEmpty {
            entries.append(
                .button(
                    space.foldLabel(keepingAwake: UserDefaults.standard.bool(forKey: Space.foldKeepsAwakeKey)),
                    space.pinnedCollapsed ? "pin" : "pin.slash"
                ) {
                    withAnimation(Motion.pop) { tabManager.setPinnedCollapsed(space, !space.pinnedCollapsed) }
                })
        }
        // only the tab count: the menu is built with the body, and reading every tab's address would redraw it on each load
        if space.todayTabs.count > 1 {
            entries.append(.button("Tidy Tabs", Broom.name) { tabManager.tidyTabs() })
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

    private func draggableRow(_ tab: BrowserTab, in row: SidebarRow, space: Space) -> some View {
        let folder: TabFolder? = if case .folder(let id) = row.container { space.folder(id) } else { nil }
        return Marking(space: space) { marked in
            TabRow(
                tab: tab, isSelected: tab.id == marked(),
                dragInProgress: tabManager.drag(in: space) != nil, folder: folder?.name, liveFolder: folder?.live,
                spaceProfile: space.profileID
            )
            .equatable()
        }
        // source slot stays in place, dimmed, while it's being dragged
        .opacity(tabManager.drag(in: space)?.tab == tab.id ? 0.6 : 1)
        .background { rowFrameReporter(.tab(tab.id), in: row, of: space) }
        .padding(.leading, indent(row.depth))
        .gesture(dragGesture(tab))
    }

    /// the row frames of the space a drop lands in, by entry
    private var rowFrames: ReportedFrames<SidebarEntry, SidebarRowFrame> {
        measured.rows(in: tabManager.selectedSpaceID)
    }

    private func rowFrameReporter(_ entry: SidebarEntry, in row: SidebarRow, of space: Space) -> some View {
        ReporterSwitch {
            FrameReporter(key: entry, frames: measured.rows(in: space.id)) {
                [container = row.container, section = row.section, depth = row.depth] rect in
                SidebarRowFrame(entry: entry, container: container, section: section, depth: depth, rect: rect)
            }
        }
    }

    /// a live tab-list entry: a folder header, a draggable row, a split's merged
    /// segment row, or — while a dragged tab dwells over a single tab — the merge
    /// preview (the tab shrunk to one half, a grey drop highlight on the other)
    @ViewBuilder
    private func liveRow(_ row: SidebarRow, in space: Space) -> some View {
        switch row.kind {
        case .folder(let folder):
            Marking(space: space) { marked in
                FolderRow(
                    space: space, selectedID: folder.isExpanded ? nil : marked(), folder: folder,
                    isDropTarget: folderTarget == folder.id, dragInProgress: tabManager.drag(in: space) != nil,
                    onHoverChanged: { setFolderPeek(folder, visible: $0) })
            }
                .opacity(tabManager.drag(in: space)?.folder == folder.id ? 0.6 : 1)
                .background { rowFrameReporter(.folder(folder.id), in: row, of: space) }
                .padding(.leading, indent(row.depth))
                .gesture(folderDragGesture(folder))
        case .tab(let tab):
            if let merge, merge.targetID == tab.id,
                tabManager.currentSpace.splitGroup(containing: tab.id) == nil
            {
                mergePreviewRow(tab, in: row, of: space, side: merge.side)
            } else {
                draggableRow(tab, in: row, space: space)
            }
        case .group(let group, let members):
            // the grey gap is a merge (another tab coming in) or a lift (a pane of
            // this split). one stable liveSplitRow call either way: branching the
            // view shape here would tear out the row's in-flight drag gesture
            let liftedHere = liftedPaneID.flatMap { group.contains($0) ? $0 : nil }
            let gap = liftedHere != nil
                ? liftSlot
                : merge.flatMap { group.contains($0.targetID) ? $0.insertIndex : nil }
            Live { liveSplitRow(group: group, members: members, insertIndex: gap, in: row, of: space) }
        }
    }

    /// a split as one row: panes as pills while shown or previewing a drop, else
    /// flush with hairline dividers. a quick drag moves the whole split, a
    /// press-and-hold lifts one pane out, a click re-opens it
    private func liveSplitRow(
        group: SplitGroup, members allMembers: [BrowserTab], insertIndex: Int?, in row: SidebarRow, of space: Space
    ) -> some View {
        // a lifted pane leaves the row (it floats as the ghost); the segments
        // still slide, their identities being tab ids
        let members = allMembers.filter { $0.id != liftedPaneID }
        let isShown = tabManager.shownSplit(in: space)?.id == group.id
        let pills = isShown || insertIndex != nil
        let dragged = tabManager.drag(in: space)
        let groupDragging = dragged?.group == group.id
        let control = splitControl(group, members: allMembers)
        let gap: CGFloat = pills ? Self.splitSegmentGap : 0
        return HStack(spacing: gap) {
            ForEach(Array(members.enumerated()), id: \.element.id) { i, tab in
                if insertIndex == i { greyPlaceholder }
                splitSegment(tab, pill: pills, control: control(tab), in: row, of: space)
                if !pills, i < members.count - 1 {
                    Rectangle().fill(space.chromeInk.opacity(0.18)).frame(width: 1, height: 16)
                }
            }
            if insertIndex == members.count { greyPlaceholder }
        }
        .frame(height: metrics.rowHeight)
        .modifier(SplitRowHover(lights: !pills && dragged == nil, ink: space.chromeInk, indent: indent(row.depth)))
        .opacity(groupDragging ? 0.6 : 1)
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
    }

    /// one pane of a split row. the row owns the gestures, so a lifted pane can
    /// leave the layout without cancelling the row's in-flight drag
    private func splitSegment(
        _ tab: BrowserTab, pill: Bool, control: SplitSegmentCell.Control?, in row: SidebarRow, of space: Space
    ) -> some View {
        SplitSegmentCell(tab: tab, plain: !pill, lit: pill, control: tabManager.drag(in: space) == nil ? control : nil)
            .background { rowFrameReporter(.tab(tab.id), in: row, of: space) }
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
                rowFrames[.tab(member.id)]?.rect.contains(value.startLocation) ?? false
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
                let memberRects = members.compactMap { m in rowFrames[.tab(m.id)]?.rect }
                liftAnchorRect = unionRect(memberRects) ?? .zero
                liftSlot = members.firstIndex { $0.id == paneID }
                let paneRect = rowFrames[.tab(paneID)]?.rect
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
                let rowRect = unionRect(members.compactMap { m in rowFrames[.tab(m.id)]?.rect })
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
    private func mergePreviewRow(
        _ tab: BrowserTab, in row: SidebarRow, of space: Space, side: HorizontalSide
    ) -> some View {
        HStack(spacing: Self.splitSegmentGap) {
            if side == .left { greyPlaceholder }
            SplitSegmentCell(tab: tab)
            if side == .right { greyPlaceholder }
        }
        .background { rowFrameReporter(.tab(tab.id), in: row, of: space) }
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
        let hits = rowFrames.all.filter {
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
            let rects = group.tabIDs.compactMap { id in rowFrames[.tab(id)]?.rect }
            guard group.tabIDs.count < SplitGroup.maxPanes, let rect = unionRect(rects) else {
                resetMerge()
                return
            }
            mergeAnchorRect = rect
            merge = MergePreview(
                targetID: targetID, side: .left,
                insertIndex: slotIndex(drag.location.x, in: rect, slots: group.tabIDs.count + 1))
        } else {
            guard let rect = rowFrames[.tab(targetID)]?.rect else { return }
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

    private func boundaryReader(_ space: Space) -> some View {
        ReporterSwitch { FrameReporter(key: space.id, frames: measured.boundaries) { $0.midY } }
    }

    private func dragGesture(_ tab: BrowserTab) -> some Gesture {
        // instant drag; a small threshold keeps plain clicks selecting.
        // on macOS, scrolling is wheel/trackpad — no conflict with click-drag
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.contentSpace))
            .onChanged { value in
                if drag.tab == nil {
                    let origin = rowFrames[.tab(tab.id)]?.rect.origin ?? value.startLocation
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
                        rowFrames[.folder(folder.id)]?.rect.origin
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
            minTileWidth: metrics.essentialTileMin,
            inFours: UserDefaults.standard.bool(forKey: EssentialsGridMath.inFoursKey))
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

    private var dropSlot: DropSlot? {
        guard drag.isDragging else { return nil }
        if let space = drag.spaceDropTarget { return .space(space) }
        if let liftSlot { return .lift(liftSlot) }
        if drag.isOverContent { return .content(rearrange.target) }
        if let merge { return .merge(merge) }
        if essentialZoneActive { return .favourite(essentialDropIndex) }
        guard case .list(let container, let index, _, let depth) = dropTarget else { return .list(dropTarget) }
        return .list(.list(container: container, index: index, lineY: 0, depth: depth))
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
                if let rect = dropBackRect {
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .strokeBorder(ink.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        #if ARTEMIS_LAB
                        .onAppear { DragBackProbe.outline = true }
                        .onDisappear { DragBackProbe.outline = false }
                        #endif
                } else {
                    let inset = indent(depth)
                    Capsule()
                        .fill(ink.opacity(0.85))
                        .frame(width: max(measured.tabContentRect.width - inset - 8, 0), height: 3)
                        .position(x: measured.tabContentRect.midX + inset / 2, y: lineY)
                        #if ARTEMIS_LAB
                        .onAppear { DragBackProbe.line = true; DragBackProbe.lineY = lineY }
                        .onChange(of: lineY) { _, y in DragBackProbe.lineY = y }
                        .onDisappear { DragBackProbe.line = false }
                        #endif
                }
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
        if isDroppingBack {
            withAnimation(Motion.pop) { drag.clear() }
            resetMerge()
            resetLift()
            if revealEmptyEssentials { withAnimation(Motion.pop) { revealEmptyEssentials = false } }
            return
        }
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

    /// the list drop would leave what is dragged where it is: same container, same slot among the rest.
    /// a split pane dragged alone leaves its split, so it never drops back
    private var isDroppingBack: Bool {
        guard merge == nil, liftSlot == nil, !essentialZoneActive, !drag.isOverContent,
            case .list(let container, let index, _, _) = dropTarget
        else { return false }
        let space = tabManager.currentSpace
        if drag.group == nil, let tab = drag.tab, space.splitGroup(containing: tab.id) != nil { return false }
        let excluded = draggedEntries
        let entries = space.entries(in: container)
        guard let at = entries.firstIndex(where: { excluded.contains($0) }) else { return false }
        return entries[..<at].filter { !excluded.contains($0) }.count == index
    }

    /// the faded row a drop back outlines: a folder's header, a split's panes, or the tab
    private var dropBackRect: CGRect? {
        guard isDroppingBack else { return nil }
        let faded: Set<SidebarEntry> = drag.folder.map { Set([SidebarEntry.folder($0.id)]) } ?? draggedEntries
        return unionRect(faded.compactMap { rowFrames[$0]?.rect })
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
        guard let boundary = measured.boundaries[tabManager.selectedSpaceID] else { return nil }
        let space = tabManager.currentSpace
        let section: SidebarSection = point.y < boundary ? .pinned : .today
        let rows =
            rowFrames.all
            .filter { $0.section == section && !excluded.contains($0.entry) }
            .sorted(by: SidebarRowFrame.inReadingOrder)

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
        // what is dragged may still sit between the two rows: a move deeper lands above it, a move out below it
        var (lineAbove, lineBelow) = (above, below)
        let carried = rowFrames.all.filter {
            $0.section == section && excluded.contains($0.entry)
                && $0.rect.midY > (above?.rect.midY ?? -.infinity) && $0.rect.midY < (below?.rect.midY ?? .infinity)
        }.sorted(by: SidebarRowFrame.inReadingOrder)
        if let first = carried.first, let last = carried.last, let from = space.parent(of: first.entry) {
            if space.depth(of: chosen) > space.depth(of: from) { lineBelow = first } else { lineAbove = last }
        }
        return .list(
            container: chosen, index: index,
            lineY: lineY(above: lineAbove, below: lineBelow, in: section, boundary: boundary),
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
        Self.contentWidth(sidebarWidth: width, rim: edgeInset, collapsed: isSidebarCollapsed)
    }

    /// static so the suite can check the content fits between the margins
    static func contentWidth(sidebarWidth: Double, rim: Double, collapsed: Bool) -> CGFloat {
        CGFloat(sidebarWidth) - contentInset - trailingInset(rim: rim, collapsed: collapsed)
    }
    /// fixed, so the list doesn't reflow while the sidebar animates to the Library's width
    private var libraryContentWidth: CGFloat {
        Self.contentWidth(sidebarWidth: LibrarySidebar.width(over: width), rim: edgeInset, collapsed: isSidebarCollapsed)
    }

    /// the normal sidebar contents — url field and the space carousel — i.e.
    /// everything shown when the library is closed. lives beside the library
    /// panel so the pair can slide between the two
    private var spaceContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !showsToolbar {
                UrlField()
                    .modifier(BlendedInk())
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.bottom, metrics.urlToTabsGap)
            }
            spacePager
        }
    }

    /// a space's favourites, its profile's, at the top of its column. with none yet, the live
    /// column's drop zone opens only once a dragged tab is pulled up past the space header
    private func favourites(_ space: Space) -> some View {
        Live {
            let tabs = tabManager.kind == .incognito ? [] : tabManager.core.profile(of: space).essentials
            if !tabs.isEmpty || revealEmptyEssentials && tabManager.drag(in: space) != nil && isLive(space) {
                favouritesGrid(tabs, of: space).padding(.bottom, metrics.urlToTabsGap)
            }
        }
    }

    /// asks which panel is live only during a drag, so a space switch re-runs no grid
    private func favouritesGrid(_ tabs: [BrowserTab], of space: Space) -> some View {
        let dragged = tabManager.drag(in: space) != nil && isLive(space)
        return EssentialsGrid(
            tabs: tabs, shown: tabManager.essential(in: space)?.id,
            previewIndex: dragged && essentialZoneActive ? essentialDropIndex : nil,
            hiddenID: dragged && drag.fromEssentials ? drag.tab?.id : nil,
            dragActive: dragged)
            .modifier(SpaceInk(space: space))
            .environment(\.layoutDirection, .leftToRight)
            .background {
                LivePanelOnly(space: space) { PanelFrame { measured.essentialsFrame = $0 } }
            }
    }

    private var currentIndex: Int {
        tabManager.stripSpaces.firstIndex { $0.id == tabManager.selectedSpaceID } ?? 0
    }

    /// a swipe's quarter-page marks stay measured from the space it started from
    private var swipeBase: Int {
        tabManager.swipeOrigin.flatMap { id in tabManager.stripSpaces.firstIndex { $0.id == id } } ?? chainBase ?? currentIndex
    }

    /// a space's column: favourites, header and tab list, sliding as one. The current space's
    /// is live (drag to reorder, selection, rename, edit); a neighbour's is the same column,
    /// parked, so switching only changes which one is interactive
    private func panel(_ space: Space) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            favourites(space)
            VStack(alignment: .leading, spacing: metrics.headerToTabsGap) {
                LivePanelOnly(space: space) {
                    SpaceHeader(space: space)
                        // track the header's position so a drag pulled up past it can open
                        // the (empty) favourites drop zone
                        .background { PanelFrame { measured.spaceHeaderRect = $0 } }
                } parked: {
                    ParkedSpaceHeader(space: space)
                }
                if SpaceLock.shared.isLocked(space) {
                    LockedTabsNote(space: space)
                } else {
                    tabArea(space)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(PanelLiveness(space: space))
        .modifier(PagerContentSpace(box: stripBox, shift: 0, name: SidebarDragState.panelSpace))
        .environment(\.layoutDirection, .leftToRight)
    }

    /// what `panel` reads from the sidebar's own state: SwiftUI hands a skipped panel the values it was last built
    /// with, so a new read of a `@State` or `@AppStorage` in there belongs here too. a drag's marks
    /// are for the live panel, where it began, and the current one, where it drops
    private func panelInputs(_ space: Space) -> PanelInputs {
        let live = isLive(space), marks = live || tabManager.isCurrent(space)
        return PanelInputs(
            headerStyle: headerStyle, foldKeepsAwake: foldKeepsAwake, isScrolled: scrolledSpaces.contains(space.id),
            holdsRule: heldRule == space.id, revealsFavourites: live && revealEmptyEssentials,
            folderTarget: marks ? folderTarget : nil, merge: marks ? merge : nil,
            liftedPaneID: marks ? liftedPaneID : nil, liftSlot: marks ? liftSlot : nil)
    }

    /// space switching as a filmstrip: every built space side by side, scrolled
    /// to the selected one. only the current space's panel is live, or through a swipe its origin's
    private var spacePager: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let pitch = w + Self.spaceGutter
            let built = builtSlots
            let slots = tabManager.stripSpaces.enumerated().filter {
                !PerfFlags.windowsFilmstripPanels || built.contains($0.offset)
            }
            let strip = ZStack(alignment: .topLeading) {
                ForEach(slots, id: \.element.id) { i, space in
                    PanelSlot(space: space, inputs: panelInputs(space)) { panel(space) }
                        .equatable()
                        .frame(width: w)
                        .offset(x: CGFloat(i) * pitch)
                        .onAppear { [id = space.id] in tabManager.builtPanels.insert(id) }
                        .onDisappear { [id = space.id] in tabManager.builtPanels.remove(id) }
                }
            }
            Group {
                if PerfFlags.hostsPanelsApart {
                    let pages = tabManager.stripSpaces.map {
                        StripPage(space: $0, inputs: panelInputs($0), isLocked: SpaceLock.shared.isLocked($0))
                    }
                    SpaceStrip(box: stripBox, page: currentIndex, pitch: pitch, pages: pages) { page in
                        PanelSlot(space: page.space, inputs: page.inputs) { panel(page.space) }
                    }
                    .frame(width: w + 2 * RowHighlight.glassBleed, height: geo.size.height)
                    .padding(.horizontal, -RowHighlight.glassBleed)
                } else if PerfFlags.slidesPagerInLayer {
                    PagerHost(box: stripBox, page: currentIndex, count: tabManager.stripSpaces.count, width: w, pitch: pitch, followsSpaces: true, content: strip)
                        .frame(width: w + 2 * RowHighlight.glassBleed, height: geo.size.height)
                        .padding(.horizontal, -RowHighlight.glassBleed)
                } else {
                    strip
                        .modifier(PagerOffset(pitch: pitch))
                        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(Self.contentSpace)).origin } action: { stripBox.origin = $0 }
                        .frame(width: w, height: geo.size.height, alignment: .topLeading)
                        .clippedPastSides()
                }
            }
            .onAppear {
                panelWidth = w
                tabManager.spacePagePosition = Double(currentIndex)
                tabManager.backdropPosition = Double(currentIndex)
            }
            .onChange(of: w) { _, new in panelWidth = new }
            .task {
                guard !PerfFlags.hostsPanelsApart else { return }
                await tabManager.untilWindowVisible()
                buildsNeighbours = true
            }
            .task(id: currentIndex) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !PerfFlags.hostsPanelsApart, !Task.isCancelled, settledSpace != tabManager.selectedSpaceID else { return }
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

    private func handleSwipeChanged(_ move: SpaceSwipeMove) {
        let translation = move.translation
        // library sits left of the first space but isn't in the pager strip;
        // leave the (hidden) pager parked so it doesn't switch spaces behind it.
        // the open/close decision lands on release. an incognito window has one space
        guard tabManager.kind == .main, !tabManager.isLibraryOpen else { return }
        let travel = (panelWidth + Self.spaceGutter) * Self.swipeResistance
        guard travel > 0 else { return }

        // a new swipe (even one starting mid-settle) takes over the carousel,
        // anchored to the live position so it continues seamlessly
        if !swipe.isActive { beginInteractiveSwipe() }
        // the anchor counts in the row's own order, which a jump picked under the fingers changes
        if tabManager.selectedSpaceID != swipe.space { tabManager.glideOrigin = nil }

        // finger right (positive) reveals the previous (left) space, so the
        // position decreases. cap at the immediate neighbours and the row ends
        let base = Double(swipeBase)
        let last = Double(tabManager.spaces.count - 1)
        var pos = swipe.anchor - Double(translation) / Double(travel)
        pos = max(base - 1, min(base + 1, pos))
        // past the last space the strip gives up to 10 pt, at first a quarter of the finger's travel
        let over = max(0, pos - last) * Double(travel)
        // past the first, the Library's strip moves as far as a space's would
        let under = swipeBase == 0 ? max(0, -pos) * Double(panelWidth + Self.spaceGutter) : 0
        pos = max(0, min(last, pos))
        tabManager.followSwipe(
            to: pos + 10 * (1 - exp(-over / 40)) / Double(panelWidth + Self.spaceGutter), at: move.time)
        let pulled = under > 0 ? max(0, 1 - under / Double(libraryContentWidth + Self.libraryGutter)) : nil
        if pulled != nil, !isLibraryMounted { isLibraryMounted = true }
        if pulled != libraryPull.position { libraryPull.position = pulled }
        let swept = pos - swipe.anchor
        swipe.reach = min(swipe.reach.lowerBound, swept)...max(swipe.reach.upperBound, swept)
        // past the first space's edge, letting go opens the Library instead
        let side = swipeBase == 0 && translation > travel * 0.25 ? 0 : commitSide(at: pos)
        if side != swipe.commitSide {
            // drawn before the switch's work holds the next frames. a finger that has just turned still has the speed
            // of the way it came
            let speed = -Double(move.velocity / travel)
            tabManager.runSwipeAhead(at: (speed > 0) == (side > swipe.commitSide) ? speed : 0)
            if side != 0 { Haptics.spaceSwitch() }
            swipe.commitSide = side
            // past a quarter page the switch is made, and back short of it undone: the lift only settles the strip.
            // a swipe goes to the space next door, not to the one a jump has just left
            tabManager.glideOrigin = nil
            let strip = tabManager.stripSpaces
            let space = strip[min(max(min(swipeBase, strip.count - 1) + side, 0), strip.count - 1)]
            if space.id != tabManager.selectedSpaceID { tabManager.selectSpace(space, animatePosition: false) }
            swipe.space = tabManager.selectedSpaceID
        }
        peek(toward: swept)
    }

    /// the pages of the space the next quarter-page mark switches to, shown to WebKit under the card so they paint first
    private func peek(toward direction: Double) {
        let spaces = tabManager.spaces
        let index = min(swipeBase, spaces.count - 1) + (swipe.commitSide != 0 ? 0 : direction < 0 ? -1 : 1)
        tabManager.peek(at: direction != 0 && spaces.indices.contains(index) ? spaces[index] : nil)
    }

    /// take over the carousel for a freshly-started swipe; one that catches a settle carries on
    /// from the space that is selected by then
    private func beginInteractiveSwipe() {
        swipe.isActive = true
        scroll.rest()
        swipe.token += 1
        // a settle counts only while no space was pressed since its swipe began and the one it landed on is still selected
        if tabManager.glideToken != swipe.glide || tabManager.selectedSpaceID != swipe.space {
            swipe.isSettling = false
            chainBase = nil
        }
        swipe.glide = tabManager.glideToken
        // the space the last switch went to has no panels beside it before it has settled; kept panels build their own
        if swipe.isSettling || !PerfFlags.hostsPanelsApart && settledSpace != tabManager.selectedSpaceID {
            chainBase = currentIndex
        }
        if !swipe.isSettling { tabManager.carryGlide() }
        let strip = tabManager.stripSpaces
        if !strip.isEmpty { tabManager.swipeOrigin = strip[min(swipeBase, strip.count - 1)].id }
        // mid-settle the model is already at the end of the spring the strip is on
        swipe.anchor = (swipe.isSettling ? tabManager.stripLayer?.presentedPosition : nil) ?? tabManager.spacePagePosition
        swipe.reach = 0...0
        swipe.commitSide = commitSide(at: swipe.anchor)
        swipe.space = tabManager.selectedSpaceID
        if swipe.isSettling { tabManager.carryColour(to: swipe.anchor) }
        swipe.isSettling = false
    }

    /// the neighbour letting go at `position` would switch to: past a quarter page, as on release
    private func commitSide(at position: Double) -> Int {
        let base = Double(min(swipeBase, tabManager.stripSpaces.count - 1))
        return position > base + 0.25 ? 1 : position < base - 0.25 ? -1 : 0
    }

    private func handleSwipeEnded(_ translation: CGFloat, velocity released: CGFloat?) {
        let velocity = released ?? 0
        // released now, not at settle, so the next swipe can take over at once
        let wasSwiping = swipe.isActive
        swipe.isActive = false
        defer { tabManager.endSwipe() }
        guard tabManager.kind == .main else { return }
        let travel = (panelWidth + Self.spaceGutter) * Self.swipeResistance
        let threshold = travel * 0.25  // a quarter-page of finger travel commits
        let speed = travel > 0 ? Double(abs(velocity) / travel) : 0

        // library behaves like the page left of space 0: swipe left (finger
        // left, negative) slides back out to the spaces
        if tabManager.isLibraryOpen {
            // opened by key under the fingers, it leaves the strip where they had it
            if wasSwiping {
                peek(toward: 0)
                chainBase = nil
                tabManager.landSwipe(at: currentIndex, colour: Motion.spaceColorSettle)
            }
            if translation < -threshold {
                withAnimation(Motion.library) {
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
                }
                chainBase = nil
            }
            tabManager.landSwipe(at: base, colour: Motion.spaceColorSettle)
            withAnimation(Motion.library) {
                tabManager.isLibraryOpen = true
            }
            return
        }
        if libraryPull.position != nil { withAnimation(Motion.library) { libraryPull.position = nil } }

        // a flick of a page a second carries on the way this drag went, from 3% of a page, unless it first
        // went a tenth the other way; otherwise the strip commits a quarter page past its base, measured
        // from where it sits now, not the finger (a chained swipe starts mid-settle)
        let swept = tabManager.spacePagePosition - swipe.anchor
        let flick = speed >= 1 && abs(swept) >= 0.03 && (swept > 0) == (velocity < 0)
            && (swept > 0 ? -swipe.reach.lowerBound : swipe.reach.upperBound) < 0.1
        let moved = tabManager.spacePagePosition - Double(base)
        let side = flick ? (swept > 0 ? 1 : -1) : moved > 0.25 ? 1 : moved < -0.25 ? -1 : 0
        // a space picked under the fingers since their last mark stays
        let isPicked = tabManager.selectedSpaceID != swipe.space
        let target = isPicked ? currentIndex : min(max(base + side, 0), last)
        swipe.isSettling = true
        swipe.token += 1
        let token = swipe.token
        if !isPicked, target != base { tabManager.glideOrigin = nil }
        // its flush lays windows out, which a sidebar on its way out of one can't have
        if released != nil { tabManager.settleSwipe(to: Double(target)) }
        // a flick that commits short of the quarter page taps as it lets go; one past it has tapped
        if !isPicked, target != base, swipe.commitSide != target - base { Haptics.spaceSwitch() }

        // slots are `stripSpaces` order, which a click-jump's glide reorders
        let landing = tabManager.stripSpaces[target]
        if landing.id != tabManager.selectedSpaceID { tabManager.selectSpace(landing, animatePosition: false) }

        // the switch may have ended on another space than the one the strip set off for
        tabManager.landSwipe(at: currentIndex, colour: Motion.swipeColourSettle)
        swipe.space = tabManager.selectedSpaceID
        // the slide runs in Core Animation, which no SwiftUI completion waits on
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.carouselSnap.duration) {
            // bail if a newer swipe superseded this settle (it carries on the chain)
            guard token == swipe.token else { return }
            peek(toward: 0)
            chainBase = nil
            swipe.isSettling = false
        }
    }

    /// the Library unmounts when its strip's latest slide, a slide out, comes to rest;
    /// an open undone before this ran starts no slide, so a strip at rest unmounts here
    private func slideLibrary() {
        guard isLibrarySlidIn != tabManager.isLibraryOpen else {
            if !isLibrarySlidIn, !isLibrarySliding { isLibraryMounted = false }
            return
        }
        isLibrarySliding = true
        withAnimation(Motion.library) {
            isLibrarySlidIn = tabManager.isLibraryOpen
            libraryPull.position = nil
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            TidyPill()
            DownloadPill()
            AgentPill()
            StoragePill()
            ProxyPill()
            DamagedFilePill()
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
        .animation(Motion.library, value: tabManager.isLibraryOpen)
    }
}

/// current space name + icon, aligned to the tab rows. hovering highlights the
/// row and reveals an edit button on the right that opens the space editor
/// a space's glyph in its accent, a view of its own so a re-tint re-runs only the glyph
private struct AccentGlyph: View {
    let space: Space

    var body: some View {
        SpaceGlyph(icon: space.icon, size: 13).foregroundStyle(space.appearance.accent)
    }
}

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
    @AppStorage(Space.foldKeepsAwakeKey) private var foldKeepsAwake = false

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
            SpaceEditor(space: space).equatable()
        }
    }

    @ViewBuilder private var header: some View {
        // a drag passing over the header must not trigger hover UI, and an
        // incognito window's space is not one you edit
        let hoverActive = isHovering && !drag.isDragging && tabManager.kind == .main
        let active = hoverActive || isEditing || isRenaming
        let fold = space.foldLabel(keepingAwake: foldKeepsAwake)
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
                .tooltip(String(fold.prefix(1)) + fold.dropFirst().lowercased())
                .transition(.opacity)
            } else {
                AccentGlyph(space: space)
                    .frame(width: 16, height: 16)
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
        .accessibilityValue(space.foldValue(keepingAwake: foldKeepsAwake))
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions {
            if tabManager.kind == .main {
                Button(space.foldLabel(keepingAwake: foldKeepsAwake)) {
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
                            label: space.foldLabel(keepingAwake: foldKeepsAwake), shown: shown,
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
        .accessibilityValue(space.foldValue(keepingAwake: foldKeepsAwake))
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
                Image(nsImage: Broom.image)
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
        .background(RowHighlight(opacity: plain ? 0 : 0.12, isSelected: lit && !plain, keepsPane: true))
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

/// an unshown split lights as one row on hover, like a normal tab; the state lives
/// here so a hover redraws this row's fill and not the sidebar
private struct SplitRowHover: ViewModifier {
    let lights: Bool
    let ink: Color
    let indent: CGFloat
    @State private var isHovering = false

    func body(content: Content) -> some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SplitRowHover")
        #endif
        let shape = RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
        content
            .background(shape.fill(ink.opacity(lights && isHovering ? 0.09 : 0)).animation(Motion.hover, value: isHovering))
            .padding(.leading, indent)
            .contentShape(shape)
            .onHover { isHovering = $0 }
    }
}

/// single tab row: favicon, title, loading spinner / close-on-hover. internal so
/// the self-test can render a real row
struct TabRow: View {
    static let marksAsleepKey = "marksSleepingTabs"
    @Environment(TabManager.self) private var tabManager
    @AppStorage(marksAsleepKey) private var marksAsleep = false
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    let isSelected: Bool
    var dragInProgress = false
    /// the folder the row is filed under, for VoiceOver
    var folder: String?
    /// the live folder holding the row's tab, which marks it while it's new
    var liveFolder: LiveFolder?
    var spaceProfile: Profile.ID?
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
    private var looksAsleep: Bool { marksAsleep && tab.isAsleep }
    private var shownTitle: String { tab.badgedTitle }
    /// the page's own count, else a dot on a live folder's new item
    private var badge: AppBadge? {
        tab.unread ?? (liveFolder?.isUnread(tab) == true ? .flag : nil)
    }
    /// staged for a split via ⌘/⇧-click
    private var multiSelected: Bool { tabManager.selects(tab, in: accentSpace) }
    /// the space this row is drawn for — a neighbour panel in the carousel is not the current space
    @Environment(\.accentSpace) private var accentSpace
    private var accent: Color { accentSpace?.appearance.accent ?? tabManager.blendedAccent }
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
        .background(RowHighlight(opacity: highlightOpacity, isSelected: isSelected))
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
        .background(RowHighlight(opacity: isSelected ? 0.22 : 0, isSelected: isSelected))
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
            .opacity(looksAsleep ? 0.5 : 1)
        }
    }

    private var faviconView: some View {
        Group {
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
        .opacity(looksAsleep ? 0.5 : 1)
        .overlay(alignment: .bottomTrailing) {
            if looksAsleep {
                Image(systemName: "moon.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(ink)
                    .offset(x: 3, y: 3)
            }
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
        else if tab.isAudible { parts.append("playing audio") }
        if tab.isHibernated || looksAsleep { parts.append("asleep") }
        if let profile = ownProfile { parts.append("\(profile.name) profile") }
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

    /// the profile the tab browses in when it isn't its space's
    private var ownProfile: Profile? {
        guard let spaceProfile, let own = tab.profileID, own != spaceProfile else { return nil }
        return tabManager.core.profile(own)
    }

    @ViewBuilder
    private func accessory(visible: Bool) -> some View {
        HStack(spacing: 2) {
            if let profile = ownProfile {
                SpaceGlyph(icon: profile.icon, size: 10)
                    .foregroundStyle(ink.opacity(0.5))
                    .frame(height: 16)
                    .tooltip("Uses the \(profile.name) profile")
            }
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
                    tabManager.closeRow(tab)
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

    /// only while the page makes sound, the tab's own mute aside: silent, muted or zero-volume video shows none
    private var showsAudioControl: Bool { tab.isAudible }
}

/// a row reruns from the list only when one of these inputs changes: a new stored input belongs here too
extension TabRow: Equatable {
    static func == (a: TabRow, b: TabRow) -> Bool {
        a.tab === b.tab && a.isSelected == b.isSelected && a.dragInProgress == b.dragInProgress && a.folder == b.folder
            && a.liveFolder === b.liveFolder && a.spaceProfile == b.spaceProfile
    }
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

/// a space's settled ink and the space its accent is drawn from, `nil` for the current one.
/// never around a `PagerHost`: a changed value there makes its hosting view re-check every row it holds
private struct SpaceInk: ViewModifier {
    @Environment(TabManager.self) private var tabManager
    var space: Space?

    func body(content: Content) -> some View {
        let space = space ?? tabManager.currentSpace
        content
            .environment(\.chromeInk, space.chromeInk)
            .environment(\.accentSpace, space)
    }
}

/// `strip-ink` off writes the space's ink around the pagers as well
private struct InkAroundPagers: ViewModifier {
    func body(content: Content) -> some View {
        if PerfFlags.on("strip-ink") { content } else { content.modifier(SpaceInk()) }
    }
}

/// the backdrop's blended ink and accent, for chrome over the window backdrop.
/// a modifier of its own, so a turn of the ink during a swipe re-runs this and not
/// the sidebar's whole body
private struct BlendedInk: ViewModifier {
    @Environment(TabManager.self) private var tabManager

    func body(content: Content) -> some View {
        content
            .environment(\.chromeInk, tabManager.blendedInk)
            .environment(\.accentSpace, nil)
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
        if !chosen.isEmpty, chosen.allSatisfy(tabManager.canChangeProfile(of:)) {
            entries.append(MenuEntry(
                title: "Change Profile of \(count) Tabs", systemImage: "person.crop.circle",
                kind: .submenu(profileChoices(for: chosen), spokenPrefix: "Change Profile of \(count) Tabs to")))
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
        if tabManager.canChangeProfile(of: tab) {
            entries.append(MenuEntry(
                title: "Change Profile", systemImage: "person.crop.circle",
                kind: .submenu(profileChoices(for: [tab]), spokenPrefix: "Change Profile to")))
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

    /// every profile not all of `tabs` already browse in
    private func profileChoices(for tabs: [BrowserTab]) -> [MenuEntry] {
        tabManager.profiles.filter { profile in tabs.contains { $0.profileID != profile.id } }.map { profile in
            .button(profile.name) { tabManager.changeProfile(of: tabs, to: profile.id) }
        }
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
    /// each panel's own, so one still sliding out never answers for the one shown
    private var rows: [Space.ID: ReportedFrames<SidebarEntry, SidebarRowFrame>] = [:]
    func rows(in space: Space.ID) -> ReportedFrames<SidebarEntry, SidebarRowFrame> {
        if let frames = rows[space] { return frames }
        let frames = ReportedFrames<SidebarEntry, SidebarRowFrame>()
        rows[space] = frames
        return frames
    }
    var essentialsFrame: CGRect = .zero
    var tabContentRect: CGRect = .zero
    var spaceHeaderRect: CGRect = .zero
    /// the middle of each panel's New Tab row, which parts pinned from today
    let boundaries = ReportedFrames<Space.ID, CGFloat>()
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

extension EnvironmentValues {
    /// written only with `panel-env` off
    @Entry var isLivePanel = true
    @Entry var isCurrentPanel = true
}

/// with `panel-env` off, a reporter mounts with the live panel
private struct ReporterSwitch<Content: View>: View {
    @Environment(\.isLivePanel) private var live
    @ViewBuilder let content: Content

    var body: some View {
        if PerfFlags.on("panel-env") || live { content }
    }
}

extension Transaction {
    /// a swipe's settle, which the pager runs on its snap spring
    @Entry var carouselSnaps = false

    static var carouselSettle: Transaction {
        var settle = Transaction(animation: .spring(Motion.carouselSnap))
        settle.carouselSnaps = true
        return settle
    }
}

/// content that exists only in the live panel. it asks the manager: a value in the panel's
/// environment would re-check every row on a switch
private struct LivePanelOnly<Content: View, Parked: View>: View {
    @Environment(TabManager.self) private var tabManager
    let space: Space
    @ViewBuilder let content: Content
    @ViewBuilder var parked: Parked

    var body: some View {
        let live = tabManager.isLive(space)
        #if ARTEMIS_LAB
            let _ = DragBackProbe.leaves[space.id] = live
        #endif
        if live { content } else { parked }
    }
}

extension LivePanelOnly where Parked == EmptyView {
    init(space: Space, @ViewBuilder content: () -> Content) { self.init(space: space, content: content) {} }
}

/// a row that asks which page its space's list marks, in a body of its own: a tab switch re-runs
/// these and the two rows it changes, a space switch none of them
private struct Marking<Row: View>: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.isCurrentPanel) private var isCurrent
    let space: Space
    @ViewBuilder let row: (() -> BrowserTab.ID?) -> Row

    var body: some View { row { marked } }

    /// with nothing picked, a space not shown marks the page it will open on
    private var marked: BrowserTab.ID? {
        if !PerfFlags.on("panel-env") { return isCurrent ? tabManager.selectedTabID : tabManager.shownPage(in: space)?.id }
        if let picked = tabManager.essential(in: space) ?? tabManager.selectedTab(in: space) { return picked.id }
        return tabManager.isCurrent(space) ? nil : space.firstOpenTab?.id
    }
}

/// hands on its frame in `panelSpace`
private struct PanelFrame: View {
    let action: (CGRect) -> Void

    var body: some View {
        Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.panelSpace)) } action: { action($0) }
    }
}

/// what a panel gains or loses as it goes live or parks, in a body of its own so its list isn't rebuilt
private struct PanelLiveness: ViewModifier {
    @Environment(TabManager.self) private var tabManager
    let space: Space

    func body(content: Content) -> some View {
        let live = tabManager.isLive(space)
        #if ARTEMIS_LAB
            let _ = DragBackProbe.panels[space.id] = live
        #endif
        let old = !PerfFlags.on("panel-env")
        content
            .environment(\.isLivePanel, !old || live)
            .environment(\.isCurrentPanel, !old || space.id == tabManager.selectedSpaceID)
            .modifier(SpaceInk(space: old && live ? nil : space))
            .accessibilityHidden(!live)
            .allowsHitTesting(live)
    }
}

/// the sidebar state a panel is drawn from
private struct PanelInputs: Equatable {
    let headerStyle: SpaceHeaderStyle
    let foldKeepsAwake: Bool
    let isScrolled: Bool
    let holdsRule: Bool
    let revealsFavourites: Bool
    let folderTarget: TabFolder.ID?
    let merge: MergePreview?
    let liftedPaneID: BrowserTab.ID?
    let liftSlot: Int?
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
            .animation(Motion.pop, value: StorageNotice.shared.shown)
            .animation(Motion.pop, value: ProxyNotice.shared.reasons)
            .animation(Motion.pop, value: DamagedFiles.shared.kept.isEmpty)
            .animation(Motion.pop, value: AgentBridge.shared.connectedTitle)
            .animation(Motion.pop, value: DownloadManager.shared.shelf.map(\.id))
    }
}

/// a row as wide as the masked edge, gliding with it only as it moves out or back
private struct EdgeRow: ViewModifier {
    let width: CGFloat?
    let out: Bool

    func body(content: Content) -> some View {
        content.frame(width: width, alignment: .leading).animation(Motion.library, value: out)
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
    let box: PagerHostBox
    let page: Int
    let count: Int
    let width: CGFloat
    let pitch: CGFloat
    /// rides the space carousel's live position; otherwise the strip rests on `page` unless a swipe holds it
    let followsSpaces: Bool
    let content: Content
    var pull: LibraryPull? = nil
    /// the page the strip's latest slide has come to rest on, in the render server
    var onRest: ((Int) -> Void)? = nil
    private var hosted = HostedEnvironment()

    init(
        box: PagerHostBox, page: Int, count: Int, width: CGFloat, pitch: CGFloat, followsSpaces: Bool, content: Content,
        pull: LibraryPull? = nil, onRest: ((Int) -> Void)? = nil
    ) {
        (self.box, self.page, self.count, self.width, self.pitch) = (box, page, count, width, pitch)
        (self.followsSpaces, self.content, self.pull, self.onRest) = (followsSpaces, content, pull, onRest)
    }

    var body: some View {
        let shift = PagerHostView.hostingX(page: page, width: width, pitch: pitch, count: count, mirrored: hosted.mirrored)
        PagerHostRepresentable(
            box: box, root: hosted.root(content, in: box, shift: shift - RowHighlight.glassBleed), page: page, count: count,
            pitch: pitch, mirrored: hosted.mirrored, followsSpaces: followsSpaces, onRest: onRest)
            .background(PagerSlideDriver(box: box, page: page, pitch: pitch, followsSpaces: followsSpaces, pull: pull))
            .modifier(PagerOrigin(box: box))
    }
}

/// what a pager's hosting view takes from the sidebar around it.
/// a copied `EnvironmentValues` never compares equal and would re-run every panel
private struct HostedEnvironment: DynamicProperty {
    @Environment(\.layoutDirection) private var direction
    @Environment(TabManager.self) private var tabManager
    @Environment(TooltipState.self) private var tooltip: TooltipState?
    @Environment(SidebarDragState.self) private var drag: SidebarDragState?
    @Environment(RearrangeDragState.self) private var rearrange: RearrangeDragState?

    var mirrored: Bool { direction == .rightToLeft }

    func root(_ content: some View, in box: PagerHostBox, shift: CGFloat) -> AnyView {
        AnyView(
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.layoutDirection, direction)
                .modifier(PagerContentSpace(box: box, shift: shift))
                .ignoresSafeArea()
                .environment(tabManager)
                .environment(tooltip)
                .environment(ExtensionManager.shared)
                .environment(drag)
                .environment(rearrange))
    }
}

private struct PagerOrigin: ViewModifier {
    let box: PagerHostBox

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGPoint.self) {
            let f = $0.frame(in: .named(SidebarDragState.contentSpace))
            return CGPoint(x: f.minX + RowHighlight.glassBleed, y: f.minY)
        } action: { box.origin = $0 }
    }
}

private struct StripPage {
    let space: Space
    let inputs: PanelInputs
    let isLocked: Bool
}

/// the space carousel, a hosting view per space: a switch moves layers, and updates the two panels it changes
private struct SpaceStrip<Panel: View>: View {
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let pages: [StripPage]
    private var hosted = HostedEnvironment()
    @ViewBuilder let panel: (StripPage) -> Panel

    init(
        box: PagerHostBox, page: Int, pitch: CGFloat, pages: [StripPage], @ViewBuilder panel: @escaping (StripPage) -> Panel
    ) {
        (self.box, self.page, self.pitch, self.pages, self.panel) = (box, page, pitch, pages, panel)
    }

    var body: some View {
        let bleed = RowHighlight.glassBleed
        SpaceStripRepresentable(box: box, page: page, pitch: pitch, mirrored: hosted.mirrored, pages: pages) { page in
            hosted.root(panel(page).padding(.horizontal, bleed), in: box, shift: -bleed)
        }
        .background(PagerSlideDriver(box: box, page: page, pitch: pitch, followsSpaces: true, pull: nil))
        .modifier(PagerOrigin(box: box))
    }
}

private struct SpaceStripRepresentable: NSViewRepresentable {
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let mirrored: Bool
    let pages: [StripPage]
    let root: (StripPage) -> AnyView

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpaceStripView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeNSView(context: Context) -> SpaceStripView {
        let view = SpaceStripView(manager: context.environment[TabManager.self])
        box.view = view
        #if ARTEMIS_LAB
            if Bench.isRequested { Bench.stripShown = { [weak view] in view?.presentedPosition } }
        #endif
        return view
    }

    func updateNSView(_ view: SpaceStripView, context: Context) {
        view.arrange(pages, page: page, pitch: pitch, mirrored: mirrored, root: root)
    }
}

/// a trackpad swipe's bookkeeping; no body reads it, so writing it re-runs nothing
private final class SwipeRun {
    var isActive = false
    /// which neighbour letting go would switch to: -1, 1, or 0 for none
    var commitSide = 0
    /// the space selected as the swipe began, by its last quarter-page mark or at its lift
    var space: Space.ID?
    /// `TabManager.glideToken` as the swipe began
    var glide = 0
    /// from a lift until its snap has run, unless a newer swipe catches it
    var isSettling = false
    /// goes up with each swipe and each lift: a settle's end counts only while its number is the latest
    var token = 0
    /// where the strip was on screen as the swipe began, in pages; between pages for one that catches a settle
    var anchor = 0.0
    /// the farthest the swipe has carried the strip either side of `anchor`, in pages
    var reach = 0.0...0.0
}

/// where a swipe past the first space holds the Library's strip, in its pages; nil once let go
@Observable private final class LibraryPull {
    var position: Double?
}

@Observable private final class PagerHostBox {
    @ObservationIgnored weak var view: PagerView?
    /// the clip's inner top-left in the sidebar's `contentSpace`
    var origin = CGPoint.zero
}

/// the hosted root sits `shift` from the clip's inner edge; only this modifier reads the origin
private struct PagerContentSpace: ViewModifier {
    let box: PagerHostBox
    let shift: CGFloat
    var name = SidebarDragState.contentSpace

    func body(content: Content) -> some View {
        let x = box.origin.x + shift
        let y = box.origin.y
        content
            .offset(x: x, y: y)
            .coordinateSpace(.named(name))
            .offset(x: -x, y: -y)
    }
}

private struct PagerHostRepresentable: NSViewRepresentable {
    let box: PagerHostBox
    let root: AnyView
    let page: Int
    let count: Int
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
        if followsSpaces { context.environment[TabManager.self]?.stripLayer = view }
        #if ARTEMIS_LAB
            if followsSpaces, Bench.isRequested { Bench.stripShown = { [weak view] in view?.presentedPosition } }
        #endif
        return view
    }

    func updateNSView(_ view: PagerHostView, context: Context) {
        view.onRest = onRest
        view.arrange(page: page, count: count, pitch: pitch, mirrored: mirrored)
        view.show(root, page: page)
    }
}

/// the only piece that reads the carousel position; Core Animation runs the slide, so nothing here updates per frame
private struct PagerSlideDriver: View {
    @Environment(TabManager.self) private var tabManager
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let followsSpaces: Bool
    let pull: LibraryPull?

    var body: some View {
        let position = followsSpaces ? tabManager.spacePagePosition : pull?.position ?? Double(page)
        PagerSlideRepresentable(
            box: box, page: page, pitch: pitch, position: position, carousel: followsSpaces ? tabManager : nil)
    }
}

private struct PagerSlideRepresentable: NSViewRepresentable {
    let box: PagerHostBox
    let page: Int
    let pitch: CGFloat
    let position: Double
    let carousel: TabManager?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // read here, not passed in: only this read brings a call when a swipe lands on the `position` last passed
        box.view?.slide(
            to: carousel?.stripPosition ?? position, page: page, pitch: pitch,
            animation: context.transaction.animation, snaps: context.transaction.carouselSnaps)
    }
}

/// a pager's clip: where its strip stands, its slides and its edge fade. a subclass holds the pages
private class PagerView: NSView, CarouselFollower {
    fileprivate(set) var mirrored = false
    fileprivate(set) var page = 0
    fileprivate(set) var pitch: CGFloat = 0
    fileprivate(set) var shown: Double?
    /// the page that lies in the clip with no transform on the strip
    fileprivate var basePage: Int { page }
    private var serial = 0
    var onRest: ((Int) -> Void)?
    /// masks the clip only while the strip is off a page
    private let edges = CAGradientLayer()
    /// the strength `edges` is set to
    private var edgesShown: CGFloat?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        edges.startPoint = CGPoint(x: 0, y: 0.5)
        edges.endPoint = CGPoint(x: 1, y: 0.5)
        edges.actions = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull(), "colors": NSNull()]
        clipsToBounds = true
    }

    /// the position the strip shows on screen now, in pages
    var presentedPosition: Double? {
        guard pitch > 0, let shown = layer?.presentation()?.sublayerTransform.m41 ?? layer?.sublayerTransform.m41
        else { return nil }
        return Double(basePage) - Double(shown / ((mirrored ? -1 : 1) * pitch))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        place()
    }

    /// lays the edge mask on the clip; a subclass lays its pages too
    fileprivate func place() {
        guard bounds.width > 0 else { return }
        edges.bounds.size = bounds.size
        edges.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let near = Self.edgeStops.map { $0 * Self.edgeWidth / bounds.width }
        edges.locations = (near + near.reversed().map { 1 - $0 }).map { NSNumber(value: Double($0)) }
    }

    /// has the pages the strip crosses on its way in place, before it sets off
    fileprivate func mount(from start: Double, to end: Double, overshoots: Bool) {}

    /// the fade's width at each side, and how far off a page the strip brings it to full, in points
    private static let edgeWidth: CGFloat = 20, edgeRamp: CGFloat = 12
    /// where the edge mask turns, as shares of its width, and what it lets through there
    private static let edgeStops: [CGFloat] = [0, 0.35, 0.65, 1], edgeAlphas: [CGFloat] = [0, 0.28, 0.72, 1]

    /// 0 with the strip on a page, 1 from `edgeRamp` points off one
    private func edgeStrength(at position: Double) -> CGFloat {
        let off = min(abs(position - position.rounded()) * pitch / Self.edgeRamp, 1)
        return off * off * (3 - 2 * off)
    }

    private func edgeColours(_ strength: CGFloat) -> [CGColor] {
        let side = Self.edgeAlphas.map { CGColor(gray: 0, alpha: 1 - strength * (1 - $0)) }
        return side + side.reversed()
    }

    /// the mask follows the strip from `start` to `end`, `progress` of the way at each second of `duration`
    private func fadeEdges(from start: Double, to end: Double, duration: Double, progress: (Double) -> Double) {
        guard !Motion.reduceMotion else { return }
        edges.removeAnimation(forKey: "fade")
        let strength = edgeStrength(at: end)
        if strength != edgesShown {
            edgesShown = strength
            edges.colors = edgeColours(strength)
        }
        if layer?.mask !== edges { layer?.mask = edges }
        guard duration > 0 else { return }
        let strengths = (0...30).map { edgeStrength(at: start + (end - start) * progress(Double($0) / 30 * duration)) }
        let fade = CAKeyframeAnimation(keyPath: "colors")
        // a spring crosses its page and swings back: the fade rises once and falls once
        fade.values = strengths.indices.map { i in
            edgeColours(min(strengths[...i].max() ?? 0, strengths[i...].max() ?? 0))
        }
        fade.duration = duration
        // a frame shown before the render server starts the fade holds its first value
        fade.fillMode = .backwards
        edges.add(fade, forKey: "fade")
    }

    func follow(_ position: Double) { slide(to: position, page: page, pitch: pitch, animation: nil, snaps: false) }
    func settle(to position: Double, snaps: Bool) {
        slide(to: position, page: page, pitch: pitch, animation: .easeInOut, snaps: snaps)
    }

    func runAhead(to position: Double) {
        slide(to: position, page: page, pitch: pitch, animation: Motion.swipeAhead, snaps: false)
    }

    func carry(to position: Double) {
        guard let layer, let presentedPosition else { return follow(position) }
        let gap = (mirrored ? -1 : 1) * CGFloat(position - presentedPosition) * pitch
        stopSlides()
        follow(position)
        layer.carry("sublayerTransform.translation.x", gap: gap)
        edges.carry("transform.translation.x", gap: -gap)
    }

    fileprivate var isSliding: Bool { layer?.animationKeys()?.contains { $0.hasPrefix("slide") } == true }

    private func stopSlides() {
        for key in layer?.animationKeys() ?? [] where key.hasPrefix("slide") {
            layer?.removeAnimation(forKey: key)
            edges.removeAnimation(forKey: key)
        }
        edges.removeAnimation(forKey: "fade")
    }

    /// moves the strip to `position` (in pages) on the transaction's curve; each slide is additive in points,
    /// so a page change or retarget mid-flight leaves running slides valid
    func slide(to position: Double, page: Int, pitch: CGFloat, animation: Animation?, snaps: Bool) {
        guard let layer, shown != position || self.page != page || self.pitch != pitch else { return }
        let sign: CGFloat = mirrored ? -1 : 1
        let gap = shown.map { sign * CGFloat(position - $0) * pitch } ?? 0
        let isSliding = isSliding
        let start = (isSliding ? presentedPosition : nil) ?? shown ?? position
        shown = position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mount(from: animation == nil ? position : start, to: position, overshoots: snaps)
        // a page change under a running slide ends nothing: that slide's own end does
        if gap != 0 || !isSliding {
            serial += 1
            let latest = serial
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.serial == latest else { return }
                    if position == position.rounded() { self.layer?.mask = nil }
                    self.onRest?(self.page)
                }
            }
        }
        if self.page != page || self.pitch != pitch {
            self.page = page
            self.pitch = pitch
            place()
        }
        layer.sublayerTransform = CATransform3DMakeTranslation(sign * CGFloat(Double(basePage) - position) * pitch, 0, 0)
        // the sublayer transform carries a mask along with the strip, so the mask runs every slide backwards
        edges.transform = CATransform3DInvert(layer.sublayerTransform)
        if gap != 0 {
            if let animation {
                let spring = snaps ? Motion.carouselSnap : animation == Motion.library ? Motion.librarySpring : nil
                let runsAhead = animation == Motion.swipeAhead
                let curve: CABasicAnimation
                if let spring {
                    curve = CASpringAnimation(spring)
                } else if runsAhead {
                    curve = CABasicAnimation()
                    curve.duration = Motion.swipeAheadDuration
                } else {
                    curve = CABasicAnimation()
                    // Core Animation reads a duration of 0 as its default, a quarter of a second
                    curve.duration = max(UserDefaults.standard.object(forKey: "spaceTransitionDuration") as? Double ?? 0.2, 0.001)
                    curve.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                }
                let duration = curve.duration
                layer.addSlide("sublayerTransform.translation.x", gap: gap, curve: curve, key: "slide\(serial)")
                edges.addSlide("transform.translation.x", gap: -gap, curve: curve, key: "slide\(serial)")
                fadeEdges(from: start, to: position, duration: duration) {
                    spring?.value(target: 1, time: $0) ?? (runsAhead ? UnitCurve.linear : .easeInOut).value(at: $0 / duration)
                }
            } else {
                stopSlides()
                fadeEdges(from: position, to: position, duration: 0) { $0 }
            }
        }
        CATransaction.commit()
    }
}

/// a pager whose pages share one hosting view, framed so that the selected page lies in the clip
private final class PagerHostView: PagerView {
    let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var count = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        addSubview(hosting)
    }

    private var rootPage: Int?
    private var pendingRoot: AnyView?
    private var nextFrame: CADisplayLink?

    /// a page change renders on the next frame, so the slide it starts commits without waiting on the strip
    func show(_ root: AnyView, page: Int) {
        if pendingRoot != nil || rootPage.map({ $0 != page }) == true {
            pendingRoot = root
            rootPage = page
            if nextFrame == nil {
                let link = displayLink(target: self, selector: #selector(showPending))
                link.add(to: .main, forMode: .common)
                nextFrame = link
            }
            nextFrame?.isPaused = false
            return
        }
        rootPage = page
        hosting.rootView = root
        // a nested host left to update itself waits for the window's next event; off-window, the window's first layout lays it out
        guard window != nil else { return }
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
    }

    @objc private func showPending() {
        nextFrame?.isPaused = true
        guard let root = pendingRoot else { return }
        pendingRoot = nil
        show(root, page: rootPage ?? 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        nextFrame?.invalidate()
        nextFrame = nil
        if let root = pendingRoot {
            pendingRoot = nil
            show(root, page: rootPage ?? 0)
        }
    }

    /// the hosting view's x in the clip that puts `page` at the clip's inner edge; it is `count` pitches wide
    static func hostingX(page: Int, width: CGFloat, pitch: CGFloat, count: Int, mirrored: Bool) -> CGFloat {
        let bleed = RowHighlight.glassBleed
        let p = CGFloat(page) * pitch
        return mirrored ? bleed + width + p - CGFloat(max(count, 1)) * pitch : bleed - p
    }

    /// `page` and `pitch` seed the rest placement only; once shown, `slide` owns them
    func arrange(page: Int, count: Int, pitch: CGFloat, mirrored: Bool) {
        if shown == nil {
            shown = Double(page)
            self.page = page
            self.pitch = pitch
        }
        guard count != self.count || mirrored != self.mirrored else { return place() }
        self.count = count
        self.mirrored = mirrored
        place()
    }

    /// the selected page lands in the clip by frame, so hit-testing at rest needs no transform
    override func place() {
        let width = bounds.width - 2 * RowHighlight.glassBleed
        let x = Self.hostingX(page: page, width: width, pitch: pitch, count: count, mirrored: mirrored)
        let frame = CGRect(x: x, y: 0, width: CGFloat(max(count, 1)) * pitch, height: bounds.height)
        if hosting.frame != frame { hosting.frame = frame }
        super.place()
    }
}

/// a hidden panel changes at once: an animation there would lay it out on every frame, unseen
private struct StillWhenHidden: ViewModifier {
    @Observable final class Sight { var isHidden = false }
    let sight: Sight

    func body(content: Content) -> some View {
        let isHidden = sight.isHidden
        content.transaction {
            guard isHidden else { return }
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }
}

/// the space strip: a hosting view per space, each framed on the clip, its place in the strip a layer transform, so a
/// switch moves no view. a panel the strip has rested away from is hidden: out of clicks, hover, drags and VoiceOver
private final class SpaceStripView: PagerView {
    private final class Slot: NSView {
        var inputs: PanelInputs
        let space: Space
        let hosting: NSHostingView<ModifiedContent<AnyView, StillWhenHidden>>
        private let sight = StillWhenHidden.Sight()

        override var isHidden: Bool { didSet { sight.isHidden = isHidden } }

        init(_ page: StripPage, root: AnyView, frame: NSRect) {
            (inputs, space) = (page.inputs, page.space)
            hosting = NSHostingView(rootView: root.modifier(StillWhenHidden(sight: sight)))
            super.init(frame: frame)
            // its place is a transform on its own layer, which AppKit would otherwise make later
            wantsLayer = true
            hosting.sizingOptions = []
            hosting.safeAreaRegions = []
            hosting.frame = bounds
            hosting.autoresizingMask = [.width, .height]
            addSubview(hosting)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
    }

    /// two spaces each side stay built whatever they hold; farther ones while their rows, and ten a panel, fit
    private static let keptRows = 600

    private weak var manager: TabManager?
    private var pages: [StripPage] = []
    private var root: ((StripPage) -> AnyView)?
    private var slots: [Space.ID: Slot] = [:]
    private var tidying: Task<Void, Never>?

    init(manager: TabManager?) {
        self.manager = manager
        super.init(frame: .zero)
        manager?.stripLayer = self
        manager?.builtPanels = []
    }

    override var basePage: Int { 0 }

    /// asked of the manager: a glide can reorder the strip and set off ahead of the sidebar's own update
    private var order: [Space] { manager?.stripSpaces ?? [] }

    private var current: Slot? {
        let order = order
        return order.indices.contains(page) ? slots[order[page].id] : nil
    }

    func arrange(
        _ pages: [StripPage], page: Int, pitch: CGFloat, mirrored: Bool, root: @escaping (StripPage) -> AnyView
    ) {
        // turned to the other side, the strip stands anew
        if self.mirrored != mirrored { shown = nil }
        (self.pages, self.root, self.mirrored) = (pages, root, mirrored)
        // the driver moves the strip on a change alone, and a kept window's may start on a later page
        if shown == nil { slide(to: Double(page), page: page, pitch: pitch, animation: nil, snaps: false) }
        for (id, slot) in slots {
            guard let page = pages.first(where: { $0.space === slot.space }), !page.isLocked || !slot.isHidden else {
                drop(id)
                continue
            }
            guard page.inputs != slot.inputs else { continue }
            slot.inputs = page.inputs
            slot.hosting.rootView.content = root(page)
            // a nested host left to update itself waits for the window's next event
            slot.hosting.needsLayout = true
            if window != nil { slot.hosting.layoutSubtreeIfNeeded() }
        }
        guard let shown else { return }
        mount(from: isSliding ? presentedPosition ?? shown : shown, to: shown, overshoots: false)
    }

    /// builds nothing where the panels are kept. a spring swings past its page, onto the next panel if there is one
    override func mount(from start: Double, to end: Double, overshoots: Bool) {
        let order = order, span = Int(min(start, end).rounded(.down))...Int(max(start, end).rounded(.up))
        for i in span where order.indices.contains(i) {
            if let slot = slots[order[i].id] ?? build(order[i]) { show(slot) }
        }
        if overshoots {
            for i in [span.lowerBound - 1, span.upperBound + 1] where order.indices.contains(i) {
                slots[order[i].id].map(show)
            }
        }
        align()
        tidyLater()
    }

    private func show(_ slot: Slot) {
        if slot.frame.size != bounds.size { slot.frame = bounds }
        if slot.isHidden { slot.isHidden = false }
    }

    private func build(_ space: Space) -> Slot? {
        guard let page = pages.first(where: { $0.space === space }), let root else { return nil }
        let slot = Slot(page, root: root(page), frame: bounds)
        slots[space.id] = slot
        addSubview(slot, positioned: .below, relativeTo: nil)
        if window != nil { slot.layoutSubtreeIfNeeded() }
        manager?.builtPanels.insert(space.id)
        return slot
    }

    private func drop(_ id: Space.ID) {
        slots.removeValue(forKey: id)?.removeFromSuperview()
        manager?.builtPanels.remove(id)
    }

    override func place() {
        super.place()
        for slot in slots.values where !slot.isHidden && slot.frame.size != bounds.size { slot.frame = bounds }
        align()
    }

    /// each panel's slot, and the current one in front
    private func align() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, space) in order.enumerated() {
            guard let slot = slots[space.id] else { continue }
            let x = (mirrored ? -1 : 1) * CGFloat(i) * pitch
            if slot.layer?.sublayerTransform.m41 != x { slot.layer?.sublayerTransform = CATransform3DMakeTranslation(x, 0, 0) }
        }
        CATransaction.commit()
        // front to back is how AppKit finds what a drag is over
        guard let current, subviews.last !== current else { return }
        sortSubviews(
            { a, b, front in
                Unmanaged.passUnretained(a).toOpaque() == front
                    ? .orderedDescending : Unmanaged.passUnretained(b).toOpaque() == front ? .orderedAscending : .orderedSame
            }, context: Unmanaged.passUnretained(current).toOpaque())
    }

    /// every panel lies on the clip; only the selected space's is under the pointer
    override func hitTest(_ point: NSPoint) -> NSView? {
        let inside = convert(point, from: superview)
        guard !isHidden, bounds.contains(inside) else { return nil }
        return current?.hitTest(inside) ?? self
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let changed = NSWindow.didChangeOcclusionStateNotification
        NotificationCenter.default.removeObserver(self, name: changed, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(tidyLater), name: changed, object: window)
        tidyLater()
    }

    @objc private func tidyLater() {
        guard tidying == nil else { return }
        tidying = Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(200)) } while self?.tidy() == true
            self?.tidying = nil
        }
    }

    /// hides the panels left behind once the strip has rested, then drops, resizes or builds one panel a call while
    /// nobody touches the Mac. false when nothing is left to do
    private func tidy() -> Bool {
        guard let window, let manager, let current else { return false }
        // a hidden view gets no more of the drag that began in it
        guard layer?.animationKeys() == nil, shown == Double(page), manager.swipeOrigin == nil, NSEvent.pressedMouseButtons == 0
        else { return true }
        for slot in slots.values where slot !== current && !slot.isHidden {
            if let focus = window.firstResponder as? NSView, focus.isDescendant(of: slot) { window.makeFirstResponder(nil) }
            slot.isHidden = true
        }
        guard window.occlusionState.contains(.visible) else { return false }
        let kept = kept
        let extra = slots.keys.first { id in !kept.contains { $0.id == id } }
        let stale = slots.values.first { $0.frame.size != bounds.size }
        let missing = kept.first { slots[$0.id] == nil }
        guard extra != nil || stale != nil || missing != nil else { return false }
        // a scroll runs on for about a second after the last touch
        guard ExtensionProxyBridge.secondsSinceInput > 1 else { return true }
        if let extra {
            drop(extra)
        } else if let stale {
            stale.frame = bounds
            stale.layoutSubtreeIfNeeded()
        } else if let missing {
            // drawn beside the clip, hidden by the next call
            guard build(missing) != nil else { return false }
            align()
        }
        return true
    }

    /// the spaces whose panels stay built, nearest first
    private var kept: [Space] {
        let order = order
        var rows = 0
        return order.indices.sorted { (abs($0 - page), $0) < (abs($1 - page), $1) }.compactMap { i in
            let space = order[i]
            guard i == page || pages.contains(where: { $0.space === space && !$0.isLocked }) else { return nil }
            rows += space.tabs.count + 10
            return abs(i - page) <= 2 || rows <= Self.keptRows ? space : nil
        }
    }
}

/// a pager slot, skipped when the pager re-runs with the same `inputs`; it still updates
/// through its own body's observation
private struct PanelSlot<Content: View>: View, Equatable {
    let space: Space
    let inputs: PanelInputs
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("PanelSlot")
            let _ = Bench.tick("PanelSlot \(space.name)")
        #endif
        content()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.space === rhs.space && lhs.inputs == rhs.inputs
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
