// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// a layer that shows the space carousel's position, in pages, and that a trackpad swipe moves itself
@MainActor protocol CarouselFollower: AnyObject {
    /// where it is on screen now, part way through any animation
    var presentedPosition: Double? { get }
    /// a swipe's step: there at once, ending any slide or fade but a `carry`
    func follow(_ position: Double)
    /// there in the render server, on the curve of a swipe's settle (`snaps`) or of a press's glide
    func settle(to position: Double, snaps: Bool)
    /// there in the render server at an even speed, over `Motion.swipeAheadDuration`
    func runAhead(to position: Double)
    /// `follow` from where it is drawn: the way there eases out, under whatever `follow` sets next
    func carry(to position: Double)
}

extension CALayer {
    /// eases out a jump of `gap` that the model value has already made, in place of one still easing
    func carry(_ keyPath: String, gap: CGFloat) {
        removeAnimation(forKey: "carry")
        guard abs(gap) > 0.001 else { return }
        addSlide(keyPath, gap: gap, curve: .carry(), key: "carry")
    }
}

extension CABasicAnimation {
    /// the pace a `carry` runs out at
    static func carry() -> CABasicAnimation {
        let ease = CABasicAnimation()
        ease.duration = 0.2
        ease.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return ease
    }
}
