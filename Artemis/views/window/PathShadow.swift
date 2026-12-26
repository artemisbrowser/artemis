// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// a black shadow cast by `shape`, for the background of an opaque view with that outline
struct PathShadow: View, Animatable {
    var shape: UnevenRoundedRectangle
    var opacity: Double
    let radius: CGFloat
    var x: CGFloat = 0
    var y: CGFloat = 0
    /// the switch `opacity` changes with, in Core Animation
    var play: SplitSwitch?

    var animatableData: AnimatablePair<Double, UnevenRoundedRectangle.AnimatableData> {
        get { .init(opacity, shape.animatableData) }
        set { (opacity, shape.animatableData) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Caster(shape: shape, opacity: opacity, radius: radius, offset: CGSize(width: x, height: y), play: play).allowsHitTesting(false)
    }

    private struct Caster: NSViewRepresentable {
        let shape: UnevenRoundedRectangle
        let opacity: Double
        let radius: CGFloat
        let offset: CGSize
        let play: SplitSwitch?

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: CasterView, context: Context) -> CGSize? {
            CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
        }

        func makeNSView(context: Context) -> CasterView { CasterView() }

        func updateNSView(_ view: CasterView, context: Context) {
            var shape = shape
            if context.environment.layoutDirection == .rightToLeft {
                // as `clipShape` mirrors it
                let r = shape.cornerRadii
                shape.cornerRadii = .init(
                    topLeading: r.topTrailing, bottomLeading: r.bottomTrailing, bottomTrailing: r.bottomLeading, topTrailing: r.topLeading)
            }
            view.shape = shape
            if let play, play.serial != view.played {
                let from = Double(view.shadowLayer.shadowOpacity)
                view.shadowLayer.play("shadowOpacity", play) { from + (opacity - from) * $0 }
            } else {
                view.shadowLayer.shadowOpacity = Float(opacity)
            }
            view.played = play?.serial
            view.shadowLayer.shadowRadius = radius
            view.shadowLayer.shadowOffset = offset
        }
    }

    final class CasterView: NSView {
        var shape = UnevenRoundedRectangle() {
            didSet { if shape.cornerRadii != oldValue.cornerRadii { needsLayout = true } }
        }
        var played: Int?
        /// AppKit clears a shadow set on the view's own layer when the appearance or the window changes
        let shadowLayer = CALayer()
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            shadowLayer.shadowColor = .black
            shadowLayer.actions = Dictionary(
                uniqueKeysWithValues: ["shadowPath", "shadowOpacity", "shadowRadius", "shadowOffset"].map { ($0, NSNull()) })
            layer?.addSublayer(shadowLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            shadowLayer.shadowPath = shape.path(in: bounds).cgPath
        }
    }
}
