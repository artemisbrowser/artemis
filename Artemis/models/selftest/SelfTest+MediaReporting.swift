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
        tab.setFramePlaying(true, audible: false, frame: "https://a.example/frame")
        record("media: a playing frame marks the tab playing", tab.isPlayingMediaContent)
        tab.setFramePlaying(true, audible: false, frame: "https://b.example/frame")
        tab.setFramePlaying(false, audible: false, frame: "https://a.example/frame")
        record("media: still playing while another frame plays", tab.isPlayingMediaContent)
        tab.setFramePlaying(false, audible: false, frame: "https://b.example/frame")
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

    /// the sidebar's speaker, read from the row's spoken state, over our own pages: only sound shows it
    static func testSpeakerSymbol(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            tab.setMuted(false)
            manager.close(tab)
            manager.selectedTabID = previous
        }
        await load(tab, html: "<html><head><title>Speaker Check</title></head><body></body></html>")
        await settle { (try? await tab.webView.evaluateJavaScript("window.__artemisMediaInstalled")) as? Bool == true }
        /// the row's spoken state, which says "playing audio" exactly while its speaker shows unmuted
        func row() -> String {
            func value(_ e: NSObject, _ depth: Int = 0) -> String? {
                guard depth < 80 else { return nil }
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                if ax("accessibilityLabel") as? String == "Speaker Check", let said = ax("accessibilityValue").map({ "\($0)" }) {
                    return said
                }
                guard !(e is WKWebView) else { return nil }
                return (ax("accessibilityChildren") as? [Any] ?? []).lazy.compactMap { $0 as? NSObject }.compactMap { value($0, depth + 1) }.first
            }
            return BrowserWindows.shared.window(of: manager).flatMap { value($0) } ?? "no row"
        }
        /// plays what `script` leaves in `els`, then waits past the reporter's coalescing
        func play(_ script: String, arguments: [String: Any] = [:]) async -> String {
            let started = (try? await tab.webView.callAsyncJavaScript(
                silentLoop + " a.remove(); var wav = a.src, els = [];" + script
                    + " try { for (const m of els) { document.body.appendChild(m); await Promise.race([m.play(), new Promise((_, no) => setTimeout(() => no(new Error('play hung')), 5000))]); } return 'ok'; } catch (e) { return String(e); }",
                arguments: arguments, contentWorld: .page)) as? String ?? "no answer"
            await settle { tab.isPlayingMediaContent }
            try? await Task.sleep(for: .milliseconds(600))
            return started
        }
        func stop() async {
            _ = try? await tab.webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(m => { m.pause(); m.remove(); }); true")
            await settle { !tab.isPlayingMediaContent }
        }
        let paint = """
             var c = document.createElement('canvas'); c.width = c.height = 16; var g = c.getContext('2d');
             setInterval(function(){ g.fillStyle = 'hsl(' + (Date.now() % 360) + ',80%,50%)'; g.fillRect(0, 0, 16, 16); }, 50);
             function video(){ var v = document.createElement('video'); v.loop = true; v.playsInline = true; els.push(v); return v; }
            """

        // a file with a picture and no sound, and a canvas stream with no audio track
        let file = await silentVideo()?.base64EncodedString() ?? ""
        let silent = await play(paint + """
             video().src = URL.createObjectURL(new Blob([Uint8Array.from(atob(b64), ch => ch.charCodeAt(0))], {type: 'video/mp4'}));
             video().srcObject = c.captureStream(15);
            """, arguments: ["b64": file])
        let silentRow = row()
        record(
            "speaker: a video with no audio track, playing, shows no speaker",
            !file.isEmpty && silent == "ok" && tab.isPlayingMediaContent && !silentRow.contains("playing audio"),
            "\(silent); playing \(tab.isPlayingMediaContent); row: \(silentRow)")
        await stop()

        // a video with sound, muted by its attribute, and another at volume 0
        let muted = await play(paint + " var m = video(); m.muted = true; m.src = wav; var q = video(); q.volume = 0; q.src = wav;")
        let mutedRow = row()
        record(
            "speaker: a muted video and one at volume 0, playing, show no speaker",
            muted == "ok" && tab.isPlayingMediaContent && !mutedRow.contains("playing audio"),
            "\(muted); playing \(tab.isPlayingMediaContent); row: \(mutedRow)")
        await stop()

        // a video with sound, and a stream with a picture and an audio track
        let loud = await play(paint + """
             video().src = wav;
             var ctx = new AudioContext(), out = ctx.createMediaStreamDestination(), tone = ctx.createOscillator(), quiet = ctx.createGain();
             quiet.gain.value = 0; tone.connect(quiet); quiet.connect(out); tone.start();
             video().srcObject = new MediaStream(c.captureStream(15).getVideoTracks().concat(out.stream.getAudioTracks()));
            """)
        let loudRow = row()
        record(
            "speaker: an unmuted video with sound, playing, shows the speaker",
            loud == "ok" && loudRow.contains("playing audio"), "\(loud); row: \(loudRow)")

        // the tab's own mute leaves the page audible, so the speaker stays, struck through, to unmute it
        tab.setMuted(true)
        try? await Task.sleep(for: .milliseconds(600))
        let mutedTabRow = row()
        record(
            "speaker: a tab muted by the user while audible keeps its muted speaker",
            tab.isMuted && tab.isAudible && mutedTabRow.contains("muted"), "audible \(tab.isAudible); row: \(mutedTabRow)")
        tab.setMuted(false)

        // the model and the row are timed apart, so a late pause report and a row slow to redraw read differently
        _ = try? await tab.webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(m => m.pause()); true")
        let paused = ContinuousClock.now
        func elapsed() -> Int { Int((ContinuousClock.now - paused) / .milliseconds(1)) }
        await settle(.seconds(5)) { !tab.isPlayingMediaContent && !tab.isAudible }
        let modelAt = elapsed()
        await settle(.seconds(3)) { !row().contains("playing audio") }
        let rowAt = elapsed()
        let pausedRow = row()
        record(
            "speaker: pausing it takes the speaker away",
            !tab.isPlayingMediaContent && !tab.isAudible && !pausedRow.contains("playing audio"),
            "playing \(tab.isPlayingMediaContent), audible \(tab.isAudible) at \(modelAt) ms; row at \(rowAt) ms: \(pausedRow)")
        await stop()
    }

    /// a one-second 64-point H.264 MP4 with a picture and no audio track
    private static func silentVideo() async -> Data? {
        let file = FileManager.default.temporaryDirectory.appending(path: "speaker-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let frames = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
            ])
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<15 {
            while !input.isReadyForMoreMediaData && writer.status == .writing { try? await Task.sleep(for: .milliseconds(10)) }
            var buffer: CVPixelBuffer?
            guard let pool = frames.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(frame * 16), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try? Data(contentsOf: file)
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
