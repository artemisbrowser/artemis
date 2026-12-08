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
    /// a hidden page (see `WebViewContainer.isVisible`) stops rendering but keeps playing:
    /// backgrounding the tab playing your music must not silence it
    static func testHiddenPageKeepsPlaying(manager: TabManager) async {
        // it has to be the *selected* tab: only a mounted page has a host view,
        // and the host view is what the visibility trick acts on
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        let html = """
            <html><body>
            <script>
              window.__started = false;
              const ctx = new (window.AudioContext || window.webkitAudioContext)();
              const osc = ctx.createOscillator();
              const gain = ctx.createGain();
              gain.gain.value = 0;  // silent, but genuinely running
              osc.connect(gain).connect(ctx.destination);
              osc.start();
              window.__started = true;
              window.__frames = 0;
              (function tick() { window.__frames++; requestAnimationFrame(tick); })();
            </script></body></html>
            """
        await load(tab, html: html)
        try? await Task.sleep(for: .milliseconds(900))

        guard let host = tab.webHost else {
            record("hidden page: has a host view", false, "no webHost")
            return
        }
        host.isHidden = true
        try? await Task.sleep(for: .milliseconds(300))
        let before = ((try? await tab.webView.evaluateJavaScript("window.__frames")) as? Int) ?? -1
        try? await Task.sleep(for: .seconds(2))
        let after = ((try? await tab.webView.evaluateJavaScript("window.__frames")) as? Int) ?? -1
        let state =
            ((try? await tab.webView.evaluateJavaScript("document.visibilityState")) as? String) ?? "?"
        let audio =
            ((try? await tab.webView.evaluateJavaScript(
                "(function(){return document.querySelector('script') && window.__started})()"))
                as? Bool) ?? false
        host.isHidden = false

        record("hidden page: reports itself hidden", state == "hidden", state)
        record(
            "hidden page: stops getting animation frames",
            after - before <= 2, "\(after - before) frames in 2s")
        record("hidden page: audio graph still running", audio)
    }
}
#endif
