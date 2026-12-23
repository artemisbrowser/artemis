// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the content area when a split is shown: its panes tiled from the split's tree,
/// with resizable dividers between. clicking a pane focuses it and still reaches the page
struct SplitContentView: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(RearrangeDragState.self) private var rearrange
    @AppStorage("dimInactivePanes") private var dimInactive = false
    @AppStorage(SplitGap.matchesEdgeKey) private var gapMatchesEdge = true
    @AppStorage(SplitGap.customKey) private var customGap = SplitGap.defaultCustom
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    @AppStorage(WindowChrome.sidebarOnRightKey) private var sidebarOnRight = false
    @AppStorage(SplitGap.innerCornersKey) private var innerCorners = true
    let group: SplitGroup
    var hasLeadingDockedSeam: Bool = true
    var hasTrailingDockedSeam: Bool = false

    /// each pane's window-space frame, for hit-testing clicks to focus
    @State private var paneFrames: [BrowserTab.ID: CGRect] = [:]
    @State private var focusMonitor: Any?

    private var accent: Color { tabManager.currentSpace.appearance.accent }
    private var cardBase: Color { tabManager.currentSpace.appearance.cardBase }

    var body: some View {
        // panes sit in one flat layer keyed by tab id and never re-parent:
        // re-parenting tears a WKWebView from its host and blanks it
        GeometryReader { geo in
            let container = CGRect(origin: .zero, size: geo.size)
            let root = rearrange.previewRoot(for: group) ?? group.layoutRoot
            let gap = gapMatchesEdge ? edgeInset : customGap
            let frames = root.paneFrames(in: container, gap: gap)
            let dividers = root.dividers(in: container, gap: gap)

            ZStack(alignment: .topLeading) {
                ForEach(frames.filter { $0.tab != RearrangeDragState.placeholderTab }) { pane in
                    if let t = tabManager.currentSpace.tabs.first(where: { $0.id == pane.tab }) {
                        SplitPane(
                            tab: t, group: group, isFocused: t.id == tabManager.selectedTabID, origin: pane.rect.origin,
                            corners: corners(of: pane.rect, in: container),
                            dimInactive: dimInactive, accent: accent, cardBase: cardBase,
                            onFrameChange: { paneFrames[t.id] = $0 }
                        )
                        .frame(width: pane.rect.width, height: pane.rect.height)
                        .position(x: pane.rect.midX, y: pane.rect.midY)
                    }
                }

                if let ph = frames.first(where: { $0.tab == RearrangeDragState.placeholderTab }) {
                    PlaceholderPane(
                        tab: draggedTab, accent: tabManager.currentSpace.appearance.backdropMark,
                        ink: tabManager.currentSpace.appearance.chromeInk)
                        .frame(width: ph.rect.width, height: ph.rect.height)
                        .position(x: ph.rect.midX, y: ph.rect.midY)
                }

                ForEach(dividers) { d in
                    let columns = d.axis == .columns
                    SplitDividerView(info: d, group: group, showsGrip: gap >= SplitGap.gripMinimum)
                        .frame(
                            width: columns ? max(d.rect.width, SplitGap.grabMinimum) : d.rect.width,
                            height: columns ? d.rect.height : max(d.rect.height, SplitGap.grabMinimum))
                        .position(x: d.rect.midX, y: d.rect.midY)
                }
            }
            // a divider drag changes ratios, not these, so it stays instant
            .animation(Motion.pop, value: rearrange.isDragging)
            .animation(Motion.pop, value: rearrange.target)
        }
        .onAppear { startFocusMonitor() }
        .onDisappear { stopFocusMonitor() }
    }

    private var draggedTab: BrowserTab? {
        guard let id = rearrange.draggedID else { return nil }
        return tabManager.currentSpace.tabs.first { $0.id == id }
    }

    /// the card's rounding; with inner corners off, only corners on the split's outline take it.
    /// when flush against a pinned sidebar or docked panel, the adjacent outer corners match `seamCornerRadius`
    private func corners(of rect: CGRect, in container: CGRect) -> RectangleCornerRadii {
        let radius = WindowChrome.visibleRadius(inset: edgeInset)
        let onLeft = rect.minX <= container.minX + 1, onRight = rect.maxX >= container.maxX - 1
        let onTop = rect.minY <= container.minY + 1, onBottom = rect.maxY >= container.maxY - 1
        let left = innerCorners || onLeft, right = innerCorners || onRight
        let top = innerCorners || onTop, bottom = innerCorners || onBottom
        let flush = edgeInset == 0
        let leftSeam = flush && (sidebarOnRight ? hasTrailingDockedSeam : hasLeadingDockedSeam)
        let rightSeam = flush && (sidebarOnRight ? hasLeadingDockedSeam : hasTrailingDockedSeam)
        func r(_ vertical: Bool, _ horizontal: Bool, seamEdge: Bool, outerVertical: Bool) -> CGFloat {
            if seamEdge, outerVertical { return CGFloat(WindowChrome.seamCornerRadius) }
            return vertical && horizontal ? CGFloat(radius) : 0
        }
        return RectangleCornerRadii(
            topLeading: r(top, left, seamEdge: leftSeam && onLeft, outerVertical: onTop),
            bottomLeading: r(bottom, left, seamEdge: leftSeam && onLeft, outerVertical: onBottom),
            bottomTrailing: r(bottom, right, seamEdge: rightSeam && onRight, outerVertical: onBottom),
            topTrailing: r(top, right, seamEdge: rightSeam && onRight, outerVertical: onTop))
    }

    // MARK: - Click-to-focus

    /// focuses whichever pane a left-mouse-down in this window lands in and passes the
    /// event on; SwiftUI taps don't reach reliably over a WKWebView
    private func startFocusMonitor() {
        stopFocusMonitor()
        focusMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let window = event.window, BrowserWindows.shared.manager(for: window) === tabManager,
                let content = window.contentView, let shown = tabManager.displayedSplitGroup
            else { return event }
            // NSEvent is bottom-left origin; SwiftUI .global is top-left
            let point = CGPoint(
                x: event.locationInWindow.x,
                y: content.bounds.height - event.locationInWindow.y)
            // the ⌘L bar grown from the pill is drawn in the window's own hosting view
            let onAddressBar = tabManager.isCommandBarVisible && tabManager.addressBarOrigin != nil
                && tabManager.addressBarFrame?.contains(point) == true
            let onBar = onAddressBar || content.superview?.hitTest(event.locationInWindow).map { view in
                sequence(first: view, next: { $0.superview }).contains { $0 is CommandBarHost }
            } == true
            // frames outlive a pane that has left the split
            if !onBar, let hit = paneFrames.first(where: { shown.contains($0.key) && $0.value.contains(point) })?.key,
                tabManager.selectedTabID != hit
            {
                tabManager.selectedTabID = hit
                tabManager.isCommandBarVisible = false
            }
            return event
        }
    }

    private func stopFocusMonitor() {
        if let focusMonitor { NSEvent.removeMonitor(focusMonitor) }
        focusMonitor = nil
    }
}

/// the gap between panes: the window's edge thickness, or a separation of its own
enum SplitGap {
    static let matchesEdgeKey = "splitGapMatchesEdge"
    static let customKey = "splitPaneGap"
    static let innerCornersKey = "splitInnerCorners"
    static let defaultCustom = 10.0
    static let range: ClosedRange<Double> = 0...16
    /// a divider's hit area spreads over the panes' edges to at least this
    static let grabMinimum: CGFloat = 10
    /// narrower gaps hide the divider's capsule, which would sit on the pages
    static let gripMinimum: CGFloat = 6
}

/// the gap between panes now, for code outside a `View`
var splitPaneGap: CGFloat {
    let defaults = UserDefaults.standard
    return defaults.object(forKey: SplitGap.matchesEdgeKey) as? Bool ?? true
        ? WindowChrome.edgeInset : defaults.object(forKey: SplitGap.customKey) as? Double ?? SplitGap.defaultCustom
}

/// a pane's top band: a quick drag moves the window, a still hold picks the pane up to re-tile the split.
/// the pickup only starts the drag; MainView's monitor tracks and commits it
struct PaneGrip: NSViewRepresentable {
    static let holdKey = "splitPaneHold"
    /// milliseconds
    static let defaultHold = 400.0
    static let holdRange: ClosedRange<Double> = 150...1000

    /// the press point in the band, top-left origin
    let onPickUp: (CGPoint) -> Void

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) { view.onPickUp = onPickUp }

    final class GripView: NSView {
        var onPickUp: ((CGPoint) -> Void)?
        /// a released press is replayed to the page below, past this view
        private var passing = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { passing ? nil : super.hitTest(point) }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let hold = UserDefaults.standard.object(forKey: PaneGrip.holdKey) as? Double ?? PaneGrip.defaultHold
            let deadline = Date(timeIntervalSinceNow: hold / 1000)
            let from = event.locationInWindow
            while let next = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp], until: deadline, inMode: .eventTracking, dequeue: true)
            {
                if next.type == .leftMouseUp {
                    passing = true
                    window.sendEvent(event)
                    window.sendEvent(next)
                    passing = false
                    return
                }
                let to = next.locationInWindow
                if max(abs(to.x - from.x), abs(to.y - from.y)) > PageDragBand.slop {
                    WindowDragStrip.drag(window, with: next)
                    return
                }
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            onPickUp?(convert(from, from: nil))
        }

        override func mouseDragged(with event: NSEvent) {}
    }
}

/// one resizable divider in a gap between panes; dragging adjusts the node and
/// boundary it was computed for
private struct SplitDividerView: View {
    @Environment(TabManager.self) private var tabManager
    let info: SplitDividerInfo
    let group: SplitGroup
    let showsGrip: Bool

    var body: some View {
        let isCols = info.axis == .columns
        ZStack {
            Capsule()
                .fill(tabManager.currentSpace.appearance.chromeInk.opacity(0.22))
                .frame(width: isCols ? 3 : 28, height: isCols ? 28 : 3)
                .opacity(showsGrip ? 1 : 0)
                .accessibilityHidden(true)
            SplitDivider(
                orientation: info.axis,
                onDrag: { delta in
                    group.resize(
                        path: info.path, boundary: info.boundary,
                        by: delta / max(info.axisLength, 1))
                },
                onCommit: { tabManager.commitSplitLayout(group) })
        }
    }
}

/// one pane of a split: a tab's web view under a focus ring; linking and closing live in its page's context menu
private struct SplitPane: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(RearrangeDragState.self) private var rearrange
    let tab: BrowserTab
    let group: SplitGroup
    let isFocused: Bool
    /// the pane's top-left in `splitRearrangeSpace`
    let origin: CGPoint
    let corners: RectangleCornerRadii
    let dimInactive: Bool
    let accent: Color
    let cardBase: Color
    let onFrameChange: (CGRect) -> Void

    /// the accent ring shows briefly when focus arrives, then gives way to the hairline
    @State private var flashing = false

    /// the toolbar row's developer items act on the focused pane, so its ring stays
    private var ringed: Bool { flashing || isFocused && tab.isDevPage }
    private var ringWidth: CGFloat { ringed ? 2 : 1 }
    private var shape: UnevenRoundedRectangle { UnevenRoundedRectangle(cornerRadii: corners, style: .continuous) }
    private var isLinkSource: Bool { group.isLinked && group.linkSourceID == tab.id }
    private var isLinkTarget: Bool { group.isLinked && group.linkTargetID == tab.id }

    var body: some View {
        ZStack {
            cardBase
            WebViewContainer(tab: tab)
                // a container rebuild (new web view, same tab) re-mounts the host
                .id("\(tab.id)#\(tab.webViewGeneration)")
                .opacity(tab.loadError == nil ? 1 : 0)
            if tab.loadError != nil {
                ErrorPage(tab: tab)
            }
            SavedCopyLabel(tab: tab)
        }
        .pageDialog(for: tab)
        .translateSelection(for: tab)
        .overlay(alignment: .top) {
            PageLoadBar(
                tab: tab, accent: PageLoadBar.accent(for: tabManager.currentSpace.appearance),
                leadingCorner: corners.topLeading, trailingCorner: corners.topTrailing)
                .padding(.top, ringWidth)
        }
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(ringed ? accent.opacity(0.9) : tabManager.currentSpace.appearance.chromeInk.opacity(0.08), lineWidth: ringWidth)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            PaneGrip { rearrange.begin(group, pane: tab.id, at: CGPoint(x: origin.x + $0.x, y: origin.y + $0.y)) }
                .frame(height: PageDragBand.height)
        }
        .overlay(alignment: .topLeading) { linkBadge }
        .opacity(dimInactive && !isFocused ? 0.5 : 1)
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split pane, \(tab.displayTitle)")
        .accessibilityActions {
            Button(group.isLinked ? "Unlink Panes" : "Open Links in Other Pane") {
                if group.isLinked {
                    tabManager.clearSplitLink(group)
                } else if let follower = group.follower(of: tab.id) {
                    tabManager.setSplitLink(group, source: tab.id, target: follower)
                }
            }
            Button("Close This Pane") { tabManager.removeFromSplit(tab) }
        }
        // for the click-to-focus monitor only; the drop hit-test uses the tree's frames
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { onFrameChange($0) }
        .task(id: isFocused) {
            flashing = isFocused
            guard isFocused else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { flashing = false }
        }
        .animation(Motion.fade, value: flashing)
    }

    private func paneTitle(_ id: BrowserTab.ID?) -> String {
        tabManager.currentSpace.tabs.first { $0.id == id }?.displayTitle ?? "the other pane"
    }

    @ViewBuilder
    private var linkBadge: some View {
        if isLinkSource || isLinkTarget {
            Image(systemName: isLinkSource ? "arrow.right.circle.fill" : "arrow.down.right.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(accent)
                .padding(8)
                .tooltip(isLinkSource ? "Links open in \(paneTitle(group.linkTargetID))" : "Links from \(paneTitle(group.linkSourceID)) open here")
        }
    }
}

/// what a drag in the content shows besides the in-layout placeholder: the drop
/// guides, the single-page region highlight and the floating ghost. drawn in
/// `splitRearrangeSpace`, never hit-testing
struct RearrangeOverlay: View {
    @Environment(RearrangeDragState.self) private var rearrange
    @Environment(TabManager.self) private var tabManager
    @AppStorage("showSplitDropGuides") private var showDropGuides = true
    let accent: Color

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showDropGuides, let guide = rearrange.dropGuide() {
                dropGuideCanvas(guide)
                    .frame(width: guide.size.width, height: guide.size.height)
                    .transition(.opacity)
            }
            if let region = rearrange.regionRect {
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .fill(.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                            .strokeBorder(
                                accent.opacity(0.6),
                                style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
                    .frame(width: max(region.width - 6, 0), height: max(region.height - 6, 0))
                    .position(x: region.midX, y: region.midY)
            }
            if rearrange.showsFloatingGhost, let tab = draggedTab {
                ghost(tab).position(rearrange.cursor)
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.fade, value: rearrange.regionRect)
        .animation(Motion.fade, value: rearrange.isDragging)
    }

    private var draggedTab: BrowserTab? {
        guard let id = rearrange.draggedID else { return nil }
        return tabManager.currentSpace.tabs.first { $0.id == id }
    }

    /// the lines between zones that drop differently
    private func dropGuideCanvas(_ guide: RearrangeDragState.DropGuide) -> some View {
        Canvas { ctx, _ in
            ctx.stroke(
                guide.lines, with: .color(accent.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
    }

    /// the predicted region scaled down, aspect preserved
    private var ghostSize: CGSize {
        guard let r = rearrange.regionRect, r.width > 0, r.height > 0 else {
            return CGSize(width: 132, height: 96)
        }
        let s = min(170 / max(r.width, r.height), 0.5)
        return CGSize(width: max(r.width * s, 64), height: max(r.height * s, 54))
    }

    private func ghost(_ tab: BrowserTab) -> some View {
        let size = ghostSize
        return VStack(spacing: 7) {
            favicon(tab)
            Text(tab.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .frame(width: size.width, height: size.height)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .animation(Motion.pop, value: size)
    }

    @ViewBuilder
    private func favicon(_ tab: BrowserTab) -> some View {
        if let icon = tab.favicon {
            Image(nsImage: icon)
                .resizable().scaledToFit()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
        } else {
            Image(systemName: "globe")
                .font(.system(size: 18))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 22, height: 22)
        }
    }
}

/// the leaf in the preview tree where a dragged pane would land
private struct PlaceholderPane: View {
    let tab: BrowserTab?
    let accent: Color
    let ink: Color

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
            .fill(ink.opacity(0.12))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(accent.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
            .overlay {
                if let tab {
                    VStack(spacing: 7) {
                        if let icon = tab.favicon {
                            Image(nsImage: icon)
                                .resizable().scaledToFit()
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
                        } else {
                            Image(systemName: "globe")
                                .font(.system(size: 20))
                                .foregroundStyle(ink.opacity(0.7))
                        }
                        Text(tab.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(ink.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 12)
                    }
                }
            }
    }
}

/// AppKit-backed resize strip between two panes; reports the drag as a running
/// delta in points along the split axis
struct SplitDivider: NSViewRepresentable {
    let orientation: SplitOrientation
    let onDrag: (CGFloat) -> Void
    let onCommit: () -> Void

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: Handle, context: Context) { configure(nsView) }

    private func configure(_ view: Handle) {
        view.orientation = orientation
        view.onDrag = onDrag
        view.onCommit = onCommit
    }

    final class Handle: NSView {
        var orientation: SplitOrientation = .columns
        var onDrag: ((CGFloat) -> Void)?
        var onCommit: (() -> Void)?
        private var last: CGFloat = 0

        private var monitor: Any?
        private var claimed = false

        deinit { monitor.map(NSEvent.removeMonitor) }

        /// the pages under a zero gap set their cursor after any view's, so moves over the divider never reach them
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window.map { window in
                NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self, weak window] event in
                    guard let self, let window, event.window === window else { return event }
                    let inside = !isHiddenOrHasHiddenAncestor && bounds.contains(convert(event.locationInWindow, from: nil))
                    defer { claimed = inside }
                    guard inside else {
                        if claimed { NSCursor.arrow.set() }
                        return event
                    }
                    (orientation == .columns ? NSCursor.resizeLeftRight : .resizeUpDown).set()
                    return nil
                }
            }
        }

        private func axisValue(_ event: NSEvent) -> CGFloat {
            orientation == .columns ? event.locationInWindow.x : event.locationInWindow.y
        }

        override func mouseDown(with event: NSEvent) {
            DragCursor.hold(orientation == .columns ? .resizeLeftRight : .resizeUpDown)
            last = axisValue(event)
        }

        override func mouseDragged(with event: NSEvent) {
            let cur = axisValue(event)
            var delta = cur - last
            // window y is bottom-up: dragging down (shrinking the top pane) is a
            // negative dy, but should grow the upper pane `i`, so invert for rows
            if orientation == .rows { delta = -delta }
            onDrag?(delta)
            last = cur
        }

        override func mouseUp(with event: NSEvent) {
            onCommit?()
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
        override func accessibilityLabel() -> String? { "Resize panes" }
        override func accessibilityOrientation() -> NSAccessibilityOrientation {
            orientation == .columns ? .vertical : .horizontal
        }
        /// VoiceOver's increment grows the first pane by 20pt
        override func accessibilityPerformIncrement() -> Bool { nudge(20) }
        override func accessibilityPerformDecrement() -> Bool { nudge(-20) }

        private func nudge(_ delta: CGFloat) -> Bool {
            onDrag?(delta)
            onCommit?()
            return true
        }
    }
}
