// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    static func testTabBar(manager: TabManager) async {
        WindowChrome.offersTop = true
        defer { WindowChrome.offersTop = false }
        let defaults = UserDefaults.standard
        let home = manager.currentSpace
        let space = manager.createSpace(
            name: "Bar SelfTest", icon: "sparkles", appearance: SpacePreset.all[2].appearance,
            profileID: manager.currentProfile.id)
        let hosts = ["github.com", "apple.com", "wikipedia.org", "figma.com", "developer.apple.com", "youtube.com",
            "news.ycombinator.com", "linear.app", "calendar.google.com", "mail.google.com", "notion.so"]
        let pins = hosts.prefix(3).map { BrowserTab(restoring: URL(string: "https://\($0)/")!, pinned: true) }
        let today = hosts.dropFirst(3).map { BrowserTab(restoring: URL(string: "https://\($0)/")!, pinned: false) }
        space.tabs += pins + today
        space.normalizeTree()
        manager.selectSpace(space, animatePosition: false)
        manager.selectedTabID = today[1].id
        defer {
            defaults.set(false, forKey: WindowChrome.tabsOnTopKey)
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
        }
        let wasCollapsed = manager.isSidebarCollapsed
        defaults.set(true, forKey: WindowChrome.tabsOnTopKey)
        func strip() -> StripView? {
            func find(_ view: NSView) -> StripView? {
                view as? StripView ?? view.subviews.lazy.compactMap(find).first
            }
            return BrowserWindows.shared.window(of: manager)?.contentView.flatMap(find)
        }
        let rowCount = space.rows(in: .today).count
        await settle { strip().map { $0.placement.frames.count == rowCount && $0.cellCount > 0 } ?? false }
        let mounted = strip().map { ($0.placement.frames.count, $0.cellCount, $0.placement.visible(at: $0.offset).count) }
        record(
            "tabbar: Top mounts today's strip with a slot per row and a cell per visible one, and the sidebar is a drawer",
            mounted.map { $0.0 == rowCount && $0.1 == $0.2 } == true && manager.tabsOnTop && manager.isSidebarCollapsed,
            "rows \(rowCount) strip \(String(describing: mounted)) onTop \(manager.tabsOnTop) collapsed \(manager.isSidebarCollapsed)")
        record(
            "tabbar: Top counts as toolbar shown, so ⌘L edits the address in the toolbar",
            BrowserToolbar.isShown, "isShown \(BrowserToolbar.isShown)")
        let titles: [String] = strip().flatMap { strip -> [String]? in
            guard let frame = strip.placement.frames.first, let window = strip.window else { return nil }
            let at = strip.convert(NSPoint(x: frame.x + frame.width / 2 - strip.offset, y: strip.bounds.midY), to: nil)
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            return click.flatMap { strip.menu(for: $0) }?.items.map(\.title)
        } ?? []
        record(
            "tabbar: a right-click on a strip tab offers the sidebar row's menu",
            titles.contains("Close Tab") && titles.contains("Rename Tab…") && titles.contains("Pin Tab"),
            "\(titles)")

        if let bar = strip(), let window = bar.window {
            func drag(row: Int, to x: CGFloat, dwell: Bool = false) async {
                func event(_ type: NSEvent.EventType, _ localX: CGFloat) -> NSEvent? {
                    NSEvent.mouseEvent(
                        with: type, location: bar.convert(NSPoint(x: localX, y: bar.bounds.midY), to: nil),
                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1)
                }
                let frame = bar.placement.frames[row]
                let start = frame.x + frame.width / 2 - bar.offset
                if let down = event(.leftMouseDown, start) { bar.mouseDown(with: down) }
                if let nudge = event(.leftMouseDragged, start + 6) { bar.mouseDragged(with: nudge) }
                if let move = event(.leftMouseDragged, x) { bar.mouseDragged(with: move) }
                if dwell { try? await Task.sleep(for: .milliseconds(600)) }
                if let up = event(.leftMouseUp, x) { bar.mouseUp(with: up) }
                try? await Task.sleep(for: .milliseconds(250))
            }
            func tab(at row: Int) -> BrowserTab? { space.rows(in: .today)[row].tabs.first }
            func row(of tab: BrowserTab?) -> Int? { space.rows(in: .today).firstIndex { $0.tabs.first?.id == tab?.id } }
            // the narrow lab strip scrolls, so drags start from its second whole cell on screen
            func first() -> Int { bar.placement.visible(at: bar.offset).sorted().dropFirst().first ?? 1 }
            func pitch() -> CGFloat { bar.placement.frames[first() + 1].x - bar.placement.frames[first()].x }
            func centre() -> CGFloat {
                bar.placement.frames[first()].x + bar.placement.frames[first()].width / 2 - bar.offset
            }

            let start = first()
            let lifted = tab(at: start)
            await drag(row: start, to: centre() + 2.4 * pitch())
            record("tabbar: dragging a strip tab past two neighbours drops it two places on", row(of: lifted) == start + 2,
                "row \(String(describing: row(of: lifted))) from \(start)")

            let (left, right) = (tab(at: first()), tab(at: first() + 1))
            await drag(row: first(), to: centre() + pitch(), dwell: true)
            let group = left.flatMap { space.splitGroup(containing: $0.id) }
            record("tabbar: resting a dragged tab on another's middle splits the two",
                group.map { group in right.map { group.tabIDs.contains($0.id) } ?? false } ?? false,
                "group \(String(describing: group?.tabIDs.count))")
            try? await Task.sleep(for: .milliseconds(250))
            let glass = bar.subviews.first { $0 is NSGlassEffectView && !$0.isHidden }
            record("tabbar: the strip's selected glass is as tall as a pinned tab's highlight",
                glass?.frame.height == 28, "\(String(describing: glass?.frame))")
            // a pane's title can land a hop before its chip redraws
            func paneTitles() -> [String] {
                (group?.tabIDs ?? []).compactMap { id in space.tabs.first { $0.id == id }?.displayTitle }
            }
            func labels() -> [String] { bar.subviews.compactMap { ($0 as? StripCell)?.accessibilityLabel() } }
            await settle { labels().contains(paneTitles().joined(separator: ", ")) }
            let titles = paneTitles()
            record("tabbar: a split's chip names each of its panes",
                titles.count == 2 && labels().contains(titles.joined(separator: ", ")), "\(labels()) want \(titles)")
            if let group, let third = space.rows(in: .today).last(where: { if case .tab = $0.kind { true } else { false } })?.tabs.first {
                func chip() -> StripCell? {
                    bar.subviews.compactMap { $0 as? StripCell }.first { $0.accessibilityLabel()?.hasPrefix(titles[0] + ", ") == true }
                }
                func parts() -> Int { chip()?.accessibilityLabel()?.components(separatedBy: ", ").count ?? 0 }
                manager.addToSplit(group, tab: third)
                await settle { parts() == 3 }
                let grew = parts()
                manager.close(third)
                await settle { parts() == 2 }
                record("tabbar: a split's chip follows its panes as they join and leave",
                    grew == 3 && parts() == 2 && chip().map { $0.pane(at: $0.bounds.width - 1) } == 1,
                    "grew \(grew) now \(chip()?.accessibilityLabel() ?? "none") members \(group.tabIDs.count)")
            }
            if let group { manager.dissolveSplit(group) }
            try? await Task.sleep(for: .milliseconds(250))

            // a wide window fits the stage's tabs: more until the run overflows
            var filler: [BrowserTab] = []
            while bar.placement.contentWidth - bar.bounds.width <= 80, filler.count < 60 {
                let extra = BrowserTab(restoring: URL(string: "https://filler.selftest.example/")!, pinned: false)
                filler.append(extra)
                space.tabs.append(extra)
                space.normalizeTree()
                await settle { bar.placement.frames.count == space.rows(in: .today).count }
            }
            let room = bar.placement.contentWidth - bar.bounds.width
            let towardEnd = bar.offset < room / 2
            let (from, carried) = (bar.offset, tab(at: first()))
            await drag(row: first(), to: towardEnd ? bar.bounds.width - 4 : 4, dwell: true)
            record("tabbar: a tab held at an end of an overflowing strip scrolls it",
                room > 40 && abs(bar.offset - from) > 20, "offset \(from) → \(bar.offset) room \(room)")
            if let made = carried.flatMap({ space.splitGroup(containing: $0.id) }) { manager.dissolveSplit(made) }
            for extra in filler { manager.close(extra) }
            await settle { bar.placement.frames.count == space.rows(in: .today).count }
            try? await Task.sleep(for: .milliseconds(250))

            // one step: the lifted row's centre comes to rest in the middle of the row two on
            func step(_ at: Int) async {
                let next = bar.placement.frames[at + 2]
                await drag(row: at, to: next.x + next.width / 2 - bar.offset)
            }
            func index(_ id: String) -> Int? { space.rows(in: .today).firstIndex { $0.id == id } }
            if let anchor = tab(at: first()), let at = space.entries(in: .section(.today)).firstIndex(of: .tab(anchor.id)),
                let folder = manager.newFolder(in: .section(.today), at: at)
            {
                let id = "folder-\(folder.id)"
                await settle { bar.subviews.contains { ($0 as? StripCell)?.accessibilityLabel() == folder.name } }
                let was = index(id)
                if let was { await step(was) }
                record("tabbar: a folder chip drags along the strip", was != nil && index(id) == was.map { $0 + 1 } && !folder.isExpanded,
                    "row \(String(describing: was)) → \(String(describing: index(id))) open \(folder.isExpanded)")
                manager.closeFolder(folder)
                await settle { index(id) == nil }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let a = tab(at: first()), let b = tab(at: first() + 1), let made = manager.createSplit([a, b], anchor: a) {
                let id = "group-\(made.id)"
                let label = "\(a.displayTitle), \(b.displayTitle)"
                await settle { bar.subviews.contains { ($0 as? StripCell)?.accessibilityLabel() == label } }
                let was = index(id)
                if let was { await step(was) }
                record("tabbar: a split's chip drags along the strip as one",
                    was != nil && index(id) == was.map { $0 + 1 } && made.tabIDs.count == 2,
                    "row \(String(describing: was)) → \(String(describing: index(id))) panes \(made.tabIDs.count)")
                manager.dissolveSplit(made)
                try? await Task.sleep(for: .milliseconds(250))
            }

            if let inner = tab(at: first()), let outer = tab(at: first() + 1),
                let at = space.entries(in: .section(.today)).firstIndex(of: .tab(inner.id)),
                let folder = manager.newFolder(in: .section(.today), at: at)
            {
                manager.setExpanded(folder, true)
                manager.moveTab(inner, to: .folder(folder.id), at: 0)
                let id = "tab-\(outer.id)"
                func home() -> SidebarContainer? { space.rows(in: .today).first { $0.id == id }?.container }
                // a nudge of 0.4 of a cell stays in its slot and crosses the quarter mark
                func nudge(_ sign: CGFloat) async {
                    guard let row = index(id) else { return }
                    let frame = bar.placement.frames[row]
                    await drag(row: row, to: frame.x + frame.width * (0.5 + 0.4 * sign) - bar.offset)
                }
                await settle { index("tab-\(inner.id)") == index("folder-\(folder.id)").map { $0 + 1 } && bar.cellCount > 0 }
                try? await Task.sleep(for: .milliseconds(250))
                await nudge(-1)
                let filed = home()
                await nudge(1)
                record("tabbar: at an open folder's end a tab drops in it or after it by where it is held",
                    filed == .folder(folder.id) && home() == .section(.today),
                    "in \(String(describing: filed)) then \(String(describing: home()))")
                manager.moveTab(inner, to: .section(.today), at: at)
                manager.closeFolder(folder)
                await settle { index("folder-\(folder.id)") == nil }
                try? await Task.sleep(for: .milliseconds(250))
            }

            let ball = bar.drop?.spaceBall ?? 0...0
            let stripX = bar.convert(NSPoint.zero, to: nil).x
            let toPin = tab(at: first())
            await drag(row: first(), to: bar.convert(NSPoint(x: (ball.upperBound + stripX) / 2, y: 0), from: nil).x)
            let pinned = toPin?.isPinned == true
            record("tabbar: a strip tab dropped between the space ball and the strip is pinned", pinned,
                "ball \(ball) strip \(stripX)")
            if pinned, let toPin { manager.togglePin(toPin) }
            try? await Task.sleep(for: .milliseconds(250))

            let toFavourite = tab(at: first())
            await drag(row: first(), to: bar.convert(NSPoint(x: ball.lowerBound - 8, y: 0), from: nil).x)
            let favourited = toFavourite?.isEssential == true
            record("tabbar: a strip tab dropped left of the space ball becomes a favourite", favourited,
                "ball \(ball)")
            if favourited, let toFavourite { manager.toggleEssential(toFavourite) }
            try? await Task.sleep(for: .milliseconds(250))
        }

        let research = manager.newFolder(named: "Research", at: 0, space: space)!
        for tab in today.prefix(2) { space.moveEntry(.tab(tab.id), to: .folder(research.id), at: research.children.count) }
        let papers = manager.newFolder(named: "Papers", in: .folder(research.id), space: space)!
        for tab in today[2..<4] { space.moveEntry(.tab(tab.id), to: .folder(papers.id), at: papers.children.count) }
        space.normalizeTree()
        manager.setExpanded(papers, false)
        manager.setExpanded(research, false)
        manager.selectedTabID = today[5].id
        func shown() -> [String] {
            let (rows, iconOnly) = StripView.drilled(space.rows(in: .today))
            return rows.map { row in
                switch row.kind {
                case .folder(let folder): iconOnly.contains(row.id) ? "(\(folder.name))" : folder.name
                case .tab(let tab):
                    (tab.url ?? tab.pendingURL ?? tab.lastAttemptedURL)?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "?"
                case .group: "split"
                }
            }
        }
        strip()?.toggle(research, in: .section(.today))
        let open = shown()
        strip()?.toggle(papers, in: .folder(research.id))
        let drilled = shown()
        strip()?.toggle(papers, in: .folder(research.id))
        let back = shown()
        strip()?.toggle(papers, in: .folder(research.id))
        strip()?.toggle(research, in: .section(.today))
        let closed = shown()
        record(
            "tabbar: a folder in a folder drills in, the inner chip goes back up, the outer closes it all",
            open.prefix(4) == ["Research", hosts[3], hosts[4], "Papers"]
                && drilled.prefix(4) == ["(Research)", "Papers", hosts[5], hosts[6]]
                && back == open && closed.first == "Research" && !papers.isExpanded
                && open.dropFirst(4) == drilled.dropFirst(4) && open.dropFirst(4) == closed.dropFirst(1),
            "open \(open) drilled \(drilled) back \(back) closed \(closed)")
        strip()?.toggle(research, in: .section(.today))

        if FileManager.default.fileExists(atPath: tabBarShotHold.path) {
            let holding = tabBarShotHold.deletingLastPathComponent().appending(path: "holding")
            FileManager.default.createFile(atPath: holding.path, contents: nil)
            try? await Task.sleep(for: .seconds(15))
            try? FileManager.default.removeItem(at: holding)
        }

        manager.toggleSidebar()
        await settle { strip() == nil }
        let hid = strip() == nil && manager.isSidebarCollapsed
        manager.toggleSidebar()
        await settle { strip() != nil }
        record(
            "tabbar: ⌘S in Top puts the bars away and brings them back, the sidebar staying a drawer",
            hid && strip() != nil && !manager.isTabBarHidden && manager.isSidebarCollapsed,
            "hid \(hid) back \(strip() != nil)")

        defaults.set(false, forKey: WindowChrome.tabsOnTopKey)
        await settle { strip() == nil }
        record(
            "tabbar: leaving Top takes the strip away and gives the sidebar its own state back",
            strip() == nil && !manager.tabsOnTop && manager.isSidebarCollapsed == wasCollapsed,
            "strip \(strip() != nil) onTop \(manager.tabsOnTop) collapsed \(manager.isSidebarCollapsed)")
    }
}
#endif
