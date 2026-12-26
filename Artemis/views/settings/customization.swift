// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// how Artemis looks: the window, the icon, and the sidebar's contents
struct AppearanceSettings: View {
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    @AppStorage(AppIconChoice.storageKey) private var appIconRaw = AppIconChoice.bundled.rawValue
    @AppStorage(HomeEgg.unlockedKey) private var homeUnlocked = false

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Window") {
                SettingsStage(height: 170) { ink in WindowEdgePreview(inset: edgeInset, ink: ink) }
                SettingsSliderRow(
                    title: "Edge thickness",
                    info: "How much window shows around the page. At zero the page fills the whole window.",
                    chip: edgeInset == 0 ? "None" : "\(Int(edgeInset)) pt",
                    value: $edgeInset.undoable("Edge Thickness"),
                    range: WindowChrome.range, step: 1, standard: WindowChrome.defaultEdgeInset, ends: ("None", "Thick"))
                .settingsAnchor(.edgeThickness)
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsCard(title: "App Icon", info: "Sets the icon shown in the Dock, ⌘Tab and Finder.") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 10) {
                        ForEach(AppIconChoice.allCases) { choice in
                            if choice == .home && !homeUnlocked {
                                LockedIconTile()
                            } else {
                                AppIconTile(
                                    choice: choice, isSelected: appIconRaw == choice.rawValue,
                                    isFetching: AppIconAddons.shared.fetching.contains(choice)
                                ) {
                                    AppIconAddons.shared.pick(choice) {
                                        Binding(get: { appIconRaw }, set: { appIconRaw = $0; AppIconChoice.apply() })
                                            .undoable("App Icon").wrappedValue = choice.rawValue
                                    }
                                }
                            }
                        }
                    }
                    .settingsAnchor(.appIcon)
                }
                if let failed = AppIconAddons.shared.failed {
                    Text("Couldn't download \(failed.label). Check your connection and try again.")
                        .font(.subheadline)
                        .foregroundStyle(.error)
                        .padding(.leading, 10)
                }
            }
        }
    }
}

/// the window's top trailing corner at true size: sidebar rows, and the page card inside its rim
struct WindowEdgePreview: View {
    let inset: Double
    let ink: Color

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach([0.5, 0.72, 0.6, 0.44], id: \.self) { width in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous).frame(width: 16, height: 16)
                        Capsule().frame(width: 120 * width, height: 7)
                    }
                }
                Spacer()
            }
            .foregroundStyle(ink.opacity(0.55))
            .padding(.leading, 16)
            .padding(.top, 18)
            .frame(width: 180, alignment: .leading)
            // as in the browser: flush, the card wears the window's corners, which here are the stage's
            let radius = WindowChrome.cardRadius(inset: inset)
            let near = radius == 0 ? WindowChrome.outerWindowRadius : radius
            let far = radius == 0 ? Radius.card : radius
            UnevenRoundedRectangle(
                topLeadingRadius: near, bottomLeadingRadius: near,
                bottomTrailingRadius: far, topTrailingRadius: far, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .padding(.vertical, inset)
                .padding(.trailing, inset)
        }
        .accessibilityHidden(true)
    }
}

/// what the address bar does beyond its profile's search engine: bangs, and
/// searching the text of pages you've read
struct SearchSettings: View {
    @Environment(TabManager.self) private var tabManager
    @AppStorage(Bangs.enabledKey) private var bangsEnabled = true
    @AppStorage(WebAnswers.enabledKey) private var answersFromWeb = true
    @AppStorage(FullTextIndex.enabledKey) private var indexPageText = false
    @AppStorage(ScopeLayout.key) private var scopeLayout = ScopeLayout.ring
    @AppStorage(ScopeHold.openedKey) private var holdAfterOpening = ScopeHold.short
    @AppStorage(ScopeHold.pressedKey) private var holdWhileOpen = ScopeHold.now
    @AppStorage(TabManager.preloadsTopHitKey) private var preloadsTopHit = TabManager.preloadsTopHitDefault
    @State private var isEditingEngines = false
    @State private var indexStatus: String?
    private static let holds: [(ScopeHold, String)] = [
        (.off, "Off"), (.now, "Straight away"), (.short, "Short delay"), (.long, "Long delay"),
    ]

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Shortcuts", info: "Each profile picks its own search engine, in Profiles.") {
                SettingsToggle(
                    title: "Bangs",
                    info: "Typing “!yt cats” searches YouTube directly. \(Bangs.builtin.count) bangs are built in and DuckDuckGo handles the rest.",
                    isOn: $bangsEnabled.undoable("Bangs")
                )
                .settingsAnchor(.bangs)
                SettingsPlainRow(
                    title: "Custom search engines",
                    info: "Add your own, like a self-hosted SearXNG. Each gets a bang, and can be a profile's search engine."
                ) {
                    Button("Edit…") { isEditingEngines = true }
                }
                .settingsAnchor(.customSearchEngines)
                SettingsTiles(
                    title: "Scopes",
                    info: "Where holding ⌘ in the command bar spreads Tabs, History, Actions and Spaces.",
                    selection: $scopeLayout.undoable("Scopes"),
                    options: ScopeLayout.allCases.map { ($0, $0.label) },
                    picture: CommandBar.ScopePicture.size
                ) { CommandBar.ScopePicture(layout: $0) }
                .settingsAnchor(.scopeLayout)
                SettingsPopUp(
                    title: "Hold ⌘ after ⌘T",
                    info: "Shows Tabs, History, Actions and Spaces when you open the command bar and keep ⌘ down.",
                    selection: $holdAfterOpening.undoable("Hold ⌘ After ⌘T"),
                    options: Self.holds)
                .settingsAnchor(.scopesAfterOpening)
                SettingsPopUp(
                    title: "Hold ⌘ in the command bar",
                    info: "Shows Tabs, History, Actions and Spaces when you press ⌘ with the command bar open. A shortcut such as ⌘C puts them away.",
                    selection: $holdWhileOpen.undoable("Hold ⌘ in the Command Bar"),
                    options: Self.holds)
                .settingsAnchor(.scopesWhileOpen)
                SettingsToggle(
                    title: "Preload top hit",
                    info: "Starts loading the site the command bar fills in while you type. The site sees that load even if you don't press Return. Never in incognito or Low Power Mode.",
                    isOn: $preloadsTopHit.undoable("Preload Top Hit"))
                .settingsAnchor(.preloadTopHit)
            }

            SettingsCard(title: "Answers") {
                SettingsToggle(
                    title: "Instant answers from the web",
                    info: "Looks up weather, air quality, currency, flights, places, people and Wikipedia when you ask, never in incognito. With search engine suggestions on, short searches can go to Wikipedia too. Weather with no place uses the last one, or your time zone's city. Sums, units, times and definitions stay on this Mac.",
                    isOn: $answersFromWeb.undoable("Instant Answers"))
                .settingsAnchor(.instantAnswers)
            }

            SettingsCard(title: "Page Contents") {
                SettingsToggle(
                    title: "Index pages I visit",
                    info: "Lets the command bar search the text of pages you've read. Each profile has its own index on this Mac, and incognito pages are skipped.",
                    isOn: $indexPageText.undoable("Page Index"))
                .settingsAnchor(.indexPageText)
                SettingsPlainRow(title: indexStatus ?? "") {
                    Button("Erase Index", role: .destructive) {
                        Task {
                            var isErased = true
                            for profile in tabManager.profiles where await !profile.pageIndex.clear() { isErased = false }
                            await refreshIndexStatus()
                            if !isErased { indexStatus = PrivacyCleaner.outcome(of: .pageText, at: .now, keepsCopy: false) }
                        }
                    }
                    .disabled(indexStatus == nil)
                }
                .monospacedDigit()
                .settingsAnchor(.eraseIndex)
            }
        }
        .task { await refreshIndexStatus() }
        .sheet(isPresented: $isEditingEngines) { SearchEnginesEditor(tabManager: tabManager) }
    }

    private func refreshIndexStatus() async {
        var pages = 0
        var bytes = 0
        for profile in tabManager.profiles {
            pages += await profile.pageIndex.count()
            bytes += await profile.pageIndex.sizeOnDisk()
        }
        indexStatus =
            pages == 0
            ? "Nothing indexed yet."
            : "\(ImportModel.count(pages, "page")) indexed, "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// how the sidebar behaves: revealing it from the window edge, and sliding between spaces
struct SidebarSettings: View {
    @AppStorage("sidebarRevealDelay") private var sidebarRevealDelay = 100.0
    @AppStorage("sidebarHoverAreaWidth") private var sidebarHoverAreaWidth = WindowChrome.defaultHoverArea
    @AppStorage("sidebarRevealDuration") private var sidebarRevealDuration = 0.2
    @AppStorage("spaceTransitionDuration") private var spaceTransitionDuration = 0.2
    @AppStorage(SpaceHeaderStyle.storageKey) private var spaceHeader = SpaceHeaderStyle.name
    @AppStorage(WindowChrome.sidebarOnRightKey) private var sidebarOnRight = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
    @AppStorage(EssentialsGridMath.inFoursKey) private var favouritesInFours = false
    @AppStorage(SidebarResizeHandle.stepsKey) private var resizesInSteps = false
    @AppStorage(PageBlur.enabledKey) private var blursPage = false
    @AppStorage(PageBlur.edgeDrag.key) private var blursEdgeDrag = true
    @AppStorage(PageBlur.sidebarSlide.key) private var blursSidebarSlide = true
    @AppStorage(PageBlur.panelSlide.key) private var blursPanelSlide = true
    @AppStorage(FolderPeekDetail.storageKey) private var folderPeekDetailRaw = FolderPeekDetail.none.rawValue
    @AppStorage(FolderTabCount.storageKey) private var folderTabCountRaw = FolderTabCount.count.rawValue
    @State private var focus = SidebarPreviewFocus.layout

    var body: some View {
        let layout = TabLayout.binding(onTop: $storedTabsOnTop, onRight: $sidebarOnRight)
        LivePreviewPage(title: focus.title, subtitle: focus.subtitle) {
            SidebarLivePreview(
                focus: focus, layout: layout.wrappedValue, delay: sidebarRevealDelay / 1000,
                hoverWidth: sidebarHoverAreaWidth, revealDuration: sidebarRevealDuration,
                switchDuration: spaceTransitionDuration,
                secondLine: FolderPeekDetail(rawValue: folderPeekDetailRaw) ?? .none,
                tabCount: FolderTabCount(rawValue: folderTabCountRaw) ?? .count)
        } settings: {
            settings(layout)
        }
    }

    private func settings(_ layout: Binding<TabLayout>) -> some View {
        SettingsPage {
            SettingsCard(title: "Layout") {
                SettingsTiles(
                    title: "Tabs",
                    info: WindowChrome.offersTop
                        ? "A sidebar on the left or right, or a tab bar along the top."
                        : "A sidebar on the left or right.",
                    selection: layout.undoable("Tabs"),
                    options: TabLayout.offered.map { ($0, $0.title) }
                ) { option in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .frame(width: option == .top ? 44 : 12, height: option == .top ? 7 : 26)
                        .frame(
                            width: 44, height: 26,
                            alignment: option == .top ? .top : option == .right ? .trailing : .leading)
                }
                .settingsAnchor(.tabLayout)
                .onHover { if $0 { focus = .tabs } }

                SettingsTiles(
                    title: "Favourites",
                    info: "Even rows share the favourites out. Rows of four fill up from the top and leave the rest to the last row.",
                    selection: $favouritesInFours.undoable("Favourites"),
                    options: [(false, "Even rows"), (true, "Rows of four")]
                ) { inFours in
                    VStack(spacing: 3) {
                        ForEach(inFours ? [4, 1] : [3, 2], id: \.self) { count in
                            HStack(spacing: 3) {
                                ForEach(0..<count, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                }
                            }
                        }
                    }
                    .frame(width: 44, height: 26)
                }
                .settingsAnchor(.favouriteRows)
                .onHover { if $0 { focus = .layout } }
            }

            SettingsCard(title: "Resizing") {
                SettingsToggle(
                    title: "Resize the sidebar in steps",
                    info: "The sidebar and the agent panel move \(Int(SidebarResizeHandle.step)) pt at a time as you drag their edge. "
                        + "Hold ⇧ to drag the other way: in steps while this is off, smoothly while it's on.",
                    isOn: $resizesInSteps.undoable("Resize in Steps"))
                .settingsAnchor(.resizeSteps)

                SettingsToggle(
                    title: "Blur the page while it changes size",
                    info: "The page holds still under a blurred picture of itself, then takes its new size in one go.",
                    isOn: $blursPage.undoable("Page Blur"))
                .settingsAnchor(.pageBlur)

                if blursPage {
                    SettingsToggle(title: "Dragging an edge", isOn: $blursEdgeDrag.undoable("Blur on Drag"))
                        .settingsAnchor(.pageBlurDrag)
                    SettingsToggle(
                        title: "Hiding or showing the sidebar", isOn: $blursSidebarSlide.undoable("Blur with the Sidebar"))
                    .settingsAnchor(.pageBlurSidebar)
                    SettingsToggle(
                        title: "Opening or closing the agent panel", isOn: $blursPanelSlide.undoable("Blur with the Agent Panel"))
                    .settingsAnchor(.pageBlurPanel)
                }
            }
            .onHover { if $0 { focus = .resizing } }

            SettingsCard(title: "Reveal") {
                SettingsSliderRow(
                    title: "Reveal delay",
                    info: "How long the pointer rests on the window edge before a hidden sidebar peeks.",
                    chip: "\(Int(sidebarRevealDelay)) ms",
                    value: $sidebarRevealDelay.undoable("Reveal Delay"),
                    range: 0...600, step: 25, standard: 100, ends: ("Fast", "Slow"))
                .settingsAnchor(.revealDelay)
                .onHover { if $0 { focus = .revealDelay } }

                SettingsSliderRow(
                    title: "Hover area",
                    info: "The strip along the window edge that reveals the sidebar.",
                    chip: "\(Int(sidebarHoverAreaWidth)) pt",
                    value: $sidebarHoverAreaWidth.undoable("Hover Area"),
                    range: 2...40, step: 1, standard: WindowChrome.defaultHoverArea, ends: ("Narrow", "Wide"))
                .settingsAnchor(.hoverArea)
                .onHover { if $0 { focus = .hoverArea } }

                // whole milliseconds: a 0.05 s step doesn't divide the range evenly in floating point
                SettingsSliderRow(
                    title: "Reveal speed",
                    info: "How long the sidebar takes to slide in.",
                    chip: "\(Int(sidebarRevealDuration * 1000)) ms",
                    value: Binding(
                        get: { sidebarRevealDuration * 1000 },
                        set: { sidebarRevealDuration = $0 / 1000 }
                    ).undoable("Reveal Speed"),
                    range: 100...600, step: 50, standard: 200, ends: ("Fast", "Slow"))
                .settingsAnchor(.revealSpeed)
                .onHover { if $0 { focus = .revealSpeed } }
            }

            SettingsCard(title: "Spaces") {
                SettingsSliderRow(
                    title: "Switching speed",
                    info: "How long the tab list takes to slide when you switch spaces.",
                    chip: "\(Int(spaceTransitionDuration * 1000)) ms",
                    value: Binding(
                        get: { spaceTransitionDuration * 1000 },
                        set: { spaceTransitionDuration = $0 / 1000 }
                    ).undoable("Switching Speed"),
                    range: 0...800, step: 50, standard: 200, ends: ("Fast", "Slow"))
                .settingsAnchor(.spaceSwitchSpeed)
                .onHover { if $0 { focus = .switching } }

                SettingsPopUp(
                    title: "Space header",
                    info: "Above a space's tabs: its name, a line, or nothing. Edit Space… and Hide Pinned Tabs are also on the sidebar's right-click menu.",
                    selection: $spaceHeader.undoable("Space Header"),
                    options: SpaceHeaderStyle.allCases.map { ($0, $0.label) })
                .settingsAnchor(.spaceHeader)
                .onHover { if $0 { focus = .header } }
            }

            SettingsCard(title: "Folders") {
                SettingsPopUp(
                    title: "Second line",
                    info: "What each tab shows under its title when you hover a closed folder.",
                    selection: $folderPeekDetailRaw.undoable("Folder Second Line"),
                    options: FolderPeekDetail.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.folderSecondLine)
                .onHover { if $0 { focus = .secondLine } }

                SettingsPopUp(
                    title: "Tab count",
                    info: "How a folder shows the number of tabs it holds at the end of its header row.",
                    selection: $folderTabCountRaw.undoable("Folder Tab Count"),
                    options: FolderTabCount.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.folderTabCount)
                .onHover { if $0 { focus = .tabCount } }
            }
        }
    }
}

/// pinned tabs, their hover cards, and split view
struct TabsSettings: View {
    @AppStorage(PinnedSeparationKeep.storageKey) private var pinnedSeparationKeepRaw = PinnedSeparationKeep.pinnedStays.rawValue
    @AppStorage(PinnedSeparationDestination.storageKey) private var pinnedSeparationDestinationRaw = PinnedSeparationDestination.todayBottom.rawValue
    @AppStorage(TabManager.pinnedLinksPeekKey) private var pinnedLinksPeek = true
    @AppStorage(SplitOrientation.defaultKey) private var defaultSplitOrientationRaw = SplitOrientation.columns.rawValue
    @AppStorage("dimInactivePanes") private var dimInactivePanes = false
    @AppStorage(SplitGap.matchesEdgeKey) private var splitGapMatchesEdge = true
    @AppStorage(SplitGap.customKey) private var splitGap = SplitGap.defaultCustom
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    @AppStorage("autoResizeSplitOnDrag") private var autoResizeSplitOnDrag = true
    @AppStorage(PaneGrip.holdKey) private var paneHold = PaneGrip.defaultHold
    @AppStorage(SplitGap.innerCornersKey) private var splitInnerCorners = true
    @AppStorage("defaultSplitLinked") private var defaultSplitLinked = false
    @AppStorage("showSplitDropGuides") private var showSplitDropGuides = true
    @AppStorage(TabPreviewCard.enabledKey) private var showsPreviews = true
    @AppStorage(TabManager.newTabOpensPageKey) private var newTabOpensPage = false
    @AppStorage(Space.foldKeepsAwakeKey) private var foldKeepsAwake = false
    @AppStorage(TabManager.hibernateAfterMinutesKey) private var hibernateAfterMinutes =
        TabManager.defaultHibernateAfterMinutes
    @AppStorage(TabRow.marksAsleepKey) private var marksSleepingTabs = false
    @AppStorage(WindowChrome.sidebarOnRightKey) private var sidebarOnRight = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
    let section: TabsSection
    @State private var splitFocus = SplitPreviewFocus.direction

    var body: some View {
        Group {
            switch section {
            case .tabs: tabs
            case .split:
                LivePreviewPage(title: splitFocus.title, subtitle: splitFocus.subtitle) {
                    SidebarLivePreview(
                        layout: TabLayout(onTop: storedTabsOnTop, onRight: sidebarOnRight),
                        split: SplitStage(
                            focus: splitFocus, stacked: defaultSplitOrientationRaw == SplitOrientation.rows.rawValue,
                            gap: splitGapMatchesEdge ? edgeInset : splitGap, innerCorners: splitInnerCorners,
                            hold: paneHold / 1000, autoResize: autoResizeSplitOnDrag, dims: dimInactivePanes,
                            linked: defaultSplitLinked, guides: showSplitDropGuides))
                } settings: {
                    split
                }
            }
        }
    }

    private var tabs: some View {
        SettingsPage {
            SettingsCard(title: "New Tabs") {
                SettingsToggle(
                    title: "New tabs open a page",
                    info: "⌘T opens a blank page with the address ready to type, instead of the search bar. An extension's new tab page shows there when one is on.",
                    isOn: $newTabOpensPage.undoable("New Tab Page"))
                .settingsAnchor(.newTabPage)
            }

            SettingsCard(title: "Pinned Tabs", info: "How long unpinned tabs stay before archiving is set per profile.") {
                SettingsToggle(
                    title: "Open other sites in Peek",
                    info: "A link to another site from a favourite or pinned tab opens in Peek. The tab stays on its page.",
                    isOn: $pinnedLinksPeek.undoable("Other Sites in Peek"))
                .settingsAnchor(.pinnedLinksPeek)

                SettingsPopUp(
                    title: "When separating",
                    info: "⌘-click the icon of a pinned tab that has left its page to separate the two. This picks which one stays pinned.",
                    selection: $pinnedSeparationKeepRaw.undoable("Pinned Separation"),
                    options: PinnedSeparationKeep.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.pinnedSeparation)

                SettingsPopUp(
                    title: "Separated tab goes to",
                    selection: $pinnedSeparationDestinationRaw.undoable("Separated Tab Destination"),
                    options: PinnedSeparationDestination.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.splitOffDestination)

                SettingsToggle(
                    title: "Folding hides only sleeping pins",
                    info: "Folding the pinned section leaves pins with an open page in view, and ⌘1–8 count the pins you see.",
                    isOn: $foldKeepsAwake.undoable("Folding Hides Only Sleeping Pins"))
                .settingsAnchor(.pinnedFoldKeepsAwake)
            }

            SettingsCard(title: "Previews") {
                SettingsToggle(
                    title: "Show previews",
                    info: "Rest the pointer on a pinned tab or favourite to see what's new there. Nothing is fetched in incognito or locked spaces.",
                    isOn: $showsPreviews.undoable("Previews"))
                .settingsAnchor(.tabPreviews)
                ForEach(TabPreviewCard.Kind.allCases) { kind in
                    PreviewKindToggle(kind: kind)
                        .disabled(!showsPreviews)
                        .settingsAnchor(kind == TabPreviewCard.Kind.allCases.first ? .previewSites : nil)
                }
            }

            SettingsCard(title: "Memory") {
                SettingsPopUp(
                    title: "Sleep tabs after",
                    info: "A sleeping tab frees its memory and comes back as you left it. Tabs on screen or playing media never sleep, and pinned tabs stay awake while their space is showing.",
                    selection: $hibernateAfterMinutes.undoable("Tab Sleep"),
                    options: [0.0, 5, 15, 30, 60, 180].map { ($0, sleepLabel(for: $0)) })
                .settingsAnchor(.tabSleep)

                SettingsToggle(
                    title: "Mark sleeping tabs",
                    info: "Dims tabs that are asleep or not opened yet, and marks them with a moon.",
                    isOn: $marksSleepingTabs.undoable("Mark Sleeping Tabs"))
                .settingsAnchor(.sleepingTabsLook)
            }
        }
    }

    private var split: some View {
        SettingsPage {
            SettingsCard(title: "Layout") {
                SettingsTiles(
                    title: "New splits open",
                    info: "Hold the top of a pane to move it somewhere else later.",
                    selection: $defaultSplitOrientationRaw.undoable("Split Direction"),
                    options: SplitOrientation.allCases.map { ($0.rawValue, $0.label) }
                ) { option in
                    let stacked = option == SplitOrientation.rows.rawValue
                    let layout = stacked ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
                    layout {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    }
                    .frame(width: 44, height: 26)
                }
                .settingsAnchor(.splitDirection)
                .onHover { if $0 { splitFocus = .direction } }

                SettingsToggle(
                    title: "Match edge thickness",
                    info: "Panes sit as far apart as the window's edge is thick. Turn it off to set the gap yourself.",
                    isOn: $splitGapMatchesEdge.undoable("Match Edge Thickness"))
                .settingsAnchor(.splitGapMatchesEdge)
                .onHover { if $0 { splitFocus = .gap } }

                if !splitGapMatchesEdge {
                    SettingsSliderRow(
                        title: "Pane gap",
                        info: "The space between panes. At zero they touch, and the seam between them still resizes.",
                        chip: splitGap == 0 ? "None" : "\(Int(splitGap)) pt",
                        value: $splitGap.undoable("Pane Gap"),
                        range: SplitGap.range, step: 1, standard: SplitGap.defaultCustom, ends: ("None", "Wide"))
                    .settingsAnchor(.splitGap)
                    .onHover { if $0 { splitFocus = .gap } }
                }

                SettingsToggle(
                    title: "Round inner corners",
                    info: "Round the corners where panes meet. Turn it off and the split reads as one card with flat seams.",
                    isOn: $splitInnerCorners.undoable("Round Inner Corners"))
                .settingsAnchor(.splitInnerCorners)
                .onHover { if $0 { splitFocus = .corners } }
            }

            SettingsCard(title: "Moving") {
                SettingsSliderRow(
                    title: "Hold to move a pane",
                    info: "Hold the top of a pane this long to pick it up and move it. A quicker drag moves the window.",
                    chip: "\(Int(paneHold)) ms",
                    value: $paneHold.undoable("Hold to Move a Pane"),
                    range: PaneGrip.holdRange, step: 50, standard: PaneGrip.defaultHold, ends: ("Quick", "Long"))
                .settingsAnchor(.paneHold)
                .onHover { if $0 { splitFocus = .hold } }

                SettingsToggle(
                    title: "Auto-resize panes",
                    info: "Rearranging panes evens out their sizes. Turn it off to keep the sizes you set by hand.",
                    isOn: $autoResizeSplitOnDrag.undoable("Auto-Resize Panes"))
                .settingsAnchor(.autoResizePanes)
                .onHover { if $0 { splitFocus = .autoResize } }

                SettingsToggle(
                    title: "Drop guides",
                    info: "Shows where to drop a pane for each split direction while you drag it.",
                    isOn: $showSplitDropGuides.undoable("Drop Guides"))
                .settingsAnchor(.dropGuides)
                .onHover { if $0 { splitFocus = .guides } }
            }

            SettingsCard(title: "Panes") {
                SettingsToggle(title: "Dim inactive panes", isOn: $dimInactivePanes.undoable("Dim Inactive Panes"))
                    .settingsAnchor(.dimInactivePanes)
                    .onHover { if $0 { splitFocus = .dim } }

                SettingsToggle(
                    title: "Open links in the next pane",
                    info: "New splits start linked, so a link clicked in one pane opens in the next. Right-click a page in a split to link or unlink just that one.",
                    isOn: $defaultSplitLinked.undoable("Linked Splits"))
                .settingsAnchor(.linkedSplits)
                .onHover { if $0 { splitFocus = .linked } }
            }
        }
    }
    private func sleepLabel(for minutes: Double) -> String {
        switch minutes {
        case 0: return "Never"
        case ..<60: return "\(Int(minutes)) minutes"
        case 60: return "1 hour"
        default: return "\(Int(minutes / 60)) hours"
        }
    }
}

/// the Tabs page's two halves, switched from the toolbar
enum TabsSection: Hashable { case tabs, split }

/// one site's switch under Previews, on until turned off
private struct PreviewKindToggle: View {
    let kind: TabPreviewCard.Kind
    @AppStorage private var isOn: Bool

    init(kind: TabPreviewCard.Kind) {
        self.kind = kind
        _isOn = AppStorage(wrappedValue: true, kind.storageKey)
    }

    var body: some View {
        SettingsToggle(title: kind.label, info: info, isOn: $isOn.undoable("\(kind.label) Previews"))
    }

    private var info: String {
        switch kind {
        case .gmail: "Your newest unread emails, read with this profile's Gmail sign-in."
        case .icloudMail: "Your newest unread emails, read with this profile's iCloud sign-in."
        case .webmail: "Yahoo, AOL, Proton, HEY and Fastmail read with this profile's sign-in. Zoho shows its count while its tab is open."
        case .outlook: "Your newest unread emails, read from your Outlook tab's own page. Works where a school or work account blocks mail apps."
        case .github: "A repository's latest open issues and pull requests."
        case .recentPages: "Pages you visited lately on Notion, Linear, Figma and Confluence."
        case .notifications: "The last notifications a pinned site sent you."
        }
    }
}

private struct AppIconTile: View {
    let choice: AppIconChoice
    let isSelected: Bool
    let isFetching: Bool
    let select: () -> Void
    /// concentric with the icon's plate: its 215/1024 corner, 100/1024 inside the 64 pt frame, plus the padding
    private static let corner: CGFloat = (215 + 100) * 64 / 1024 + 6

    var body: some View {
        Button(action: select) {
            VStack(spacing: 4) {
                if let image = choice.image(dark: AppIconChoice.iconsAreDark) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                        .opacity(isFetching ? 0.4 : 1)
                        .overlay { if isFetching { ProgressView().controlSize(.small) } }
                }
                Text(choice.label)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct LockedIconTile: View {
    var body: some View {
        VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(.quaternary)
                .overlay(Image(systemName: "lock.fill").font(.title3).foregroundStyle(.secondary))
                .frame(width: 50, height: 50)
                .frame(width: 64, height: 64)
            Text("Locked")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .tooltip("Visit artemisbrowser.app in Artemis to unlock")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Locked icon. Visit artemisbrowser.app in Artemis to unlock")
    }
}

/// search engines of your own. each is a bang, which wins over a built-in one with its trigger,
/// and can be a profile's search engine
struct SearchEnginesEditor: View {
    enum Form: Hashable { case new, edit(Bang) }

    let tabManager: TabManager
    /// the form in place of the list
    @State private var form: Form?
    @Environment(\.dismiss) private var dismiss
    @State private var bangs: [Bang] = Bangs.custom

    init(tabManager: TabManager, form: Form? = nil) {
        self.tabManager = tabManager
        _form = State(initialValue: form)
    }

    private var profile: Profile { tabManager.currentProfile }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let form {
                let editing: Bang? = if case .edit(let bang) = form { bang } else { nil }
                SearchEngineForm(editing: editing) { saved in
                    if let saved { save(saved, over: editing?.trigger) }
                    self.form = nil
                }
                .transition(.opacity)
            } else {
                list.transition(.opacity)
            }
        }
        .padding(20)
        .frame(width: 460)
        .animation(Motion.pop, value: form)
        .animation(Motion.pop, value: bangs)
    }

    @ViewBuilder private var list: some View {
        HStack(spacing: 6) {
            Text("Custom Search Engines").font(.title3.weight(.bold))
            InfoButton("Each gets a bang, and can be a profile's search engine. Yours win over a built-in bang with the same letters.")
            Spacer()
            if !bangs.isEmpty {
                Button("Add", systemImage: "plus") { form = .new }.buttonStyle(.glass)
            }
        }
        if bangs.isEmpty {
            SettingsCard {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle.weight(.light))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 4)
                    Text("No custom engines").font(.body.weight(.semibold))
                    Text("Add your own, like a self-hosted SearXNG.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Add Search Engine") { form = .new }
                        .buttonStyle(.glassProminent)
                        .padding(.top, 10)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
        } else {
            let card = SettingsCard {
                ForEach(bangs) { bang in
                    SearchEngineRow(
                        bang: bang, profile: profile.name, isDefault: profile.searchEngine == .bang(bang.trigger),
                        makeDefault: { profile.searchEngine = .bang(bang.trigger) }, edit: { form = .edit(bang) },
                        remove: { remove(bang) })
                }
            }
            if bangs.count > 6 { ScrollView { card }.frame(height: 330) } else { card }
        }
        HStack {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save(_ bang: Bang, over replaced: String?) {
        let place = bangs.firstIndex { $0.trigger == replaced } ?? bangs.count
        bangs.removeAll { $0.trigger == replaced || $0.trigger == bang.trigger }
        bangs.insert(bang, at: min(place, bangs.count))
        Bangs.setCustom(bangs)
        if let replaced, replaced != bang.trigger { repoint(replaced, to: .bang(bang.trigger)) }
    }

    private func remove(_ bang: Bang) {
        bangs.removeAll { $0.trigger == bang.trigger }
        Bangs.setCustom(bangs)
        repoint(bang.trigger, to: .duckduckgo)
    }

    /// profiles searching with a bang that was renamed or removed
    private func repoint(_ trigger: String, to engine: SearchEngine) {
        for profile in tabManager.profiles where profile.searchEngine == .bang(trigger) { profile.searchEngine = engine }
    }
}

/// one engine: its site's icon, name and host, its bang as a keycap, and its actions under the pointer
private struct SearchEngineRow: View {
    let bang: Bang
    let profile: String
    let isDefault: Bool
    let makeDefault: () -> Void
    let edit: () -> Void
    let remove: () -> Void
    @State private var isHovering = false
    @State private var confirmsRemove = false

    private var host: String {
        URL(string: bang.template.replacingOccurrences(of: "{q}", with: "x"))?.host() ?? bang.template
    }

    var body: some View {
        HStack(spacing: 10) {
            let tile = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            ZStack {
                tile.fill(.background.secondary)
                if let icon = FaviconStore.shared.icon(for: host) {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().padding(5)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            .overlay(tile.strokeBorder(.primary.opacity(0.08)))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(bang.name).font(.body.weight(.semibold)).lineLimit(1)
                    if isDefault {
                        Text("Default")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.15), in: .capsule)
                            .transition(Motion.grow(from: 0.8))
                    }
                }
                Text(host).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                if !isDefault { action("star", "Make Default in \(profile)", makeDefault) }
                action("pencil", "Edit", edit)
                action("trash", "Remove") { confirmsRemove = true }
            }
            .opacity(isHovering || confirmsRemove ? 1 : 0)
            Text("!" + bang.trigger)
                .font(.system(.subheadline, design: .monospaced, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minHeight: 20)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: Radius.glyph, style: .continuous))
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.pop, value: isDefault)
        .contextMenu {
            if !isDefault { Button("Make Default in \(profile)", action: makeDefault) }
            Button("Edit", action: edit)
            Button("Remove", role: .destructive) { confirmsRemove = true }
        }
        .confirmationDialog("Remove \(bang.name)?", isPresented: $confirmsRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("!\(bang.trigger) goes with it. A profile searching with it goes back to DuckDuckGo.")
        }
    }

    private func action(_ symbol: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.callout.weight(.medium))
                .frame(width: 26, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .tooltip(label)
        .accessibilityLabel(label)
    }
}

/// the fields of a new engine, or of one being changed; `done` takes the engine, or nil on Cancel
private struct SearchEngineForm: View {
    let editing: Bang?
    let done: (Bang?) -> Void
    @State private var name: String
    @State private var trigger: String
    @State private var template: String
    @State private var suggest: String

    init(editing: Bang?, done: @escaping (Bang?) -> Void) {
        self.editing = editing
        self.done = done
        let shown = { (address: String?) in (address ?? "").replacingOccurrences(of: "{q}", with: "%s") }
        _name = State(initialValue: editing?.name ?? "")
        _trigger = State(initialValue: editing?.trigger ?? "")
        _template = State(initialValue: shown(editing?.template))
        _suggest = State(initialValue: shown(editing?.suggest))
    }

    var body: some View {
        let draft = Bangs.make(trigger: trigger, name: name, template: template, suggest: suggest)
        let taken = draft.flatMap { Bangs.clash($0.trigger, besides: editing?.trigger) }
        Text(editing == nil ? "New Search Engine" : "Edit Search Engine").font(.title3.weight(.bold))
        SettingsCard {
            field("Name", nil, "SearXNG", $name)
            field("Bang", "Type ! and these letters before a search to use this engine once.", "sx", $trigger)
            field(
                "Search URL", "%s is where what you type goes. http works, for an engine on this Mac or your network.",
                "http://localhost:8080/search?q=%s", $template)
            field(
                "Suggestions",
                "Optional. An address that answers in the OpenSearch format, like SearXNG's /autocompleter?q=%s. "
                    + "Asked only while this is a profile's search engine with suggestions on.",
                "Optional", $suggest)
        }
        HStack {
            if let taken {
                Text("!\(taken.trigger) is \(taken.name).").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { done(nil) }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            Button(editing == nil ? "Add" : "Save") { done(draft) }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(draft == nil || taken != nil)
        }
    }

    private func field(_ title: String, _ info: String?, _ prompt: String, _ text: Binding<String>) -> some View {
        SettingsPlainRow(title: title, info: info) {
            TextField(title, text: text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(width: 270)
        }
    }
}
