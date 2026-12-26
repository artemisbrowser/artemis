// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// A switch between spaces cut short by another, or by its space going, comes to rest with the strip, colour, page
    /// and dot all on one space: the window looks as it does when that space is landed on afresh.
    static func testSwitchInterrupted(manager: TabManager) async {
        guard let painted = await PaintedSpaces("Interrupted", count: 5, manager: manager)
        else { return record("interrupted switch: the window is up and the pages are served", false) }
        defer { painted.remove() }
        let spaces = painted.spaces

        func check(_ name: String, from: Int, endsOn end: Int, _ act: () async -> Void) async {
            await painted.land(on: from)
            await act()
            await settle { manager.swipeOrigin == nil }
            try? await Task.sleep(for: .milliseconds(1200))
            guard let at = spaces.firstIndex(where: { $0 === manager.currentSpace }) else {
                return record("interrupted switch: \(name) rests on one space", false, "on \(manager.currentSpace.name)")
            }
            let drawn = painted.shows(at), (left, control) = await painted.leftover(awayTo: at == 2 ? 3 : 2)
            record(
                "interrupted switch: \(name) rests with strip, colour, page and dot on one space",
                at == end && drawn && left < 0.004 && control > 0.2,
                "from \(from) to \(at), wanted \(end), page drawn \(drawn), "
                    + String(format: "%.2f%% unlike a fresh landing, %.0f%% unlike another space", left * 100, control * 100))
        }
        /// a swipe towards the next space held past the switch, `act` run under the resting fingers
        func held(_ act: () -> Void) async {
            let swipe = Task { await painted.swipe([-0.6, 0, 0]) }
            try? await Task.sleep(for: .milliseconds(560))
            act()
            await swipe.value
        }

        await check("a swipe begun as another lifts", from: 0, endsOn: 2) {
            await painted.swipe([-0.6])
            await painted.swipe([-0.6])
        }
        await check("a swipe caught as it settles and taken back", from: 0, endsOn: 0) {
            await painted.swipe([-0.6])
            await painted.swipe([0.9, 0])
        }
        // the lift is still in the event queue as the key arrives
        await check("⌃ and a digit as a swipe lifts", from: 0, endsOn: 3) {
            await painted.swipe([-0.6])
            painted.pressDigit(of: 3)
        }
        await check("⌃ and a digit as a swipe settles", from: 0, endsOn: 3) {
            await painted.swipe([-0.6])
            await settle { manager.swipeOrigin == nil }
            painted.pressDigit(of: 3)
        }
        await check("a swipe begun as ⌃ and a digit's slide runs", from: 0, endsOn: 3) {
            painted.pressDigit(of: 2)
            await painted.swipe([-0.6])
        }
        await check("⌃ and a digit under resting fingers", from: 0, endsOn: 3) { await held { painted.pressDigit(of: 3) } }
        await check("the space swiped to removed under resting fingers", from: 3, endsOn: 3) {
            await held { manager.deleteSpace(spaces[4]) }
        }
        await check("a space before it removed under resting fingers", from: 2, endsOn: 3) {
            await held { manager.deleteSpace(spaces[0]) }
        }
    }
}
#endif
