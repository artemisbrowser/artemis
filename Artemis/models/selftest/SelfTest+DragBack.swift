// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a sidebar list for the drag-back records and shots: A B, folder Reading (X Y Z), C D
    private struct DragBackList {
        let space: Space
        let loose: [BrowserTab]
        let folder: TabFolder
        let filed: [BrowserTab]
    }

    private static func dragBackList(manager: TabManager, preset: Int) async -> DragBackList {
        let home = manager.currentSpace
        let space = manager.createSpace(
            name: "Drag Back", icon: "square.dashed", appearance: SpacePreset.all[preset].appearance, profileID: home.profileID)
        space.tabs.forEach { manager.close($0) }
        manager.selectSpace(space)
        manager.isCommandBarVisible = false
        let names = ["Artemis", "Spaces", "Folders", "Split View", "Download", "Changelog", "Privacy"]
        var tabs: [BrowserTab] = []
        for (n, name) in names.enumerated() {
            let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
            let path = n == 0 ? "" : name.lowercased().replacingOccurrences(of: " ", with: "-")
            tab.webView.loadHTMLString(
                "<html><title>\(name)</title><body>\(name)</body></html>", baseURL: URL(string: "https://artemisbrowser.app/\(path)"))
            tabs.append(tab)
        }
        manager.selectedTabID = tabs[0].id
        await settle(.seconds(8)) { tabs.allSatisfy { !$0.isLoading } }
        let folder = manager.newFolder(named: "Reading", in: .section(.today), at: 2)!
        for (n, tab) in tabs[4...6].enumerated() { manager.moveTab(tab, to: .folder(folder.id), at: n) }
        for (n, tab) in tabs[0...3].enumerated() { manager.moveTab(tab, to: .section(.today), at: n < 2 ? n : n + 1) }
        folder.isExpanded = true
        let list = DragBackList(space: space, loose: Array(tabs[0...3]), folder: folder, filed: Array(tabs[4...6]))
        await settle { DragBackProbe.drag != nil && tabs.allSatisfy { DragBackProbe.rows[.tab($0.id)] != nil } }
        try? await Task.sleep(for: .milliseconds(500))
        return list
    }

    private static func rect(_ tab: BrowserTab) -> CGRect { DragBackProbe.rows[.tab(tab.id)] ?? .zero }

    /// picks `tab` up 40 pt in from its leading edge, as a press on the row would
    private static func pick(_ tab: BrowserTab) -> CGFloat {
        let r = rect(tab)
        DragBackProbe.drag?.begin(tab, fromEssentials: false, at: CGPoint(x: r.minX + 40, y: r.midY), grab: CGSize(width: 40, height: r.height / 2))
        return r.minX + 40
    }

    /// the drag moved to `point` in steps, as a hand would, then what the sidebar marks there
    private static func move(to point: CGPoint, steps: Int = 1, hold: Duration = .milliseconds(250)) async -> (line: Bool, outline: Bool) {
        guard let drag = DragBackProbe.drag else { return (false, false) }
        let from = drag.location
        for n in 1...max(steps, 1) {
            let t = CGFloat(n) / CGFloat(max(steps, 1))
            drag.location = CGPoint(x: from.x + (point.x - from.x) * t, y: from.y + (point.y - from.y) * t)
            if steps > 1 { try? await Task.sleep(for: .milliseconds(16)) }
        }
        try? await Task.sleep(for: hold)
        // one mark hides a pass after the other shows
        await settle(.seconds(1)) { DragBackProbe.line != DragBackProbe.outline }
        return (DragBackProbe.line, DragBackProbe.outline)
    }

    private static func release() async {
        DragBackProbe.drag?.end()
        letGo()
        await settle(.seconds(2)) { DragBackProbe.drag?.isDragging == false }
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// a button-up outside every view, which is what hands the pointer back after a drag
    private static func letGo() {
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: -100, y: -100), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        up.map { NSApp.postEvent($0, atStart: false) }
    }

    /// A row dragged back over its own place shows a dashed outline round the faded row and no line;
    /// anywhere else shows the line. Released there, nothing moves, nothing is undoable, nothing saves.
    static func testDragBack(manager: TabManager) async {
        let home = manager.currentSpace
        let list = await dragBackList(manager: manager, preset: 2)
        defer {
            manager.selectSpace(home)
            manager.deleteSpace(list.space)
        }
        let space = list.space
        func order() -> String {
            (space.entries(in: .section(.today)) + space.entries(in: .folder(list.folder.id))).map { entry in
                if case .tab(let id) = entry { space.tabs.first { $0.id == id }?.title ?? "?" } else { "folder" }
            }.joined(separator: ",")
        }

        // the faded row, from its top edge, middle and bottom edge; then one slot away, above the row before it
        func marks(_ tab: BrowserTab, away: BrowserTab, place: String) async {
            let x = pick(tab), r = rect(tab)
            var back: [String] = []
            for y in [r.minY + 3, r.midY, r.maxY - 3] {
                let seen = await move(to: CGPoint(x: x, y: y))
                if !seen.outline || seen.line { back.append("y \(Int(y - r.minY)): line \(seen.line), outline \(seen.outline)") }
            }
            let near = await move(to: CGPoint(x: x, y: rect(away).minY + 3))
            _ = await move(to: CGPoint(x: x, y: r.midY))
            let undoable = manager.undo.canUndo, saves = manager.saveRequests, before = order()
            await release()
            let still = order() == before && manager.undo.canUndo == undoable && manager.saveRequests == saves
            record(
                "drag back: over its own place \(place), from above, the middle and below, the faded row is outlined and no line shows",
                back.isEmpty, back.isEmpty ? "outlined at all three" : back.joined(separator: "; "))
            record(
                "drag back: one slot away \(place) the line shows and no outline",
                near.line && !near.outline, "line \(near.line), outline \(near.outline)")
            record(
                "drag back: released over its own place \(place), nothing moves, no undo, no save or sync write",
                still, "order \(order() == before), undo \(manager.undo.canUndo == undoable), saves \(manager.saveRequests - saves)")
        }
        manager.undo.removeAllActions()
        await marks(list.loose[1], away: list.loose[0], place: "in the list")
        await marks(list.filed[1], away: list.filed[0], place: "in a folder")

        // the last of a folder taken out past the folder's end: its line sits below the faded row
        let last = list.filed[2], r = rect(last), x = pick(last)
        let out = await move(to: CGPoint(x: x - 14, y: r.midY))
        let lineY = DragBackProbe.lineY
        await release()
        record(
            "drag back: the last row of a folder taken out past its end draws the line below the faded row, not through it",
            out.line && !out.outline && lineY >= r.maxY && space.parent(of: .tab(last.id)) == .section(.today),
            "line \(out.line) at \(Int(lineY - r.minY)) pt into a \(Int(r.height)) pt row, outline \(out.outline), moved out \(space.parent(of: .tab(last.id)) == .section(.today))")

        // a real move still lands and saves
        let moved = list.loose[1], saves = manager.saveRequests
        _ = pick(moved)
        let line = await move(to: CGPoint(x: rect(moved).minX + 40, y: rect(list.loose[0]).minY + 3))
        await release()
        record(
            "drag back: released one slot away it moves there and saves",
            line.line && space.entries(in: .section(.today)).first == .tab(moved.id) && manager.saveRequests > saves,
            order())
    }

    /// a drag begun in the first frames of a space, by click and by a swipe still settling, reads that space's rows:
    /// the line lands between the rows it is over, and the release files the tab there
    static func testDragAfterSwitch(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("drag after switch: the sidebar is up", false) }
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let short = Space(name: "SelfTest Short", icon: "circle.fill"), long = Space(name: "SelfTest Long", icon: "circle.fill")
        manager.spaces.append(contentsOf: [short, long])
        defer {
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { $0 === short || $0 === long }
            manager.undo.removeAllActions()
            manager.isSidebarCollapsed = wasCollapsed
        }
        for (space, count) in [(short, 1), (long, 7)] {
            manager.selectSpace(space, animatePosition: false)
            for _ in 0..<count { _ = manager.newTab(url: nil, select: false) }
        }
        manager.isCommandBarVisible = false
        for swipes in [false, true] {
            let how = swipes ? "a swipe" : "a click"
            manager.selectSpace(long)
            try? await Task.sleep(for: .milliseconds(1000))
            let rows = long.rows(in: .today).compactMap { row in if case .tab(let tab) = row.kind { tab } else { nil } }
            guard rows.count >= 6 else { return record("drag after switch: the long list is up", false, "\(rows.count) rows") }
            let (moved, over) = (rows[0], rows[4]), x = rect(moved).minX + 40
            manager.selectSpace(short)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(1000))
            if swipes {
                becomeKey(window)
                let travel = host.bounds.width * 0.6
                await trackpadSwipe(
                    moves: Array(repeating: Int32(-travel / 10), count: 10), over: host, in: window, every: .milliseconds(8), settle: .zero)
            } else {
                manager.selectSpace(long)
            }
            let began = CACurrentMediaTime()
            await settle(.seconds(2)) { manager.currentSpace === long && rect(moved).height > 0 && rect(over).height > 0 }
            let waited = Int((CACurrentMediaTime() - began) * 1000), at = rect(over).minY
            _ = pick(moved)
            // rows sort by the pointer's height; its x is the resting one, as a hand would aim
            let seen = await move(to: CGPoint(x: x, y: at + 3), hold: .milliseconds(120))
            let lineY = DragBackProbe.lineY
            let strangers = DragBackProbe.rows.keys.count { entry in short.tabs.contains { entry == .tab($0.id) } }
            await release()
            let order = long.rows(in: .today).compactMap { row in if case .tab(let tab) = row.kind { tab.id } else { nil } }
            let want = [rows[1], rows[2], rows[3], moved, over].map(\.id)
            record(
                "drag after switch: straight after \(how) the line and the drop use the new space's rows",
                manager.currentSpace === long && seen.line && abs(lineY - at) < 12 && strangers == 0 && Array(order.prefix(5)) == want,
                "rows up after \(waited) ms, line \(seen.line) at \(Int(lineY)) for \(Int(at)), \(strangers) of the old space's rows, order \(Array(order.prefix(5)) == want)")
        }

        // let go of past the quarter page, before the fingers lift
        guard let folder = manager.newFolder(in: .section(.today), at: 0, space: long), let moved = short.tabs.first else { return }
        manager.selectSpace(long)
        try? await Task.sleep(for: .milliseconds(1000))
        let row = DragBackProbe.rows[.folder(folder.id)] ?? .zero
        manager.selectSpace(short)
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(1000))
        _ = pick(moved)
        manager.swipeOrigin = short.id
        manager.selectSpace(long, animatePosition: false)
        try? await Task.sleep(for: .milliseconds(300))
        let drawn = await Bench.bodies { _ = await move(to: CGPoint(x: row.midX, y: row.midY)) }["PanelSlot \(long.name)", default: 0]
        await release()
        let filed = folder.children.contains(.tab(moved.id))
        manager.swipeOrigin = nil
        record(
            "drag after switch: past a swipe's quarter page the folder a drop goes into lights before the fingers lift",
            row.height > 0 && drawn > 0 && filed, "folder \(row.height > 0), its list drawn \(drawn)x, filed \(filed)")
    }

    /// shots and one clip for Fin through shotd: the outline in the list and in a folder, Light and Dark, and a real move's line
    static func testDragBackShots(manager: TabManager) async {
        let home = manager.currentSpace, hadAppearance = NSApp.appearance
        let requests = URL.homeDirectory.appending(path: ".cache/artemis/orch/shotreq")
        let out = URL.homeDirectory.appending(path: ".cache/artemis/discord-shots/dragback")
        var missed: [String] = []
        func capture(_ name: String, window: NSWindow, seconds: Int? = nil, during: (@MainActor () async -> Void)? = nil) async {
            let rect = window.frame, top = NSScreen.screens[0].frame.maxY - rect.maxY
            let file = out.appending(path: "\(name).\(seconds == nil ? "png" : "mov")"), request = requests.appending(path: "dragback-\(name)")
            let spec = "\(Int(rect.minX)),\(Int(top)),\(Int(rect.width)),\(Int(rect.height)) \(file.path)" + (seconds.map { " \($0)" } ?? "")
            try? spec.write(to: request, atomically: true, encoding: .utf8)
            let done = URL(fileURLWithPath: request.path + ".done"), failed = URL(fileURLWithPath: request.path + ".err")
            // shotd takes the request file as it starts; one it never takes is withdrawn
            await settle(.seconds(10)) { !FileManager.default.fileExists(atPath: request.path) }
            if FileManager.default.fileExists(atPath: request.path) {
                try? FileManager.default.removeItem(at: request)
                missed.append("\(name) not taken")
                return
            }
            if let during {
                try? await Task.sleep(for: .seconds(1))
                await during()
            }
            await settle(.seconds(70)) { FileManager.default.fileExists(atPath: done.path) || FileManager.default.fileExists(atPath: failed.path) }
            if !FileManager.default.fileExists(atPath: done.path) {
                missed.append("\(name) \((try? String(contentsOf: failed, encoding: .utf8)) ?? "no answer")")
            }
            try? FileManager.default.removeItem(at: done)
            try? FileManager.default.removeItem(at: failed)
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let list = await dragBackList(manager: manager, preset: 1)
            guard let window = list.loose[0].webView.window else {
                missed.append("\(dark) no window")
                manager.selectSpace(home)
                manager.deleteSpace(list.space)
                continue
            }
            let level = window.level
            window.level = .floating
            window.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1))
            let scheme = dark ? "dark" : "light"
            for (tab, place) in [(list.loose[1], "list"), (list.filed[1], "folder")] {
                // the ghost held off the faded row's lower half, so the outline shows round it
                let x = pick(tab)
                _ = await move(to: CGPoint(x: x + 30, y: rect(tab).maxY - 4), steps: 10, hold: .seconds(1))
                await capture("back-\(place)-\(scheme)", window: window)
                if !dark, place == "list" {
                    _ = await move(to: CGPoint(x: x + 30, y: rect(list.loose[0]).minY + 3), steps: 10, hold: .seconds(1))
                    await capture("move-list-light", window: window)
                }
                DragBackProbe.drag?.clear()
                letGo()
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !dark {
                // away, back from above, back from below; the same in the folder; then a real drop
                await capture("dragback-light", window: window, seconds: 34) {
                    // each y a point the cursor dwells on; the last is where it lets go
                    @MainActor func walk(_ tab: BrowserTab, _ ys: [CGFloat]) async {
                        let x = pick(tab) + 24
                        try? await Task.sleep(for: .seconds(1))
                        for y in ys { _ = await move(to: CGPoint(x: x, y: y), steps: 30, hold: .seconds(1.6)) }
                        await release()
                        try? await Task.sleep(for: .seconds(1))
                    }
                    let b = rect(list.loose[1]), y = rect(list.filed[1])
                    let a = rect(list.loose[0]).minY + 3, x = rect(list.filed[0]).minY + 3
                    await walk(list.loose[1], [a, b.minY + 4, x, b.maxY - 4])
                    await walk(list.filed[1], [x, y.minY + 4, rect(list.filed[2]).maxY - 3, y.maxY - 4])
                    await walk(list.loose[1], [a])
                }
            }
            window.level = level
            manager.selectSpace(home)
            manager.deleteSpace(list.space)
        }
        NSApp.appearance = hadAppearance
        record("drag back shots: five and a clip through shotd", missed.isEmpty, missed.joined(separator: "; "))
    }
}
#endif
