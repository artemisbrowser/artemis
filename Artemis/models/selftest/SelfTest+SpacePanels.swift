// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// every space's panel is built at rest and kept, and only the shown one answers the pointer, drags and VoiceOver
    static func testSpacePanels(manager: TabManager) async {
        await yieldScreen(emit)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> }), let top = NSScreen.screens.first?.frame.maxY
        else { return record("space panels: the window and its sidebar are up", false) }
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed, unlock = OwnerUnlock.check
        let wasRight = UserDefaults.standard.object(forKey: WindowChrome.sidebarOnRightKey)
        manager.isSidebarCollapsed = false
        UserDefaults.standard.set(false, forKey: WindowChrome.sidebarOnRightKey)
        let added = (0..<6).map { Space(name: "SelfTest Panels \($0)", icon: "circle.fill") }
        let late = Space(name: "SelfTest Panels Late", icon: "circle.fill")
        manager.spaces.append(contentsOf: added)
        var tabs: [[BrowserTab]] = []
        for (s, space) in added.enumerated() {
            tabs.append((0..<8).map { t in
                let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
                tab.customName = "Panel \(s) row \(t)"
                return tab
            })
        }
        manager.isCommandBarVisible = false
        becomeKey(window)
        defer {
            OwnerUnlock.check = unlock
            window.appearance = nil
            manager.selection = []
            manager.sidebarDrag = nil
            manager.selectSpace(home)
            manager.spaces.removeAll { space in (added + [late]).contains { $0 === space } }
            manager.undo.removeAllActions()
            manager.isSidebarCollapsed = wasCollapsed
            UserDefaults.standard.set(wasRight, forKey: WindowChrome.sidebarOnRightKey)
        }
        func land(on space: Space) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(1200))
        }
        func built() -> [String] { added.filter { manager.builtPanels.contains($0.id) }.map { String($0.name.suffix(1)) } }
        await land(on: added[0])
        await settle(.seconds(8)) { built().count == added.count }
        guard let strip = SpaceStripProbe(in: content) else { return record("space panels: the strip is up", false) }
        func shown() -> [NSView] { strip.clip.subviews.filter { !$0.isHidden } }
        await settle(.seconds(2)) { shown().count == 1 }
        record(
            "space panels: at rest every space's panel stands built, all but the shown one hidden",
            built().count == added.count && strip.clip.subviews.count >= added.count && shown().count == 1,
            "built \(built()), \(shown().count) of \(strip.clip.subviews.count) views showing")

        // five flicks, each begun before the one before it has settled
        let flick = Array(repeating: Int32((-0.5 * strip.pitch * 1.3 / 8).rounded()), count: 8)
        let run = await Bench.bodies {
            for _ in 1..<added.count {
                await trackpadSwipe(moves: flick, over: host, in: window, every: .milliseconds(8), settle: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(900))
        }
        record(
            "space panels: five quick swipes in a row build no list and run no row",
            run["PanelSlot", default: 0] == 0 && run["TabRow", default: 0] == 0 && manager.currentSpace === added[5],
            "lists \(run["PanelSlot", default: 0])x, rows \(run["TabRow", default: 0])x, landed on \(manager.currentSpace.name)")

        // what the window shares with every panel reaches the shown one alone
        await land(on: added[2])
        let picked = await Bench.bodies {
            manager.selection = [tabs[2][1].id, tabs[2][2].id]
            try? await Task.sleep(for: .milliseconds(300))
            manager.selection = []
            manager.sidebarDrag = PanelDrag(tab: tabs[2][1].id)
            try? await Task.sleep(for: .milliseconds(300))
            manager.sidebarDrag = nil
            try? await Task.sleep(for: .milliseconds(300))
        }
        record(
            "space panels: a selection and a drag run rows in the shown panel only",
            (1...4 * tabs[2].count).contains(picked["TabRow", default: 0]), "rows \(picked["TabRow", default: 0])x for \(tabs[2].count)")

        func ax(_ node: NSObject?, _ key: String) -> Any? {
            node?.responds(to: Selector(key)) == true ? node?.value(forKey: key) : nil
        }
        /// the test's rows VoiceOver finds under `node`, with their frames on screen
        func spoken(_ node: NSObject, depth: Int = 0) -> [String: CGRect] {
            var found: [String: CGRect] = [:]
            if let label = ax(node, "accessibilityLabel") as? String, let hit = label.firstMatch(of: /Panel \d row \d/),
                let frame = (ax(node, "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 120
            {
                found[String(hit.output)] = frame
            }
            guard depth < 60 else { return found }
            for case let child as NSObject in ax(node, "accessibilityChildren") as? [Any] ?? [] {
                found.merge(spoken(child, depth: depth + 1)) { old, _ in old }
            }
            return found
        }
        /// the frontmost view under `point` a drag could be handed to, as AppKit walks them
        func destination(_ view: NSView, _ point: NSPoint) -> NSView? {
            guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
            return view.subviews.reversed().lazy.compactMap { destination($0, point) }.first
                ?? (view.registeredDraggedTypes.isEmpty ? nil : view)
        }
        func point(_ screen: CGPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            post(.mouseMoved, at: screen).map(window.sendEvent)
        }
        func post(_ type: NSEvent.EventType, at screen: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: [.leftMouseDown, .rightMouseDown].contains(type) ? 1 : 0)
        }
        for moving in [false, true] {
            let when = moving ? "just after a switch" : "at rest", space = added[3], name = "Panel 3 row 5", target = tabs[3][5]
            await land(on: space)
            guard let row = spoken(host)[name] else {
                record("space panels: \(when) the shown panel's rows are found", false, "\(spoken(host).keys.sorted())")
                continue
            }
            let middle = CGPoint(x: row.midX, y: row.midY)
            /// leaves for the space beside it and comes back, `read` then runs in the first turn of the slide
            func arrive() async {
                guard moving else { return }
                await land(on: added[2])
                manager.selectSpace(space)
                content.layoutSubtreeIfNeeded()
            }
            manager.selectedTabID = tabs[3][0].id
            await arrive()
            let named = spoken(host).keys.sorted(), others = named.filter { !$0.hasPrefix("Panel 3") }
            record(
                "space panels: \(when) VoiceOver reads the shown panel's rows and no other's",
                others.isEmpty && named.count == tabs[3].count, "\(named.count) rows, others \(others)")

            await arrive()
            let under = window.convertPoint(fromScreen: middle)
            let current = strip.clip.subviews.last, taker = destination(strip.clip, under)
            let hit = strip.clip.superview.flatMap { strip.clip.hitTest($0.convert(under, from: nil)) }
            let front = current.map { panel in
                [taker, hit].allSatisfy { $0?.isDescendant(of: panel) == true } && !panel.isHidden
            } == true
            let rowsLive = tabs[3].allSatisfy { DragBackProbe.rows[.tab($0.id)] != nil }
            record(
                "space panels: \(when) a press and a drag over a row go to the shown panel, which has its own rows for the drop",
                front && rowsLive, "to the front panel \(front), rows \(rowsLive)")

            await arrive()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { post(type, at: middle).map { NSApp.postEvent($0, atStart: false) } }
            await settle(.seconds(1)) { manager.selectedTab(in: space) === target }
            let strangers = [0, 1, 2, 4, 5].filter { tabs[$0][5] === manager.selectedTab(in: added[$0]) }
            record(
                "space panels: \(when) a click picks the row under it in the shown panel",
                manager.selectedTab(in: space) === target && strangers.isEmpty && manager.currentSpace === space,
                "picked \(manager.selectedTab(in: space)?.customName ?? "nothing"), also in \(strangers)")

            await arrive()
            let chosen = post(.rightMouseDown, at: middle).flatMap { event in
                sequence(first: content.hitTest(event.locationInWindow), next: { $0?.superview }).lazy
                    .compactMap { $0?.menu(for: event) }.first { _ in true }
            }
            if let chosen {
                chosen.delegate?.menuNeedsUpdate?(chosen)
                chosen.items.firstIndex { $0.title == "Mute Tab" }.map(chosen.performActionForItem(at:))
            }
            await settle(.seconds(1)) { target.isMuted }
            let muted = manager.allSpaces.flatMap(\.tabs).filter(\.isMuted)
            record(
                "space panels: \(when) a right-click's menu acts on the shown panel's row",
                muted.count == 1 && muted[0] === target,
                "menu \(chosen != nil), muted \(muted.map { $0.customName ?? "a tab of no panel" })")
            muted.forEach { $0.setMuted(false) }

            point(CGPoint(x: window.frame.maxX - 120, y: window.frame.midY))
            await arrive()
            if moving { try? await Task.sleep(for: .milliseconds(400)) }
            for x in stride(from: row.midX - 30, through: row.midX, by: 10) {
                point(CGPoint(x: x, y: row.midY))
                try? await Task.sleep(for: .milliseconds(30))
            }
            await settle(.seconds(1)) { manager.hoveredRow === target }
            record(
                "space panels: \(when) the pointer hovers the shown panel's row", manager.hoveredRow === target,
                "over \(manager.hoveredRow?.customName ?? "nothing")")
            point(CGPoint(x: window.frame.maxX - 120, y: window.frame.midY))
        }

        manager.selectedTabID = tabs[3][0].id
        await land(on: added[3])
        if let row = spoken(host)["Panel 3 row 5"] {
            let area = host.convert(window.convertFromScreen(row), from: nil), away = CGPoint(x: window.frame.maxX - 120, y: window.frame.midY)
            func picture() -> NSBitmapImageRep? {
                let rep = host.bitmapImageRepForCachingDisplay(in: area)
                rep.map { host.cacheDisplay(in: area, to: $0) }
                return rep
            }
            func unlike(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Int {
                guard let a, let b, a.bytesPerPlane == b.bytesPerPlane, let x = a.bitmapData, let y = b.bitmapData else { return .max }
                return (0..<a.bytesPerPlane).count { abs(Int(x[$0]) - Int(y[$0])) > 8 }
            }
            let plain = picture()
            for x in stride(from: row.midX - 30, through: row.midX, by: 10) {
                point(CGPoint(x: x, y: row.midY))
                try? await Task.sleep(for: .milliseconds(30))
            }
            try? await Task.sleep(for: .milliseconds(400))
            let lit = unlike(plain, picture())
            await land(on: added[2])
            let hid = shown().count == 1
            point(away)
            await land(on: added[3])
            let back = unlike(plain, picture())
            record(
                "space panels: a row the pointer lay on as its panel was hidden isn't lit when the panel comes back",
                lit > 0 && hid && back == 0, "lit \(lit) bytes, hidden \(hid), after \(back)")
        }

        /// each panel's place in the strip is its slot, and the strip's own is the page
        func inPlace(_ strip: SpaceStripProbe, _ manager: TabManager) -> Bool {
            let pitch = strip.isMirrored ? -strip.pitch : strip.pitch
            let slots = strip.clip.subviews.compactMap { $0.layer?.sublayerTransform.m41 }.map { ($0 / pitch).rounded(.toNearestOrEven) }
            let order = manager.stripSpaces.indices.filter { manager.builtPanels.contains(manager.stripSpaces[$0].id) }.map(CGFloat.init)
            return slots.sorted() == order && abs(strip.position(set: true) - manager.spacePagePosition) < 0.01
        }
        let still = inPlace(strip, manager)
        window.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(400))
        let dark = inPlace(strip, manager)
        window.appearance = nil
        views(strip.clip).forEach { $0.viewDidChangeBackingProperties() }
        try? await Task.sleep(for: .milliseconds(400))
        let backing = inPlace(strip, manager)
        window.toggleFullScreen(nil)
        await settle(.seconds(5)) { window.styleMask.contains(.fullScreen) }
        try? await Task.sleep(for: .milliseconds(1500))
        let full = inPlace(strip, manager) && window.styleMask.contains(.fullScreen)
        window.toggleFullScreen(nil)
        await settle(.seconds(6)) { !window.styleMask.contains(.fullScreen) }
        try? await Task.sleep(for: .milliseconds(1500))
        record(
            "space panels: every panel keeps its place through dark and light, a new display scale and full screen",
            still && dark && backing && full && inPlace(strip, manager),
            "before \(still), dark \(dark), backing \(backing), full screen \(full), back \(inPlace(strip, manager))")

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// how many pixels where space `s` has its rows stand out from their line's first, as the window shows them
        func drawn(_ s: Int) -> Int {
            let rows = spoken(host).filter { $0.key.hasPrefix("Panel \(s)") }.values.reduce(CGRect.null) { $0.union($1) }
            let area = CGRect(x: rows.minX, y: top - rows.maxY, width: rows.width, height: rows.height)
            guard !rows.isNull, let image = createImage?(area, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            else { return -1 }
            let line = image.width * 4
            var data = [UInt8](repeating: 0, count: line * image.height)
            CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: line,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return stride(from: 0, to: data.count, by: 4).count { i in
                (0..<4).contains { abs(Int(data[i + $0]) - Int(data[i - i % line + $0])) > 60 }
            }
        }
        func turn(right: Bool) async -> Bool {
            UserDefaults.standard.set(right, forKey: WindowChrome.sidebarOnRightKey)
            try? await Task.sleep(for: .seconds(1))
            return (host.frame.maxX >= content.bounds.width) == right && SpaceStripProbe(in: content).map { inPlace($0, manager) } == true
        }
        point(CGPoint(x: window.frame.midX, y: window.frame.midY))
        var stayed = true, turns: [String] = []
        for (s, next) in [(1, 2), (4, 3)] {
            await land(on: added[s])
            let left = drawn(s), out = await turn(right: true), right = drawn(s)
            await land(on: added[next])
            let before = drawn(next), home = await turn(right: false), back = drawn(next)
            stayed = stayed && left > 500 && out && right > left / 2 && before > left / 2 && home && back > before / 2
            turns.append("space \(s) \(left) then \(right) px, in place \(out); space \(next) \(before) then \(back) px, in place \(home)")
        }
        record(
            "space panels: a later space's list stays in view as the sidebar moves to the other side and back", stayed,
            turns.joined(separator: "; "))

        // a swipe whose switch holds the main thread, its fingers then resting past the quarter page
        await land(on: added[2])
        await settle(.seconds(8)) { built().count == added.count }
        withObservationTracking { _ = manager.selectedSpaceID } onChange: { Thread.sleep(forTimeInterval: 0.15) }
        let drag = Array(repeating: Int32((-0.4 * strip.pitch * 1.3 / 16).rounded()), count: 16)
        let hand = Task { await trackpadSwipe(moves: drag, over: host, in: window, hold: .milliseconds(700), settle: .zero) }
        let from = CACurrentMediaTime()
        var looks = 0, bare = 0
        while CACurrentMediaTime() - from < 1.8 {
            let at = strip.position()
            if abs(at - at.rounded()) > 0.02 {
                let places = shown().compactMap { $0.layer?.sublayerTransform.m41 }.map { ($0 / strip.pitch).rounded() }
                looks += 1
                bare += places.contains(at.rounded(.down)) && places.contains(at.rounded(.up)) ? 0 : 1
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        _ = await hand.value
        record(
            "space panels: every list the strip is drawn over shows, as a swipe's switch holds the main thread and after",
            looks > 40 && bare == 0 && manager.currentSpace === added[3],
            "\(bare) of \(looks) looks with one missing, landed on \(manager.currentSpace.name)")

        // the favourites are in every list
        await land(on: added[2])
        await settle(.seconds(8)) { built().count == added.count && shown().count == 1 }
        countHostingLayouts()
        let tally = HostingLayoutTally.shared, favourites = tabs[2].suffix(2)
        /// how often `change` lays out each list the strip is drawn over, and each hidden one
        func layouts(_ change: () -> Void) async -> (seen: [Int], hidden: [Int]) {
            let lists = strip.clip.subviews.enumerated().compactMap { i, slot in
                slot.subviews.first.map { (host: ObjectIdentifier($0), role: "list \(i)", isHidden: slot.isHidden) }
            }
            tally.lock.withLock { lists.forEach { tally.roles[$0.host] = $0.role } }
            _ = tally.take()
            change()
            try? await Task.sleep(for: .milliseconds(600))
            let counts = Dictionary(uniqueKeysWithValues: tally.take().map { ($0.name, $0.count) })
            func of(_ hidden: Bool) -> [Int] { lists.filter { $0.isHidden == hidden }.map { counts[$0.role] ?? 0 } }
            return (of(false), of(true))
        }
        favourites.first.map(manager.toggleEssential)
        try? await Task.sleep(for: .seconds(1))
        for swiping in [false, true] {
            // short of the quarter page, so the space stays
            let pull = Array(repeating: Int32((-0.2 * strip.pitch * 1.3 / 8).rounded()), count: 8)
            let hand = swiping ? Task { await trackpadSwipe(moves: pull, over: host, in: window, hold: .seconds(3), settle: .zero) } : nil
            if swiping { try? await Task.sleep(for: .milliseconds(700)) }
            let moved = await layouts { favourites.last.map(manager.toggleEssential) }
            let marked = await layouts { favourites.first?.setAppBadge(swiping ? nil : .count(3), origin: "") }
            record(
                "space panels: \(swiping ? "in a swipe" : "at rest") a favourite and its badge animate in the lists on screen, and change at once in the hidden ones",
                [moved, marked].allSatisfy {
                    $0.seen.count == (swiping ? 2 : 1) && $0.hidden.count >= added.count - 2
                        && ($0.seen.min() ?? 0) > 4 + 2 * ($0.hidden.max() ?? 0)
                },
                "layouts: favourite \(moved.seen) on screen, \(moved.hidden) hidden; badge \(marked.seen), \(marked.hidden)")
            _ = await hand?.value
            try? await Task.sleep(for: .seconds(1))
        }
        favourites.first.map(manager.toggleEssential)

        // a locked space's list isn't kept, nor built again while it is locked
        await land(on: added[0])
        await settle(.seconds(8)) { built().count == added.count }
        let before = strip.clip.subviews.count
        OwnerUnlock.check = { _ in false }
        added[2].requiresUnlock = true
        await settle(.seconds(1)) { !manager.builtPanels.contains(added[2].id) }
        let dropped = strip.clip.subviews.count == before - 1
        try? await Task.sleep(for: .seconds(2))
        let stays = !manager.builtPanels.contains(added[2].id)
        added[2].requiresUnlock = false
        await settle(.seconds(4)) { manager.builtPanels.contains(added[2].id) }
        let back = manager.builtPanels.contains(added[2].id)
        record(
            "space panels: a space that locks loses its panel until it is unlocked", dropped && stays && back,
            "dropped \(dropped), stayed away \(stays), built again \(back)")
        // the one on screen, and one that locks as it slides out
        await land(on: added[4])
        let read = spoken(host).keys.count { $0.hasPrefix("Panel 4") }
        added[4].requiresUnlock = true
        await settle(.seconds(1)) { spoken(host).isEmpty }
        let cleared = spoken(host).isEmpty
        added[4].requiresUnlock = false
        await settle(.seconds(1)) { spoken(host).count == read }
        manager.selectSpace(added[5])
        added[4].requiresUnlock = true
        await settle(.seconds(4)) { !manager.builtPanels.contains(added[4].id) }
        let left = !manager.builtPanels.contains(added[4].id)
        added[4].requiresUnlock = false
        await settle(.seconds(8)) { built().count == added.count }
        record(
            "space panels: a space that locks on screen shows no row, and one that locks as it slides out loses its panel",
            read == tabs[4].count && cleared && left, "\(read) rows before, cleared \(cleared), dropped \(left)")
        manager.deleteSpace(added[1])
        await settle(.seconds(1)) { !manager.builtPanels.contains(added[1].id) }
        let place = Double(manager.spaces.firstIndex { $0 === added[5] } ?? -1)
        await settle(.seconds(1)) { strip.position() == place && shown().count == 1 }
        record(
            "space panels: a deleted space's panel goes with it, and the shown one stays in view",
            !manager.builtPanels.contains(added[1].id) && strip.clip.subviews.count == before - 1
                && manager.currentSpace === added[5] && strip.position() == place && shown().count == 1,
            "\(strip.clip.subviews.count) panels of \(before), strip at \(strip.position()) for \(place), \(shown().count) showing")

        // a swipe onto a space made a moment before the fingers land
        await land(on: added[5])
        manager.spaces.append(late)
        let lateTab = manager.newTab(url: nil, select: false, in: late, opensBar: false)
        lateTab.customName = "Panel 9 row 0"
        manager.isCommandBarVisible = false
        let swipe = Task { await trackpadSwipe(moves: flick, over: host, in: window, every: .milliseconds(8), hold: .milliseconds(300)) }
        await settle(.seconds(1)) { manager.swipeOrigin != nil && strip.position() > strip.position().rounded(.down) + 0.3 }
        let at = strip.position(), up = shown().count
        let seen = at > place + 0.3 && at < place + 1 && manager.builtPanels.contains(late.id) && up == 2
        _ = await swipe.value
        record(
            "space panels: a swipe onto a space with no panel yet still shows it", seen && manager.currentSpace === late,
            "strip at \(at) from \(place), built \(manager.builtPanels.contains(late.id)), \(up) showing, landed on \(manager.currentSpace.name)")

        // the last window's tabs, kept on a later space until a window opens again
        let kept = TabManager(kind: .main, startingOn: added[3].id)
        kept.spacePagePosition = Double(manager.spaces.firstIndex { $0 === added[3] } ?? 0)
        kept.isSidebarCollapsed = false
        // as a close under a held row leaves it: the gesture never ends
        kept.sidebarDrag = PanelDrag(tab: tabs[3][0].id)
        let held = kept.drag(in: added[3]) != nil
        BrowserWindows.shared.seed = kept
        let opened = await Scripting.openWindow(incognito: false)
        let reopened = opened.flatMap { BrowserWindows.shared.window(of: $0) }
        await settle(.seconds(4)) { reopened?.contentView.flatMap(SpaceStripProbe.init)?.clip.subviews.isEmpty == false }
        try? await Task.sleep(for: .milliseconds(500))
        let its = reopened?.contentView.flatMap(SpaceStripProbe.init)
        record(
            "space panels: a window that opens on a later space shows that space's panel",
            opened === kept && kept.spacePagePosition > 0 && its.map { inPlace($0, kept) } == true,
            "kept \(opened === kept), at \(kept.spacePagePosition), strip at \(its?.position(set: true) ?? -1)")
        record(
            "space panels: a window that opens after the last one closed mid-drag has no drag",
            held && opened === kept && kept.sidebarDrag == nil && kept.drag(in: added[3]) == nil,
            "held before \(held), after \(kept.sidebarDrag != nil)")
        reopened?.close()
    }
}
#endif
