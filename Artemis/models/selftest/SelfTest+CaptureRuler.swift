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
    static func testCaptureRuler() async {
        func drawn(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setFillColor(CGColor(gray: 1, alpha: 1))
            context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.map(draw)
            return context?.makeImage()
        }
        let board = drawn(320, 320) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for row in 0..<8 { for column in 0..<8 where (row + column) % 2 == 1 { context.fill(CGRect(x: column * 40, y: row * 40, width: 40, height: 40)) } }
        }
        let ramp = drawn(340, 40) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 340, height: 40))
            let colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) else { return }
            context.clip(to: CGRect(x: 20, y: 0, width: 300, height: 40))
            context.drawLinearGradient(gradient, start: CGPoint(x: 20, y: 0), end: CGPoint(x: 320, y: 0), options: [])
        }
        let lines = drawn(200, 40) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in [50, 120] { context.fill(CGRect(x: x, y: 0, width: 1, height: 40)) }
        }
        let soft = drawn(200, 40) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 60.5, y: 0, width: 79, height: 40))
        }
        let words = drawn(300, 60) { context in
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: "HI", attributes: [.font: NSFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 100, y: 15)
            CTLineDraw(line, context)
        }
        guard let board, let ramp, let lines, let soft, let words else { return record("capture ruler: fixtures", false) }
        func edges(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, down: Bool = false) -> [Int] {
            CaptureDocument(base: image, scale: 1).edges(through: CGPoint(x: x, y: y), down: down)
        }
        let squares = Array(stride(from: 0, through: 320, by: 40))
        record(
            "capture ruler: a checkerboard's edges are its squares' sides, along a row and down a column",
            edges(board, 100, 100) == squares && edges(board, 100, 100, down: true) == squares, "\(edges(board, 100, 100)) \(edges(board, 100, 100, down: true))")
        record("capture ruler: a gradient is one stretch between its ends, not cut up", edges(ramp, 170, 20) == [0, 20, 320, 340], "\(edges(ramp, 170, 20))")
        record("capture ruler: a 1 px line has an edge either side", edges(lines, 80, 20) == [0, 50, 51, 120, 121, 200], "\(edges(lines, 80, 20))")
        record("capture ruler: a softened edge is one edge", edges(soft, 100, 20).count == 4 && abs(edges(soft, 100, 20)[1] - 60) <= 1, "\(edges(soft, 100, 20))")
        let typed = NSBitmapImageRep(cgImage: words)
        let inked = (0..<300).filter { typed.colorAt(x: $0, y: 22)?.usingColorSpace(.sRGB).map { $0.redComponent < 0.9 } == true }
        let lettered = edges(words, 20, 22)
        record(
            "capture ruler: before a line of text it measures up to the first letter, and each stroke has its edges",
            lettered.count >= 8 && inked.first.map { abs(lettered[1] - $0) <= 1 } == true, "\(lettered) ink \(inked.first ?? -1)…\(inked.last ?? -1)")
        record("capture ruler: outside the capture there is nothing to fit", edges(board, 400, 100).isEmpty)

        let defaults = UserDefaults.standard
        let keys = [CaptureEditor.rulerZoomsKey, CaptureEditor.pixelsKey, CaptureEditor.warnsKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defaults.set(false, forKey: CaptureEditor.warnsKey)
        defaults.set(false, forKey: CaptureEditor.rulerZoomsKey)
        let file = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-ruler-\(UUID().uuidString).png")
        let editor = CaptureEditor(image: board, scale: 1, file: file, source: nil, isTemporary: true, copied: false)
        defer {
            editor.window.close()
            try? FileManager.default.removeItem(at: file)
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        let canvas = editor.canvas, document = editor.document
        await settle { canvas.window != nil && canvas.frame.width > 0 }
        func event(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], again: Bool = false) -> NSEvent {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: again, keyCode: code)!
        }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], again: Bool = false) { canvas.keyDown(with: event(.keyDown, code, flags, again: again)) }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        }
        func ends() -> String { canvas.ruler.map { "\($0.low)…\($0.high)\($0.end.map { $0 ? " high" : " low" } ?? "")" } ?? "none" }
        let (one, two, left, right, up, down, esc): (UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16) = (18, 19, 123, 124, 126, 125, 53)

        canvas.mouseMoved(with: mouse(.mouseMoved, 100, 100))
        key(one)
        record(
            "capture ruler: holding 1 fits a ruler across the square under the pointer, with no tool picked and nothing drawn yet",
            ends() == "80…120" && canvas.ruler?.down == false && editor.tool == .select && document.marks.isEmpty, "\(ends()) \(editor.tool)")
        canvas.mouseMoved(with: mouse(.mouseMoved, 180, 60))
        record("capture ruler: it follows the pointer", ends() == "160…200" && canvas.ruler?.from.y == 60.5, ends())
        canvas.mouseDown(with: mouse(.leftMouseDown, 180, 60))
        canvas.mouseUp(with: mouse(.leftMouseUp, 180, 60))
        let placed = document.marks.last
        record(
            "capture ruler: a click leaves it as a measurement, and the ruler stays in hand",
            document.marks.count == 1 && placed?.kind == .measure && placed?.from == CGPoint(x: 160, y: 60.5) && placed?.to == CGPoint(x: 200, y: 60.5)
                && ends() == "160…200", "\(String(describing: placed?.from)) \(String(describing: placed?.to))")
        key(left)
        record("capture ruler: an arrow with no end picked moves nothing", ends() == "160…200", ends())
        key(left, .shift)
        record("capture ruler: ⇧← picks the left end", ends() == "160…200 low", ends())
        key(left)
        record("capture ruler: ← then jumps it to the next edge out", ends() == "120…200 low", ends())
        key(right)
        key(right)
        record("capture ruler: → brings it back, and never onto the other end", ends() == "160…200 low", ends())
        key(left)
        key(left, .option)
        record("capture ruler: ⌥← moves it one pixel", ends() == "119…200 low", ends())
        for _ in 0..<24 { key(left, .option, again: true) }
        let crawled = canvas.ruler?.low ?? 0
        record("capture ruler: a held ⌥ arrow starts a pixel at a time and speeds up", crawled < 119 - 24 && crawled > 40, ends())
        key(left)
        record("capture ruler: an arrow jumps to the next edge from wherever the end was trimmed to", ends() == "40…200 low", ends())
        for _ in 0..<16 { key(left, again: true) }
        record("capture ruler: and stops at the capture's side", ends() == "0…200 low", ends())
        key(right, .shift)
        key(right)
        record("capture ruler: ⇧→ from the left end picks neither, so → moves nothing", ends() == "0…200", ends())
        key(right, .shift)
        key(right)
        record("capture ruler: ⇧→ again picks the right end, and → jumps it", ends() == "0…240 high", ends())
        canvas.mouseMoved(with: mouse(.mouseMoved, 182, 61))
        record("capture ruler: a pointer that barely moves keeps the ends where they were put", ends() == "0…240 high", ends())
        canvas.keyUp(with: event(.keyUp, one))
        record("capture ruler: letting go of 1 takes it off", canvas.ruler == nil && document.marks.count == 1)
        key(one)
        record("capture ruler: holding 1 again within a second, in the same place, brings it back as it was", ends() == "0…240 high", ends())
        key(esc)
        record("capture ruler: Esc forgets it and fits afresh, and the window stays", ends() == "160…200" && editor.window.isVisible, ends())
        canvas.keyUp(with: event(.keyUp, one))
        key(one)
        record("capture ruler: after Esc there is nothing to bring back", ends() == "160…200", ends())
        key(left, .shift)
        key(left)
        canvas.keyUp(with: event(.keyUp, one))
        try? await Task.sleep(for: .milliseconds(1200))
        key(one)
        record("capture ruler: after more than a second it fits afresh", ends() == "160…200", ends())
        key(left, .shift)
        key(left)
        canvas.keyUp(with: event(.keyUp, one))
        canvas.mouseMoved(with: mouse(.mouseMoved, 60, 60))
        key(one)
        record("capture ruler: held again somewhere else it fits there", ends() == "40…80", ends())
        key(left, .shift)
        canvas.mouseMoved(with: mouse(.mouseMoved, 260, 60))
        record("capture ruler: moving well away drops the picked end and fits there", ends() == "240…280", ends())
        canvas.keyUp(with: event(.keyUp, one))

        canvas.mouseMoved(with: mouse(.mouseMoved, 100, 100))
        key(two)
        record("capture ruler: holding 2 fits one down the square", ends() == "80…120" && canvas.ruler?.down == true && canvas.ruler?.from.x == 100.5, ends())
        key(left, .shift)
        record("capture ruler: with 2 the side arrows pick nothing", ends() == "80…120", ends())
        key(up, .shift)
        key(up)
        record("capture ruler: ⇧↑ picks the top end and ↑ jumps it", ends() == "40…120 low", ends())
        key(down, .shift)
        key(down, .shift)
        key(down)
        key(up, .option)
        record("capture ruler: ⇧↓ picks the bottom end, ↓ jumps it and ⌥↑ trims a pixel", ends() == "40…159 high", ends())
        canvas.mouseDown(with: mouse(.leftMouseDown, 100, 100))
        canvas.mouseUp(with: mouse(.leftMouseUp, 100, 100))
        record(
            "capture ruler: a click leaves the adjusted ruler",
            document.marks.count == 2 && document.marks.last?.from == CGPoint(x: 100.5, y: 40) && document.marks.last?.to == CGPoint(x: 100.5, y: 159))
        key(one)
        canvas.keyUp(with: event(.keyUp, two))
        record("capture ruler: 1 pressed with 2 still down takes over, and letting 2 go leaves it", ends() == "80…120" && canvas.ruler?.down == false, ends())
        canvas.keyUp(with: event(.keyUp, one))
        key(one)
        record("capture ruler: 1 does not bring back what 2 held", ends() == "80…120" && canvas.ruler?.down == false, ends())
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: editor.window)
        record("capture ruler: it goes when the window stops being the key one", canvas.ruler == nil)
        canvas.keyUp(with: event(.keyUp, one))

        defaults.set(true, forKey: CaptureEditor.rulerZoomsKey)
        func lens() -> CGRect? { canvas.scroll.subviews.first { $0 is CaptureLoupe }?.frame }
        canvas.mouseMoved(with: mouse(.mouseMoved, 100, 100))
        key(one)
        let unpicked = lens()
        key(left, .shift)
        let over = lens(), end = canvas.convert(CGPoint(x: 80, y: 100.5), to: canvas.scroll)
        canvas.keyUp(with: event(.keyUp, one))
        record(
            "capture ruler: a picked end has a lens over it, which goes with the ruler",
            unpicked == nil && over.map { abs($0.midX - end.x) < 1 && abs($0.midY - end.y) < 1 } == true && lens() == nil,
            "\(String(describing: over)) over \(end)")
        defaults.set(false, forKey: CaptureEditor.rulerZoomsKey)
        key(one)
        key(left, .shift)
        record("capture ruler: with the setting off a picked end has no lens", canvas.ruler?.end == false && lens() == nil)
        canvas.keyUp(with: event(.keyUp, one))

        editor.inPixels = true
        let pixels = CaptureDocument(base: board, scale: 2)
        pixels.add(CaptureMark(kind: .measure, from: CGPoint(x: 40, y: 100), to: CGPoint(x: 280, y: 100), style: CaptureStyle()))
        let asPoints = pixels.render().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        pixels.inPixels = true
        let asPixels = pixels.render().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        record(
            "capture ruler: measurements read in pixels or points, and the choice is kept",
            document.inPixels && defaults.bool(forKey: CaptureEditor.pixelsKey) && asPoints != nil && asPoints != asPixels)
    }
}
#endif
