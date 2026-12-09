// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import WebKit

extension SelfTest {
    /// the last incognito window takes its store with it, preloaded page included
    static func testIncognitoWarmPage(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let incognito = makeIncognito(from: manager)
        BrowserTab.warmPage(in: incognito.dataStore(for: incognito.currentSpace))
        let warmed = BrowserTab.warmPage?.configuration.websiteDataStore.isPersistent == false
        incognito.windowWillClose()
        let held = BrowserTab.warmPage?.configuration.websiteDataStore.isPersistent == false
        record(
            "incognito: a closed window's store leaves with the preloaded page", warmed && !held,
            "warmed \(warmed), held after close \(held)")
    }
}
#endif
