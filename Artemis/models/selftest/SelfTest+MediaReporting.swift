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
    static func testMediaReporting(manager: TabManager) async {
        // a real tab, so the shared user-content controller's reporter is in play
        // selected, so boxes have a size to measure
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }

        // a silent generated tone: muted, so it autoplays without a gesture, the case the
        // SPI would miss
        let html = """
            <html><body><video id=v autoplay muted loop playsinline
              src="data:video/mp4;base64,"></video>
            <script>
              const ctx = new (window.AudioContext||window.webkitAudioContext)();
              const a = document.createElement('audio');
              a.muted = true; a.loop = true; a.autoplay = true;
              a.src = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAESsAABErAAABAAgAZGF0YQAAAAA=';
              document.body.appendChild(a);
              a.play().catch(()=>{});
            </script></body></html>
            """
        await load(tab, html: html)
        await settle {
            (try? await tab.webView.evaluateJavaScript("window.__artemisMediaInstalled")) as? Bool
                == true
        }
        record(
            "media: reporter script is installed",
            (try? await tab.webView.evaluateJavaScript("window.__artemisMediaInstalled")) as? Bool == true)
        record(
            "media: Now Playing command bridge is installed",
            (try? await tab.webView.evaluateJavaScript("typeof window.__artemisMedia")) as? String
                == "function")

        // a Shorts swipe changes the url in place: the pause after it must still clear the tab
        let swipe = silentLoop + " window.__swipeAudio = a; await a.play(); return true;"
        let started = (try? await tab.webView.callAsyncJavaScript(swipe, contentWorld: .page)) as? Bool == true
        await settle { tab.isPlayingMediaContent && tab.media?.isPlaying == true }
        let playing = tab.isPlayingMediaContent && tab.media?.isPlaying == true
        _ = try? await tab.webView.evaluateJavaScript(
            "history.pushState({}, '', '/shorts/next'); window.__swipeAudio.pause(); true")
        await settle { !tab.isPlayingMediaContent && tab.media?.isPlaying != true }
        record(
            "media: a pause after a same-page url change clears the speaker and the bar",
            started && playing && !tab.isPlayingMediaContent && tab.media?.isPlaying != true,
            "started=\(started) playing=\(playing) now=\(tab.isPlayingMediaContent) bar=\(String(describing: tab.media?.isPlaying))")
        _ = try? await tab.webView.evaluateJavaScript("window.__swipeAudio.remove(); true")

        // drive the state machine directly too, so the tab-level aggregation is
        // covered even if autoplay is refused by policy
        tab.setFramePlaying(true, frame: "https://a.example/frame")
        record("media: a playing frame marks the tab playing", tab.isPlayingMediaContent)
        tab.setFramePlaying(true, frame: "https://b.example/frame")
        tab.setFramePlaying(false, frame: "https://a.example/frame")
        record("media: still playing while another frame plays", tab.isPlayingMediaContent)
        tab.setFramePlaying(false, frame: "https://b.example/frame")
        record("media: clears when the last frame stops", !tab.isPlayingMediaContent)

        // a page no window's manager lists still reaches its own tab
        // WebKit plays media only in a window, so it gets an off-screen one of its own
        let loose = BrowserTab()
        let stage = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 320, height: 240), styleMask: .borderless,
            backing: .buffered, defer: false)
        stage.isReleasedWhenClosed = false
        stage.contentView = loose.webView
        stage.orderBack(nil)
        defer { stage.close() }
        await load(loose, html: "<html><body></body></html>")
        // a windowless page may never settle play()'s promise, so it is not awaited
        _ = try? await loose.webView.callAsyncJavaScript(
            silentLoop + " window.__looseAudio = a; a.play().catch(() => {}); return true;", contentWorld: .page)
        await settle { loose.isPlayingMediaContent }
        let looseStarted = (try? await loose.webView.evaluateJavaScript("window.__looseAudio.currentTime > 0")) as? Bool == true
        if looseStarted {
            record("media: a tab outside every window still hears its page play", loose.isPlayingMediaContent)
        } else {
            note("media: a tab outside every window couldn't start playback, so its check was skipped")
        }
        loose.retire()
    }

    /// page script leaving `a`, a looping silent WAV in the page, not yet playing
    static let silentLoop = """
            var n = 8000, b = new Uint8Array(44 + n), d = new DataView(b.buffer);
            [[0,'RIFF'],[8,'WAVEfmt '],[36,'data']].forEach(function(p){
              for (var i = 0; i < p[1].length; i++) b[p[0] + i] = p[1].charCodeAt(i); });
            d.setUint32(4, 36 + n, true); d.setUint32(16, 16, true); d.setUint16(20, 1, true);
            d.setUint16(22, 1, true); d.setUint32(24, 8000, true); d.setUint32(28, 8000, true);
            d.setUint16(32, 1, true); d.setUint16(34, 8, true); d.setUint32(40, n, true);
            b.fill(128, 44);
            var a = document.createElement('audio');
            a.loop = true; a.src = URL.createObjectURL(new Blob([b], {type: 'audio/wav'}));
            document.body.appendChild(a);
            """
}
#endif
