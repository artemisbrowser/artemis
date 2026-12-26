// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Metal
import os
import SwiftUI
import WebKit

/// what each display frame showed while a driven swipe ran and settled
@MainActor
private final class SwipeFeelFrames: NSObject {
    struct Frame {
        let time: CFTimeInterval
        /// the strip's on-screen x, in points
        let strip: CGFloat
        /// how far the backdrop's shown colour still is from where it is going, as the largest layer opacity gap
        let colourLeft: Float
        /// the incoming page's shown opacity
        let page: Float
        let backdrop: Double
        let wake: Wake?
    }
    /// how far the incoming page has got on its way out of the background band
    struct Wake {
        /// the page stack shows it to WebKit
        let asked: Bool
        /// hosts of the other pages the stack shows to WebKit ahead of a switch
        let others: [String]
        let pid: Int32
        /// `_WKWebProcessState`: 1 foreground, 2 background, 3 suspended
        let state: Int
        let priority: Int32
        let windowSeen: Bool
        let appActive: Bool
    }

    private(set) var frames: [Frame] = []
    private var link: CADisplayLink?
    private let strip: SpaceStripProbe?, backdrops: [NSView], content: NSView
    private let manager: TabManager
    private let tab: BrowserTab?
    private var page: WebHostView?

    init(strip: SpaceStripProbe?, backdrops: [NSView], content: NSView, manager: TabManager, tab: BrowserTab?) {
        self.strip = strip
        self.backdrops = backdrops
        self.content = content
        self.manager = manager
        self.tab = tab
        super.init()
        let link = content.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        let x = strip.map { -CGFloat($0.position()) * $0.pitch } ?? 0
        let colour = backdrops.flatMap(\.subviews).compactMap(\.layer)
            .map { abs(($0.presentation() ?? $0).opacity - $0.opacity) }.max() ?? 0
        frames.append(Frame(
            time: CACurrentMediaTime(), strip: x, colourLeft: colour, page: shown(), backdrop: manager.backdropPosition,
            wake: wake()))
    }

    private func wake() -> Wake? {
        guard let tab, let view = tab.madeWebView, let stack = manager.pageStack else { return nil }
        return Wake(
            asked: stack.painted(tab.id),
            others: manager.allTabs.filter { $0 !== tab && stack.painted($0.id) }.map { $0.url?.host() ?? "blank" },
            pid: view.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0,
            state: view.spiValue(forKey: "_webProcessState") as? Int ?? -1, priority: priority(of: view) ?? -1,
            windowSeen: content.window?.occlusionState.contains(.visible) == true, appActive: NSApp.isActive)
    }

    private func shown() -> Float {
        guard let tab else { return 0 }
        if page?.tab !== tab || page?.superview == nil {
            func hosts(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(hosts) }
            page = hosts(content).lazy.compactMap { $0 as? WebHostView }.first { $0.tab === tab }
        }
        guard let page, !page.isHidden, let layer = page.layer else { return 0 }
        return (layer.presentation() ?? layer).opacity
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}

/// a 2 pt Metal layer in the window's corner that presents a drawable each display frame; a drawable's
/// presented time is when the window server put the window's frame on screen
@MainActor private final class ScreenFrames: NSObject {
    /// written on Metal's presentation thread; `lags` is each present's delay behind its tick, in ms
    private struct Shown: Sendable {
        var inFlight = 0
        var times: [CFTimeInterval] = []
        var lags: [(at: CFTimeInterval, ms: Double)] = []
    }
    private let shown = OSAllocatedUnfairLock(initialState: Shown())
    var times: [CFTimeInterval] { shown.withLock { $0.times } }
    var lags: [(at: CFTimeInterval, ms: Double)] { shown.withLock { $0.lags } }
    /// ticks with every drawable still in flight, so nothing was drawn
    private(set) var skips: [CFTimeInterval] = []
    private let metal = CAMetalLayer()
    private let queue: MTLCommandQueue
    private var link: CADisplayLink?
    private var flip = false

    init?(in view: NSView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let host = view.layer else {
            return nil
        }
        self.queue = queue
        super.init()
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.maximumDrawableCount = 3
        metal.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        metal.drawableSize = CGSize(width: 2, height: 2)
        metal.zPosition = 1000
        host.addSublayer(metal)
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let ticked = link.timestamp
        guard shown.withLock({ $0.inFlight }) < metal.maximumDrawableCount, let drawable = metal.nextDrawable(),
            let buffer = queue.makeCommandBuffer()
        else { return skips.append(ticked) }
        flip.toggle()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: flip ? 1 : 0, green: 0, blue: 0, alpha: 1)
        buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        shown.withLock { $0.inFlight += 1 }
        drawable.addPresentedHandler { [shown] drawable in
            let time = drawable.presentedTime
            shown.withLock {
                $0.inFlight -= 1
                if time > 0 { $0.times.append(time); $0.lags.append((time, (time - ticked) * 1000)) }
            }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    func stop() {
        link?.invalidate()
        link = nil
        metal.removeFromSuperlayer()
    }
}

/// the scheduling priority of a page's web process; 4 and under is the background band
@MainActor private func priority(of webView: WKWebView) -> Int32? {
    guard let pid = webView.spiValue(forKey: "_webProcessIdentifier") as? Int32, pid > 0 else { return nil }
    var task = proc_taskinfo()
    return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 ? task.pti_priority : nil
}

/// a page that plays half a second of looped silence each time it turns visible, and pauses as it hides unless
/// `window.keep`; the engine counts the silence as sound, the speakers get none. `seen` logs what it saw
private func playerPage() -> String {
    func le(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    let silence = 8000
    let header: [Data] = [
        Data("RIFF".utf8), le(36 + silence, 4), Data("WAVEfmt ".utf8), le(16, 4), le(1, 2), le(1, 2),
        le(8000, 4), le(16000, 4), le(2, 2), le(16, 2), Data("data".utf8), le(silence, 4),
    ]
    let wav = header.reduce(Data(), +) + Data(count: silence)
    return """
        <html><body style="background:#4a5a6a">P<audio id="a" loop src="data:audio/wav;base64,\(wav.base64EncodedString())"></audio>
        <script>
        window.seen = [];
        document.addEventListener('visibilitychange', function () {
          seen.push(document.visibilityState);
          if (document.visibilityState === 'visible') a.play().catch(function () { seen.push('refused'); });
          else if (!window.keep) a.pause();
        });
        </script></body></html>
        """
}

extension SelfTest {
    /// driven trackpad swipes over three spaces with pages: which releases move on, how long each snap
    /// takes, when the colour and the page behind land against the strip, and the strip's give past the last space
    static func testSwipeFeel(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func named(_ name: String) -> [NSView] {
            guard let content = BrowserWindows.shared.window(of: manager)?.contentView else { return [] }
            return views(content).filter { String(describing: type(of: $0)) == name }
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("swipe feel: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        var made: [Space] = []
        var pages: [Space.ID: BrowserTab] = [:]
        defer {
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        for (name, colour) in [("A", "#3a6ea5"), ("B", "#a53a6e"), ("C", "#6ea53a")] {
            let space = manager.createSpace(
                name: "Swipe Feel \(name)", icon: "hand.draw", appearance: origin.appearance, profileID: origin.profileID)
            manager.isCommandBarVisible = false
            let url = URL(string: "https://swipefeel-\(name.lowercased()).selftest.example/")!
            let tab = manager.newTab(url: nil, select: true, in: space, opensBar: false)
            tab.webView.loadHTMLString("<html><body style=\"background:\(colour)\">\(name)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            made.append(space)
            pages[space.id] = tab
        }
        let strip = manager.spaces
        guard let a = strip.firstIndex(where: { $0 === made[0] }), strip.firstIndex(where: { $0 === made[1] }) == a + 1,
            strip.firstIndex(where: { $0 === made[2] }) == a + 2, a + 2 == strip.count - 1
        else { return record("swipe feel: the three spaces sit last in the strip, in order", false) }
        let (b, c) = (made[1], made[2])

        func land(on space: Space) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(900))
        }
        await land(on: b)
        guard let pitch = SpaceStripProbe(in: content)?.pitch else {
            return record("swipe feel: the space pager is up", false)
        }
        // the strip is a pitch per space; a page takes 1.3 pitches of finger travel
        let travel = pitch * 1.3

        /// each leg a share of a page forward, in even moves; a finger moving right shows the space before
        func moves(_ legs: [(page: Double, moves: Int)]) -> [Int32] {
            legs.flatMap { leg in
                Array(repeating: Int32((-leg.page * Double(travel) / Double(leg.moves)).rounded()), count: leg.moves)
            }
        }

        struct Run {
            let began: CFTimeInterval
            let lift: CFTimeInterval
            let frames: [SwipeFeelFrames.Frame]
            let landed: Space
            /// the incoming page's web process priority as the finger lifts
            let priority: Int32?
        }
        func swipe(
            from start: Space, _ legs: [(page: Double, moves: Int)], gap: Int, hold: Int = 0
        ) async -> Run? {
            await land(on: start)
            guard let strip = SpaceStripProbe(in: content) else { return nil }
            let next = made.firstIndex { $0 === start }.flatMap { made.indices.contains($0 + 1) ? made[$0 + 1] : nil }
            let frames = SwipeFeelFrames(
                strip: strip, backdrops: named("BackdropLayersView"), content: content, manager: manager,
                tab: next.flatMap { pages[$0.id] })
            let began = CACurrentMediaTime()
            let lift = await trackpadSwipe(
                moves: moves(legs), over: host, in: window, every: .milliseconds(gap), hold: .milliseconds(hold), settle: .zero)
            let awake = next.flatMap { pages[$0.id] }.flatMap { priority(of: $0.webView) }
            try? await Task.sleep(for: .seconds(1))
            frames.stop()
            return Run(began: began, lift: lift, frames: frames.frames, landed: manager.currentSpace, priority: awake)
        }

        // C's page has been hidden long enough that WebKit runs it in the background, as a space left a while is
        func asleep() -> Int32? { pages[c.id].flatMap { priority(of: $0.webView) } }
        await settle(.seconds(5)) { (asleep() ?? 0) <= 4 }
        let before = asleep()
        guard let flick = await swipe(from: b, [(0.5, 12)], gap: 8),
            let slow = await swipe(from: b, [(0.32, 12)], gap: 60),
            let held = await swipe(from: b, [(0.32, 12)], gap: 60, hold: 300),
            let quick = await swipe(from: b, [(0.08, 5)], gap: 8),
            let short = await swipe(from: b, [(0.17, 12)], gap: 60),
            let rested = await swipe(from: b, [(0.08, 5)], gap: 8, hold: 150),
            let back = await swipe(from: b, [(0.5, 10), (-0.5, 10)], gap: 8),
            let past = await swipe(from: b, [(0.5, 10), (-0.56, 10)], gap: 8),
            let edge = await swipe(from: c, [(0.5, 12)], gap: 8)
        else { return record("swipe feel: the space pager stays up", false) }

        /// seconds from the lift until `ok` holds for every frame after
        func lands(_ run: Run, _ ok: (SwipeFeelFrames.Frame) -> Bool) -> Double {
            let after = run.frames.filter { $0.time >= run.lift }
            guard let last = after.lastIndex(where: { !ok($0) }) else { return 0 }
            return last + 1 < after.count ? after[last + 1].time - run.lift : .infinity
        }
        func first(_ run: Run, _ ok: (SwipeFeelFrames.Frame) -> Bool) -> Double {
            run.frames.first { $0.time >= run.lift && ok($0) }.map { $0.time - run.lift } ?? .infinity
        }
        func ms(_ values: [Double]) -> String {
            values.map { $0.isFinite ? "\(Int(($0 * 1000).rounded()))" : "never" }.joined(separator: "/") + " ms"
        }
        /// which step of waking the incoming page had not happened by the lift, then when each came
        func wakeSteps(_ run: Run) -> String {
            let seen = run.frames.compactMap { frame in frame.wake.map { (time: frame.time, wake: $0) } }
            guard let start = seen.first?.wake else { return "no page to read" }
            func at(_ ok: (SwipeFeelFrames.Wake) -> Bool) -> Double {
                seen.first { $0.time >= run.began && ok($0.wake) }.map { $0.time - run.began } ?? .infinity
            }
            let lift = run.lift - run.began
            let (asked, webKit, macOS) = (at(\.asked), at { $0.state == 1 }, at { $0.priority > 4 })
            let drag = seen.filter { $0.time >= run.began && $0.time <= run.lift }.map(\.wake)
            let others = Set(drag.flatMap(\.others)).sorted()
            let pids = Set(drag.map(\.pid)).sorted()
            let verdict =
                macOS <= lift ? "raised in time"
                : asked > lift ? others.isEmpty ? "never asked for" : "asked for another page, \(others)"
                : pids.count > 1 ? "its process changed during the drag"
                : webKit > lift ? "asked for, WebKit left it in the background" : "asked for, macOS had not raised it yet"
            return "\(verdict): asked at \(ms([asked])), WebKit foreground \(ms([webKit])), priority up \(ms([macOS])), lift \(ms([lift])); "
                + "state \(start.state) and priority \(start.priority) at first, process \(pids), \(drag.count) frames in the drag, "
                + "window seen \(drag.filter(\.windowSeen).count), app active \(drag.filter(\.appActive).count)"
        }
        let moving = [flick, slow, held]
        let stops = moving.map { run in lands(run) { abs($0.strip - (run.frames.last?.strip ?? 0)) < 0.5 } }
        let colours = moving.map { run in lands(run) { $0.colourLeft < 0.02 } }
        let starts = moving.map { run in first(run) { $0.page > 0.001 } }
        let halves = moving.map { run in first(run) { $0.page >= 0.5 } }
        let rest = edge.frames.first?.strip ?? 0
        let give = edge.frames.map { abs($0.strip - rest) }.max() ?? 0
        let backTo = abs((edge.frames.last?.strip ?? rest) - rest)
        let colourPast = edge.frames.map(\.backdrop).max() ?? 0
        emit(
            "note swipe feel: travel \(Int(travel)) pt a page; flick, slow, held: strip still \(ms(stops)), colour landed "
                + "\(ms(colours)), page fade starts \(ms(starts)), at half \(ms(halves)); last space gave "
                + String(format: "%.1f pt", give))

        for (name, run) in zip(["flick", "slow", "held"], moving) { emit("note swipe feel: waking the page, \(name): \(wakeSteps(run))") }

        func on(_ run: Run) -> String { run.landed.name }
        record(
            "swipe feel: a quick short flick moves on; a slow short drag, a flick held before lifting and a drag back to the start stay put",
            quick.landed === c && [short, rested, back, past].allSatisfy { $0.landed === b },
            "flick 8% \(on(quick)), slow 17% \(on(short)), flick held 150 ms \(on(rested)), out and back \(on(back)), "
                + "back past the start \(on(past))")
        record(
            "swipe feel: a flick, a slow drag and a held one settle within 50 ms of each other",
            moving.allSatisfy { $0.landed === c } && (stops.max() ?? 0) - (stops.min() ?? 0) <= 0.05,
            "strip still \(ms(stops)) after the lift; landed \(moving.map(on))")
        record(
            "swipe feel: the sidebar colour lands no later than the strip",
            zip(colours, stops).allSatisfy { $0 <= $1 + 0.01 },
            "colour \(ms(colours)), strip \(ms(stops)) after the lift")
        record(
            "swipe feel: the page behind starts to switch within four frames of the lift",
            starts.allSatisfy { $0 <= 0.067 },
            "fade starts \(ms(starts)), at half \(ms(halves)) after the lift")
        record(
            "swipe feel: the page a swipe heads for runs at foreground priority before the finger lifts",
            (flick.priority ?? 0) > 4,
            "web process priority \(before.map(String.init) ?? "unread") before the drag, "
                + "\(flick.priority.map(String.init) ?? "unread") as the finger lifts; 4 and under is the background band; \(wakeSteps(flick))")
        record(
            "swipe feel: past the last space the strip gives a few points and springs back",
            edge.landed === c && (3...16).contains(give) && backTo < 0.5 && colourPast <= Double(a + 2) + 0.001,
            String(format: "gave %.1f pt, back within %.1f pt, colour reached %.3f of %ld, on ", give, backTo, colourPast, a + 2)
                + on(edge))

        // the swipe's quarter-page mark comes about 60 ms after the pick, well inside the 150 ms a selection takes to settle
        let picked = manager.newTab(url: nil, select: false, in: b, opensBar: false)
        manager.isCommandBarVisible = false
        func swipeTold(_ legs: [(page: Double, moves: Int)], picking tab: BrowserTab? = nil) async -> (told: [BrowserTab.ID], crossed: Bool) {
            await land(on: b)
            ExtensionManager.shared.sentTabActivations = []
            var crossed = false
            let watch = Task {
                while !Task.isCancelled {
                    crossed = crossed || manager.currentSpace === c
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            if let tab { manager.selectedTabID = tab.id }
            await trackpadSwipe(moves: moves(legs), over: host, in: window, every: .milliseconds(8))
            watch.cancel()
            return (ExtensionManager.shared.sentTabActivations, crossed)
        }
        let returned = await swipeTold([(0.45, 4), (-0.45, 4)], picking: picked)
        let stayed = manager.currentSpace === b
        record(
            "swipe feel: a tab picked just before a swipe out past the quarter page and back is told to extensions once",
            returned.crossed && stayed && returned.told == [picked.id],
            "crossed \(returned.crossed), back on the space \(stayed), told \(returned.told.count) times")
        let moved = await swipeTold([(0.5, 12)])
        record(
            "swipe feel: a swipe to the next space tells extensions its tab once",
            manager.currentSpace === c && moved.told == [pages[c.id]?.id].compactMap { $0 },
            "on \(manager.currentSpace.name), told \(moved.told.count) times")
    }

    /// flicks between two spaces that both show eight favourites: display frames the window server skips
    /// from the lift until the strip lands
    static func testFavouritesSwipe(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func named(_ name: String) -> [NSView] {
            guard let content = BrowserWindows.shared.window(of: manager)?.contentView else { return [] }
            return views(content).filter { String(describing: type(of: $0)) == name }
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("favourites swipe: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        var made: [Space] = []
        var favourites: [BrowserTab] = []
        defer {
            for tab in favourites where manager.essentials.contains(where: { $0 === tab }) { manager.toggleEssential(tab) }
            for tab in favourites { manager.close(tab) }
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        for name in ["A", "B"] {
            let space = manager.createSpace(
                name: "Favourites Swipe \(name)", icon: "star", appearance: origin.appearance, profileID: origin.profileID)
            manager.isCommandBarVisible = false
            let url = URL(string: "https://favswipe-\(name.lowercased()).selftest.example/")!
            let tab = manager.newTab(url: nil, select: true, in: space, opensBar: false)
            tab.webView.loadHTMLString("<html><body>\(name)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            made.append(space)
        }
        let (a, b) = (made[0], made[1])
        for index in 1...8 {
            manager.isCommandBarVisible = false
            let url = URL(string: "https://favswipe-\(index).selftest.example/")!
            let tab = manager.newTab(url: nil, select: false, in: a, opensBar: false)
            tab.webView.loadHTMLString("<html><body>\(index)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            manager.toggleEssential(tab)
            favourites.append(tab)
        }
        let strip = manager.spaces
        guard let at = strip.firstIndex(where: { $0 === a }), strip.firstIndex(where: { $0 === b }) == at + 1,
            favourites.allSatisfy({ tab in manager.essentials.contains { $0 === tab } })
        else { return record("favourites swipe: two spaces side by side share eight favourites", false) }

        func land(on space: Space) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(900))
        }
        await land(on: a)
        guard let pitch = SpaceStripProbe(in: content)?.pitch else {
            return record("favourites swipe: the space pager is up", false)
        }
        let travel = pitch * 1.3
        let flick = Array(repeating: Int32((-0.5 * Double(travel) / 12).rounded()), count: 12)
        let period = 1 / Double(window.screen?.maximumFramesPerSecond ?? 120)
        var lost: [Int] = [], shares: [Int] = [], lags: [Int] = [], landed = true
        for round in 1...6 {
            await land(on: a)
            guard let strip = SpaceStripProbe(in: content), let screen = ScreenFrames(in: content)
            else { return record("favourites swipe: the pager and a Metal layer are up", false) }
            let frames = SwipeFeelFrames(
                strip: strip, backdrops: [], content: content, manager: manager, tab: nil)
            let lift = await trackpadSwipe(moves: flick, over: host, in: window, every: .milliseconds(8), settle: .zero)
            try? await Task.sleep(for: .seconds(1))
            frames.stop()
            screen.stop()
            landed = landed && manager.currentSpace === b
            let after = frames.frames.filter { $0.time >= lift }
            let rest = after.last?.strip ?? 0
            let still = after.last { abs($0.strip - rest) >= 0.5 }?.time ?? lift
            let marks = [lift] + screen.times.filter { $0 > lift && $0 < still } + [still]
            let gaps = zip(marks, marks.dropFirst()).map { Int((($1 - $0) / period).rounded()) }
            lost.append(gaps.map { max(0, $0 - 1) }.reduce(0, +))
            shares.append(gaps.isEmpty ? 0 : 100 * gaps.filter { $0 == 1 }.count / gaps.count)
            let skipped = screen.skips.filter { $0 >= lift && $0 <= still }.count
            let lag = screen.lags.filter { $0.at >= lift && $0.at <= still }.map(\.ms).sorted()
            lags.append(lag.isEmpty ? 0 : Int(lag[lag.count / 2].rounded()))
            emit(
                "note favourites swipe #\(round) settled \(Int(((still - lift) * 1000).rounded())) ms after the lift, "
                    + "\(lost.last!) frames lost, \(shares.last!)% at full rate, "
                    + "\(skipped) ticks skipped with every drawable in flight, present lag \(lags.last!) ms")
        }
        let median = lost.sorted()[lost.count / 2]
        record(
            "favourites swipe: a flick past eight favourites lands losing at most 10 display frames",
            landed && median <= 10,
            "frames lost \(lost), median \(median), at full rate \(shares)%, present lag \(lags) ms, landed \(landed)")
    }
}

extension SelfTest {
    /// drags toward a space whose page plays as it turns visible: what the drag wakes, and what is heard
    static func testSwipePeek(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("swipe peek: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        var made: [Space] = []
        var tabs: [BrowserTab] = []
        defer {
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        for (name, html) in [("B", "<html><body style=\"background:#a53a6e\">B</body></html>"), ("P", playerPage())] {
            let space = manager.createSpace(
                name: "Swipe Peek \(name)", icon: "hand.draw", appearance: origin.appearance, profileID: origin.profileID)
            manager.isCommandBarVisible = false
            let url = URL(string: "https://swipepeek-\(name.lowercased()).selftest.example/")!
            let tab = manager.newTab(url: nil, select: true, in: space, opensBar: false)
            tab.webView.loadHTMLString(html, baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            made.append(space)
            tabs.append(tab)
        }
        guard made.count == 2, manager.spaces.last === made[1] else { return record("swipe peek: the spaces sit last", false) }
        let (b, p, page) = (made[0], made[1], tabs[1])
        manager.selectSpace(b)
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(900))
        guard let pitch = SpaceStripProbe(in: content)?.pitch else { return record("swipe peek: the space pager is up", false) }
        let travel = pitch * 1.3

        struct Sample {
            let woken: Bool, playing: Bool, muted: Bool
            var heard: Bool { playing && !muted }
        }
        func sample() -> Sample {
            let state: UInt = page.webView.spiValue(forKey: "_mediaMutedState") as? UInt ?? 0
            let playing: Bool = page.webView.spiValue(forKey: "_isPlayingAudio") as? Bool ?? false
            let woken = views(content).contains { ($0 as? WebHostView)?.tab === page && !$0.isHidden }
            return Sample(woken: woken, playing: playing, muted: state & 1 != 0)
        }
        /// samples every 8 ms from the first move until `watch` after the lift
        func drag(_ legs: [(page: Double, moves: Int)], gap: Int, watch: Duration) async -> [Sample] {
            let watcher = Task { @MainActor () -> [Sample] in
                var samples: [Sample] = []
                while !Task.isCancelled {
                    samples.append(sample())
                    try? await Task.sleep(for: .milliseconds(8))
                }
                return samples
            }
            let moves = legs.flatMap { leg in
                Array(repeating: Int32((-leg.page * Double(travel) / Double(leg.moves)).rounded()), count: leg.moves)
            }
            _ = await trackpadSwipe(moves: moves, over: host, in: window, every: .milliseconds(gap), settle: .zero)
            try? await Task.sleep(for: watch)
            watcher.cancel()
            return await watcher.value
        }
        func seen() async -> String { (try? await page.webView.evaluateJavaScript("seen.join(' ')") as? String) ?? "unread" }

        let back = await drag([(0.2, 8), (-0.2, 8)], gap: 16, watch: .seconds(3))
        let stayed = manager.currentSpace === b
        let sawBack = await seen()
        let landing = await drag([(0.5, 12)], gap: 8, watch: .seconds(2))
        let landed = manager.currentSpace === p
        let sawLanding = await seen()
        record(
            "swipe peek: a drag toward a page that plays as it turns visible wakes it, and it is not heard when the drag ends where it began",
            stayed && back.contains(where: \.woken) && !back.contains(where: \.heard),
            "woken \(back.contains(where: \.woken)), heard \(back.contains(where: \.heard)), stayed \(stayed), page saw '\(sawBack)'")
        record(
            "swipe peek: the page plays once a swipe lands on it",
            landed && landing.contains(where: \.heard),
            "landed \(landed), heard \(landing.contains(where: \.heard)), page saw '\(sawLanding)'")

        _ = try? await page.webView.evaluateJavaScript("window.keep = true")
        manager.selectSpace(b)
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .seconds(3))
        let playingHidden = sample().heard
        let rank = priority(of: page.webView)
        let kept = await drag([(0.2, 8), (-0.2, 8)], gap: 16, watch: .milliseconds(500))
        _ = try? await page.webView.evaluateJavaScript("a.pause(), 0")
        record(
            "swipe peek: a page already playing in the background is left as it is by a drag toward it",
            playingHidden && !kept.contains(where: \.woken) && !kept.contains(where: \.muted),
            "playing hidden \(playingHidden) at web process priority \(rank.map(String.init) ?? "unread"); "
                + "woken \(kept.contains(where: \.woken)), muted \(kept.contains(where: \.muted))")
    }

    /// clicks on a space's icon in the sidebar row: the page wakes as the button goes down and shows soon after it lets go
    static func testClickPeek(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("click peek: the window is up", false)
        }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        var made: [Space] = []
        var pages: [BrowserTab] = []
        defer {
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
            manager.isSidebarCollapsed = wasCollapsed
        }
        let specs = [
            ("B", "🅱️", "<html><body style=\"background:#a53a6e\">B</body></html>"),
            (
                "C", "🌵",
                "<html><body style=\"background:#6ea53a\">C<script>window.heard=0;document.addEventListener("
                    + "'visibilitychange',()=>{if(!document.hidden)heard=Date.now()})</script></body></html>"
            ), ("P", "🎺", playerPage()),
        ]
        for (name, icon, html) in specs {
            let space = manager.createSpace(
                name: "Click Peek \(name)", icon: icon, appearance: origin.appearance, profileID: origin.profileID)
            manager.isCommandBarVisible = false
            let url = URL(string: "https://clickpeek-\(name.lowercased()).selftest.example/")!
            let tab = manager.newTab(url: nil, select: true, in: space, opensBar: false)
            tab.webView.loadHTMLString(html, baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            made.append(space)
            pages.append(tab)
        }
        guard made.count == 3 else { return record("click peek: the spaces are made", false) }

        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        var buttons: [String] = []
        /// the window point at the middle of `space`'s icon: the row's small button named for the space
        func icon(_ space: Space) -> NSPoint? {
            buttons = []
            func find(_ e: NSObject, _ depth: Int) -> CGRect? {
                guard depth < 60 else { return nil }
                if ax(e, "accessibilityRole") as? String == "AXButton",
                    let frame = (ax(e, "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 0, frame.width <= 60,
                    frame.height <= 44
                {
                    let words = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { ax(e, $0) as? String }
                    buttons.append(words.joined(separator: "|"))
                    if words.first == space.name { return frame }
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
        func rest(on space: Space, for time: Duration) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: time)
        }

        let (b, c, p) = (made[0], made[1], made[2])
        let (cPage, pPage) = (pages[1], pages[2])
        await rest(on: b, for: .milliseconds(900))
        guard icon(c) != nil else {
            return record("click peek: the space's icon is found in the sidebar row", false, "buttons: \(buttons.suffix(20))")
        }
        var asleep: [Int32] = [], awake: [Int32] = []
        // seconds from letting go to the page's first frame, and to the page hearing it is visible: negative within the press
        var firsts: [Double] = [], heards: [Double] = []
        var landed = true
        func ms(_ values: [Double]) -> String {
            values.map { $0.isFinite ? "\(Int(($0 * 1000).rounded()))" : "never" }.joined(separator: ",") + " ms"
        }
        for round in 1...12 {
            // C's page has been hidden long enough that WebKit runs it in the background, as a space left a while is
            await rest(on: b, for: .seconds(4))
            await settle(.seconds(3)) { (priority(of: cPage.webView) ?? 0) <= 4 }
            guard let spot = icon(c) else { return record("click peek: the space's icon stays in the sidebar row", false) }
            asleep.append(priority(of: cPage.webView) ?? -1)
            mouse(.leftMouseDown, at: spot)
            // a typical press holds about 100 ms between the button going down and letting go
            let down = CACurrentMediaTime()
            var woke: Double?
            while CACurrentMediaTime() - down < 0.1 {
                if woke == nil, (priority(of: cPage.webView) ?? 0) > 4 { woke = CACurrentMediaTime() - down }
                try? await Task.sleep(for: .milliseconds(2))
            }
            awake.append(priority(of: cPage.webView) ?? -1)
            let frames = SwipeFeelFrames(
                strip: nil, backdrops: [], content: content, manager: manager, tab: cPage)
            let up = CACurrentMediaTime(), upDate = Date().timeIntervalSince1970
            mouse(.leftMouseUp, at: spot)
            try? await Task.sleep(for: .seconds(1))
            frames.stop()
            let heard = ((try? await cPage.webView.evaluateJavaScript("heard")) as? Double ?? 0) / 1000 - upDate
            heards.append(heard > down - up ? heard : .infinity)
            landed = landed && manager.currentSpace === c
            let first = frames.frames.first { $0.time >= up && $0.page > 0.001 }.map { $0.time - up } ?? .infinity
            firsts.append(first)
            let shown = first.isFinite ? "\(Int((first * 1000).rounded())) ms" : "never"
            let lead = woke.map { "\(Int(($0 * 1000).rounded())) ms into the press" } ?? "not in the press"
            emit(
                "note click peek #\(round) priority \(asleep[round - 1]) → \(awake[round - 1]), woke \(lead), "
                    + "first frame \(shown), page heard \(ms([heards[round - 1]]))")
        }
        record(
            "click peek: the page a click heads for runs at foreground priority before the click lands",
            landed && awake.allSatisfy { $0 > 4 },
            "web process priority before the press \(asleep), at the end of a 100 ms press \(awake); landed \(landed)")
        let times = "first frame \(ms(firsts)), page heard it shows \(ms(heards)) after the click"
        // a page that hears after the click shows 11-20 ms later
        record(
            "click peek: a click into a space left 4 s shows its page within 110 ms of letting go, or 40 ms of the page hearing of it",
            landed && zip(firsts, heards).allSatisfy { $1.isFinite && $0 <= max(0.11, $1 + 0.04) }, times)
        let middle = firsts.sorted()[firsts.count / 2]
        record(
            "click peek: such clicks show their page within 100 ms at the median, and none after 250 ms",
            landed && middle <= 0.1 && firsts.allSatisfy { $0 <= 0.25 }, "median \(ms([middle])); \(times)")

        // a press that slides off the icon ends the peek, as a drag that ends where it began
        await rest(on: b, for: .seconds(4))
        guard let spot = icon(p) else { return record("click peek: the player space's icon is in the row", false) }
        func sample() -> (woken: Bool, heard: Bool) {
            let state: UInt = pPage.webView.spiValue(forKey: "_mediaMutedState") as? UInt ?? 0
            let playing: Bool = pPage.webView.spiValue(forKey: "_isPlayingAudio") as? Bool ?? false
            let woken = views(content).contains { ($0 as? WebHostView)?.tab === pPage && !$0.isHidden }
            return (woken, playing && state & 1 == 0)
        }
        var samples: [(woken: Bool, heard: Bool)] = []
        mouse(.leftMouseDown, at: spot)
        for _ in 0..<40 {
            samples.append(sample())
            try? await Task.sleep(for: .milliseconds(8))
        }
        let pressed = samples.contains(where: \.woken)
        for step in 1...6 {
            mouse(.leftMouseDragged, at: NSPoint(x: spot.x, y: spot.y + CGFloat(step * 6)))
            try? await Task.sleep(for: .milliseconds(16))
        }
        mouse(.leftMouseUp, at: NSPoint(x: spot.x, y: spot.y + 36))
        for _ in 0..<250 {
            samples.append(sample())
            try? await Task.sleep(for: .milliseconds(8))
        }
        let stayed = manager.currentSpace === b
        let left = sample().woken
        let saw = (try? await pPage.webView.evaluateJavaScript("seen.join(' ')") as? String) ?? "unread"
        record(
            "click peek: a press on a space's icon wakes its page, and one that slides off leaves it asleep and unheard",
            pressed && !samples.contains(where: \.heard) && stayed && !left,
            "woken while pressed \(pressed), heard \(samples.contains(where: \.heard)), stayed \(stayed), "
                + "shown after \(left), page saw '\(saw)'")

        // a press on a dot dragged onto its neighbour's slot reorders the spaces and ends the peek it began
        await rest(on: b, for: .seconds(1))
        let ids = { manager.spaces.map(\.id) }
        let before = ids()
        guard let from = icon(c), let cAt = before.firstIndex(of: c.id), let pAt = before.firstIndex(of: p.id) else {
            return record("click peek: the icons to reorder are in the row", false)
        }
        func drag(from start: NSPoint, to end: NSPoint, steps: Int) async {
            for step in 1...steps {
                let x = start.x + (end.x - start.x) * CGFloat(step) / CGFloat(steps)
                mouse(.leftMouseDragged, at: NSPoint(x: x, y: start.y))
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        mouse(.leftMouseDown, at: from)
        try? await Task.sleep(for: .milliseconds(50))
        let pressWoke = views(content).contains { ($0 as? WebHostView)?.tab === cPage && !$0.isHidden }
        // the dragged dot widens once the drag starts, so the neighbour is aimed at where it then sits
        let nudge = NSPoint(x: from.x + (pAt > cAt ? 6 : -6), y: from.y)
        await drag(from: from, to: nudge, steps: 2)
        try? await Task.sleep(for: .milliseconds(400))
        guard let to = icon(p) else {
            mouse(.leftMouseUp, at: nudge)
            return record("click peek: the neighbour's icon is in the row mid-drag", false)
        }
        await drag(from: nudge, to: to, steps: 6)
        try? await Task.sleep(for: .milliseconds(300))
        let shifted = icon(p).map { Int(($0.x - to.x).rounded()) }
        mouse(.leftMouseUp, at: to)
        await settle(.seconds(1)) { ids() != before }
        var expected = before
        expected.move(fromOffsets: [cAt], toOffset: pAt > cAt ? pAt + 1 : pAt)
        let reordered = ids() == expected
        let kept = manager.currentSpace === b
        let peeked = views(content).contains { ($0 as? WebHostView)?.tab === cPage && !$0.isHidden }
        let released = CACurrentMediaTime()
        await settle(.seconds(3)) { !pages.contains(where: \.peekMuted) }
        let unmuted = !pages.contains(where: \.peekMuted)
        let unmuteTime = Int(((CACurrentMediaTime() - released) * 1000).rounded())
        let names = { (order: [Space.ID]) in
            order.compactMap { id in made.first { $0.id == id }?.name.split(separator: " ").last }.joined()
        }
        let after = names(ids())
        manager.moveSpace(c, to: cAt)
        record(
            "click peek: a dot dragged onto its neighbour's slot reorders the spaces and leaves no page peeked",
            reordered && kept && !peeked && unmuted && ids() == before,
            "woken by the press \(pressWoke), neighbour's dot moved \(shifted.map(String.init) ?? "unfound") pt as the drag reached it, "
                + "order \(names(before)) → \(after), reordered \(reordered), selected kept \(kept), peeked after \(peeked), "
                + "peek mute released \(unmuted) \(unmuteTime) ms after the release, order put back \(ids() == before)")
    }
}
#endif
