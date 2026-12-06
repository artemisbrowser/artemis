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
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .padding(.leading, 10)
                }
            }
        }
    }
}

/// the window's top trailing corner at true size: sidebar rows, and the page card inside its rim
private struct WindowEdgePreview: View {
    let inset: Double
    let ink: Color

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach([0.5, 0.72, 0.6, 0.44], id: \.self) { width in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 4).frame(width: 16, height: 16)
                        Capsule().frame(width: 120 * width, height: 7)
                    }
                }
                Spacer()
            }
            .foregroundStyle(ink.opacity(0.55))
            .padding(.leading, 16)
            .padding(.top, 18)
            .frame(width: 180, alignment: .leading)
            // as in the browser: flush, the card rounds only its sidebar side
            let radius = WindowChrome.cardRadius(inset: inset)
            let near = radius == 0 ? WindowChrome.outerWindowRadius : radius
            UnevenRoundedRectangle(
                topLeadingRadius: near, bottomLeadingRadius: near,
                bottomTrailingRadius: radius, topTrailingRadius: radius, style: .continuous)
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
    @AppStorage(FullTextIndex.enabledKey) private var indexPageText = false
    @State private var isEditingBangs = false
    @State private var indexStatus: String?

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Shortcuts", info: "Each profile picks its own search engine, in Profiles.") {
                SettingsPlainRow(
                    title: "Bangs",
                    info: "Typing “!yt cats” searches YouTube directly. \(Bangs.builtin.count) bangs are built in and DuckDuckGo handles the rest."
                ) {
                    Button("Custom…") { isEditingBangs = true }
                        .disabled(!bangsEnabled)
                    Toggle("Bangs", isOn: $bangsEnabled.undoable("Bangs"))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                .settingsAnchor(.bangs)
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
                            for profile in tabManager.profiles { await profile.pageIndex.clear() }
                            await refreshIndexStatus()
                        }
                    }
                    .disabled(indexStatus == nil)
                }
                .monospacedDigit()
                .settingsAnchor(.eraseIndex)
            }
        }
        .task { await refreshIndexStatus() }
        .sheet(isPresented: $isEditingBangs) { CustomBangsEditor() }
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
            : "\(pages.formatted()) pages indexed, "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// how the sidebar behaves: revealing it from the window edge, and sliding between spaces
struct SidebarSettings: View {
    @AppStorage("sidebarRevealDelay") private var sidebarRevealDelay = 100.0
    @AppStorage("sidebarHoverAreaWidth") private var sidebarHoverAreaWidth = 8.0
    @AppStorage("sidebarRevealDuration") private var sidebarRevealDuration = 0.2
    @AppStorage("spaceTransitionDuration") private var spaceTransitionDuration = 0.2
    @AppStorage(WindowChrome.sidebarOnRightKey) private var sidebarOnRight = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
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
            }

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
                    range: 2...40, step: 1, standard: 8, ends: ("Narrow", "Wide"))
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
    @AppStorage(TabManager.lazyBackgroundTabsKey) private var lazyBackgroundTabs = false
    @AppStorage(TabManager.hibernateAfterMinutesKey) private var hibernateAfterMinutes =
        TabManager.defaultHibernateAfterMinutes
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

                Picker(selection: $lazyBackgroundTabs.undoable("Background Tab Loading")) {
                    Text("Load in background").tag(false)
                    Text("Load when clicked").tag(true)
                } label: {
                    InfoLabel(
                        "Background tabs",
                        info: "Links opened in the background with middle-click or ⌘-click can load immediately or wait until clicked.")
                }
                .settingsAnchor(.backgroundTabLoading)
            }

            SettingsCard(title: "Pinned Tabs", info: "How long unpinned tabs stay before archiving is set per profile.") {
                SettingsToggle(
                    title: "Open other sites in Peek",
                    info: "A link to another site from a favourite or pinned tab opens in Peek. The tab stays on its page.",
                    isOn: $pinnedLinksPeek.undoable("Other Sites in Peek"))
                .settingsAnchor(.pinnedLinksPeek)

                SettingsPopUp(
                    title: "When separating",
                    info: "⌘-click an off-anchor pinned tab's favicon to split it in two. This picks which one keeps the pinned slot.",
                    selection: $pinnedSeparationKeepRaw.undoable("Pinned Separation"),
                    options: PinnedSeparationKeep.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.pinnedSeparation)

                SettingsPopUp(
                    title: "Split-off tab goes to",
                    selection: $pinnedSeparationDestinationRaw.undoable("Split-Off Tab Destination"),
                    options: PinnedSeparationDestination.allCases.map { ($0.rawValue, $0.label) })
                .settingsAnchor(.splitOffDestination)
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
                    info: "A sleeping tab frees its memory and comes back as you left it. Pinned tabs, favourites and tabs on screen or playing media never sleep.",
                    selection: $hibernateAfterMinutes.undoable("Tab Sleep"),
                    options: [0.0, 5, 15, 30, 60, 180].map { ($0, sleepLabel(for: $0)) })
                .settingsAnchor(.tabSleep)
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
                    info: "New splits start linked, so a link clicked in one pane opens in the next. Change it per pane with the link button.",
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
                RoundedRectangle(cornerRadius: 10)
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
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

/// bangs of your own, which win over the built-in table when the trigger clashes
private struct CustomBangsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var bangs: [Bang] = Bangs.custom
    @State private var trigger = ""
    @State private var name = ""
    @State private var template = ""

    /// the trigger as stored: lowercased, without its `!`
    private var key: String {
        trigger.lowercased().trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "!"))
    }

    /// a trigger is one word, since the bar splits what you type on spaces, and the
    /// destination is a web address
    private var canAdd: Bool {
        let scheme = URL(string: template.replacingOccurrences(of: "{q}", with: "x"))?.scheme?.lowercased()
        return !key.isEmpty && !key.contains(where: \.isWhitespace) && !name.isEmpty
            && template.contains("{q}") && (scheme == "http" || scheme == "https")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Bangs")
                .font(.headline)

            Table(bangs) {
                TableColumn("Bang") { Text("!" + $0.trigger).monospaced() }
                    .width(90)
                TableColumn("Name", value: \.name)
                TableColumn("Destination", value: \.template)
                TableColumn("") { bang in
                    Button("Remove") { remove(bang) }
                        .buttonStyle(.link)
                }
                .width(70)
            }
            .frame(minHeight: 200)

            HStack {
                TextField("trigger", text: $trigger).frame(width: 80)
                TextField("Name", text: $name).frame(width: 140)
                TextField("https://example.com/search?q={q}", text: $template)
                Button("Add", action: add).disabled(!canAdd)
            }

            Text("{q} is where the rest of what you type goes.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private func add() {
        guard canAdd else { return }
        bangs.removeAll { $0.trigger == key }
        bangs.append(Bang(trigger: key, name: name, template: template))
        Bangs.setCustom(bangs)
        trigger = ""
        name = ""
        template = ""
    }

    private func remove(_ bang: Bang) {
        bangs.removeAll { $0.trigger == bang.trigger }
        Bangs.setCustom(bangs)
    }
}
