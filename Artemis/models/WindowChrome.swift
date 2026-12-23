// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the rim of backdrop between the window's edge and the page card, in points.
/// the card's padding, corner radius, sidebar gap and peek overlay all derive
/// from this one setting; at 0 the page fills the window
enum WindowChrome {
    static let edgeInsetKey = "windowEdgeInset"
    static let sidebarOnRightKey = "sidebarOnRight"
    static var isSidebarOnRight: Bool { UserDefaults.standard.bool(forKey: sidebarOnRightKey) }
    static let tabsOnTopKey = "tabsOnTop"
    /// the Top layout is offered only in Fin's own build; elsewhere a stored Top lays out a sidebar
    nonisolated(unsafe) static var offersTop = Updates.buildChannel == nil
    static func allowsTop(_ stored: Bool) -> Bool { stored && offersTop }
    static var tabLayout: TabLayout {
        TabLayout(onTop: UserDefaults.standard.bool(forKey: tabsOnTopKey), onRight: isSidebarOnRight)
    }
    static let defaultEdgeInset: Double = 10
    /// 0 = full bleed; past ~16 the card starts looking lost on its backdrop
    static let range: ClosedRange<Double> = 0...16

    /// discrete 10-step sidebar widths: 160, 192, 224, 256, 288, 320, 352, 384, 416, 448
    static let sidebarWidthKey = "sidebarWidth"
    static let sidebarMinWidth: Double = 160
    static let sidebarMaxWidth: Double = 448
    static let sidebarStepWidth: Double = 32
    static let sidebarDefaultWidth: Double = 256
    static let sidebarWidthRange: ClosedRange<Double> = sidebarMinWidth...sidebarMaxWidth

    /// clamps a raw or stored width to `sidebarWidthRange` and snaps to the nearest 32pt step
    static func snappedSidebarWidth(_ raw: Double) -> Double {
        let clamped = min(max(raw, sidebarMinWidth), sidebarMaxWidth)
        let stepIndex = ((clamped - sidebarMinWidth) / sidebarStepWidth).rounded()
        return min(max(sidebarMinWidth + stepIndex * sidebarStepWidth, sidebarMinWidth), sidebarMaxWidth)
    }

    /// the narrowest grabbable sidebar/page gap; below it the resize strip
    /// moves onto the page's leading edge
    static let minGrabWidth: Double = 6

    /// the corner radius macOS 26 visibly clips a window to. never read it from
    /// the theme frame's layer: that reports 22 or 0 depending on state, not
    /// the 16 the mask uses
    static let outerWindowRadius: Double = 16

    /// continuous curve where a flush page card meets the pinned sidebar or docked panel
    static let seamCornerRadius: Double = 22

    /// the rim at which the card would square off; deliberately past `range`, so
    /// the widest rim still keeps a visible corner
    static let squaringInset: Double = 24

    /// rim 0 returns 0, so the window's own mask gives a flush card the system's rounding, tiled
    /// or not; past that the radius falls linearly from the outer radius to square at `squaringInset`
    static func cardRadius(inset: Double) -> Double {
        guard inset > 0 else { return 0 }
        return outerWindowRadius * (1 - min(inset, squaringInset) / squaringInset)
    }

    /// the corner the card shows: a flush card wears the window's own
    static func visibleRadius(inset: Double) -> Double { inset > 0 ? cardRadius(inset: inset) : outerWindowRadius }

    /// pulls a stored rim back inside `range`
    static func clampStoredEdgeInset() {
        guard let stored = UserDefaults.standard.object(forKey: edgeInsetKey) as? Double,
            !range.contains(stored)
        else { return }
        UserDefaults.standard.set(
            min(max(stored, range.lowerBound), range.upperBound), forKey: edgeInsetKey)
    }

    /// current value, for code outside a `View` (which uses `@AppStorage`)
    static var edgeInset: Double {
        UserDefaults.standard.object(forKey: edgeInsetKey) as? Double ?? defaultEdgeInset
    }
}

/// Top keeps `sidebarOnRight`, which then names the side the sidebar drawer opens from
enum TabLayout: String, CaseIterable {
    case left, right, top

    init(onTop: Bool, onRight: Bool) { self = WindowChrome.allowsTop(onTop) ? .top : onRight ? .right : .left }

    static var offered: [TabLayout] { WindowChrome.offersTop ? allCases : [.left, .right] }

    var title: String { rawValue.capitalized }

    static func binding(onTop: Binding<Bool>, onRight: Binding<Bool>) -> Binding<TabLayout> {
        Binding(
            get: { TabLayout(onTop: onTop.wrappedValue, onRight: onRight.wrappedValue) },
            set: { layout in
                onTop.wrappedValue = layout == .top
                if layout != .top { onRight.wrappedValue = layout == .right }
            })
    }
}
