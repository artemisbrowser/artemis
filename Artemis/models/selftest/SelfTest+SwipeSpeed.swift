// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a swipe settles on the pager's own spring in the same time, quick flick or slow drag;
    /// a keyboard switch keeps its eased glide
    static func testSwipeSpeed(manager: TabManager) async {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = all(content).first(where: { $0 is PassthroughHostingView<AnyView> }),
            let pager = SpaceStripProbe(in: content)?.clip.layer
        else { return record("swipe speed: the window, its sidebar and the space pager are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        let space = manager.createSpace(
            name: "Swipe speed", icon: "hand.draw", appearance: origin.appearance, profileID: origin.profileID)
        manager.isCommandBarVisible = false
        defer {
            manager.deleteSpace(space)
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        try? await Task.sleep(for: .milliseconds(600))

        func slide() -> CAAnimation? {
            (pager.animationKeys() ?? []).last { $0.hasPrefix("slide") }.flatMap(pager.animation(forKey:))
        }
        /// seconds from the finger lifting to the pager coming to rest on the switch, and its curve on the way;
        /// the switch itself lands at the quarter-page crossing, before the lift
        func swipe(_ dx: Int32, every gap: Int) async -> (settle: Double, curve: CAAnimation?) {
            let before = manager.selectedSpaceID
            let lifted = await trackpadSwipe(dx, over: host, in: window, every: .milliseconds(gap), settle: .zero)
            var curve: CAAnimation?, settle = -1.0
            while CACurrentMediaTime() - lifted < 2 {
                let now = slide()
                if curve != nil, now == nil {
                    settle = CACurrentMediaTime() - lifted
                    break
                }
                curve = curve ?? now
                try? await Task.sleep(for: .milliseconds(5))
            }
            try? await Task.sleep(for: .milliseconds(700))
            return (manager.selectedSpaceID == before ? -1 : settle, curve)
        }

        // the test space is last, so a finger moving right reveals the one before it
        let fast = await swipe(20, every: 12)
        let slow = await swipe(-20, every: 120)
        let springs = [fast.curve, slow.curve].map { ($0 as? CASpringAnimation)?.duration ?? 0 }
        record(
            "swipe speed: a quick release and a slow one settle on the same spring, as soon as each other",
            fast.settle > 0 && slow.settle > 0 && abs(fast.settle - slow.settle) < 0.05
                && springs[0] > 0 && abs(springs[0] - springs[1]) < 0.001,
            String(format: "fast %.3f s, slow %.3f s, springs %.3f / %.3f s", fast.settle, slow.settle, springs[0], springs[1]))

        let neighbour = manager.spaces.count - 2
        manager.selectSpace(at: neighbour)
        var glide: CAAnimation?
        for _ in 0..<40 where glide == nil {
            try? await Task.sleep(for: .milliseconds(5))
            glide = slide()
        }
        let transition = UserDefaults.standard.object(forKey: "spaceTransitionDuration") as? Double ?? 0.2
        record(
            "swipe speed: a keyboard switch still glides at the space transition speed",
            glide.map { !($0 is CASpringAnimation) && abs($0.duration - transition) < 0.01 } ?? false,
            "\(glide.map { "\(type(of: $0)) \($0.duration) s" } ?? "no slide"), transition \(transition) s")
        try? await Task.sleep(for: .milliseconds(500))
    }
}
#endif
