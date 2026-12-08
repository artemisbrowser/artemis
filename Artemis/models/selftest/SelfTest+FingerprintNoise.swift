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
    /// fingerprint noise is stable within one site in a session and differs between
    /// sites; both checked against live pages
    static func testFingerprintNoise(manager: TabManager) async {
        let key = "_shouldAllowUserInstalledFonts"
        let prefs = WKPreferences()
        FingerprintNoise.hideInstalledFonts(from: prefs, true)
        let hidden = prefs.spiValue(forKey: key) as? Bool
        FingerprintNoise.hideInstalledFonts(from: prefs, false)
        let shown = prefs.spiValue(forKey: key) as? Bool
        let tab = BrowserTab.defaultConfiguration().preferences.spiValue(forKey: key) as? Bool
        let extensionPage = WebExtensionRuntime.controller(for: Profile.defaultID).configuration.webViewConfiguration?
            .preferences.spiValue(forKey: key) as? Bool
        record(
            "fingerprint defence: installed fonts are hidden from pages with it on, shown with it off, and tabs and extension pages follow the setting",
            hidden == false && shown == true && tab == !FingerprintNoise.isEnabled && extensionPage == tab,
            "\(String(describing: hidden)) \(String(describing: shown)) \(String(describing: tab)) \(String(describing: extensionPage))")
        guard FingerprintNoise.isEnabled else {
            note("fingerprint noise: switched off, skipping")
            return
        }
        func noise(isPrivate: Bool) -> String? {
            SharedWebContent.userContentController(for: Profile.defaultID, isPrivate: isPrivate).userScripts
                .first { $0.source.contains("37445") }?.source
        }
        let profileNoise = noise(isPrivate: false)
        let privateNoise = noise(isPrivate: true)
        record("fingerprint noise: the script is installed at document start", profileNoise != nil)
        record(
            "fingerprint noise: a profile and its incognito pages draw their own seeds",
            privateNoise != nil && privateNoise != profileNoise)

        // a canvas filled with one flat colour: every pixel identical unless
        // something perturbed it
        let html = """
            <html><body><canvas id=c width=64 height=64></canvas><script>
              const c = document.getElementById('c');
              const x = c.getContext('2d');
              x.fillStyle = '#3366cc';
              x.fillRect(0, 0, 64, 64);
              window.__read = () => c.toDataURL();
              window.__uniform = () => {
                const d = x.getImageData(0, 0, 64, 64).data;
                for (let i = 4; i < d.length; i++) if (d[i] !== d[i % 4]) return false;
                return true;
              };
              window.__pixel = () => {
                const one = document.createElement('canvas');
                one.width = one.height = 1;
                const white = one.getContext('2d');
                white.fillStyle = '#fff';
                white.fillRect(0, 0, 1, 1);
                return [...white.getImageData(0, 0, 1, 1).data, ...x.getImageData(9, 9, 1, 1).data].join();
              };
              window.__blank = () => {
                const clear = document.createElement('canvas');
                clear.width = clear.height = 64;
                return clear.getContext('2d').getImageData(0, 0, 64, 64).data.every((v) => v === 0);
              };
              window.__cores = navigator.hardwareConcurrency;
              window.__audio = () => {
                const b = new AudioBuffer({ length: 4096, numberOfChannels: 2, sampleRate: 44100 });
                const sum = (channel) => b.getChannelData(channel).reduce((a, x) => a + x, 0);
                const first = sum(0);
                return first === sum(0) && first !== 0 && sum(1) !== 0;
              };
              window.__native = [
                '' + HTMLCanvasElement.prototype.toDataURL,
                Function.prototype.toString.call(CanvasRenderingContext2D.prototype.getImageData),
                Function.prototype.toString.call(Function.prototype.toString),
                Function.prototype.toString.call(
                  Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency').get),
              ].every((s) => s.includes('[native code]'))
                && CanvasRenderingContext2D.prototype.getImageData.length === 4
                && !('prototype' in HTMLCanvasElement.prototype.toDataURL)
                && !Object.hasOwn(navigator, 'hardwareConcurrency')
                && !('__artemisFingerprintNoise' in window);
              window.__gpu = (() => {
                try {
                  const gl = document.createElement('canvas').getContext('webgl');
                  const ext = gl.getExtension('WEBGL_debug_renderer_info');
                  return gl.getParameter(ext.UNMASKED_RENDERER_WEBGL);
                } catch (e) { return 'unavailable'; }
              })();
            </script></body></html>
            """
        let previous = manager.selectedTabID
        let one = manager.newTab(url: nil, select: true)
        let two = manager.newTab(url: nil, select: false)
        defer {
            manager.close(one)
            manager.close(two)
            manager.selectedTabID = previous
        }
        one.webView.loadHTMLString(html, baseURL: URL(string: "https://alpha.fingerprint.example/"))
        two.webView.loadHTMLString(html, baseURL: URL(string: "https://beta.fingerprint.example/"))
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            if !one.webView.isLoading, !two.webView.isLoading { break }
        }

        // JavaScript booleans arrive as `NSNumber`, so `as? Int` matches them
        // too and turns `false` into "0". Ask the number what kind it is.
        func read(_ tab: BrowserTab, _ js: String) async -> String {
            let value = try? await tab.webView.evaluateJavaScript(js)
            if let text = value as? String { return text }
            if let number = value as? NSNumber {
                return CFGetTypeID(number) == CFBooleanGetTypeID()
                    ? String(number.boolValue) : number.stringValue
            }
            return "?"
        }

        let uniform = await read(one, "window.__uniform()")
        record(
            "fingerprint noise: a flat-filled canvas reads back perturbed", uniform == "false",
            "every pixel identical: \(uniform)")

        let pixel = await read(one, "window.__pixel()")
        record(
            "fingerprint noise: a one-pixel read is exact, from a 1x1 white canvas and from inside a larger one",
            pixel == "255,255,255,255,51,102,204,255", pixel)

        let blank = await read(one, "window.__blank()")
        record("fingerprint noise: a transparent 64x64 canvas reads back all zeros", blank == "true", blank)

        let first = await read(one, "window.__read()")
        let second = await read(one, "window.__read()")
        record(
            "fingerprint noise: the same page reads the same twice", first == second && first != "?",
            first == second ? "stable" : "changed between reads")

        let other = await read(two, "window.__read()")
        record(
            "fingerprint noise: a different site reads differently", other != first && other != "?",
            other == first ? "identical across origins" : "differs")

        let audio = await read(one, "window.__audio()")
        record("fingerprint noise: each audio channel is noised once, however often it's read", audio == "true", audio)

        let cores = await read(one, "window.__cores")
        record("fingerprint noise: the core count is generic", cores == "8", cores)

        let native = await read(one, "window.__native")
        record("fingerprint noise: the patches look native and leave no marker", native == "true", native)

        let gpu = await read(one, "window.__gpu")
        record(
            "fingerprint noise: WebGL doesn't name the GPU",
            gpu == "Apple GPU" || gpu == "unavailable", gpu)
    }
}
#endif
