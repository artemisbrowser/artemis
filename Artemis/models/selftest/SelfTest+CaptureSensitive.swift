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
    static func testCaptureSensitive(manager: TabManager) async {
        func heard(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            let label = e.responds(to: Selector(("accessibilityLabel"))) ? e.value(forKey: "accessibilityLabel") as? String : nil
            let children = e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil
            return (label.map { [$0] } ?? []) + (children ?? []).flatMap { ($0 as? NSObject).map { heard(in: $0, depth: depth + 1) } ?? [] }
        }
        let kinds = { (text: String) in CaptureSensitive.matches(in: text).map(\.kind) }
        let cases: [(String, [CaptureSensitive.Kind])] = [
            ("Write to ada@example.com today", [.email]),
            ("Card 4242 4242 4242 4242 exp 12/28", [.card]),
            ("1234 5678 9012 3456", []),
            ("Forgot password?", []),
            ("Order 20261204 shipped", []),
        ]
        for (text, wanted) in cases {
            record("capture sensitive: “\(text)” reads as \(wanted.map(\.title))", kinds(text) == wanted, "\(kinds(text).map(\.title))")
        }
        record(
            "capture sensitive: the warning names what it found",
            CaptureSensitive.phrase([.card, .email]) == "an email address and a card number"
                && CaptureSensitive.phrase([.email, .phone, .card]) == "an email address, a phone number and a card number")

        // what each line holds of the kinds Scan only lists, by kind
        let corpus: [(String, [CaptureSensitive.Kind])] = [
            ("Signed off by Grace Hopper", [.name]), ("From: Alan Turing", [.name]), ("Meeting with Katherine Johnson at noon", [.name]),
            ("Dr. Margaret Hamilton", [.name]), ("Thanks, Linus Torvalds", [.name]), ("Barack Obama replied to your comment", [.name]),
            ("Assigned to Maria Garcia", [.name]), ("John Smith and Emily Clark joined", [.name, .name]), ("Ada", []), ("Save As", []),
            ("New Folder", []), ("System Settings", []), ("Spring Greens Tart", []), ("Open With Preview", []), ("San Francisco weather", []),
            ("Mission Control", []), ("Saltmarsh Kitchen", []), ("Add to Reading List", []), ("Privacy Policy", []),
            ("https://example.org/account", [.link]), ("Visit www.harbour.example.org today", [.link]), ("docs.example.com/guide", [.link]),
            ("go to example.net", [.link]), ("example.com/files/a.pdf", [.link]), ("Version 2.4.1", []), ("e.g. this", []), ("Total: 4.50", []),
            ("ada@example.com", []), ("q3-report.pdf", [.file]), ("Downloaded budget-2026.xlsx", [.file]), ("IMG_2041.HEIC", [.file]),
            ("backup.tar.gz", [.file]), ("Artemis-1.2.dmg 14 MB", [.file]), ("holiday photo (1).jpg", [.file]), ("archive.zip and notes.txt", [.file, .file]),
            ("v1.2", []), ("Mr. Smith", []), ("the end.", []), ("index.html", []),
        ]
        for kind in [CaptureSensitive.Kind.name, .link, .file] {
            var (hit, extra, missed) = (0, 0, 0)
            var wrong: [String] = []
            for (text, wanted) in corpus {
                let found = kinds(text).filter { $0 == kind }.count, due = wanted.filter { $0 == kind }.count
                hit += min(found, due)
                extra += max(0, found - due)
                missed += max(0, due - found)
                if found != due { wrong.append("\(text): \(found) of \(due)") }
            }
            let precision = Double(hit) / Double(max(1, hit + extra)), recall = Double(hit) / Double(max(1, hit + missed))
            record(
                "capture sensitive: \(kind.heading) are found with precision and recall of 0.85 or better on the fixture lines",
                precision >= 0.85 && recall >= 0.85, String(format: "precision %.2f recall %.2f (%d found, %d extra, %d missed) ", precision, recall, hit, extra, missed) + "\(wrong)")
        }
        let sheet = CGContext(
            data: nil, width: 1000, height: 520, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        sheet?.setFillColor(CGColor(gray: 1, alpha: 1))
        sheet?.fill(CGRect(x: 0, y: 0, width: 1000, height: 520))
        for (index, text) in ["Signed off by Grace Hopper", "Download q3-report.pdf from harbour-office.example.org", "Mail ada@example.com"].enumerated() {
            sheet?.textPosition = CGPoint(x: 40, y: 440 - index * 70)
            sheet.map {
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])), $0)
            }
        }
        let coder = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("https://codes.selftest.example/ticket/41".utf8)])
        if let code = coder?.outputImage.flatMap({ CIContext().createCGImage($0, from: $0.extent) }) {
            sheet?.interpolationQuality = .none
            sheet?.draw(code, in: CGRect(x: 700, y: 40, width: 200, height: 200))
        }
        let tall = CGContext(
            data: nil, width: 1200, height: 9000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        tall?.setFillColor(CGColor(gray: 1, alpha: 1))
        tall?.fill(CGRect(x: 0, y: 0, width: 1200, height: 9000))
        let row = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Row after row of plain words to read, none of them a secret",
            attributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]))
        for index in 0..<140 {
            tall?.textPosition = CGPoint(x: 40, y: 8940 - index * 64)
            tall.map { CTLineDraw(row, $0) }
        }
        if let tall = tall?.makeImage(), let dot = tall.cropping(to: CGRect(x: 0, y: 0, width: 8, height: 8)) {
            let scans = (0..<5).map { _ in Task { await CaptureSensitive.scan(tall) } }
            try? await Task.sleep(for: .milliseconds(400))
            let clock = ContinuousClock(), start = clock.now
            _ = await CaptureExport().data(for: dot, scale: 1)
            let waited = clock.now - start
            var read = 0
            for scan in scans { read += await scan.value.lines.count }
            record(
                "capture sensitive: five tall scans at once leave the shared pool free: an encode asked for meanwhile is back within 100 ms",
                waited < .milliseconds(100) && clock.now - start > .milliseconds(100) && read > 0, "encode \(waited), \(read) lines")
            let file = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-tall-\(UUID().uuidString).png")
            let page = CaptureEditor(image: tall, scale: 1, file: file, source: nil, isTemporary: true, copied: false)
            await page.read()
            let all = page.scan?.lines ?? [], boxes = (0..<30).map { CGRect(x: 20, y: 2000 + $0 * 24, width: 900, height: 400) }
            let each = clock.measure {
                for box in boxes { _ = all.map { CaptureSensitive.inked($0.rect, of: tall).insetBy(dx: -1, dy: -1).integral.intersection(box) }.filter { !$0.isEmpty } }
            }
            var laid: [[CGRect]] = []
            let once = await clock.measure { for box in boxes { laid.append(await page.lines(.blur, in: box).map(\.rect)) } }
            let fresh = all.map { CaptureSensitive.inked($0.rect, of: tall).insetBy(dx: -1, dy: -1).integral.intersection(boxes[29]) }.filter { !$0.isEmpty }
            record(
                "capture sensitive: Only Text dragged over a tall page fits each line once, the first time the selection reaches it, in a fifth of the time",
                all.count > 100 && laid.last == fresh && !fresh.isEmpty && once * 5 < each, "\(all.count) lines, every line each time \(each), now \(once)")
            page.window.close()
        }
        if let image = sheet?.makeImage() {
            let seen = await CaptureSensitive.scan(image)
            // left of the QR code
            let covers = seen.lines.map { CaptureSensitive.inked($0.rect, of: image).insetBy(dx: -1, dy: -1) }, page = NSBitmapImageRep(cgImage: image)
            var bare = 0, ink = 0
            for y in 0..<520 {
                for x in 0..<680 where (page.colorAt(x: x, y: y)?.redComponent ?? 1) < 0.9 {
                    ink += 1
                    if !covers.contains(where: { $0.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) }) { bare += 1 }
                }
            }
            let slack = zip(seen.lines, covers).map { $1.height / $0.rect.height }.max() ?? 9
            record(
                "capture sensitive: each line's cover holds every pixel of its ink and is no taller than the box it was read in",
                seen.lines.count == 3 && ink > 1000 && bare == 0 && slack <= 1.1, "\(seen.lines.count) lines, \(bare) of \(ink) ink pixels bare, \(slack)")
            let by = Dictionary(grouping: seen.hits, by: \.kind)
            let qr = by[.code]?.first
            record(
                "capture sensitive: a scan sorts a name, a file name, a web address, an email address and a QR code into their kinds, and finds no face in text",
                by[.name]?.map(\.text) == ["Grace Hopper"] && by[.file]?.map(\.text) == ["q3-report.pdf"] && by[.link]?.count == 1 && by[.email]?.count == 1
                    && by[.face] == nil && qr?.text == "https://codes.selftest.example/ticket/41",
                "\(seen.hits.map { "\($0.kind.title) \($0.text)" })")
            record(
                "capture sensitive: the QR code's box is the code, top-left origin",
                qr.map { abs($0.rect.midX - 800) < 12 && abs($0.rect.midY - 380) < 12 && $0.rect.width > 180 && $0.rect.width < 240 } == true,
                "\(String(describing: qr?.rect.integral))")
            record(
                "capture sensitive: only emails, phones, cards, IBANs, keys, addresses and passwords are secrets",
                CaptureSensitive.Kind.allCases.filter(\.isSecret) == [.email, .phone, .card, .iban, .key, .address, .password])
        } else {
            record("capture sensitive: a drawn fixture", false)
        }

        let spot = CGRect(x: 0, y: 0, width: 10, height: 10)
        let known = CaptureSensitive.Hit(id: 4, kind: .email, text: "a@b.example", rect: spot)
        let doubtful = ["tok_9f3", "Harbour", "x7Q2"].map { CaptureSensitive.Unsure(text: $0, line: $0, rect: spot) }
        let read = CaptureSensitive.Scan(lines: [], hits: [known], unsure: doubtful, codes: [])
        let judged = read.hits(adding: [true, false, true], asked: 3)
        record(
            "capture sensitive: what the model calls a secret joins the hits as a key, and what it clears doesn't",
            judged.map(\.text) == ["a@b.example", "tok_9f3", "x7Q2"] && judged.map(\.id) == [4, 5, 6] && judged.dropFirst().allSatisfy { $0.kind == .key },
            "\(judged.map(\.text))")
        record(
            "capture sensitive: no verdict, or one for another number of strings, leaves the hits as the patterns found them",
            read.hits(adding: nil, asked: 3) == [known] && read.hits(adding: [true, true], asked: 3) == [known]
                && read.hits(adding: [false, false, false], asked: 3) == [known] && read.hits(adding: [true, true], asked: 2).count == 3)

        let defaults = UserDefaults.standard
        let keys = [CapturePreset.key, CapturePreset.standingKey, CaptureEditor.exportKey, CaptureEditor.warnsKey, CaptureEditor.pixelatesKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-capturesensitive-\(UUID().uuidString)"))
        keys.forEach { defaults.removeObject(forKey: $0) }
        let tab = manager.newTab(url: nil, select: true)
        var made: [URL] = []
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            CaptureLibrary.pasteboard.releaseGlobally()
            CaptureLibrary.pasteboard = clipboard
            CaptureEditor.open.forEach { $0.window.close() }
            made.forEach { try? FileManager.default.removeItem(at: $0) }
            manager.close(tab)
        }
        await load(
            tab,
            html: "<html><title>Invoice</title><body style='margin:24px;background:#fff;color:#000;font:26px Helvetica;line-height:2'>"
                + "<div>Invoice for the harbour office</div><div>Write to ada@example.com today</div>"
                + "<div>Card 4242 4242 4242 4242 exp 12/28</div><div>Thank you for your custom</div></body></html>",
            at: "https://capturesensitive.selftest.example/")
        await settle { tab.webView.window != nil && !tab.webView.bounds.isEmpty }
        guard let editor = await PageCaptureFlow.take(.rect(CGRect(x: 0, y: 0, width: 620, height: 300)), of: tab) else {
            return record("capture sensitive: a capture opens", false)
        }
        made.append(editor.file)
        await editor.read()
        let found = editor.hits.map(\.kind)
        let bounds = CGRect(origin: .zero, size: editor.document.size)
        record(
            "capture sensitive: a capture's email address and card number are found, inside the capture",
            found.contains(.email) && found.contains(.card) && editor.hits.allSatisfy { bounds.contains($0.rect) && $0.rect.height < bounds.height / 3 },
            "\(editor.hits.map { "\($0.kind.title) \($0.text) \($0.rect.integral)" })")
        record("capture sensitive: all of them are readable until covered", editor.exposed == editor.hits.filter(\.kind.isSecret) && !editor.exposed.isEmpty)
        let secrets = editor.exposed.count
        guard let email = editor.hits.first(where: { $0.kind == .email }) else { return }

        _ = editor.press("d")
        await settle { editor.exposed.isEmpty }
        let covers = { editor.document.marks.filter { $0.hit != nil } }
        record(
            "capture sensitive: D opens Scan and blurs every hit",
            editor.panel == .scan && editor.exposed.isEmpty && covers().count == secrets && covers().allSatisfy { $0.kind == .blur },
            "\(covers().map(\.kind))")
        editor.pixelates = true
        record(
            "capture sensitive: Pixelate swaps every cover, and is kept",
            covers().count == secrets && covers().allSatisfy { $0.kind == .pixelate } && defaults.bool(forKey: CaptureEditor.pixelatesKey))
        record("capture sensitive: a preset made now covers sensitive text", editor.preset(named: "x").redacts)
        editor.setCovered([email], false)
        record(
            "capture sensitive: a hit's switch uncovers just that one",
            editor.exposed.map(\.id) == [email.id] && covers().count == secrets - 1)
        editor.panel = .scan
        let emails = editor.hits.filter { $0.kind == .email }
        var offered: [String] = []
        await settle {
            offered = NSApp.windows.filter { $0 != editor.window && $0.isVisible }.flatMap { $0.contentView.map { heard(in: $0) } ?? [] }
            return offered.contains("Cover All Email Addresses")
        }
        record(
            "capture sensitive: Scan lists what it found by kind, each kind and each item with its own switch",
            ["Cover All Email Addresses", "Cover All Card Numbers", "Cover ada@example.com"].allSatisfy(offered.contains), "\(offered.filter { $0.hasPrefix("Cover") })")
        editor.setCovered(emails, true)
        let marksCovered = editor.document.marks.count
        editor.setCovered(editor.hits.filter { $0.kind == .card }, false)
        record(
            "capture sensitive: a kind's switch covers or uncovers all of that kind and nothing else",
            emails.allSatisfy(editor.isCovered) && editor.exposed.allSatisfy { $0.kind == .card } && !editor.exposed.isEmpty
                && editor.document.marks.count < marksCovered, "\(editor.exposed.map(\.kind.title))")
        editor.document.undo()
        editor.setCovered([email], false)
        editor.escape()
        record("capture sensitive: Esc closes an open panel and keeps the editor", editor.panel == nil && editor.window.isVisible)
        // Tab reaches text fields always, and every control once the system's keyboard navigation is on
        for (panel, name, fields) in [(CaptureEditor.Panel.look, "Look", 0), (.export, "Export", 2), (.presets, "Presets", 1), (.scan, "Scan", 0)] {
            let before = Set(NSApp.windows.map(\.windowNumber))
            editor.panel = panel
            await settle(.seconds(5)) { NSApp.windows.contains { !before.contains($0.windowNumber) && $0.isVisible } }
            try? await Task.sleep(for: .milliseconds(500))
            let popover = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }
            popover?.makeKey()
            var stops: [ObjectIdentifier] = []
            var trail: [String] = []
            for _ in 0..<40 {
                if let stop = popover?.firstResponder, stop !== popover {
                    let reached = ObjectIdentifier((stop as? NSText)?.delegate as? NSView ?? stop)
                    if stops.contains(reached) { break }
                    stops.append(reached)
                    trail.append("\(type(of: stop))/\(((stop as? NSText)?.delegate).map { "\(type(of: $0))" } ?? "-")")
                }
                if let popover, let tab = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: popover.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
                {
                    popover.sendEvent(tab)
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
            editor.escape()
            await settle(.seconds(5)) { popover?.isVisible != true }
            record(
                "capture panels: Tab walks \(name)'s controls and comes back round, and Esc closes it",
                popover != nil && stops.count >= max(fields, NSApp.isFullKeyboardAccessEnabled ? 1 : 0) && stops.count < 40 && editor.panel == nil
                    && popover?.isVisible != true && editor.window.isVisible,
                "\(stops.count) stops \(trail), keyboard navigation \(NSApp.isFullKeyboardAccessEnabled)")
        }

        CaptureLibrary.pasteboard.clearContents()
        editor.copyGuarded()
        await settle { editor.warning?.window.isVisible == true }
        record(
            "capture sensitive: Copy with an address still readable asks first and copies nothing yet",
            editor.warning?.messageText == "This has an email address." && CaptureLibrary.pasteboard.data(forType: .png) == nil,
            editor.warning?.messageText ?? "no sheet")
        if let sheet = editor.warning?.window { editor.window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        await settle { editor.warning == nil && CaptureLibrary.pasteboard.data(forType: .png) != nil }
        record(
            "capture sensitive: its first button covers it and then copies",
            editor.exposed.isEmpty && CaptureLibrary.pasteboard.data(forType: .png) != nil)

        editor.setCovered([email], false)
        defaults.set(false, forKey: CaptureEditor.warnsKey)
        CaptureLibrary.pasteboard.clearContents()
        let copies = CaptureLibrary.pasteboard.changeCount
        editor.copyGuarded()
        await settle { CaptureLibrary.pasteboard.changeCount != copies }
        record(
            "capture sensitive: with the warning off Copy just copies",
            editor.warning == nil && CaptureLibrary.pasteboard.data(forType: .png) != nil && editor.exposed.count == 1)
        defaults.removeObject(forKey: CaptureEditor.warnsKey)

        for (verb, ask) in [("Save", editor.save), ("Share", editor.share)] {
            ask()
            await settle { editor.warning?.window.isVisible == true }
            let titles = editor.warning?.buttons.map(\.title) ?? []
            if let sheet = editor.warning?.window { editor.window.endSheet(sheet, returnCode: .alertThirdButtonReturn) }
            await settle { editor.warning == nil }
            record(
                "capture sensitive: \(verb) asks first too, and Cancel leaves the capture as it was",
                titles == ["Pixelate It", "\(verb) Anyway", "Cancel"] && editor.warning == nil && editor.exposed.count == 1
                    && editor.window.attachedSheet == nil, "\(titles)")
        }

        guard let redacted = CapturePreset.all.first(where: \.redacts) else { return record("capture sensitive: a redacting preset", false) }
        await editor.apply(redacted)
        record("capture sensitive: a redacting preset covers what is readable", editor.exposed.isEmpty)

        editor.copyText()
        await settle { CaptureLibrary.pasteboard.string(forType: .string) != nil }
        let text = CaptureLibrary.pasteboard.string(forType: .string) ?? ""
        record(
            "capture sensitive: Copy Text copies the capture's words, line by line",
            text.contains("Invoice for the harbour office") && text.contains("Thank you") && text.split(separator: "\n").count >= 4, text)
        editor.selection = CGRect(x: 0, y: 0, width: bounds.width, height: email.rect.minY - 4)
        CaptureLibrary.pasteboard.clearContents()
        _ = editor.press("t")
        await settle { CaptureLibrary.pasteboard.string(forType: .string) != nil }
        let part = CaptureLibrary.pasteboard.string(forType: .string) ?? ""
        record("capture sensitive: T with a selection copies only its text", part.contains("Invoice") && !part.contains("example.com"), part)
        let (before, lines) = (editor.document.marks.count, editor.scan?.lines.count ?? 0)
        editor.selection = bounds
        _ = editor.press("x", shift: true)
        await settle { editor.document.marks.count > before }
        let strips = editor.document.marks.suffix(from: before)
        record(
            "capture sensitive: ⇧X on a selection pixelates each line of text in it and leaves the rest of the box alone",
            lines >= 4 && strips.count == lines && strips.allSatisfy { $0.kind == .pixelate && bounds.contains($0.rect) }
                && strips.reduce(0) { $0 + $1.rect.width * $1.rect.height } < bounds.width * bounds.height * 0.6 && editor.selection == nil,
            "\(strips.count) strips for \(lines) lines")
        editor.document.undo()
        editor.textOnly = true
        editor.selection = bounds
        _ = editor.press("b")
        await settle { editor.document.marks.count > before }
        record(
            "capture sensitive: with Text Only on, B blurs each line of text in the selection",
            editor.document.marks.count == before + lines && editor.document.marks.last?.kind == .blur,
            "\(editor.document.marks.count - before) marks")
        editor.document.undo()
        editor.selection = bounds
        _ = editor.press("b", shift: true)
        record(
            "capture sensitive: ⇧B with Text Only on covers the whole box",
            editor.document.marks.count == before + 1 && editor.document.marks.last?.rect == bounds, "\(editor.document.marks.count - before) marks")
        editor.document.undo()
        editor.textOnly = false
        editor.selection = nil
        editor.window.close()

        CapturePreset.standing = redacted
        let copiesBefore = CaptureLibrary.pasteboard.changeCount
        guard let standing = await PageCaptureFlow.take(.rect(CGRect(x: 0, y: 0, width: 620, height: 300)), of: tab) else {
            return record("capture sensitive: a capture with a redacting preset opens", false)
        }
        made.append(standing.file)
        let written = FileManager.default.fileExists(atPath: standing.file.path)
        record(
            "capture sensitive: with a redacting preset, only the covered capture reaches the clipboard and the disk",
            CaptureLibrary.pasteboard.changeCount == copiesBefore + 1 && standing.exposed.isEmpty && written,
            "\(CaptureLibrary.pasteboard.changeCount - copiesBefore) copies, written \(written)")
        standing.window.close()
    }
}
#endif
