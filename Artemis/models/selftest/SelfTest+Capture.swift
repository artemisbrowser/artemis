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
    static func testCapture(manager: TabManager) async {
        func rgb(_ image: CGImage?, _ x: Int, _ y: Int) -> [Int] {
            guard let image, let c = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= 60 } }
        func near(_ a: CGRect?, _ b: CGRect) -> Bool {
            guard let a else { return false }
            return [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) <= 1.5 }
        }
        let red = [255, 0, 0], blue = [0, 0, 255], white = [255, 255, 255]
        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-capture-\(UUID().uuidString)"))
        let shots = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-shots-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let saved = (CaptureLibrary.pasteboard, CaptureLibrary.screenshotsFolder, defaults.object(forKey: CaptureLibrary.showsScreenshotsKey))
        CaptureLibrary.pasteboard = board
        let tab = manager.newTab(url: nil, select: true)
        var made: [URL] = []
        defer {
            (CaptureLibrary.pasteboard, CaptureLibrary.screenshotsFolder) = (saved.0, saved.1)
            defaults.set(saved.2, forKey: CaptureLibrary.showsScreenshotsKey)
            board.releaseGlobally()
            CaptureEditor.open.forEach { $0.window.close() }
            made.forEach { try? FileManager.default.removeItem(at: $0) }
            try? FileManager.default.removeItem(at: shots)
            manager.close(tab)
        }
        await load(
            tab,
            html: """
                <html><title>Capture Page</title><body style="margin:0;background:#fff;height:3000px;position:relative">
                <div id="wrap" style="position:absolute;left:20px;top:40px;width:300px;height:160px">
                <div id="box" style="position:absolute;left:20px;top:20px;width:200px;height:100px;background:#f00"></div></div>
                <div style="position:absolute;left:0;top:2900px;width:100%;height:100px;background:#00f"></div>
                </body></html>
                """, at: "https://capture.selftest.example/page")
        let page = tab.webView
        await settle { page.window != nil && !page.bounds.isEmpty }
        guard let window = page.window else { return record("capture: the page is in a window", false) }
        let scale = window.backingScaleFactor
        let box = CGRect(x: 40, y: 60, width: 200, height: 100)

        let visible = await tab.capture(.visible)
        record(
            "capture: the visible area is the page at the screen's scale, with no screen recording",
            visible.map { CGFloat($0.width) == (page.bounds.width * scale).rounded() } == true
                && near(rgb(visible, Int(140 * scale), Int(110 * scale)), red) && near(rgb(visible, Int(10 * scale), Int(10 * scale)), white),
            "\(visible?.width ?? 0)×\(visible?.height ?? 0) \(rgb(visible, Int(140 * scale), Int(110 * scale)))")

        let found = await tab.elementRect(at: CGPoint(x: 140, y: 110), levels: 0)
        let parent = await tab.elementRect(at: CGPoint(x: 140, y: 110), levels: 1)
        record(
            "capture: the element under a point is found, and one level up is its parent", near(found, box)
                && near(parent, CGRect(x: 20, y: 40, width: 300, height: 160)), "\(String(describing: found)) \(String(describing: parent))")
        let element = await tab.capture(.rect(found ?? .zero))
        record(
            "capture: an element capture is exactly the element",
            element.map { $0.width == Int(200 * scale) && $0.height == Int(100 * scale) } == true
                && near(rgb(element, 1, 1), red) && near(rgb(element, Int(200 * scale) - 2, Int(100 * scale) - 2), red),
            "\(element?.width ?? 0)×\(element?.height ?? 0)")

        _ = try? await page.evaluateJavaScript("scrollTo(0, 2600)")
        var scrolled = 0.0
        await settle { scrolled = await (try? page.evaluateJavaScript("scrollY") as? Double) ?? 0; return scrolled > 2000 }
        let full = await tab.capture(.fullPage)
        record(
            "capture: a full page is the whole document from its top, wherever the page is scrolled to",
            full.map { $0.height == Int(3000 * scale) } == true && near(rgb(full, Int(140 * scale), Int(110 * scale)), red)
                && near(rgb(full, Int(50 * scale), Int(2950 * scale)), blue),
            "\(full?.width ?? 0)×\(full?.height ?? 0) \(rgb(full, Int(140 * scale), Int(110 * scale))) \(rgb(full, Int(50 * scale), Int(2950 * scale)))")
        let tall = await tab.elementRect(at: CGPoint(x: 5, y: 5), levels: 9)
        let whole = await tab.capture(.rect(tall ?? .zero))
        record(
            "capture: an element reaching past the window on both sides is taken whole",
            whole.map { $0.height == Int(3000 * scale) } == true && near(rgb(whole, Int(140 * scale), Int(110 * scale)), red)
                && near(rgb(whole, Int(50 * scale), Int(2950 * scale)), blue),
            "\(String(describing: tall)) → \(whole?.width ?? 0)×\(whole?.height ?? 0) \(rgb(whole, Int(140 * scale), Int(110 * scale))) \(rgb(whole, Int(50 * scale), Int(2950 * scale)))")
        let part = await tab.capture(.rect(CGRect(x: 0, y: -(scrolled - 2000), width: 300, height: 1000)))
        record(
            "capture: an area partly above the window is the document there",
            part.map { $0.height == Int(1000 * scale) && $0.width == Int(300 * scale) } == true && near(rgb(part, 10, Int(950 * scale)), blue)
                && near(rgb(part, 10, Int(850 * scale)), white),
            "\(part?.width ?? 0)×\(part?.height ?? 0) \(rgb(part, 10, Int(950 * scale))) \(rgb(part, 10, Int(850 * scale)))")
        let scrolledBox = await tab.elementRect(at: CGPoint(x: 5, y: 2950 - scrolled), levels: 0)
        let low = await tab.capture(.rect(scrolledBox ?? .zero))
        record(
            "capture: on a scrolled page an element is found and taken where it is drawn",
            scrolledBox.map { abs($0.minY - (2900 - scrolled)) <= 1.5 && abs($0.height - 100) <= 1.5 } == true
                && low?.height == Int(100 * scale) && near(rgb(low, 5, 5), blue),
            "\(String(describing: scrolledBox)) at scrollY \(scrolled), \(low?.width ?? 0)×\(low?.height ?? 0) \(rgb(low, 5, 5))")
        let back = await (try? page.evaluateJavaScript("scrollY") as? Double) ?? -1
        record("capture: the page is left scrolled where it was", back == scrolled, "\(back)")
        let cap = BrowserTab.capturePixelCap
        record(
            "capture: no capture holds more pixels than the cap", full.map { CGFloat($0.width * $0.height) <= cap * 1.01 } == true)
        _ = try? await page.evaluateJavaScript("scrollTo(0, 0)")
        await settle { await (try? page.evaluateJavaScript("scrollY") as? Double) == 0 }

        // the picker
        func picker() -> CapturePicker? { page.subviews.lazy.compactMap { $0 as? CapturePicker }.first }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: page.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 0)!
        }
        func key(_ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: code)!
        }
        record("capture: nothing sits over the page until a capture is asked for", picker() == nil)
        manager.isCommandBarVisible = false
        window.makeKeyAndOrderFront(nil)
        func item(_ title: String, in menu: NSMenu?) -> (NSMenu, NSMenuItem)? {
            guard let menu else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu)
            for entry in menu.items {
                if entry.title == title { return (menu, entry) }
                if let found = item(title, in: entry.submenu) { return found }
            }
            return nil
        }
        await settle { item("Element or Area…", in: NSApp.mainMenu)?.1.isEnabled == true }
        let command = item("Element or Area…", in: NSApp.mainMenu)
        record(
            "capture: File › Capture has the picker on ⇧⌘2, beside Visible Area and Full Page",
            command.map { $0.1.keyEquivalent == "2" && $0.1.keyEquivalentModifierMask == [.command, .shift] && $0.1.isEnabled
                && $0.0.title == "Capture" && $0.0.items.map(\.title) == ["Element or Area…", "Visible Area", "Full Page"] } == true,
            command.map { "\($0.0.items.map(\.title)) \($0.1.keyEquivalent) enabled \($0.1.isEnabled)" } ?? "no such item")
        let hadCapture = Addons.shared.installed.contains(.capture)
        Addons.shared.uninstall(.capture)
        if let command { command.0.performActionForItem(at: command.0.index(of: command.1)) }
        await settle { manager.card == .addon(.capture) }
        record("capture: without the add-on its menu item offers Capture and puts nothing over the page", manager.card == .addon(.capture) && picker() == nil)
        func button(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
            guard depth < 60 else { return nil }
            let value = { (key: String) in e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            if value("accessibilityLabel") as? String == label, e.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) { return e }
            return (value("accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { button(label, in: $0, depth: depth + 1) } }.first
        }
        var add: NSObject?
        await settle { add = window.contentView.flatMap { button("Add", in: $0) }; return add != nil }
        _ = add?.perform(Selector(("accessibilityPerformPress")))
        await settle { picker() != nil }
        record(
            "capture: Add on that card adds Capture and starts the picker",
            Addons.shared.installed.contains(.capture) && manager.card == nil && picker() != nil, "button \(add != nil) card \(String(describing: manager.card))")
        picker()?.finish(nil)
        manager.card = nil
        if hadCapture { await Addons.shared.install(.capture) } else { Addons.shared.uninstall(.capture) }
        if let command { command.0.performActionForItem(at: command.0.index(of: command.1)) }
        await settle { picker() != nil }
        record("capture: its menu item puts the picker over the page", picker() != nil)
        if picker() == nil { PageCaptureFlow.pick(on: tab) }
        guard let first = picker() else { return record("capture: the picker is up", false) }
        record("capture: the picker takes every click meant for the page", page.hitTest(page.superview?.convert(CGPoint(x: page.frame.midX, y: page.frame.midY), from: nil) ?? .zero) === first)
        first.mouseMoved(with: mouse(.mouseMoved, 140, 110))
        await settle { near(first.hovered, box) }
        record("capture: hovering outlines the element under the pointer", near(first.hovered, box), "\(String(describing: first.hovered))")
        first.keyDown(with: key(126))
        await settle { near(first.hovered, CGRect(x: 20, y: 40, width: 300, height: 160)) }
        record("capture: ↑ widens the outline to the enclosing element", near(first.hovered, CGRect(x: 20, y: 40, width: 300, height: 160)))
        first.keyDown(with: key(53))
        record("capture: esc takes the picker away and captures nothing", picker() == nil && CaptureEditor.open.isEmpty && first.superview == nil)

        PageCaptureFlow.pick(on: tab)
        guard let second = picker() else { return record("capture: the picker comes back", false) }
        second.mouseDown(with: mouse(.leftMouseDown, 40, 60))
        await settle { second.still != nil }
        second.mouseDragged(with: mouse(.leftMouseDragged, 140, 110))
        let lens = second.loupe.frame
        second.mouseDragged(with: mouse(.leftMouseDragged, 240, 160))
        record(
            "capture: a loupe follows an area drag, showing the page as snapshotted, not the screen",
            second.loupe.superview === second && second.loupe.frame.origin == CGPoint(x: lens.minX + 100, y: lens.minY + 50)
                && second.loupe.image === second.still && second.still?.width == Int(second.bounds.width * scale),
            "\(lens) → \(second.loupe.frame), still \(second.still?.width ?? 0) of \(second.bounds.width)")
        record("capture: a drag selects a region", near(second.dragged, box), "\(String(describing: second.dragged))")
        second.mouseUp(with: mouse(.leftMouseUp, 240, 160))
        await settle(.seconds(6)) { !CaptureEditor.open.isEmpty }
        guard let editor = CaptureEditor.open.first else { return record("capture: a taken capture opens in the editor", false) }
        made.append(editor.file)
        let document = editor.document
        record(
            "capture: the dragged region opens in the editor, pixel for pixel",
            picker() == nil && document.base.width == Int(200 * scale) && near(rgb(document.base, 3, 3), red),
            "\(document.base.width)×\(document.base.height)")
        let filed = await CaptureLibrary.load().first { $0.url == editor.file }
        record(
            "capture: it is filed in the Library under the page's title, remembering the page it came from",
            editor.file.deletingLastPathComponent().path == CaptureLibrary.folder.path && editor.file.lastPathComponent == "Capture Page.png"
                && filed?.source?.absoluteString == "https://capture.selftest.example/page" && filed?.isScreenshot == false,
            "\(editor.file.lastPathComponent) \(filed?.source?.absoluteString ?? "no source")")
        record(
            "capture: it is on the clipboard as a PNG",
            board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == Int(200 * scale))

        // the editor
        let w = CGFloat(document.base.width), h = CGFloat(document.base.height), u = document.unit
        document.add(CaptureMark(kind: .box, from: CGPoint(x: w * 0.25, y: h * 0.25), to: CGPoint(x: w * 0.75, y: h * 0.75), color: .blue))
        let boxed = document.render()
        let inkBlue = [10, 133, 255]
        record(
            "capture editor: a box is drawn on its edge and nowhere else",
            near(rgb(boxed, Int(w * 0.5), Int(h * 0.25)), inkBlue) && near(rgb(boxed, Int(w * 0.5), Int(h * 0.5)), red),
            "\(rgb(boxed, Int(w * 0.5), Int(h * 0.25)))")
        CaptureEditor.flushAllNow()
        let quitWritten = CGImageSourceCreateWithURL(editor.file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        record(
            "capture editor: at quit an open editor's marks are written to its file at once",
            quitWritten.map { near(rgb($0, Int(w * 0.5), Int(h * 0.25)), inkBlue) } == true, quitWritten.map { "\(rgb($0, Int(w * 0.5), Int(h * 0.25)))" } ?? "no file")
        document.add(CaptureMark(kind: .arrow, from: CGPoint(x: w * 0.1, y: h * 0.9), to: CGPoint(x: w * 0.4, y: h * 0.9), color: .green))
        record(
            "capture editor: an arrow is drawn along its line", near(rgb(document.render(), Int(w * 0.2), Int(h * 0.9)), [51, 199, 89]),
            "\(rgb(document.render(), Int(w * 0.2), Int(h * 0.9)))")
        document.add(CaptureMark(kind: .pen([CGPoint(x: w * 0.6, y: h * 0.1), CGPoint(x: w * 0.9, y: h * 0.1)]), from: .zero, to: .zero, color: .black))
        record("capture editor: the pen draws through its points", near(rgb(document.render(), Int(w * 0.75), Int(h * 0.1)), [0, 0, 0]), "\(rgb(document.render(), Int(w * 0.75), Int(h * 0.1)))")
        document.add(CaptureMark(kind: .highlight, from: CGPoint(x: 0, y: 0), to: CGPoint(x: u * 6, y: u * 6), color: .yellow))
        let lit = rgb(document.render(), Int(u * 3), Int(u * 3))
        record("capture editor: a highlight tints what is under it and keeps it readable", lit.count == 3 && lit[0] > 200 && lit[2] < 5 && !near(lit, [255, 204, 0]), "\(lit)")
        let before = document.render()
        document.add(CaptureMark(kind: .text("Hi"), from: CGPoint(x: w * 0.3, y: h * 0.4), to: CGPoint(x: w * 0.3, y: h * 0.4), color: .white))
        let typed = document.render()
        let textArea = CGRect(x: w * 0.3, y: h * 0.4, width: u * 14, height: u * 9).integral
        func whites(_ image: CGImage?) -> Int {
            guard let image else { return 0 }
            let rep = NSBitmapImageRep(cgImage: image)
            return stride(from: Int(textArea.minX), to: Int(textArea.maxX), by: 2).reduce(0) { sum, x in
                sum + stride(from: Int(textArea.minY), to: Int(textArea.maxY), by: 2).count { y in
                    rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { $0.greenComponent > 0.9 && $0.blueComponent > 0.9 } == true
                }
            }
        }
        record("capture editor: text is drawn below and right of where it was put, upright", whites(typed) > 4 && whites(before) == 0, "\(whites(typed)) white samples")
        if var styled = document.marks.last {
            (styled.style.underline, styled.style.strike) = (true, true)
            document.replace(styled)
            var fancy = CaptureStyle()
            (fancy.face, fancy.bold, fancy.italic) = (.mono, false, true)
            let traits = fancy.font(size: 20).fontDescriptor.symbolicTraits
            record(
                "capture editor: text takes a typeface, bold and italic, and an underline and a strike add ink to it",
                traits.contains(.monoSpace) && traits.contains(.italic) && !traits.contains(.bold)
                    && CaptureStyle().font(size: 20).fontDescriptor.symbolicTraits.contains(.bold) && whites(document.render()) > whites(typed),
                "\(traits.rawValue), \(whites(document.render())) over \(whites(typed))")
            document.undo()
        }
        // a black square on white, apart from the page: what a patch does to the capture's own pixels
        let plain = CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        plain?.setFillColor(CGColor(gray: 1, alpha: 1))
        plain?.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        plain?.setFillColor(CGColor(gray: 0, alpha: 1))
        plain?.fill(CGRect(x: 80, y: 30, width: 40, height: 40))
        if let image = plain?.makeImage() {
            let sheet = CaptureDocument(base: image)
            func greys(_ image: CGImage?) -> Int { (70..<90).count { x in rgb(image, x, 50).first.map { $0 > 30 && $0 < 225 } == true } }
            let sharp = greys(sheet.render())
            sheet.add(CaptureMark(kind: .blur, from: CGPoint(x: 60, y: 10), to: CGPoint(x: 140, y: 90), color: .red))
            sheet.add(CaptureMark(kind: .line, from: CGPoint(x: 0, y: 20), to: CGPoint(x: 200, y: 20), color: .blue))
            record(
                "capture editor: a blur smears the capture under it and leaves the marks over it sharp",
                sharp == 0 && greys(sheet.render()) > 2 && near(rgb(sheet.render(), 100, 20), inkBlue),
                "\(sharp) → \(greys(sheet.render())) grey, line \(rgb(sheet.render(), 100, 20))")
            sheet.undo()
            sheet.undo()
            sheet.add(CaptureMark(kind: .erase, from: CGPoint(x: 70, y: 20), to: CGPoint(x: 130, y: 80), color: .red))
            record(
                "capture editor: an erase fills its box with the colour around it",
                near(rgb(sheet.render(), 100, 50), white) && near(rgb(sheet.render(), 82, 32), white), "\(rgb(sheet.render(), 100, 50))")
            sheet.undo()
            sheet.add(CaptureMark(kind: .pixelate, from: CGPoint(x: 60, y: 10), to: CGPoint(x: 140, y: 90), color: .red))
            record(
                "capture editor: pixelate leaves flat blocks", rgb(sheet.render(), 61, 11) == rgb(sheet.render(), 64, 14) && greys(sheet.render()) > 2,
                "\(rgb(sheet.render(), 61, 11)) \(rgb(sheet.render(), 64, 14))")
        }
        let marks = document.marks.count
        document.undo()
        record("capture editor: undo takes the last mark off and redo puts it back", document.marks.count == marks - 1 && document.canRedo, "\(marks) → \(document.marks.count)")
        document.redo()
        document.setCrop(CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.5, height: h * 0.5))
        let cropped = document.render()
        record(
            "capture editor: a crop cuts the result and keeps the marks in place",
            cropped.map { $0.width == Int((w * 0.5).rounded()) && $0.height == Int((h * 0.5).rounded()) } == true
                && near(rgb(cropped, Int(w * 0.1), 0), inkBlue),
            "\(cropped?.width ?? 0)×\(cropped?.height ?? 0) \(rgb(cropped, Int(w * 0.1), 0))")
        document.setCrop(CGRect(x: 0, y: 0, width: 3, height: 3))
        record("capture editor: a sliver of a crop clears it", document.crop == nil)
        document.undo()
        await editor.copyImage()
        record(
            "capture editor: Copy puts the marked-up, cropped capture on the clipboard",
            board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == Int((w * 0.5).rounded()))
        await editor.flush()
        let onDisk = NSBitmapImageRep(data: (try? Data(contentsOf: editor.file)) ?? Data())
        let refiled = await CaptureLibrary.load().first { $0.url == editor.file }
        record(
            "capture editor: its file follows the edits and still knows its page",
            onDisk?.pixelsWide == Int((w * 0.5).rounded()) && refiled?.source?.host() == "capture.selftest.example",
            "\(onDisk?.pixelsWide ?? 0) wide, \(refiled?.source?.absoluteString ?? "no source")")

        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labels(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            return ((ax(e, "accessibilityLabel") as? String).map { [$0] } ?? [])
                + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { labels(in: $0, depth: depth + 1) } ?? [] }
        }
        // selections, the newer marks, and the canvas
        document.setCrop(nil)
        let canvas = editor.canvas
        func press(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            let o = document.origin, s = document.scale
            return NSEvent.mouseEvent(
                with: type, location: canvas.convert(CGPoint(x: (x + o.x) / s, y: (y + o.y) / s), to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0)!
        }
        func keyed(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        func drag(_ from: CGPoint, _ to: CGPoint) {
            canvas.mouseDown(with: press(.leftMouseDown, from.x, from.y))
            canvas.mouseDragged(with: press(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2))
            canvas.mouseDragged(with: press(.leftMouseDragged, to.x, to.y))
            canvas.mouseUp(with: press(.leftMouseUp, to.x, to.y))
        }
        let savedShape = defaults.string(forKey: CaptureEditor.shapeKey), savedMarker = defaults.bool(forKey: CaptureEditor.markerKey)
        let savedStyles = defaults.data(forKey: CaptureEditor.stylesKey)
        defaults.removeObject(forKey: CaptureEditor.stylesKey)
        defer {
            defaults.set(savedShape, forKey: CaptureEditor.shapeKey)
            defaults.set(savedMarker, forKey: CaptureEditor.markerKey)
            defaults.set(savedStyles, forKey: CaptureEditor.stylesKey)
        }
        // the window: lights in the top bar, the capture inside the bars when fitted and under them when zoomed
        if let content = editor.window.contentView {
            func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { view.subviews.flatMap { all(type, in: $0) } + ((view as? T).map { [$0] } ?? []) }
            let insets = CaptureEditorView.insets
            content.layoutSubtreeIfNeeded()
            let mount = all(TrafficLightMount.MountView.self, in: content).first
            let lights = mount.map { $0.convert($0.bounds, to: nil) } ?? .zero
            record(
                "capture window: the traffic lights are the top bar's first pill, and the titlebar's own are hidden",
                mount?.buttons.count == 3 && abs(lights.midY - (content.bounds.height - 29)) <= 1 && lights.minX < 20
                    && mount?.windowButtons.allSatisfy(\.isHidden) == true,
                "lights \(lights), content \(content.bounds.size)")
            canvas.fit()
            let room = CGRect(
                x: insets.left, y: insets.bottom, width: content.bounds.width - insets.left - insets.right,
                height: content.bounds.height - insets.top - insets.bottom)
            let fitted = canvas.convert(canvas.bounds, to: nil)
            record(
                "capture window: a fitted capture sits in the middle of the room the bars leave",
                room.insetBy(dx: -1, dy: -1).contains(fitted) && abs(fitted.midX - room.midX) <= 1 && abs(fitted.midY - room.midY) <= 1,
                "\(fitted) in \(room)")
            func wheel(_ dx: Int32, _ dy: Int32) {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0),
                    let scrolled = NSEvent(cgEvent: event)
                else { return }
                canvas.scroll.scrollWheel(with: scrolled)
            }
            wheel(-10_000, 10_000)
            let pushed = canvas.convert(canvas.bounds, to: nil)
            wheel(10_000, -10_000)
            let pulled = canvas.convert(canvas.bounds, to: nil)
            record(
                "capture window: two fingers move a capture that fits to the window's edge, or as far as brings its own edge to the middle",
                abs(pushed.minX - min(0, content.bounds.midX - pushed.width)) <= 1 && abs(pushed.minY - min(0, content.bounds.midY - pushed.height)) <= 1
                    && abs(pulled.maxX - max(content.bounds.width, content.bounds.midX + pulled.width)) <= 1
                    && abs(pulled.maxY - max(content.bounds.height, content.bounds.midY + pulled.height)) <= 1 && pushed.size == fitted.size,
                "pushed \(pushed), pulled \(pulled)")
            canvas.setZoom(2 * max(content.bounds.width / canvas.frame.width, content.bounds.height / canvas.frame.height))
            func cursor(at point: CGPoint) -> NSCursor? {
                guard let moved = NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: editor.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0)
                else { return nil }
                canvas.mouseMoved(with: moved)
                return NSCursor.current
            }
            let tool = editor.tool
            editor.tool = .arrow
            let middle = CGPoint(x: content.bounds.midX, y: content.bounds.midY)
            let overCanvas = cursor(at: middle), overLights = cursor(at: CGPoint(x: lights.midX, y: lights.midY)), back = cursor(at: middle)
            canvas.fit()
            let beside = cursor(at: CGPoint(x: 6, y: content.bounds.midY))
            canvas.setZoom(2 * max(content.bounds.width / canvas.frame.width, content.bounds.height / canvas.frame.height))
            record(
                "capture window: a drawing tool's crosshair shows on and beside the capture, and gives way to the arrow over the traffic lights",
                overCanvas === NSCursor.crosshair && overLights === NSCursor.arrow && back === NSCursor.crosshair && beside === NSCursor.crosshair,
                "\(String(describing: overCanvas)) \(String(describing: overLights)) \(String(describing: back))")
            editor.tool = tool
            let zoomed = canvas.convert(canvas.visibleRect, to: nil)
            wheel(10_000, -10_000)
            let corner = canvas.convert(canvas.bounds, to: nil)
            wheel(-100_000, 100_000)
            let far = canvas.convert(canvas.bounds, to: nil)
            record(
                "capture window: zoomed in, the capture reaches every edge of the window, and any corner of it moves to the window's middle",
                abs(zoomed.minX) <= 1 && abs(zoomed.minY) <= 1 && abs(zoomed.width - content.bounds.width) <= 1
                    && abs(zoomed.height - content.bounds.height) <= 1 && abs(corner.minX - content.bounds.midX) <= 1
                    && abs(corner.minY - content.bounds.midY) <= 1 && abs(far.maxX - content.bounds.midX) <= 1
                    && abs(far.maxY - content.bounds.midY) <= 1,
                "seen \(zoomed), corner \(corner.minX) \(corner.minY), far \(far.maxX) \(far.maxY)")
            canvas.fit()
            let screen = editor.window.screen?.visibleFrame.size ?? .zero
            record(
                "capture window: it opens no larger than the capture needs, well inside the screen",
                editor.window.frame.width <= max(screen.width * 0.6, CaptureEditorView.minSize.width) + 1
                    && editor.window.frame.height <= max(screen.height * 0.7, CaptureEditorView.minSize.height) + 40,
                "\(editor.window.frame.size) on \(screen)")
        }
        canvas.keyDown(with: keyed("v"))
        drag(CGPoint(x: -40, y: -40), CGPoint(x: 50, y: 40))
        let reached = editor.selection
        drag(CGPoint(x: 50, y: 20), CGPoint(x: 80, y: 30))
        record(
            "capture editor: a selection dragged in from beside the capture keeps what is on it, and an edge of it drags alone",
            reached == CGRect(x: 0, y: 0, width: 50, height: 40) && editor.selection == CGRect(x: 0, y: 0, width: 80, height: 40),
            "\(String(describing: reached)) \(String(describing: editor.selection))")
        editor.selection = nil
        let area = CGRect(x: (w * 0.6).rounded(), y: (h * 0.55).rounded(), width: (w * 0.3).rounded(), height: (h * 0.3).rounded())
        canvas.keyDown(with: keyed("v"))
        drag(area.origin, CGPoint(x: area.maxX, y: area.maxY))
        record(
            "capture editor: V then a drag selects a box of the capture", editor.tool == .select && near(editor.selection, area),
            "\(editor.tool) \(String(describing: editor.selection))")
        var selectionLabels: [String] = []
        await settle {
            selectionLabels = editor.window.contentView.map { labels(in: $0) } ?? []
            return ["Crop", "Copy Selection", "Zoom to Selection"].allSatisfy(selectionLabels.contains)
        }
        record(
            "capture editor: a selection brings up its own bar",
            ["Crop", "Copy Selection", "Zoom to Selection"].allSatisfy(selectionLabels.contains),
            "\(selectionLabels.filter { $0.contains("Selection") || $0 == "Crop" })")
        await editor.copyImage()
        record(
            "capture editor: with a selection up, Copy takes only that region",
            board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == Int(area.width))
        do {
            editor.selects = .ellipse
            await editor.copyImage()
            let round = board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
            let outside = round?.colorAt(x: 0, y: 0)?.alphaComponent, inside = round?.colorAt(x: Int(area.width / 2), y: Int(area.height / 2))?.alphaComponent
            record("capture editor: an ellipse of selection copies only what is inside it", editor.outline == CaptureSelect.ring && outside == 0 && inside == 1)
            editor.selects = .rectangle
            record("capture editor: back to a rectangle, the selection is its whole box again", editor.outline.isEmpty)
            editor.outline = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
            editor.apply(.erase)
            let wedge = document.render()
            let kept = document.marks.last?.outline.count == 3 && editor.selection == nil && editor.outline.isEmpty
            let bare = document.render(region: area)
            document.undo()
            let plain = document.render(region: area)
            let far = (Int(area.width) - 2, Int(area.height) - 2)
            record(
                "capture editor: a lasso's mark covers only what the lasso went round",
                kept && wedge != nil && rgb(bare, far.0, far.1) == rgb(plain, far.0, far.1))
            editor.selection = area
            (editor.pixel, editor.blur) = (2, 3)
            editor.apply(.pixelate)
            let coarse = document.marks.last?.style.weight
            editor.selection = area
            editor.apply(.solid)
            let block = document.render(region: area)
            record(
                "capture editor: a pixelate takes the size in hand, and Solid covers the selection in one colour",
                coarse == 2 && document.marks.last?.kind == .solid && rgb(block, 1, 1) == rgb(block, far.0, far.1) && rgb(block, 1, 1) == rgb(block, far.0 / 4, 3),
                "\(String(describing: coarse)) \(String(describing: document.marks.last?.kind)) \(rgb(block, 1, 1)) \(rgb(block, far.0, far.1)) \(rgb(block, far.0 / 4, 3))")
            document.undo()
            document.undo()
            (editor.pixel, editor.blur) = (1, 1)
        }
        editor.selection = area
        canvas.keyDown(with: keyed("", code: 124, flags: .shift))
        record("capture editor: arrows nudge the selection, ten pixels with shift", editor.selection?.minX == area.minX + 10)
        editor.selection = area
        let markCount = document.marks.count
        canvas.keyDown(with: keyed("x"))
        let pixelated = document.render()
        let blockA = rgb(pixelated, Int(area.minX) + 1, Int(area.minY) + 1), blockB = rgb(pixelated, Int(area.minX) + 3, Int(area.minY) + 3)
        record(
            "capture editor: X pixelates the selection and drops it, leaving the tool as it was",
            document.marks.count == markCount + 1 && document.marks.last?.kind == .pixelate && near(document.marks.last?.rect, area)
                && editor.selection == nil && editor.tool == .select && blockA == blockB,
            "\(document.marks.last.map { "\($0.kind)" } ?? "no mark") \(blockA) \(blockB)")
        editor.selection = area
        canvas.keyDown(with: keyed("", code: 51))
        record("capture editor: Delete erases the selection", document.marks.last?.kind == .erase && near(document.marks.last?.rect, area) && editor.selection == nil)
        document.undo()
        editor.selection = area
        canvas.keyDown(with: keyed("s"))
        let dimmed = document.render()
        let outside = rgb(dimmed, Int(w * 0.5), Int(h * 0.5)), inside = rgb(dimmed, Int(area.minX + area.width * 0.25), Int(area.midY))
        record(
            "capture editor: S spotlights the selection by dimming the rest",
            outside.count == 3 && outside[0] < 160 && outside[0] > 60 && inside.count == 3 && inside[0] > 200, "outside \(outside) inside \(inside)")
        document.undo()
        editor.selection = area
        canvas.keyDown(with: keyed("\r", code: 36))
        record(
            "capture editor: Enter crops to the selection, and Uncrop is offered",
            document.crop == area && editor.selection == nil && document.render()?.width == Int(area.width), "\(String(describing: document.crop))")
        document.setCrop(nil)

        canvas.keyDown(with: keyed("n"))
        canvas.mouseDown(with: press(.leftMouseDown, w * 0.1, h * 0.5))
        canvas.mouseUp(with: press(.leftMouseUp, w * 0.1, h * 0.5))
        canvas.mouseDown(with: press(.leftMouseDown, w * 0.1, h * 0.7))
        canvas.mouseUp(with: press(.leftMouseUp, w * 0.1, h * 0.7))
        let counters = document.marks.filter { $0.kind == .counter }
        record(
            "capture editor: N then a click drops a numbered counter in the current ink",
            counters.count == 2 && near(rgb(document.render(), Int(w * 0.1 + u * 4), Int(h * 0.5)), [255, 59, 48]),
            "\(counters.count) counters, \(rgb(document.render(), Int(w * 0.1 + u * 4), Int(h * 0.5)))")
        let (toolBefore, marksBefore) = (editor.tool, document.marks.count)
        canvas.keyDown(with: keyed("b"))
        canvas.keyDown(with: keyed("x"))
        canvas.keyDown(with: keyed("e"))
        let offered = editor.window.contentView.map { labels(in: $0) } ?? []
        record(
            "capture editor: with nothing selected B, X and E pick no tool, and the bar offers no Blur, Pixelate or Erase",
            editor.tool == toolBefore && document.marks.count == marksBefore && !["Blur", "Pixelate", "Erase", "Rectangle", "Oval", "Line"].contains(where: offered.contains)
                && offered.contains("Shape"),
            "\(editor.tool), \(offered.filter { ["Blur", "Pixelate", "Erase", "Shape"].contains($0) })")
        canvas.keyDown(with: keyed("l"))
        drag(CGPoint(x: w * 0.3, y: h * 0.5), CGPoint(x: w * 0.5, y: h * 0.5))
        record(
            "capture editor: L picks Shape as a line and R as a rectangle, and the choice is kept",
            editor.tool == .shape && document.marks.last?.kind == .line && editor.press("r") && editor.shape == .rectangle
                && defaults.string(forKey: CaptureEditor.shapeKey) == CaptureShape.rectangle.rawValue,
            "\(editor.tool) \(editor.shape)")
        document.undo()
        canvas.keyDown(with: keyed("v"))
        _ = editor.window.contentView.flatMap { button("Shape", in: $0) }?.perform(Selector(("accessibilityPerformPress")))
        var forms: [String] = []
        await settle {
            forms = editor.window.contentView.map { labels(in: $0) } ?? []
            return forms.contains("Ellipse")
        }
        record(
            "capture editor: tapping Shape takes the tool and puts its forms on the bar, with nothing over the page and no More Options",
            editor.tool == .shape && editor.panel == nil && ["Rectangle", "Ellipse", "Line", "Colour", "Width"].allSatisfy(forms.contains)
                && !forms.contains("More Options"),
            "\(editor.tool) \(String(describing: editor.panel)) \(forms)")
        _ = editor.window.contentView.flatMap { button("Ellipse", in: $0) }?.perform(Selector(("accessibilityPerformPress")))
        let formed = editor.shape
        editor.shape = .rectangle
        _ = editor.window.contentView.flatMap { button("Width", in: $0) }?.perform(Selector(("accessibilityPerformPress")))
        await settle { editor.panel == .weight }
        let opened = editor.panel
        canvas.keyDown(with: keyed("", code: 53))
        record(
            "capture editor: a form on the bar takes that form, and Esc closes the Width panel and keeps the tool",
            formed == .ellipse && opened == .weight && editor.panel == nil && editor.tool == .shape && editor.window.isVisible,
            "\(formed) \(String(describing: opened))")
        canvas.keyDown(with: keyed("4"))
        let bare = editor.style.color
        canvas.keyDown(with: keyed("4", flags: .option))
        canvas.keyDown(with: keyed("o"))
        drag(CGPoint(x: w * 0.3, y: h * 0.55), CGPoint(x: w * 0.5, y: h * 0.95))
        let oval = document.marks.last
        record(
            "capture editor: ⌥4 picks blue, 4 alone no ink, and O draws an oval with it",
            bare != .blue && editor.style.color == .blue && editor.tool == .shape && editor.shape == .ellipse && oval?.kind == .oval && oval?.style.color == .blue
                && near(rgb(document.render(), Int(w * 0.4), Int(h * 0.55)), inkBlue) && near(rgb(document.render(), Int(w * 0.45), Int(h * 0.85)), red),
            "\(editor.style.color) \(oval.map { "\($0.kind)" } ?? "none") \(rgb(document.render(), Int(w * 0.4), Int(h * 0.55)))")
        canvas.keyDown(with: keyed("v"))
        canvas.mouseDown(with: press(.leftMouseDown, w * 0.4, h * 0.55))
        record("capture editor: Select clicks a mark by its stroke", editor.picked == oval?.id, "\(String(describing: editor.picked))")
        canvas.mouseDragged(with: press(.leftMouseDragged, w * 0.4 + 12, h * 0.55))
        canvas.mouseUp(with: press(.leftMouseUp, w * 0.4 + 12, h * 0.55))
        let movedOval = document.marks.first { $0.id == oval?.id }
        record(
            "capture editor: dragging a picked mark moves it", movedOval.map { abs($0.rect.minX - (oval?.rect.minX ?? 0) - 12) < 0.01 } == true,
            "\(movedOval?.rect.minX ?? -1) from \(oval?.rect.minX ?? -1)")
        canvas.mouseDown(with: press(.leftMouseDown, w * 0.4 + 12, h * 0.55))
        canvas.mouseUp(with: press(.leftMouseUp, w * 0.4 + 12, h * 0.55))
        var pickedBar: [String] = []
        await settle {
            pickedBar = editor.window.contentView.map { labels(in: $0) } ?? []
            return pickedBar.contains("Width")
        }
        record(
            "capture editor: a click on a mark puts its colour and width on the bar and nothing over the page",
            editor.panel == nil && editor.picked == oval?.id && ["Colour", "Width"].allSatisfy(pickedBar.contains) && !pickedBar.contains("More Options"),
            "\(String(describing: editor.panel)) \(pickedBar)")
        let pinsBefore = defaults.data(forKey: CaptureEditor.pinsKey)
        editor.togglePin(CaptureInk.blue.faded(0.5))
        let pinned = editor.pins == [.blue] && editor.isPinned(.blue) && defaults.data(forKey: CaptureEditor.pinsKey) != pinsBefore
        editor.togglePin(.blue)
        record("capture editor: a colour pins to the bar without its opacity and is kept, and unpins", pinned && editor.pins.isEmpty)
        if let pinsBefore { defaults.set(pinsBefore, forKey: CaptureEditor.pinsKey) } else { defaults.removeObject(forKey: CaptureEditor.pinsKey) }
        canvas.keyDown(with: keyed("2", flags: .option))
        record("capture editor: an ink key restyles the picked mark", document.marks.first { $0.id == oval?.id }?.style.color == .yellow)
        canvas.keyDown(with: keyed("", code: 51))
        record(
            "capture editor: Delete removes the picked mark and nothing else",
            !document.marks.contains { $0.id == oval?.id } && document.marks.filter { $0.kind == .counter }.count == 2)
        canvas.keyDown(with: keyed("m"))
        drag(CGPoint(x: w * 0.55, y: h * 0.15), CGPoint(x: w * 0.55 + 100, y: h * 0.15))
        record(
            "capture editor: M measures a drag", document.marks.last.map { $0.kind == .measure && abs($0.to.x - $0.from.x - 100) < 0.01 } == true)
        // each tool's own options
        let clean = document.marks
        func blend(_ ink: [Double], _ a: Double, over page: [Int]) -> [Int] { zip(ink, page).map { Int($0 * 255 * a + Double($1) * (1 - a)) } }
        canvas.keyDown(with: keyed("p"))
        canvas.mouseDown(with: press(.leftMouseDown, w * 0.6, h * 0.3))
        for (x, y) in [(0.65, 0.35), (0.7, 0.3), (0.75, 0.35)] { canvas.mouseDragged(with: press(.leftMouseDragged, w * x, h * y)) }
        canvas.mouseUp(with: press(.leftMouseUp, w * 0.75, h * 0.35))
        var points = 0
        if case .pen(let drawn) = document.marks.last?.kind { points = drawn.count }
        record(
            "capture editor: P then a drag leaves the freehand stroke it followed",
            points == 3 && near(rgb(document.render(), Int(w * 0.65), Int(h * 0.35)), [255, 59, 48]), "\(points) points")
        document.undo()

        canvas.keyDown(with: keyed("h"))
        editor.marker = true
        let yellow = editor.style
        editor.style.color = CaptureInk.blue.faded(0.45)
        let swipe = (x: Int(w * 0.8), y: Int(h * 0.35 + u * 3))
        let pageSwipe = rgb(document.render(), swipe.x, swipe.y)
        drag(CGPoint(x: w * 0.6, y: h * 0.35), CGPoint(x: w * 0.85, y: h * 0.35))
        let swiped = document.marks.last, tinted = rgb(document.render(), swipe.x, swipe.y)
        var isMarker = false
        if case .marker = swiped?.kind { isMarker = true }
        editor.marker = false
        record(
            "capture editor: Highlight as a marker leaves a broad stroke that tints what it crosses, has a width, and is still a highlight",
            isMarker && swiped.flatMap { CaptureTool($0.kind) } == .highlight && swiped?.isHighlight == true && !near(tinted, pageSwipe)
                && editor.kind == .highlight && defaults.bool(forKey: CaptureEditor.markerKey) == false,
            "\(String(describing: swiped?.kind)) \(tinted) over \(pageSwipe)")
        if isMarker { document.undo() }
        editor.style = yellow

        editor.tool = .arrow
        editor.style.color = .green.faded(0.5)
        editor.style.weight = 2
        editor.style.tail = .open
        editor.style.head = .open
        let shaft = CGPoint(x: w * 0.7, y: h * 0.25), tail = CGPoint(x: w * 0.55, y: h * 0.25), head = u * 14
        let wing = (Int(tail.x + head * 0.45), Int(tail.y + head * 0.2175))
        let (pageShaft, pageWing) = (rgb(document.render(), Int(shaft.x), Int(shaft.y)), rgb(document.render(), wing.0, wing.1))
        drag(tail, CGPoint(x: w * 0.85, y: h * 0.25))
        let arrow = document.marks.last
        let inked = rgb(document.render(), Int(shaft.x), Int(shaft.y)), winged = rgb(document.render(), wing.0, wing.1)
        record(
            "capture editor: an arrow is drawn in its tool's colour, opacity, width, head and ends",
            arrow?.kind == .arrow && arrow?.style == editor.style(of: .arrow) && arrow?.style.head == .open
                && near(inked, blend([0.2, 0.78, 0.35], 0.5, over: pageShaft)) && !near(inked, pageShaft) && !near(winged, pageWing),
            "shaft \(inked) over \(pageShaft), wing \(winged) over \(pageWing)")
        if var one = arrow {
            one.style.tail = .none
            document.replace(one)
        }
        record("capture editor: with one end, the arrow's tail has no head", near(rgb(document.render(), wing.0, wing.1), pageWing), "\(rgb(document.render(), wing.0, wing.1))")
        canvas.keyDown(with: keyed("v"))
        func bent() -> CaptureMark? { document.marks.first { $0.id == arrow?.id } }
        func close(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.01 }
        let straight = bent(), tip = CGPoint(x: w * 0.85, y: h * 0.25), dip = h * 0.25 + u * 30
        func pull(_ from: CGPoint, _ to: CGPoint) {
            canvas.mouseDown(with: press(.leftMouseDown, from.x, from.y))
            canvas.mouseDragged(with: press(.leftMouseDragged, to.x, to.y))
            canvas.mouseUp(with: press(.leftMouseUp, to.x, to.y))
        }
        let pageLow = rgb(document.render(), Int(shaft.x), Int(dip))
        pull(shaft, shaft)
        pull(shaft, CGPoint(x: shaft.x, y: dip))
        record(
            "capture editor: a picked arrow's middle drags into a bend, and its line curves through it and off where it ran",
            bent()?.bends == [CGPoint(x: shaft.x, y: dip)] && bent()?.to == tip && near(rgb(document.render(), Int(shaft.x), Int(shaft.y)), pageShaft)
                && !near(rgb(document.render(), Int(shaft.x), Int(dip)), pageLow),
            "\(String(describing: bent()?.bends))")
        pull(tip, CGPoint(x: tip.x, y: dip))
        record(
            "capture editor: an end's dot moves that end alone",
            bent().map { close($0.to, CGPoint(x: tip.x, y: dip)) && close($0.from, tail) } == true && bent()?.bends.count == 1, "\(String(describing: bent()?.knots))")
        if let spot = bent()?.spine[CaptureMark.steps / 2] {
            let o = document.origin, s = document.scale
            canvas.mouseDown(with: NSEvent.mouseEvent(
                with: .leftMouseDown, location: canvas.convert(CGPoint(x: (spot.x + o.x) / s, y: (spot.y + o.y) / s), to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 0)!)
            canvas.mouseUp(with: press(.leftMouseUp, spot.x, spot.y))
            record(
                "capture editor: a double click on an arrow's line adds a point there, in its place along the line",
                bent()?.bends.count == 2 && bent()?.bends.first == spot, "\(String(describing: bent()?.bends))")
        }
        let endMenu = canvas.menu(forArrowAt: CGPoint(x: tip.x, y: dip)), midMenu = canvas.menu(forArrowAt: CGPoint(x: shaft.x, y: dip))
        endMenu?.performActionForItem(at: 3)
        record(
            "capture editor: a right click on an arrow's end offers that end's head alone, and on a point between the line's kind",
            endMenu?.items.map(\.title) == ["None", "Solid", "Open", "Dot", "", "Delete Point"]
                && midMenu?.items.map(\.title) == ["Solid", "Dashed", "Dotted", "", "Delete Point"] && bent()?.style.head == .dot && bent()?.style.tail == CaptureStyle.Head.none,
            "\(endMenu?.items.map(\.title) ?? []) \(midMenu?.items.map(\.title) ?? [])")
        var turned: [Bool] = []
        for bend in [0.0, 0.5, 1] {
            guard var one = bent() else { break }
            one.style.bend = bend
            let spine = one.spine, mid = spine[CaptureMark.steps / 2], a = one.knots[0], b = one.knots[1]
            // off the chord between two knots only when the line is round
            let off = abs((b.x - a.x) * (mid.y - a.y) - (b.y - a.y) * (mid.x - a.x)) / max(hypot(b.x - a.x, b.y - a.y), 1)
            if bend == 1 {
                // three points of a half circle draw it when the line is at its roundest
                var half = one
                half.knots = [CGPoint(x: -100, y: 0), CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 0)]
                if !half.spine.allSatisfy({ abs(hypot($0.x, $0.y) - 100) < 0.5 }) { turned.append(false); continue }
            }
            if bend == 0.5, let knot = spine.firstIndex(where: { hypot($0.x - one.bends[0].x, $0.y - one.bends[0].y) < 0.01 }), knot > 0, knot + 1 < spine.count {
                // short of 0 the line has no corner at a point: it runs on through it the way it came
                let before = CGPoint(x: spine[knot].x - spine[knot - 1].x, y: spine[knot].y - spine[knot - 1].y)
                let after = CGPoint(x: spine[knot + 1].x - spine[knot].x, y: spine[knot + 1].y - spine[knot].y)
                let cosine = (before.x * after.x + before.y * after.y) / max(hypot(before.x, before.y) * hypot(after.x, after.y), 1e-9)
                if cosine < 0.9 { turned.append(false); continue }
            }
            turned.append(one.knots.allSatisfy { knot in spine.contains { hypot($0.x - knot.x, $0.y - knot.y) < 0.01 } } && (bend == 0) == (off < 0.01))
        }
        record("capture editor: however round an arrow's line is, it passes through every one of its points, and at none it is straight between them", turned == [true, true, true], "\(turned)")
        canvas.keyDown(with: keyed("", code: 51))
        let afterKey = bent()?.bends.count
        canvas.menu(forArrowAt: CGPoint(x: tip.x, y: dip))?.performActionForItem(at: 5)
        record(
            "capture editor: Delete drops the point in hand and keeps the arrow, and deleting an end leaves the next point as the end",
            afterKey == 1 && bent()?.bends.isEmpty == true && bent().map { !close($0.to, CGPoint(x: tip.x, y: dip)) && close($0.from, tail) } == true,
            "\(String(describing: afterKey)) \(String(describing: bent()?.knots))")
        if let straight { document.replace(straight) }
        editor.tool = .arrow
        let drawnBefore = document.marks.count
        pull(shaft, CGPoint(x: shaft.x, y: shaft.y + u * 20))
        let carried = bent()?.from.y == tail.y + u * 20 && document.marks.count == drawnBefore && editor.picked == arrow?.id
        editor.tool = .shape
        pull(CGPoint(x: shaft.x, y: shaft.y + u * 20), CGPoint(x: shaft.x + u * 20, y: shaft.y + u * 40))
        record(
            "capture editor: a tool takes hold of a mark of its own under the press, and draws over any other tool's",
            carried && document.marks.count == drawnBefore + 1 && bent()?.from.y == tail.y + u * 20 && editor.picked == nil,
            "\(carried) \(document.marks.count - drawnBefore) \(String(describing: bent()?.from))")
        if document.marks.count == drawnBefore + 1 { document.undo() }
        if let straight { document.replace(straight) }
        canvas.keyDown(with: keyed("v"))
        editor.picked = arrow?.id
        editor.style.head = .dot
        record(
            "capture editor: a picked mark's options are its own, and changing one restyles it and its tool",
            editor.subject == .arrow && document.marks.first { $0.id == arrow?.id }?.style.head == .dot && editor.style(of: .arrow).head == .dot
                && editor.style(of: .pen) == CaptureStyle() && editor.style(of: .highlight).color == .yellow.faded(0.45))
        editor.picked = nil

        canvas.keyDown(with: keyed("r"))
        editor.style = CaptureStyle(color: .black, fill: .blue)
        let filledBox = CGRect(x: w * 0.6, y: h * 0.32, width: w * 0.2, height: h * 0.12), middle = CGPoint(x: filledBox.midX, y: filledBox.midY)
        let pageMiddle = rgb(document.render(), Int(middle.x), Int(middle.y))
        drag(filledBox.origin, CGPoint(x: filledBox.maxX, y: filledBox.maxY))
        let filled = document.marks.last
        record(
            "capture editor: a filled rectangle is its fill inside and its outline at the edge, and a click inside picks it",
            filled?.kind == .box && near(rgb(document.render(), Int(middle.x), Int(middle.y)), inkBlue)
                && near(rgb(document.render(), Int(filledBox.minX), Int(filledBox.midY)), [0, 0, 0]) && document.mark(at: middle)?.id == filled?.id,
            "\(rgb(document.render(), Int(middle.x), Int(middle.y))) \(rgb(document.render(), Int(filledBox.minX), Int(filledBox.midY)))")
        if var hollow = filled {
            hollow.style.fill = nil
            document.replace(hollow)
        }
        record(
            "capture editor: without a fill the rectangle is hollow",
            near(rgb(document.render(), Int(middle.x), Int(middle.y)), pageMiddle) && document.mark(at: middle)?.id != filled?.id)

        editor.tool = .highlight
        let beforeUpLeft = document.marks.count
        drag(CGPoint(x: w * 0.5, y: h * 0.5), CGPoint(x: w * 0.3, y: h * 0.3))
        let upLeft = document.marks.count - beforeUpLeft
        if upLeft > 0 { document.undo() }
        record("capture editor: a highlight dragged up and to the left is kept", upLeft == 1, "\(upLeft) marks")

        editor.tool = .spotlight
        editor.style.dim = 0.8
        editor.style.round = true
        canvas.keyDown(with: keyed("v"))
        editor.selection = area
        let spotBefore = rgb(document.render(), Int(area.minX + area.width * 0.25), Int(area.midY)), cornerLit = rgb(document.render(), Int(area.minX) + 2, Int(area.minY) + 2)
        canvas.keyDown(with: keyed("s"))
        let spot = rgb(document.render(), Int(area.minX + area.width * 0.25), Int(area.midY)), corner = rgb(document.render(), Int(area.minX) + 2, Int(area.minY) + 2)
        record(
            "capture editor: a spotlight takes its tool's dimness and shape, so an ellipse leaves the box's corners dark",
            document.marks.last?.kind == .spotlight && near(spot, spotBefore) && near(corner, cornerLit.map { $0 / 5 }) && !near(corner, cornerLit),
            "inside \(spot) of \(spotBefore), corner \(corner) of \(cornerLit)")
        let overlap = CGPoint(x: area.midX + area.width * 0.15, y: area.midY + area.height * 0.15)
        let overlapLit = rgb(document.render(), Int(overlap.x), Int(overlap.y))
        document.add(CaptureMark(
            kind: .spotlight, from: CGPoint(x: area.midX, y: area.midY), to: CGPoint(x: area.maxX + area.width / 2, y: area.maxY + area.height / 2),
            color: .black))
        let overlapBoth = rgb(document.render(), Int(overlap.x), Int(overlap.y))
        document.undo()
        record("capture editor: where two spotlights overlap the page stays lit", near(overlapBoth, overlapLit), "\(overlapBoth) of \(overlapLit)")
        if let lamp = document.marks.last, lamp.kind == .spotlight {
            let toolBefore = editor.tool, box = lamp.rect
            func lit() -> CaptureMark? { document.marks.first { $0.id == lamp.id } }
            editor.tool = .select
            editor.picked = lamp.id
            canvas.mouseDown(with: press(.leftMouseDown, box.maxX, box.midY))
            canvas.mouseDragged(with: press(.leftMouseDragged, box.maxX + u * 10, box.midY + u * 5))
            canvas.mouseUp(with: press(.leftMouseUp, box.maxX + u * 10, box.midY + u * 5))
            let wide = lit()?.rect ?? .zero
            canvas.mouseDown(with: press(.leftMouseDown, wide.minX, wide.minY))
            canvas.mouseDragged(with: press(.leftMouseDragged, wide.minX + u * 4, wide.minY + u * 4))
            canvas.mouseUp(with: press(.leftMouseUp, wide.minX + u * 4, wide.minY + u * 4))
            let cut = lit()?.rect ?? .zero
            record(
                "capture editor: a picked spotlight's side drags that side alone, and its corner both of its sides",
                abs(wide.maxX - box.maxX - u * 10) < 1 && wide.minX == box.minX && wide.minY == box.minY && wide.height == box.height
                    && abs(cut.minX - wide.minX - u * 4) < 1 && abs(cut.minY - wide.minY - u * 4) < 1 && cut.maxX == wide.maxX && cut.maxY == wide.maxY,
                "\(box) \(wide) \(cut)")
            let centre = CGPoint(x: cut.midX, y: cut.midY), none = canvas.menu(forSpotlightAt: centre)
            editor.style.round = false
            let corners = canvas.menu(forSpotlightAt: centre)
            corners?.performActionForItem(at: 3)
            record(
                "capture editor: a right click on a spotlight's rectangle offers its corners, and an ellipse has none to offer",
                none == nil && corners?.items.count == 4 && lit()?.style.corner == 14 && editor.style(of: .spotlight).corner == 14,
                "\(String(describing: lit()?.style.corner))")
            editor.style.corner = 2
            editor.style.round = lamp.style.round
            document.replace(lamp)
            editor.tool = toolBefore
        }

        func tap(_ label: String, not others: [String]) async -> [String] {
            let more = label == "Spotlight" ? "Corner Radius" : "More Options"
            editor.panel = nil
            _ = editor.window.contentView.flatMap { button(label, in: $0) }?.perform(Selector(("accessibilityPerformPress")))
            await settle { editor.tool.rawValue == label && editor.window.contentView.flatMap { button(more, in: $0) } != nil }
            _ = editor.window.contentView.flatMap { button(more, in: $0) }?.perform(Selector(("accessibilityPerformPress")))
            var shown: [String] = []
            await settle {
                shown = NSApp.windows.filter { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") }
                    .flatMap { $0.contentView.map { labels(in: $0) } ?? [] }
                return editor.panel == .options && shown.contains(label == "Spotlight" ? "Corner Radius" : "Dashed") && !others.contains(where: shown.contains)
            }
            return shown
        }
        let arrowOptions = await tap("Arrow", not: ["Dimness", "Opacity", "Ellipse"])
        let arrowBar = editor.window.contentView.map { labels(in: $0) } ?? []
        record(
            "capture editor: with Arrow in hand the bar shows a colour, a width and More Options, and nothing else of its own",
            ["Colour", "Width", "More Options"].allSatisfy(arrowBar.contains) && !["Fill", "Start", "Dashed", "Pinned Colour"].contains(where: arrowBar.contains),
            "\(arrowBar)")
        record(
            "capture editor: Arrow's More Options has each end's head and the line's kind, and no colour, opacity or width",
            ["Start", "End", "Line", "Open", "Dashed"].allSatisfy(arrowOptions.contains)
                && !["Dimness", "Colour", "Opacity", "Width", "Ellipse"].contains(where: arrowOptions.contains),
            "\(arrowOptions)")
        editor.tool = .spotlight
        editor.style.round = false
        let spotOptions = await tap("Spotlight", not: ["Opacity", "Dashed"])
        record(
            "capture editor: Spotlight's Corner Radius has that only",
            editor.tool == .spotlight && spotOptions.contains("Corner Radius") && !["Opacity", "Dashed", "Start", "Dimness", "Ellipse"].contains(where: spotOptions.contains),
            "\(spotOptions)")
        let barLabels = editor.window.contentView.map { labels(in: $0) } ?? []
        record(
            "capture editor: with Spotlight in hand the bar shows its dimness and shapes, a rectangle's corners, and no colour, width or More Options",
            ["Rectangle", "Ellipse", "Dimness", "Corner Radius", "Undo"].allSatisfy(barLabels.contains)
                && !["Colour", "Width", "More Options"].contains(where: barLabels.contains),
            "\(barLabels)")
        canvas.keyDown(with: keyed("", code: 53))
        record(
            "capture editor: every tool's options are kept for the next capture",
            defaults.data(forKey: CaptureEditor.stylesKey).flatMap { try? JSONDecoder().decode([String: CaptureStyle].self, from: $0) }?["Spotlight"]?.dim == 0.8)
        document.remove(Set(document.marks.map(\.id)).subtracting(clean.map(\.id)))
        canvas.keyDown(with: keyed("m"))
        record("capture editor: a pixel's colour reads as hex", document.hex(at: CGPoint(x: w * 0.5, y: h * 0.5)) == "#FF0000", document.hex(at: CGPoint(x: w * 0.5, y: h * 0.5)) ?? "none")
        editor.copyColor(at: CGPoint(x: w * 0.5, y: h * 0.5))
        record("capture editor: the picker copies that hex", board.string(forType: .string) == "#FF0000")
        let spare = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-next-\(UUID().uuidString).png")
        let next = CaptureEditor(image: document.source, scale: 1, file: spare, source: nil, isTemporary: true, copied: false)
        record("capture editor: the next capture starts on Select, whatever tool was in hand", editor.tool == .measure && next.tool == .select, "\(next.tool)")
        next.window.close()
        try? FileManager.default.removeItem(at: spare)

        // a full page, dragged out
        let long = CGContext(
            data: nil, width: 2880, height: 20000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        long?.setFillColor(CGColor(gray: 1, alpha: 1))
        long?.fill(CGRect(x: 0, y: 0, width: 2880, height: 20000))
        long?.setFillColor(CGColor(gray: 0.2, alpha: 1))
        for row in 0..<2000 { long?.fill(CGRect(x: 80 + row % 7 * 30, y: row * 10, width: 2400 - row % 11 * 90, height: 4)) }
        let kept = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-long-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        if let page = long?.makeImage(), let small = long?.makeImage()?.cropping(to: CGRect(x: 0, y: 0, width: 2880, height: 1800)) {
            let home = kept.appending(path: "page.png"), clock = ContinuousClock()
            try? await CaptureLibrary.write(page, scale: 2, to: home, source: nil)
            let pages = CaptureEditor(image: page, scale: 2, file: home, source: nil, copied: false)
            let choice = pages.export
            pages.export = CaptureExport()
            let encoding = await clock.measure { _ = try? await pages.write(to: kept.appending(path: "encoded.png")) }
            var light: CGImage?
            let lending = await clock.measure {
                async let drawn = CaptureDragCard.light(page)
                _ = try? await pages.lend(to: kept.appending(path: "lent.png"))
                light = await drawn
            }
            let same = await CaptureDragCard.light(small)
            func written(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
            record(
                "capture: a full page is ready to drag out sooner than its file encodes: its file is its library file's copy, its card's image 2880 px a side",
                lending < encoding && written(home) != nil && written(kept.appending(path: "lent.png")) == written(home) && light?.height == 2880
                    && light?.width == 2880 && same === small, "encoding \(encoding), now \(lending)")
            pages.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: 200, y: 200), color: .blue))
            _ = try? await pages.lend(to: kept.appending(path: "marked.png"))
            let marked = CGImageSourceCreateWithURL(kept.appending(path: "marked.png") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            record(
                "capture: and once marked up, its dragged-out file carries the marks",
                marked.map { near(rgb($0, 100, 0), [10, 133, 255]) } == true, marked.map { "\(rgb($0, 100, 0))" } ?? "no file")
            pages.export = choice
            pages.window.close()
        } else {
            record("capture: a full page drawn", false)
        }
        try? FileManager.default.removeItem(at: kept)

        _ = canvas.performKeyEquivalent(with: keyed("0", flags: .command))
        record("capture editor: ⌘0 shows the capture at actual size", abs(editor.zoom - 1) < 0.001, "\(editor.zoom)")
        _ = canvas.performKeyEquivalent(with: keyed("=", flags: .command))
        record("capture editor: ⌘+ zooms in", abs(editor.zoom - 1.5) < 0.001, "\(editor.zoom)")
        _ = canvas.performKeyEquivalent(with: keyed("-", flags: .command))
        _ = canvas.performKeyEquivalent(with: keyed("-", flags: .command))
        record("capture editor: ⌘− zooms out", abs(editor.zoom - 1 / 1.5) < 0.001, "\(editor.zoom)")
        _ = canvas.performKeyEquivalent(with: keyed("1", flags: .command))
        record("capture editor: ⌘1 fits the capture, never enlarging it", canvas.isFitted && editor.zoom <= 1 && editor.zoom > 0, "\(editor.zoom)")

        var controls: [String] = []
        let wanted = CaptureTool.allCases.map(\.rawValue)
            + ["Undo", "Redo", "Zoom In", "Zoom Out", "Zoom to Fit", "Look", "Presets", "Scan for Sensitive Text", "Copy Text", "Copy", "Drag Out", "Export…"]
        await settle { controls = editor.window.contentView.map { labels(in: $0) } ?? []; return wanted.allSatisfy(controls.contains) }
        record(
            "capture editor: its bar offers every tool and every way out",
            wanted.allSatisfy(controls.contains), "missing \(wanted.filter { !controls.contains($0) })")
        let file = editor.file
        editor.window.close()
        record("capture editor: closing keeps the capture", CaptureEditor.open.isEmpty && FileManager.default.fileExists(atPath: file.path))

        // the Library, and macOS screenshots beside Artemis's own
        func write(_ name: String, marked: Bool) -> URL {
            let url = shots.appendingPathComponent(name)
            try? CaptureLibrary.encoded(document.base, scale: 2)?.write(to: url)
            if marked { setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", "1", 1, 0, 0) }
            return url
        }
        _ = write("Holiday.png", marked: false)
        let shot = write("Screenshot selftest.png", marked: true)
        CaptureLibrary.screenshotsFolder = shots
        defaults.set(true, forKey: CaptureLibrary.showsScreenshotsKey)
        var listed = await CaptureLibrary.load()
        record(
            "captures: the Library lists the screenshot folder's screenshots, and no other picture in it",
            listed.contains { $0.url.lastPathComponent == shot.lastPathComponent && $0.isScreenshot }
                && !listed.contains { $0.url.lastPathComponent == "Holiday.png" } && listed.contains { $0.url == file },
            listed.map(\.url.lastPathComponent).joined(separator: ", "))
        let changed = Task { () -> Bool in
            for await _ in CaptureLibrary.changes(in: CaptureLibrary.watched) { return true }
            return false
        }
        try? await Task.sleep(for: .milliseconds(200))
        let late = write("Screenshot later.png", marked: true)
        let heard = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await changed.value }
            group.addTask { try? await Task.sleep(for: .seconds(4)); return false }
            let first = await group.next() ?? false
            changed.cancel()
            return first
        }
        listed = await CaptureLibrary.load()
        record(
            "captures: a screenshot taken while the list is watched is noticed",
            heard && listed.contains { $0.url.lastPathComponent == late.lastPathComponent })
        defaults.set(false, forKey: CaptureLibrary.showsScreenshotsKey)
        listed = await CaptureLibrary.load()
        record(
            "captures: with the setting off the screenshot folder is neither read nor watched",
            !listed.contains(where: \.isScreenshot) && CaptureLibrary.watched == [CaptureLibrary.folder])
        defaults.set(true, forKey: CaptureLibrary.showsScreenshotsKey)

        if let content = window.contentView {
            let was = (manager.isLibraryOpen, manager.isSidebarCollapsed, defaults.object(forKey: LibraryMode.storageKey))
            manager.isSidebarCollapsed = false
            manager.openLibrary(.captures)
            var shown: [String] = []
            await settle(.seconds(6)) { shown = labels(in: content); return shown.contains(file.lastPathComponent) && shown.contains(shot.lastPathComponent) }
            record(
                "captures: the Library's Captures list shows the capture and the screenshot",
                shown.contains(file.lastPathComponent) && shown.contains(shot.lastPathComponent) && shown.contains("Captures"))
            // a screenshot opened and marked up is saved as a new capture; macOS's file is left as it was
            let original = try? Data(contentsOf: shot)
            listed = await CaptureLibrary.load()
            if let capture = listed.first(where: { $0.url.lastPathComponent == shot.lastPathComponent }) {
                let (savedSize, resized) = (defaults.string(forKey: CaptureEditor.sizeKey), CGSize(width: 910, height: 610))
                defer { defaults.set(savedSize, forKey: CaptureEditor.sizeKey) }
                CaptureEditor.show(capture)
                if let first = CaptureEditor.open.first {
                    first.window.setFrame(CGRect(origin: first.window.frame.origin, size: resized), display: false)
                    first.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
                    first.window.close()
                    CaptureEditor.show(capture)
                    record(
                        "capture window: the next editor opens at the size the last one was dragged to",
                        CaptureEditor.open.first?.window.frame.size == resized, "\(String(describing: CaptureEditor.open.first?.window.frame.size))")
                }
                if let opened = CaptureEditor.open.first {
                    opened.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: w, y: h), color: .green))
                    await opened.flush()
                    made.append(opened.file)
                    record(
                        "captures: marking up a macOS screenshot saves a copy in Artemis's folder and leaves the original alone",
                        opened.file.deletingLastPathComponent().path == CaptureLibrary.folder.path
                            && (try? Data(contentsOf: capture.url)) == original && FileManager.default.fileExists(atPath: opened.file.path))
                    opened.window.close()
                } else {
                    record("captures: a screenshot opens in the editor", false)
                }
            }
            (manager.isLibraryOpen, manager.isSidebarCollapsed) = (was.0, was.1)
            defaults.set(was.2, forKey: LibraryMode.storageKey)
        }

        // a private page's capture
        let incognito = makeIncognito(from: manager)
        defer { incognito.windowWillClose() }
        if let hidden = incognito.currentSpace.tabs.first {
            await load(hidden, html: "<html><title>Secret</title><body style='background:#0f0'>s</body></html>", at: "https://secret.selftest.example/")
            await settle { hidden.webView.window != nil && !hidden.webView.bounds.isEmpty }
            let editor = await PageCaptureFlow.take(.visible, of: hidden)
            let kept = await CaptureLibrary.load()
            let temporary = editor?.file
            editor?.document.add(CaptureMark(kind: .box, from: .zero, to: CGPoint(x: 20, y: 20), color: .blue))
            await editor?.flush()
            let shared = await editor?.exported()
            record(
                "capture: a private page's capture is never written to disk, marked up or not, and a share of it is a file of its own",
                temporary.map { !FileManager.default.fileExists(atPath: $0.path) } == true && shared != nil && shared != temporary
                    && shared.map { FileManager.default.fileExists(atPath: $0.path) } == true,
                "\(temporary?.path ?? "none") \(shared?.path ?? "none")")
            record(
                "capture: a private page's capture can be marked up and copied but is never filed in the Library",
                editor != nil && hidden.isPrivate && !kept.contains { $0.url.lastPathComponent.contains("Secret") }
                    && temporary?.deletingLastPathComponent().path != CaptureLibrary.folder.path,
                temporary?.path ?? "no editor")
            editor?.window.close()
            await settle { shared.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true }
            record("capture: and its share's file goes when its editor closes", shared.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false)
            weak var released: CaptureEditor?
            let warned = defaults.object(forKey: CaptureEditor.warnsKey)
            defaults.set(false, forKey: CaptureEditor.warnsKey)
            defer { defaults.set(warned, forKey: CaptureEditor.warnsKey) }
            do {
                let again = await PageCaptureFlow.take(.visible, of: hidden)
                released = again
                again?.window.close()
            }
            await settle(.seconds(5)) { released == nil }
            record("capture: a closed editor lets go of its capture", released == nil)
        } else {
            record("capture: an incognito window has a page to capture", false)
        }
    }
}
#endif
