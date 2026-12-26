// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// diag only: films each page/split switch through shotd, one swipe across the switch point per file,
    /// at 8× slow motion and at normal speed, at rest about a second either side. `junction` films only the
    /// splits whose gaps meet, two-pane besides, at 8×, each by a swipe and by focusing a tab of the next space
    static func testSplitVideo(manager: TabManager, junction: Bool = false) async {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let text = "<p>Spaces keep each project apart, with its own pinned tabs, splits and colour.</p>"
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = all(content).first(where: { $0 is PassthroughHostingView<AnyView> }),
            let screen = NSScreen.screens.first,
            let served = serveLoopback(
                "<html><body style='margin:0;font:16px -apple-system,sans-serif'><script>"
                    + "const [name, bg, band] = location.pathname.slice(1).split('-');"
                    + "document.body.style.background = '#' + bg;"
                    + "const ink = parseInt(bg.slice(0, 2), 16) < 128 ? '#e8ecf4' : '#1d1d1f';"
                    + "document.body.innerHTML = `<div style='height:72px;background:#${band}'></div>"
                    + "<div style='padding:24px 36px;color:${ink}'><h1>${name}</h1>\(String(repeating: text, count: 12))</div>`"
                    + "</script></body></html>")
        else { return record("split video: the window and its sidebar are up", false) }
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false
        becomeKey(window)
        // strip order: each pair a transition needs sits side by side
        let names = [
            "Night", "Reading", "Two", "Three", "Four", "Reading B", "Three B", "Two B", "Four B",
            "Rows", "Three rows", "Three C", "Four columns", "T", "Between", "Cross",
        ]
        let made = names.map { Space(name: $0, icon: "circle.fill") }
        manager.spaces += made
        // `<title>-<background>-<top band>`: white pages, dark ones and a blue one, so a gap between them blends
        func open(_ path: String, in space: Space) async -> BrowserTab {
            let tab = manager.newTab(select: false, in: space, opensBar: false)
            let url = URL(string: "http://127.0.0.1:\(served.port)/\(path)")!
            tab.webView.load(URLRequest(url: url))
            await settle(.seconds(15)) { tab.url == url && !tab.isLoading }
            return tab
        }
        func page(_ path: String, in space: Space) async {
            space.selectedTabID = await open(path, in: space).id
        }
        func tile(_ paths: [String], in space: Space, _ root: ([UUID]) -> SplitNode) async {
            var ids: [UUID] = []
            for path in paths { ids.append(await open(path, in: space).id) }
            space.splitGroups.append(SplitGroup(root: root(ids)))
            space.selectedTabID = ids[0]
        }
        func leaf(_ id: UUID) -> SplitNode.Child { .init(node: .leaf(id: UUID(), tab: id), ratio: 1) }
        func node(_ axis: SplitOrientation, _ children: [SplitNode.Child]) -> SplitNode.Child {
            .init(node: .split(id: UUID(), axis: axis, children: children), ratio: 1)
        }
        func columns(_ ids: [UUID]) -> SplitNode { .split(id: UUID(), axis: .columns, children: ids.map(leaf)) }
        func rows(_ ids: [UUID]) -> SplitNode { .split(id: UUID(), axis: .rows, children: ids.map(leaf)) }
        func mixed(_ ids: [UUID]) -> SplitNode {
            .split(id: UUID(), axis: .columns, children: [leaf(ids[0]), node(.rows, [leaf(ids[1]), node(.columns, ids[2...].map(leaf))])])
        }
        let two = ["Notes-ffffff-eef2f8", "Dark-1d2333-2a3350"]
        let three = ["One-ffffff-eef2f8", "Two-1d2333-2a3350", "Three-ffffff-fde8d8"]
        let four = ["Tall-ffffff-eef2f8", "Blue-2f6fd6-2558a8", "Small-ffffff-e6f4ea", "Dark-1d2333-2a3350"]
        await page("Night-1d2333-2a3350", in: made[0])
        await page("Reading-ffffff-f2f2f4", in: made[1])
        await tile(two, in: made[2], columns)
        await tile(three, in: made[3], columns)
        await tile(four, in: made[4], mixed)
        await page("Reading-ffffff-f2f2f4", in: made[5])
        await tile(three, in: made[6], columns)
        await tile(two, in: made[7], columns)
        await tile(four, in: made[8], mixed)
        await tile(["Top-ffffff-eef2f8", "Bottom-1d2333-2a3350"], in: made[9], rows)
        await tile(["Top-ffffff-eef2f8", "Middle-1d2333-2a3350", "Bottom-ffffff-fde8d8"], in: made[10], rows)
        await tile(three, in: made[11], columns)
        await tile(["A-ffffff-eef2f8", "B-1d2333-2a3350", "C-ffffff-fde8d8", "D-2f6fd6-2558a8"], in: made[12], columns)
        await tile(["Code-1d2333-2a3350", "Docs-f4efe6-e9d8b8", "Blue-2f6fd6-2558a8"], in: made[13]) {
            .split(id: UUID(), axis: .columns, children: [leaf($0[0]), node(.rows, [leaf($0[1]), leaf($0[2])])])
        }
        await page("Between-fde8d8-f6c9a8", in: made[14])
        await tile(["Code-1d2333-2a3350", "Docs-f4efe6-e9d8b8", "Blue-2f6fd6-2558a8", "Mint-e6f4ea-c7e6d0"], in: made[15]) {
            .split(id: UUID(), axis: .columns, children: [node(.rows, [leaf($0[0]), leaf($0[1])]), node(.rows, [leaf($0[2]), leaf($0[3])])])
        }
        // each split shown once off camera, so its panes have laid out at their own width
        for space in made {
            manager.selectSpace(space)
            try? await Task.sleep(for: .seconds(1.2))
        }
        // the first visit's app-icon card, answered "Not now"
        manager.card = nil

        let f = window.frame
        // a notification banner over the window can't be filmed around and isn't ours to close
        let windowRect = CGRect(x: f.minX, y: screen.frame.maxY - f.maxY, width: f.width, height: f.height)
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let banners = windows.filter { info in
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
            return owner.contains("Notification") && bounds.intersects(windowRect)
        }
        guard banners.isEmpty else {
            return record("split video: no banner covers the window", false, "banners \(banners.count)")
        }
        let rect = "\(Int(f.minX)),\(Int(screen.frame.maxY - f.maxY)),\(Int(f.width)),\(Int(f.height))"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folder = "\(home)/.cache/artemis/discord-shots/split-switch/transitions-\(Int(Date().timeIntervalSince1970))"
        emit("note split video: \(folder)")

        // from strip index `from` to its neighbour `way` along, filmed slow then at normal speed
        let shots: [(name: String, from: Int, way: Int32)] = junction ? [
            ("2-single", 2, -1), ("single-2", 1, 1), ("T-single", 13, 1), ("single-T", 14, -1),
            ("cross-single", 15, -1), ("single-cross", 14, 1),
        ] : [
            ("single-single", 1, -1), ("single-2", 1, 1), ("2-single", 2, -1), ("2-3", 2, 1), ("3-2", 3, -1),
            ("3-4", 3, 1), ("4-3", 4, -1), ("4-single", 4, 1), ("single-4", 5, -1), ("single-3", 5, 1),
            ("3-single", 6, -1), ("2-4", 7, 1), ("4-2", 8, -1), ("rows2-rows3", 9, 1), ("rows3-rows2", 10, -1),
            ("columns3-columns4", 11, 1), ("columns4-columns3", 12, -1),
        ]
        var failed: [String] = []
        for shot in shots {
            for (slow, swipe) in junction ? [(true, true), (true, false)] : [(true, true), (false, true)] {
                let pace: Double = slow ? 8 : 1
                let from = made[shot.from], to = made[shot.from + Int(shot.way)]
                manager.selectSpace(from)
                try? await Task.sleep(for: .seconds(1.5))
                let take = "\(shot.name)-\(slow ? "slow" : "normal")\(swipe ? "" : "-focus")"
                let out = "\(folder)/\(take).mov"
                let request = URL(fileURLWithPath: "\(home)/.cache/artemis/orch/shotreq/splitvideo-\(take)")
                try? "\(rect) \(out) \(slow ? 14 : 7)\n".write(to: request, atomically: true, encoding: .utf8)
                // shotd takes the request as its capture starts, after any other lane's; the rest covers the start
                for _ in 0..<240 where FileManager.default.fileExists(atPath: request.path) {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                try? await Task.sleep(for: .seconds(2))
                SplitMorph.pace = pace
                SplitMorph.waits = []
                if swipe {
                    let moves = Array(repeating: -6 * shot.way, count: 20) + Array(repeating: 0, count: 20)
                    await trackpadSwipe(
                        moves: moves, over: host, in: window, every: .milliseconds(Int(16 * pace)), hold: .zero, settle: .zero)
                } else if let tab = to.selectedTab ?? to.tabs.first {
                    manager.focus(tab)
                }
                var answer = "none"
                for _ in 0..<200 {
                    if FileManager.default.fileExists(atPath: request.path + ".done") { answer = "done"; break }
                    if let err = try? String(contentsOfFile: request.path + ".err", encoding: .utf8) { answer = "err \(err)"; break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                SplitMorph.pace = 1
                emit("note split video \(take): switch to morph \(SplitMorph.waits.map { "\(Int($0 * 1000)) ms" })")
                for end in [".done", ".err"] { try? FileManager.default.removeItem(atPath: request.path + end) }
                // shotd's file can take the next shot's first frames; a still gap marks where this one ends
                try? await Task.sleep(for: .seconds(3))
                if manager.currentSpace !== to || answer != "done" { failed.append("\(take) \(answer)") }
            }
        }
        record("split video: every transition landed and shotd filmed it", failed.isEmpty, "\(failed), \(folder)")
    }
}
#endif
