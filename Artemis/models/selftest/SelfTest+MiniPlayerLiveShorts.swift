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
    /// youtube.com/shorts in the lab's own jar, its EU consent wall declined; skipped when it never plays
    static func testMiniPlayerLiveShorts(manager: TabManager) async {
        let player = manager.miniPlayer
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab); manager.selectedTabID = previous }
        if let socs = HTTPCookie(properties: [
            .domain: ".youtube.com", .path: "/", .name: "SOCS", .value: "CAI", .secure: "TRUE",
            .expires: Date().addingTimeInterval(86400),
        ]) { await tab.webView.configuration.websiteDataStore.httpCookieStore.setCookie(socs) }
        func js(_ s: String) async -> Any? { try? await tab.webView.evaluateJavaScript(s) }
        let playing = "!!document.querySelector('#shorts-player video') && !document.querySelector('#shorts-player video').paused"
        await loadRemote(tab, "https://www.youtube.com/shorts/")
        await settle(.seconds(15)) { await js(playing) as? Bool == true }
        guard await js(playing) as? Bool == true else {
            note("mini-player live Shorts: skipped, nothing played at \(tab.webView.url?.absoluteString ?? "no url")")
            return
        }
        player.toggle(tab)
        await settle(.seconds(5)) { await js(videoFillsJS) as? Bool == true }
        let opened = await js(videoFillsJS) as? Bool == true
        // what the page held when the short did not fill, read before the step changes it
        let unfilled = opened ? nil : "panel active \(player.isActive), page " + (await js("""
            JSON.stringify({href: location.href, inner: [innerWidth, innerHeight],
              videos: Array.prototype.map.call(document.querySelectorAll('video'), function (v) {
                var r = v.getBoundingClientRect();
                return {paused: v.paused, ready: v.readyState, w: Math.round(r.width), h: Math.round(r.height), shorts: !!v.closest('#shorts-player')};
              }),
              browser: typeof browser === 'object' && browser ? Object.keys(browser) : typeof browser})
            """) as? String ?? "unread")
        let frames = try? await tab.webView.callAsyncJavaScript(videoFramesJS, arguments: ["ms": 3000], contentWorld: .page)
            as? [String: Any]
        let url = tab.webView.url
        let steppedAt = ContinuousClock.now
        player.stepShort(1)
        try? await Task.sleep(for: .milliseconds(100))
        await settle(.seconds(5)) { !player.switchingShort }
        let took = ContinuousClock.now - steppedAt
        let stepFills = await js(videoFillsJS) as? Bool == true
        let stepped = tab.webView.url != url && stepFills
        let after = try? await tab.webView.callAsyncJavaScript(videoFramesJS, arguments: ["ms": 3000], contentWorld: .page)
            as? [String: Any]
        player.seek(to: 2)
        let near = "Math.abs(document.querySelector('#shorts-player video').currentTime - 2) < 1.5"
        await settle { await js(near) as? Bool == true }
        let seeked = await js(near) as? Bool == true
        player.returnToBrowser()
        record(
            "mini-player (live): a YouTube short fills the panel, and so does the next after a step",
            opened && stepped,
            "opened \(opened), stepped \(stepped) in \(took)" + (unfilled.map { ", " + $0 } ?? ""))
        record("mini-player (live): seeking moves the short that is showing", seeked)
        note("mini-player live Shorts frames: open \(frames ?? [:]), after a step \(after ?? [:]) (3s each)")
    }

    /// the panel's gestures, fed synthetic scroll events straight to `PiPGesture` (never posted),
    /// on a stand-in pair of screens: the laptop at the origin, a larger display to its right
    static func testMiniPlayerGestures() {
        let laptop = PiPGesture.Screen(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: NSRect(x: 0, y: 0, width: 1440, height: 870))
        let external = PiPGesture.Screen(
            frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
            visible: NSRect(x: 1440, y: 0, width: 1920, height: 1050))
        let one = [laptop], two = [laptop, external]
        let m = PiPGesture.margin
        let area = laptop.visible.insetBy(dx: m, dy: m)
        func inside(_ r: NSRect, _ a: NSRect) -> Bool { a.insetBy(dx: -0.5, dy: -0.5).contains(r) }
        // CGScrollPhase raw values: 1 began, 2 changed, 4 ended, 128 may begin
        func scroll(_ phase: Int64, momentum: Int64 = 0, dx: Int32 = 0, dy: Int32 = 0, at t: Double) -> NSEvent? {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            else { return nil }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.timestamp = CGEventTimestamp(t * 1e9)
            return NSEvent(cgEvent: cg)
        }
        /// applies each `.to`; every frame on the way must stay inside `bound`
        func run(
            _ g: inout PiPGesture, _ frame: inout NSRect, _ events: [NSEvent?], _ screens: [PiPGesture.Screen],
            within bound: NSRect? = nil
        ) -> (last: PiPGesture.Move?, stayedIn: Bool) {
            var last: PiPGesture.Move?, stayed = true
            for e in events.compactMap({ $0 }) {
                last = g.scroll(e, frame: frame, screens: screens)
                if case .to(let r)? = last {
                    frame = r
                    if let bound, !inside(r, bound) { stayed = false }
                }
            }
            return (last, stayed)
        }
        // synthetic events aren't direction-inverted: a negative x delta moves the panel right
        let start = NSRect(x: 600, y: 300, width: 480, height: 270)

        var g = PiPGesture(), frame = start
        let idle = run(&g, &frame, [scroll(128, at: 1), scroll(0, momentum: 2, dx: -40, at: 1.01)], one)
        record("mini-player gestures: touching down or momentum never moves the panel",
            idle.last == nil && frame == start, "\(frame)")
        _ = run(&g, &frame, [scroll(2, dx: -10, at: 1.1)], one)
        record("mini-player gestures: a swipe whose began went missing still moves from its first change",
            frame.minX == start.minX + 10, "\(frame)")

        g = PiPGesture(); frame = start
        let toward = (0..<80).map { scroll($0 == 0 ? 1 : 2, dx: -12, at: 2 + Double($0) * 0.02) }
        let pushed = run(&g, &frame, toward, one, within: area)
        let atEdge = abs(frame.maxX - area.maxX) < 0.5
        let back = run(&g, &frame, [scroll(2, dx: 10, at: 3.7)], one)
        record("mini-player gestures: a slow swipe stops at the screen edge, never past it",
            pushed.stayedIn && atEdge, "\(frame) in \(area)")
        record("mini-player gestures: pulling back from an edge moves at once",
            back.stayedIn && abs(frame.maxX - (area.maxX - 10)) < 0.5, "\(frame)")
        let slow = run(&g, &frame, [scroll(4, at: 4)], one)
        record("mini-player gestures: a release after the fingers stop glides nowhere", slow.last == nil)

        g = PiPGesture(); frame = NSRect(x: area.maxX - 480, y: 300, width: 480, height: 270)
        var steps: [CGFloat] = []
        for e in (0..<100).compactMap({ scroll($0 == 0 ? 1 : 2, dx: -10, at: 5 + Double($0) * 0.02) }) {
            guard case .to(let r)? = g.scroll(e, frame: frame, screens: two) else { continue }
            steps.append(r.minX - frame.minX)
            frame = r
        }
        _ = run(&g, &frame, [scroll(4, at: 7.5)], two)
        record("mini-player gestures: a swipe carries the panel onto the neighbouring screen without a stall or jump",
            steps.count == 100 && steps.allSatisfy { abs($0 - 10) < 0.01 }
                && inside(frame, external.visible.insetBy(dx: m, dy: m)), "\(frame) \(Set(steps))")
        let raised = PiPGesture.Screen(
            frame: NSRect(x: 1440, y: 600, width: 1920, height: 1080),
            visible: NSRect(x: 1440, y: 600, width: 1920, height: 1050))
        g = PiPGesture(); frame = NSRect(x: area.maxX - 480, y: 400, width: 480, height: 270)
        let sideways = (0..<40).map { scroll($0 == 0 ? 1 : 2, dx: -10, at: 4.2 + Double($0) * 0.02) }
        let blocked = run(&g, &frame, sideways, [laptop, raised], within: area)
        _ = run(&g, &frame, [scroll(4, at: 5)], [laptop, raised])
        record("mini-player gestures: a swipe toward an edge a neighbouring screen only partly shares stops at it",
            blocked.stayedIn && abs(frame.maxX - area.maxX) < 0.5, "\(frame)")

        g = PiPGesture(); frame = NSRect(x: 1000, y: 300, width: 480, height: 270)
        let straddled = run(&g, &frame, [scroll(1, dx: -1, at: 8), scroll(4, at: 8.5)], two).last
        var settled = false
        if case .glide(let r, _)? = straddled { settled = inside(r, area) && r.maxX == area.maxX }
        record("mini-player gestures: a panel let go across two screens settles onto the one holding its centre",
            settled, "\(String(describing: straddled))")

        g = PiPGesture(); frame = start
        let flickEvents = (0..<6).map { scroll($0 == 0 ? 1 : 2, dx: -30, dy: 20, at: 8 + Double($0) * 0.01) }
        _ = run(&g, &frame, flickEvents + [scroll(4, at: 8.055)], one)
        let moved = frame
        g = PiPGesture(); frame = start
        let flick = run(&g, &frame, flickEvents + [scroll(4, at: 8.055)], one).last
        var corner = false
        if case .glide(let r, _)? = flick {
            corner = [area.minX, area.maxX - r.width].contains(r.minX) && [area.minY, area.maxY - r.height].contains(r.minY)
                && (r.midX > area.midX) == (moved.midX > start.midX)
        }
        record("mini-player gestures: a flick glides into the screen corner it was thrown toward", corner,
            "\(String(describing: flick))")

        // a sideways throw off a side no screen continues tucks the panel there; with a screen beyond, it corners
        func throwSideways(_ screens: [PiPGesture.Screen]) -> PiPGesture.Move? {
            g = PiPGesture(); frame = NSRect(x: area.maxX - 480, y: 300, width: 480, height: 270)
            let throwRight = (0..<6).map { scroll($0 == 0 ? 1 : 2, dx: -20, at: 8.2 + Double($0) * 0.01) }
            return run(&g, &frame, throwRight + [scroll(4, at: 8.255)], screens).last
        }
        let tucked = throwSideways(one), cornered = throwSideways(two), beside = throwSideways([laptop, PiPGesture.Screen(
            frame: external.frame.offsetBy(dx: 0, dy: 500), visible: external.visible.offsetBy(dx: 0, dy: 500))])
        var stashed = false, notStashed = false
        if case .glide(let r, _)? = tucked { stashed = r.minX == laptop.frame.maxX && r.minY == 300 }
        if case .glide(let r, _)? = cornered, case .glide(let b, _)? = beside { notStashed = r.maxX == area.maxX && b.maxX == area.maxX }
        record("mini-player gestures: a sideways throw off the screen's last side tucks it away, none of it showing",
            stashed, "\(String(describing: tucked))")
        record("mini-player gestures: a sideways throw toward a neighbouring screen corners instead of tucking",
            notStashed, "\(String(describing: cornered)) \(String(describing: beside))")

        g = PiPGesture(); frame = start
        _ = run(&g, &frame, [scroll(1, dx: -4, at: 9), scroll(2, dx: -4, at: 9.01)], one)
        // the pointer rode the 8pt drift along with the panel
        var anchor = NSPoint(x: frame.minX + 120, y: frame.minY + 90)
        let pinch = g.magnify(.began, by: 0.5, at: &anchor, time: 9.015, frame: frame, aspect: 16 / 9, minWidth: 260, screens: one)
        var grown = start
        if case .to(let r)? = pinch { grown = r }
        let fx = (anchor.x - grown.minX) / grown.width, fy = (anchor.y - grown.minY) / grown.height
        record("mini-player gestures: a pinch scales about the pointer and takes back the swipe's drift, pointer too",
            abs(grown.width - 720) < 0.5 && abs(fx - 0.25) < 0.01 && abs(fy - 90.0 / 270) < 0.01
                && anchor == NSPoint(x: start.minX + 120, y: start.minY + 90), "\(grown) \(anchor)")
        frame = grown
        let during = run(&g, &frame, (0..<6).map { scroll(2, dx: -40, at: 9.02 + Double($0) * 0.01) }, one)
        _ = g.magnify(.ended, by: 0, at: &anchor, time: 9.08, frame: frame, aspect: 16 / 9, minWidth: 260, screens: one)
        let lift = run(&g, &frame, [scroll(4, at: 9.085)], one)
        record("mini-player gestures: fingers moving during a pinch neither drag nor flick the panel",
            during.last == nil && lift.last == nil && frame == grown, "\(frame)")
        let huge = g.magnify(.began, by: 9, at: &anchor, time: 10, frame: grown, aspect: 16 / 9, minWidth: 260, screens: one)
        _ = g.magnify(.ended, by: 0, at: &anchor, time: 10.1, frame: grown, aspect: 16 / 9, minWidth: 260, screens: one)
        var capped = false
        if case .to(let r)? = huge { capped = inside(r, area) && r.width <= area.width + 0.5 }
        record("mini-player gestures: a pinch never grows the panel past its screen", capped, "\(String(describing: huge))")

        // spread then midpoint travel, in trackpad fractions, from where two fingers touched
        let together = PiPGesture.isPinch(spread: 0.36, from: 0.3, midpointMoved: 0.25)
        let wobble = PiPGesture.isPinch(spread: 0.33, from: 0.3, midpointMoved: 0)
        record("mini-player gestures: fingers swiping or flicking together, or barely spreading, never pinch",
            !together && !wobble, "together \(together) wobble \(wobble)")
        let apart = PiPGesture.isPinch(spread: 0.36, from: 0.3, midpointMoved: 0.005)
        let onePinned = PiPGesture.isPinch(spread: 0.22, from: 0.3, midpointMoved: 0.04)
        record("mini-player gestures: fingers spreading apart, or closing on a resting one, pinch",
            apart && onePinned, "apart \(apart) one pinned \(onePinned)")

        g = PiPGesture(); frame = start
        _ = g.magnify(.began, by: 0.1, at: &anchor, time: 11, frame: frame, aspect: 16 / 9, minWidth: 260, screens: one)
        let afterLostPinch = run(&g, &frame, [scroll(1, dx: -10, at: 12)], one)
        record("mini-player gestures: a pinch whose end went missing doesn't freeze the next swipe",
            afterLostPinch.last != nil, "\(frame)")

        let overhang = NSRect(x: 1300, y: -40, width: 480, height: 270)
        let pulled = PiPGesture.clamp(overhang, anchor: NSPoint(x: 1000, y: 100), in: two)
        record("mini-player: the panel is clamped into the visible frame of the screen under its anchor",
            inside(pulled, area) && pulled.maxX == area.maxX && pulled.minY == area.minY, "\(pulled)")

        let panel = NSRect(x: 900, y: 40, width: 480, height: 270)
        let tall = MiniPlayer.captionMenuFrame(NSSize(width: 210, height: 2000), over: panel, area: laptop.visible)
        let short = MiniPlayer.captionMenuFrame(NSSize(width: 210, height: 400), over: panel, area: laptop.visible)
        let high = NSRect(x: 900, y: 584, width: 480, height: 270)
        let topped = MiniPlayer.captionMenuFrame(NSSize(width: 210, height: 2000), over: high, area: laptop.visible)
        record("mini-player: a caption menu taller than the screen is cut to it and scrolls",
            tall.maxY == laptop.visible.maxY - 8 && tall.minY == panel.minY + 48 && inside(tall, laptop.visible), "\(tall)")
        record("mini-player: a tall caption menu on a panel near the top never covers the bar",
            topped.minY == high.minY + 48 && topped.maxY == laptop.visible.maxY - 8, "\(topped)")
        record("mini-player: a short caption menu sits over the captions button, past the panel's top",
            short.minY == panel.minY + 48 && short.maxX == panel.maxX - 16 && short.maxY > panel.maxY, "\(short)")
    }
}
#endif
