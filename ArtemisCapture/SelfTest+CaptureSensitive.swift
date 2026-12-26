// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension SelfTest {
    static func testCaptureSensitive() async {
        func heard(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            let label = e.responds(to: Selector(("accessibilityLabel"))) ? e.value(forKey: "accessibilityLabel") as? String : nil
            let children = e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil
            return (label.map { [$0] } ?? []) + (children ?? []).flatMap { ($0 as? NSObject).map { heard(in: $0, depth: depth + 1) } ?? [] }
        }
        let kinds = { (text: String) in CaptureSensitive.matches(in: text).map(\.kind) }
        /// records a check that needs Vision's reading, or notes it skipped when Vision failed on this Mac
        func recordRead(_ name: String, _ failure: String?, _ ok: Bool, _ detail: String) {
            if let failure { note("\(name): skipped, Vision couldn't read text on this Mac (\(failure))") } else { record(name, ok, detail) }
        }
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
            var read = 0, failures: Set<String> = []
            for scan in scans {
                read += await scan.value.lines.count
                if let failure = await scan.value.failure { failures.insert(failure) }
            }
            recordRead(
                "capture sensitive: five tall scans at once leave the shared pool free: an encode asked for meanwhile is back within 100 ms", failures.first,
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
            recordRead(
                "capture sensitive: Only Text dragged over a tall page fits each line once, the first time the selection reaches it, in a fifth of the time",
                page.scan?.failure, all.count > 100 && laid.last == fresh && !fresh.isEmpty && once * 5 < each,
                "\(all.count) lines, every line each time \(each), now \(once)")
            page.window.close()
        }
        if let image = sheet?.makeImage() {
            let crowd = (0..<24).map { _ in Task { await CaptureSensitive.scan(image) } }
            var finished = 0
            for scan in crowd { finished += await scan.value.lines.isEmpty ? 0 : 1 }
            record("capture sensitive: twenty-four captures read at once are all read", finished == crowd.count, "\(finished) read")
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
            recordRead(
                "capture sensitive: each line's cover holds every pixel of its ink and is no taller than the box it was read in", seen.failure,
                seen.lines.count == 3 && ink > 1000 && bare == 0 && slack <= 1.1, "\(seen.lines.count) lines, \(bare) of \(ink) ink pixels bare, \(slack)")
            let by = Dictionary(grouping: seen.hits, by: \.kind)
            let qr = by[.code]?.first
            recordRead(
                "capture sensitive: a scan sorts a name, a file name, a web address, an email address and a QR code into their kinds, and finds no face in text",
                seen.failure, by[.name]?.map(\.text) == ["Grace Hopper"] && by[.file]?.map(\.text) == ["q3-report.pdf"] && by[.link]?.count == 1 && by[.email]?.count == 1
                    && by[.face] == nil && qr?.text == "https://codes.selftest.example/ticket/41",
                "\(seen.hits.map { "\($0.kind.title) \($0.text)" })")
            record(
                "capture sensitive: the QR code's box is the code, top-left origin",
                qr.map { abs($0.rect.midX - 800) < 12 && abs($0.rect.midY - 380) < 12 && $0.rect.width > 180 && $0.rect.width < 240 } == true,
                "\(String(describing: qr?.rect.integral))")
            CaptureSensitive.readFailure = CocoaError(.featureUnsupported)
            let failed = await CaptureSensitive.scan(image)
            let file = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-unread-\(UUID().uuidString).png")
            let reader = CaptureEditor(image: image, scale: 1, file: file, source: nil, isTemporary: true, copied: false)
            await reader.read()
            let unread = reader.scan
            CaptureSensitive.readFailure = nil
            record(
                "capture sensitive: a recogniser that fails leaves the scan and the editor's reading failed with its error, not clean",
                failed.failure != nil && failed.lines.isEmpty && unread?.failure != nil,
                "\(failed.failure ?? "no failure"), editor \(unread?.failure ?? "no failure")")
            await reader.read(again: true)
            record(
                "capture sensitive: after a failed read the editor reads again when next asked",
                reader.scan?.failure != failed.failure && (reader.scan?.failure != nil || reader.scan?.lines.count == 3),
                "\(reader.scan?.lines.count ?? 0) lines \(reader.scan?.failure ?? "")")
            reader.window.close()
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
        let keys = [CapturePreset.key, CapturePreset.standingKey, CaptureEditor.exportKey, CaptureEditor.warnsKey, CaptureEditor.pixelatesKey, CaptureEditor.blurKey, CaptureEditor.pixelKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-capturesensitive-\(UUID().uuidString)"))
        keys.forEach { defaults.removeObject(forKey: $0) }
        let tab = CapturePage(webView: lab.page(selected: true))
        var made: [URL] = []
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            CaptureLibrary.pasteboard.releaseGlobally()
            CaptureLibrary.pasteboard = clipboard
            CaptureEditor.open.forEach { $0.window.close() }
            made.forEach { try? FileManager.default.removeItem(at: $0) }
            lab.close(tab.webView)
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
        if let failure = editor.scan?.failure {
            return note("capture sensitive: the capture editor's records: skipped, Vision couldn't read text on this Mac (\(failure))")
        }
        let found = editor.hits.map(\.kind)
        let bounds = CGRect(origin: .zero, size: editor.document.size)
        record(
            "capture sensitive: a capture's email address and card number are found, inside the capture",
            found.contains(.email) && found.contains(.card) && editor.hits.allSatisfy { bounds.contains($0.rect) && $0.rect.height < bounds.height / 3 },
            "\(editor.hits.map { "\($0.kind.title) \($0.text) \($0.rect.integral)" })")
        record("capture sensitive: all of them are readable until covered", editor.exposed == editor.hits.filter(\.kind.isSecret) && !editor.exposed.isEmpty)
        let secrets = editor.exposed.count
        guard let email = editor.hits.first(where: { $0.kind == .email }) else { return }
        await startingStrengths(of: editor.document.source)
        [CaptureEditor.blurKey, CaptureEditor.pixelKey].forEach { defaults.removeObject(forKey: $0) }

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

        await dragOutAsks(of: editor.document.source)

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

    /// a pull on Drag Out asks what Copy asks, and its answer holds for the next pull. No free pull is moved here: a real drag
    /// session would follow the Mac's own pointer
    private static func dragOutAsks(of image: CGImage) async {
        let editor = CaptureEditor(
            image: image, scale: 1, file: URL.temporaryDirectory.appending(path: "dragout-\(UUID().uuidString).png"), source: nil, isTemporary: true,
            copied: false)
        let window = editor.window, folder = CaptureEditor.exports()
        defer { window.close() }
        await editor.read()
        func find<View: NSView>(_ type: View.Type, in view: NSView?) -> View? {
            view.flatMap { ($0 as? View) ?? $0.subviews.lazy.compactMap { find(type, in: $0) }.first }
        }
        await settle(.seconds(10)) { find(CaptureDragSource.self, in: window.contentView) != nil }
        guard let source = find(CaptureDragSource.self, in: window.contentView), let email = editor.hits.first(where: { $0.kind == .email }) else {
            return record("capture drag: the bar has Drag Out", false)
        }
        func mouse(_ type: NSEvent.EventType, _ away: CGFloat = 0) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 100 + away, y: 100), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func folders() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        /// presses and moves, answering the question with `answer`; whether it asked, and the folders written meanwhile
        func pull(_ answer: NSApplication.ModalResponse, muting: Bool = false) async -> (asked: Bool, wrote: Int) {
            let before = folders()
            guard editor.asksBeforeDrag else { return (false, 0) }
            source.mouseDown(with: mouse(.leftMouseDown))
            source.mouseDragged(with: mouse(.leftMouseDragged, 12))
            await settle { editor.warning?.window.isVisible == true }
            try? await Task.sleep(for: .milliseconds(500))
            let asked = editor.warning != nil, wrote = folders().subtracting(before).count
            source.mouseUp(with: mouse(.leftMouseUp))
            if muting { editor.warning?.suppressionButton?.state = .on }
            if let sheet = editor.warning?.window { window.endSheet(sheet, returnCode: answer) }
            await settle { editor.warning == nil }
            return (asked, wrote)
        }
        /// the secrets still readable in the file a free press writes, nil if none is written, and whether letting go removes it
        func press() async -> (readable: [String]?, removed: Bool) {
            let before = folders()
            source.mouseDown(with: mouse(.leftMouseDown))
            var file: URL?
            await settle(.seconds(5)) {
                file = folders().subtracting(before).first.map { folder.appending(path: $0) }
                    .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil).first }
                return file.flatMap(NSImage.init(contentsOf:)) != nil
            }
            let written = file.flatMap(NSImage.init(contentsOf:))?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            source.mouseUp(with: mouse(.leftMouseUp))
            await settle { folders().subtracting(before).isEmpty }
            let removed = folders().subtracting(before).isEmpty
            guard let written else { return (nil, removed) }
            let reader = CaptureEditor(
                image: written, scale: 1, file: URL.temporaryDirectory.appending(path: "dragged-\(UUID().uuidString).png"), source: nil,
                isTemporary: true, copied: false)
            defer { reader.window.close() }
            await reader.read()
            return (reader.scan?.failure == nil ? reader.exposed.map(\.text) : nil, removed)
        }

        let secrets = editor.exposed.count
        let cancelled = await pull(.alertThirdButtonReturn)
        record("capture drag: a pull with readable secrets asks, and nothing is written while the question is up", cancelled == (true, 0), "\(cancelled)")
        record("capture drag: after Cancel the next pull asks again", editor.asksBeforeDrag && editor.exposed.count == secrets)

        let blurred = await pull(.alertFirstButtonReturn), covered = await press()
        record(
            "capture drag: Blur Them covers them, and the next pull carries the covered picture",
            blurred.asked && editor.exposed.isEmpty && !editor.asksBeforeDrag && covered.readable == [], "readable in the file \(covered.readable ?? ["no file"])")
        editor.document.remove(Set(editor.document.marks.map(\.id)))

        editor.setCovered([email], true)
        let anyway = await pull(.alertSecondButtonReturn), plain = await press()
        record(
            "capture drag: Drag Anyway leaves the next pull free to carry the picture as it is",
            anyway.asked && !editor.asksBeforeDrag && plain.readable?.count == secrets - 1, "\(plain.readable ?? ["no file"])")
        record("capture drag: a file written by a press that never became a drag is removed on release", covered.removed && plain.removed)
        editor.setCovered([email], false)
        record("capture drag: a secret readable since Drag Anyway makes the next pull ask again", editor.asksBeforeDrag, "\(editor.exposed.map(\.text))")

        let muted = await pull(.alertThirdButtonReturn, muting: true)
        editor.panel = .scan
        func switches(in view: NSView?) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view?.subviews.flatMap { switches(in: $0) } ?? [] }
        /// the panel's last switch, under one for each thing found
        func toggle() -> NSSwitch? {
            NSApp.windows.filter(\.isVisible).flatMap { switches(in: $0.contentView) }.min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        }
        await settle(.seconds(5)) { toggle()?.state == .off }
        let off = toggle()?.state == .off, quiet = !editor.asksBeforeDrag
        toggle()?.performClick(nil)
        await settle { CaptureEditor.warns }
        record(
            "capture drag: Don't warn me again turns the Scan panel's switch off, and the switch turns the question back on",
            muted.asked && off && quiet && CaptureEditor.warns && editor.asksBeforeDrag,
            "switch \(toggle() == nil ? "missing" : off ? "off" : "on"), asked while off \(!quiet), warns after \(CaptureEditor.warns)")
        editor.panel = nil
        UserDefaults.standard.removeObject(forKey: CaptureEditor.warnsKey)
    }

    /// covers over sensitive text start at the top of the range until a strength is set, which then wins; needs neither strength stored
    private static func startingStrengths(of image: CGImage) async {
        let editor = CaptureEditor(
            image: image, scale: 1, file: URL.temporaryDirectory.appending(path: "strengths-\(UUID().uuidString).png"), source: nil, isTemporary: true,
            copied: false)
        defer { editor.window.close() }
        await editor.read()
        guard let email = editor.hits.first(where: { $0.kind == .email }) else { return record("capture sensitive: a starting strength", false, "no hit") }
        let most = CaptureStyle.strengths.upperBound, plain = CGRect(x: CGFloat(image.width) - 60, y: 2, width: 50, height: 16)
        func dragged(_ action: CaptureAction, over area: CGRect) -> CaptureMark? {
            editor.selection = area
            editor.apply(action)
            return editor.document.marks.last
        }
        func weights() -> [Double] { editor.document.marks.filter { $0.hit != nil }.map(\.style.weight) }

        let over = [CaptureAction.blur, .pixelate].map { dragged($0, over: email.rect.insetBy(dx: -4, dy: -4))?.style.weight }
        record("capture sensitive: a cover dragged over sensitive text starts at the strongest", over == [most, most], "\(over)")
        editor.document.remove(Set(editor.document.marks.map(\.id)))
        let beside = [CaptureAction.pixelate, .blur].map { dragged($0, over: plain)?.style.weight }
        record("capture sensitive: a cover dragged over anything else starts as it did", beside == [1, 1], "\(beside)")
        await editor.redact()
        let scanned = weights()
        record("capture sensitive: Scan's covers start at the strongest", !scanned.isEmpty && scanned.allSatisfy { $0 == most }, "\(scanned)")

        guard let mark = editor.document.marks.last(where: { $0.hit == nil }) else { return }
        editor.picked = mark.id
        editor.blur = 0.5
        record(
            "capture sensitive: a strength set on one cover leaves the others as they were",
            editor.pickedMark?.style.weight == 0.5 && weights() == scanned, "\(editor.pickedMark?.style.weight ?? 0) \(weights())")
        editor.picked = nil
        editor.setCovered([email], false)
        editor.setCovered([email], true)
        let own = editor.document.marks.first { $0.hit == email.id }?.style.weight
        record("capture sensitive: a strength once set is where the next cover starts, sensitive or not", own == 0.5, "\(own ?? 0)")
        editor.panel = .scan
        editor.blur = 2
        record("capture sensitive: Scan's slider still moves every cover it made", weights().allSatisfy { $0 == 2 }, "\(weights())")
        editor.panel = nil
    }
}
#endif
