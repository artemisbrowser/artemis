// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension SelfTest {
    static func testCaptureEdges() async {
        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-captureedges-\(UUID().uuidString)"))
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = board
        let tab = CapturePage(webView: lab.page(selected: true)), other = CapturePage(webView: lab.page(selected: false))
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
            lab.close(other.webView)
            lab.close(tab.webView)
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
        let screen = window.backingScaleFactor, cap = lab.pixelCap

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
        let unsplit = lab.split([tab.webView, other.webView])
        await settle { other.webView.window != nil && page.bounds.width < window.frame.width * 0.75 }
        try? await Task.sleep(for: .milliseconds(500))
        let pane = await tab.capture(.visible), beside = await other.capture(.visible)
        record(
            "capture edges: in a split each pane is captured alone, at its own size",
            pane.map { CGFloat($0.width) == (page.bounds.width * screen).rounded() } == true
                && red(rgb(pane, (pane?.width ?? 0) - 3, 5)) && green(rgb(beside, 3, 5)),
            "\(pane?.width ?? 0) px for \(page.bounds.width) pt, edges \(rgb(pane, (pane?.width ?? 0) - 3, 5)) \(rgb(beside, 3, 5))")
        unsplit()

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
        await quitWithMarks(on: tab, folder: CaptureLibrary.folder)
        await closeWithMarks(on: tab, folder: CaptureLibrary.folder)
        await closeTwice(on: tab, folder: CaptureLibrary.folder)
        await nameFreed(on: tab)
    }

    /// a second close press while a screenshot from elsewhere is still being saved
    private static func nameFreed(on tab: CapturePage) async {
        var names: [String] = []
        for _ in 0..<2 {
            guard let editor = await PageCaptureFlow.take(.visible, of: tab) else { break }
            names.append(editor.file.lastPathComponent)
            try? FileManager.default.removeItem(at: editor.file)
            editor.window.close()
            try? await Task.sleep(for: .milliseconds(500))
        }
        record(
            "capture edges: a capture gone by the time its editor closes leaves its name to the next capture of that page",
            names.count == 2 && names[0] == names[1], names.joined(separator: ", "))
    }

    private static func closeTwice(on tab: CapturePage, folder: URL) async {
        guard let taken = await PageCaptureFlow.take(.visible, of: tab) else { return record("capture edges: a capture to close twice", false) }
        let disk = FileManager.default, name = "closetwice-\(UUID().uuidString)"
        let file = disk.temporaryDirectory.appending(path: "\(name).png")
        try? disk.moveItem(at: taken.file, to: file)
        taken.window.close()
        func copies() -> [String] { ((try? disk.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(name) } }
        defer {
            try? disk.removeItem(at: file)
            for copy in copies() { try? disk.removeItem(at: folder.appending(path: copy)) }
        }
        await CaptureEditor.show(file, source: nil, isScreenshot: true)
        guard let editor = CaptureEditor.open.first(where: { $0.file == file }) else { return record("capture edges: a screenshot opens", false) }
        editor.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: 40, y: 40), color: .blue))
        let window = editor.window
        window.performClose(nil)
        await Task.yield()
        window.performClose(nil)
        // the first save lands before the main thread is free for the second
        Thread.sleep(forTimeInterval: 1)
        await settle(.seconds(10)) { !CaptureEditor.open.contains { $0 === editor } }
        try? await Task.sleep(for: .seconds(1))
        let saved = copies()
        record(
            "capture edges: two quick closes save a screenshot's marks once",
            saved.count == 1 && !CaptureEditor.open.contains { $0 === editor }, "\(saved.count) copies")
    }

    /// closing a capture from the Library whose marks can't be written keeps it open and says so, then asks
    private static func closeWithMarks(on tab: CapturePage, folder: URL) async {
        guard let taken = await PageCaptureFlow.take(.visible, of: tab) else { return record("capture edges: a capture to close", false) }
        let file = taken.file, disk = FileManager.default
        taken.window.close()
        defer {
            try? disk.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            CaptureEditor.open.filter { $0.file == file }.forEach { $0.window.close() }
            try? disk.removeItem(at: file)
        }
        await CaptureEditor.show(file, source: nil, isScreenshot: false)
        guard let editor = CaptureEditor.open.first(where: { $0.file == file }) else { return record("capture edges: the capture opens again", false) }
        func isOpen() -> Bool { CaptureEditor.open.contains { $0 === editor } }
        func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
            view.map { ($0 as? V).map { [$0] } ?? $0.subviews.flatMap { views(type, in: $0) } } ?? []
        }
        /// presses the close button and waits for a sheet or the window to go; the sheet's words
        func close() async -> String {
            editor.window.performClose(nil)
            await settle(.seconds(10)) { editor.window.attachedSheet != nil || !isOpen() }
            return views(NSTextField.self, in: editor.window.attachedSheet?.contentView).map(\.stringValue).joined(separator: " ")
        }
        func press(_ title: String) async {
            views(NSButton.self, in: editor.window.attachedSheet?.contentView).first { $0.title == title }?.performClick(nil)
            await settle { editor.window.attachedSheet == nil }
        }
        func mark(_ side: CGFloat) { editor.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: side, y: side), color: .blue)) }
        let before = try? Data(contentsOf: file)
        mark(40)
        try? disk.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let first = await close()
        let isHeld = isOpen()
        if let sheet = editor.window.attachedSheet { editor.window.endSheet(sheet) }
        await settle { editor.window.attachedSheet == nil }
        record(
            "capture edges: closing on marks that can't be written keeps the window open and says why", isHeld && first.contains("permission"),
            "open \(isHeld), \(first)")
        guard isHeld else { return }
        let second = await close()
        await press("Cancel")
        record(
            "capture edges: a second close asks, and Cancel keeps the window",
            isOpen() && second.contains("If you close now, your latest changes to this capture will be lost."), second)
        try? disk.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let start = ContinuousClock.now
        let landed = await close()
        let took = ContinuousClock.now - start
        let after = try? Data(contentsOf: file)
        record(
            "capture edges: once the marks can be written it closes with them on disk", !isOpen() && landed.isEmpty && after != nil && after != before,
            "closed in \(took), \(landed)")
        await CaptureEditor.show(file, source: nil, isScreenshot: false)
        guard let again = CaptureEditor.open.first(where: { $0.file == file }) else { return record("capture edges: the capture opens once more", false) }
        again.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: 80, y: 80), color: .blue))
        try? disk.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        for _ in 0..<2 {
            again.window.performClose(nil)
            await settle(.seconds(10)) { again.window.attachedSheet != nil }
            if let button = views(NSButton.self, in: again.window.attachedSheet?.contentView).first(where: { $0.title == "Close Anyway" }) {
                button.performClick(nil)
            } else if let sheet = again.window.attachedSheet {
                again.window.endSheet(sheet)
                await settle { again.window.attachedSheet == nil }
            }
        }
        await settle { !CaptureEditor.open.contains { $0 === again } }
        record(
            "capture edges: Close Anyway closes it and leaves the file as it was",
            !CaptureEditor.open.contains { $0 === again } && (try? Data(contentsOf: file)) == after)
    }

    /// marks that can't be written hold the quit back, and Cancel keeps what the editor lent
    private static func quitWithMarks(on tab: CapturePage, folder: URL) async {
        guard let editor = await PageCaptureFlow.take(.visible, of: tab) else { return record("capture edges: a capture to quit on", false) }
        editor.export.format = .jpeg
        let lent = await editor.exported()
        editor.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: 40, y: 40), color: .blue))
        func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
            view.map { ($0 as? V).map { [$0] } ?? $0.subviews.flatMap { views(type, in: $0) } } ?? []
        }
        func ask() async -> (words: String, reply: NSApplication.TerminateReply?, took: Duration) {
            var reply: NSApplication.TerminateReply?, took = Duration.zero
            RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let start = ContinuousClock.now
                    reply = NSApp.delegate?.applicationShouldTerminate?(NSApp)
                    CaptureEditor.flushAllNow()
                    took = ContinuousClock.now - start
                }
            }, forMode: .common)
            await settle(.seconds(15)) { reply != nil || NSApp.modalWindow != nil }
            let window = NSApp.modalWindow
            let words = views(NSTextField.self, in: window?.contentView).map(\.stringValue).joined(separator: " ")
            views(NSButton.self, in: window?.contentView).first { $0.title == "Cancel" }?.performClick(nil)
            await settle(.seconds(10)) { reply != nil }
            return (words, reply, took)
        }
        let before = try? Data(contentsOf: editor.file)
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let refused = await ask()
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        record(
            "capture edges: marks that can't be written hold a quit back",
            refused.reply == .terminateCancel && refused.words.contains("Some changes couldn't be saved"),
            refused.words.isEmpty ? "asked nothing" : refused.words)
        record(
            "capture edges: and Cancel keeps the file a share was given", lent.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        let landed = await ask()
        record(
            "capture edges: once they can be, the next quit writes them and asks nothing",
            landed.reply == .terminateNow && before != nil && (try? Data(contentsOf: editor.file)) != before,
            "\(landed.words) both saves of \(editor.document.source.width)×\(editor.document.source.height) took \(landed.took)")
        editor.window.close()
        try? FileManager.default.removeItem(at: editor.file)
    }
}
#endif
