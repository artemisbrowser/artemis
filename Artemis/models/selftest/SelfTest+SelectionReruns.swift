// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// the view bodies one tab selection reruns across the window, by a plain selection, Next Tab's key and a row click
    static func testSelectionReruns(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("selection reruns: the window is up", false)
        }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        let space = manager.createSpace(name: "Selection Reruns", icon: "🔁", appearance: origin.appearance, profileID: origin.profileID)
        var favourites: [BrowserTab] = []
        defer {
            for tab in favourites where manager.essentials.contains(where: { $0 === tab }) { manager.toggleEssential(tab) }
            for tab in favourites { manager.close(tab) }
            manager.deleteSpace(space)
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        manager.selectSpace(space, animatePosition: false)
        func make(_ name: String, select: Bool = true) async -> BrowserTab {
            manager.isCommandBarVisible = false
            let url = URL(string: "https://selreruns-\(name.lowercased()).selftest.example/")!
            let tab = manager.newTab(url: nil, select: select, in: space, opensBar: false)
            tab.customName = "Reruns \(name)"
            tab.webView.loadHTMLString("<html><body>\(name)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            return tab
        }
        var rows: [BrowserTab] = []
        for name in ["T1", "T2", "T3", "T4", "T5"] { rows.append(await make(name)) }
        let folded = [await make("F1"), await make("F2")]
        _ = manager.newFolder(with: folded)
        let paired = [await make("S1"), await make("S2")]
        _ = manager.createSplit(paired)
        for index in 1...8 {
            let tab = await make("Fav\(index)", select: false)
            manager.toggleEssential(tab)
            favourites.append(tab)
        }
        for tab in space.tabs where ![rows, folded, paired].joined().contains(where: { $0 === tab }) { manager.close(tab) }
        // the five plain rows in the order the sidebar shows them, one after another
        let seq = space.visibleRows.flatMap(\.tabs).filter { tab in rows.contains { $0 === tab } }
        let at = space.visibleRows.firstIndex { $0.tabs.first === seq.first } ?? 0
        guard seq.count == 5, space.visibleRows.count > at + 4, (0..<5).allSatisfy({ space.visibleRows[at + $0].tabs.first === seq[$0] })
        else { return record("selection reruns: five plain rows in a run", false, "rows \(space.visibleRows.count)") }
        rows = seq
        manager.selectedTabID = rows[0].id
        becomeKey(window)
        try? await Task.sleep(for: .seconds(1))
        emit("note selection reruns: \(space.visibleRows.count) rows, \(manager.essentials.count) favourites")

        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func row(_ tab: BrowserTab) -> NSPoint? {
            func find(_ e: NSObject, _ depth: Int) -> CGRect? {
                guard depth < 60 else { return nil }
                if ax(e, "accessibilityLabel") as? String == tab.customName,
                    let frame = (ax(e, "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 120, window.frame.contains(frame)
                {
                    return frame
                }
                for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                    if let found = find(child, depth + 1) { return found }
                }
                return nil
            }
            return find(content, 0).map { window.convertPoint(fromScreen: NSPoint(x: $0.midX, y: $0.midY)) }
        }
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            ).map { NSApp.sendEvent($0) }
        }
        func key(_ type: NSEvent.EventType) {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "]", charactersIgnoringModifiers: "]",
                isARepeat: false, keyCode: 30
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        func list(_ counts: [String: Int]) -> String {
            "\(counts.values.reduce(0, +)) bodies: " + counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }

        let idle = await Bench.bodies { try? await Task.sleep(for: .milliseconds(600)) }
        emit("note selection reruns idle 600 ms: \(list(idle))")
        // T1 -> T2 -> T3 -> T4 -> T5, each by another path, then back to T1 the same way
        let paths = ["plain", "key", "click", "plain", "key", "click"]
        var tiles: [String] = [], rowRuns: [String] = []
        for (index, path) in paths.enumerated() {
            let target = rows[(index % 4) + 1]
            if index == 4 {
                manager.selectedTabID = rows[0].id
                try? await Task.sleep(for: .seconds(1))
            }
            let spot = path == "click" ? row(target) : nil
            let counts = await Bench.bodies {
                switch path {
                case "key":
                    key(.keyDown)
                    try? await Task.sleep(for: .milliseconds(60))
                    key(.keyUp)
                case "click":
                    if let spot {
                        mouse(.leftMouseDown, at: spot)
                        try? await Task.sleep(for: .milliseconds(80))
                        mouse(.leftMouseUp, at: spot)
                    }
                default:
                    manager.selectedTabID = target.id
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
            let landed = manager.selectedTabID == target.id
            tiles.append("\(path) \(counts["EssentialTile"] ?? 0)")
            rowRuns.append("\(path) \(counts["TabRow"] ?? 0)")
            emit("note selection reruns \(path) -> \(target.customName ?? "?") landed \(landed): \(list(counts))")
            try? await Task.sleep(for: .milliseconds(400))
        }
        record("selection reruns: the counts were taken", true)
        record("selection reruns: moving between rows reruns no favourite tile", tiles.allSatisfy { $0.hasSuffix(" 0") }, tiles.joined(separator: ", "))
        record(
            "selection reruns: moving between rows reruns only the two rows it lights and dims",
            rowRuns.allSatisfy { Int($0.split(separator: " ").last ?? "") ?? 99 <= 2 }, rowRuns.joined(separator: ", "))
    }
}
#endif
