// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// Arc's View ▸ Show Toolbar: the url pill and navigation leave the sidebar for
/// a row above the page, on the window's backdrop
struct BrowserToolbar: View {
    static let shownKey = "showsToolbar"
    static let fullURLKey = "toolbarShowsFullURL"
    /// the row's distance from the window top, shared with the sidebar's top row
    static let top: CGFloat = 8
    static let height = SidebarMetrics.standard.rowHeight

    static var isShown: Bool { UserDefaults.standard.bool(forKey: shownKey) || WindowChrome.tabLayout == .top }

    @Environment(TabManager.self) private var tabManager
    @AppStorage(shownKey) private var isSet = false
    /// the window's middle in the row's own points
    @State private var windowMiddle: CGFloat?

    var body: some View {
        // a developer page shows the row on its own: the sidebar, while shown, keeps the navigation and address
        let own = isSet || tabManager.tabsOnTop
        let developer = tabManager.unlockedContentTab.flatMap { $0.isDevPage ? $0 : nil }
        // a developer page's address sits on the window's middle; any other page's on the row's
        ToolbarRow(centre: developer == nil ? nil : windowMiddle) {
            HStack(spacing: 6) {
                // the lights and toggle ride the sidebar off-window; with tabs on top the Library opens it
                if tabManager.tabsOnTop {
                    if tabManager.kind == .main { LibraryButton { tabManager.isLibraryOpen = true } }
                } else if tabManager.isSidebarCollapsed {
                    SidebarToggleButton()
                }
                if own {
                    NavigationControls()
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            HStack(spacing: 0) {
                if own || tabManager.isSidebarCollapsed { UrlField(inToolbar: true, alone: !own) }
            }
            HStack(spacing: 0) {
                if let developer {
                    DevBar(tab: developer)
                        .id(developer.id)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            windowMiddle = BrowserWindows.shared.window(of: tabManager).map { $0.frame.width / 2 - frame.minX }
        }
        .frame(height: Self.height)
        .environment(\.chromeInk, tabManager.blendedInk)
        .environment(\.accentSpace, nil)
    }
}

extension HorizontalAlignment {
    /// the middle of the address itself, apart from the buttons beside it
    static let address = HorizontalAlignment(AddressMiddle.self)
    private enum AddressMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.width / 2 }
    }
}

/// navigation at the leading edge, developer items at the trailing, the address's middle on `centre`.
/// short of room, in order: the items' toast shrinks, the address narrows to `least`, the address leaves
/// `centre` for the middle of the free span, the items fold
private struct ToolbarRow: Layout {
    private static let gap: CGFloat = 6, least: CGFloat = 160, most: CGFloat = 420
    /// in the row's own points; nil is the row's middle
    var centre: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width, centre = min(max(centre ?? width / 2, 0), width), gap = Self.gap
        let lead = subviews[0].sizeThatFits(.unspecified).width
        let wanted = min(subviews[1].sizeThatFits(.unspecified).width, Self.most), floor = min(wanted, Self.least)
        let folded = subviews[2].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
        var itemsRoom = CGFloat.zero, items = CGFloat.zero
        // the widest items that leave the address its place: centred whole, centred at its least, then off centre
        for room in [width - centre - gap - wanted / 2, width - centre - gap - floor / 2, width - lead - 2 * gap - floor, 0] {
            itemsRoom = max(0, room)
            items = subviews[2].sizeThatFits(ProposedViewSize(width: itemsRoom, height: nil)).width
            if items > folded + 1 { break }
        }
        let left = lead + gap, right = width - items - gap
        func middle(_ offered: CGFloat) -> (CGFloat, CGFloat) {
            let dimensions = subviews[1].dimensions(in: ProposedViewSize(width: offered, height: nil))
            return (dimensions[HorizontalAlignment.address], dimensions.width)
        }
        var offered = wanted
        var (mid, size) = middle(offered)
        let over = max(mid - (centre - left), (size - mid) - (right - centre), 0)
        if over > 0 {
            offered = max(floor, size - 2 * over)
            (mid, size) = middle(offered)
        }
        var x = centre - mid
        if x < left - 0.5 || x + size > right + 0.5 {
            offered = min(wanted, max(0, right - left))
            (mid, size) = middle(offered)
            x = left + max(0, right - left - size) / 2
        }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(
            at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: offered, height: nil))
        subviews[2].place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(width: itemsRoom, height: nil))
    }
}
