// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the app's springs. `bounce` is the overshoot: 0 = critically damped, higher = more spring.
/// it belongs on movement (slides, scale); pure fades stay flat so colour and opacity don't wobble
@MainActor public enum Motion {
    /// macOS's Reduce Motion setting, kept current; every preset below honours it
    public private(set) static var reduceMotion: Bool = {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }()

    /// a spatial preset; under Reduce Motion a short ease with no overshoot
    private static func moving(_ duration: Double, _ bounce: Double) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: duration, bounce: bounce)
    }

    private static func movingSpring(_ duration: Double, _ bounce: Double) -> Spring {
        reduceMotion ? Spring(duration: 0.12, bounce: 0) : Spring(duration: duration, bounce: bounce)
    }

    /// the sidebar pinning in/out. a `Spring` so `BrowserShell` can drive the
    /// AppKit shell with the same physics SwiftUI uses
    public static var sidebarSpring: Spring { movingSpring(0.42, 0.16) }
    public static var sidebar: Animation { .spring(sidebarSpring) }

    /// the collapsed sidebar's edge-hover overlay sliding in: `sidebarSpring`'s
    /// bounce over the user's Reveal speed
    public static func sidebarRevealSpring(duration: Double) -> Spring {
        movingSpring(duration, 0.16)
    }

    /// library ⇄ spaces panel slide, rail-width changes — gentle overshoot
    public static var panelSpring: Spring { movingSpring(0.40, 0.18) }
    public static var panel: Animation { .spring(panelSpring) }

    /// space carousel snapping to rest after a swipe release. a `Spring` so a
    /// layer can settle with the same physics
    public static var carouselSpring: Spring { movingSpring(0.45, 0.22) }

    /// the mini-player panel springing in, settling into a corner, or reshaping
    /// to its video; `PanelMotion` steps it on the display clock
    public static var pipSpring: Spring { movingSpring(0.42, 0.18) }
    public static var carousel: Animation { .spring(carouselSpring) }

    /// the intro's full-screen sky settling into the browser window
    public static var landing: Animation { moving(0.9, 0.1) }

    /// the backdrop colour settling after a swipe release. no bounce: an
    /// overshoot would blend in a third space's colour
    public static var spaceColorSettle: Animation { .easeOut(duration: spaceColorSettleDuration) }
    public static var spaceColorSettleDuration: Double { reduceMotion ? 0.2 : 0.42 }

    /// small accents that should pop: selection, chevrons, inline reveals. a `Spring` so a layer can pop with the same physics
    public static let popSpring = Spring(duration: 0.30, bounce: 0.34)
    public static var pop: Animation { moving(popSpring.duration, popSpring.bounce) }

    /// the drag ghost reshaping between a tab row and a favourite tile
    public static var morph: Animation { moving(0.5, 0.36) }

    /// the url pill's glass growing into the address bar and shrinking back
    public static var address: Animation { moving(0.25, 0.18) }

    /// a glass control swelling into its menu and settling back
    public static var menu: Animation { moving(0.42, 0.32) }

    /// hovers and quick toggles. a `Spring` so a layer can fade with the same physics
    public static var hoverSpring: Spring { movingSpring(0.22, 0.10) }
    public static var hover: Animation { moving(0.22, 0.10) }

    /// the agent's mark travelling to where it will act
    public static var sprite: Animation { moving(0.3, 0.12) }

    /// a surface trailing the pointer: no bounce, and slow enough to glide between the pointer's samples
    public static var follow: Animation { moving(0.55, 0) }

    /// a window leaving: a short accelerating fade with a slight shrink
    public static var exitDuration: Double { reduceMotion ? 0.1 : 0.15 }

    /// a view sliding in from `edge`; a plain fade under Reduce Motion
    public static func slide(_ edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    /// a view growing in from `scale`; a plain fade under Reduce Motion
    public static func grow(from scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: scale, anchor: anchor))
    }

    /// opacity and colour cross-fades, with no bounce
    public static let fade = Animation.easeInOut(duration: 0.2)

    /// a small surface answering the pointer at once, with no bounce
    public static let quick = Animation.easeOut(duration: 0.12)

    /// a load bar's fill catching up with the page's progress
    public static let progress = Animation.easeOut(duration: 0.25)

    /// the web card swapping pages, eased in and out by `PageStackView`
    public static let contentSwapDuration: TimeInterval = 0.08
}

public extension CALayer {
    /// runs `keyPath` from `gap` off its model value back to it, in the render server. additive:
    /// the caller has already set the model, and a retarget mid-flight sums with slides still running;
    /// a frame shown before the render server starts the slide holds it at `gap`
    func addSlide(_ keyPath: String, gap: CGFloat, curve: CABasicAnimation, key: String) {
        curve.keyPath = keyPath
        curve.isAdditive = true
        curve.fillMode = .backwards
        curve.fromValue = gap
        curve.toValue = 0
        add(curve, forKey: key)
    }
}

public extension CASpringAnimation {
    /// `spring`'s render-server twin, run to rest
    convenience init(_ spring: Spring) {
        self.init(perceptualDuration: spring.duration, bounce: spring.bounce)
        duration = settlingDuration
    }
}
