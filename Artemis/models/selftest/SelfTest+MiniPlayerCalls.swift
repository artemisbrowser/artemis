// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// how often the mini-player calls into a YouTube-profiled page, counting every `__artemisPip` function
    static func testMiniPlayerCalls(manager: TabManager) async {
        let player = manager.miniPlayer
        let host = "youtube.com.selftest.example"
        let captionsKey = "pipCustomCaptions"
        let savedCaptions = UserDefaults.standard.object(forKey: captionsKey)
        UserDefaults.standard.set(true, forKey: captionsKey)
        let counter = """
            <script>
            window.__calls = {};
            setInterval(function () {
              var p = window.__artemisPip;
              if (!p || p.__counted) return;
              Object.keys(p).forEach(function (k) {
                var f = p[k]; if (typeof f !== 'function') return;
                p[k] = function () { window.__calls[k] = (window.__calls[k] || 0) + 1; return f.apply(this, arguments); };
              });
              p.__counted = true;
            }, 20);
            </script>
            """
        if player.isActive { player.dismiss() }
        let tab = manager.newTab(url: nil, select: false)
        await load(tab, html: wideLayoutFixture.replacingOccurrences(of: "</body>", with: counter + "</body>"), at: "https://\(host)/watch")
        defer {
            player.dismiss()
            manager.close(tab)
            PiPSiteButtons.forget(host: host)
            UserDefaults.standard.set(savedCaptions, forKey: captionsKey)
        }
        func js(_ source: String) async -> Any? { try? await tab.webView.evaluateJavaScript(source) }
        func calls() async -> [String: Double]? {
            await js("Object.assign({ __at: performance.now() }, window.__calls)") as? [String: Double]
        }
        var open: Bool { player.isActive && player.tab === tab }
        /// per-second rates over 5 s of the page's own clock; nil when a read failed or the player left
        func rates(_ label: String) async -> (line: String, total: Double, by: [String: Double])? {
            guard let start = await calls(), open else { return nil }
            try? await Task.sleep(for: .seconds(5))
            guard let end = await calls(), open, let a = start["__at"], let b = end["__at"], b > a else { return nil }
            var by: [String: Double] = [:]
            for (k, v) in end where k != "__at" { by[k] = (v - (start[k] ?? 0)) * 1000 / (b - a) }
            let total = by.values.reduce(0, +)
            let parts = by.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.1f", $0.value))" }
            return ("\(label): \(String(format: "%.1f", total))/s (\(parts.joined(separator: ", ")))", total, by)
        }
        player.toggle(tab)
        await settle(.seconds(5)) {
            guard open else { return false }
            return (await calls()?["state"] ?? 0) > 0
        }
        guard open else { return record("mini-player calls: the mini-player opens on the fixture", false) }
        _ = await js("void document.querySelector('video').play()")
        // past the caption list's start-up reads, 7 at 0.5 s apart
        try? await Task.sleep(for: .seconds(4))
        let playing = await rates("playing")
        _ = await js("void document.querySelector('video').pause()")
        try? await Task.sleep(for: .seconds(1))
        let paused = await rates("paused")
        let polled = [playing, paused].allSatisfy { ($0?.by["state"] ?? 0) >= 3 }
        record(
            "mini-player calls: with captions off, the page is asked at most 4 times a second, playing or paused",
            polled && [playing, paused].allSatisfy { ($0?.total ?? .infinity) <= 4.5 },
            "\(playing?.line ?? "playing: no reading") | \(paused?.line ?? "paused: no reading")")

        let text = "selftest caption"
        _ = await js("""
            var d = document.createElement('div'); d.className = 'ytp-caption-window-container';
            d.textContent = '\(text)'; document.getElementById('movie_player').appendChild(d); void 0
            """)
        await settle(.seconds(3)) { player.captionText == text }
        let shown = await rates("captions on")
        let hidden = await js("document.querySelector('.ytp-caption-window-container').style.opacity") as? String
        record(
            "mini-player calls: captions the site draws still show in ours, its own hidden, read several times a second",
            player.captionText == text && hidden == "0" && (shown?.by["caption"] ?? 0) >= 5,
            "\(shown?.line ?? "captions on: no reading"), ours \"\(player.captionText)\", the site's opacity \(hidden ?? "nil")")
    }
}
#endif
