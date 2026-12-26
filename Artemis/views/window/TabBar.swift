// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// row 1 of tabs on top: lights, favourites, the space ball, pinned tabs, today's strip, then edit and profile
struct TabBar: View {
    static let height = SidebarMetrics.glassSide
    @Environment(TabManager.self) private var tabManager

    var body: some View {
        let space = tabManager.currentSpace
        HStack(spacing: 2) {
            TrafficLightMount()
                .frame(width: TrafficLightMount.width, height: TrafficLightMount.height)
                .padding(.trailing, 6)
            ForEach(tabManager.essentials) { BarFavourite(tab: $0) }
            SpaceBall()
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { $0.frame(in: .global).minX...$0.frame(in: .global).maxX }
                    action: { drop.spaceBall = $0 }
                .padding(.horizontal, 6)
                .zIndex(1)
            ForEach(SpaceLock.shared.isLocked(space) ? [] : space.rows(in: .pinned)) { row in
                BarPinnedRow(row: row)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { drop.pinMids[row.id] = $0 }
            }
            StripHost(drop: drop)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 6)
            BarIconButton(symbol: "pencil", help: "Edit Space…") { isEditingSpace = true }
                .popover(isPresented: $isEditingSpace) { SpaceEditor(space: space).equatable() }
            ProfileButton()
                .scaleEffect(BarFavourite.side / SidebarMetrics.glassSide)
                .frame(width: BarFavourite.side)
        }
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .overlay(alignment: .topLeading) { dropMark }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { barX = $0 }
        .environment(\.chromeInk, tabManager.blendedInk)
        .environment(\.accentSpace, nil)
    }

    @State private var isEditingSpace = false
    @State private var drop = BarDrop()
    @State private var barX: CGFloat = 0

    /// where a tab dragged out of the strip would land: the favourites run, or a caret between pins
    @ViewBuilder private var dropMark: some View {
        let accent = tabManager.blendedAccent
        switch drop.target {
        case .favourites:
            let start = TrafficLightMount.width + 6
            RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(accent, lineWidth: 1.5)
                .frame(width: max(drop.spaceBall.lowerBound - barX - start - 4, BarFavourite.side), height: BarFavourite.side)
                .offset(x: start, y: (Self.height - BarFavourite.side) / 2)
        case .pinned(let index):
            let mids = tabManager.currentSpace.rows(in: .pinned).filter { $0.depth == 0 }.compactMap { drop.pinMids[$0.id] }
            let slot = min(index, mids.count)
            let left = slot == 0 ? drop.spaceBall.upperBound + 3 : mids[slot - 1]
            let right = slot < mids.count ? mids[slot] : left + 2 * BarFavourite.side
            Capsule().fill(accent)
                .frame(width: 2, height: BarFavourite.side - 6)
                .offset(x: (left + right) / 2 - barX - 1, y: (Self.height - BarFavourite.side) / 2 + 3)
        case nil:
            EmptyView()
        }
    }
}

/// a favourite as its icon alone: one click shows it, a second on the same one goes home or refreshes
private struct BarFavourite: View {
    static let side: CGFloat = 28
    @Environment(TabManager.self) private var tabManager
    let tab: BrowserTab
    @State private var isHovering = false

    private var isSelected: Bool { tabManager.selectedTab?.id == tab.id }

    var body: some View {
        BarFavicon(tab: tab)
            .frame(width: Self.side, height: Self.side)
            .barHighlight(selected: isSelected, hovering: isHovering)
            .overlay(alignment: .topTrailing) {
                if let unread = tab.unread { UnreadBadge(badge: unread).scaleEffect(0.7).offset(x: 4, y: -4) }
            }
            .contentShape(Rectangle())
            .onTapGesture { click(NSApp.currentEvent) }
            .onHover { isHovering = $0 }
            .modifier(TabPreviewHover(tab: tab))
            .tooltip(tab.badgedTitle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.badgedTitle)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { tabManager.selectedTabID = tab.id }
            .contextMenu { MenuEntriesView(entries: EssentialsGrid.menuEntries(for: tab, in: tabManager)) }
    }

    private func click(_ event: NSEvent?) {
        let held = event?.modifierFlags.intersection([.shift, .control, .option, .command]) ?? []
        if held == .command, tab.isOffPinnedURL {
            tabManager.separateFromPinned(tab)
        } else if held.isEmpty, (event?.clickCount ?? 1) >= 2, isSelected, tab.isOffPinnedURL {
            tabManager.returnToPinnedURL(tab)
        } else {
            tabManager.selectedTabID = tab.id
            tabManager.isCommandBarVisible = false
        }
    }
}

/// a pinned row of the bar: tabs as icons, a folder as its glyph
private struct BarPinnedRow: View {
    let row: SidebarRow

    var body: some View {
        switch row.kind {
        case .tab(let tab): BarPin(tab: tab)
        case .group(_, let tabs): HStack(spacing: 2) { ForEach(tabs) { BarPin(tab: $0) } }
        case .folder(let folder): BarPinnedFolder(folder: folder)
        }
    }
}

/// a pinned tab: its icon, and while selected its name, after a slash when it has left its pinned page
private struct BarPin: View {
    static let maxTitle: CGFloat = 180
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    @State private var isHovering = false
    @State private var iconHovering = false

    private var isSelected: Bool { tabManager.selectedTabID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            BarFavicon(tab: tab)
                .frame(width: BarFavourite.side - 6, height: BarFavourite.side - 6)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(ink.opacity(isSelected && tab.isOffPinnedURL && iconHovering ? 0.12 : 0)))
                .contentShape(Rectangle())
                .onHover { iconHovering = $0 }
                .onTapGesture { iconClick() }
                .tooltip(isSelected && tab.isOffPinnedURL ? "Back to pinned URL" : tab.badgedTitle)
            if isSelected {
                if tab.isOffPinnedURL { OffHomeSlash().scaleEffect(0.8) }
                Text(tab.badgedTitle)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(ink.opacity(0.9))
                    .lineLimit(1)
                    .frame(maxWidth: Self.maxTitle, alignment: .leading)
                    .fixedSize()
                    .padding(.trailing, 4)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: BarFavourite.side)
        .barHighlight(selected: isSelected, hovering: isHovering)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { tabManager.selectedTabID = tab.id }
        .contextMenu { MenuEntriesView(entries: TabMenu(tab: tab, tabManager: tabManager).entries) }
        .modifier(TabPreviewHover(tab: tab))
        .animation(Motion.pop, value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.badgedTitle)
        .accessibilityValue(tab.isOffPinnedURL ? "pinned, away from its page" : "pinned")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tabManager.selectedTabID = tab.id }
    }

    /// on the selected pin, its icon leads home; ⌘ splits the page off instead
    private func iconClick() {
        guard isSelected, tab.isOffPinnedURL else { return tabManager.selectedTabID = tab.id }
        if NSEvent.modifierFlags.contains(.command) {
            tabManager.separateFromPinned(tab)
        } else {
            tabManager.returnToPinnedURL(tab)
        }
    }
}

private struct BarPinnedFolder: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let folder: TabFolder
    @State private var isHovering = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        Image(systemName: folder.isExpanded ? "folder.fill" : "folder")
            .font(.body.weight(.medium))
            .foregroundStyle(ink.opacity(0.75))
            .frame(width: BarFavourite.side, height: BarFavourite.side)
            .barHighlight(selected: false, hovering: isHovering)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .onTapGesture { withAnimation(Motion.pop) { tabManager.setExpanded(folder, !folder.isExpanded) } }
            .tooltip(folder.name)
            .contextMenu {
                MenuEntriesView(
                    entries: FolderRow.menuEntries(for: folder, in: tabManager.currentSpace, tabManager: tabManager) {
                        draftName = folder.name
                        isRenaming = true
                    })
            }
            .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .frame(width: 180)
                    .padding(10)
                    .onSubmit {
                        tabManager.rename(folder, to: draftName)
                        isRenaming = false
                    }
            }
    }
}

private struct BarFavicon: View {
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab

    var body: some View {
        Group {
            if let favicon = tab.favicon {
                Image(nsImage: favicon).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
            } else {
                Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(ink.opacity(0.6))
            }
        }
        .frame(width: 16, height: 16)
    }
}

private struct BarIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .modifier(ChromeButtonFace(isHovering: isHovering, boxSize: BarFavourite.side))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .tooltip(help)
    }
}

extension View {
    /// selected wears lit glass; hover a faint fill
    fileprivate func barHighlight(selected: Bool, hovering: Bool) -> some View {
        modifier(BarHighlight(selected: selected, hovering: hovering))
    }
}

private struct BarHighlight: ViewModifier {
    @Environment(\.chromeInk) private var ink
    let selected: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
        content
            .background {
                if selected {
                    Color.clear.chromeGlass(in: shape, lit: true)
                } else {
                    shape.fill(ink.opacity(hovering ? 0.08 : 0))
                }
            }
            .animation(Motion.hover, value: hovering)
            .animation(Motion.pop, value: selected)
    }
}

/// today's tabs, drawn by AppKit
private struct StripHost: NSViewRepresentable {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let drop: BarDrop

    func makeNSView(context: Context) -> StripView {
        let strip = StripView(manager: tabManager)
        strip.drop = drop
        return strip
    }

    func updateNSView(_ strip: StripView, context: Context) { strip.ink = NSColor(ink) }
}
