// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// the content area when a split is shown: its panes tiled from the split's tree,
/// with resizable dividers between. clicking a pane focuses it and still reaches the page
struct SplitContentView: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(RearrangeDragState.self) private var rearrange
    @AppStorage("dimInactivePanes") private var dimInactive = false
    @AppStorage(SplitGap.matchesEdgeKey) private var gapMatchesEdge = true
    @AppStorage(SplitGap.customKey) private var customGap = SplitGap.defaultCustom
    @AppStorage(WindowChrome.edgeInsetKey) private var edgeInset = WindowChrome.defaultEdgeInset
    @AppStorage(SplitGap.innerCornersKey) private var innerCorners = true
    let group: SplitGroup
    /// the space whose tabs fill the panes: mid-swipe, not yet the current one
    let space: Space
    let onRetile: () -> Void

    /// each pane's window-space frame, for hit-testing clicks to focus
    /// unobserved: a pane moving every frame of an animation costs no pass of this view
    @State private var paneFrames = PaneFrames()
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
            let fits = PaneFit.all(
                of: root, in: container, gap: gap, radius: WindowChrome.visibleRadius(inset: edgeInset), inner: innerCorners)

            ZStack(alignment: .topLeading) {
                ForEach(fits.filter { $0.tab != RearrangeDragState.placeholderTab }) { fit in
                    if let t = space.tabs.first(where: { $0.id == fit.tab }) {
                        SplitPane(
                            tab: t, group: group, isFocused: t.id == tabManager.selectedTab?.id, corners: fit.corners(1), origin: fit.rest.origin,
                            dimInactive: dimInactive, accent: accent, cardBase: cardBase,
                            onFrameChange: { paneFrames.frames[t.id] = $0 }
                        )
                        .frame(width: fit.rest.width, height: fit.rest.height)
                        .position(x: fit.rest.midX, y: fit.rest.midY)
                    }
                }

                if let ph = fits.first(where: { $0.tab == RearrangeDragState.placeholderTab })?.rest {
                    PlaceholderPane(
                        tab: draggedTab, accent: tabManager.currentSpace.appearance.backdropMark,
                        ink: tabManager.currentSpace.appearance.chromeInk)
                        .frame(width: ph.width, height: ph.height)
                        .position(x: ph.midX, y: ph.midY)
                }

                ForEach(root.dividers(in: container, gap: gap)) { info in
                    let rect = info.rect, columns = info.axis == .columns
                    SplitDividerView(info: info, group: group, showsGrip: gap >= SplitGap.gripMinimum)
                        .frame(
                            width: columns ? max(rect.width, SplitGap.grabMinimum) : rect.width,
                            height: columns ? rect.height : max(rect.height, SplitGap.grabMinimum))
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            // a divider drag changes ratios, not these, so it stays instant
            .animation(Motion.pop, value: rearrange.isDragging)
            .animation(Motion.pop, value: rearrange.target)
        }
        .onChange(of: rearrange.previewRoot(for: group) ?? group.layoutRoot) { onRetile() }
        .onAppear { startFocusMonitor() }
        .onDisappear { stopFocusMonitor() }
    }

    private final class PaneFrames {
        var frames: [BrowserTab.ID: CGRect] = [:]
    }

    private var draggedTab: BrowserTab? {
        guard let id = rearrange.draggedID else { return nil }
        return tabManager.currentSpace.tabs.first { $0.id == id }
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
            if !onBar, let hit = paneFrames.frames.first(where: { shown.contains($0.key) && $0.value.contains(point) })?.key,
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

/// a pane of a split in `container`, between abutting its neighbours and a gap apart from them
struct PaneFit: Identifiable {
    let tab: BrowserTab.ID
    private let abut: CGRect
    let rest: CGRect
    /// the edges on a gap the split this one turns into has along all of them, which stay at rest
    private let keeps: (minX: Bool, maxX: Bool, minY: Bool, maxY: Bool)
    private let container: CGRect
    let radius: CGFloat
    private let inner: Bool
    var id: BrowserTab.ID { tab }

    static func all(
        of root: SplitNode, in container: CGRect, gap: CGFloat, radius: CGFloat, inner: Bool, keeping: SplitNode? = nil
    ) -> [PaneFit] {
        let kept = keeping?.dividers(in: container, gap: gap) ?? []
        let columns = kept.filter { $0.axis == .columns }.map(\.rect), rows = kept.filter { $0.axis == .rows }.map(\.rect)
        return zip(root.paneFrames(in: container, gap: 0), root.paneFrames(in: container, gap: gap)).map { a, b in
            let r = b.rect
            func across(_ d: CGRect) -> Bool { d.minY <= r.minY + 1 && d.maxY >= r.maxY - 1 }
            func along(_ d: CGRect) -> Bool { d.minX <= r.minX + 1 && d.maxX >= r.maxX - 1 }
            return PaneFit(
                tab: b.tab, abut: a.rect, rest: r,
                keeps: (
                    columns.contains { abs($0.maxX - r.minX) <= 1 && across($0) }, columns.contains { abs($0.minX - r.maxX) <= 1 && across($0) },
                    rows.contains { abs($0.maxY - r.minY) <= 1 && along($0) }, rows.contains { abs($0.minY - r.maxY) <= 1 && along($0) }
                ), container: container, radius: radius, inner: inner)
        }
    }

    /// the pane `grow` of the way from abutting to at rest
    func frame(_ grow: CGFloat) -> CGRect {
        guard grow < 1 else { return rest }
        func mix(_ x: CGFloat, _ y: CGFloat, unless kept: Bool) -> CGFloat { kept ? y : x + (y - x) * grow }
        let minX = mix(abut.minX, rest.minX, unless: keeps.minX), maxX = mix(abut.maxX, rest.maxX, unless: keeps.maxX)
        let minY = mix(abut.minY, rest.minY, unless: keeps.minY), maxY = mix(abut.maxY, rest.maxY, unless: keeps.maxY)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// the card's rounding; with inner corners off, only corners on the split's outline take it.
    /// a corner inside the outline rounds as far as its less open edge, so abutting panes meet square
    func corners(_ grow: CGFloat) -> RectangleCornerRadii {
        let rect = frame(grow)
        let left = rect.minX <= container.minX + 1, right = rect.maxX >= container.maxX - 1
        let top = rect.minY <= container.minY + 1, bottom = rect.maxY >= container.maxY - 1
        func open(_ edge: Bool, _ x: CGFloat, _ rest: CGFloat) -> CGFloat { edge || abs(x - rest) < 0.01 ? 1 : grow }
        let l = open(left, rect.minX, rest.minX), rt = open(right, rect.maxX, rest.maxX)
        let t = open(top, rect.minY, rest.minY), b = open(bottom, rect.maxY, rest.maxY)
        func r(_ a: Bool, _ b: Bool, _ g: CGFloat) -> CGFloat { a && b ? radius : inner ? radius * g : 0 }
        return RectangleCornerRadii(
            topLeading: r(top, left, min(t, l)), bottomLeading: r(bottom, left, min(b, l)),
            bottomTrailing: r(bottom, right, min(b, rt)), topTrailing: r(top, right, min(t, rt)))
    }

    /// its outline at `grow`. a corner never quite squares, as only paths of the same points blend into each other
    func outline(_ grow: CGFloat) -> CGPath {
        var radii = corners(grow)
        radii.topLeading = max(radii.topLeading, 0.001)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: frame(grow)).cgPath
    }

    /// the sides the abutting frame holds past the resting one
    var grown: [Edge] {
        let s = frame(0), r = rest
        return [(Edge.leading, r.minX - s.minX), (.trailing, s.maxX - r.maxX), (.top, r.minY - s.minY), (.bottom, s.maxY - r.maxY)]
            .filter { $0.1 > 0.01 }.map(\.0)
    }
}

/// a switch to or from a split: gaps only one side has open or close and those both have stay, on the clock
/// of the fade that shows the incoming pages, so the last gap shuts as that fade ends
enum SplitMorph {
    /// how many times slower a switch plays: the lab films slow motion
    #if ARTEMIS_LAB
        nonisolated(unsafe) static var pace = 1.0
        /// seconds from each switch reaching the card to its morph's start
        nonisolated(unsafe) static var waits: [Double] = []
    #else
        static let pace = 1.0
    #endif
    static var spring: Spring { Spring(duration: 0.26 * pace, bounce: 0) }
    /// the longest a switch waits for its panes to present, and for the leaving pages' edges to sample
    static let presentCap = Duration.milliseconds(250), sampleCap = Duration.milliseconds(250)
}

/// the outermost line of a page along each side, sampled once as a switch starts
struct PaneEdges {
    var sides: [Edge: NSImage] = [:]

    /// the sides of `root`'s panes that face another pane, as far as WebKit hands them back within `cap`
    static func sample(_ root: SplitNode, tabs: [BrowserTab], in size: CGSize, cap: Duration) async -> [BrowserTab.ID: PaneEdges] {
        var found: [BrowserTab.ID: PaneEdges] = [:], left = 0
        let container = CGRect(origin: .zero, size: size)
        for pane in root.paneFrames(in: container, gap: splitPaneGap) {
            guard let webView = tabs.first(where: { $0.id == pane.tab })?.madeWebView, webView.window != nil else { continue }
            let b = webView.bounds, r = pane.rect, flipped = webView.isFlipped
            let sides: [(Edge, Bool, CGRect)] = [
                (.leading, r.minX > 1, CGRect(x: b.minX, y: b.minY, width: 1, height: b.height)),
                (.trailing, r.maxX < size.width - 1, CGRect(x: b.maxX - 1, y: b.minY, width: 1, height: b.height)),
                (.top, r.minY > 1, CGRect(x: b.minX, y: flipped ? b.minY : b.maxY - 1, width: b.width, height: 1)),
                (.bottom, r.maxY < size.height - 1, CGRect(x: b.minX, y: flipped ? b.maxY - 1 : b.minY, width: b.width, height: 1)),
            ]
            for (side, inner, rect) in sides where inner {
                let config = WKSnapshotConfiguration()
                config.rect = rect
                config.afterScreenUpdates = false
                left += 1
                webView.takeSnapshot(with: config) { image, _ in
                    left -= 1
                    found[pane.tab, default: PaneEdges()].sides[side] = image
                }
            }
        }
        let end = ContinuousClock.now + cap
        while left > 0, ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(4))
        }
        return found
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
    let corners: RectangleCornerRadii
    /// where the pane rests in the split
    let origin: CGPoint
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
            WebViewContainer(tab: tab, takesPage: !tabManager.isShowing(tab) || tabManager.displayedSplitGroup?.id == group.id)
                // a container rebuild (new web view, same tab) re-mounts the host
                .id("\(tab.id)#\(tab.webViewGeneration)")
                .opacity(tab.loadError == nil ? 1 : 0)
            if tab.loadError != nil {
                ErrorPage(tab: tab)
                    .environment(\.chromeInk, tabManager.currentSpace.appearance.cardInk)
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
        .overlay {
            shape
                .strokeBorder(ringed ? accent.opacity(0.9) : tabManager.currentSpace.appearance.chromeInk.opacity(0.08), lineWidth: ringWidth)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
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
            // a field being typed in, or a Peek over the split, keeps the keyboard
            if tabManager.peekTab == nil, let host = tab.webHost, !(host.window?.firstResponder is NSText) { host.focusHostedWebView() }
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
        private var isDragging = false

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

        /// a handle taken away mid-drag may get no mouse-up
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { endDrag() }
        }

        /// commits on the next turn: the handle can go while SwiftUI is updating
        private func endDrag() {
            guard isDragging else { return }
            isDragging = false
            if let onCommit { DispatchQueue.main.async(execute: onCommit) }
        }

        private func axisValue(_ event: NSEvent) -> CGFloat {
            orientation == .columns ? event.locationInWindow.x : event.locationInWindow.y
        }

        override func mouseDown(with event: NSEvent) {
            DragCursor.hold(orientation == .columns ? .resizeLeftRight : .resizeUpDown)
            last = axisValue(event)
            isDragging = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging else { return }
            let cur = axisValue(event)
            var delta = cur - last
            // window y is bottom-up: dragging down (shrinking the top pane) is a
            // negative dy, but should grow the upper pane `i`, so invert for rows
            if orientation == .rows { delta = -delta }
            onDrag?(delta)
            last = cur
        }

        override func mouseUp(with event: NSEvent) { endDrag() }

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
