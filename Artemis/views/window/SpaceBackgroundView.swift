// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// one space's backdrop. an appearance change holds the outgoing fill opaque beneath
/// and fades only the incoming one in: the window is non-opaque, so a plain
/// cross-fade would show the desktop through
private struct SpaceBackgroundView: View {
    var appearance: SpaceAppearance

    /// the outgoing backdrop, dropped once the incoming one fully covers it
    @State private var previous: SpaceAppearance?
    @State private var fade: Double = 1
    @State private var fadeToken = 0

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SpaceBackgroundView")
        #endif
        ZStack {
            if let previous {
                FillLayer(appearance: previous)
            }
            FillLayer(appearance: appearance)
                .opacity(previous == nil ? 1 : fade)
        }
        .ignoresSafeArea()
        // fill/colour/preset switches fade; mesh drags keep the same signature
        // and apply instantly
        .onChange(of: appearance) { old, new in
            guard old.transitionSignature != new.transitionSignature else { return }
            fadeToken += 1
            let token = fadeToken
            previous = old
            fade = 0
            withAnimation(.easeInOut(duration: 0.35)) {
                fade = 1
            } completion: {
                // drop the floor only if no newer fade has superseded this one
                if token == fadeToken { previous = nil }
            }
        }
    }
}

/// the window backdrop, cross-faded across spaces by the carousel position: one
/// stable-identity layer per space, faded by Core Animation. colour layers keep an
/// opaque floor; glass layers are clear over one shared `GlassSubstrate`.
/// Non-Animatable so click switches run in Core Animation without per-frame SwiftUI body ticks.
struct SpaceBackdrop: View {
    var spaces: [Space]
    var position: Double
    /// glass frosts the page beneath (the floating sidebar) instead of the desktop behind the window
    var overPage = false
    /// the sidebar is pinned: its frost stacks on the background's across the whole window
    var sidebarPinned = false
    /// false hides the underlying substrate views so hidden overlay panels do zero backdrop work
    var isVisible = true

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SpaceBackdrop")
        #endif
        // clamp to the real index range so an overshoot past the first/last space
        // can't reveal the opaque floor (a dark flash) at the ends
        let p = min(max(position, 0), Double(max(spaces.count - 1, 0)))
        let floor = Int(p.rounded(.down))
        let frac = p - p.rounded(.down)
        let floorSpace = spaces.indices.contains(floor) ? spaces[floor] : nil
        let nextSpace = spaces.indices.contains(floor + 1) ? spaces[floor + 1] : nil
        let blendingNext = frac > 0.0001
        let floorGlass = floorSpace?.appearance.fill == .glass
        let nextGlass = blendingNext && nextSpace?.appearance.fill == .glass
        let glassInvolved = floorGlass || nextGlass
        // keep substrate views mounted only when at least one space uses glass so opaque themes
        // pay zero backdrop cost, and once mounted keep identity stable across switches
        let hasGlassSpace = glassInvolved || spaces.contains { $0.appearance.fill == .glass }
        let glassShare: Double = {
            if floorGlass && nextGlass { return 1 }
            if floorGlass { return 1 - frac }
            if nextGlass { return frac }
            return 0
        }()

        ZStack {
            // opaque floor for the empty/degenerate case, omitted when glass is in view
            if !glassInvolved {
                Color.black
            }

            if hasGlassSpace {
                GlassSubstrate(
                    background: frost(\.backgroundFrost, floorSpace, nextSpace, frac, floorGlass: floorGlass, nextGlass: nextGlass),
                    sidebar: frost(\.sidebarFrost, floorSpace, nextSpace, frac, floorGlass: floorGlass, nextGlass: nextGlass),
                    brightness: frost(\.glassBrightness, floorSpace, nextSpace, frac, floorGlass: floorGlass, nextGlass: nextGlass),
                    sidebarPinned: sidebarPinned,
                    overPage: overPage,
                    edge: glassInvolved,
                    isVisible: isVisible)
                    .opacity(isVisible ? (glassShare > 0.0001 ? 1 : 0) : 0)
            }

            BackdropLayers(spaces: spaces, position: p, reports: !overPage, isVisible: isVisible)
        }
        .ignoresSafeArea()
    }

    /// a glass setting the shared substrate shows. both ends glass -> crossfade value to
    /// value as the carousel slides; otherwise hold the single glass space's value
    /// while the colour layer fades over it
    private func frost(
        _ key: KeyPath<SpaceAppearance, Double>,
        _ floorSpace: Space?,
        _ nextSpace: Space?,
        _ frac: Double,
        floorGlass: Bool,
        nextGlass: Bool
    ) -> Double {
        let floor = floorSpace?.appearance[keyPath: key] ?? 0.6
        let next = nextSpace?.appearance[keyPath: key] ?? 0.6
        if floorGlass && nextGlass { return floor + (next - floor) * frac }
        if floorGlass { return floor }
        if nextGlass { return next }
        return 0.6
    }

    fileprivate static func layerOpacity(index: Int, floor: Int, frac: Double, glassInvolved: Bool) -> Double {
        if glassInvolved {
            // the substrate is the floor; the two participating layers plain-
            // crossfade over it, everything else is clear
            if index == floor { return 1 - frac }
            if index == floor + 1 { return frac }
            return 0
        }
        if index <= floor { return 1 }      // floor + everything beneath it: opaque
        if index == floor + 1 { return frac }  // the incoming space, fading in
        return 0
    }
}

/// each space's colour as its own layer, faded by Core Animation on the transaction's curve,
/// so the cross-fade starts in the same commit as the pager's slide and runs while main is busy
private struct BackdropLayers: NSViewRepresentable {
    let spaces: [Space]
    let position: Double
    let reports: Bool
    let isVisible: Bool

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BackdropLayersView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeNSView(context: Context) -> BackdropLayersView {
        let view = BackdropLayersView()
        #if ARTEMIS_LAB
            if reports, Bench.isRequested { Bench.backdropShown = { [weak view] in view?.presentedPosition } }
        #endif
        return view
    }

    func updateNSView(_ view: BackdropLayersView, context: Context) {
        view.update(
            spaces: spaces,
            position: position,
            animation: context.transaction.animation,
            isVisible: isVisible)
    }
}

private final class BackdropLayersView: NSView {
    private var hosts: [Space.ID: NSHostingView<SpaceBackgroundView>] = [:]
    private var spaces: [Space] = []
    private var shown: Double?
    private var wasVisible = false
    /// the lower space of the pair the last move crossed
    private var floor = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var presentedPosition: Double? {
        guard let next = spaces.indices.contains(floor + 1) ? hosts[spaces[floor + 1].id]?.layer : nil else {
            return shown
        }
        return Double(floor) + Double(next.presentation()?.opacity ?? next.opacity)
    }

    func update(spaces: [Space], position: Double, animation: Animation?, isVisible: Bool) {
        guard isVisible else {
            wasVisible = false
            return
        }
        let justRevealed = !wasVisible
        wasVisible = true
        let ids = Set(spaces.map(\.id))
        for (id, host) in hosts where !ids.contains(id) {
            host.removeFromSuperview()
            hosts[id] = nil
        }
        for (index, space) in spaces.enumerated() {
            if let host = hosts[space.id] {
                if host.rootView.appearance != space.appearance { host.rootView = SpaceBackgroundView(appearance: space.appearance) }
                host.layer?.zPosition = CGFloat(index)
                continue
            }
            let host = NSHostingView(rootView: SpaceBackgroundView(appearance: space.appearance))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            host.wantsLayer = true
            host.layer?.zPosition = CGFloat(index)
            host.layer?.opacity = 0
            addSubview(host)
            hosts[space.id] = host
        }
        let membersChanged = self.spaces.map(\.id) != spaces.map(\.id)
        let start = (membersChanged || justRevealed) ? position : presentedPosition ?? position
        self.spaces = spaces
        guard shown != position || membersChanged else { return }
        shown = position
        // the move's pair sets the rule at once; only the pair fades
        let animated = !justRevealed && animation != nil && start != position && abs(start - position) <= 1
        floor = Int((animated ? min(start, position) : position).rounded(.down))
        let glass = [floor, floor + 1].contains { spaces.indices.contains($0) && spaces[$0].appearance.fill == .glass }
        let settle = animation == Motion.spaceColorSettle
        let duration =
            settle ? Motion.spaceColorSettleDuration
            : UserDefaults.standard.object(forKey: "spaceTransitionDuration") as? Double ?? 0.2
        func opacity(_ index: Int, at p: Double) -> Float {
            Float(SpaceBackdrop.layerOpacity(
                index: index, floor: floor, frac: min(max(p - Double(floor), 0), 1), glassInvolved: glass))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, space) in spaces.enumerated() {
            guard let layer = hosts[space.id]?.layer else { continue }
            let from = opacity(index, at: start), to = opacity(index, at: position)
            layer.removeAnimation(forKey: "fade")
            layer.opacity = to
            guard animated, from != to else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = to
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: settle ? .easeOut : .easeInEaseOut)
            layer.add(fade, forKey: "fade")
        }
        CATransaction.commit()
    }
}

/// the single liquid-glass surface, shared across all spaces so two glass spaces never
/// stack two frosts. as the window backdrop it frosts the desktop behind the window, a
/// pinned sidebar's frost on top; over the page it frosts the page beneath
private struct GlassSubstrate: View {
    static let fullDim = 0.4
    var background: Double
    var sidebar: Double
    var brightness: Double
    var sidebarPinned: Bool
    var overPage: Bool
    var edge: Bool
    var isVisible: Bool = true
    /// Reduce Transparency flattens any vibrancy to a system grey too light for white ink
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                if isVisible {
                    LinearGradient(
                        colors: [Color(white: 0.25), Color(white: 0.13)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    NoiseTexture()
                        .opacity(0.1)
                        .blendMode(.overlay)
                    Color.black.opacity(0.3)
                }
            } else if overPage {
                Frost(amount: edge ? sidebar : 0, blending: .withinWindow, isVisible: isVisible)
                dim
            } else {
                // the pinned sidebar is glass on glass: its frost and rim stack on the background's
                // window-wide, so the rim around the card is the sidebar's own surface.
                // both layers stay mounted at fixed geometry and drive visibility via opacity,
                // avoiding NSVisualEffectView frame resizes and NSGlassEffectView cold allocations
                ZStack(alignment: .leading) {
                    Frost(amount: edge ? background : 0, blending: .behindWindow, isVisible: isVisible)
                    Frost(amount: edge && sidebarPinned ? sidebar : 0, blending: .behindWindow, isVisible: isVisible)
                    dim
                    GlassLens(identifier: GlassLens.sidebar, isShown: edge && sidebarPinned, isVisible: isVisible)
                }
                GlassLens(identifier: GlassLens.window, isShown: edge, isVisible: isVisible)
            }
        }
        .ignoresSafeArea()
    }

    /// one layer, so the pinned sidebar's stacked frosts dim once
    private var dim: some View { Color.black.opacity(Self.fullDim * (1 - brightness)) }
}

/// one frosted region over what lies behind it, the same curve for the sidebar and the
/// background: 0 paints nothing, 1 is the full blur, clear-glass sheen and scrim
struct Frost: NSViewRepresentable {
    static let fullBlur = 0.8
    static let fullScrim = 0.3
    var amount: Double
    var blending: NSVisualEffectView.BlendingMode
    var isVisible: Bool = true

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeNSView(context: Context) -> FrostView {
        let view = FrostView()
        view.apply(amount: amount, blending: blending, isVisible: isVisible, animated: false)
        return view
    }

    func updateNSView(_ view: FrostView, context: Context) {
        let animated = context.transaction.animation != nil && !context.transaction.disablesAnimations
        view.apply(amount: amount, blending: blending, isVisible: isVisible, animated: animated)
    }

    final class FrostView: NSView {
        let blur = NSVisualEffectView()
        /// overhangs the region on every side, so its edge lens is clipped away
        let sheen = NSGlassEffectView()
        let scrim = NSView()
        private var appliedAmount: Double = -1
        private var appliedBlending: NSVisualEffectView.BlendingMode?
        private var appliedIsVisible: Bool?
        private var fadeGeneration = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
            blur.material = .underWindowBackground
            blur.state = .active
            blur.appearance = NSAppearance(named: .darkAqua)
            sheen.style = .clear
            scrim.wantsLayer = true
            scrim.layer?.backgroundColor = NSColor.black.cgColor
            scrim.alphaValue = 0
            for view in [blur, sheen, scrim] {
                view.frame = view === sheen ? bounds.insetBy(dx: -Self.sheenOverhang, dy: -Self.sheenOverhang) : bounds
                view.autoresizingMask = [.width, .height]
                addSubview(view)
            }
        }

        func apply(amount: Double, blending: NSVisualEffectView.BlendingMode, isVisible: Bool = true, animated: Bool) {
            if appliedBlending != blending {
                appliedBlending = blending
                blur.blendingMode = blending
            }
            let effectiveAmount = isVisible ? amount : 0
            let visibilityChanged = appliedIsVisible != nil && appliedIsVisible != isVisible
            let wasInitial = appliedAmount < 0
            guard appliedAmount != effectiveAmount || appliedIsVisible != isVisible else { return }
            appliedAmount = effectiveAmount
            appliedIsVisible = isVisible
            let clamped = min(max(effectiveAmount, 0), 1)
            let hidden = !isVisible || clamped <= 0.0001
            // the blur comes in ahead of the scrim, so a low frost already reads as frost
            let blurAlpha: CGFloat = hidden ? 0 : Frost.fullBlur * clamped.squareRoot()
            let sheenAlpha: CGFloat = hidden ? 0 : clamped
            let scrimAlpha: CGFloat = hidden ? 0 : Frost.fullScrim * clamped
            fadeGeneration += 1
            let gen = fadeGeneration
            if animated, !wasInitial, !visibilityChanged {
                if !hidden && (isHidden || blur.isHidden || sheen.isHidden) {
                    blur.alphaValue = 0
                    sheen.alphaValue = 0
                    scrim.alphaValue = 0
                    blur.isHidden = false
                    sheen.isHidden = false
                    isHidden = false
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Motion.reduceMotion ? 0.12 : 0.28
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    blur.animator().alphaValue = blurAlpha
                    sheen.animator().alphaValue = sheenAlpha
                    scrim.animator().alphaValue = scrimAlpha
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.fadeGeneration == gen, hidden else { return }
                        self.blur.isHidden = true
                        self.sheen.isHidden = true
                        self.isHidden = true
                    }
                }
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for view in [blur, sheen, scrim] {
                    view.layer?.removeAnimation(forKey: "opacity")
                    view.layer?.removeAnimation(forKey: "alphaValue")
                }
                blur.alphaValue = blurAlpha
                sheen.alphaValue = sheenAlpha
                scrim.alphaValue = scrimAlpha
                blur.isHidden = hidden
                sheen.isHidden = hidden
                if isHidden != hidden { isHidden = hidden }
                CATransaction.commit()
            }
        }

        private static let sheenOverhang: CGFloat = 40

        required init?(coder: NSCoder) { fatalError() }
    }
}

/// a rim of the same clear glass the floating sidebar's edge uses, at the window's radius;
/// it lenses what lies behind the window, frosted or not
struct GlassLens: NSViewRepresentable {
    static let window = NSUserInterfaceItemIdentifier("windowGlassEdge")
    static let sidebar = NSUserInterfaceItemIdentifier("sidebarGlassEdge")
    let identifier: NSUserInterfaceItemIdentifier
    var isShown: Bool = true
    var isVisible: Bool = true

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = WindowChrome.outerWindowRadius
        applyState(to: glass, coordinator: context.coordinator, force: true, animated: false)
        return glass
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        let animated = context.transaction.animation != nil && !context.transaction.disablesAnimations
        applyState(to: nsView, coordinator: context.coordinator, force: false, animated: animated)
    }

    private func applyState(to glass: NSGlassEffectView, coordinator: Coordinator, force: Bool, animated: Bool) {
        let effectivelyShown = isVisible && isShown
        let targetIdentifier = effectivelyShown ? identifier : nil
        if glass.identifier != targetIdentifier { glass.identifier = targetIdentifier }
        let targetAlpha: CGFloat = effectivelyShown ? 1 : 0
        let targetHidden = !effectivelyShown
        let visibilityChanged = coordinator.isVisible != nil && coordinator.isVisible != isVisible
        guard force || coordinator.isShown != effectivelyShown || coordinator.isVisible != isVisible else { return }
        coordinator.isShown = effectivelyShown
        coordinator.isVisible = isVisible
        coordinator.generation += 1
        let gen = coordinator.generation
        if animated, !force, !visibilityChanged {
            if !targetHidden && glass.isHidden {
                glass.alphaValue = 0
                glass.isHidden = false
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.reduceMotion ? 0.12 : 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                glass.animator().alphaValue = targetAlpha
            } completionHandler: { [weak glass, weak coordinator] in
                Task { @MainActor [weak glass, weak coordinator] in
                    guard let glass, let coordinator, coordinator.generation == gen, targetHidden else { return }
                    glass.isHidden = true
                }
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glass.layer?.removeAnimation(forKey: "opacity")
            glass.layer?.removeAnimation(forKey: "alphaValue")
            glass.alphaValue = targetAlpha
            glass.isHidden = targetHidden
            CATransaction.commit()
        }
    }

    final class Coordinator {
        var isShown: Bool?
        var isVisible: Bool?
        var generation = 0
    }
}

/// AppKit vibrancy (blurs content behind the window) for the glass fill
struct VisualEffectView: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != blending {
            nsView.blendingMode = blending
        }
    }
}

/// makes the window non-opaque so the glass fill can show the desktop through.
/// opaque fills (solid/gradient) cover it, so this is safe to leave on always
struct WindowTransparency: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    /// handed the window only on entering it: an update can run inside the window's
    /// dealloc, where taking a weak reference to it aborts
    var onWindow: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: Host, context: Context) {
        nsView.onWindow = onWindow
    }

    final class Host: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            onWindow?(window)
        }
    }
}
