// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the favourites grid at the top of the sidebar, shared across every space:
/// favicon tiles in up to 4 columns per row (see `FavouritesGridLayout`)
struct EssentialsGrid: View {
    @Environment(TabManager.self) private var tabManager
    private let metrics = SidebarMetrics.standard
    @Environment(SidebarDragState.self) private var drag
    /// unobserved reference box: updated via onGeometryChange, read only when a drag begins
    @State private var frames = EssentialFramesBox()

    let tabs: [BrowserTab]
    /// the slot the favourites open a gap at while a drag hovers (nil = none).
    /// the gap is empty, and the floating ghost shows what lands there
    var previewIndex: Int?
    /// the favourite being dragged: pulled out of the layout entirely so the
    /// grid closes up and its slot is free for the rest to reflow into
    var hiddenID: BrowserTab.ID?
    /// a drag is active even if not over the grid, letting an empty grid (no
    /// favourites yet) open a slot so the first favourite has somewhere to land
    var dragActive = false
    /// discrete stepped width available for the grid
    var availableWidth: CGFloat? = nil
    /// discrete target column count driven by `liveSidebarWidth.width`
    var targetColumns: Int? = nil
    /// shared `BrowserShell` resize state used to gate drag-frame observers during drags
    var liveSidebarWidth: SidebarLiveWidth? = nil

    /// the dragged favourite is left out
    private var items: [BrowserTab] {
        tabs.filter { $0.id != hiddenID }
    }

    /// where the reflow gap sits in the rendered sequence, if shown at all
    private var phantom: Int? {
        if let previewIndex { return max(0, min(previewIndex, items.count)) }
        if items.isEmpty && dragActive { return 0 }
        return nil
    }

    /// the favourites with the reflow gap spliced in; stable ids make the layout
    /// move tiles as the gap travels rather than cross-fade between fixed slots
    private var slots: [GridSlot] {
        var s = items.map { GridSlot.tile($0) }
        if let p = phantom { s.insert(.gap, at: p) }
        return s
    }

    /// the order signature the reflow animation keys off
    private var slotIDs: [GridSlot.ID] { slots.map(\.id) }

    /// explicit column count derived from the discrete step width so column reflows
    /// animate cleanly on SwiftUI's render server once per step
    private var columns: Int? {
        if let targetColumns { return max(1, targetColumns) }
        guard let availableWidth, availableWidth > 0 else { return nil }
        return EssentialsGridMath.columns(
            for: availableWidth, spacing: metrics.tabSpacing, minTileWidth: metrics.essentialTileMin)
    }

    var body: some View {
        let cols = columns
        let ids = slotIDs
        let isResizing = liveSidebarWidth?.isResizing == true
        FavouritesGridLayout(
            columns: cols,
            spacing: metrics.tabSpacing,
            rowHeight: metrics.essentialTileHeight,
            minTileWidth: metrics.essentialTileMin
        ) {
            ForEach(slots) { slot in
                switch slot {
                case .tile(let tab):
                    EssentialTile(tab: tab, isResizing: isResizing, frames: frames)
                        // removal takes zero time: the tile must be gone the
                        // frame its ghost appears, or the two highlights flash
                        .transition(.asymmetric(
                            insertion: Motion.grow(from: 0.55),
                            removal: .opacity.animation(.linear(duration: 0))))
                case .gap:
                    Color.clear
                }
            }
        }
        .animation(Motion.pop, value: ids)
        .gesture(dragGesture)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favourites")
    }

    /// a favourite tile's context menu, which VoiceOver also offers as actions
    static func menuEntries(for tab: BrowserTab, in tabManager: TabManager) -> [MenuEntry] {
        var entries: [MenuEntry] = [.button("Move to Tabs", "pin.slash") { tabManager.toggleEssential(tab) }]
        if tab.isOffPinnedURL {
            entries.append(.button("Back to Favourite's Page", "arrow.uturn.backward") { tabManager.returnToPinnedURL(tab) })
        }
        if tab.isOffPinnedURL, let here = tab.url {
            entries.append(.button("Make This the Favourite's Page", "star.circle") { tabManager.rehome(tab, at: here) })
        }
        entries.append(
            .button("Delete Favourite", "star.slash", role: .destructive) { tabManager.removeEssential(tab) })
        return entries
    }

    /// pick a favourite up into the shared drag system. the gesture lives on the
    /// grid (not the tile) so the dragged tile can be pulled from the layout
    /// without cancelling the drag. a tap still falls through to tile selection
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(SidebarDragState.contentSpace))
            .onChanged { value in
                if drag.tab == nil {
                    guard let (hitID, hitRect) = frames.byID.first(where: { $0.value.contains(value.startLocation) }),
                        let tab = tabs.first(where: { $0.id == hitID })
                    else { return }
                    let grab = CGSize(
                        width: value.startLocation.x - hitRect.minX,
                        height: value.startLocation.y - hitRect.minY)
                    drag.begin(tab, fromEssentials: true, at: value.location, grab: grab)
                } else {
                    drag.location = value.location
                }
            }
            .onEnded { value in
                guard drag.isDragging else { return }
                drag.location = value.location
                drag.end()
            }
    }
}

/// unobserved dictionary box for tile frames updated in O(1) via onGeometryChange
final class EssentialFramesBox {
    var byID: [BrowserTab.ID: CGRect] = [:]
}

/// a slot in the favourites grid: a real favourite or the empty reflow gap
private enum GridSlot: Identifiable {
    case tile(BrowserTab)
    case gap

    var id: AnyHashable {
        switch self {
        case .tile(let tab): AnyHashable(tab.id)
        case .gap: AnyHashable("essentials-gap")
        }
    }
}

/// pure single-level favourites grid layout over one flat `ForEach`:
/// accepts an explicit discrete column cap so column count reflows once per resize step
private struct FavouritesGridLayout: Layout {
    var columns: Int?
    var spacing: CGFloat
    var rowHeight: CGFloat
    var minTileWidth: CGFloat

    private func rowCounts(for count: Int, width: CGFloat) -> [Int] {
        if let columns {
            return EssentialsGridMath.rowCounts(count, columns: columns)
        }
        return EssentialsGridMath(
            width: width, origin: .zero, spacing: spacing,
            tileHeight: rowHeight, minTileWidth: minTileWidth
        ).rowCounts(count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: minTileWidth, height: rowHeight)).width
        let rows = rowCounts(for: subviews.count, width: width)
        let height = rows.isEmpty
            ? 0
            : CGFloat(rows.count) * rowHeight + CGFloat(rows.count - 1) * spacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rowCounts(for: subviews.count, width: bounds.width)
        var i = 0
        var y = bounds.minY
        for n in rows {
            let tileW = (bounds.width - spacing * CGFloat(max(n, 1) - 1)) / CGFloat(max(n, 1))
            var x = bounds.minX
            for _ in 0 ..< n {
                subviews[i].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: tileW, height: rowHeight))
                x += tileW + spacing
                i += 1
            }
            y += rowHeight + spacing
        }
    }
}

/// a single favourite: favicon on a rounded tile, accent ring when it's the
/// active tab, drag to reorder / out to the tabs, right-click to remove
struct EssentialTile: View {
    @Environment(TabManager.self) private var tabManager
    private let metrics = SidebarMetrics.standard
    @Environment(\.chromeInk) private var ink
    @Environment(SidebarDragState.self) private var drag
    let tab: BrowserTab
    var isResizing: Bool = false
    var frames: EssentialFramesBox? = nil
    @State private var isHovering = false
    /// the last plain click switched to the tile or woke it, so its second never refreshes
    @State private var broughtUp = false

    private var isSelected: Bool { tabManager.displayedContentTab?.id == tab.id }
    /// the ring matches the favicon's own colour, falling back to the space
    /// accent until the icon (and its colour) resolves
    private var accent: Color { tab.faviconAccent ?? tabManager.blendedAccent }
    /// unlit while a drag is in flight
    private var showsHover: Bool { isHovering && !drag.isDragging }

    var body: some View {
        favicon
            .frame(maxWidth: .infinity)
            .frame(height: metrics.essentialTileHeight)
            .background(
                Color.clear
                    .chromeGlass(in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous), lit: isSelected || showsHover)
                    .opacity(isSelected || showsHover ? 1 : 0.5))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(accent.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5)
            )
            .overlay(alignment: .topTrailing) {
                if let unread = tab.unread {
                    UnreadBadge(badge: unread)
                        .padding(4)
                        .transition(.opacity)
                }
            }
            .animation(Motion.hover, value: tab.unread)
            .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .animation(Motion.hover, value: isHovering)
            .animation(Motion.pop, value: isSelected)
            // report each tile's frame in O(1) to the unobserved box so dragging
            // never triggers PreferenceKey reductions across the sidebar
            .background {
                if !isResizing, let frames {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named(SidebarDragState.contentSpace))
                        } action: { rect in
                            frames.byID[tab.id] = rect
                        }
                        .onDisappear {
                            frames.byID.removeValue(forKey: tab.id)
                        }
                }
            }
            .onTapGesture { click(NSApp.currentEvent) }
            .onHover { hovering in
                isHovering = hovering
                tabManager.hoverRow(tab, hovering)
            }
            .modifier(TabPreviewHover(tab: tab))
            // inside the element, so its words never become the tile's name
            .tooltip(tab.badgedTitle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.badgedTitle)
            .accessibilityValue(accessibilityState)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select() }
            .accessibilityActions { MenuEntryActions(entries: EssentialsGrid.menuEntries(for: tab, in: tabManager)) }
            .focusable(interactions: .activate)
            .onKeyPress(keys: [.return, .space]) { _ in
                select()
                return .handled
            }
            .contextMenu { MenuEntriesView(entries: EssentialsGrid.menuEntries(for: tab, in: tabManager)) }
    }

    private func select() {
        tabManager.selectedTabID = tab.id
        tabManager.isCommandBarVisible = false
    }

    /// one click shows the page as it is; the second of a plain pair goes home, or refreshes there.
    /// ⌘ on an away tile splits its page off
    private func click(_ event: NSEvent?) {
        let held = event?.modifierFlags.intersection([.shift, .control, .option, .command]) ?? []
        if held == .command, tab.isOffPinnedURL {
            tabManager.separateFromPinned(tab)
        } else if held.isEmpty, (event?.clickCount ?? 1) >= 2, isSelected {
            if tab.isOffPinnedURL {
                tabManager.returnToPinnedURL(tab)
            } else if !broughtUp, !tab.isLoading {
                tab.reload()
            }
        } else {
            broughtUp = !isSelected || tab.pendingURL != nil
            select()
        }
    }

    private var accessibilityState: String {
        var parts = ["favourite"]
        if isSelected { parts.append("selected") }
        if let unread = tab.unread { parts.append(UnreadBadge.spoken(unread)) }
        if tab.isMuted { parts.append("muted") }
        else if tab.isPlayingMediaContent { parts.append("playing audio") }
        if let host = (tab.url ?? tab.pendingURL)?.host() { parts.append(host) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var favicon: some View {
        if let favicon = tab.favicon {
            Image(nsImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: metrics.essentialFaviconSize, height: metrics.essentialFaviconSize)
                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
        } else {
            Image(systemName: "globe")
                .font(.system(size: metrics.essentialFaviconSize - 2))
                .foregroundStyle(ink.opacity(0.6))
                .frame(width: metrics.essentialFaviconSize, height: metrics.essentialFaviconSize)
        }
    }
}
