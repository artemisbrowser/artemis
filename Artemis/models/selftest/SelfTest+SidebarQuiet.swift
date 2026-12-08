// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// switching tabs within a space redraws the live tab list, never the whole sidebar
    static func testSidebarQuiet(manager: TabManager) async {
        let tabs = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        defer { for tab in tabs { manager.close(tab) } }
        manager.isCommandBarVisible = false
        manager.selectedTabID = tabs[0].id
        try? await Task.sleep(for: .milliseconds(500))
        let counts = await Bench.bodies {
            for step in 1...6 {
                manager.selectedTabID = tabs[step % 3].id
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let sidebar = counts["Sidebar", default: 0], slots = counts["PanelSlot", default: 0]
        record("sidebarquiet: 6 tab switches ran the sidebar body \(sidebar)x, the live list \(slots)x", sidebar == 0 && slots >= 6)
    }
}
#endif
