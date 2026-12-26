// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

@MainActor private final class Asked {
    var strip = -1.0
    var colour = -1.0
}

extension SelfTest {
    /// a jump builds no panel for a space it passes. looked at while the strip is in the first half of its slide, so a
    /// panel built at rest, however late the look, doesn't count
    static func testSidebarJump(manager: TabManager) async {
        let added = (1...5).map { Space(name: "SelfTest Jump \($0)", icon: "circle.fill") }
        let home = manager.currentSpace
        let speed = "spaceTransitionDuration", wasSpeed = UserDefaults.standard.object(forKey: speed)
        manager.spaces.append(added[0])
        defer {
            UserDefaults.standard.set(wasSpeed, forKey: speed)
            manager.selectSpace(home)
            manager.spaces.removeAll { space in added.contains { $0 === space } }
        }
        manager.selectSpace(added[0])
        try? await Task.sleep(for: .milliseconds(1200))
        guard let strip = BrowserWindows.shared.window(of: manager)?.contentView.flatMap(SpaceStripProbe.init),
            let first = manager.spaces.firstIndex(where: { $0 === added[0] })
        else { return record("sidebarjump: the strip is up", false) }
        let from = strip.position(set: true)
        UserDefaults.standard.set(2.0, forKey: speed)
        // spaces this new have no panels yet
        manager.spaces.append(contentsOf: added[1...])
        let passed = added[3], target = Double(first + 4), asked = Asked()
        // with its panel still to build, the jump starts with its switch and not with the click
        let isLate = !manager.builtPanels.contains(added[4].id)
        withObservationTracking { _ = manager.spacePagePosition } onChange: {
            MainActor.assumeIsolated { asked.strip = manager.stripPosition }
        }
        withObservationTracking { _ = manager.backdropPosition } onChange: {
            MainActor.assumeIsolated { asked.colour = manager.colourPosition }
        }
        manager.selectSpace(added[4])
        record(
            "sidebarjump: a view that updates as a jump to an unbuilt panel announces its positions reads where the strip went",
            isLate && asked.strip == target - 1 && asked.colour == target - 1,
            "late \(isLate), strip \(asked.strip), colour \(asked.colour), from \(from) to \(target)")
        var look: (at: Double, built: Bool)?
        await settle {
            let at = strip.position()
            guard (0.5...0.99).contains(target - at) else { return false }
            look = (at, manager.builtPanels.contains(passed.id))
            return true
        }
        record(
            "sidebarjump: a jump from space 1 to 5 slides with no panel built for \(passed.name)",
            from == Double(first) && look?.built == false,
            "from \(from), " + (look.map { "at \($0.at) of \(target) built \($0.built)" } ?? "never seen sliding"))
        await settle(.seconds(8)) { manager.builtPanels.contains(passed.id) }
        record("sidebarjump: \(passed.name) stands ready once the strip has settled beside it", manager.builtPanels.contains(passed.id))
    }
}
#endif
