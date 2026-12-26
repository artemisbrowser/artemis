// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    private static let historyPreloadKey = "selftestHistoryPreload"

    /// only when named, over two launches: the first fills the trail, the second counts
    /// the trail reads that held main
    static func testHistoryPreload(manager: TabManager) async {
        let defaults = UserDefaults.standard, profile = manager.core.defaultProfile
        let host = "history-preload.selftest.example"
        guard defaults.bool(forKey: historyPreloadKey) else {
            let pad = String(repeating: "q7Rx", count: 175)
            profile.history.merge((0..<5000).map {
                HistoryEntry(
                    url: URL(string: "https://\(host)/page/\($0)?s=\(pad)")!, title: "Seeded page \($0)",
                    lastVisited: Date() - Double($0) * 60, visitCount: 1)
            })
            profile.history.saveNow()
            manager.selectedTab?.load(URL(string: "https://\(demoSite)/")!)
            try? await Task.sleep(for: .seconds(3))
            defaults.set(true, forKey: historyPreloadKey)
            emit("history preload: 5000 pages left open for the relaunch")
            NSApp.terminate(nil)
            while true { try? await Task.sleep(for: .seconds(1)) }
        }
        defaults.removeObject(forKey: historyPreloadKey)
        let count = profile.history.entries.count
        let file = AppStorageLocation.file("history.json")
        let held = HistoryStore.readsInPlace.filter { $0.url == file }.map { Int($0.took / .milliseconds(1)) }
        record(
            "history: a relaunch reads a 5000-page trail off main",
            held.isEmpty && count >= 4900,
            "read on main \(held) ms, \(count) pages")
        profile.history.forget { $0.url.host() == host }
        profile.history.saveNow()
    }
}
#endif
