// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

/// each time `read`'s source told its observers, and what it read on the next turn
@MainActor
private final class Notices {
    private(set) var seen: [Double] = []
    private let read: @MainActor () -> Double

    init(_ read: @escaping @MainActor () -> Double) {
        self.read = read
        watch()
    }

    private func watch() {
        withObservationTracking { _ = read() } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.seen.append(self.read())
                    self.watch()
                }
            }
        }
    }
}

/// what a check saw from inside a change
@MainActor
private final class Moment {
    var slides = false
    var fades = false
    var space: Space.ID?
    var strip = 0.0
    var colour = 0.0
    /// where the finger has the strip, and how far the strip is drawn beyond that
    var finger = 0.0
    var lead = 0.0
}

extension SelfTest {
    /// driven trackpad swipes over plain-coloured spaces: the drag tells no view, the settle is under way before the
    /// switch, and the strip ends on the selected space whatever the switch, a deletion or a click did meanwhile.
    /// then presses, whose glide to a built panel is under way before the switch too, and swipes whose strip goes on at
    /// the finger's speed while the switch holds the main thread
    static func testSwipeFollow(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("swipe follow: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        let durationKey = "spaceTransitionDuration", duration = UserDefaults.standard.object(forKey: durationKey)
        var made: [Space] = []
        defer {
            UserDefaults.standard.set(duration, forKey: durationKey)
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        for name in ["Z", "A", "B", "C"] {
            made.append(manager.createSpace(
                name: "Swipe Follow \(name)", icon: "hand.draw", appearance: SpaceAppearance(), profileID: origin.profileID))
            manager.isCommandBarVisible = false
        }
        let (first, a, b, c) = (made[0], made[1], made[2], made[3])
        func slot(_ space: Space) -> Double { Double(manager.spaces.firstIndex { $0 === space } ?? -1) }
        func land(on space: Space) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(900))
        }
        await land(on: b)
        func named(_ name: String) -> [NSView] { views(content).filter { String(describing: type(of: $0)) == name } }
        guard let probe = SpaceStripProbe(in: content), let clip = probe.clip.layer,
            let backdrop = named("BackdropLayersView").first, slot(c) == slot(b) + 1
        else { return record("swipe follow: the pager and its backdrop are up, the spaces side by side", false) }
        let pitch = Double(probe.pitch)

        /// `pages` of finger travel forward, in moves of whole points that add up to it; a page takes 1.3 pitches
        func moves(_ pages: Double, in count: Int) -> [Int32] {
            let ends = (0...count).map { Int32((-pages * pitch * 1.3 * Double($0) / Double(count)).rounded()) }
            return zip(ends.dropFirst(), ends).map { $0 - $1 }
        }
        /// where the strip and its colour are in pages, on screen or as last set
        func strip(set: Bool = false) -> Double { probe.position(set: set) }
        func colour(set: Bool = false) -> Double {
            backdrop.subviews.compactMap(\.layer).reduce(-1) { $0 + Double((set ? $1 : $1.presentation() ?? $1).opacity) }
        }
        func rests(on space: Space) -> Bool {
            manager.currentSpace === space && manager.spacePagePosition == slot(space) && manager.backdropPosition == slot(space)
                && abs(strip() - slot(space)) < 0.01 && abs(colour() - slot(space)) < 0.01
        }
        func place() -> String {
            String(
                format: "%@ selected in slot %.0f, position %.2f, strip %.2f, colour %.2f", manager.currentSpace.name,
                slot(manager.currentSpace), manager.spacePagePosition, strip(), colour())
        }
        func ask(_ read: @escaping @MainActor () -> Void, _ act: @escaping @MainActor () -> Void) {
            withObservationTracking(read) { MainActor.assumeIsolated(act) }
        }
        func swipe(_ moves: [Int32], every gap: Int = 12, hold: Int = 0, onTime: Bool = false) -> Task<CFTimeInterval, Never> {
            Task {
                await trackpadSwipe(
                    moves: moves, over: host, in: window, every: .milliseconds(gap), hold: .milliseconds(hold), settle: .zero,
                    onTime: onTime)
            }
        }
        let rest = Duration.milliseconds(700)
        /// each space's share of the window's colour on screen, less what lies over it. a jump changes the depths, not
        /// the views' order
        func shares() -> [Double] {
            let layers = backdrop.subviews.compactMap { $0.layer.map { $0.presentation() ?? $0 } }
            return layers.map { layer in
                layers.reduce(Double(layer.opacity)) { $1.zPosition > layer.zPosition ? $0 * (1 - Double($1.opacity)) : $0 }
            }
        }
        /// the furthest one of `places` jumps between two looks, beyond `speed` pages a second, until `over` says so
        func jumped(_ places: () -> [Double], past speed: Double, until over: () -> Bool) async -> Double {
            var last = (at: CACurrentMediaTime(), places: places()), most = 0.0
            while !over() {
                try? await Task.sleep(for: .milliseconds(4))
                let now = (at: CACurrentMediaTime(), places: places())
                // up to the end of the look, which a busy Mac holds up between the clock and the places
                let free = speed * (CACurrentMediaTime() - last.at)
                most = zip(now.places, last.places).reduce(most) { max($0, abs($1.0 - $1.1) - free) }
                last = now
            }
            return most
        }

        // a slow drag of six tenths of a page
        let told = Notices { manager.spacePagePosition + manager.backdropPosition }, tints = Notices { manager.tintPosition }
        let drag = swipe(moves(0.6, in: 30), hold: 100)
        await settle(.seconds(1)) { manager.swipeOrigin != nil }
        var samples = 0, apart = 0.0, heard = 0
        while manager.swipeOrigin != nil, samples < 1000 {
            samples += 1
            apart = max(apart, abs(strip(set: true) - manager.stripPosition), abs(colour(set: true) - manager.colourPosition))
            heard = told.seen.count
            try? await Task.sleep(for: .milliseconds(4))
        }
        _ = await drag.value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a slow drag moves the strip and its colour and tells no view until the lift; the tint steps each quarter page",
            samples > 20 && apart < 0.01 && heard == 0 && told.seen.last == 2 * slot(c)
                && tints.seen == [slot(b) + 0.25, slot(b) + 0.5, slot(c)] && rests(on: c),
            String(format: "%ld samples, %.3f pages apart, %ld notices while dragged; tints ", samples, apart, heard)
                + "\(tints.seen); \(place())")

        // a flick switches as it lets go
        await land(on: b)
        let lift = Moment()
        ask({ _ = manager.selectedSpaceID }) {
            lift.slides = clip.animationKeys()?.contains { $0.hasPrefix("slide") } == true
            lift.fades = backdrop.subviews.contains { $0.layer?.animation(forKey: "fade") != nil }
        }
        let flick = swipe(moves(0.15, in: 5))
        await settle(.seconds(1)) { manager.currentSpace === c }
        var between = 0, bare = 0
        let switched = CACurrentMediaTime()
        while CACurrentMediaTime() - switched < 0.3 {
            // the edge fade is at its full strength from 12 pt off a page
            if abs(strip() - strip().rounded()) * pitch > 12 {
                between += 1
                if clip.mask == nil { bare += 1 }
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        _ = await flick.value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a flick's strip and colour are on their way before the switch it makes",
            lift.slides && lift.fades && rests(on: c), "strip \(lift.slides), colour \(lift.fades); \(place())")
        record(
            "swipe follow: a flick's strip keeps its faded edges until it is on its page",
            between > 3 && bare == 0 && clip.mask == nil, "\(bare) of \(between) samples between pages had none")

        /// what is under way at the moment the next swipe is over, before any view hears of it
        func ending() -> Moment {
            let end = Moment()
            ask({ _ = manager.swipeOrigin }) {
                ask({ _ = manager.swipeOrigin }) {
                    end.slides = clip.animationKeys()?.contains { $0.hasPrefix("slide") } == true
                    end.fades = backdrop.subviews.contains { $0.layer?.animation(forKey: "fade") != nil }
                    end.space = manager.selectedSpaceID
                }
            }
            return end
        }

        // all in one turn, so that the lift comes with the views of the quarter page's switch still to update
        await land(on: b)
        let bunched = ending()
        _ = await swipe(moves(0.5, in: 4), every: 0).value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a lift that comes in the same turn as the quarter page's switch keeps its settle going",
            bunched.slides && bunched.fades && bunched.space == c.id && rests(on: c),
            "strip \(bunched.slides), colour \(bunched.fades); \(place())")

        // the switch the lift makes is itself overtaken by another
        await land(on: b)
        let overtaken = Moment()
        manager.selection = [UUID()]
        ask({ _ = manager.selection }) {
            // heard a second time from inside the switch it makes
            guard overtaken.space == nil else { return }
            overtaken.space = manager.selectedSpaceID
            manager.selectSpace(a, animatePosition: false)
        }
        _ = await swipe(moves(0.15, in: 5)).value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a lift whose switch ends on another space lands the strip on that one",
            overtaken.space == c.id && rests(on: a), "overtaken on the way to C \(overtaken.space == c.id); \(place())")

        // a click's glide, slowed so that the swipe begins well inside it
        await land(on: a)
        UserDefaults.standard.set(0.6, forKey: durationKey)
        manager.selectSpace(b)
        try? await Task.sleep(for: .milliseconds(120))
        let begun = strip(), nudge = swipe(moves(0.1, in: 12)), watched = CACurrentMediaTime()
        // the glide's remainder runs out at up to 9 pages a second
        let jump = await jumped({ [strip()] }, past: 10) { CACurrentMediaTime() - watched > 0.6 }
        _ = await nudge.value
        UserDefaults.standard.set(duration, forKey: durationKey)
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a swipe that begins during a click's glide starts where the strip is, and the click's space stays",
            begun < slot(b) - 0.3 && jump < 0.1 && rests(on: b),
            String(format: "began %.2f pages short, jumped %.2f; ", slot(b) - begun, jump) + place())

        // the slots move down by one while a flick settles, and a small drag catches it
        await land(on: a)
        let quick = swipe(moves(0.15, in: 5))
        await settle(.seconds(1)) { manager.currentSpace === b }
        let lifted = CACurrentMediaTime()
        made.removeFirst()
        manager.deleteSpace(first)
        _ = await quick.value
        let caught = swipe(moves(0.05, in: 6))
        await settle(.seconds(1)) { manager.swipeOrigin != nil }
        let after = (CACurrentMediaTime() - lifted) * 1000
        _ = await caught.value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a swipe that catches a settle after a space went stays on the selected space",
            rests(on: b), String(format: "caught %.0f ms after the switch; ", after) + place())

        // the next swipe begins while a flick's colour, which takes longer than its strip, is still on its way
        var behind = 0.0, step = 0.0, catches = 0
        while behind < 0.1, catches < 6 {
            catches += 1
            await land(on: a)
            _ = await swipe(moves(0.15, in: 5)).value
            try? await Task.sleep(for: .milliseconds(60))
            ask({ _ = manager.swipeOrigin }) {
                let seen = colour(), then = CACurrentMediaTime()
                behind = strip() - seen
                DispatchQueue.main.async {
                    CATransaction.flush()
                    // it goes on at up to 8 pages a second
                    step = abs(colour() - seen) - 8 * (CACurrentMediaTime() - then)
                }
            }
            _ = await swipe(moves(0.05, in: 6)).value
            try? await Task.sleep(for: rest)
        }
        record(
            "swipe follow: a swipe that catches a settle has the colour go on from where it is drawn",
            behind >= 0.1 && step < 0.05 && rests(on: b),
            String(format: "%.2f behind the strip on try %ld, jumped %.2f; ", behind, catches, step) + place())

        // a second quick swipe catches the settle onto the first space and pulls the Library in
        let edge = manager.spaces[0], edgeLook = edge.appearance
        defer {
            manager.isLibraryOpen = false
            edge.appearance = edgeLook
        }
        edge.appearance = SpaceAppearance()
        var letGo = 0.0, tries = 0
        // the pull has to catch the strip a third of a page away, which a busy main thread can miss
        while letGo <= 0.05, tries < 6 {
            tries += 1
            letGo = 0
            manager.isLibraryOpen = false
            await land(on: manager.spaces[1])
            _ = await swipe(moves(-0.15, in: 5)).value
            let pull = swipe(moves(-0.3, in: 6), hold: 60)
            var polls = 0
            while !manager.isLibraryOpen, polls < 250 {
                polls += 1
                // the flick's lift selects the first space, so this is the pull
                if manager.swipeOrigin != nil, manager.currentSpace === edge { letGo = manager.spacePagePosition }
                try? await Task.sleep(for: .milliseconds(4))
            }
            _ = await pull.value
            try? await Task.sleep(for: rest)
        }
        record(
            "swipe follow: a swipe that catches the settle onto the first space and opens the Library leaves the strip on that space",
            manager.isLibraryOpen && letGo > 0.05 && rests(on: edge),
            String(format: "Library open %@, let go at %.2f on try %ld; ", String(manager.isLibraryOpen), letGo, tries) + place())
        manager.isLibraryOpen = false

        // the Library's key pressed under resting fingers that caught a flick from C to B and took it on towards A
        var under = 0.0, attempts = 0
        func tookOver() -> Bool { under > slot(a) + 0.1 && under < slot(b) - 0.25 }
        while !tookOver(), attempts < 6 {
            attempts += 1
            manager.isLibraryOpen = false
            await land(on: c)
            _ = await swipe(moves(-0.15, in: 5)).value
            let held = swipe(moves(-1, in: 12), hold: 350)
            await settle(.seconds(1)) { manager.currentSpace === a }
            // the last move is in, the lift is not
            try? await Task.sleep(for: .milliseconds(150))
            under = strip(set: true)
            manager.isLibraryOpen = true
            _ = await held.value
            try? await Task.sleep(for: rest)
        }
        record(
            "swipe follow: the Library opened by key during a swipe has the strip on the selected space once the fingers lift",
            manager.isLibraryOpen && tookOver() && rests(on: a),
            String(format: "Library open %@, strip at %.2f as it opened on try %ld; ", String(manager.isLibraryOpen), under, attempts)
                + place())
        manager.isLibraryOpen = false
        try? await Task.sleep(for: rest)
        let before = manager.spaces[Int(slot(a)) - 1]
        _ = await swipe(moves(-0.15, in: 5)).value
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: the swipe after the Library opened during one moves on by a page",
            tookOver() && rests(on: before), "wanted \(before.name); \(place())")

        /// slides under way in the strip
        func running() -> Int { clip.animationKeys()?.count { $0.hasPrefix("slide") } ?? 0 }
        /// what a press on `space` has under way before its switch, the main thread held as a busy switch holds it
        func press(_ space: Space) -> Moment {
            let before = Moment(), resting = running()
            ask({ _ = manager.selectedSpaceID }) {
                Thread.sleep(forTimeInterval: 0.15)
                // a jump set off mid-slide ends the slides under way, so fewer counts too
                before.slides = running() != resting
                before.fades = backdrop.subviews.contains { $0.layer?.animation(forKey: "fade") != nil }
                (before.strip, before.colour) = (strip(), colour())
            }
            manager.selectSpace(space)
            return before
        }
        /// the most slides under way at once until the strip rests
        func most() async -> Int {
            var most = 0
            let end = CACurrentMediaTime() + UserDefaults.standard.double(forKey: durationKey) + 0.2
            while CACurrentMediaTime() < end {
                most = max(most, running())
                try? await Task.sleep(for: .milliseconds(4))
            }
            return most
        }

        // slow enough that a late start or a second slide is seen whatever else the Mac does
        UserDefaults.standard.set(0.5, forKey: durationKey)
        await land(on: b)
        let next = press(c), slides = await most()
        let moving = slot(b) + 0.02..<slot(c) - 0.1
        record(
            "click first: a press on the space next door has the strip and its colour moving before the switch, in one slide",
            moving.contains(next.strip) && moving.contains(next.colour) && slides == 1 && rests(on: c),
            String(format: "strip %.2f, colour %.2f before it, %ld slides; ", next.strip, next.colour, slides) + place())

        // a view may update from inside the switch's own writes
        await land(on: b)
        let asked = Moment()
        ask({ _ = manager.spacePagePosition }) { asked.strip = manager.stripPosition }
        ask({ _ = manager.backdropPosition }) { asked.colour = manager.colourPosition }
        manager.selectSpace(c)
        try? await Task.sleep(for: rest)
        record(
            "click first: a view that updates as the switch announces its positions reads where the layers went",
            asked.strip == slot(c) && asked.colour == slot(c) && rests(on: c),
            String(format: "strip %.2f, colour %.2f; ", asked.strip, asked.colour) + place())

        // C was settled before A, so its panel is still built. two presses in one turn: the second finds the first's
        // views still to update
        await land(on: c)
        await land(on: a)
        // the first slide outlasts both switches on a loaded Mac
        UserDefaults.standard.set(1.2, forKey: durationKey)
        manager.selectSpace(b)
        let underWay = running(), second = press(c), both = await most()
        UserDefaults.standard.set(0.5, forKey: durationKey)
        record(
            "click first: a second press in the same turn sets off too, and neither slide starts over",
            underWay == 1 && second.slides && both == 2 && rests(on: c),
            "\(underWay) under way, set off \(second.slides), \(both) slides; \(place())")

        // two slots away, both ways along the strip: one slot of slide, with the space it leaves beside the target
        for (from, to) in [(a, c), (c, a)] {
            await land(on: from)
            await settle(.seconds(3)) { manager.builtPanels.contains(to.id) }
            let beside = slot(b), asked = Moment()
            ask({ _ = manager.spacePagePosition }) { asked.strip = manager.stripPosition }
            let jump = press(to), slides = await most()
            let gone = [jump.strip, jump.colour].map { ($0 - beside) * (slot(to) - beside) }
            record(
                "click first: a press two slots \(to === c ? "on" : "back") slides one slot, moving before the switch",
                gone.allSatisfy((0.02..<0.9).contains) && slides == 1 && asked.strip == beside && rests(on: to)
                    && manager.glideOrigin == nil && manager.stripSpaces.map(\.id) == manager.spaces.map(\.id),
                String(
                    format: "strip %.2f, colour %.2f of the way before it, %ld slides, a view reads %.2f; ", gone[0], gone[1],
                    slides, asked.strip) + place())
        }

        // a jump during another slide would take the panels on screen out from under it
        await land(on: c)
        await land(on: a)
        manager.selectSpace(b)
        try? await Task.sleep(for: .milliseconds(200))
        manager.selectSpace(a)
        let over = press(c).slides
        try? await Task.sleep(for: rest)
        let caughtUp = rests(on: c)
        // no empty slot slides in: a locked space's panel is dropped while another is shown
        await land(on: b)
        c.requiresUnlock = true
        await settle(.seconds(3)) { !manager.builtPanels.contains(c.id) }
        let unbuilt = !manager.builtPanels.contains(c.id), early = press(c).slides
        try? await Task.sleep(for: rest)
        let gotThere = rests(on: c)
        c.requiresUnlock = false
        record(
            "click first: a jump during another slide, or a press on a panel not built, starts with its switch",
            !over && caughtUp && unbuilt && !early && gotThere,
            "mid-slide set off \(over), landed \(caughtUp); unbuilt \(unbuilt), set off \(early), landed \(gotThere); \(place())")

        // the switch ends on another space, or back on the one it left
        for (from, end) in [(b, a), (b, b), (a, b), (a, a)] {
            await land(on: from)
            await settle(.seconds(3)) { manager.builtPanels.contains(c.id) }
            manager.selection = [UUID()]
            ask({ _ = manager.selection }) { manager.selectSpace(end, animatePosition: false) }
            let left = press(c).slides
            try? await Task.sleep(for: rest)
            record(
                "click first: a press \(from === b ? "next door" : "two slots on") whose switch ends on "
                    + "\(end === from ? "the space it left" : "another space") lands the strip there",
                left && rests(on: end) && manager.glideOrigin == nil, "set off \(left); \(place())")
        }

        // refused: the space is gone
        await land(on: b)
        manager.selectSpace(first)
        let refused = running() == 0 && rests(on: b)
        // locked, which still switches
        c.requiresUnlock = true
        let locked = press(c).slides
        try? await Task.sleep(for: rest)
        let shut = SpaceLock.shared.isLocked(c) && rests(on: c)
        c.requiresUnlock = false
        // deleted under the slide
        let doomed = manager.createSpace(
            name: "Swipe Follow D", icon: "hand.draw", appearance: SpaceAppearance(), profileID: origin.profileID)
        manager.isCommandBarVisible = false
        await land(on: c)
        let leaving = press(doomed).slides
        manager.deleteSpace(doomed)
        try? await Task.sleep(for: rest)
        record(
            "click first: a deleted space's press moves nothing, a locked one's lands, one deleted under the slide lands beside",
            refused && locked && shut && leaving && manager.currentSpace !== doomed && rests(on: manager.currentSpace),
            "refused \(refused); locked set off \(locked), landed \(shut); deleted set off \(leaving); \(place())")

        // SwiftUI blends a glass space's frost, so its colour waits for the switch
        let look = c.appearance
        c.appearance = SpaceAppearance(fill: .glass)
        await land(on: b)
        let frosted = press(c)
        try? await Task.sleep(for: rest)
        record(
            "click first: a glass space's strip sets off first and its colour comes with the switch",
            frosted.slides && !frosted.fades && manager.currentSpace === c && manager.backdropPosition == slot(c)
                && abs(strip() - slot(c)) < 0.01, "strip \(frosted.slides), colour \(frosted.fades); \(place())")
        await land(on: a)
        let plain = press(b)
        try? await Task.sleep(for: rest)
        record(
            "click first: between two plain spaces the colour sets off first with a glass one next door too",
            plain.slides && plain.fades && manager.currentSpace === b && manager.backdropPosition == slot(b)
                && abs(strip() - slot(b)) < 0.01, "strip \(plain.slides), colour \(plain.fades); \(place())")
        c.appearance = look

        // glass picked for the space that is shown
        await land(on: b)
        await land(on: c)
        func beneath() -> Float? {
            backdrop.subviews.compactMap(\.layer).filter { $0.zPosition < slot(c) }.map(\.opacity).max()
        }
        let covered = beneath()
        c.appearance = SpaceAppearance(fill: .glass)
        try? await Task.sleep(for: rest)
        let cleared = beneath()
        record(
            "backdrop: the shown space turned to glass has no colour of the spaces before it left beneath",
            covered == 1 && cleared == 0 && manager.currentSpace === c,
            "opacity beneath \(covered ?? -1), as glass \(cleared ?? -1)")
        c.appearance = look

        // on from a jump of two slots before its glide is over
        await land(on: c)
        manager.selectSpace(a)
        try? await Task.sleep(for: .milliseconds(30))
        manager.selectSpace(before)
        let inOrder = manager.stripSpaces.map(\.id) == manager.spaces.map(\.id)
        try? await Task.sleep(for: rest)
        record(
            "space switch: a press next door during a jump's glide has every space back in its own slot",
            inOrder && rests(on: before), "in order \(inOrder); \(place())")

        // a swipe on from a jump of two slots before its glide is over: past the quarter page either way, then a flick
        var wrong: [String] = []
        for (pages, end) in [(-0.3, before), (0.3, b), (0.15, b)] {
            await land(on: c)
            UserDefaults.standard.set(1.2, forKey: durationKey)
            manager.selectSpace(a)
            UserDefaults.standard.set(0.5, forKey: durationKey)
            let pressed = CACurrentMediaTime()
            var went: Space.ID?
            ask({ _ = manager.selectedSpaceID }) { DispatchQueue.main.async { went = manager.selectedSpaceID } }
            // the press puts the row in its jump's order, which counts as a jump of the colour here
            try? await Task.sleep(for: .milliseconds(20))
            let onward = swipe(moves(pages, in: 5))
            let step = await jumped({ shares() }, past: 10) { CACurrentMediaTime() - pressed > 1.4 }
            let inTime = await onward.value - pressed < 1
            if !inTime || went != end.id || step > 0.1 || !rests(on: end) {
                wrong.append(
                    "\(pages) pages, in time \(inTime), went there first \(went == end.id), colour jumped \(step): \(place())")
            }
        }
        record(
            "swipe follow: a swipe on from a jump goes to the space next door and stays there, its colour without a jump", wrong.isEmpty,
            wrong.joined(separator: "; "))

        // a small drag before a settle's time is up, once a space was picked: after the lift, there and back, or just before it
        for (picking, isUnder, picks, gaps) in [
            ("that cut a flick's settle short stays on the pressed space", false, [a], [30, 80]),
            ("away from a flick's space and one back stays there", false, [a, c], [10, 40]),
            ("next door from a flick's space and one back stays there", false, [b, c], [10, 40]),
            ("just before the fingers lift stays on the pressed space", true, [c], [10, 30]),
        ] {
            var strayed: [String] = []
            for (pages, gap) in gaps.flatMap({ [(-0.05, $0), (0.05, $0)] }) {
                var since = 1.0, isReady = false, tries = 0
                while !isReady || since >= Motion.carouselSnap.duration, tries < 6 {
                    tries += 1
                    await land(on: b)
                    let first = swipe(moves(isUnder ? 0.1 : 0.15, in: 5), hold: isUnder ? 100 : 0)
                    if isUnder {
                        try? await Task.sleep(for: .milliseconds(160))
                        isReady = manager.swipeOrigin != nil && manager.currentSpace === b
                        manager.selectSpace(c)
                    }
                    _ = await first.value
                    let lifted = CACurrentMediaTime()
                    if !isUnder {
                        for (turn, space) in picks.enumerated() {
                            // `swipe` ends with the lift posted, not yet handled
                            try? await Task.sleep(for: .milliseconds(40))
                            if turn == 0 { isReady = manager.currentSpace === c }
                            manager.selectSpace(space)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(gap))
                    ask({ _ = manager.swipeOrigin }) { since = CACurrentMediaTime() - lifted }
                    _ = await swipe(moves(pages, in: 6)).value
                    try? await Task.sleep(for: rest)
                }
                if !isReady || since >= Motion.carouselSnap.duration || !rests(on: picks[picks.count - 1]) {
                    strayed.append(
                        String(format: "%.2f pages %.0f ms after the lift, ready %@: ", pages, since * 1000, "\(isReady)") + place())
                }
            }
            record("swipe follow: a small drag after a press \(picking)", strayed.isEmpty, strayed.joined(separator: "; "))
        }

        // the space a flick landed on goes while it settles, with no glide, and the next one takes its slot
        var displaced: [String] = []
        for (pages, gap) in [(-0.05, 30), (0.05, 30), (-0.05, 80), (0.05, 80)] {
            var since = 1.0, flicked = false, tries = 0
            while !flicked || since >= Motion.carouselSnap.duration, tries < 6 {
                tries += 1
                let extra = ["D", "E"].map {
                    manager.createSpace(
                        name: "Swipe Follow \($0)", icon: "hand.draw", appearance: SpaceAppearance(), profileID: origin.profileID)
                }
                await land(on: c)
                _ = await swipe(moves(0.15, in: 5)).value
                let lifted = CACurrentMediaTime()
                try? await Task.sleep(for: .milliseconds(20))
                flicked = manager.currentSpace === extra[0]
                manager.deleteSpace(extra[0])
                try? await Task.sleep(for: .milliseconds(gap))
                ask({ _ = manager.swipeOrigin }) { since = CACurrentMediaTime() - lifted }
                _ = await swipe(moves(pages, in: 6)).value
                try? await Task.sleep(for: rest)
                if !rests(on: extra[1]) { displaced.append(String(format: "%.2f pages %.0f ms after the lift: ", pages, since * 1000) + place()) }
                manager.deleteSpace(extra[1])
            }
            if !flicked || since >= Motion.carouselSnap.duration { displaced.append("no swipe in time after a flick in \(tries) tries") }
        }
        record(
            "swipe follow: a small drag after a flick's space was deleted stays on the one in its place", displaced.isEmpty,
            displaced.joined(separator: "; "))

        // on from a press to a panel it had no need of, which a space at rest has built only 300 ms after its switch
        var builtAfter = 1.0, starts = 0
        while builtAfter >= 0.3, starts < 6 {
            starts += 1
            await land(on: b)
            await land(on: a)
            let pressed = CACurrentMediaTime()
            manager.selectSpace(b)
            try? await Task.sleep(for: .milliseconds(40))
            let onward = swipe(moves(0.2, in: 10), hold: 100)
            await settle(.seconds(1)) { manager.builtPanels.contains(c.id) }
            builtAfter = CACurrentMediaTime() - pressed
            _ = await onward.value
            try? await Task.sleep(for: rest)
        }
        record(
            "swipe follow: a swipe on from a press has the panel next door from its start", builtAfter < 0.3 && rests(on: b),
            String(format: "%.0f ms after the press on try %ld; ", builtAfter * 1000, starts) + place())

        // a space picked under the fingers, as they begin or once they have switched
        var lost: [String] = []
        for (path, isPastMark, end) in [
            (moves(0.3, in: 10) + moves(0.05, in: 5), true, before), (moves(0.3, in: 10) + moves(-0.2, in: 5), true, b),
            (moves(0.15, in: 5), false, before), (moves(0.3, in: 10), false, c),
        ] {
            await land(on: b)
            var isHeld = false
            ask({ _ = isPastMark ? manager.selectedSpaceID : manager.swipeOrigin }) {
                DispatchQueue.main.async {
                    isHeld = manager.swipeOrigin != nil
                    manager.selectSpace(before)
                }
            }
            _ = await swipe(path).value
            try? await Task.sleep(for: rest)
            if !isHeld || !rests(on: end) { lost.append("held \(isHeld), wanted \(end.name): \(place())") }
        }
        record(
            "swipe follow: a space picked under the fingers stays once they lift, unless they cross a quarter page after it",
            lost.isEmpty, lost.joined(separator: "; "))

        // Switching speed at its lowest: nothing moves before the page
        await land(on: b)
        UserDefaults.standard.set(0.0, forKey: durationKey)
        var ahead = 0.0
        ask({ _ = manager.selectedSpaceID }) { ahead = max(strip(set: true), colour(set: true)) - slot(b) }
        manager.selectSpace(c)
        CATransaction.flush()
        let longest = clip.animationKeys()?.compactMap { clip.animation(forKey: $0)?.duration }.max()
        try? await Task.sleep(for: rest)
        record(
            "space switch: at a speed of 0 ms the strip is there within a frame, with the page",
            longest ?? 0 < 0.008 && abs(ahead) < 0.01 && rests(on: c),
            "longest \(longest ?? -1) s, \(ahead) pages before the page; \(place())")
        UserDefaults.standard.set(0.5, forKey: durationKey)

        /// what is drawn at the next quarter page's switch, the main thread held as a busy switch holds it, then at
        /// the one after for `next`
        func quarter(_ kept: Moment? = nil, next: Moment? = nil, held: Double = 0.15) -> Moment {
            let at = kept ?? Moment()
            ask({ _ = manager.selectedSpaceID }) {
                if let next { _ = quarter(next, held: held) }
                Thread.sleep(forTimeInterval: held)
                (at.space, at.finger) = (manager.selectedSpaceID, manager.spacePagePosition)
                (at.strip, at.colour, at.lead) = (strip(), colour(), strip() - at.finger)
            }
            return at
        }
        /// a swipe whose fingers rest at its end: the strip's furthest jump, how far it and its colour are from the
        /// finger a third of a second into the rest, and whether it still eased at the last move
        func rested(_ moves: [Int32], every gap: Int = 12, past at: Moment) async -> (jump: Double, off: Double, eased: Bool) {
            let drag = swipe(moves, every: gap, hold: 900, onTime: true)
            let begun = CACurrentMediaTime()
            var finger = manager.spacePagePosition, since = begun, eased = false
            let jump = await jumped({ [strip()] }, past: 6) {
                if finger != manager.spacePagePosition || at.space == nil {
                    (finger, since) = (manager.spacePagePosition, CACurrentMediaTime())
                    eased = clip.animation(forKey: "carry") != nil
                }
                return CACurrentMediaTime() - since > 0.35 || CACurrentMediaTime() - begun > 4
            }
            let off = manager.swipeOrigin == nil ? 1 : max(abs(strip() - finger), abs(colour() - finger))
            _ = await drag.value
            try? await Task.sleep(for: rest)
            return (jump, off, eased)
        }

        // 1.7 pages a second, which is a tenth of a page in the slide's time, then slower for longer than an ease lasts
        await land(on: b)
        let on = quarter(), going = await rested(moves(0.5, in: 25) + moves(0.4, in: 60), past: on)
        record(
            "swipe ahead: the strip and its colour go on at the finger's speed while the quarter page's switch holds the main thread",
            on.lead > 0.05 && on.lead < 0.15 && abs(on.colour - on.strip) < 0.02 && going.jump < 0.05 && going.off < 0.01
                && !going.eased && rests(on: c),
            String(
                format: "finger %.2f, strip %.2f, colour %.2f; jumped %.2f, then %.3f off the finger, still easing %@; ",
                on.finger, on.strip, on.colour, going.jump, going.off, String(going.eased)) + place())

        await land(on: b)
        let stop = quarter(), stopped = await rested(moves(0.26, in: 13), past: stop)
        record(
            "swipe ahead: a finger that stops at the quarter page has the strip ease back to it",
            stop.lead > 0.05 && stopped.jump < 0.05 && stopped.off < 0.01 && rests(on: c),
            String(format: "%.2f ahead, jumped %.2f, then %.3f off the finger; ", stop.lead, stopped.jump, stopped.off) + place())

        await land(on: b)
        let back = Moment(), out = quarter(next: back)
        let turned = await rested(moves(0.4, in: 20) + moves(-0.3, in: 15), past: back)
        record(
            "swipe ahead: a finger that turns back over the quarter page takes the strip with it, ahead both ways",
            out.lead > 0.05 && back.lead < -0.05 && turned.jump < 0.05 && turned.off < 0.01 && rests(on: b),
            String(
                format: "%.2f ahead, then %.2f; jumped %.2f, then %.3f off the finger; ", out.lead, back.lead, turned.jump,
                turned.off) + place())

        // back over the mark within the time a move's speed is taken over
        await land(on: b)
        let undone = Moment(), done = quarter(next: undone)
        let brisk = await rested(moves(0.28, in: 7) + moves(-0.2, in: 5), past: undone)
        record(
            "swipe ahead: a finger that turns back at once doesn't send the strip the way it came",
            done.lead > 0.05 && undone.space != nil && abs(undone.lead) < 0.05 && brisk.jump < 0.05 && brisk.off < 0.01
                && rests(on: b),
            String(
                format: "%.2f ahead, then %.2f; jumped %.2f, then %.3f off the finger; ", done.lead, undone.lead, brisk.jump,
                brisk.off) + place())

        // from the last space, back over the mark, then past where it began in one move, read once its ease is over
        await land(on: c)
        let end = Moment()
        _ = quarter(next: end, held: 0.25)
        _ = await rested(moves(-0.3, in: 10) + moves(0.6, in: 1), past: end)
        record(
            "swipe ahead: a finger past the last space has the strip give there and go no further",
            slot(c) == Double(manager.spaces.count - 1) && end.finger > slot(c) && abs(end.lead) < 0.01
                && rests(on: c),
            String(format: "finger %.2f, strip %.2f, colour %.2f; ", end.finger, end.strip, end.colour) + place())

        // fifty pages a second, then a quarter of one
        await land(on: b)
        let fast = quarter(), whipped = await rested(moves(0.3, in: 3), every: 2, past: fast)
        let within = rests(on: c)
        await land(on: b)
        let slow = quarter(), crept = await rested(moves(0.26, in: 26), every: 40, past: slow)
        record(
            "swipe ahead: a fast finger's strip stops on the space next door, a slow one's hardly leaves it",
            abs(fast.strip - slot(c)) < 0.01 && whipped.off < 0.01 && within && abs(slow.lead) < 0.03 && crept.off < 0.01
                && rests(on: c),
            String(format: "fast %.2f of slot %.0f, slow %.3f ahead; ", fast.strip, slot(c), slow.lead) + place())

        // the lift is the next event the switch lets in
        var lifts = 0, slidesAtLift = 0, fell = 0.0
        while slidesAtLift < 2, lifts < 6 {
            lifts += 1
            await land(on: b)
            let crossed = quarter(held: 0.01)
            ask({ _ = manager.swipeOrigin }) { ask({ _ = manager.swipeOrigin }) { slidesAtLift = running() } }
            let release = swipe(moves(0.26, in: 13))
            await settle(.seconds(1)) { crossed.space != nil }
            var highest = 0.0
            let from = CACurrentMediaTime()
            fell = 0
            while CACurrentMediaTime() - from < 0.6 {
                let now = strip()
                highest = max(highest, min(now, slot(c)))
                fell = max(fell, highest - now)
                try? await Task.sleep(for: .milliseconds(4))
            }
            _ = await release.value
        }
        record(
            "swipe ahead: a lift during the slide goes on to the space from where the strip is",
            slidesAtLift >= 2 && fell < 0.02 && rests(on: c),
            String(format: "%ld slides at the lift on try %ld, fell back %.3f; ", slidesAtLift, lifts, fell) + place())

        // on the turn after the switch, with the fingers down and the strip still ahead of them
        for library in [false, true] {
            await land(on: library ? c : b)
            var lead = 0.0
            ask({ _ = manager.selectedSpaceID }) {
                DispatchQueue.main.async {
                    lead = abs(strip(set: true) - manager.spacePagePosition)
                    if library { manager.isLibraryOpen = true } else { manager.selectSpace(a) }
                }
            }
            _ = await swipe(moves(library ? -0.26 : 0.26, in: 13), hold: 400).value
            try? await Task.sleep(for: rest)
            record(
                "swipe ahead: \(library ? "the Library opened by key" : "a second switch") during the slide has the strip on the selected space once the fingers lift",
                lead > 0.05 && manager.isLibraryOpen == library && rests(on: library ? b : a),
                String(format: "%.2f ahead, Library open %@; ", lead, String(manager.isLibraryOpen)) + place())
            manager.isLibraryOpen = false
            try? await Task.sleep(for: rest)
        }

        // the right-hand sidebar's strip runs the other way
        let side = UserDefaults.standard.object(forKey: WindowChrome.sidebarOnRightKey)
        UserDefaults.standard.set(true, forKey: WindowChrome.sidebarOnRightKey)
        await settle(.seconds(3)) { host.frame.maxX >= content.bounds.width }
        await land(on: b)
        func drawn() -> Double { manager.stripLayer?.presentedPosition ?? -1 }
        var mirroredLead = 0.0
        ask({ _ = manager.selectedSpaceID }) {
            Thread.sleep(forTimeInterval: 0.15)
            mirroredLead = drawn() - manager.spacePagePosition
        }
        let mirrored = swipe(moves(-0.26, in: 13), hold: 700)
        await settle(.seconds(2)) { mirroredLead != 0 }
        try? await Task.sleep(for: .milliseconds(450))
        let mirroredOff = manager.swipeOrigin == nil ? 1 : abs(drawn() - manager.spacePagePosition)
        _ = await mirrored.value
        try? await Task.sleep(for: rest)
        record(
            "swipe ahead: with the sidebar on the right the strip goes on the way the finger goes",
            mirroredLead > 0.05 && mirroredLead < 0.15 && mirroredOff < 0.01 && manager.currentSpace === c
                && abs(drawn() - slot(c)) < 0.01,
            String(format: "%.2f ahead, then %.3f off the finger, ends at %.2f; ", mirroredLead, mirroredOff, drawn()) + place())
        UserDefaults.standard.set(side, forKey: WindowChrome.sidebarOnRightKey)
        await settle(.seconds(3)) { host.frame.minX <= 0 }
        try? await Task.sleep(for: rest)

        // the sidebar is taken out of its window under resting fingers
        await land(on: b)
        let torn = ending(), resting = swipe(moves(0.6, in: 12), hold: 900)
        await settle(.milliseconds(800)) { manager.spacePagePosition > slot(b) + 0.5 }
        let held = manager.spacePagePosition, shell = host.superview
        host.removeFromSuperview()
        // read before the sidebar is back: its onAppear puts both positions on the selected space
        let landed = manager.currentSpace === c && manager.spacePagePosition == slot(c) && manager.backdropPosition == slot(c)
        let left = probe.clip.window == nil && manager.swipeOrigin == nil, gone = place()
        _ = await resting.value
        shell?.addSubview(host)
        try? await Task.sleep(for: rest)
        record(
            "swipe follow: a sidebar that leaves its window mid-swipe ends the swipe without starting a settle",
            held > slot(b) + 0.5 && held < slot(c) && left && landed && torn.space == c.id && !torn.fades,
            String(format: "held at %.2f, ", held) + "swipe over \(left), settle started \(torn.fades); \(gone)")
    }
}
#endif
