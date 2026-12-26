// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// a switch to or from a split, as Core Animation plays it
struct SplitSwitch {
    /// tells it from the one played before
    let serial: Int
    /// the share of its way it starts from: past 0 where it turns back one cut short
    let from: Double
    /// moves gaps on `SplitMorph.spring`; else it only fades, on PageStack's curve
    let morphs: Bool
    /// the page edges the gaps fill with
    let edges: [BrowserTab.ID: PaneEdges]

    /// how long it runs
    var duration: Double { morphs ? SplitMorph.spring.settlingDuration : Motion.contentSwapDuration * SplitMorph.pace }

    fileprivate var curve: CABasicAnimation {
        guard !morphs else { return CASpringAnimation(SplitMorph.spring) }
        let fade = CABasicAnimation()
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return fade
    }
}

extension CALayer {
    /// sets `keyPath` to its value at the switch's end and plays it there. `value`: by share of the way
    func play(_ keyPath: String, _ play: SplitSwitch, value: (Double) -> Any) {
        let curve = play.curve
        curve.keyPath = keyPath
        curve.fromValue = value(play.from)
        curve.toValue = value(1)
        curve.fillMode = .backwards
        setValue(value(1), forKeyPath: keyPath)
        add(curve, forKey: keyPath)
    }
}

/// a split in a host of its own, laid out once at rest: a switch moves only the layers around and over it
struct SplitCard: NSViewRepresentable {
    @Environment(TabManager.self) private var tabManager
    @Environment(RearrangeDragState.self) private var rearrange
    @Environment(TooltipState.self) private var tooltip: TooltipState?
    let group: SplitGroup
    let space: Space
    let incoming: Bool
    /// a switch to or from it is under way: until `play` it waits unseen, or stays as it was
    let isSwitching: Bool
    let play: SplitSwitch?
    /// the switch waiting to play undoes the one still playing
    let turnsBack: Bool
    /// a page lies under it, which its gaps open out of
    let overPage: Bool
    /// false where the page fades above it instead
    let fades: Bool
    /// the split coming in over this one, whose outline it turns into
    let toward: SplitNode?

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SplitCardView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func makeNSView(context: Context) -> SplitCardView { SplitCardView() }

    func updateNSView(_ view: SplitCardView, context: Context) {
        if view.shown?.group !== group || view.shown?.space !== space {
            view.shown = (group, space)
            // a hosted region gets none of the window root's environment on its own
            view.hosting.rootView = AnyView(
                SplitContentView(group: group, space: space) { [weak view] in view?.settleGaps() }
                    .environment(\.layoutDirection, .leftToRight)
                    .environment(tabManager)
                    .environment(tooltip)
                    .environment(rearrange))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard isSwitching else { return view.rest() }
        view.fillBehind(space.appearance)
        guard let play else { return view.wait(incoming: incoming, turnsBack: turnsBack) }
        view.play(
            play, group.layoutRoot, incoming: incoming, overPage: overPage, fades: fades, toward: toward,
            base: NSColor(tabManager.currentSpace.appearance.cardBase).cgColor)
    }
}

final class SplitCardView: NSView {
    fileprivate let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    /// what `hosting` draws
    fileprivate var shown: (group: SplitGroup, space: Space)?
    /// the panes, cut by the gaps of the split they turn into
    private let front = Panes()
    /// the space's own backdrop, which shows in the gaps while the window's turns to the next
    private var behind: NSHostingView<FillLayer>?
    /// the panes' reach across the gaps
    private var reach: CALayer?
    /// the size `reach` and the panes' mask were drawn at
    private var drawnSize = CGSize.zero
    private var played: Int?

    private final class Panes: NSView {
        override var isFlipped: Bool { true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        front.wantsLayer = true
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        for (view, parent) in [(front, self), (hosting, front)] as [(NSView, NSView)] {
            view.frame = parent.bounds
            view.autoresizingMask = [.width, .height]
            parent.addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard drawnSize != .zero else { return settleGaps() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = CATransform3DMakeScale(size.width / drawnSize.width, size.height / drawnSize.height, 1)
        reach?.transform = scale
        front.layer?.mask?.transform = scale
        front.layer?.mask?.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard let behind, let content = window?.contentView, let clip = behind.superview else { return }
        clip.frame = bounds
        behind.frame = clip.convert(content.bounds, from: content)
    }

    fileprivate func rest() {
        played = nil
        settleGaps()
        behind?.superview?.removeFromSuperview()
        behind = nil
        layer?.removeAnimation(forKey: "opacity")
        alphaValue = 1
    }

    /// gaps as they rest, with no split's outline cut out of the panes
    fileprivate func settleGaps() {
        reach?.removeFromSuperlayer()
        reach = nil
        front.layer?.mask = nil
        drawnSize = .zero
    }

    /// a split a switch turns back to or from plays on until the switch does. any other being left shows
    /// whole, as nothing is drawn under it any more
    fileprivate func wait(incoming: Bool, turnsBack: Bool) {
        if incoming {
            if played == nil { alphaValue = 0 }
        } else if !turnsBack {
            layer?.removeAnimation(forKey: "opacity")
            alphaValue = 1
        }
    }

    fileprivate func fillBehind(_ appearance: SpaceAppearance) {
        guard behind == nil else { return }
        let clip = NSView(frame: bounds), fill = NSHostingView(rootView: FillLayer(appearance: appearance))
        clip.clipsToBounds = true
        fill.sizingOptions = []
        fill.safeAreaRegions = []
        clip.addSubview(fill)
        addSubview(clip, positioned: .below, relativeTo: front)
        behind = fill
        needsLayout = true
    }

    func play(_ play: SplitSwitch, _ root: SplitNode, incoming: Bool, overPage: Bool, fades: Bool, toward: SplitNode?, base: CGColor) {
        guard played != play.serial, let layer else { return }
        played = play.serial
        settleGaps()
        drawnSize = bounds.size
        if let toward {
            // it stays under the split coming in, then takes along what shows around that split's panes
            let leave = CABasicAnimation(keyPath: "opacity")
            leave.fromValue = 1
            leave.toValue = 0
            leave.duration = Motion.contentSwapDuration * SplitMorph.pace
            leave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            leave.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + SplitMorph.spring.duration
            leave.fillMode = .backwards
            alphaValue = 0
            layer.add(leave, forKey: "opacity")
            cut(play, by: toward, keeping: root)
        } else if !fades {
            alphaValue = 1
        } else {
            alphaValue = incoming ? 1 : 0
            layer.play("opacity", play) { incoming ? $0 : 1 - $0 }
        }
        guard play.morphs, !incoming || overPage else { return }
        fillGaps(play, fits(root, keeping: toward), opening: incoming, base: base)
    }

    private func fits(_ root: SplitNode, keeping: SplitNode?) -> [PaneFit] {
        PaneFit.all(
            of: root, in: bounds, gap: splitPaneGap, radius: WindowChrome.visibleRadius(inset: WindowChrome.edgeInset),
            inner: UserDefaults.standard.object(forKey: SplitGap.innerCornersKey) as? Bool ?? true, keeping: keeping)
    }

    /// each pane's edge lines stretched from its resting frame to where it abuts the next, shown as far as the gap has shut
    private func fillGaps(_ play: SplitSwitch, _ fits: [PaneFit], opening: Bool, base: CGColor) {
        let reach = CALayer()
        reach.zPosition = 1
        // one tone: a pane whose edge line is missing makes every pane reach in the card's base
        let isLined = fits.allSatisfy { fit in fit.grown.allSatisfy { play.edges[fit.tab]?.sides[$0] != nil } }
        for fit in fits {
            let sides = fit.grown, shut = fit.frame(0), rest = fit.rest
            guard !sides.isEmpty else { continue }
            let pane = CALayer(), gap = shape()
            pane.frame = bounds
            pane.backgroundColor = base
            // each line starts a corner's depth inside the pane, so it fills the pane's rounded-off corners too
            let depth = fit.radius
            for side in isLined ? sides : [] {
                let line = CALayer()
                line.contents = play.edges[fit.tab]?.sides[side]?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                line.frame =
                    switch side {
                    case .leading: CGRect(x: shut.minX, y: shut.minY, width: rest.minX - shut.minX + depth, height: shut.height)
                    case .trailing: CGRect(x: rest.maxX - depth, y: shut.minY, width: shut.maxX - rest.maxX + depth, height: shut.height)
                    case .top: CGRect(x: shut.minX, y: shut.minY, width: shut.width, height: rest.minY - shut.minY + depth)
                    case .bottom: CGRect(x: shut.minX, y: rest.maxY - depth, width: shut.width, height: shut.maxY - rest.maxY + depth)
                    }
                pane.addSublayer(line)
            }
            gap.play("path", play) { share in
                let path = CGMutablePath()
                path.addPath(fit.outline(opening ? share : 1 - share))
                path.addPath(fit.outline(1))
                return path
            }
            pane.mask = gap
            reach.addSublayer(pane)
        }
        front.layer?.addSublayer(reach)
        self.reach = reach
    }

    /// takes the gaps `split` opens out of the panes as they widen and fade in, and leaves the shadow around them
    private func cut(_ play: SplitSwitch, by split: SplitNode, keeping root: SplitNode) {
        let fits = fits(split, keeping: root), around = bounds.insetBy(dx: -40, dy: -40)
        let mask = CALayer(), whole = CALayer(), panes = shape()
        mask.bounds = around
        mask.position = CGPoint(x: bounds.midX, y: bounds.midY)
        whole.frame = around
        whole.backgroundColor = .black
        whole.play("opacity", play) { 1 - $0 }
        let radius = fits.first?.radius ?? 0
        panes.play("path", play) { share in
            let path = CGMutablePath()
            path.addRect(around)
            path.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: bounds).cgPath)
            for fit in fits { path.addPath(fit.outline(share)) }
            return path
        }
        mask.addSublayer(whole)
        mask.addSublayer(panes)
        front.layer?.mask = mask
    }

    private func shape() -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.contentsScale = window?.backingScaleFactor ?? 2
        shape.fillRule = .evenOdd
        return shape
    }
}
