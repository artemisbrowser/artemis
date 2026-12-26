// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the sidebar's one drag, fed by tab rows and favourite tiles alike. every
/// gesture reports into `contentSpace`, where the ghost and drop indicators draw
/// above the scroll view's clip
@Observable
final class SidebarDragState {
    /// the shared coordinate space the gesture, frames and overlay all use
    static let contentSpace = "sidebarContent"
    /// `contentSpace` as a panel sees it with its space shown, wherever the strip stands:
    /// a space switch or slide changes no frame in it
    static let panelSpace = "sidebarPanel"

    /// the item being dragged, or nil at rest
    var tab: BrowserTab? { didSet { tellManager() } }
    /// when dragging a whole split as a unit, the group being moved (`tab` holds a
    /// representative pane for the ghost). nil for ordinary single-tab drags
    var group: SplitGroup? { didSet { tellManager() } }
    /// when dragging a folder, the folder itself — it carries no tab, so every
    /// path that assumes one has to ask for this first
    var folder: TabFolder? { didSet { tellManager() } }
    /// whether it was picked up from the favourites grid (vs the tab list)
    var fromEssentials = false
    /// the cursor in `contentSpace`
    var location: CGPoint = .zero {
        didSet {
            let target = dropTarget(at: location)
            if target != spaceDropTarget { spaceDropTarget = target }
            if isDragging { onMove?(location) }
        }
    }
    /// each move of a drag, then nil as it ends; the sidebar's list scrolls from it
    @ObservationIgnored var onMove: ((CGPoint?) -> Void)?
    /// the cursor's offset from the dragged item's top-left corner at pickup, so
    /// the ghost keeps the grab alignment (grab the left edge → ghost's left edge
    /// stays under the cursor) instead of snapping its centre to the cursor
    var grabOffset: CGSize = .zero
    /// bumped on release; the sidebar observes it to commit the drop
    var dropTick = 0
    /// the cursor is over the content area as a split drop (not over the
    /// sidebar), so the drop tiles instead of reordering
    var isOverContent = false
    /// the sidebar's window-space frame (pinned or floating overlay), so the
    /// content drop-to-split can ignore drags that are still over the sidebar —
    /// the overlay sidebar floats above the web card, so geometry alone isn't enough
    @ObservationIgnored var sidebarFrame: CGRect = .zero

    /// the gutter scroller's thumb in window space, zero when there is none; the resize grip gives way to it
    var scrollerThumb: CGRect = .zero

    /// frames of the space icons at the sidebar's foot, in `contentSpace`, while
    /// the switcher is on screen, so a tab dropped on one moves into that space
    @ObservationIgnored var spaceDropFrames: [UUID: CGRect] = [:]

    var isDragging: Bool { tab != nil || folder != nil }

    /// the window whose panels hear of the drag, told at once: its last window may have closed mid-drag
    @ObservationIgnored weak var manager: TabManager? { didSet { tellManager() } }
    private func tellManager() {
        manager?.sidebarDrag = isDragging ? PanelDrag(tab: tab?.id, folder: folder?.id, group: group?.id) : nil
    }

    /// the space icon under the cursor mid-drag, or nil. Stored, so the icons
    /// redraw when the cursor crosses onto or off one, not on every move
    private(set) var spaceDropTarget: UUID?

    /// favourites are global, so they're never a candidate for moving into a
    /// space; nor is a folder, which would have to take its whole subtree across
    private func dropTarget(at point: CGPoint) -> UUID? {
        guard let tab, !tab.isEssential, group == nil, folder == nil else { return nil }
        return spaceDropFrames.first { $0.value.contains(point) }?.key
    }

    func begin(_ tab: BrowserTab, fromEssentials: Bool, at p: CGPoint, grab: CGSize) {
        DragCursor.hold()
        self.tab = tab
        group = nil
        folder = nil
        self.fromEssentials = fromEssentials
        grabOffset = grab
        location = p
    }

    /// begin dragging a whole split as a unit (move it, don't break it apart)
    func beginGroup(_ group: SplitGroup, representative: BrowserTab, at p: CGPoint, grab: CGSize) {
        DragCursor.hold()
        self.group = group
        tab = representative
        folder = nil
        fromEssentials = false
        grabOffset = grab
        location = p
    }

    /// begin dragging a folder — everything filed under it moves with it
    func beginFolder(_ folder: TabFolder, at p: CGPoint, grab: CGSize) {
        DragCursor.hold()
        self.folder = folder
        tab = nil
        group = nil
        fromEssentials = false
        grabOffset = grab
        location = p
    }

    func end() {
        onMove?(nil)
        dropTick &+= 1
    }

    func clear() {
        onMove?(nil)
        tab = nil
        group = nil
        folder = nil
        fromEssentials = false
        grabOffset = .zero
        isOverContent = false
        spaceDropTarget = nil
    }
}

/// what a sidebar drag carries, for the rows it dims
struct PanelDrag: Equatable {
    var tab: BrowserTab.ID?
    var folder: TabFolder.ID?
    var group: SplitGroup.ID?
}

/// the favourites grid's balanced-row geometry, computed rather than read back
/// from the reflowing tile frames: one source for the layout and the drag math
struct EssentialsGridMath {
    /// rows of four that fill up from the first, in place of up to five shared out evenly
    static let inFoursKey = "favouritesInFours"

    var width: CGFloat
    var origin: CGPoint
    var spacing: CGFloat
    var tileHeight: CGFloat
    var minTileWidth: CGFloat
    var inFours: Bool

    /// the tile count for each row, top to bottom, for a grid of `count` tiles
    func rowCounts(_ count: Int) -> [Int] {
        guard count > 0, width > 0 else { return count > 0 ? [count] : [] }
        let most = inFours ? 4 : 5
        let fit = max(1, min(most, Int((width + spacing) / (minTileWidth + spacing))))
        let rows = Int(ceil(Double(count) / Double(fit)))
        // a grid too narrow for four shares them out evenly too
        if inFours, fit == most { return (0 ..< rows).map { min(fit, count - $0 * fit) } }
        let base = count / rows
        let extra = count % rows
        return (0 ..< rows).map { base + ($0 < extra ? 1 : 0) }
    }

    /// width of a tile in a row that holds `n` of them
    func tileWidth(perRow n: Int) -> CGFloat {
        (width - spacing * CGFloat(max(n, 1) - 1)) / CGFloat(max(n, 1))
    }

    /// width of the tile in whichever row slot `i` falls in, for `count` slots
    func tileWidth(forSlot i: Int, count: Int) -> CGFloat {
        var idx = 0
        for n in rowCounts(count) {
            if i < idx + n { return tileWidth(perRow: n) }
            idx += n
        }
        return width
    }

    /// the row-major slot a point would insert at, among `count` tiles: each row
    /// owns down to the middle of the gap below it and columns split at tile
    /// centres, so it never oscillates
    func insertionIndex(at p: CGPoint, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let rows = rowCounts(count)
        var idx = 0
        var y = origin.y
        for (r, n) in rows.enumerated() {
            let isLast = r == rows.count - 1
            if p.y < y + tileHeight + spacing / 2 || isLast {
                let tileW = tileWidth(perRow: n)
                var col = 0
                for c in 0 ..< n {
                    let centreX = origin.x + CGFloat(c) * (tileW + spacing) + tileW / 2
                    if centreX < p.x { col += 1 } else { break }
                }
                return idx + min(col, n)
            }
            idx += n
            y += tileHeight + spacing
        }
        return count
    }
}

/// frames a drag hit-tests against, unobserved: they move with every scroll and resize step
final class ReportedFrames<Key: Hashable, Frame> {
    fileprivate var held: [Key: (frame: Frame, mounted: ContinuousClock.Instant)] = [:]
    /// in no order
    var all: [Frame] { held.values.map(\.frame) }
    subscript(key: Key) -> Frame? { held[key]?.frame }
}

/// keeps its frame in `panelSpace` up to date in `frames` while it is on screen
struct FrameReporter<Key: Hashable, Frame: Equatable & Sendable>: View {
    /// a moved row's old view can outlive the start of its new one: the later mount owns the key
    @State private var mounted = ContinuousClock.now
    let key: Key
    let frames: ReportedFrames<Key, Frame>
    let frame: @Sendable (CGRect) -> Frame

    var body: some View {
        Color.clear
            .onGeometryChange(for: Frame.self) { [frame] in
                frame($0.frame(in: .named(SidebarDragState.panelSpace)))
            } action: {
                if let held = frames.held[key], held.mounted > mounted { return }
                frames.held[key] = ($0, mounted)
            }
            .onDisappear { if frames.held[key]?.mounted == mounted { frames.held[key] = nil } }
    }
}
