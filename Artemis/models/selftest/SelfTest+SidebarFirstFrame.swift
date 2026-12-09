// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// a new window's first frame builds only the shown space's panel; its neighbours follow once it is on screen
    static func testSidebarFirstFrame(manager: TabManager) async {
        let added = (1...3).map { Space(name: "SelfTest Strip \($0)", icon: "circle.fill") }
        manager.spaces.append(contentsOf: added)
        defer { manager.spaces.removeAll { space in added.contains { $0 === space } } }
        try? await Task.sleep(for: .milliseconds(500))
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        func shown() -> NSWindow? {
            NSApp.windows.first { !known.contains(ObjectIdentifier($0)) && $0.occlusionState.contains(.visible) }
        }
        let opening = Task { await Scripting.openWindow(incognito: false, on: added[1].id) }
        let first = await Bench.bodies {
            let start = ContinuousClock.now
            while shown() == nil, ContinuousClock.now - start < .seconds(3) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        let later = await Bench.bodies { try? await Task.sleep(for: .milliseconds(500)) }
        if let opened = await opening.value { BrowserWindows.shared.window(of: opened)?.close() }
        try? await Task.sleep(for: .milliseconds(300))
        func built(_ counts: [String: Int]) -> [String] {
            added.map(\.name).filter { counts["PanelSlot \($0)", default: 0] > 0 }
        }
        let before = built(first), after = built(later)
        record(
            "sidebarfirstframe: before the window showed it built \(before), then \(after)",
            before == [added[1].name] && Set(after).isSuperset(of: [added[0].name, added[2].name]))
    }
}
#endif
