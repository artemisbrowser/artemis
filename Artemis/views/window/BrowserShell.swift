// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// The window's sidebar and web card as AppKit views, each in its own hosting
/// view and placed by frame. Sliding the sidebar moves its view without laying
/// it out, and only the card's host resizes, so no animation frame re-lays out
/// the whole window. The agent panel is a third host on the trailing edge, moved the same way.
struct BrowserShell<Sidebar: View, Content: View, Panel: View>: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    struct Placement: Equatable {
        /// the sidebar host's frame along x, in window points
        var sidebarX: CGFloat
        var sidebarWidth: CGFloat
        /// hover-only strips at the sidebar host's edges; clicks pass through them
        var sidebarPassLeading: CGFloat
        var sidebarPassTrailing: CGFloat
        /// where the card's host starts; it runs to `contentTrailing` short of the window's trailing edge.
        /// every x is from the leading edge: right to left, the window's right
        var contentX: CGFloat
        var contentTrailing: CGFloat = 0
        /// how far the panel's host is in from the trailing edge, and its width
        var panelInset: CGFloat = 0
        var panelWidth: CGFloat = 0
        /// set while a mask on the sidebar's host draws the rig's page-side edge; a change springs it
        var edge: PanelEdge?
    }

    struct PanelEdge: Equatable {
        /// from the sidebar host's leading edge
        var x: CGFloat
        var shadow: Double
    }

    /// the state whose changes pick the motion: pinning, peeking, and the agent panel
    struct Cause: Equatable {
        var collapsed: Bool
        var overlayVisible: Bool
        var panelOpen: Bool
    }

    let sidebar: Sidebar
    let content: Content
    let panel: Panel
    let placement: Placement
    let cause: Cause
    let revealDuration: Double
    let sidebarScroll: SidebarScroll
    let onMiddleClick: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(cause: cause) }

    func makeNSView(context: Context) -> ShellView<Sidebar, Content, Panel> {
        let view = ShellView(sidebar: sidebar, content: content, panel: panel)
        view.sidebarHost.scroll = sidebarScroll
        view.sidebarHost.onMiddleClick = onMiddleClick
        view.move(to: placement, mirrored: context.environment.layoutDirection == .rightToLeft, spring: nil)
        return view
    }

    func updateNSView(_ view: ShellView<Sidebar, Content, Panel>, context: Context) {
        view.sidebarHost.rootView = sidebar
        view.contentHost.rootView = content
        view.panelHost.rootView = panel
        let last = context.coordinator.cause
        context.coordinator.cause = cause
        var spring: Spring?
        if cause.collapsed != last.collapsed {
            // pinning from the peek swaps layers in place, with no re-slide
            spring = cause.overlayVisible ? nil : Motion.sidebarSpring
        } else if cause.overlayVisible != last.overlayVisible {
            spring = cause.collapsed ? Motion.sidebarRevealSpring(duration: revealDuration) : nil
        } else if cause.panelOpen != last.panelOpen {
            spring = Motion.sidebarSpring
        }
        if context.transaction.disablesAnimations { spring = nil }
        view.move(to: placement, mirrored: context.environment.layoutDirection == .rightToLeft, spring: spring)
    }

    final class Coordinator {
        var cause: Cause
        init(cause: Cause) { self.cause = cause }
    }
}

final class ShellView<Sidebar: View, Content: View, Panel: View>: NSView {
    let sidebarHost: PassthroughHostingView<Sidebar>
    let contentHost: NSHostingView<Content>
    let panelHost: NSHostingView<Panel>

    private var mirrored = false
    private var sidebarX = Glide()
    private var sidebarWidth = Glide()
    private var contentX = Glide()
    private var contentTrailing = Glide()
    private var panelInset = Glide()
    private var panelWidth: CGFloat = 0
    private var link: CADisplayLink?
    private var edge: BrowserShell<Sidebar, Content, Panel>.PanelEdge?
    /// the edge's shadow, under the masked host and moved with it
    private let edgeShadow = InertView()
    private var edgeSlides = 0

    init(sidebar: Sidebar, content: Content, panel: Panel) {
        sidebarHost = PassthroughHostingView(rootView: sidebar)
        contentHost = NSHostingView(rootView: content)
        panelHost = NSHostingView(rootView: panel)
        super.init(frame: .zero)
        // frames are set here, so the hosts publish no sizing constraints, and
        // the window's hidden titlebar is no safe area to them
        contentHost.sizingOptions = []
        contentHost.safeAreaRegions = []
        sidebarHost.sizingOptions = []
        sidebarHost.safeAreaRegions = []
        panelHost.sizingOptions = []
        panelHost.safeAreaRegions = []
        addSubview(contentHost)
        addSubview(panelHost)
        edgeShadow.wantsLayer = true
        addSubview(edgeShadow)
        addSubview(sidebarHost)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func move(to placement: BrowserShell<Sidebar, Content, Panel>.Placement, mirrored: Bool, spring: Spring?) {
        let now = CACurrentMediaTime()
        // a sidebar leaving the window drops the keyboard its own fields hold,
        // and nothing else's. deferred: resigning a SwiftUI field writes its state
        if sidebarX.target + sidebarWidth.target > 0, placement.sidebarX + placement.sidebarWidth <= 0 {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window,
                    (window.firstResponder as? NSView)?.isDescendant(of: sidebarHost) == true
                else { return }
                window.makeFirstResponder(nil)
            }
        }
        sidebarX.set(placement.sidebarX, spring: spring, at: now)
        // the rig animates its own width inside the host; a host that springs
        // its width would re-lay out the whole sidebar every frame
        sidebarWidth.set(placement.sidebarWidth, spring: nil, at: now)
        contentX.set(placement.contentX, spring: spring, at: now)
        contentTrailing.set(placement.contentTrailing, spring: spring, at: now)
        panelInset.set(placement.panelInset, spring: spring, at: now)
        panelWidth = placement.panelWidth
        self.mirrored = mirrored
        sidebarHost.passLeading = mirrored ? placement.sidebarPassTrailing : placement.sidebarPassLeading
        sidebarHost.passTrailing = mirrored ? placement.sidebarPassLeading : placement.sidebarPassTrailing
        let from = edge?.x
        edge = placement.edge
        place(at: now)
        if let from, let to = edge?.x, from != to { slideEdge(by: from - to) }
        if !isSettled(at: now), link == nil {
            let link = displayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    override func layout() {
        super.layout()
        place(at: CACurrentMediaTime())
    }

    // a display link retains its target; one left running would keep a
    // closed window's view tree alive
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil, let link else { return }
        link.invalidate()
        self.link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        place(at: now)
        if isSettled(at: now) {
            link.invalidate()
            self.link = nil
        }
    }

    private func isSettled(at now: CFTimeInterval) -> Bool {
        sidebarX.isSettled(at: now) && sidebarWidth.isSettled(at: now) && contentX.isSettled(at: now)
            && contentTrailing.isSettled(at: now) && panelInset.isSettled(at: now)
    }

    /// frames land on the pixel grid: an off-grid host renders the page soft
    private func place(at now: CFTimeInterval) {
        let height = bounds.height
        func rect(x: CGFloat, width: CGFloat) -> CGRect {
            backingAlignedRect(
                CGRect(x: mirrored ? bounds.width - x - width : x, y: 0, width: width, height: height),
                options: .alignAllEdgesNearest)
        }
        // the sidebar's host sits at its destination and a slide moves only its layer:
        // a host whose frame moves re-lays out its whole graph that frame
        let sidebar = rect(x: sidebarX.target, width: sidebarWidth.target)
        let slide = rect(x: sidebarX.value(at: now), width: sidebarWidth.value(at: now)).minX - sidebar.minX
        let x = contentX.value(at: now)
        let content = rect(x: x, width: max(bounds.width - x - contentTrailing.value(at: now), 0))
        let panel = rect(x: bounds.width - panelInset.value(at: now), width: panelWidth)
        if sidebarHost.frame != sidebar { sidebarHost.frame = sidebar }
        if contentHost.frame != content { contentHost.frame = content }
        if panelHost.frame != panel { panelHost.frame = panel }
        if edgeShadow.frame != sidebar { edgeShadow.frame = sidebar }
        // after the frames: a frame change can reset the layer's transform
        sidebarHost.layer?.setAffineTransform(CGAffineTransform(translationX: slide, y: 0))
        edgeShadow.layer?.setAffineTransform(CGAffineTransform(translationX: slide, y: 0))
        placeEdge()
    }

    /// the mask and shadow are one rounded slab ending at the edge; its far end lies off the host
    private func placeEdge() {
        guard let host = sidebarHost.layer, let under = edgeShadow.layer, edge != nil || host.mask != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let edge else {
            host.mask = nil
            under.sublayers = nil
            return
        }
        let width = sidebarHost.bounds.width + 2 * OverlayPanel.corner
        let slab = CGRect(
            x: mirrored ? sidebarHost.bounds.width - edge.x : edge.x - width, y: 0, width: width,
            height: sidebarHost.bounds.height)
        let mask = host.mask ?? CALayer()
        if host.mask == nil {
            mask.backgroundColor = .black
            mask.cornerRadius = OverlayPanel.corner
            mask.cornerCurve = .continuous
            host.mask = mask
        }
        mask.frame = slab
        let shadow = under.sublayers?.first ?? CALayer()
        if shadow.superlayer == nil {
            shadow.shadowColor = .black
            shadow.shadowRadius = OverlayPanel.shadowRadius
            under.addSublayer(shadow)
        }
        shadow.frame = slab
        shadow.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: slab.size), cornerWidth: OverlayPanel.corner,
            cornerHeight: OverlayPanel.corner, transform: nil)
        shadow.shadowOffset = CGSize(width: mirrored ? -OverlayPanel.shadowX : OverlayPanel.shadowX, height: 0)
        shadow.shadowOpacity = Float(edge.shadow)
    }

    private func slideEdge(by gap: CGFloat) {
        guard let mask = sidebarHost.layer?.mask, let shadow = edgeShadow.layer?.sublayers?.first else { return }
        edgeSlides += 1
        let gap = mirrored ? -gap : gap
        for layer in [mask, shadow] {
            layer.addSlide("position.x", gap: gap, curve: CASpringAnimation(Motion.panelSpring), key: "edge\(edgeSlides)")
        }
    }
}

/// draws, never hit-tests
private final class InertView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A hosting view whose edge strips track hover but let clicks reach what's below.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    var passLeading: CGFloat = 0
    var passTrailing: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? {
        // hits follow the drawn pixels, which a slide's layer transform moves off the frame
        let point = NSPoint(x: point.x - (layer?.affineTransform().tx ?? 0), y: point.y)
        let x = convert(point, from: superview).x
        guard x >= passLeading, x <= bounds.width - passTrailing else { return nil }
        return super.hitTest(point)
    }

    /// takes the scrolls no view in here took, so none goes on to the page beneath
    weak var scroll: SidebarScroll?

    override func scrollWheel(with event: NSEvent) { scroll?.wheel(event) }

    var onMiddleClick: (() -> Void)?

    override func otherMouseUp(with event: NSEvent) {
        super.otherMouseUp(with: event)
        if event.buttonNumber == 2 { onMiddleClick?() }
    }
}

/// One value moving toward its target on a spring, sampled by time. A retarget
/// mid-flight carries the current velocity into the new spring.
private struct Glide {
    private(set) var target: CGFloat = 0
    private var from: CGFloat = 0
    private var start: CFTimeInterval = 0
    private var spring: Spring?
    private var initialVelocity: CGFloat = 0

    mutating func set(_ value: CGFloat, spring: Spring?, at now: CFTimeInterval) {
        guard value != target else { return }
        let velocity = spring == nil ? 0 : self.velocity(at: now)
        from = self.value(at: now)
        target = value
        start = now
        self.spring = spring
        initialVelocity = velocity
    }

    func value(at now: CFTimeInterval) -> CGFloat {
        guard let spring, !isSettled(at: now) else { return target }
        return from
            + spring.value(target: target - from, initialVelocity: initialVelocity, time: now - start)
    }

    private func velocity(at now: CFTimeInterval) -> CGFloat {
        guard let spring, !isSettled(at: now) else { return 0 }
        return spring.velocity(target: target - from, initialVelocity: initialVelocity, time: now - start)
    }

    func isSettled(at now: CFTimeInterval) -> Bool {
        guard let spring else { return true }
        return now - start >= spring.settlingDuration
    }
}
