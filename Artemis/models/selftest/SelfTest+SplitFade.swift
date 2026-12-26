// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// A split arrives on a switch with one fade over the outgoing content held opaque underneath: by swipe,
    /// ⌃-digit and click, warm or asleep, from a page or a split, and back to a page. Gaps move on the fade's
    /// clock: opening ones show the backdrop, never the page; closing ones fill with the pages' edges.
    static func testSplitFade(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager),
            let served = serveLoopback(
                "<html><body><h1>pane</h1><script>document.body.style.background = "
                    + "({'/B2': '#e03030', '/C3': '#30a050'}[location.pathname] || {S: '#e03030', L: '#e03030', B: '#30a050'}"
                    + "[location.pathname[1]] || '#3080c0')</script></body></html>")
        else { return record("split fade: the browser has a window and the page is served", false) }
        manager.isCommandBarVisible = false
        becomeKey(window)
        let start = manager.currentSpace, previous = manager.selectedTabID
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        func space(_ name: String) -> Space {
            let space = Space(name: name, icon: "circle.fill")
            manager.spaces.append(space)
            return space
        }
        func tab(_ name: String, in space: Space) async -> BrowserTab {
            let tab = manager.newTab(select: false, in: space, opensBar: false)
            let url = URL(string: "http://127.0.0.1:\(served.port)/\(name)")!
            tab.webView.load(URLRequest(url: url))
            await settle { tab.url == url && !tab.isLoading }
            return tab
        }
        let one = space("Split fade one"), two = space("Split fade two")
        let three = space("Split fade three"), four = space("Split fade four"), empty = space("Split fade empty")
        let five = space("Split fade five"), seven = space("Split fade seven")
        // before `one`, so a swipe from it to the right reaches a page
        let six = Space(name: "Split fade six", icon: "circle.fill")
        manager.spaces.insert(six, at: manager.spaces.firstIndex { $0 === one } ?? 0)
        let pink = await tab("P", in: six)
        let solo = await tab("Solo", in: one), last = await tab("Last", in: four)
        let pairs = [await tab("A1", in: two), await tab("A2", in: two)]
        let others = [await tab("B1", in: three), await tab("B2", in: three), await tab("B3", in: three)]
        var mixed: [BrowserTab] = []
        for name in ["C1", "C2", "C3", "C4"] { mixed.append(await tab(name, in: five)) }
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.selectSpace(start, animatePosition: false)
            for tab in [solo, last, pink] + pairs + others + mixed { manager.close(tab) }
            for space in [one, two, three, four, empty, five, six, seven] { manager.deleteSpace(space) }
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
            manager.isSidebarCollapsed = wasCollapsed
        }
        for (tabs, space) in [(pairs, two), (others, three)] {
            manager.selectSpace(space, animatePosition: false)
            _ = manager.createSplit(tabs)
            manager.selectedTabID = tabs[0].id
        }
        // a pane beside rows, the lower of which holds two columns
        func leaf(_ tab: BrowserTab) -> SplitNode.Child { .init(node: .leaf(id: UUID(), tab: tab.id), ratio: 1) }
        func node(_ axis: SplitOrientation, _ children: [SplitNode.Child]) -> SplitNode.Child {
            .init(node: .split(id: UUID(), axis: axis, children: children), ratio: 1)
        }
        let lower = node(.columns, [leaf(mixed[2]), leaf(mixed[3])])
        five.splitGroups.append(SplitGroup(root: node(.columns, [leaf(mixed[0]), node(.rows, [leaf(mixed[1]), lower])]).node))
        for (space, tab) in [(one, solo), (four, last), (five, mixed[0]), (six, pink)] {
            manager.selectSpace(space, animatePosition: false)
            manager.selectedTabID = tab.id
        }

        func hosts(_ view: NSView) -> [WebHostView] { (view as? WebHostView).map { [$0] } ?? view.subviews.flatMap(hosts) }
        /// what draws a page: its web view, or while it wakes the hosts showing the still it slept with
        func drawn(_ tab: BrowserTab) -> [NSView] {
            guard tab.wakeStill != nil, let content = window.contentView else { return tab.madeWebView.map { [$0] } ?? [] }
            return hosts(content).filter { $0.tab === tab }
        }
        /// the opacity a page is drawn at: its layer's and every layer above it, as presented;
        /// a layer not yet committed, or not yet in the window's layer tree, has drawn nothing
        func alpha(_ view: NSView) -> CGFloat {
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor, let top = window.contentView?.layer else { return 0 }
            let chain = sequence(first: view.layer, next: { $0?.superlayer }).compactMap { $0 }
            guard chain.contains(where: { $0 === top }) else { return 0 }
            // a view just shown stays hidden in the layer tree until the commit
            return chain.reduce(1) { alpha, layer in
                alpha * (layer.presentation().map { $0.isHidden ? 0 : CGFloat($0.opacity) } ?? 0)
            }
        }
        func shown(_ tab: BrowserTab) -> CGFloat { drawn(tab).map(alpha).max() ?? 0 }
        func frame(_ tab: BrowserTab) -> CGRect { tab.madeWebView.map { $0.convert($0.bounds, to: nil) } ?? .zero }
        func width(_ tab: BrowserTab) -> CGFloat { frame(tab).width }
        func pages(_ tabs: [BrowserTab]) -> [CGRect] {
            tabs.compactMap(\.madeWebView).filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
                .map { $0.convert($0.bounds, to: nil) }
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        /// the panes as drawn: each carries a grip across its top as wide as it
        func panes() -> [CGRect] {
            (window.contentView.map(all) ?? []).filter { $0 is PaneGrip.GripView && !$0.isHiddenOrHasHiddenAncestor }
                .map { $0.convert($0.bounds, to: nil) }
        }
        typealias Gap = (width: CGFloat, centre: CGPoint, rows: Bool)
        func gaps(_ tabs: [BrowserTab]) -> [Gap] { gaps(pages(tabs)) }
        /// the gaps between the panes' grips, which span only the panes' top band: the columns' gaps
        func columnGaps() -> [Gap] { gaps(panes(), above: false) }
        /// each rect's gap to its nearest neighbour right of it and above it, in window points, with its centre across
        /// and a quarter of the way along, clear of the divider's grip midway
        func gaps(_ rects: [CGRect], above: Bool = true) -> [Gap] {
            rects.flatMap { a in
                let right = rects.filter { $0.minX >= a.maxX - 0.5 && min(a.maxY, $0.maxY) - max(a.minY, $0.minY) > 4 }
                    .min { $0.minX < $1.minX }
                    .map { b in
                        let y = (3 * max(a.minY, b.minY) + min(a.maxY, b.maxY)) / 4
                        return (width: b.minX - a.maxX, centre: CGPoint(x: (a.maxX + b.minX) / 2, y: y), rows: false)
                    }
                let up = rects.filter { $0.minY >= a.maxY - 0.5 && min(a.maxX, $0.maxX) - max(a.minX, $0.minX) > 20 }
                    .min { $0.minY < $1.minY }
                    .map { b in
                        let x = (3 * max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 4
                        return (width: b.minY - a.maxY, centre: CGPoint(x: x, y: (a.maxY + b.minY) / 2), rows: true)
                    }
                return [right, above ? up : nil].compactMap { $0 }
            }
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the window's composited RGBA bytes over `rect`, in whole window points, top row first
        func pixels(in rect: CGRect) -> [UInt8] {
            let screen = window.convertToScreen(rect)
            let flipped = CGRect(x: screen.minX, y: NSScreen.screens[0].frame.maxY - screen.maxY, width: rect.width, height: rect.height)
            let (w, h) = (Int(rect.width), Int(rect.height))
            guard let image = createImage?(flipped, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            else { return [] }
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let drew = pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(
                    data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            return drew ? pixels : []
        }
        func colour(at point: CGPoint) -> SIMD3<Double> {
            let p = pixels(in: CGRect(x: point.x, y: point.y, width: 1, height: 1))
            return p.count < 3 ? .zero : SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
        }
        /// the incoming pages' arrival: when they start to show, when all are opaque, and whether at every sample
        /// the incoming or the outgoing pages were fully drawn
        struct Arrival {
            var start: Double?, end: Double?, mids = 0, blank = 0, full = 0
            /// the outgoing pages' departure: samples part-drawn, and when they are gone
            var outMids = 0, gone: Double?
            /// times the incoming pages went clear again after starting to show; the arrival counts from the last
            var relit = 0, relitAt: [Double] = []
            /// samples whose colour at the probe lies off the blend of what leaves and what arrives: a wash, or a page
            /// shown before it painted. `reached`: the last sample shows what arrives
            var washed = 0, wash = 0.0, reached = true, washes: [String] = []
            var ramp: Double { (end ?? 9) - (start ?? 0) }
            var line: String {
                String(
                    format: "start %.0f ms, ramp %.0f ms, %d mid, %d blank, %d full width, %d relit", (start ?? -1) * 1000,
                    ramp * 1000, mids, blank, full, relit) + relitAt.map { String(format: " at %.0f ms", $0 * 1000) }.joined()
                    + String(format: ", %d washed (worst %.0f)", washed, wash)
                    + (washes.isEmpty ? "" : " at " + washes.joined(separator: " ")) + (reached ? "" : ", never reached")
            }
        }
        /// `covered`: the incoming panes start out drawn under the outgoing page, so the arrival counts from
        /// when the switch first takes them clear
        func watch(
            _ incoming: [BrowserTab], over outgoing: [BrowserTab], card: CGFloat, covered: Bool = false,
            probe: (at: CGPoint, from: SIMD3<Double>, to: SIMD3<Double>)? = nil, for seconds: Double = 0.6,
            each: ((_ shown: CGFloat) -> Void)? = nil, switching: () -> Void
        ) async -> Arrival {
            var arrival = Arrival(), cleared = !covered
            // a split left for a page fades out over it: the page arrives as that split leaves
            let splitOver = incoming.count == 1 && outgoing.count > 1
                && manager.space(of: incoming[0])?.splitGroup(containing: incoming[0].id) == nil
            switching()
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < seconds {
                if let probe {
                    let c = colour(at: probe.at), ab = probe.to - probe.from
                    let along = max(0, min(1, ((c - probe.from) * ab).sum() / max((ab * ab).sum(), 1)))
                    let off = c - (probe.from + ab * along), distance = (off * off).sum().squareRoot()
                    if distance > 40 {
                        arrival.washed += 1
                        let rgb = String(format: "%.0f,%.0f,%.0f", c.x, c.y, c.z)
                        arrival.washes.append("\(Int((CACurrentMediaTime() - began) * 1000)) ms (\(rgb))")
                    }
                    arrival.wash = max(arrival.wash, distance)
                    arrival.reached = along > 0.9 && distance <= 40
                }
                try? await Task.sleep(for: .milliseconds(4))
                let t = CACurrentMediaTime() - began
                let drawn = incoming.map(shown).min() ?? 0, b = outgoing.map(shown).min() ?? 0
                let a = splitOver ? min(drawn, 1 - b) : drawn
                if !cleared, a <= 0.03, t < 0.05 { cleared = true }
                guard cleared else { continue }
                if a <= 0.03, arrival.start != nil {
                    arrival.relit += 1
                    arrival.relitAt.append(t)
                    (arrival.start, arrival.end, arrival.mids) = (nil, nil, 0)
                }
                if a > 0.03, arrival.start == nil { arrival.start = t }
                if a >= 0.97, arrival.end == nil { arrival.end = t }
                if a > 0.03, a < 0.97 { arrival.mids += 1 }
                if !outgoing.isEmpty, arrival.end == nil, b < 0.97, drawn < 0.97 { arrival.blank += 1 }
                if b > 0.03, b < 0.97 { arrival.outMids += 1 }
                if b <= 0.03, arrival.gone == nil { arrival.gone = t }
                if incoming.count > 1, a > 0.03, incoming.contains(where: { width($0) > card * 0.9 }) { arrival.full += 1 }
                each?(a)
            }
            return arrival
        }
        let paints: [SIMD3<Double>] = [SIMD3(0xe0, 0x30, 0x30), SIMD3(0x30, 0xa0, 0x50), SIMD3(0x30, 0x80, 0xc0)]
        /// who paints which, as served: the rest are blue
        let reds = [solo, last, others[1]], greens = [others[0], others[2], mixed[2]]
        func near(_ c: SIMD3<Double>, _ paint: SIMD3<Double>) -> Bool { ((c - paint) * (c - paint)).sum() < 40 * 40 }
        /// returns once every awake page shown there has its own colour on screen
        func land(on space: Space) async {
            // the sidebar's strip goes along, so a swipe after starts from the space shown
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(700))
            let shown = ([solo, last, pink] + pairs + others + mixed).filter { manager.isShowing($0) && $0.madeWebView != nil }
            await settle {
                shown.allSatisfy { tab in
                    let paint = paints[reds.contains { $0 === tab } ? 0 : greens.contains { $0 === tab } ? 1 : 2]
                    return near(colour(at: CGPoint(x: frame(tab).midX.rounded(), y: frame(tab).midY.rounded())), paint)
                }
            }
        }
        func index(_ space: Space) -> Int { manager.spaces.firstIndex { $0 === space } ?? 0 }
        func swipe(to space: Space) { manager.selectSpace(space, animatePosition: false) }
        func controlDigit(_ space: Space) {
            let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            let digit = index(space) + 1
            guard digit <= 9 else { return }
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: .control, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)",
                    isARepeat: false, keyCode: codes[digit - 1]
                ).map { NSApp.sendEvent($0) }
            }
        }

        await land(on: four)
        await land(on: one)
        let card = width(solo)
        let single = await watch([last], over: [solo], card: card) { manager.selectSpace(four) }
        emit("note split fade: card \(Int(card)) pt; a single page by click: \(single.line)")
        let ref = single.ramp
        /// one fade like the single page's, over held content, with no pane at full width
        func likePage(_ a: Arrival) -> Bool {
            a.start != nil && a.mids >= 2 && abs(a.ramp - ref) <= max(0.03, ref * 0.5) && a.blank == 0 && a.full == 0 && a.relit == 0
        }
        let refOK = single.mids >= 2 && single.blank == 0
        /// a switch between a page and a split: one fade over held content, from `after` on and starting
        /// no later than the panes' present cap and the two 60 Hz frames it takes to show and to be sampled
        func likeMorph(_ a: Arrival, after: Double = 0) -> Bool {
            let start = a.start ?? -1, cap = SplitMorph.presentCap / .seconds(1) + 2.0 / 60
            return start >= after && start <= after + cap && a.ramp >= 0.1 && a.ramp <= 0.3 && a.mids >= 2 && a.blank == 0
                && a.full == 0 && a.relit == 0
        }
        record("split fade: a single page fades in over the outgoing one on a click", refOK, single.line)

        await land(on: one)
        let swiped = await watch(pairs, over: [solo], card: card) { swipe(to: two) }
        record("split fade: a swipe from a page fades the split in once as its gaps open", likeMorph(swiped), swiped.line)
        await land(on: two)

        await land(on: one)
        let typed = await watch(pairs, over: [solo], card: card) { controlDigit(two) }
        record("split fade: ⌃-digit from a page fades the split in once as its gaps open", likeMorph(typed), typed.line)

        await land(on: one)
        let clicked = await watch(pairs, over: [solo], card: card) { manager.selectSpace(two) }
        record("split fade: a click from a page fades the split in once as its gaps open", likeMorph(clicked), clicked.line)

        await land(on: two)
        let splits = await watch(others, over: pairs, card: card) { swipe(to: three) }
        record("split fade: a swipe from one split to another fades the new split in once as the gaps turn", likeMorph(splits), splits.line)

        await land(on: three)
        let back = await watch([last], over: others, card: card) { manager.selectSpace(four) }
        record("split fade: a click from a split to a page fades the page in once as its gaps close", likeMorph(back), back.line)

        await land(on: one)
        let middle = CGPoint(x: frame(solo).minX + card / 4, y: frame(solo).midY)
        manager.selectSpace(two)
        try? await Task.sleep(for: .milliseconds(110))
        manager.selectSpace(one)
        try? await Task.sleep(for: .milliseconds(30))
        let again = await watch(pairs, over: [solo], card: card, probe: (middle, paints[0], paints[2])) { manager.selectSpace(two) }
        record(
            "split fade: a split left mid-switch and gone back to fades in from where it was turned back, never washed",
            again.end != nil && again.relit == 0 && again.full == 0 && again.washed == 0 && again.reached, again.line)

        await land(on: two)
        let emptied = await watch([], over: pairs, card: card) { manager.selectSpace(empty) }
        record(
            "split fade: a click from a split to an empty space fades the split out",
            emptied.outMids >= 2 && (emptied.gone ?? 9) < 0.25,
            String(format: "%d mid, gone %.0f ms", emptied.outMids, (emptied.gone ?? -1) * 1000))
        await land(on: empty)
        let filled = await watch(pairs, over: [], card: card) { manager.selectSpace(two) }
        record("split fade: a click from an empty space fades the split in like a page", refOK && likePage(filled), filled.line)

        /// a switch between a page and a split: each resting gap's open width per sample, with how far the incoming
        /// content had faded in on screen, how often a gap's centre showed the page left once the split showed,
        /// and how far any of the split's pages was laid out anew
        struct Morph {
            var widths: [[CGFloat]] = [], faded: [Double] = [], after: [Double] = [], from: [CGFloat], to: [CGFloat], rest: [CGFloat]
            var previous = 0, samples = 0, moved: CGFloat = 0
            /// the least squared distance between a gap's resting colour and the page's there: a blind capture reads 0
            var contrast = 0.0
            var clear: Bool { samples > 3 && previous == 0 && contrast > 900 }
            /// the most any gap's way from `from` to `to` ran ahead of or behind the fade
            var lag: Double { Morph.lag(widths, faded, from: from, to: to) }
            static func lag(_ widths: [[CGFloat]], _ faded: [Double], from: [CGFloat], to: [CGFloat]) -> Double {
                zip(widths, faded).map { row, a in
                    from.indices.filter { abs(to[$0] - from[$0]) >= 2 }.map { i in abs(Double((row[i] - from[i]) / (to[i] - from[i])) - a) }
                        .max() ?? 0
                }.max() ?? 1
            }
            /// the gaps move with the fade: under half their way while it has barely begun, past half once nearly done;
            /// the fade is read before and after each capture of the gaps, so `after` bounds it from above
            static func inStep(_ widths: [[CGFloat]], _ faded: [Double], _ after: [Double], from: [CGFloat], to: [CGFloat]) -> Bool {
                zip(widths, zip(faded, after)).allSatisfy { row, a in
                    from.indices.filter { abs(to[$0] - from[$0]) >= 2 }.allSatisfy { i in
                        let way = Double((row[i] - from[i]) / (to[i] - from[i]))
                        return !(a.1 <= 0.1 && way > 0.5) && !(a.0 >= 0.9 && way < 0.5)
                    }
                }
            }
            /// every gap goes the whole way in step with the fade, never holding partway.
            /// 2 pt over a whole point's rounding: the focused pane's ring, which flashes as the split lands
            var morphs: Bool {
                func near(_ a: [CGFloat], _ b: [CGFloat]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
                // a resting gap reads as wide as it is laid out
                guard let first = widths.first, let last = widths.last,
                    zip(rest, zip(from, to).map { max($0, $1) }).allSatisfy({ $1 >= $0 - 2 })
                else { return false }
                let held = from.indices.contains { i in
                    let w = widths.map { $0[i] }
                    // 8 samples span two frames at 60 Hz
                    return w.indices.dropLast(7).contains { j in
                        min(abs(w[j] - from[i]), abs(w[j] - to[i])) > 2.5 && w[j...(j + 7)].allSatisfy { $0 == w[j] }
                    }
                }
                return near(first, from) && near(last, to) && !held && Morph.inStep(widths, faded, after, from: from, to: to)
            }
            var line: String {
                let series = zip(widths, faded).map { row, a in
                    row.map { String(Int($0)) }.joined(separator: "/") + String(format: "@%.1f", a)
                }.joined(separator: " ")
                return "page in a gap \(previous)/\(samples), contrast \(Int(contrast)), laid out \(rest.map { Int($0.rounded()) }), "
                    + "drawn \(from.map(Int.init)) to \(to.map(Int.init)), " + String(format: "lag %.2f, ", lag)
                    + String(format: "pages laid out %.1f pt off; drawn: ", moved) + series
            }
        }
        /// a point where what leaves and what arrives draw apart, and their colours there: how far the incoming
        /// content has faded in, as the screen shows it
        typealias Fader = (at: CGPoint, from: SIMD3<Double>, to: SIMD3<Double>)
        func faded(_ f: Fader) -> Double {
            let ab = f.to - f.from
            return max(0, min(1, ((colour(at: f.at) - f.from) * ab).sum() / max((ab * ab).sum(), 1)))
        }
        /// far from every page's paint and from any blend of two: the backdrop, or a pane's shadow over it
        func drawsNoPage(_ c: SIMD3<Double>) -> Bool {
            paints.indices.allSatisfy { i in
                paints.indices.allSatisfy { j in
                    let ab = paints[j] - paints[i], t = max(0, min(1, ((c - paints[i]) * ab).sum() / max((ab * ab).sum(), 1)))
                    let off = c - (paints[i] + ab * t)
                    return (off * off).sum() > 60 * 60
                }
            }
        }
        /// of the pages' centres, the one where `leaving` and `arriving`, each read at rest, draw furthest apart.
        /// a point in a gap of either is passed over: a turning split's moving gaps would read as fade there
        func fader(_ tabs: [BrowserTab], leaving: Space, arriving: Space) async -> Fader {
            let points = tabs.map { CGPoint(x: frame($0).midX.rounded(), y: frame($0).midY.rounded()) }
            await land(on: leaving)
            let from = points.map(colour)
            await land(on: arriving)
            let to = points.map(colour)
            func spread(_ i: Int) -> Double {
                drawsNoPage(from[i]) || drawsNoPage(to[i]) ? -1 : ((from[i] - to[i]) * (from[i] - to[i])).sum()
            }
            let best = points.indices.max { spread($0) < spread($1) } ?? 0
            return (points[best], from[best], to[best])
        }
        /// a strip across each resting gap, wide enough for an uneven split's gaps moving as they open
        typealias Strips = (each: [CGRect], union: CGRect)
        func strips(_ gaps: [Gap]) -> Strips {
            let each = gaps.map { gap in
                let reach = (gap.width * 3 + 8).rounded()
                return gap.rows
                    ? CGRect(x: gap.centre.x.rounded(), y: (gap.centre.y - reach / 2).rounded(), width: 1, height: reach)
                    : CGRect(x: (gap.centre.x - reach / 2).rounded(), y: gap.centre.y.rounded(), width: reach, height: 1)
            }
            return (each, each.reduce(CGRect.null) { $0.union($1) })
        }
        /// per strip, the longest run across it that shows no page under the content fading above, in points: how
        /// much of the gap is open. `above`: that content's own pixels at rest; `a`: how much of it shows.
        /// nil while too much does to see under it. `glass`: each gap's colour at rest, where that is no backdrop's
        func open(_ s: Strips, above: [UInt8], faded a: Double, glass: [SIMD3<Double>]? = nil) -> [CGFloat]? {
            guard a <= 0.75 || a >= 0.97 else { return nil }
            let bytes = pixels(in: s.union), w = Int(s.union.width)
            guard !bytes.isEmpty, bytes.count == above.count else { return nil }
            return s.each.enumerated().map { gap, strip in
                var run = 0, longest = 0
                for y in Int(strip.minY)..<Int(strip.maxY) {
                    for x in Int(strip.minX)..<Int(strip.maxX) {
                        let i = ((Int(s.union.maxY) - 1 - y) * w + x - Int(s.union.minX)) * 4
                        let c = SIMD3(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2]))
                        let p = SIMD3(Double(above[i]), Double(above[i + 1]), Double(above[i + 2]))
                        let under = a >= 0.97 ? c : (c - p * a) / (1 - a)
                        let isOpen = glass.map { rest in
                            let away = under - rest[gap]
                            return paints.allSatisfy { (away * away).sum() < ((under - $0) * (under - $0)).sum() }
                        }
                        run = isOpen ?? drawsNoPage(under) ? run + 1 : 0
                        longest = max(longest, run)
                    }
                }
                return CGFloat(longest)
            }
        }
        /// `split` and `page` landed on in turn to read the gaps at rest, then the switch from one to the other.
        /// `onGlass`: the page fades above the split either way
        func morph(
            _ split: [BrowserTab], on splitSpace: Space, page: BrowserTab, on pageSpace: Space, opening: Bool,
            onGlass: Bool = false, for seconds: Double = 0.6, switching: () -> Void
        ) async -> (Arrival, Morph) {
            await land(on: splitSpace)
            let rest = gaps(pages(split)), s = strips(rest), backdrop = rest.map { colour(at: $0.centre) }
            let glass = onGlass ? backdrop : nil
            let splitPixels = pixels(in: s.union), whole = open(s, above: splitPixels, faded: 1, glass: glass) ?? []
            let shut = whole.map { _ in CGFloat(0) }
            let fade = await fader(split, leaving: opening ? pageSpace : splitSpace, arriving: opening ? splitSpace : pageSpace)
            await land(on: pageSpace)
            let left = rest.map { colour(at: $0.centre) }, pagePixels = pixels(in: s.union)
            if !opening { await land(on: splitSpace) }
            func laidOut() -> [CGRect] { split.map { $0.madeWebView?.frame ?? .zero } }
            let resting = laidOut()
            var morph = Morph(from: opening ? shut : whole, to: opening ? whole : shut, rest: rest.map(\.width))
            morph.contrast = zip(left, backdrop).map { (($0 - $1) * ($0 - $1)).sum() }.min() ?? 0
            let arrival = await watch(opening ? split : [page], over: opening ? [page] : split, card: width(page), for: seconds) { shown in
                let a = faded(fade)
                morph.samples += 1
                let above = opening && !onGlass ? splitPixels : pagePixels
                if let now = open(s, above: above, faded: opening && onGlass ? 1 - a : a, glass: glass) {
                    morph.widths.append(now)
                    morph.faded.append(a)
                    morph.after.append(faded(fade))
                }
                // once the split shows, its gaps' centres show the page it covers no more than its fade leaves of it
                if opening, shown > 0.03, rest.indices.contains(where: { i in
                    let away = left[i] - backdrop[i]
                    return ((colour(at: rest[i].centre) - backdrop[i]) * away).sum() / max((away * away).sum(), 1) > 1.3 - a
                }) {
                    morph.previous += 1
                }
                for (frame, still) in zip(laidOut(), resting) {
                    morph.moved = max(
                        morph.moved, abs(frame.minX - still.minX), abs(frame.maxX - still.maxX), abs(frame.minY - still.minY),
                        abs(frame.maxY - still.maxY))
                }
            } switching: { switching() }
            return (arrival, morph)
        }

        let (openedArrival, opened) = await morph(pairs, on: two, page: solo, on: one, opening: true) { manager.selectSpace(two) }
        record(
            "split fade: a click from a page opens the split's gap whole from nothing as it fades in, never showing the page in it",
            opened.clear && opened.morphs && opened.moved <= 0.5 && likeMorph(openedArrival), "\(openedArrival.line); \(opened.line)")
        let (swipedArrival, swipedOpen) = await morph(pairs, on: two, page: solo, on: one, opening: true) { swipe(to: two) }
        record(
            "split fade: a swipe from a page opens the split's gap whole from nothing as it fades in, never showing the page in it",
            swipedOpen.clear && swipedOpen.morphs && swipedOpen.moved <= 0.5 && likeMorph(swipedArrival),
            "\(swipedArrival.line); \(swipedOpen.line)")
        let (threeArrival, threeOpen) = await morph(others, on: three, page: solo, on: one, opening: true) {
            manager.selectSpace(three)
        }
        record(
            "split fade: three panes open both gaps together from nothing, never showing the page in them",
            threeOpen.to.count == 2 && threeOpen.clear && threeOpen.morphs && threeOpen.moved <= 0.5 && likeMorph(threeArrival),
            "\(threeArrival.line); \(threeOpen.line)")
        // uneven, so the middle pane's centre moves as its gaps open
        let threeSplit = three.splitGroups.first
        threeSplit?.root = .linear(tabIDs: others.map(\.id), axis: .columns, ratios: [0.5, 0.25, 0.25])
        let (_, uneven) = await morph(others, on: three, page: solo, on: one, opening: true) { manager.selectSpace(three) }
        threeSplit?.root = .linear(tabIDs: others.map(\.id), axis: .columns, ratios: nil)
        record(
            "split fade: an uneven split's gaps open together, never showing the page in them",
            uneven.to.count == 2 && uneven.clear && uneven.morphs && uneven.moved <= 0.5, uneven.line)
        let (mixedArrival, mixedOpen) = await morph(mixed, on: five, page: solo, on: one, opening: true) {
            manager.selectSpace(five)
        }
        record(
            "split fade: four panes in rows and columns open every gap together from nothing, never showing the page in them",
            mixedOpen.to.count == 4 && mixedOpen.clear && mixedOpen.morphs && mixedOpen.moved <= 0.5 && likeMorph(mixedArrival),
            "\(mixedArrival.line); \(mixedOpen.line)")

        // a Glass space's gaps have only the window's own glass under them
        let appearance = two.appearance
        two.appearance.fill = .glass
        let (_, glassOpen) = await morph(pairs, on: two, page: solo, on: one, opening: true, onGlass: true) { manager.selectSpace(two) }
        record(
            "split fade: a click from a page to a split in a Glass space opens its gap onto the glass, never showing the page in it",
            glassOpen.clear && glassOpen.morphs && glassOpen.moved <= 0.5, glassOpen.line)
        let (_, glassShut) = await morph(pairs, on: two, page: last, on: four, opening: false, onGlass: true) { manager.selectSpace(four) }
        record(
            "split fade: a click from a split in a Glass space to a page shuts its gap on the glass, never showing the page in it",
            glassShut.contrast > 900 && glassShut.morphs && glassShut.moved <= 0.5, glassShut.line)
        two.appearance = appearance

        /// a switch from one split to another: every gap of either as open per sample for `seconds`, and whether
        /// each is shared (0), only `from`'s (-1) or only `to`'s (1)
        func turn(
            _ from: [BrowserTab], on a: Space, to: [BrowserTab], on b: Space, for seconds: Double = 0.6,
            switching: (() -> Void)? = nil
        ) async -> (line: String, ok: Bool) {
            await land(on: b)
            let next = gaps(to), fade = await fader(to, leaving: a, arriving: b)
            await land(on: a)
            let before = gaps(from)
            func line(_ g: Gap, in list: [Gap]) -> Bool {
                list.contains { $0.rows == g.rows && abs(g.rows ? $0.centre.y - g.centre.y : $0.centre.x - g.centre.x) <= 2 }
            }
            let found = before.map { ($0, line($0, in: next) ? 0 : -1) } + next.filter { !line($0, in: before) }.map { ($0, 1) }
            // a strip lying along a crossing gap would read that gap's length: read it further along its own gap
            let all = found.map { gap, side in
                let crossed = found.contains {
                    $0.0.rows != gap.rows && abs(gap.rows ? $0.0.centre.x - gap.centre.x : $0.0.centre.y - gap.centre.y) <= 24
                }
                let c = gap.centre, off: CGFloat = crossed ? 60 : 0
                let centre = gap.rows ? CGPoint(x: c.x + off, y: c.y) : CGPoint(x: c.x, y: c.y + off)
                return ((width: gap.width, centre: centre, rows: gap.rows), side)
            }
            let s = strips(all.map(\.0))
            await land(on: b)
            let incoming = pixels(in: s.union)
            await land(on: a)
            var widths: [[CGFloat]] = [], shown: [Double] = [], after: [Double] = []
            if let switching { switching() } else { manager.selectSpace(b) }
            let end = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < end {
                let f = faded(fade)
                if let now = open(s, above: incoming, faded: f) {
                    widths.append(now)
                    shown.append(f)
                    after.append(faded(fade))
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            var ok = !widths.isEmpty && all.contains { $0.1 != 0 }
            var report: [String] = []
            for (i, (gap, side)) in all.enumerated() {
                let w = widths.map { $0[i] }, rest = gap.width
                let fine =
                    switch side {
                    case 0: w.allSatisfy { $0 >= rest - 2 }
                    case -1: w.first! >= rest - 2 && w.last! <= 1
                    default: w.first! <= 3 && w.last! >= rest - 2
                    }
                ok = ok && fine
                report.append("\(side == 0 ? "kept" : side < 0 ? "closing" : "opening") \(gap.rows ? "row" : "column") "
                    + (fine ? "" : "BAD ")
                    + w.enumerated().filter { $0.offset % 4 == 0 }.map { "\(Int($0.element))" }.joined(separator: " "))
            }
            // the gaps that change all go on the fade's clock
            let moving = all.indices.filter { all[$0].1 != 0 }
            let (rows, starts, ends) = (
                widths.map { row in moving.map { row[$0] } }, moving.map { all[$0].1 > 0 ? 0 : all[$0].0.width },
                moving.map { all[$0].1 > 0 ? all[$0].0.width : 0 }
            )
            let lag = Morph.lag(rows, shown, from: starts, to: ends)
            ok = ok && Morph.inStep(rows, shown, after, from: starts, to: ends)
            let faded = shown.enumerated().filter { $0.offset % 4 == 0 }.map { String(format: "%.1f", $0.element) }.joined(separator: " ")
            return (String(format: "lag %.2f; ", lag) + report.joined(separator: "; ") + "; faded " + faded, ok)
        }
        for (name, from, a, to, b) in [
            ("two panes to four", pairs, two, mixed, five), ("four panes to two", mixed, five, pairs, two),
            ("two panes to three", pairs, two, others, three), ("three panes to four", others, three, mixed, five),
        ] {
            let (line, ok) = await turn(from, on: a, to: to, on: b)
            record(
                "split fade: a click from \(name) grows the gaps only the new split has and closes those only the old has, "
                    + "on one animation, keeping the gaps both have", ok, line)
        }

        for (name, split, space) in [("two", pairs, two), ("three", others, three), ("four", mixed, five)] {
            let (arrival, closing) = await morph(split, on: space, page: last, on: four, opening: false) { manager.selectSpace(four) }
            record(
                "split fade: a click from \(name) panes to a page closes every gap together as the page fades in, pages not laid out again",
                closing.morphs && closing.moved <= 0.5 && likeMorph(arrival), "\(arrival.line); \(closing.line)")
        }

        // trackpad swipes over the sidebar: a finger moving right (positive) heads for the space before
        guard let sidebar = window.contentView.map(all)?.first(where: { $0 is PassthroughHostingView<AnyView> }) else {
            return record("split fade: the sidebar is up to take a swipe", false)
        }
        @MainActor final class Lift { var at: CFTimeInterval? }
        func drag(_ moves: [Int32], every gap: Duration = .milliseconds(16), lift: Lift? = nil) {
            Task {
                let at = await trackpadSwipe(moves: moves, over: sidebar, in: window, every: gap, settle: .zero)
                lift?.at = at
            }
        }
        func run(_ way: Int32, _ count: Int) -> [Int32] { Array(repeating: way, count: count) }
        /// how long after a switch its page may still be on screen under the new address: the click's lead too
        let switchLead = 0.2
        /// the gaps of the split `moves` head for from `solo`, as drawn, until 0.7 s after the fingers lift;
        /// `left`: the least `solo` was drawn at; `split`: whether the split was ever the space chosen;
        /// `apart`: samples where the chosen tab or the key view isn't the page on screen, past `lead` after a switch
        func dragged(_ moves: [Int32]) async
            -> (widths: [CGFloat], left: CGFloat, split: Bool, landed: Bool, apart: [String], lead: Double)
        {
            await land(on: two)
            let s = strips(gaps(pages(pairs))), still = pixels(in: s.union)
            await land(on: one)
            // where `solo` paints red and the split's first pane blue
            let probe = CGPoint(x: frame(solo).minX + card / 4, y: frame(solo).midY)
            var widths: [CGFloat] = [], left: CGFloat = 1, split = false, apart: [String] = [], lead = 0.0
            var chosenSpace = manager.currentSpace, switchedAt = -9.0
            let lift = Lift(), began = CACurrentMediaTime()
            drag(moves, lift: lift)
            while lift.at.map({ CACurrentMediaTime() - $0 < 0.7 }) ?? true {
                try? await Task.sleep(for: .milliseconds(4))
                let t = CACurrentMediaTime() - began
                widths.append(open(s, above: still, faded: 1)?.max() ?? 0)
                left = min(left, shown(solo))
                split = split || manager.currentSpace === two
                if manager.currentSpace !== chosenSpace { (chosenSpace, switchedAt) = (manager.currentSpace, t) }
                // the address, the find bar and the keys follow the chosen tab, so it must be the page on screen
                let c = colour(at: probe)
                let drawn = near(c, paints[0]) ? [solo] : near(c, paints[2]) ? pairs : []
                guard !drawn.isEmpty, let chosen = manager.selectedTab else { continue }
                let key = window.firstResponder as? NSView, hidden = ([solo] + pairs).filter { tab in !drawn.contains { $0 === tab } }
                let keyed = key.map { v in hidden.contains { v.isDescendant(of: $0.webView) } } == true
                let unchosen = !drawn.contains { $0 === chosen }
                guard unchosen || keyed else { continue }
                if t - switchedAt <= switchLead {
                    lead = max(lead, t - switchedAt)
                } else {
                    let why = (drawn.count > 1 ? "split" : "page") + (unchosen ? " unchosen" : "") + (keyed ? " keyed" : "")
                    apart.append("\(Int(t * 1000)) ms \(why)")
                }
            }
            return (widths, left, split, manager.currentSpace === two, apart, lead)
        }
        func series(_ w: [CGFloat]) -> String { w.map { String(Int($0)) }.joined(separator: " ") }

        let short = await dragged(run(-6, 6) + run(0, 20))
        record(
            "split fade: a swipe short of the quarter page moves nothing: no gap opens, nothing fades, nothing lands",
            short.widths.allSatisfy { $0 <= 1 } && short.left >= 0.97 && !short.split,
            String(format: "page drawn at least %.2f, split chosen %@; drawn: ", short.left, "\(short.split)") + series(short.widths))
        let returned = await dragged(run(-6, 22) + run(0, 25) + run(6, 22) + run(0, 20))
        record(
            "split fade: a swipe past the quarter page and back short of it switches at each crossing and lands where it began",
            returned.split && !returned.landed && returned.left <= 0.03
                && (returned.widths.max() ?? 0) > 4 && (returned.widths.last ?? 9) <= 1
                && shown(solo) >= 0.97 && returned.apart.isEmpty,
            String(format: "page drawn at least %.2f, split chosen %@, lead %.0f ms, apart %@; drawn: ", returned.left, "\(returned.split)",
                returned.lead * 1000, "\(returned.apart)")
                + series(returned.widths))
        let lift = Lift(), crossing = Lift()
        var swipeBegan: CFTimeInterval = 0
        let (crossArrival, crossed) = await morph(pairs, on: two, page: solo, on: one, opening: true, for: 1.3) {
            swipeBegan = CACurrentMediaTime()
            drag(run(-6, 20) + run(0, 20), lift: lift)
            Task {
                while manager.currentSpace !== two, CACurrentMediaTime() - swipeBegan < 2 { try? await Task.sleep(for: .milliseconds(2)) }
                crossing.at = CACurrentMediaTime()
            }
        }
        let liftedAt = lift.at.map { $0 - swipeBegan } ?? 9, crossedAt = crossing.at.map { $0 - swipeBegan } ?? 9
        record(
            "split fade: a swipe past the quarter page opens the gaps and fades the split in at the crossing, before the lift",
            manager.currentSpace === two && crossedAt < liftedAt - 0.2 && crossed.clear && crossed.morphs && crossed.moved <= 0.5
                && likeMorph(crossArrival, after: crossedAt),
            String(format: "crossing at %.0f ms, lift at %.0f ms; ", crossedAt * 1000, liftedAt * 1000)
                + "\(crossArrival.line); \(crossed.line)")
        let held = await dragged(run(-6, 20) + run(0, 20))
        record(
            "split fade: through a swipe the chosen tab and the key view are the page drawn",
            held.landed && held.apart.isEmpty, String(format: "lead %.0f ms, apart at ", held.lead * 1000) + "\(held.apart)")
        let flickLift = Lift()
        var flickBegan: CFTimeInterval = 0
        let (flickArrival, flicked) = await morph(pairs, on: two, page: solo, on: one, opening: true) {
            flickBegan = CACurrentMediaTime()
            drag(run(-12, 4), every: .milliseconds(12), lift: flickLift)
        }
        let flickedAt = flickLift.at.map { $0 - flickBegan } ?? 9
        record(
            "split fade: a flick short of the quarter page opens the gaps whole and fades the split in from the lift, as a click does",
            manager.currentSpace === two && flicked.morphs && likeMorph(flickArrival, after: flickedAt),
            String(format: "lift at %.0f ms; ", flickedAt * 1000) + "\(flickArrival.line); \(flicked.line)")

        // a finger left (negative) heads for the next space along, so each pair is set side by side for its swipe
        let order = manager.spaces
        for (name, from, a, to, b) in [
            ("two panes to three", pairs, two, others, three), ("three panes to two", others, three, pairs, two),
            ("two panes to four", pairs, two, mixed, five), ("four panes to two", mixed, five, pairs, two),
        ] {
            manager.spaces.removeAll { $0 === b }
            manager.spaces.insert(b, at: index(a) + 1)
            let lift = Lift()
            let (line, ok) = await turn(from, on: a, to: to, on: b, for: 1.1) { drag(run(-6, 20) + run(0, 20), lift: lift) }
            while lift.at == nil { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(400))
            manager.spaces = order
            record(
                "split fade: a swipe from \(name) turns the gaps as a click does, once past the quarter page",
                ok && manager.currentSpace === b, line)
        }

        // the colour a page or a split's first pane draws a quarter of the way across the card
        await land(on: one)
        let probe = CGPoint(x: frame(solo).minX + card / 4, y: frame(solo).midY)
        let (red, green, blue) = (paints[0], paints[1], paints[2])
        let kinds: [(String, Space, [BrowserTab], Space, [BrowserTab], SIMD3<Double>, SIMD3<Double>, Int32)] = [
            ("a page to a page", one, [solo], six, [pink], red, blue, 6),
            ("a page to a split", one, [solo], two, pairs, red, blue, -6),
            ("a split to a page", two, pairs, one, [solo], blue, red, 6),
            ("a split to a split", two, pairs, three, others, blue, green, -6),
        ]
        for (name, from, leaving, to, arriving, old, new, way) in kinds {
            for swiped in [false, true] {
                await land(on: from)
                let arrival = await watch(arriving, over: leaving, card: card, probe: (probe, old, new), for: swiped ? 1.2 : 0.8) {
                    swiped ? drag(run(way, 20)) : manager.selectSpace(to)
                }
                record(
                    "split fade: \(swiped ? "a swipe" : "a click") from \(name) fades it in painted over what it leaves, never washed",
                    arrival.washed == 0 && arrival.reached && manager.currentSpace === to, arrival.line)
            }
        }

        // never shown, and never beside a space shown, so its page first loads as it is picked
        let sleeper = BrowserTab(
            restoring: URL(string: "http://127.0.0.1:\(served.port)/F")!, pinned: false, lastAccessed: .now)
        seven.tabs.append(sleeper)
        seven.normalizeTree()
        seven.selectedTabID = sleeper.id
        await land(on: one)
        let woke = await watch([sleeper], over: [solo], card: card, probe: (probe, red, blue), for: 1.6) { manager.selectSpace(seven) }
        record(
            "split fade: a space never shown holds the page it leaves until its own has painted, then fades it in",
            woke.washed == 0 && woke.reached, woke.line)

        // the gap at 0 opens nothing, so the pages keep their size: the frames resizing them costs
        let defaults = UserDefaults.standard
        let (matched, custom) = (defaults.object(forKey: SplitGap.matchesEdgeKey), defaults.object(forKey: SplitGap.customKey))
        var lost: [String: [Int]] = [:]
        for round in 0..<10 {
            let flat = round % 2 == 1
            defaults.set(!flat, forKey: SplitGap.matchesEdgeKey)
            defaults.set(flat ? 0.0 : SplitGap.defaultCustom, forKey: SplitGap.customKey)
            await land(on: one)
            let split = flat ? "split, no gap" : "split"
            for (name, from, space) in [("page", one, four), (split, one, two), (split + " to page", two, four)] {
                await land(on: from)
                let frames = FadeFrames(window.contentView)
                manager.selectSpace(space)
                try? await Task.sleep(for: .milliseconds(600))
                lost[name, default: []].append(frames.stop())
            }
        }
        for (key, value) in [(SplitGap.matchesEdgeKey, matched), (SplitGap.customKey, custom)] {
            value.map { defaults.set($0, forKey: key) } ?? defaults.removeObject(forKey: key)
        }
        emit("note split fade: frames lost in the 600 ms after a click: \(lost.sorted { $0.key < $1.key })")

        await land(on: one)
        try? await Task.sleep(for: .milliseconds(300))
        for tab in pairs { await tab.sleepIfIdle { true } }
        let slept = pairs.filter { $0.isHibernated && $0.sleepImage != nil }.count
        let asleep = await watch(pairs, over: [solo], card: card) { swipe(to: two) }
        emit("note split fade: asleep panes' holders \(pairs.map { drawn($0).count })")
        record(
            "split fade: a swipe into a split whose panes are asleep opens its gaps, then fades it in once",
            slept == 2 && likeMorph(asleep), "asleep with a still \(slept)/2, \(asleep.line)")
        await land(on: two)
    }
}

/// the display frames that went by without one drawn, counted from a display link on `view`
@MainActor private final class FadeFrames: NSObject {
    private var times: [CFTimeInterval] = []
    private var period: CFTimeInterval = 1.0 / 120
    private var link: CADisplayLink?

    init(_ view: NSView?) {
        super.init()
        guard let view else { return }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        times.append(link.timestamp)
        period = link.duration > 0 ? link.duration : period
    }

    func stop() -> Int {
        link?.invalidate()
        link = nil
        return zip(times, times.dropFirst()).reduce(0) { $0 + max(0, Int((($1.1 - $1.0) / period).rounded()) - 1) }
    }
}
#endif
