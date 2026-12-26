// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

/// reports the sidebar ink's brightness each time SwiftUI draws it
private struct InkGauge: View {
    struct Leaf: View, Animatable {
        var ink: Double
        let drawn: (Double) -> Void
        var animatableData: Double {
            get { ink }
            set { ink = newValue }
        }

        var body: some View {
            let _ = drawn(ink)
            Color.black.opacity(ink)
        }
    }

    let manager: TabManager
    let drawn: (Double) -> Void

    var body: some View { Leaf(ink: RGBA(manager.blendedInk).brightness, drawn: drawn) }
}

extension SelfTest {
    /// between a dark and a light space the ink is first drawn after the switch's work, and the colour sets off before
    /// it: the ink and the dots join the colour where it is, end with it, and never appear already finished
    static func testInkJoins(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("ink joins: the window and its sidebar are up", false) }
        let origin = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let speed = "spaceTransitionDuration", wasSpeed = UserDefaults.standard.object(forKey: speed)
        UserDefaults.standard.set(0.2, forKey: speed)
        let made = [("Ink Dark", RGBA(0.05, 0.05, 0.10)), ("Ink Light", RGBA(0.94, 0.94, 0.96)), ("Ink Last", RGBA(0.10, 0.05, 0.05))].map {
            manager.createSpace(
                name: $0.0, icon: "drop", appearance: SpaceAppearance(fill: .solid, colors: [$0.1]), profileID: origin.profileID)
        }
        defer {
            UserDefaults.standard.set(wasSpeed, forKey: speed)
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin)
            manager.isSidebarCollapsed = wasCollapsed
        }
        let (dark, light) = (made[0], made[1])
        let (from, to) = (RGBA(dark.chromeInk).brightness, RGBA(light.chromeInk).brightness)
        let slot = Double(manager.spaces.firstIndex { $0 === dark } ?? 0)

        var frames: [(at: CFTimeInterval, ink: Double, colour: Double)] = []
        let backdrop = views(content).first { String(describing: type(of: $0)) == "BackdropLayersView" }
        /// how far the window is from the dark space to the light one, on screen
        func colour() -> Double {
            (backdrop?.subviews ?? []).compactMap(\.layer).reduce(-1) { $0 + Double(($1.presentation() ?? $1).opacity) } - slot
        }
        let gauge = NSHostingView(rootView: AnyView(InkGauge(manager: manager) {
            frames.append((CACurrentMediaTime(), ($0 - from) / (to - from), colour()))
        }))
        gauge.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        let holder = NSWindow(contentRect: gauge.frame, styleMask: .borderless, backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentView = gauge
        holder.displayIfNeeded()
        defer { gauge.rootView = AnyView(EmptyView()) }

        /// the frames drawn once `work` more has held the main thread inside the switch that `act` makes, and when
        /// each dot's fade began, counted from the end of that work
        func drawn(working work: Double, _ act: () async -> Void) async -> (frames: [(at: CFTimeInterval, ink: Double, colour: Double)], dots: [Double]) {
            manager.selectSpace(dark)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(900))
            var resumed: CFTimeInterval = 0
            withObservationTracking { _ = manager.selectedSpaceID } onChange: {
                MainActor.assumeIsolated {
                    usleep(UInt32(work * 1_000_000))
                    resumed = CACurrentMediaTime()
                }
            }
            frames = []
            await act()
            var begins: [Double] = []
            await settle(.seconds(1)) {
                // 0 until Core Animation has taken the fade
                begins = (host.layer.map(layers) ?? []).compactMap { $0.animation(forKey: "fade") as? CABasicAnimation }
                    .filter { $0.keyPath == "backgroundColor" && $0.beginTime > 0 }.map(\.beginTime)
                return !begins.isEmpty
            }
            try? await Task.sleep(for: .milliseconds(700))
            return (frames.filter { resumed > 0 && $0.at > resumed && $0.ink > 0.001 && $0.ink < 0.999 }, begins.map { $0 - resumed })
        }
        func furthest(_ frames: [(at: CFTimeInterval, ink: Double, colour: Double)]) -> Double {
            frames.map { abs($0.ink - $0.colour) }.max() ?? 1
        }

        func note(_ dots: [Double]) -> String {
            String(format: "%ld dots, the last %.0f ms after that work", dots.count, (dots.max() ?? 1) * 1000)
        }

        let press = await drawn(working: 0.06) { manager.selectSpace(light) }
        record("ink joins: a press's ink stays with the colour", press.frames.count > 2 && furthest(press.frames) < 0.2,
               String(format: "%ld frames, at most %.2f of the way apart", press.frames.count, furthest(press.frames)))
        record("ink joins: and its dots count from before the switch's work was done", (press.dots.max() ?? 1) < 0, note(press.dots))

        let travel = Double(host.frame.width) * 1.3
        // an eighth of a page would take the ink's first step, and fade the dots before the switch
        let flick = await drawn(working: 0.06) {
            await trackpadSwipe(
                moves: Array(repeating: Int32((-0.1 * travel / 5).rounded()), count: 5), over: host, in: window, settle: .zero)
        }
        record("ink joins: so does a flick's", flick.frames.count > 2 && furthest(flick.frames) < 0.2,
               String(format: "%ld frames, at most %.2f of the way apart", flick.frames.count, furthest(flick.frames)))
        record("ink joins: and its dots", (flick.dots.max() ?? 1) < 0, note(flick.dots))

        let long = await drawn(working: 0.5) { manager.selectSpace(light) }
        let lasts = (long.frames.last?.at ?? 0) - (long.frames.first?.at ?? 0)
        record("ink joins: after half a second's work the ink still fades", long.frames.count > 2 && lasts > 0.05 && (long.frames.first?.ink ?? 1) < 0.7,
               String(format: "%ld frames over %.0f ms, from %.2f", long.frames.count, lasts * 1000, long.frames.first?.ink ?? -1))
        record("ink joins: and ends on the light space's", abs((frames.last?.ink ?? 0) - 1) < 0.01 && manager.currentSpace === light,
               "\(frames.last?.ink ?? -1)")

        /// the opacity the space's colour fades from
        func fade(_ space: Space) -> Double? {
            guard let index = manager.stripSpaces.firstIndex(where: { $0 === space }),
                  let layer = backdrop?.subviews.first(where: { $0.layer?.zPosition == CGFloat(index) })?.layer,
                  let first = (layer.animation(forKey: "fade") as? CAKeyframeAnimation)?.values?.first as? Double else { return nil }
            return Double(layer.opacity) + first
        }
        // the space drawn part-way when the second switch comes, and the one that switch adds
        for (name, way, half, next) in [("on", made, made[1], made[2]), ("back", made.reversed(), made[2], made[1])] {
            let first = Double(made.firstIndex { $0 === way[0] } ?? 0)
            var isInside = false, fades = false, start = 0.0
            // a busy Mac can take longer over the second switch than the first one's fade has left
            for _ in 0..<8 where !isInside {
                manager.selectSpace(way[0])
                try? await Task.sleep(for: .milliseconds(700))
                manager.selectSpace(way[1])
                await settle(.milliseconds(300)) { (0.1...0.9).contains(abs(colour() - first)) }
                isInside = (0.05...0.95).contains(abs(colour() - first))
                manager.selectSpace(way[2])
                await settle(.milliseconds(200)) { fade(half) != nil && fade(next) != nil }
                fades = fade(next) != nil
                start = fade(half) ?? -1
            }
            record("ink joins: a second switch \(name) inside the first one's fade goes on from the colour drawn",
                   isInside && fades && start > 0 && start < 1, "inside \(isInside), fades \(fades), from \(start)")
        }

        // over the light space, whose colour goes from under the two others to the top
        var left = false, passed = false
        for _ in 0..<8 where !left && !passed {
            manager.selectSpace(made[2])
            try? await Task.sleep(for: .milliseconds(700))
            // no panel: the glide starts with the switch, its new order and its fade in one turn
            manager.builtPanels.remove(dark.id)
            manager.selectSpace(dark)
            await settle(.milliseconds(300)) {
                (left, passed) = (fade(made[2]) != nil, fade(light) != nil)
                return left || passed
            }
        }
        record("ink joins: a jump fades from the space it leaves, not from the one it passes", left && !passed,
               "the one it leaves \(left), the one it passes \(passed)")
    }
}
#endif
