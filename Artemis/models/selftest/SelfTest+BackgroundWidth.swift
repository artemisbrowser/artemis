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
    /// a tab opened behind the shown one has the card's size from its first layout, and stays unseen
    static func testBackgroundWidth(manager: TabManager) async {
        func png(width: Int) -> Data {
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                .representation(using: .png, properties: [:])!
        }
        let small = png(width: 20), large = png(width: 40)
        let page = Data("""
            <!doctype html><img srcset="/small.png 200w, /large.png 2000w" sizes="100vw">
            <script>var widthAtParse = innerWidth, frames = 0; (function tick() { frames++; requestAnimationFrame(tick); })();</script>
            """.utf8)
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = path == "/small.png" ? small : path == "/large.png" ? large : page
                let type = path.hasSuffix(".png") ? "image/png" : "text/html"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("background width: a loopback server starts", false) }
        defer { server.close() }
        let previous = manager.selectedTabID
        SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
        await settle { manager.showsPagesNow }
        // the space's selected page is mounted while unseen; a tab behind it is not
        let front = manager.newTab(url: nil, select: true, opensBar: false)
        await load(front, html: "<html><body>front</body></html>")
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(server.port)/")!, select: false)
        defer {
            manager.close(tab)
            manager.close(front)
            manager.selectedTabID = previous
        }
        func read(_ script: String) async -> String {
            ((try? await tab.webView.evaluateJavaScript("String(\(script))")) as? String) ?? "?"
        }
        await tab.settle()
        let unseen = await read("[widthAtParse, innerWidth, document.visibilityState, frames]").split(separator: ",").map(String.init)
        try? await Task.sleep(for: .seconds(1))
        let frames = (Int(await read("frames")) ?? .max) - (unseen.last.flatMap { Int($0) } ?? 0)

        manager.selectedTabID = tab.id
        await settle { tab.webView.window != nil && tab.webHost?.isHidden == false }
        await settle { await read("document.images[0].naturalWidth") != "0" }
        let width = await read("innerWidth")
        let image = await read("[document.images[0].naturalWidth, document.images[0].complete, document.images[0].currentSrc.split('/').pop()]")
        record(
            "background width: a tab opened behind another has its shown width before it is shown",
            unseen.prefix(2) == [width, width] && width != "0" && width != "?",
            "at parse and unseen \(unseen.prefix(2).joined(separator: ", ")), shown \(width)")
        record(
            "background width: a srcset image in a tab opened behind another has a size once shown",
            (image.split(separator: ",").first.flatMap { Int($0) } ?? 0) > 0, image)
        record(
            "background width: a tab opened behind another is hidden to its page and gets no animation frames",
            unseen.dropFirst(2).first == "hidden" && frames <= 2,
            "\(unseen.dropFirst(2).first ?? "?"), \(frames) frames in 1 s")
    }
}
#endif
