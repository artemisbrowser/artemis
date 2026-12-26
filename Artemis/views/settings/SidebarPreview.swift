// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the Sidebar page's setting under the pointer, which the preview above the page acts out
enum SidebarPreviewFocus: Equatable {
    case layout, tabs, resizing, revealDelay, hoverArea, revealSpeed, switching, header, secondLine, tabCount

    var title: String {
        switch self {
        case .layout, .tabs: "Layout"
        case .resizing: "Resizing"
        case .revealDelay, .hoverArea, .revealSpeed: "Reveal"
        case .switching, .header: "Spaces"
        case .secondLine, .tabCount: "Folders"
        }
    }

    var subtitle: String? {
        switch self {
        case .layout, .resizing: nil
        case .tabs: "Tabs"
        case .revealDelay: "Delay"
        case .hoverArea: "Hover area"
        case .revealSpeed: "Speed"
        case .switching: "Switching speed"
        case .header: "Space header"
        case .secondLine: "Second line"
        case .tabCount: "Tab count"
        }
    }

    fileprivate var moves: Bool { self == .revealDelay || self == .revealSpeed || self == .hoverArea || self == .switching }
}

/// a settings page under a pinned live preview: `title` › `subtitle` over it, the settings scrolling beneath a fade
struct LivePreviewPage<Preview: View, Settings: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder var preview: Preview
    @ViewBuilder var settings: Settings

    var body: some View {
        GeometryReader { page in
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Text(title)
                        if let subtitle {
                            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tertiary)
                            Text(subtitle).foregroundStyle(.secondary)
                        }
                    }
                    .font(.title.bold())
                    .frame(maxWidth: .infinity)
                    .animation(Motion.hover, value: [title, subtitle])
                    preview.frame(height: min(max(page.size.height * 0.42, 240), 420))
                }
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 4)
                settings
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                            Color.black
                        }
                    }
            }
        }
    }
}

/// the Tabs page's split setting under the pointer, which the staged window acts out
enum SplitPreviewFocus: Equatable {
    case direction, gap, corners, hold, autoResize, dim, linked, guides

    var title: String {
        switch self {
        case .direction, .gap, .corners: "Layout"
        case .hold, .autoResize, .guides: "Moving"
        case .dim, .linked: "Panes"
        }
    }

    var subtitle: String {
        switch self {
        case .direction: "Direction"
        case .gap: "Gap"
        case .corners: "Inner corners"
        case .hold: "Hold to move"
        case .autoResize: "Auto-resize"
        case .dim: "Dim inactive"
        case .linked: "Linked panes"
        case .guides: "Drop guides"
        }
    }

    fileprivate var moves: Bool { ![.direction, .gap, .corners].contains(self) }
}

/// the Split View values the staged window splits its page with; `hold` is seconds
struct SplitStage: Equatable {
    var focus: SplitPreviewFocus
    var stacked: Bool
    var gap: Double
    var innerCorners: Bool
    var hold: Double
    var autoResize: Bool
    var dims: Bool
    var linked: Bool
    var guides: Bool
}

/// one instant of a split script: the slots along the split, the pointer, and what the drag shows
private struct SplitFrame {
    enum Pane: Equatable { case site, article(String), placeholder, gone }
    struct Slot { var pane: Pane; var share: Double }
    var slots: [Slot]
    /// the split's axis when it differs from the stage's
    var stacked: Bool?
    var cursor: CGPoint?
    var waiting: Double?
    var grabbing = false
    var ghost: CGPoint?
    var guides = false
    /// the focused slot; -1 while the focused pane is carried
    var focused = 0
    var flash = 0.0
    var loading: (slot: Int, fill: Double)?
    var linkBadge: Int?
}

/// a made-up space in the staged window
private struct StagedSpace {
    let name: String
    let icon: String
    let appearance: SpaceAppearance
    let folder: String
    let pinned: [String]
    let tabs: [String]
    /// the lit tab, if this space shows the page
    let selected: Int?
}

/// a staged browser window on the Artemis website with two made-up spaces, acting out `focus` with the page's
/// values. Durations are seconds; sizes are window points
struct SidebarLivePreview: View {
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    @AppStorage("sidebarWidth") private var sidebarWidth = 250.0
    @AppStorage(SpaceHeaderStyle.storageKey) private var spaceHeader = SpaceHeaderStyle.name
    var focus = SidebarPreviewFocus.layout
    let layout: TabLayout
    var delay = 0.0
    var hoverWidth = 0.0
    var revealDuration = 0.0
    var switchDuration = 0.0
    var secondLine = FolderPeekDetail.none
    var tabCount = FolderTabCount.count
    /// splits the page and acts out its focus instead
    var split: SplitStage?
    @Environment(\.controlActiveState) private var activeState
    @State private var start = Date.now
    /// the staged window is always 1200 wide and takes the shape of the space it is given
    @State private var height = 740.0
    private var size: CGSize { CGSize(width: 1200, height: height) }
    #if ARTEMIS_LAB
        static var ticks = 0
    #endif

    /// the tab bar and toolbar rows of the top layout
    private static let topBar = 4.0 + 36 + 8 + 36
    /// the folder row's top in the sidebar, under the toolbar, url bar and a shown space header
    private static let folderTop = 8.0 + 36 + 10 + 36 + 10 + 36 + 5
    private static let spaces = [
        StagedSpace(
            name: "Personal", icon: "person.fill", appearance: SpacePreset.all[0].appearance, folder: "Work",
            pinned: ["Main Page – Wikipedia"],
            tabs: ["Artemis – a sidebar browser for your Mac", "Aurora – Wikipedia", "Lake Bled – Wikipedia",
                   "Photosynthesis – Wikipedia"],
            selected: 0),
        StagedSpace(
            name: "Study", icon: "book.fill", appearance: SpacePreset.all[1].appearance, folder: "Reading",
            pinned: ["Portal:Science – Wikipedia"],
            tabs: ["Mitochondrion – Wikipedia", "Black hole – Wikipedia", "Roman Empire – Wikipedia"],
            selected: nil),
    ]

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / size.width
            // ticks only while its window is key
            TimelineView(.animation(paused: activeState != .key || !focus.moves && split?.focus.moves != true)) { context in
                #if ARTEMIS_LAB
                    let _ = { Self.ticks += 1 }()
                #endif
                let t = context.date.timeIntervalSince(start)
                let step = focus == .revealDelay || focus == .revealSpeed ? revealScript(t, size: size) : nil
                let frame = split.map { splitScript($0, t: t) }
                scene(shown: step?.shown, switched: focus == .switching ? switchScript(t) : 0, t: t, split: frame)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipShape(.rect(cornerRadius: WindowChrome.outerWindowRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WindowChrome.outerWindowRadius, style: .continuous)
                            .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                    }
                    .scaleEffect(s, anchor: .topLeading)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .overlay(alignment: .topLeading) {
                        if let step {
                            cursor(at: step.cursor, scale: s, waiting: step.waiting)
                        } else if let frame, let point = frame.cursor {
                            cursor(at: point, scale: s, waiting: frame.waiting, image: frame.grabbing ? .closedHand : .arrow)
                        }
                    }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { height = 1200 * $0.height / max($0.width, 1) }
        .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
        .onChange(of: focus) { start = .now }
        .onChange(of: split?.focus) { start = .now }
        .accessibilityHidden(true)
    }

    // MARK: geometry

    private var strip: CGRect {
        switch layout {
        case .left: CGRect(x: 0, y: 0, width: sidebarWidth, height: size.height)
        case .right: CGRect(x: size.width - sidebarWidth, y: 0, width: sidebarWidth, height: size.height)
        case .top: CGRect(x: 0, y: 0, width: size.width, height: Self.topBar)
        }
    }

    private var card: CGRect {
        let r = edgeInset
        return switch layout {
        case .left: CGRect(x: sidebarWidth, y: r, width: size.width - sidebarWidth - r, height: size.height - 2 * r)
        case .right: CGRect(x: r, y: r, width: size.width - sidebarWidth - r, height: size.height - 2 * r)
        case .top: CGRect(x: r, y: Self.topBar + 8, width: size.width - 2 * r, height: size.height - Self.topBar - 8 - r)
        }
    }

    // MARK: scenes

    @ViewBuilder
    private func scene(shown: Double?, switched: Double, t: Double, split frame: SplitFrame?) -> some View {
        switch focus {
        case .revealDelay, .revealSpeed: hidden(shown: shown ?? 0, t: t)
        case .hoverArea: hidden(shown: 0, t: t)
        default: pinned(switched: switched, split: frame)
        }
    }

    private func backdrop(_ switched: Double) -> some View {
        ZStack {
            FillLayer(appearance: Self.spaces[0].appearance)
            FillLayer(appearance: Self.spaces[1].appearance).opacity(switched)
        }
        .frame(width: size.width, height: size.height)
    }

    /// the website in the page card's place, filling it from the top
    private func site(_ rect: CGRect, shape: some Shape) -> some View {
        Image("PreviewSite")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .clipShape(shape)
            .offset(x: rect.minX, y: rect.minY)
    }

    private func cardShape(near: Bool) -> UnevenRoundedRectangle {
        let r = WindowChrome.cardRadius(inset: edgeInset)
        let n = r == 0 && near ? WindowChrome.outerWindowRadius : r
        let leading = layout == .left ? n : r, trailing = layout == .right ? n : r
        return UnevenRoundedRectangle(
            topLeadingRadius: leading, bottomLeadingRadius: leading,
            bottomTrailingRadius: trailing, topTrailingRadius: trailing, style: .continuous)
    }

    /// the tabs' strip; `switched` 0…1 pages its spaces along while the toolbar holds still
    @ViewBuilder
    private func chrome(_ switched: Double) -> some View {
        let ink = Self.spaces[switched < 0.5 ? 0 : 1].appearance.chromeInk
        Group {
            if layout == .top { bar(switched) } else { sidebar(switched) }
        }
        .frame(width: strip.width, height: strip.height, alignment: .topLeading)
        .foregroundStyle(ink)
        .environment(\.chromeInk, ink)
    }

    /// each space's `content` side by side, `switched` 0…1 sliding from the first to the second
    private func pages(_ switched: Double, vertical: Bool, @ViewBuilder content: @escaping (Int) -> some View) -> some View {
        GeometryReader { geo in
            let travel = vertical ? geo.size.height : geo.size.width
            ZStack(alignment: .topLeading) {
                ForEach(0..<2, id: \.self) { i in
                    if i == 0 || switched > 0 {
                        let f = (Double(i) - switched) * travel
                        content(i)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                            .offset(x: vertical ? 0 : f, y: vertical ? f : 0)
                    }
                }
            }
        }
        .clipped()
    }

    private func pinned(switched: Double, split frame: SplitFrame?) -> some View {
        ZStack(alignment: .topLeading) {
            backdrop(switched)
            chrome(switched).offset(x: strip.minX, y: strip.minY)
            if let split, let frame {
                panes(split, frame)
            } else {
                site(card, shape: cardShape(near: layout != .top))
            }
            if focus == .secondLine || focus == .tabCount { folderPeek }
        }
    }

    /// a hidden sidebar: the page fills the window, and the strip peeks over it by `shown` 0…1
    private func hidden(shown: Double, t: Double) -> some View {
        let r = edgeInset, size = self.size, corner = OverlayPanel.corner
        let shape = switch layout {
        case .left: UnevenRoundedRectangle(bottomTrailingRadius: corner, topTrailingRadius: corner, style: .continuous)
        case .right: UnevenRoundedRectangle(topLeadingRadius: corner, bottomLeadingRadius: corner, style: .continuous)
        case .top: UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous)
        }
        let hide = 1 - shown
        let offset: CGSize = switch layout {
        case .left: CGSize(width: -hide * (strip.width + 30), height: 0)
        case .right: CGSize(width: hide * (strip.width + 30), height: 0)
        case .top: CGSize(width: 0, height: -hide * (strip.height + 30))
        }
        return ZStack(alignment: .topLeading) {
            backdrop(0)
            site(
                CGRect(origin: .zero, size: size).insetBy(dx: r, dy: r),
                shape: RoundedRectangle(cornerRadius: WindowChrome.cardRadius(inset: r), style: .continuous))
            chrome(0)
                .background(FillLayer(appearance: Self.spaces[0].appearance))
                .clipShape(shape)
                .shadow(color: .black.opacity(OverlayPanel.shadowOpacity * shown), radius: OverlayPanel.shadowRadius)
                .offset(x: strip.minX + offset.width, y: strip.minY + offset.height)
            if focus == .hoverArea { hoverArea(size, t: t) }
        }
    }

    // MARK: staged chrome

    private func sidebar(_ switched: Double) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                trafficLights
                button("sidebar.leading", weight: .bold).padding(.leading, 10)
                Spacer()
                navigation
            }
            .frame(height: 36)
            urlPill(hugs: false)
            pages(switched, vertical: false) { spaceList($0) }
            HStack(spacing: 8) {
                library
                spaceDots(switched)
                button("person.crop.circle")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func spaceList(_ index: Int) -> some View {
        let space = Self.spaces[index]
        let peeking = (focus == .secondLine || focus == .tabCount) && index == 0
        return VStack(alignment: .leading, spacing: 5) {
            switch spaceHeader {
            case .name:
                HStack(spacing: 8) {
                    Image(systemName: space.icon).font(.system(size: 12, weight: .bold)).frame(width: 16)
                    Text(space.name).font(.system(size: 14, weight: .bold))
                }
                .padding(.leading, 11)
                .frame(height: 36)
            case .line: divider(space)
            case .nothing: EmptyView()
            }
            row(FolderMark(open: 0, color: space.appearance.chromeInk.opacity(0.9)), space.folder, lit: false, hovered: peeking,
                count: tabCount == .count ? 3 : nil)
            ForEach(space.pinned, id: \.self) { row(favicon($0), $0, lit: false) }
            divider(space)
            row(Image(systemName: "plus"), "New Tab", lit: false).opacity(0.7)
            ForEach(Array(space.tabs.enumerated()), id: \.offset) { i, title in
                if split != nil, index == 0, i < 2 {
                    if i == 0 { splitRow(space.tabs[0], space.tabs[1]) }
                } else {
                    row(favicon(title), title, lit: space.selected == i)
                }
            }
        }
    }

    private func divider(_ space: StagedSpace) -> some View {
        Rectangle().fill(space.appearance.chromeInk.opacity(0.15)).frame(height: 1)
            .padding(.horizontal, 4).padding(.vertical, 10)
    }

    /// the tab bar over the toolbar, as the top layout stacks them
    private func bar(_ switched: Double) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                trafficLights.padding(.leading, 9).padding(.trailing, 7)
                pages(switched, vertical: true) { barTabs($0) }
                Image(systemName: "pencil").font(.system(size: 13, weight: .medium)).opacity(0.8).frame(width: 28, height: 28)
                button("person.crop.circle").scaleEffect(28 / 36).frame(width: 28, height: 28)
            }
            .padding(.trailing, 10)
            .frame(height: 36)
            HStack(spacing: 6) {
                library
                navigation
                Spacer()
            }
            .frame(height: 36)
            .overlay { urlPill(hugs: true) }
            .padding(.horizontal, 10)
        }
        .padding(.top, 4)
    }

    /// a space's run of the tab bar: its ball, pinned folder and tab strip
    private func barTabs(_ index: Int) -> some View {
        let space = Self.spaces[index], ink = space.appearance.chromeInk
        return HStack(spacing: 2) {
            Image(systemName: space.icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(space.appearance.accent)
                .frame(width: 32, height: 32)
                .chromeGlass(in: .capsule)
                .padding(.horizontal, 6)
            Image(systemName: "folder").font(.system(size: 13, weight: .medium)).opacity(0.8)
                .frame(width: 28, height: 28)
                .background {
                    if (focus == .secondLine || focus == .tabCount) && index == 0 {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(ink.opacity(0.12))
                    }
                }
            wikipedia.frame(width: 28, height: 28)
            HStack(spacing: 0) {
                ForEach(Array(space.tabs.enumerated()), id: \.offset) { i, title in
                    if i > 0 {
                        Rectangle().fill(ink.opacity(space.selected == i || space.selected == i - 1 ? 0 : 0.15))
                            .frame(width: 1, height: 16)
                    }
                    HStack(spacing: 8) {
                        favicon(title).frame(width: 16, height: 16)
                        Text(title).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if space.selected == i {
                            Color.clear.chromeGlass(in: RoundedRectangle(cornerRadius: Radius.field, style: .continuous), lit: true)
                                .padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding(.leading, 6)
        }
    }

    private var trafficLights: some View {
        HStack(spacing: 9) {
            ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) {
                Circle().fill($0).frame(width: 14, height: 14)
            }
        }
    }

    /// a chrome button's resting face: a glass circle, or a bare glyph when `standalone` is off
    private func button(_ name: String, weight: Font.Weight = .medium, standalone: Bool = true) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: weight))
            .modifier(ChromeButtonFace(isHovering: false, standalone: standalone, boxSize: SidebarMetrics.glassSide))
    }

    private var library: some View {
        LibraryGlyph().modifier(ChromeButtonFace(isHovering: false, standalone: true))
    }

    /// back in its glass capsule beside reload's circle
    private var navigation: some View {
        HStack(spacing: 6) {
            button("chevron.left", weight: .semibold, standalone: false).chromeGlass(in: .capsule)
            button("arrow.clockwise")
        }
    }

    /// a dot per space in a capsule hugging them, the current one darkest as `switched` moves between them
    private func spaceDots(_ switched: Double) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { i in
                Circle().fill(.foreground.opacity(0.3 + 0.6 * max(0, 1 - abs(switched - Double(i)))))
                    .frame(width: 5, height: 5)
                    .frame(width: 13, height: 36)
            }
        }
        .padding(.horizontal, 7)
        .chromeGlass(in: .capsule)
        .frame(maxWidth: .infinity)
    }

    private func urlPill(hugs: Bool) -> some View {
        HStack(spacing: 6) {
            Text("artemisbrowser.app").font(.body.weight(.medium)).lineLimit(1)
            if !hugs { Spacer(minLength: 0) }
            Image(systemName: "link").font(.system(size: 12)).opacity(0.8).frame(width: 22, height: 22)
            TwoKnobs().stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .frame(width: 16, height: 12)
                .opacity(0.8)
                .frame(width: 22, height: 22)
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 36)
        .chromeGlass(in: .capsule)
    }

    @ViewBuilder
    private func favicon(_ title: String) -> some View {
        if title.hasPrefix("Artemis") {
            Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
        } else {
            wikipedia
        }
    }

    /// Wikipedia's favicon is its serif W on white
    private var wikipedia: some View {
        Text("W").font(.system(size: 12, weight: .regular, design: .serif)).foregroundStyle(.black)
            .frame(width: 16, height: 16)
            .background(.white, in: .rect(cornerRadius: 3.5))
    }

    private func row(_ icon: some View, _ title: String, lit: Bool, hovered: Bool = false, count: Int? = nil) -> some View {
        HStack(spacing: 9) {
            icon.frame(width: 16, height: 16)
            Text(title).font(.system(size: 14)).lineLimit(1)
            Spacer(minLength: 0)
            if let count {
                Text("\(count)").font(.callout.weight(.medium)).monospacedDigit().opacity(0.45)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 7)
        .frame(height: 36)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
            if lit {
                Color.clear.chromeGlass(in: shape, lit: true)
            } else if hovered {
                shape.fill(.foreground.opacity(0.09))
            }
        }
    }

    /// a split's two pages sharing one lit row
    private func splitRow(_ first: String, _ second: String) -> some View {
        HStack(spacing: 0) {
            ForEach([first, second], id: \.self) { title in
                if title == second { Rectangle().fill(.foreground.opacity(0.2)).frame(width: 1, height: 18) }
                HStack(spacing: 8) {
                    favicon(title).frame(width: 16, height: 16)
                    Text(title).font(.system(size: 14)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
            }
        }
        .frame(height: 36)
        .background { Color.clear.chromeGlass(in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous), lit: true) }
    }

    /// a closed folder's panel hanging off its row's page-side edge: a search field over each tab and its second line
    private var folderPeek: some View {
        let ink = Self.spaces[0].appearance.chromeInk
        let lines: [String?] = switch secondLine {
        case .none: [nil, nil, nil]
        case .lastVisited: ["2 hours ago", "yesterday", "3 days ago"]
        case .domain: ["en.wikipedia.org", "en.wikipedia.org", "en.wikipedia.org"]
        }
        let titles = ["Ada Lovelace – Wikipedia", "Analytical engine – Wikipedia", "Charles Babbage – Wikipedia"]
        let header: CGFloat = switch spaceHeader {
        case .name: 0
        case .line: 21 - 36
        case .nothing: -(36 + 5)
        }
        let width = 268.0, rowMid = Self.folderTop + header + 18
        let x: CGFloat = switch layout {
        case .left: strip.maxX - 12 + 10 + width / 2
        case .right: strip.minX + 12 - 10 - width / 2
        case .top: 124 + width / 2
        }
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(ink.opacity(0.5))
                Text("Search \(Self.spaces[0].folder)…").font(.system(size: 13)).foregroundStyle(ink.opacity(0.45))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(ink.opacity(0.09)))
            VStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 8) {
                        wikipedia.clipShape(RoundedRectangle(cornerRadius: Radius.glyph))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(titles[i]).font(.body).foregroundStyle(ink.opacity(0.9)).lineLimit(1)
                            if let line = lines[i] {
                                Text(line).font(.subheadline).foregroundStyle(ink.opacity(0.45)).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, lines[i] == nil ? 6 : 5)
                }
            }
        }
        .padding(6)
        .frame(width: width)
        .chromeGlass(in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .environment(\.chromeInk, ink)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .fixedSize()
        .position(x: x, y: layout == .top ? 130 : rowMid)
    }

    /// the hover area in the accent colour, haloed and pulsing with a band of light running along it, so even 1 pt shows on any space
    private func hoverArea(_ size: CGSize, t: Double) -> some View {
        let top = layout == .top, length = top ? size.width : size.height
        let pulse = 0.7 + 0.3 * sin(t * 4)
        let band = length * 0.3, run = (t * 0.5).truncatingRemainder(dividingBy: 1) * (length + band) - band
        let frame = { (across: Double) in CGSize(width: top ? length : across, height: top ? across : length) }
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.accentColor)
                .frame(width: frame(hoverWidth + 60).width, height: frame(hoverWidth + 60).height)
                .blur(radius: 22)
                .opacity(0.6 * pulse)
                .offset(x: top ? 0 : (layout == .right ? size.width - hoverWidth - 30 : -30), y: top ? -30 : 0)
            Rectangle().fill(Color.accentColor.opacity((0.7 + 0.3 * pulse)))
                .frame(width: frame(hoverWidth).width, height: frame(hoverWidth).height)
                .overlay(alignment: .topLeading) {
                    LinearGradient(colors: [.clear, .white, .clear], startPoint: top ? .leading : .top, endPoint: top ? .trailing : .bottom)
                        .frame(width: top ? band : hoverWidth, height: top ? hoverWidth : band)
                        .offset(x: top ? run : 0, y: top ? 0 : run)
                        .blendMode(.plusLighter)
                }
                .clipped()
                .shadow(color: Color.accentColor, radius: 6)
                .offset(x: layout == .right ? size.width - hoverWidth : 0)
        }
    }

    private func cursor(at point: CGPoint, scale: CGFloat, waiting: Double?, image arrow: NSCursor = .arrow) -> some View {
        ZStack(alignment: .topLeading) {
            Image(nsImage: arrow.image)
            if let waiting {
                Circle()
                    .trim(from: 0, to: waiting)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 14, height: 14)
                    .offset(x: 18, y: -10)
            }
        }
        .offset(x: point.x * scale - arrow.hotSpot.x, y: point.y * scale - arrow.hotSpot.y)
    }

    // MARK: scripts

    /// pointer to the edge, the reveal delay, the bar sliding in at the reveal speed, then away again
    private func revealScript(_ t: Double, size: CGSize) -> (cursor: CGPoint, shown: Double, waiting: Double?) {
        let spring = Motion.sidebarRevealSpring(duration: revealDuration)
        let settle = max(revealDuration, 0.15)
        let rest = CGPoint(x: layout == .top ? size.width * 0.5 : size.width * (layout == .left ? 0.6 : 0.4), y: layout == .top ? size.height * 0.55 : size.height * 0.5)
        let edge = switch layout {
        case .left: CGPoint(x: hoverWidth / 2, y: size.height * 0.5)
        case .right: CGPoint(x: size.width - hoverWidth / 2, y: size.height * 0.5)
        case .top: CGPoint(x: size.width * 0.5, y: hoverWidth / 2)
        }
        // the strip collapses only once the cursor, heading back, crosses its far edge
        let arrive = 1.3, waited = arrive + delay, linger = waited + settle + 1.2
        let exit = 0.9, out = linger + exit * crossingFraction(from: edge, to: rest)
        let t = t.truncatingRemainder(dividingBy: max(linger + exit, out + settle) + 0.8)
        if t < 0.6 { return (rest, 0, nil) }
        if t < arrive { return (toward(rest, edge, (t - 0.6) / 0.7), 0, nil) }
        if t < waited { return (edge, 0, (t - arrive) / delay) }
        let shown = spring.value(target: 1.0, time: t - waited)
        if t < linger { return (edge, shown, nil) }
        let cursor = toward(edge, rest, (t - linger) / exit)
        return (cursor, t < out ? shown : 1 - spring.value(target: 1.0, time: t - out), nil)
    }

    /// how far along the eased path from `a` to `b` the cursor leaves the strip, 0…1
    private func crossingFraction(from a: CGPoint, to b: CGPoint) -> Double {
        let outside = { (p: CGPoint) in
            switch layout {
            case .left: p.x > strip.maxX
            case .right: p.x < strip.minX
            case .top: p.y > strip.maxY
            }
        }
        return stride(from: 0.0, through: 1, by: 0.01).first { outside(toward(a, b, $0)) } ?? 1
    }

    /// 0 on the first space, 1 on the next: a pause, a switch at the chosen speed, a pause, and back
    private func switchScript(_ t: Double) -> Double {
        let hold = 1.4, d = switchDuration
        let t = t.truncatingRemainder(dividingBy: 2 * (hold + d))
        if t < hold { return 0 }
        if t < hold + d { return ease((t - hold) / d) }
        if t < 2 * hold + d { return 1 }
        return 1 - ease((t - 2 * hold - d) / d)
    }

    private func ease(_ f: Double) -> Double { f < 0.5 ? 2 * f * f : 1 - pow(-2 * f + 2, 2) / 2 }

    /// from `a` to `b`, eased, as `f` runs 0…1 (clamped)
    private func toward(_ a: CGPoint, _ b: CGPoint, _ f: Double) -> CGPoint {
        let e = ease(min(max(f, 0), 1))
        return CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
    }

    private func splitScript(_ stage: SplitStage, t: Double) -> SplitFrame {
        switch stage.focus {
        case .hold, .autoResize, .guides: moveScript(stage, t: t)
        case .dim: focusScript(stage, t: t)
        case .linked: linkScript(stage, t: t)
        case .direction, .gap, .corners: SplitFrame(slots: [.init(pane: .site, share: 0.5), .init(pane: .article("Aurora"), share: 0.5)])
        }
    }

    /// the pointer holds the second pane's top and carries it off, the placeholder opening on the page's edge
    /// nearest the pointer, and drops it before the first
    private func moveScript(_ stage: SplitStage, t: Double) -> SplitFrame {
        let start = 0.62, kept = 1 - start, final = stage.autoResize ? 0.5 : kept
        let reach = 1.4, lift = reach + stage.hold, enter = lift + 0.3, drop = lift + 1.5, end = drop + 2.4
        let t = t.truncatingRemainder(dividingBy: end)
        let before = paneRects(stage, shares: [start, kept])
        let after = paneRects(stage, shares: [final, 1 - final], stacked: false)
        let grip = CGPoint(x: before[1].midX, y: before[1].minY + 14)
        let rest = CGPoint(x: before[0].midX, y: before[0].midY + 60)
        let target = CGPoint(x: after[0].midX, y: after[0].midY)
        var f = SplitFrame(slots: [.init(pane: .site, share: start), .init(pane: .article("Aurora"), share: kept)])
        if t < reach {
            f.cursor = toward(rest, grip, (t - 0.5) / 0.9)
        } else if t < lift {
            f.cursor = grip
            f.waiting = (t - reach) / stage.hold
        } else if t < drop {
            func carry(_ t: Double) -> CGPoint { toward(grip, target, (t - lift - 0.15) / 1.2) }
            let p = carry(t), edge = nearestEdge(p), gone = ease(min((t - lift) / 0.3, 1))
            var since = t
            while since - 0.02 > enter, nearestEdge(carry(since - 0.02)) == edge { since -= 0.02 }
            let open = ease(min((t - since) / 0.3, 1)) * final, first = edge == .left || edge == .top
            f.cursor = p
            f.ghost = p
            f.grabbing = true
            f.guides = stage.guides
            f.focused = -1
            if t < enter {
                f.slots = [.init(pane: .site, share: start + kept * gone), .init(pane: .gone, share: kept * (1 - gone))]
            } else {
                f.stacked = edge == .top || edge == .bottom
                f.slots = first
                    ? [.init(pane: .placeholder, share: open), .init(pane: .site, share: 1 - open)]
                    : [.init(pane: .site, share: 1 - open), .init(pane: .placeholder, share: open)]
            }
        } else {
            f.stacked = false
            f.slots = [.init(pane: .article("Aurora"), share: final), .init(pane: .site, share: 1 - final)]
            f.cursor = toward(target, CGPoint(x: after[1].midX, y: after[1].midY + 60), (t - drop - 0.5) / 0.9)
        }
        return f
    }

    /// clicks into the second pane, then back into the first, each catching focus
    private func focusScript(_ stage: SplitStage, t: Double) -> SplitFrame {
        let rects = paneRects(stage, shares: [0.5, 0.5])
        let a = CGPoint(x: rects[0].midX, y: rects[0].midY + 40), b = CGPoint(x: rects[1].midX, y: rects[1].midY + 40)
        let t = t.truncatingRemainder(dividingBy: 5)
        var f = SplitFrame(slots: [.init(pane: .site, share: 0.5), .init(pane: .article("Aurora"), share: 0.5)])
        let first = t < 2.5, click = first ? 1.3 : 3.8
        f.cursor = first ? toward(a, b, (t - 0.5) / 0.8) : toward(b, a, (t - 3.0) / 0.8)
        f.focused = (t < click) == first ? 0 : 1
        let since = t < click ? t + 5 - 3.8 : t - click
        f.flash = since < 0.9 ? 1 : max(0, 1 - (since - 0.9) / 0.3)
        return f
    }

    /// a link clicked in the first pane loads in the next when linked, or in its own pane when not
    private func linkScript(_ stage: SplitStage, t: Double) -> SplitFrame {
        let rect = paneRects(stage, shares: [0.5, 0.5])[0]
        let rest = CGPoint(x: rect.midX, y: rect.maxY - 120)
        let link = CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.42)
        let t = t.truncatingRemainder(dividingBy: 5), target = stage.linked ? 1 : 0
        var f = SplitFrame(slots: [.init(pane: .site, share: 0.5), .init(pane: .article("Aurora"), share: 0.5)])
        f.linkBadge = stage.linked ? 0 : nil
        f.cursor = t < 2.6 ? toward(rest, link, (t - 0.4) / 0.8) : toward(link, rest, (t - 2.6) / 0.8)
        if t >= 1.3, t < 2.6 { f.loading = (target, 0.1 + 0.9 * ease(min((t - 1.3) / 1.1, 1))) }
        if t >= 2.4 { f.slots[target].pane = .article("Lake Bled") }
        return f
    }

    // MARK: split

    /// the card cut along the split by `shares`, the gap closing as either share nears nothing
    private func paneRects(_ stage: SplitStage, shares: [Double], stacked: Bool? = nil) -> [CGRect] {
        let c = card
        let g = stage.gap * min(1, min(shares[0], shares[1]) * 20)
        if stacked ?? stage.stacked {
            let h = (c.height - g) * shares[0]
            return [CGRect(x: c.minX, y: c.minY, width: c.width, height: h),
                    CGRect(x: c.minX, y: c.minY + h + g, width: c.width, height: c.height - h - g)]
        }
        let w = (c.width - g) * shares[0]
        return [CGRect(x: c.minX, y: c.minY, width: w, height: c.height),
                CGRect(x: c.minX + w + g, y: c.minY, width: c.width - w - g, height: c.height)]
    }

    /// the card edge nearest `p` in unit space, as the real drop zones measure it
    private func nearestEdge(_ p: CGPoint) -> SplitBoxEdge {
        let u = (p.x - card.minX) / card.width, v = (p.y - card.minY) / card.height
        return [(SplitBoxEdge.left, u), (.right, 1 - u), (.top, v), (.bottom, 1 - v)].min { $0.1 < $1.1 }?.0 ?? .left
    }

    /// as the split rounds them: every corner, or with inner corners off only those on the split's outline
    private func paneCorners(_ rect: CGRect, inner: Bool) -> RectangleCornerRadii {
        let radius = WindowChrome.visibleRadius(inset: edgeInset)
        let c = card
        let left = inner || rect.minX <= c.minX + 1, right = inner || rect.maxX >= c.maxX - 1
        let top = inner || rect.minY <= c.minY + 1, bottom = inner || rect.maxY >= c.maxY - 1
        func r(_ a: Bool, _ b: Bool) -> CGFloat { a && b ? radius : 0 }
        return RectangleCornerRadii(topLeading: r(top, left), bottomLeading: r(bottom, left), bottomTrailing: r(bottom, right), topTrailing: r(top, right))
    }

    private func panes(_ stage: SplitStage, _ f: SplitFrame) -> some View {
        let rects = paneRects(stage, shares: f.slots.map(\.share), stacked: f.stacked)
        let appearance = Self.spaces[0].appearance
        return ZStack(alignment: .topLeading) {
            ForEach(Array(f.slots.enumerated()), id: \.offset) { i, slot in
                let rect = rects[i], corners = paneCorners(rect, inner: stage.innerCorners)
                let shape = UnevenRoundedRectangle(cornerRadii: corners, style: .continuous)
                if rect.width > 1, rect.height > 1, slot.pane != .gone {
                    paneContent(slot.pane, narrow: rect.width < 640, accent: appearance.accent)
                        .frame(width: rect.width, height: rect.height, alignment: .top)
                        .clipShape(shape)
                        .overlay(alignment: .top) {
                            if let load = f.loading, load.slot == i {
                                LoadBarTrack(
                                    fill: load.fill, accent: PageLoadBar.accent(for: appearance),
                                    leadingCorner: corners.topLeading, trailingCorner: corners.topTrailing)
                            }
                        }
                        .overlay {
                            if slot.pane != .placeholder { shape.strokeBorder(.white.opacity(0.08)) }
                            if i == f.focused, f.flash > 0 { shape.strokeBorder(appearance.accent.opacity(0.9 * f.flash), lineWidth: 2) }
                        }
                        .overlay(alignment: .topTrailing) {
                            if f.linkBadge == i {
                                Image(systemName: "link").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black.opacity(0.75))
                                    .frame(width: 28, height: 28).glassEffect(.regular, in: .circle).padding(10)
                            }
                        }
                        .opacity(stage.dims && i != f.focused && slot.pane != .placeholder ? 0.5 : 1)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            if f.guides { dropGuides(appearance.accent) }
            if let ghost = f.ghost { carried.position(ghost) }
        }
    }

    @ViewBuilder
    private func paneContent(_ pane: SplitFrame.Pane, narrow: Bool, accent: Color) -> some View {
        switch pane {
        case .site: Image(narrow ? "PreviewSiteNarrow" : "PreviewSite").resizable().interpolation(.high).scaledToFill()
        case .article(let title): article(title)
        case .placeholder:
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(.white.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .strokeBorder(accent.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
                .overlay { pageLabel(size: 12) }
        case .gone: EmptyView()
        }
    }

    private func pageLabel(size: CGFloat) -> some View {
        VStack(spacing: 7) {
            wikipedia.scaleEffect(1.4).frame(width: 22, height: 22)
            Text("Aurora – Wikipedia").font(.system(size: size, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
        }
    }

    /// the carried pane, shrunk to a card at the pointer
    private var carried: some View {
        pageLabel(size: 11)
            .padding(.horizontal, 10)
            .frame(width: 150, height: 104)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }

    /// the lines between drop zones over the one page left: its diagonals, as zones are nearest-edge in unit space
    private func dropGuides(_ accent: Color) -> some View {
        Canvas { ctx, size in
            var path = Path()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.move(to: CGPoint(x: size.width, y: 0))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            ctx.stroke(path, with: .color(accent.opacity(0.45)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
        .frame(width: card.width, height: card.height)
        .offset(x: card.minX, y: card.minY)
    }

    /// a made-up Wikipedia article: wordmark, title, rule, text lines beside a picture
    private func article(_ title: String) -> some View {
        let picture: [Color] = title == "Aurora"
            ? [Color(red: 0.1, green: 0.12, blue: 0.3), Color(red: 0.2, green: 0.8, blue: 0.55)]
            : [Color(red: 0.55, green: 0.78, blue: 0.95), Color(red: 0.2, green: 0.5, blue: 0.35)]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("W").font(.system(size: 24, design: .serif))
                Text("Wikipedia").font(.system(size: 15, design: .serif))
            }
            .foregroundStyle(.black.opacity(0.8))
            Text(title).font(.system(size: 30, design: .serif)).foregroundStyle(.black)
            Rectangle().fill(.black.opacity(0.15)).frame(height: 1)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<16, id: \.self) { i in
                        Capsule().fill(.black.opacity(0.12)).frame(height: 7).padding(.trailing, i % 4 == 3 ? 70 : 0)
                    }
                }
                LinearGradient(colors: picture, startPoint: .top, endPoint: .bottom)
                    .frame(width: 140, height: 104)
                    .clipShape(.rect(cornerRadius: Radius.glyph))
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white)
    }
}
