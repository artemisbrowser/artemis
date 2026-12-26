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
    /// the mini-player leaves no incognito trace in its button catalog, never shows a locked
    /// space's page, keeps its tab out of the archive, goes when its page does, and lifts
    /// a video out of whatever its page wraps it in
    static func testMiniPlayer(manager: TabManager) async {
        testMiniPlayerGestures()
        if let visible = NSScreen.main?.visibleFrame {
            let panel = NSPanel(
                contentRect: NSRect(x: visible.midX, y: visible.midY, width: 240, height: 135),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.alphaValue = 0.01
            panel.orderFrontRegardless()
            let motion = PanelMotion()
            let tuck = NSRect(x: (NSScreen.main?.frame.maxX ?? visible.maxX), y: visible.midY.rounded(), width: 240, height: 135)
            motion.animate(panel, to: tuck, velocity: 2)
            await settle(.seconds(3)) { !motion.isRunning }
            record("mini-player: a tucked panel settles where it was thrown, not back on screen",
                abs(panel.frame.minX - tuck.minX) < 1 && abs(panel.frame.minY - tuck.minY) < 1, "\(panel.frame) vs \(tuck)")
            panel.close()
        }
        let player = manager.miniPlayer
        let host = "selftest.example"
        let page = "<html><body><video></video><button>Skip Recap</button><button>Selftest Only</button></body></html>"
        defer { PiPSiteButtons.forget(host: host) }

        let incognito = makeIncognito(from: manager)
        guard let ghost = incognito.currentSpace.tabs.first else {
            record("mini-player: an incognito window has a tab", false)
            return
        }
        await load(ghost, html: page)
        PiPSiteButtons.setAllowed(true, host: host, label: "Skip Recap")
        player.toggle(ghost)
        await settle { player.pageButtons == ["Skip Recap"] }
        record("mini-player: an incognito page still shows its allowed pills", player.pageButtons == ["Skip Recap"],
            "\(player.pageButtons)")
        record("mini-player: an incognito page's buttons are never catalogued",
            PiPSiteButtons.all()[host]?["Selftest Only"] == nil)
        let wasOpen = player.isActive
        incognito.windowWillClose()
        record("mini-player: closing an incognito window closes it", wasOpen && !player.isActive)

        // a space asking for Touch ID relocks when Artemis resigns active
        let locking = makeIncognito(from: manager)
        let lockingWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        lockingWindow.isReleasedWhenClosed = false
        BrowserWindows.shared.register(locking, for: lockingWindow)
        if let tab = locking.currentSpace.tabs.first {
            SpaceLock.shared.requireUnlock(for: locking.currentSpace)
            await load(tab, html: page)
            player.toggle(tab)
            let opened = player.isActive
            locking.peek(URL(string: "about:blank")!)
            tab.webView.isInspectable = true
            let unlocked = manager.spaces.filter { $0.requiresUnlock && !SpaceLock.shared.isLocked($0) }
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            await settle { !player.isActive }
            for space in unlocked { SpaceLock.shared.requireUnlock(for: space) }
            record("mini-player: relocking a space closes its page's mini-player", opened && !player.isActive)
            record(
                "lock: relocking closes the window's Peek and stops its pages being inspectable",
                locking.peekTab == nil && !tab.webView.isInspectable)
            record(
                "lock: a locked page offers no menu or command-bar tab",
                locking.unlockedContentTab == nil && locking.selectedTab != nil)
            player.toggle(tab)
            record("mini-player: a locked space's page can't open it", !player.isActive)
            player.dismiss()
        }
        lockingWindow.close()

        let profile = manager.currentProfile
        let hours = profile.archiveAfterHours
        profile.archiveAfterHours = 1
        let watched = manager.newTab(url: nil, select: false)
        await load(watched, html: page)
        player.toggle(watched)
        let watching = player.isActive
        watched.lastAccessed = .distantPast
        let kept = { player.isActive && manager.currentSpace.tabs.contains { $0 === watched } }
        manager.archiveStaleTabs()
        profile.archiveAfterHours = hours
        record("mini-player: the stale-tab sweep keeps its tab", watching && kept())
        manager.clearTodayTabs()
        record("mini-player: ⌘⇧K keeps its tab", watching && kept())
        manager.close(watched)

        let tab = manager.newTab(url: nil, select: false)
        await load(tab, html: page)
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        player.toggle(tab)
        var opened = player.isActive
        // as if its ✕ were hovered: a closed window's controls never report the pointer leaving
        let panel = NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) && $0.level == .floating }
        if let panel {
            await settle { !player.controlsFrame.isEmpty }
            let bar = player.controlsFrame
            let height = panel.contentView?.bounds.height ?? 0
            record(
                "mini-player: its bottom bar reports its frame, so a press on the sliders never drags the panel",
                !bar.isEmpty && bar.maxY > height - 40 && bar.maxY <= height + 1,
                "bar \(bar) in a panel \(Int(height)) high")
            player.captionMenuOpen = true
            await settle { panel.childWindows?.first?.alphaValue == 1 }
            let menu = panel.childWindows?.first
            record(
                "mini-player: the caption menu opens in its own window over the panel, so it can spill past it",
                menu.map { $0.alphaValue == 1 && $0.frame.width == 210 && $0.frame.height > 40 } == true,
                "\(String(describing: menu?.frame)) over \(panel.frame)")
            player.captionMenuOpen = false
            record("mini-player: closing the caption menu takes its window down",
                panel.childWindows?.isEmpty != false && menu?.isVisible == false)
            let tips = manager.tooltipState
            let close = TooltipState.Active(
                id: UUID(), text: "Close Mini-Player", keys: [], anchor: .zero, cursor: .zero, style: .cursor,
                windowNumber: panel.windowNumber)
            tips.show(close)
            let shown = tips.active == close
            player.dismiss()
            let dropped = tips.active == nil
            tips.show(close)
            record(
                "mini-player: closing it takes its button's tooltip down, and a dwell ending later shows none",
                shown && dropped && tips.active == nil, "shown \(shown) dropped \(dropped)")
            player.toggle(tab)
            opened = player.isActive
        } else {
            record("mini-player: opening it puts up its panel", false)
        }
        manager.close(tab)
        record(
            "mini-player: closing its tab closes it", opened && !player.isActive,
            opened ? "" : "it wasn't open when its tab closed")

        // a pin closing to dormant swaps in a fresh web view
        let pin = manager.newTab(url: nil, select: false)
        await load(pin, html: page)
        manager.togglePin(pin)
        player.toggle(pin)
        let pinOpened = player.isActive
        manager.closeAndKeepPinned(pin)
        await settle { !player.isActive }
        record("mini-player: a pin closing to dormant closes it",
            pinOpened && !player.isActive && !pin.isMiniPlayerActive)
        manager.close(pin)

        func holds(_ tab: BrowserTab, _ js: String) async -> Bool {
            (try? await tab.webView.evaluateJavaScript(js)) as? Bool == true
        }

        // a fixed, transformed, z-index:4 dialog under a z-index:5 overlay: the isolated
        // video must still take the centre from both, and from our backdrop
        let dialog = manager.newTab(url: nil, select: false)
        await load(dialog, html: """
            <html><body>
            <div style="position:fixed;top:20px;left:20px;z-index:4;transform:translateY(0)">
            <video width=160 height=90></video></div>
            <div style="position:fixed;inset:0;z-index:5"></div>
            </body></html>
            """)
        let onTop = """
            (function () {
              var bg = document.getElementById('__artemis_pip_bg');
              if (bg) bg.style.pointerEvents = 'auto';
              var hit = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
              if (bg) bg.style.pointerEvents = 'none';
              return !!hit && document.querySelector('video').contains(hit);
            })()
            """
        player.toggle(dialog)
        await settle { await holds(dialog, onTop) }
        let shown = await holds(dialog, onTop)
        record("mini-player: a video in a fixed, transformed dialog shows above the page", player.isActive && shown)
        player.dismiss()
        let restored = "(function () { var v = document.querySelector('video'); return !v.hasAttribute('popover') && !v.getAttribute('style'); })()"
        await settle { await holds(dialog, restored) }
        record("mini-player: closing it leaves the dialog's video as it was", await holds(dialog, restored))
        manager.close(dialog)

        // a direct media url opens WebKit's media document: a lone <video>, no <head>,
        // styled !important from the video's shadow root
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent("miniplayer-\(UUID().uuidString).wav")
        try? Data(base64Encoded: "UklGRiQAAABXQVZFZm10IBAAAAABAAEAESsAABErAAABAAgAZGF0YQAAAAA=")?.write(to: clip)
        defer { try? FileManager.default.removeItem(at: clip) }
        let media = manager.newTab(url: nil, select: false)
        await loadRemote(media, clip.absoluteString)
        let fills = """
            (function () {
              var r = document.querySelector('video').getBoundingClientRect();
              return !document.head && Math.abs(r.width - innerWidth) < 1 && Math.abs(r.height - innerHeight) < 1;
            })()
            """
        player.toggle(media)
        await settle {
            guard player.isActive else { return true }
            return await holds(media, fills)
        }
        let filled = await holds(media, fills)
        record("mini-player: a bare media document fills the panel", player.isActive && filled)
        player.dismiss()
        let ownStyles =
            "(v => v.classList.contains('media-document') && v.controls)(document.querySelector('video'))"
        await settle { await holds(media, ownStyles) }
        record(
            "mini-player: closing it gives the media document its own styles and controls back",
            await holds(media, ownStyles))
        manager.close(media)
        // the first list install reloads open tabs, which swaps a fixture for the live site
        await ContentBlocker.shared.waitForIdle()
        for _ in 0..<40 where ContentBlocker.shared.isUpdating {
            try? await Task.sleep(for: .milliseconds(250))
        }
        await testMiniPlayerWideLayout(manager: manager)
        await testMiniPlayerShorts(manager: manager)
        await testMiniPlayerHostileState(manager: manager)
    }

    /// a page that replaces `__artemisPip` with absurd numbers gets a bounded clock and volume and an unchanged panel shape
    static func testMiniPlayerHostileState(manager: TabManager) async {
        let player = manager.miniPlayer
        let tab = manager.newTab(url: nil, select: false)
        await load(tab, html: """
            <html><body><video></video><script>
            window.__artemisPip = { apply: () => true, remove() {}, pause() {}, buttons: () => [],
              caption: () => '', ccList: () => [], setCaptionRender() {},
              seek() {}, state: () => ({ playing: true, duration: window.long ?? 1e300, current: 1e300,
                volume: window.loud ?? 1e300, w: 1e308, h: 1e-308 }) };
            </script></body></html>
            """)
        player.toggle(tab)
        await settle(.seconds(3)) { player.duration != 0 }
        record(
            "mini-player: a page's absurd duration and size stay bounded",
            player.isActive && player.duration.isFinite && player.duration <= 1e7 && player.currentTime <= 1e7,
            "active \(player.isActive) duration \(player.duration) current \(player.currentTime)")
        var volumes: [Double] = []
        for (loud, bounded) in [("1e300", 1.0), ("-1e300", 0), ("0.5", 0.5), ("NaN", 0.5), ("-Infinity", 0.5)] {
            _ = try? await tab.webView.evaluateJavaScript("window.loud = \(loud); 0")
            await settle(.seconds(3)) { player.volume == bounded }
            // two more readings, at four a second
            try? await Task.sleep(for: .milliseconds(600))
            volumes.append(player.volume)
        }
        record("mini-player: a page's absurd volume stays between silent and full", volumes == [1, 0, 0.5, 0.5, 0.5], "\(volumes)")
        let symbols = [10, 90, 10.5, -10, 1e300, -1e300, .infinity, .nan].map { MiniPlayerChrome.skipSymbol(forward: true, seconds: $0) }
        record(
            "mini-player: skip buttons spell the intervals that have a symbol, and any other number is a plain arrow",
            symbols == ["goforward.10", "goforward.90"] + Array(repeating: "goforward", count: 6), symbols.joined(separator: " "))
        // no length, as in a live stream, so nothing but the interval bounds the jump
        _ = try? await tab.webView.evaluateJavaScript("window.long = 0; 0")
        await settle(.seconds(3)) { player.duration == 0 }
        let interval = UserDefaults.standard.object(forKey: MiniPlayer.skipSecondsKey)
        UserDefaults.standard.set(1e300, forKey: MiniPlayer.skipSecondsKey)
        player.skip(1)
        let jumped = player.currentTime
        UserDefaults.standard.set(interval, forKey: MiniPlayer.skipSecondsKey)
        record(
            "mini-player: a stored skip interval past any video's length still jumps a bounded time",
            player.duration == 0 && jumped <= 2e7, "\(jumped)")
        player.dismiss()
        manager.close(tab)
    }

    /// a YouTube-shaped watch page that, past 1000px wide, moves the player into its column layout
    /// and names it for view transitions, as youtube.com does. the video plays a green canvas stream
    static let wideLayoutFixture = """
        <html><head><style>html, body { margin: 0; background: #fff; }
        #player-container { position: absolute; top: 0; left: 0; width: 640px; height: 360px; }
        @media (min-width: 1000px) { #player-container { view-transition-name: player-resize; } }
        #player { position: relative; } #below { position: relative; height: 2000px; }
        #movie_player, .html5-video-container { position: relative; width: 100%; height: 100%; }
        video { position: absolute; width: 640px; height: 360px; }</style></head><body>
        <div id="full-bleed"></div><div id="columns"><div id="player"></div><div id="below">below</div></div>
        <div id="player-container"><div id="movie_player" class="html5-video-player"><div class="html5-video-container">
        <video class="html5-main-video" muted playsinline></video></div></div></div>
        <script>
        var c = document.createElement('canvas'); c.width = 640; c.height = 360;
        var g = c.getContext('2d'); setInterval(function () { g.fillStyle = 'rgb(0,200,0)'; g.fillRect(0, 0, 640, 360); }, 33);
        var v = document.querySelector('video'); v.srcObject = c.captureStream(30); v.play();
        function place() { document.getElementById(innerWidth >= 1000 ? 'player' : 'full-bleed').appendChild(document.getElementById('player-container')); }
        addEventListener('resize', place); place();
        </script></body></html>
        """
}
#endif
