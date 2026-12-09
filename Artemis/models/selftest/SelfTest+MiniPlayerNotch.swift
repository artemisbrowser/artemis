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
    /// a panel thrown off a screen's side leaves only its notch there: a tap or a pull brings it back,
    /// the video plays on meanwhile, and closing the player takes the notch with it
    static func testMiniPlayerNotch(manager: TabManager) async {
        let screen = PiPGesture.Screen(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: NSRect(x: 0, y: 0, width: 1440, height: 875))
        for onRight in [true, false] {
            let side = onRight ? "right" : "left"
            let tucked = NSRect(x: onRight ? 1440 : -480, y: 300, width: 480, height: 270)
            let inward: CGFloat = onRight ? -1 : 1
            let notch = PiPGesture.notch(for: tucked, screens: [screen])
            record(
                "mini-player notch (\(side)): flush on the side the panel left by, level with it",
                notch?.onRight == onRight && notch?.frame.midY == tucked.midY
                    && (onRight ? notch?.frame.maxX == 1440 : notch?.frame.minX == 0), "\(String(describing: notch))")
            record(
                "mini-player notch (\(side)): none while any of the panel is on screen",
                PiPGesture.notch(for: tucked.offsetBy(dx: 40 * inward, dy: 0), screens: [screen]) == nil)
            let anchor = NSPoint(x: onRight ? 1300 : 140, y: 400)
            let pulled = PiPGesture.dragged(tucked, by: CGVector(dx: 100 * inward, dy: 0), anchor: anchor, screens: [screen])
            let out = PiPGesture.dragged(tucked, by: CGVector(dx: 700 * inward, dy: 0), anchor: anchor, screens: [screen])
            record(
                "mini-player notch (\(side)): a pull brings the panel out as far as it is pulled",
                pulled.minX == tucked.minX + 100 * inward && out.minX == tucked.minX + 700 * inward, "\(pulled) \(out)")
            // y runs down from the window's top; the screen's side is x 22 on the right, 0 on the left
            let size = PiPGesture.notchSize, flare = PiPGesture.notchFlare
            let outline = PiPNotchShape(onRight: onRight).path(in: CGRect(origin: .zero, size: size))
            let screenSide: CGFloat = onRight ? size.width - 1 : 1, inwardSide = size.width - screenSide
            record(
                "mini-player notch (\(side)): shoulders curve the screen's side into it, and its outer corners stay empty",
                [flare - 2, size.height - flare + 2].allSatisfy { outline.contains(CGPoint(x: screenSide, y: $0)) }
                    && [1, size.height - 1].allSatisfy { !outline.contains(CGPoint(x: inwardSide, y: $0)) }
                    && [flare - 2, size.height - flare + 2].allSatisfy { !outline.contains(CGPoint(x: size.width / 2, y: $0)) }
                    && outline.contains(CGPoint(x: inwardSide, y: size.height / 2)), "\(outline.boundingRect)")
            func kind(_ dx: CGFloat, _ dy: CGFloat, sliding: Bool = false) -> PiPGesture.NotchDrag {
                PiPGesture.notchDrag(CGVector(dx: dx * inward, dy: dy), onRight: onRight, sliding: sliding)
            }
            record(
                "mini-player notch (\(side)): a press that barely moves is still a tap",
                kind(2, 3) == .none && kind(-3, -2) == .none)
            record(
                "mini-player notch (\(side)): a drag along the screen's side slides it, either way",
                kind(3, 12) == .slide && kind(-2, -9) == .slide && kind(20, 60, sliding: true) == .slide
                    && kind(0, 0, sliding: true) == .slide)
            record(
                "mini-player notch (\(side)): a drag inward still pulls the panel out, and so does a slide taken well inward",
                kind(9, 2) == .pull && kind(6, -5) == .pull && kind(30, 200, sliding: true) == .pull)
            let moved = PiPGesture.slid(tucked, toMidY: 600, screens: [screen])
            let top = PiPGesture.slid(tucked, toMidY: 5000, screens: [screen])
            let bottom = PiPGesture.slid(tucked, toMidY: -5000, screens: [screen])
            record(
                "mini-player notch (\(side)): sliding moves the tucked panel level with the notch and leaves it tucked",
                moved.midY == 600 && moved.minX == tucked.minX && moved.size == tucked.size
                    && PiPGesture.notch(for: moved, screens: [screen])?.frame.midY == 600, "\(moved)")
            record(
                "mini-player notch (\(side)): a slide stops with the notch at the visible frame's top and bottom",
                PiPGesture.notch(for: top, screens: [screen])?.frame.maxY == 875 && top.midY == 875 - size.height / 2
                    && PiPGesture.notch(for: bottom, screens: [screen])?.frame.minY == 0 && bottom.midY == size.height / 2,
                "\(top) \(bottom)")
            // a window's frame holds whole points, which leaves a panel of odd height half a point short of its stop
            var odd = top
            odd.size.height = 361
            odd.origin.y = (875 - PiPGesture.notchSize.height / 2 - odd.height / 2).rounded(.down)
            record(
                "mini-player notch (\(side)): under a panel of odd height held to whole points at the top stop, it is still flush there",
                PiPGesture.notch(for: odd, screens: [screen])?.frame.maxY == 875,
                "\(odd) \(String(describing: PiPGesture.notch(for: odd, screens: [screen])?.frame))")
        }

        let player = manager.miniPlayer
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab); manager.selectedTabID = previous }
        tab.webView.loadHTMLString(wideLayoutFixture, baseURL: URL(string: "https://www.youtube.com/watch?v=fixture"))
        await settle { (try? await tab.webView.evaluateJavaScript("v.play(), true")) as? Bool == true }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        player.toggle(tab)
        guard let panel = NSApp.windows.first(where: { !windows.contains(ObjectIdentifier($0)) && $0.level == .floating }),
            let display = panel.screen
        else { return record("mini-player notch: the player opens", false) }
        await settle { panel.alphaValue == 1 && player.isPlaying }
        func notch() -> PiPNotch? { NSApp.windows.lazy.compactMap { $0 as? PiPNotch }.first { $0.isVisible } }
        func time() async -> Double {
            (try? await tab.webView.evaluateJavaScript("document.querySelector('video').currentTime")) as? Double ?? 0
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func button(in e: NSObject, depth: Int = 0) -> NSObject? {
            if ax(e, "accessibilityLabel") as? String == "Show Mini Player" { return e }
            guard depth < 20 else { return nil }
            for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                if let found = button(in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        let visible = display.visibleFrame
        for onRight in [true, false] {
            let side = onRight ? "right" : "left"
            let off = NSPoint(x: onRight ? display.frame.maxX : display.frame.minX - panel.frame.width, y: visible.midY)
            guard !NSScreen.screens.contains(where: { $0.frame.intersects(NSRect(origin: off, size: panel.frame.size)) })
            else { continue }
            panel.setFrameOrigin(off)
            await settle { notch() != nil }
            let before = await time()
            try? await Task.sleep(for: .seconds(2))
            let after = await time()
            let shown = notch()?.frame ?? .zero
            record(
                "mini-player notch (\(side)): tucked, none of the panel shows and the notch sits flush on that side",
                !panel.frame.intersects(visible) && (onRight ? shown.maxX == visible.maxX : shown.minX == visible.minX)
                    && abs(shown.midY - panel.frame.midY) < 1, "panel \(panel.frame) notch \(shown) visible \(visible)")
            record("mini-player notch (\(side)): the video plays on while tucked", after - before > 1, "\(before) to \(after)")
            let half = PiPGesture.notchSize.height / 2
            if let handle = notch() {
                let rest = handle.outline(hovered: false).boundingRect
                handle.hovered = true
                let grown = handle.outline(hovered: true).boundingRect
                handle.hovered = false
                let bounds = CGRect(origin: .zero, size: handle.frame.size)
                record(
                    "mini-player notch (\(side)): hovered it is larger, still flush on the screen's side and inside its window",
                    grown.width > rest.width + 2 && grown.height > rest.height + 6 && abs(grown.midY - rest.midY) < 0.01
                        && abs(onRight ? grown.maxX - bounds.maxX : grown.minX) < 0.01 && (onRight ? rest.maxX == bounds.maxX : rest.minX == 0)
                        && bounds.insetBy(dx: -0.01, dy: -0.01).contains(grown), "rest \(rest) grown \(grown) window \(bounds)")
                let down = NSPoint(x: handle.frame.midX, y: handle.frame.midY), from = handle.frame.midY
                func slide(_ dy: CGFloat) -> Bool {
                    handle.pressed(from: down, midY: from, to: NSPoint(x: down.x + 2, y: down.y + dy))
                }
                var kept = slide(5000)
                let top = (panel.frame, handle.frame)
                kept = slide(-5000) && kept
                let bottom = (panel.frame, handle.frame)
                record(
                    "mini-player notch (\(side)): dragged along the side it stops at the visible frame's top and bottom, panel level",
                    kept && abs(top.1.midY - (visible.maxY - half)) < 1 && abs(top.0.midY - top.1.midY) < 1
                        && abs(bottom.1.midY - (visible.minY + half)) < 1 && abs(bottom.0.midY - bottom.1.midY) < 1,
                    "top \(top) bottom \(bottom) visible \(visible)")
                kept = slide(-120)
                record(
                    "mini-player notch (\(side)): dragged along the side it and the tucked panel move together, nothing comes out",
                    kept && abs(handle.frame.midY - (from - 120)) < 1 && abs(panel.frame.midY - (from - 120)) < 1
                        && !panel.frame.intersects(visible) && notch() === handle
                        && (onRight ? handle.frame.maxX == visible.maxX : handle.frame.minX == visible.minX),
                    "panel \(panel.frame) notch \(handle.frame) from \(from)")
            } else {
                record("mini-player notch (\(side)): the notch can be hovered and slid", false)
            }
            let slidTo = panel.frame.midY
            _ = notch()?.contentView.flatMap { button(in: $0) }?.perform(Selector(("accessibilityPerformPress")))
            // the spring's last tick would undo the next tuck: wait out 0.3 s of stillness
            var rest = NSRect.zero
            var still = 0
            await settle(.seconds(4)) {
                still = rest == panel.frame ? still + 1 : 0
                rest = panel.frame
                return still > 7 && visible.contains(rest) && notch() == nil
            }
            record(
                "mini-player notch (\(side)): a tap brings the panel back on screen and the notch goes",
                visible.contains(panel.frame) && notch() == nil, "panel \(panel.frame)")
            record(
                "mini-player notch (\(side)): after a slide the tap brings the panel out where the notch was left",
                abs(panel.frame.midY - slidTo) < 1 && abs(slidTo - (visible.midY + panel.frame.height / 2 - 120)) < 1,
                "panel \(panel.frame) slid to \(slidTo)")
        }
        panel.setFrameOrigin(NSPoint(x: display.frame.maxX, y: visible.midY))
        await settle { notch() != nil }
        let tucked = notch() != nil
        player.dismiss()
        await settle { !player.isActive && notch() == nil }
        record("mini-player notch: closing the player while tucked leaves no notch", tucked && notch() == nil, "tucked \(tucked)")
    }

    /// the panel grown past a site's wide-layout breakpoint still shows the video over its backdrop
    static func testMiniPlayerWideLayout(manager: TabManager) async {
        let player = manager.miniPlayer
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab); manager.selectedTabID = previous }
        tab.webView.loadHTMLString(wideLayoutFixture, baseURL: URL(string: "https://www.youtube.com/watch?v=fixture"))
        // Low Power Mode refuses autoplay without a user gesture, which app-run script carries
        await settle { (try? await tab.webView.evaluateJavaScript("v.play(), true")) as? Bool == true }
        await settle(.seconds(5)) {
            (try? await tab.webView.evaluateJavaScript("document.querySelector('video').currentTime > 0.3")) as? Bool == true
        }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        player.toggle(tab)
        guard let panel = NSApp.windows.first(where: { !windows.contains(ObjectIdentifier($0)) && $0.level == .floating })
        else { return record("mini-player: opens on a wide-layout page", false) }
        await settle { panel.alphaValue == 1 && player.isPlaying }
        let aspect = panel.contentAspectRatio.width / max(panel.contentAspectRatio.height, 1)
        var seen: [String] = []
        var shown = 0
        for width in [480.0, 1280, 640] {
            let area = panel.screen?.visibleFrame ?? .zero
            panel.setFrame(NSRect(x: area.minX, y: area.minY, width: width, height: (width / aspect).rounded()), display: true)
            try? await Task.sleep(for: .milliseconds(1500))
            let shot = try? await tab.webView.takeSnapshot(configuration: nil)
            var px: [UInt8] = [0, 0, 0, 0]
            if let cg = shot?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            { ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
            if px[1] > 100 { shown += 1 }
            seen.append("\(Int(panel.frame.width)) wide: rgb \(px[0]),\(px[1]),\(px[2])")
        }
        record(
            "mini-player: grown past YouTube's wide-layout breakpoint, the video still shows over the backdrop",
            shown == 3, seen.joined(separator: ", "))
        player.dismiss()
        await settle { !player.isActive }
    }

    /// a page shaped like YouTube's Shorts: one reel renderer moved between snap slots, its player's
    /// wrapper left 0px high with the video sized in px on resize alone, and the watch page's
    /// hidden player ahead of it. each reel plays a 9:16 canvas stream, painted every animation frame
    private static let shortsFixture = """
        <html><head><style>
        html, body { margin: 0; height: 100%; overflow: hidden; }
        #shorts-container { height: 100vh; overflow-y: scroll; scroll-snap-type: y mandatory; }
        .reel-video-in-sequence-new { height: 100vh; scroll-snap-align: start; display: flex; justify-content: center; }
        #shorts-player { position: relative; width: 56.25vh; height: 100vh; overflow: hidden; }
        .html5-video-container { position: relative; }
        .html5-main-video { position: absolute; }
        #watch { display: none; }
        </style></head><body>
        <ytd-watch-flexy id="watch"><div id="movie_player" class="html5-video-player">
        <div class="html5-video-container"><video class="html5-main-video"></video></div>
        <div class="ytp-caption-window-container"></div></div></ytd-watch-flexy>
        <ytd-shorts><div id="shorts-container"><div id="shorts-inner-container"></div></div>
        <div id="navigation-button-down"><button></button></div></ytd-shorts>
        <script>
        var box = document.getElementById('shorts-inner-container'), feed = document.getElementById('shorts-container');
        for (var i = 0; i < 6; i++) { var s = document.createElement('div'); s.className = 'reel-video-in-sequence-new'; s.id = String(i); box.appendChild(s); }
        var reel = document.createElement('ytd-reel-video-renderer');
        reel.innerHTML = '<div id="shorts-player" class="html5-video-player"><div class="html5-video-container">'
          + '<video class="html5-main-video" loop muted playsinline></video></div>'
          + '<div class="ytp-caption-window-container"><span>fixture caption</span></div></div>';
        var player = reel.querySelector('#shorts-player'), video = reel.querySelector('video'), at = 2;
        function tracks(label) { return function () { return { captions: { playerCaptionsTracklistRenderer: {
          captionTracks: [{ languageCode: 'xx', name: { simpleText: label } }] } } }; }; }
        player.getPlayerResponse = tracks('Shorts track');
        document.getElementById('movie_player').getPlayerResponse = tracks('Watch track');
        function size() { video.style.width = player.clientWidth + 'px'; video.style.height = player.clientHeight + 'px'; video.style.left = '0px'; video.style.top = '0px'; }
        addEventListener('resize', size);
        function show(n) {
          at = n; document.getElementById(String(n)).appendChild(reel); feed.scrollTop = reel.parentElement.offsetTop;
          var c = document.createElement('canvas'); c.width = 360; c.height = 640;
          var g = c.getContext('2d'), f = 0;
          var token = window.__draw = {};
          (function paint() { if (window.__draw !== token) return; g.fillStyle = 'hsl(' + (n * 60 + f++ % 60) + ',80%,50%)'; g.fillRect(0, 0, 360, 640); requestAnimationFrame(paint); })();
          video.srcObject = c.captureStream(30); video.play();
        }
        document.querySelector('#navigation-button-down button').onclick = function () { show(at + 1); };
        show(2); size();
        </script></body></html>
        """

    /// presented frames (requestVideoFrameCallback) and decoded / dropped ones, over `ms`
    static let videoFramesJS = """
        const vs = [...document.querySelectorAll('video')];
        const v = vs.find(x => !x.paused) || vs[0];
        if (!v) return null;
        let frames = 0, on = true;
        const q0 = v.getVideoPlaybackQuality();
        const cb = () => { if (!on) return; frames++; v.requestVideoFrameCallback(cb); };
        v.requestVideoFrameCallback(cb);
        await new Promise(r => setTimeout(r, ms));
        on = false;
        const q1 = v.getVideoPlaybackQuality();
        return { frames, decoded: q1.totalVideoFrames - q0.totalVideoFrames, dropped: q1.droppedVideoFrames - q0.droppedVideoFrames };
        """

    /// the playing video's box fills the viewport
    static let videoFillsJS = """
        (function () {
          var v = Array.prototype.find.call(document.querySelectorAll('video'), function (x) { return !x.paused; });
          if (!v) return false;
          var r = v.getBoundingClientRect();
          return Math.abs(r.width - innerWidth) < 2 && Math.abs(r.height - innerHeight) < 2;
        })()
        """

    /// Shorts in the panel: a fixture page shaped like YouTube's feed, then the live site
    static func testMiniPlayerShorts(manager: TabManager) async {
        let player = manager.miniPlayer
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab); manager.selectedTabID = previous }
        func js(_ s: String) async -> Any? { try? await tab.webView.evaluateJavaScript(s) }
        func fills() async -> Bool { await js(videoFillsJS) as? Bool == true }
        tab.webView.loadHTMLString(shortsFixture, baseURL: URL(string: "https://www.youtube.com/shorts/fixture"))
        // Low Power Mode refuses autoplay without a user gesture, which app-run script carries
        await settle { await js("video.play(), true") as? Bool == true }
        await settle(.seconds(5)) { await js("!document.querySelector('#shorts-player video').paused") as? Bool == true }

        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        player.toggle(tab)
        let panel = NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) && $0.level == .floating }
        await settle { panel?.alphaValue == 1 && player.isPlaying }
        await settle { await fills() }
        let aspect = panel.map { $0.contentAspectRatio.width / max($0.contentAspectRatio.height, 1) } ?? 0
        let filled = await fills()
        record(
            "mini-player: a Shorts reel fills a 9:16 panel", player.isShortForm && abs(aspect - 0.5625) < 0.01 && filled,
            "short-form \(player.isShortForm), aspect \(aspect)")

        let shown = try? await tab.webView.callAsyncJavaScript(videoFramesJS, arguments: ["ms": 2000], contentWorld: .page)
            as? [String: Any]
        let frames = shown?["frames"] as? Int ?? 0
        record("mini-player: a Shorts reel keeps presenting frames in the panel", frames >= 40, "\(frames) frames in 2s of a 30fps stream")

        let steppedAt = ContinuousClock.now
        player.stepShort(1)
        try? await Task.sleep(for: .milliseconds(100))
        await settle(.seconds(4)) { !player.switchingShort }
        let took = ContinuousClock.now - steppedAt
        let onNext = await js("document.querySelector('ytd-reel-video-renderer').parentElement.id") as? String
        let nextFills = await fills()
        record(
            "mini-player: the next short fills the panel too", onNext == "3" && nextFills && tab.webView.alphaValue == 1,
            "reel in slot \(onNext ?? "none"), step took \(took)")

        player.playPause()
        await settle { !player.isPlaying }
        let paused = await js("document.querySelector('#shorts-player video').paused") as? Bool == true
        player.toggleMute()
        await settle { await js("!document.querySelector('#shorts-player video').muted") as? Bool == true }
        let unmuted = await js("!document.querySelector('#shorts-player video').muted") as? Bool == true
        player.playPause()
        await settle { player.isPlaying }
        record("mini-player: play, pause and mute drive the reel that is showing", paused && unmuted && player.isPlaying)

        let caption = await js("window.__artemisPip.caption()") as? String
        let tracks = (await js("window.__artemisPip.ccList().map(function (t) { return t.label; }).join()")) as? String
        record(
            "mini-player: a short's captions come from its own player, not the watch page's hidden one",
            caption == "fixture caption" && tracks == "Shorts track", "\(caption ?? "nil") / \(tracks ?? "nil")")

        player.returnToBrowser()
        await settle { !player.isActive }
        try? await Task.sleep(for: .milliseconds(200))
        let kept = await js("feed.scrollTop === reel.parentElement.offsetTop && reel.parentElement.id === '3'") as? Bool == true
        record("mini-player: handing a Shorts feed back leaves it scrolled to the reel it showed", kept,
            "\((await js("feed.scrollTop + ' of ' + reel.parentElement.offsetTop")) as? String ?? "?")")
    }
}
#endif
