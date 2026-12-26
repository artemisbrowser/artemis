// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI

/// a reading at each display frame and after each Core Animation commit, from the layers' presented state:
/// a state committed and replaced between two frames can still reach the screen
@MainActor
private final class PullFrames: NSObject {
    private(set) var frames: [(edge: CGFloat, note: String)] = []
    private var link: CADisplayLink?
    private var observer: CFRunLoopObserver?
    private let read: @MainActor () -> (CGFloat, String)

    init(on view: NSView, read: @escaping @MainActor () -> (CGFloat, String)) {
        self.read = read
        super.init()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        // Core Animation commits at before-waiting and at each pass's exit, order 2000000
        let after = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, after, true, 2_000_001) {
            [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let (edge, note) = self.read()
                self.frames.append((edge, "c " + note))
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    @objc private func tick(_ link: CADisplayLink) {
        let (edge, note) = read()
        frames.append((edge, "f " + note))
    }

    func stop() {
        link?.invalidate()
        link = nil
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }
}

extension SelfTest {
    /// a swipe past the first space, slow and held or flicked, and the bottom bar's button bring the
    /// Library in from the side: no frame shows it further in than a later one. a held swipe has it
    /// in with the finger before the lift, and one let go short slides it back out
    static func testLibraryPull(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("library pull: the window is up", false) }
        func pagers() -> [NSView] { views(host).filter { String(describing: type(of: $0)) == "PagerHostView" } }
        // the Library's strip holds the space pager, so it is the pager no other pager contains
        guard let strip = pagers().first(where: { p in !pagers().contains { $0 !== p && p.isDescendant(of: $0) } }),
            let hosting = strip.subviews.first
        else { return record("library pull: the Library's strip is up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        let wasSpace = manager.currentSpace
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = false
        // a second space, so a move toward it shows which way the first one's far side is
        let next = manager.createSpace(name: "Pull Next", icon: "star", appearance: wasSpace.appearance, profileID: wasSpace.profileID)
        defer {
            manager.isLibraryOpen = false
            manager.selectSpace(wasSpace)
            manager.deleteSpace(next)
            manager.isSidebarCollapsed = wasCollapsed
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle { window.isKeyWindow }
        guard let first = manager.stripSpaces.first else { return record("library pull: there is a space", false) }
        manager.selectSpace(first)
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(900))

        /// a view's left edge in the window as the presentation tree has it, every transform above it applied
        func screenX(_ view: NSView) -> CGFloat {
            guard let layer = view.layer, let root = content.layer else { return 0 }
            let shown = layer.presentation() ?? layer
            return shown.convert(shown.bounds.origin, to: root.presentation() ?? root).x
        }
        // field 51 is the event's window and CGEventSetWindowLocation its top-left-origin point there
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let setWindowLocation = dlsym(dlopen(nil, RTLD_NOW), "CGEventSetWindowLocation")
            .map { unsafeBitCast($0, to: SetWindowLocation.self) }
        guard let list = views(host).compactMap({ $0 as? NSScrollView })
            .first(where: { $0.bounds.height > 40 && views($0).contains { $0 is ScrollViewProbe.Probe } })
        else { return record("library pull: the tab list is up", false) }
        let spot = list.convert(list.bounds, to: nil)
        func post(_ phase: Int64, dx: Int32 = 0) {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: phase == 2 ? dx : 0, wheel3: 0),
                let field = CGEventField(rawValue: 51)
            else { return }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(field, value: Int64(window.windowNumber))
            setWindowLocation?(cg, CGPoint(x: spot.midX, y: window.frame.height - spot.midY))
            if let event = NSEvent(cgEvent: cg) { NSApp.postEvent(event, atStart: false) }
        }
        var lifted: CGFloat?
        func swipe(_ dx: Int32, count: Int, hold: Duration = .zero) async {
            post(1)
            for _ in 0..<count {
                try? await Task.sleep(for: .milliseconds(8))
                post(2, dx: dx)
            }
            try? await Task.sleep(for: .milliseconds(8) + hold)
            lifted = screenX(hosting)
            post(4)
        }
        // a short move toward the next space says which sign points the other way, past the first
        post(1)
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(8))
            post(2, dx: -10)
        }
        try? await Task.sleep(for: .milliseconds(80))
        let probed = manager.spacePagePosition
        let toLibrary: Int32 = probed > 0.01 ? 1 : -1
        post(4)
        try? await Task.sleep(for: .milliseconds(900))
        manager.selectSpace(first)
        try? await Task.sleep(for: .milliseconds(600))

        typealias Run = (edges: [CGFloat], notes: [String], opened: Bool, lifted: CGFloat?)
        /// the Library's strip edge each frame, and where it stood as the fingers lifted
        func run(_ drive: () async -> Void) async -> Run {
            manager.isLibraryOpen = false
            try? await Task.sleep(for: .milliseconds(1200))
            lifted = nil
            let sampler = PullFrames(on: host) {
                (screenX(hosting), String(format: "clip %.0f+%.0f list %.0f", screenX(strip), strip.layer?.presentation()?.bounds.width ?? 0, screenX(list)))
            }
            await drive()
            try? await Task.sleep(for: .milliseconds(1000))
            sampler.stop()
            return (sampler.frames.map(\.edge), sampler.frames.map(\.note), manager.isLibraryOpen, lifted)
        }
        /// the most any frame showed the Library further in than a later frame did
        func backslide(_ shown: [Double]) -> Double {
            var peak = -Double.infinity, worst = 0.0
            for f in shown {
                peak = max(peak, f)
                worst = max(worst, peak - f)
            }
            return worst
        }
        func trace(_ run: (shown: [Double], notes: [String], opened: Bool)) -> String {
            guard let first = run.notes.first else { return "never opened" }
            // from just before the first change, or before the reading the worst step back fell from
            var peak = 0, from = 0, worst = 0.0
            for i in run.shown.indices {
                if run.shown[i] > run.shown[peak] { peak = i }
                if run.shown[peak] - run.shown[i] > worst { (worst, from) = (run.shown[peak] - run.shown[i], peak) }
            }
            let changed = run.shown.indices.first { run.shown[$0] > 0.01 || run.notes[$0].dropFirst(2) != first.dropFirst(2) } ?? 0
            let start = max((worst > 0.05 ? from : changed) - 3, 0)
            let shown = (start..<min(start + 20, run.shown.count)).map { String(format: "%.2f (%@)", run.shown[$0], run.notes[$0]) }
            return String(format: "back %.2f: ", backslide(run.shown)) + shown.joined(separator: ", ")
        }
        // the first held with the Library never yet shown in this window; a slide that starts a frame late
        // does so about one time in ten, so the held swipe runs three times
        var helds: [Run] = []
        for _ in 0..<3 { helds.append(await run { await swipe(3 * toLibrary, count: 80, hold: .milliseconds(300)) }) }
        let held = helds[0]
        let flick = await run { await swipe(45 * toLibrary, count: 6) }
        let button = await run { withAnimation(Motion.library) { manager.isLibraryOpen = true } }
        let short = await run { await swipe(3 * toLibrary, count: 20, hold: .milliseconds(300)) }
        guard let shut = button.edges.first, let open = button.edges.last, open - shut > 100 else {
            return record("library pull: the button opens the Library", false, "edge \(button.edges.first ?? 0) to \(button.edges.last ?? 0)")
        }
        /// as a share of the way from shut to open
        func share(_ x: CGFloat) -> Double { Double((x - shut) / (open - shut)) }
        func shares(_ run: Run) -> (shown: [Double], notes: [String], opened: Bool) {
            (run.edges.map(share), run.notes, run.opened)
        }
        let runs = helds.enumerated().map { ("held \($0.offset + 1)", shares($0.element)) }
            + [("flick", shares(flick)), ("button", shares(button))]
        record(
            "library pull: a swipe past the first space, slow or flicked, and the bottom bar's button each open the Library",
            runs.allSatisfy(\.1.opened),
            runs.map { "\($0.0) \($0.1.opened)" }.joined(separator: ", ") + " (probe moved \(probed))")
        record(
            "library pull: the Library comes in from the side and no frame shows it further in than a later one",
            runs.allSatisfy { $0.1.opened && backslide($0.1.shown) <= 0.05 },
            runs.map { "\($0.0) \(trace($0.1))" }.joined(separator: "; "))
        let heldIn = held.lifted.map(share) ?? 0
        record(
            "library pull: held past the first space, the Library is a quarter of the way in before the fingers lift",
            heldIn >= 0.25, String(format: "in %.2f at the lift", heldIn))
        let shortIn = short.lifted.map(share) ?? 0
        let shortEnd = short.edges.last.map(share) ?? 1
        record(
            "library pull: let go short of opening, the pulled Library slides back out and the first space stays up",
            shortIn > 0.05 && abs(shortEnd) < 0.01 && !short.opened && manager.currentSpace === first,
            String(format: "in %.2f at the lift, %.2f at rest, open %@, space %@", shortIn, shortEnd, "\(short.opened)", manager.currentSpace.name))
    }
}
#endif
