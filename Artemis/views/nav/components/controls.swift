// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import QuartzCore
import SwiftUI
import WebKit

/// main navigation controls: `back`, `forward` and `refresh`/`stop`
///
/// in compact mode (narrow sidebar) the reload button becomes a … menu
/// holding both reload and the sidebar toggle
struct NavigationControls: View {
    @Environment(TabManager.self) private var tabManager
    var isCompact = false
    /// at the narrowest sidebar step (160pt), hides Forward so Toggle, Back, and Reload never collide
    var hideForward = false
    var onToggleSidebar: (() -> Void)? = nil
    @State private var backMenu = HistoryMenu(forward: false)
    @State private var forwardMenu = HistoryMenu(forward: true)

    var body: some View {
        let tab = tabManager.unlockedContentTab
        let canGoForward = !hideForward && tab?.canGoForward == true

        // back and forward share one capsule; forward only exists while there
        // is somewhere to go, and grows out of back rather than popping in
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                back(tab)
                forward(tab)
                    .opacity(canGoForward ? 1 : 0)
                    .scaleEffect(canGoForward ? 1 : 0.4)
                    .frame(width: canGoForward ? SidebarMetrics.glassSide : 0)
                    .allowsHitTesting(canGoForward)
                    .accessibilityHidden(!canGoForward)
            }
            .clipShape(.capsule)
            .chromeGlass(in: .capsule, interactive: true)
            .animation(Motion.pop, value: canGoForward)
            trailing(tab)
        }
    }

    private func back(_ tab: BrowserTab?) -> some View {
        HoverIconButton(
            "chevron.left", size: 14, weight: .semibold, boxSize: SidebarMetrics.glassSide,
            enabled: tab?.canGoBack == true
        ) {
            if !backMenu.takeHeld() { tab?.goBack() }
        }
        .historyMenu(backMenu, tab: tab)
        .tooltip("Back", keys: ["⌘", "["])
    }

    private func forward(_ tab: BrowserTab?) -> some View {
        HoverIconButton(
            "chevron.right", size: 14, weight: .semibold, boxSize: SidebarMetrics.glassSide,
            enabled: tab?.canGoForward == true
        ) {
            if !forwardMenu.takeHeld() { tab?.goForward() }
        }
        .historyMenu(forwardMenu, tab: tab)
        .tooltip("Forward", keys: ["⌘", "]"])
    }

    @ViewBuilder
    private func trailing(_ tab: BrowserTab?) -> some View {
        if isCompact {
            // not a SwiftUI Menu, which swallows the pointer tracking hover and the tooltip need
            HoverIconButton("ellipsis", standalone: true) {
                NativeMenu.popUp([
                    (tab?.isLoading == true ? "Stop" : "Reload Page", tab?.url == nil ? nil : { reloadOrStop(tab) }),
                    (tabManager.sidebarToggleTitle, { onToggleSidebar?() }),
                ])
            }
            .tooltip("More")
        } else if let tab, tab.isDevPage {
            HStack(spacing: 0) {
                reloadButton(tab, standalone: false)
                HoverIconButton("chevron.down", size: 9, weight: .heavy, boxSize: SidebarMetrics.glassSide) {
                    NativeMenu.popUp([
                        ("Reload", { tab.reload() }),
                        ("Reload From Origin", { tab.reloadFromOrigin() }),
                        ("Clear Site Data and Reload", {
                            Task { await SiteSettingsPanel.clear(WKWebsiteDataStore.allWebsiteDataTypes(), of: tab) }
                        }),
                    ])
                }
                .frame(width: SidebarMetrics.glassSide / 2)
                .tooltip("Reload Options")
                .accessibilityLabel("Reload Options")
            }
            .padding(.trailing, 4)
            .clipShape(.capsule)
            .chromeGlass(in: .capsule, interactive: true)
        } else {
            reloadButton(tab, standalone: true)
        }
    }

    /// ⌘R reloads; stopping has no shortcut
    private func reloadButton(_ tab: BrowserTab?, standalone: Bool) -> some View {
        let loading = tab?.isLoading == true
        return HoverIconButton(
            size: 14,
            weight: .bold,
            boxSize: standalone ? 28 : SidebarMetrics.glassSide,
            enabled: tab?.url != nil,
            standalone: standalone,
            action: { reloadOrStop(tab) }
        ) {
            ReloadGlyph(isLoading: loading)
        }
        .tooltip(loading ? "Stop loading" : "Reload", keys: loading ? [] : ["⌘", "R"])
    }

    private func reloadOrStop(_ tab: BrowserTab?) {
        if tab?.isLoading == true {
            tab?.stopLoading()
        } else {
            tab?.reload()
        }
    }
}

/// sidebar icon button: glyph in the shared chrome face (see `ChromeButtonFace`)
struct HoverIconButton<Icon: View>: View {
    private let size: CGFloat
    private let weight: Font.Weight
    private let boxSize: CGFloat
    private let enabled: Bool
    private let standalone: Bool
    private let inRow: Bool
    private let action: () -> Void
    private let icon: Icon
    @State private var isHovering = false

    init(
        size: CGFloat = 13,
        weight: Font.Weight = .bold,
        boxSize: CGFloat = 28,
        enabled: Bool = true,
        standalone: Bool = false,
        inRow: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.size = size
        self.weight = weight
        self.boxSize = boxSize
        self.enabled = enabled
        self.standalone = standalone
        self.inRow = inRow
        self.action = action
        self.icon = icon()
    }

    init(
        _ systemName: String,
        size: CGFloat = 13,
        weight: Font.Weight = .bold,
        boxSize: CGFloat = 28,
        enabled: Bool = true,
        standalone: Bool = false,
        inRow: Bool = false,
        action: @escaping () -> Void
    ) where Icon == Image {
        self.init(
            size: size, weight: weight, boxSize: boxSize, enabled: enabled, standalone: standalone, inRow: inRow,
            action: action
        ) {
            Image(systemName: systemName)
        }
    }

    var body: some View {
        Button(action: action) {
            icon
                .font(.system(size: size, weight: weight))
                .environment(\.hoverIconGlyphOpacity, enabled ? (isHovering ? 1 : 0.8) : 0.3)
                .modifier(ChromeButtonFace(
                    isHovering: isHovering, enabled: enabled, standalone: standalone, boxSize: boxSize, inRow: inRow))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering in
            isHovering = hovering && enabled
        }
    }
}

private extension EnvironmentValues {
    /// mirrors `ChromeButtonFace` glyph opacity for render-server Core Animation icon hosts
    @Entry var hoverIconGlyphOpacity: Double = 0.8
}

/// "–" and "✕" as two bars sized for a 13pt semibold glyph: stacked flat they
/// read as the minus, turned ±45° they cross. one path, so where they overlap takes the ink once
struct MinusCrossGlyph: View {
    let isCross: Bool

    var body: some View {
        Bars(angle: isCross ? .pi / 4 : 0, length: isCross ? 11.5 : 9.5)
            .frame(width: 12, height: 1.75)
            .animation(Motion.pop, value: isCross)
    }

    private struct Bars: Shape {
        var angle: CGFloat
        var length: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(angle, length) }
            set { (angle, length) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            let bar = Capsule().path(in: CGRect(x: rect.midX - length / 2, y: rect.minY, width: length, height: rect.height))
            var path = Path()
            for turn in [angle, -angle] {
                path.addPath(bar.applying(
                    CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: turn).translatedBy(x: -rect.midX, y: -rect.midY)))
            }
            return path
        }
    }
}

/// reload glyph: resting `arrow.clockwise` that blur-morphs clockwise into a
/// continuous 8-spoke radial spinner (480 deg/s) while loading, and sweeps
/// clockwise back to upright 0 deg with zero overshoot when done
private struct ReloadGlyph: View {
    private static let outerDiameter: CGFloat = 20
    private static let spokeLength: CGFloat = 4.25
    private static let spokeThickness: CGFloat = 1.9
    private static let spokeOffset: CGFloat = 7.875 // (r_inner 5.75 + r_outer 10) / 2
    private static let steadyDegreesPerSecond: Double = 480
    private static let morphDuration: Double = 0.32
    private static let springDuration: Double = 0.50
    private static let stopTailMilliseconds: Int = 380

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.chromeInk) private var ink
    @Environment(\.hoverIconGlyphOpacity) private var glyphOpacity

    let isLoading: Bool

    @State private var spinAngle: Double = 0
    @State private var spinnerVisible: Bool
    @State private var stopTask: Task<Void, Never>?

    init(isLoading: Bool) {
        self.isLoading = isLoading
        _spinnerVisible = State(initialValue: isLoading && !Motion.reduceMotion)
    }

    private var reduceMotion: Bool {
        Motion.reduceMotion || accessibilityReduceMotion
    }

    private var morphAnimation: Animation {
        reduceMotion ? Motion.fade : .easeInOut(duration: Self.morphDuration)
    }

    var body: some View {
        ZStack {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 14, weight: .bold))
                .scaleEffect(reduceMotion ? 1 : (isLoading ? 0.82 : 1))
                .blur(radius: reduceMotion ? 0 : (isLoading ? 3.5 : 0))
                .opacity(isLoading ? 0 : 1)
                .animation(morphAnimation, value: isLoading)

            loadingWheel
                .scaleEffect(reduceMotion ? 1 : (isLoading ? 1 : 0.82))
                .blur(radius: reduceMotion ? 0 : (isLoading ? 0 : 3.5))
                .opacity(isLoading ? 1 : 0)
                .animation(morphAnimation, value: isLoading)
        }
        .frame(width: Self.outerDiameter, height: Self.outerDiameter)
        .rotationEffect(.degrees(reduceMotion ? 0 : spinAngle))
        .onChange(of: isLoading) { _, loading in
            handleLoadingChange(loading)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                stopTask?.cancel()
                stopTask = nil
                spinnerVisible = false
            } else if isLoading {
                spinnerVisible = true
            }
        }
        .onAppear {
            if isLoading && !reduceMotion {
                spinnerVisible = true
            }
        }
        .onDisappear {
            stopTask?.cancel()
            stopTask = nil
            spinnerVisible = false
        }
    }

    private var loadingWheel: some View {
        ReloadWheelLayerView(
            diameter: Self.outerDiameter,
            spokeLength: Self.spokeLength,
            spokeThickness: Self.spokeThickness,
            spokeOffset: Self.spokeOffset,
            revolutionDuration: 360.0 / Self.steadyDegreesPerSecond,
            isSpinning: spinnerVisible && !reduceMotion,
            color: ink.opacity(glyphOpacity)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func handleLoadingChange(_ loading: Bool) {
        stopTask?.cancel()
        stopTask = nil

        guard !reduceMotion else {
            spinnerVisible = false
            return
        }

        if loading {
            if !spinnerVisible {
                spinnerVisible = true
            }
        } else if spinnerVisible {
            stopTask = Task {
                try? await Task.sleep(for: .milliseconds(Self.stopTailMilliseconds))
                guard !Task.isCancelled else { return }
                spinnerVisible = false
            }
        }

        withAnimation(.spring(duration: Self.springDuration, bounce: 0)) {
            spinAngle += 360
        }
    }
}

/// zero-main-thread-tick Core Animation 8-spoke radial spinner for `ReloadGlyph`
private struct ReloadWheelLayerView: NSViewRepresentable {
    let diameter: CGFloat
    let spokeLength: CGFloat
    let spokeThickness: CGFloat
    let spokeOffset: CGFloat
    let revolutionDuration: CFTimeInterval
    let isSpinning: Bool
    let color: Color

    func makeNSView(context: Context) -> ReloadWheelHostView {
        let view = ReloadWheelHostView(
            diameter: diameter,
            spokeLength: spokeLength,
            spokeThickness: spokeThickness,
            spokeOffset: spokeOffset,
            revolutionDuration: revolutionDuration)
        view.update(isSpinning: isSpinning, color: color, in: context.environment)
        return view
    }

    func updateNSView(_ view: ReloadWheelHostView, context: Context) {
        view.update(isSpinning: isSpinning, color: color, in: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReloadWheelHostView, context: Context) -> CGSize? {
        CGSize(width: diameter, height: diameter)
    }
}

private final class ReloadWheelHostView: NSView {
    private static let spinAnimationKey = "reloadWheelSpin"
    private static let disabledActions: [String: CAAction] = [
        "path": NSNull(),
        "bounds": NSNull(),
        "position": NSNull(),
        "fillColor": NSNull(),
        "transform": NSNull(),
        "contentsScale": NSNull(),
    ]

    private let diameter: CGFloat
    private let spokeLength: CGFloat
    private let spokeThickness: CGFloat
    private let spokeOffset: CGFloat
    private let revolutionDuration: CFTimeInterval
    private let spokesLayer = CAShapeLayer()

    private var isSpinning = false
    private var lastResolvedColor: Color.Resolved?

    init(
        diameter: CGFloat,
        spokeLength: CGFloat,
        spokeThickness: CGFloat,
        spokeOffset: CGFloat,
        revolutionDuration: CFTimeInterval
    ) {
        self.diameter = diameter
        self.spokeLength = spokeLength
        self.spokeThickness = spokeThickness
        self.spokeOffset = spokeOffset
        self.revolutionDuration = revolutionDuration
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func setupLayer() {
        guard let root = layer else { return }
        root.masksToBounds = false

        spokesLayer.actions = Self.disabledActions
        spokesLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        spokesLayer.position = CGPoint(x: diameter / 2, y: diameter / 2)
        spokesLayer.strokeColor = nil
        spokesLayer.path = Self.buildSpokesPath(
            diameter: diameter,
            spokeLength: spokeLength,
            spokeThickness: spokeThickness,
            spokeOffset: spokeOffset)

        root.addSublayer(spokesLayer)
        updateContentsScale()
    }

    private static func buildSpokesPath(
        diameter: CGFloat,
        spokeLength: CGFloat,
        spokeThickness: CGFloat,
        spokeOffset: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        let center = diameter / 2
        let cornerRadius = spokeThickness / 2
        let spokeRect = CGRect(
            x: -spokeThickness / 2,
            y: spokeOffset - spokeLength / 2,
            width: spokeThickness,
            height: spokeLength)
        let capsule = CGPath(
            roundedRect: spokeRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil)
        for index in 0..<8 {
            let angle = CGFloat(index) * (.pi / 4)
            let transform = CGAffineTransform(translationX: center, y: center).rotated(by: angle)
            path.addPath(capsule, transform: transform)
        }
        return path
    }

    override func layout() {
        super.layout()
        if spokesLayer.superlayer !== layer {
            layer?.addSublayer(spokesLayer)
        }
        spokesLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContentsScale()
        syncSpinAnimation()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        spokesLayer.contentsScale = scale
    }

    func update(isSpinning: Bool, color: Color, in environment: EnvironmentValues) {
        let resolved = color.resolve(in: environment)
        if resolved != lastResolvedColor {
            lastResolvedColor = resolved
            spokesLayer.fillColor = CGColor(
                srgbRed: CGFloat(resolved.red),
                green: CGFloat(resolved.green),
                blue: CGFloat(resolved.blue),
                alpha: CGFloat(resolved.opacity))
        }
        if self.isSpinning != isSpinning {
            self.isSpinning = isSpinning
            syncSpinAnimation()
        } else if isSpinning, window != nil, spokesLayer.animation(forKey: Self.spinAnimationKey) == nil {
            syncSpinAnimation()
        }
    }

    private func syncSpinAnimation() {
        guard isSpinning, window != nil else {
            spokesLayer.removeAnimation(forKey: Self.spinAnimationKey)
            return
        }
        guard spokesLayer.animation(forKey: Self.spinAnimationKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = CGFloat(0)
        spin.toValue = -2 * CGFloat.pi
        spin.duration = revolutionDuration
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        spokesLayer.add(spin, forKey: Self.spinAnimationKey)
    }
}
