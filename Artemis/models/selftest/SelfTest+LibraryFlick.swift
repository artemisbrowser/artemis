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
    static func testLibraryFlick(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        func scrollViews(_ view: NSView) -> [NSView] {
            (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews)
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content), let card = host.superview?.subviews.first(where: { $0 !== host })
        else { return record("library flick: the window and its sidebar are up", false) }
        let pickedMode = UserDefaults.standard.string(forKey: LibraryMode.storageKey)
        let pickedKind = UserDefaults.standard.string(forKey: ArchiveKind.storageKey)
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = false
        UserDefaults.standard.set(LibraryMode.archive.rawValue, forKey: LibraryMode.storageKey)
        UserDefaults.standard.set(ArchiveKind.history.rawValue, forKey: ArchiveKind.storageKey)
        let seedURL = URL(string: "https://selftest-flick.example/row")!
        manager.history.record(url: seedURL, title: "selftest-flick")
        defer {
            manager.isLibraryOpen = false
            manager.history.forget { $0.url == seedURL }
            UserDefaults.standard.set(pickedMode, forKey: LibraryMode.storageKey)
            UserDefaults.standard.set(pickedKind, forKey: ArchiveKind.storageKey)
        }
        // window x of the card and of every list, rounded: the Library's list exists only while mounted
        func reading() -> [Int] {
            [Int(card.frame.minX.rounded())]
                + scrollViews(host).map { Int($0.convert($0.bounds, to: nil).minX.rounded()) }.sorted()
        }
        func rest() async -> [Int] {
            var last = reading()
            await settle(.seconds(5)) {
                try? await Task.sleep(for: .milliseconds(200))
                let next = reading()
                defer { last = next }
                return next == last && !isSlidingInLayer(host)
            }
            return last
        }
        func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 1 } }

        _ = await rest()
        let closed = await rest()
        manager.isLibraryOpen = true
        let open = await rest()
        manager.isLibraryOpen = false
        _ = await rest()
        guard open.count > closed.count else {
            return record("library flick: the open Library adds a list", false, "open \(open), closed \(closed)")
        }

        for (toggles, gap) in [(5, 50), (4, 70), (6, 40)] {
            let endsOpen = toggles % 2 == 1
            var drift: CGFloat = 0, lastMove = -1, vanished = -1, frame = 0
            var last: [ObjectIdentifier: CGFloat] = [:], lastCount = scrollViews(host).count
            func sample() {
                let views = scrollViews(host)
                var now: [ObjectIdentifier: CGFloat] = [:]
                for view in views { now[ObjectIdentifier(view)] = view.convert(view.bounds, to: nil).minX }
                let moves = now.compactMap { id, x in last[id].map { x - $0 } }
                if let lo = moves.min(), let hi = moves.max() { drift = max(drift, hi - lo) }
                if moves.contains(where: { abs($0) > 0.5 }) || isSlidingInLayer(host) { lastMove = frame }
                if views.count < lastCount, vanished < 0 { vanished = frame }
                last = now
                lastCount = views.count
                frame += 1
            }
            for _ in 0..<toggles {
                manager.isLibraryOpen.toggle()
                for _ in 0..<(gap / 8) {
                    try? await Task.sleep(for: .milliseconds(8))
                    sample()
                }
            }
            for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(8))
                sample()
            }
            let settled = await rest(), target = endsOpen ? open : closed
            let label = "library flick (\(toggles) toggles \(gap) ms apart, ends \(endsOpen ? "open" : "shut"))"
            record(
                "\(label): the lists move as one strip and settle where one toggle leaves them",
                drift <= 1 && near(settled, target),
                "drift \(drift); settled \(settled), one toggle \(target)")
            if !endsOpen {
                record(
                    "\(label): the Library unmounts only after its slide out comes to rest",
                    vanished > lastMove,
                    "list gone at frame \(vanished), last move at frame \(lastMove)")
            }
            manager.isLibraryOpen = false
            _ = await rest()
        }

        // a close landing after the open's commit and before its deferred slide starts no slide. SwiftUI
        // commits in a run-loop exit observer, so the close is made from one ordered after it
        // the window buttons are left out: AppKit mounts and drops the zoom button's hover menu on its own schedule
        func layers(_ layer: CALayer) -> Int {
            layer.delegate is TrafficLightMount.MountView ? 0 : 1 + (layer.sublayers ?? []).reduce(0) { $0 + layers($1) }
        }
        let atRest = Duration.seconds(Motion.librarySpring.settlingDuration + 0.5)
        try? await Task.sleep(for: atRest)
        let shut = (lists: scrollViews(host).count, layers: host.layer.map(layers) ?? 0)
        var slid = false
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.exit.rawValue, false, CFIndex.max) { _, _ in
            manager.isLibraryOpen = false
        }
        manager.isLibraryOpen = true
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(8))
            if isSlidingInLayer(host) { slid = true }
        }
        try? await Task.sleep(for: atRest)
        let left = (lists: scrollViews(host).count, layers: host.layer.map(layers) ?? 0)
        record(
            "library flick (an open undone before its slide starts): no slide runs, and the Library and its panel unmount",
            !manager.isLibraryOpen && !slid && left == shut,
            "slid \(slid); lists \(left.lists) of \(shut.lists) shut, layers \(left.layers) of \(shut.layers) shut")

        // toggles mid-slide turn the edge and the lists from where they show: every sampled step stays
        // within twice the panel spring's fastest over its interval, so nothing snaps to the model
        let onRight = UserDefaults.standard.bool(forKey: WindowChrome.sidebarOnRightKey)
        let peak = stride(from: 0.0, through: 1.0, by: 0.002)
            .map { abs(Motion.librarySpring.velocity(target: 1.0, time: $0)) }.max() ?? 0
        for gaps in [[150, 120, 250], [90, 300, 60, 200]] {
            guard let list = scrollViews(host).first else { return record("library reversal: the sidebar has a list", false) }
            // the list's window x as drawn and as modelled, and the masked edge's, in the host; flushed
            // first, so the model frames and the presentation transforms belong to one commit
            func reading() -> (t: CFTimeInterval, lists: CGFloat, listsTo: CGFloat, edge: CGFloat?, edgeTo: CGFloat?) {
                CATransaction.flush()
                var drawn = list.convert(list.bounds, to: nil).minX, ancestor = list.superview
                let modelled = drawn
                while let view = ancestor {
                    if let layer = view.layer { drawn += (layer.presentation() ?? layer).sublayerTransform.m41 }
                    ancestor = view.superview
                }
                let mask = host.layer?.mask
                func edge(_ frame: CGRect?) -> CGFloat? { frame.map { onRight ? $0.minX : $0.maxX } }
                return (CACurrentMediaTime(), drawn, modelled, edge(mask?.presentation()?.frame), edge(mask?.frame))
            }
            var readings = [reading()]
            for gap in gaps + [900] {
                manager.isLibraryOpen.toggle()
                for _ in 0..<(gap / 8) {
                    try? await Task.sleep(for: .milliseconds(8))
                    readings.append(reading())
                }
            }
            let travel = (lists: Set(readings.map(\.listsTo)), edge: Set(readings.compactMap(\.edgeTo)))
            let span = (lists: (travel.lists.max() ?? 0) - (travel.lists.min() ?? 0), edge: (travel.edge.max() ?? 0) - (travel.edge.min() ?? 0))
            var worst = (lists: 0.0, edge: 0.0), edgeSteps = 0
            for (a, b) in zip(readings, readings.dropFirst()) {
                let allowed = { (span: CGFloat) in 2 * peak * Double(span) * (b.t - a.t) + 2 }
                worst.lists = max(worst.lists, Double(abs(b.lists - a.lists)) / allowed(span.lists))
                if let from = a.edge, let to = b.edge {
                    edgeSteps += 1
                    worst.edge = max(worst.edge, Double(abs(to - from)) / allowed(span.edge))
                }
            }
            record(
                "library reversal (toggles \(gaps.map(String.init).joined(separator: "/")) ms apart): each toggle mid-slide turns the edge and the lists from where they show, with no step past twice the spring's",
                worst.lists <= 1 && worst.edge <= 1 && span.lists > 100 && span.edge > 50 && edgeSteps > 30,
                "worst step \(String(format: "%.2f", worst.lists))× allowed for the lists, \(String(format: "%.2f", worst.edge))× for the edge; travel \(span.lists) / \(span.edge) pt, \(edgeSteps) edge steps")
            manager.isLibraryOpen = false
            _ = await rest()
        }
    }
}
#endif
