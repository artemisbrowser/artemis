// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// a jump across spaces builds no panel for a space it slides past
    static func testSidebarJump(manager: TabManager) async {
        let added = (1...5).map { Space(name: "SelfTest Jump \($0)", icon: "circle.fill") }
        let home = manager.currentSpace
        manager.spaces.append(contentsOf: added)
        defer {
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { space in added.contains { $0 === space } }
        }
        manager.selectSpace(added[0], animatePosition: false)
        try? await Task.sleep(for: .milliseconds(800))
        let glide = await Bench.bodies {
            manager.selectSpace(added[4])
            try? await Task.sleep(for: .milliseconds(120))
        }
        let settled = await Bench.bodies { try? await Task.sleep(for: .milliseconds(800)) }
        let passed = added[3].name
        record(
            "sidebarjump: a jump from space 1 to 5 built \(passed) \(glide["PanelSlot \(passed)", default: 0])x mid-slide, \(settled["PanelSlot \(passed)", default: 0])x once settled beside it",
            glide["PanelSlot \(passed)", default: 0] == 0 && settled["PanelSlot \(passed)", default: 0] > 0)
    }
}
#endif
