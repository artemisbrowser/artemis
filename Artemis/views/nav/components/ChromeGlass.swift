// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the face every sidebar icon button wears: hit box, glyph tint and highlight.
/// a `standalone` button is its own glass circle; one inside a pill or a row
/// keeps a flat highlight, so glass never stacks on glass
struct ChromeButtonFace: ViewModifier {
    @Environment(\.chromeInk) private var ink
    var isHovering: Bool
    var enabled = true
    var standalone = false
    var boxSize: CGFloat = 28
    /// sits in the url bar: drawn and hit across the bar's whole circle, for a button laid out by `urlBarButton()`
    var inUrlBar = false
    /// sits at a sidebar row's end: a rounded square, its corners the row's less the gap between them
    var inRow = false
    /// colours the glyph in place of the ink
    var tint: Color?

    func body(content: Content) -> some View {
        let glyph = tint ?? ink.opacity(enabled ? (isHovering ? 1 : 0.8) : 0.3)
        let fill = ink.opacity(isHovering && enabled ? 0.13 : 0)
        if standalone {
            content
                .foregroundStyle(glyph)
                .frame(width: SidebarMetrics.glassSide, height: SidebarMetrics.glassSide)
                .background(Circle().fill(fill))
                .chromeGlass(in: .circle, interactive: enabled)
                .contentShape(.circle)
                .animation(Motion.hover, value: isHovering)
        } else {
            let inset = (SidebarMetrics.standard.rowHeight - boxSize) / 2
            let side = inUrlBar ? SidebarMetrics.standard.rowHeight : boxSize
            let face =
                inUrlBar ? AnyShape(.circle)
                : inRow ? AnyShape(RoundedRectangle(cornerRadius: Radius.inner(Radius.row, padding: inset), style: .continuous))
                : AnyShape(.capsule)
            content
                .foregroundStyle(glyph)
                .frame(width: side, height: side)
                .background(face.fill(fill))
                .contentShape(face)
                .animation(Motion.hover, value: isHovering)
        }
    }
}

extension View {
    /// a url-bar button whose label is the bar's whole circle, laid out as the 22 pt box it sits in; applied after
    /// the button's hover and tooltip, so they, its clicks, presses and focus all take the circle
    func urlBarButton(_ inUrlBar: Bool = true) -> some View {
        buttonStyle(.plain).padding(inUrlBar ? (22 - SidebarMetrics.standard.rowHeight) / 2 : 0)
    }
}

extension EnvironmentValues {
    /// true while an exiting sidebar row is running its removal collapse transition
    @Entry var isRowClosing = false
}

/// a sidebar row's highlight; the selected row is its own lit pane
struct RowHighlight: View {
    @Environment(\.chromeInk) private var ink
    @Environment(\.isRowClosing) private var envIsClosing
    let opacity: Double
    var isSelected = false
    var radius: CGFloat = Radius.row
    var initialSlideY: CGFloat = 0
    var isClosing = false
    static let glassBleed: CGFloat = 4
    /// from selection until the pane has faded out
    @State private var paneMounted = false

    private var effectiveClosing: Bool { isClosing || envIsClosing }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let closing = effectiveClosing
        if PerfFlags.animatesLitPaneInLayer {
            shape.fill(ink.opacity((isSelected && !closing) ? 0 : opacity))
                .animation(Motion.hoverSnap, value: opacity)
                .background {
                    Group {
                        if !closing && (isSelected || paneMounted) {
                            LitPane(
                                lit: isSelected,
                                ink: ink,
                                radius: radius,
                                initialSlideY: initialSlideY
                            ) { paneMounted = false }
                                .transition(.identity)
                        }
                    }
                    .animation(Motion.hover, value: isSelected)
                }
                .onChange(of: isSelected, initial: true) { _, selected in
                    if selected && !closing { paneMounted = true }
                }
                .onChange(of: closing) { _, isNowClosing in
                    if isNowClosing { paneMounted = false }
                }
        } else if isSelected && !closing {
            Color.clear.chromeGlass(in: shape, lit: true)
                .animation(Motion.hover, value: isSelected)
        } else {
            shape.fill(ink.opacity(opacity))
                .animation(Motion.hoverSnap, value: opacity)
        }
    }
}

/// `NSGlassEffectView` host that can run a mount-time vertical slide once attached to its superlayer
/// and supports clean recycling through `LitPanePool`
private final class LitPaneView: NSGlassEffectView {
    var pendingMountSlideY: CGFloat = 0
    /// incremented on every recycle so stale fade-out completion callbacks never fire on a reused row
    var recycleGeneration: Int = 0

    func prepareForRecycle() {
        recycleGeneration &+= 1
        pendingMountSlideY = 0
        layer?.removeAllAnimations()
        alphaValue = 0
        cornerRadius = 0
        tintColor = nil
        appearance = nil
        removeFromSuperview()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        wantsLayer = true
        pendingMountSlideY = 0
        layer?.removeAllAnimations()
        alphaValue = 0
        isHidden = false
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard superview != nil, abs(pendingMountSlideY) > 0.5, let layer else { return }
        let slide = pendingMountSlideY
        pendingMountSlideY = 0
        let isFlipped = layer.superlayer?.isGeometryFlipped ?? superview?.isFlipped ?? layer.isGeometryFlipped
        let signedSlideY = isFlipped ? slide : -slide
        layer.addSlide(
            "transform.translation.y",
            gap: signedSlideY,
            curve: CASpringAnimation(Motion.tabRemoveSpring),
            key: "mountSlide"
        )
    }
}

/// Small `@MainActor` free-list pool of `LitPaneView` instances so tab switches recycle existing
/// `NSGlassEffectView` backdrop views instead of allocating and tearing down a fresh glass stack each switch
@MainActor
private enum LitPanePool {
    private static let maxPooled = 4
    private static var freeList: [LitPaneView] = []

    static func acquire() -> LitPaneView {
        if let reused = freeList.popLast() {
            reused.prepareForReuse()
            return reused
        }
        let view = LitPaneView()
        view.wantsLayer = true
        view.alphaValue = 0
        return view
    }

    static func release(_ view: LitPaneView) {
        view.prepareForRecycle()
        guard freeList.count < maxPooled else { return }
        freeList.append(view)
    }
}

/// `chromeGlass(lit: true)` as an AppKit view whose fade runs in Core Animation, on the
/// `Motion.hoverSpring` when the change was animated; `faded` fires once a fade-out ends
private struct LitPane: NSViewRepresentable {
    let lit: Bool
    let ink: Color
    let radius: CGFloat
    var initialSlideY: CGFloat = 0
    let faded: () -> Void

    final class Coordinator {
        var hasMounted = false
        var lastScheme: ColorScheme?
        var lastResolvedInk: Color.Resolved?
        var lastCornerRadius: CGFloat?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LitPaneView {
        LitPanePool.acquire()
    }

    static func dismantleNSView(_ nsView: LitPaneView, coordinator: Coordinator) {
        LitPanePool.release(nsView)
    }

    func updateNSView(_ view: LitPaneView, context: Context) {
        let coordinator = context.coordinator
        let isInitialMount = !coordinator.hasMounted
        coordinator.hasMounted = true

        let resolvedInk = ink.resolve(in: EnvironmentValues())
        let scheme: ColorScheme =
            0.299 * resolvedInk.red + 0.587 * resolvedInk.green + 0.114 * resolvedInk.blue < 0.5 ? .light : .dark
        if coordinator.lastScheme != scheme {
            coordinator.lastScheme = scheme
            view.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        }
        if coordinator.lastResolvedInk != resolvedInk {
            coordinator.lastResolvedInk = resolvedInk
            view.tintColor = NSColor(ink.opacity(0.12))
        }
        if coordinator.lastCornerRadius != radius {
            coordinator.lastCornerRadius = radius
            view.cornerRadius = radius
        }
        let target: CGFloat = lit ? 1 : 0
        let needsMountSlide = isInitialMount && lit && abs(initialSlideY) > 0.5 && !context.transaction.disablesAnimations
        let alphaChanged = view.alphaValue != target
        guard (alphaChanged || needsMountSlide), let layer = view.layer else { return }

        let from = layer.presentation()?.opacity ?? layer.opacity
        if alphaChanged {
            view.alphaValue = target
        }

        let gen = view.recycleGeneration
        let animateFade = alphaChanged && context.transaction.animation != nil && !context.transaction.disablesAnimations
        if !animateFade && !needsMountSlide {
            // never mid-update: `faded` writes view state
            if alphaChanged && !lit {
                DispatchQueue.main.async { [weak view] in
                    if let view, view.recycleGeneration == gen, view.alphaValue == 0 {
                        faded()
                    }
                }
            }
            return
        }

        CATransaction.begin()
        if animateFade {
            let spring = Motion.hoverSpring
            let fade = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
            fade.keyPath = "opacity"
            fade.fromValue = from
            fade.toValue = Float(target)
            // a fade replaced by a re-selection or recycle still completes; only a pane left dark in the same generation is done
            CATransaction.setCompletionBlock { [weak view] in
                if let view, view.recycleGeneration == gen, view.alphaValue == 0 {
                    faded()
                }
            }
            layer.add(fade, forKey: "opacity")
        } else if alphaChanged && !lit {
            DispatchQueue.main.async { [weak view] in
                if let view, view.recycleGeneration == gen, view.alphaValue == 0 {
                    faded()
                }
            }
        }
        if needsMountSlide {
            if layer.superlayer != nil || view.superview != nil {
                let isFlipped = layer.superlayer?.isGeometryFlipped ?? view.superview?.isFlipped ?? layer.isGeometryFlipped
                let signedSlideY = isFlipped ? initialSlideY : -initialSlideY
                layer.addSlide(
                    "transform.translation.y",
                    gap: signedSlideY,
                    curve: CASpringAnimation(Motion.tabRemoveSpring),
                    key: "mountSlide"
                )
            } else {
                // Defer until SwiftUI attaches the view so we read the live superlayer orientation
                view.pendingMountSlideY = initialSlideY
            }
        }
        CATransaction.commit()
    }
}

extension View {
    /// `clipped()` with room at the sides: a selected row's glass draws its edge just outside its
    /// shape, and the rows span the full width. must stay under the gutters between sliding panels
    func clippedPastSides(_ bleed: CGFloat = RowHighlight.glassBleed) -> some View {
        padding(.horizontal, bleed).clipped().padding(.horizontal, -bleed)
    }

    /// glass in the variant that matches the backdrop under the sidebar, not the
    /// system appearance: dark glass over a light space reads as grey murk
    func chromeGlass(in shape: some Shape, interactive: Bool = false, lit: Bool = false) -> some View {
        modifier(ChromeGlass(shape: shape, interactive: interactive, lit: lit))
    }
}

private struct ChromeGlass<S: Shape>: ViewModifier {
    @Environment(\.chromeInk) private var ink
    @Environment(\.colorScheme) private var scheme
    let shape: S
    let interactive: Bool
    let lit: Bool

    func body(content: Content) -> some View {
        // only the glass takes the backdrop's scheme; the content (and any
        // popover it presents) keeps the window's
        content
            .environment(\.colorScheme, scheme)
            .glassEffect(.regular.tint(lit ? ink.opacity(0.12) : nil).interactive(interactive), in: shape)
            .modifier(ChromeGlassScheme())
    }
}

/// the scheme glass takes over the sidebar's backdrop; a GlassEffectContainer draws its glass in
/// its own scheme, so it wears this too
struct ChromeGlassScheme: ViewModifier {
    @Environment(\.chromeInk) private var ink

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, Self.scheme(under: ink))
    }

    static func scheme(under ink: Color) -> ColorScheme {
        let c = ink.resolve(in: EnvironmentValues())
        return 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue < 0.5 ? .light : .dark
    }
}
