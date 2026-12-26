// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// main navigation controls: `back`, `forward` and `refresh`/`stop`
struct NavigationControls: View {
    @Environment(TabManager.self) private var tabManager
    /// false where the row has no room for it
    var showsForward = true
    @State private var backMenu = HistoryMenu(forward: false)
    @State private var forwardMenu = HistoryMenu(forward: true)

    var body: some View {
        let tab = tabManager.unlockedContentTab
        let canGoForward = showsForward && tab?.canGoForward == true

        // back and forward share one capsule; forward only exists while there
        // is somewhere to go, and grows out of back rather than popping in
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                back(tab)
                forward(tab)
                    .opacity(canGoForward ? 1 : 0)
                    .scaleEffect(canGoForward ? 1 : 0.4)
                    .frame(width: canGoForward ? SidebarMetrics.glassSide : 0)
            }
            .sharesGlass(canGoForward)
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
        if let tab, tab.isDevPage {
            HStack(spacing: 0) {
                reloadButton(tab, standalone: false)
                    // the arrow's box is wider than its slot; where the two overlap, Reload is pointed at and pressed
                    .zIndex(1)
                HoverIconButton("chevron.down", size: 9, weight: .heavy, boxSize: SidebarMetrics.glassSide) {
                    NativeMenu.popUp([
                        ("Reload", { tab.reload() }),
                        ("Reload from Origin", { tab.reloadFromOrigin() }),
                        ("Clear Site Data and Reload", {
                            Task { await SiteSettingsPanel.clear(WKWebsiteDataStore.allWebsiteDataTypes(), of: tab) }
                        }),
                    ])
                }
                .frame(width: SidebarMetrics.glassSide / 2)
                .sharesGlass(width: SidebarMetrics.glassSide / 2)
                .tooltip("Reload Options")
                .accessibilityLabel("Reload Options")
            }
            .padding(.trailing, 4)
            .sharesGlass()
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
            size: 14, boxSize: standalone ? 28 : SidebarMetrics.glassSide, enabled: tab?.url != nil, standalone: standalone
        ) {
            reloadOrStop(tab)
        } icon: {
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

/// the reload arrow, which turns once as it blurs into a spinning wheel and once more on the way back;
/// a pointer that comes onto the wheel makes it a cross, as a click stops the load.
/// under Reduce Motion the two cross-fade and nothing turns
private struct ReloadGlyph: View {
    @Environment(\.chromeInk) private var ink
    @Environment(\.chromeGlyphOpacity) private var glyphOpacity
    @Environment(\.isChromeHovered) private var isHovered
    let isLoading: Bool
    @State private var showsStop = false
    @State private var angle = 0.0

    var body: some View {
        ZStack {
            if isLoading, showsStop {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).transition(morph)
            } else if isLoading {
                SpokeWheel(color: ink.opacity(glyphOpacity)).transition(morph)
            } else {
                Image(systemName: "arrow.clockwise").transition(morph)
            }
        }
        .frame(width: SpokeWheel.side, height: SpokeWheel.side)
        .animation(Motion.reduceMotion ? Motion.fade : .easeInOut(duration: 0.32), value: isLoading)
        .animation(isLoading ? Motion.fade : nil, value: showsStop)
        .rotationEffect(.degrees(angle))
        .onChange(of: isHovered) { showsStop = isHovered && isLoading }
        .onChange(of: isLoading) {
            showsStop = false
            guard !Motion.reduceMotion else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0)) { angle += 360 }
        }
    }

    private var morph: AnyTransition {
        Motion.reduceMotion
            ? .opacity : .opacity.combined(with: .modifier(active: Softened(amount: 1), identity: Softened(amount: 0)))
    }

    private struct Softened: ViewModifier {
        let amount: Double

        func body(content: Content) -> some View {
            content.scaleEffect(1 - 0.18 * amount).blur(radius: 3.5 * amount)
        }
    }
}

/// eight spokes turned by the render server, still under Reduce Motion
private struct SpokeWheel: NSViewRepresentable {
    static let side: CGFloat = 20
    let color: Color

    func makeNSView(context: Context) -> WheelView { WheelView() }

    func updateNSView(_ view: WheelView, context: Context) {
        view.spokes.fillColor = NSColor(color).cgColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WheelView, context: Context) -> CGSize? {
        CGSize(width: Self.side, height: Self.side)
    }

    final class WheelView: NSView {
        let spokes = CAShapeLayer()

        init() {
            super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
            wantsLayer = true
            let path = CGMutablePath()
            let spoke = CGPath(
                roundedRect: CGRect(x: -0.95, y: 5.75, width: 1.9, height: 4.25), cornerWidth: 0.95, cornerHeight: 0.95,
                transform: nil)
            for turn in 0 ..< 8 { path.addPath(spoke, transform: CGAffineTransform(rotationAngle: CGFloat(turn) * .pi / 4)) }
            spokes.path = path
            spokes.position = CGPoint(x: side / 2, y: side / 2)
            layer?.addSublayer(spokes)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // a layer drops its animations when its view leaves the window
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            spokes.contentsScale = window.backingScaleFactor
            guard !Motion.reduceMotion else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = -2 * CGFloat.pi
            spin.duration = 0.75
            spin.repeatCount = .infinity
            spokes.add(spin, forKey: "spin")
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
                .modifier(ChromeButtonFace(
                    isHovering: isHovering, enabled: enabled, standalone: standalone, boxSize: boxSize, inRow: inRow))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        // SwiftUI can keep this past the button's life: it may not hold the action
        .onHover { [hover = $isHovering, enabled] in hover.wrappedValue = $0 && enabled }
    }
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
