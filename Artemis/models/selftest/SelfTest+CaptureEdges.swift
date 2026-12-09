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
    static func testCaptureEdges(manager: TabManager) async {
        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-captureedges-\(UUID().uuidString)"))
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = board
        let tab = manager.newTab(url: nil, select: true), other = manager.newTab(url: nil, select: false)
        let locked = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-captureedges-\(UUID().uuidString)")
        var made: [URL] = []
        defer {
            CaptureLibrary.pasteboard = clipboard
            board.releaseGlobally()
            CaptureEditor.open.forEach { $0.window.close() }
            made.forEach { try? FileManager.default.removeItem(at: $0) }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: CaptureLibrary.folder.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
            manager.close(other)
            manager.close(tab)
        }
        func rgb(_ image: CGImage?, _ x: Int, _ y: Int) -> [Int] {
            guard let image, let color = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        // a wide-gamut screen shifts the page's sRGB primaries
        func red(_ c: [Int]) -> Bool { c.count == 3 && c[0] > 200 && c[1] < 80 && c[2] < 80 }
        func green(_ c: [Int]) -> Bool { c.count == 3 && c[0] < 80 && c[1] > 130 && c[2] < 80 }
        func blue(_ c: [Int]) -> Bool { c.count == 3 && c[0] < 80 && c[1] < 80 && c[2] > 200 }
        func tall(_ color: String, _ height: Int) -> String {
            """
            <html><body style="margin:0;background:#fff"><div style="height:\(height)px;background:\(color)"></div>
            <div style="height:100px;background:#00f"></div></body></html>
            """
        }
        await load(tab, html: tall("#f00", 29_900), at: "https://capture.selftest.example/tall")
        let page = tab.webView
        await settle { page.window != nil && !page.bounds.isEmpty }
        guard let window = page.window else { return record("capture edges: the page is in a window", false) }
        let screen = window.backingScaleFactor, cap = BrowserTab.capturePixelCap

        let full = await tab.capture(.fullPage)
        let shape = full.map { CGFloat($0.height) / CGFloat($0.width) } ?? 0, asked = 30_000 / page.bounds.width
        record(
            "capture edges: a 30,000 pt page is taken whole, under the pixel cap, in its own proportions, to its last row",
            full.map { CGFloat($0.width * $0.height) <= cap * 1.01 && CGFloat($0.width * $0.height) > cap * 0.9 } == true
                && abs(shape / asked - 1) < 0.01 && blue(rgb(full, 5, (full?.height ?? 0) - 3)) && red(rgb(full, 5, 5)) && red(rgb(full, 5, (full?.height ?? 0) / 2)),
            "\(full?.width ?? 0)×\(full?.height ?? 0) for \(Int(page.bounds.width)) pt wide, last row \(rgb(full, 5, (full?.height ?? 0) - 3))")
        let long = await PageCaptureFlow.take(.fullPage, of: tab)
        long.map { made.append($0.file) }
        let held: CGFloat = long?.document.scale ?? 0
        record(
            "capture edges: and its editor knows it holds fewer pixels a point than the screen",
            held < screen && abs(held - CGFloat(full?.width ?? 0) / page.bounds.width) < 0.01, "scale \(held) on a \(screen)x screen")
        long?.window.close()

        // a page on its way in: whichever page is drawn is taken, and the call returns
        await load(tab, html: tall("#f00", 400), at: "https://capture.selftest.example/before")
        page.loadHTMLString(tall("#0a0", 400), baseURL: URL(string: "https://capture.selftest.example/after"))
        let during = await tab.capture(.visible)
        let seen = rgb(during, 5, 5)
        record(
            "capture edges: a capture asked for while the page is changing takes the old page or the new, never a blank",
            red(seen) || green(seen), "\(during?.width ?? 0)×\(during?.height ?? 0) \(seen)")
        await settle { !page.isLoading }
        await load(tab, html: tall("#f00", 400), at: "https://capture.selftest.example/before")

        await load(other, html: tall("#0a0", 400), at: "https://capture.selftest.example/other")
        let group = manager.createSplit([tab, other], anchor: tab)
        await settle { other.webView.window != nil && page.bounds.width < window.frame.width * 0.75 }
        try? await Task.sleep(for: .milliseconds(500))
        let pane = await tab.capture(.visible), beside = await other.capture(.visible)
        record(
            "capture edges: in a split each pane is captured alone, at its own size",
            group != nil && pane.map { CGFloat($0.width) == (page.bounds.width * screen).rounded() } == true
                && red(rgb(pane, (pane?.width ?? 0) - 3, 5)) && green(rgb(beside, 3, 5)),
            "\(pane?.width ?? 0) px for \(page.bounds.width) pt, edges \(rgb(pane, (pane?.width ?? 0) - 3, 5)) \(rgb(beside, 3, 5))")
        group.map(manager.dissolveSplit)

        // a folder that can't be written: the system's own words for why, on the window that asked
        func said(_ window: NSWindow) -> String? {
            (window.attachedSheet?.contentView).map { view in
                var texts: [String] = [], queue = [view]
                while let next = queue.popLast() {
                    if let field = next as? NSTextField { texts.append(field.stringValue) }
                    queue += next.subviews
                }
                return texts.joined(separator: " | ")
            }
        }
        func dismiss(_ window: NSWindow) async {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            await settle { window.attachedSheet == nil }
        }
        try? FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let kept = await PageCaptureFlow.take(.visible, of: tab)
        kept.map { made.append($0.file) }
        let before = (try? FileManager.default.contentsOfDirectory(atPath: CaptureLibrary.folder.path).count) ?? -1
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: CaptureLibrary.folder.path)
        let count = board.changeCount
        let refused = await PageCaptureFlow.take(.visible, of: tab)
        await settle { window.attachedSheet != nil }
        let words = said(window)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: CaptureLibrary.folder.path)
        record(
            "capture edges: with the Captures folder unwritable a capture says so, opens no editor and copies nothing",
            refused == nil && words?.contains("permission") == true && board.changeCount == count
                && (try? FileManager.default.contentsOfDirectory(atPath: CaptureLibrary.folder.path).count) == before,
            words ?? "no sheet")
        await dismiss(window)
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        if let kept {
            await kept.save(to: locked.appending(path: "out.png"))
            await settle { kept.window.attachedSheet != nil }
            let words = said(kept.window)
            record(
                "capture edges: Save into a folder that can't be written says so, and writes nothing",
                words?.contains("permission") == true && kept.toast != "Saved" && !FileManager.default.fileExists(atPath: locked.appending(path: "out.png").path),
                words ?? "no sheet")
            await dismiss(kept.window)
            kept.window.close()
        } else {
            record("capture edges: a capture opens", false)
        }
    }
}
#endif
