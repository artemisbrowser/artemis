// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// sleeping tabs are marked only with the option on; off, a sleeping row draws as an awake one does
    static func testAsleepLook(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let was = defaults.object(forKey: TabRow.marksAsleepKey)
        defer { defaults.set(was, forKey: TabRow.marksAsleepKey) }
        let title = "SelfTest Sleeping Row"
        let asleep = BrowserTab(restoring: URL(string: "https://asleep.selftest.example/")!, pinned: false)
        asleep.adopt(restoredTitle: title)
        let awake = manager.newTab(url: nil, select: false)
        defer { manager.close(awake) }
        awake.adopt(restoredTitle: title)
        func pixels(_ tab: BrowserTab) -> Data? {
            let renderer = ImageRenderer(
                content: TabRow(tab: tab, isSelected: false)
                    .environment(manager)
                    .environment(\.chromeInk, .white)
                    .frame(width: 240)
                    .background(Color.black))
            renderer.scale = 2
            return (renderer.cgImage?.dataProvider?.data).map { $0 as Data }
        }
        let unset = was == nil
        let (offAsleep, offAwake) = (pixels(asleep), pixels(awake))
        record(
            "asleep look: off as it starts, a sleeping tab's row draws the same pixels as an awake one",
            unset && asleep.isAsleep && !awake.isAsleep && offAsleep != nil && offAsleep == offAwake,
            "unset \(unset), asleep \(asleep.isAsleep)/\(awake.isAsleep), same \(offAsleep == offAwake)")
        defaults.set(true, forKey: TabRow.marksAsleepKey)
        let (onAsleep, onAwake) = (pixels(asleep), pixels(awake))
        record(
            "asleep look: on, a sleeping tab's row is marked and an awake one is drawn as before",
            onAsleep != nil && onAsleep != onAwake && onAwake == offAwake,
            "sleeping marked \(onAsleep != onAwake), awake unchanged \(onAwake == offAwake)")
    }
}
#endif
