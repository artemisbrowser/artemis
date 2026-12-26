// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension SelfTest {
    /// a 4k page of text and one noisy picture, dressed and marked: what each step of an export costs; then a capture of
    /// a page of noise against encoding it, a sweep of the temporary folder against listing it, a copy of the dressed
    /// capture against rendering it, and five pages of it opened from the Library against opening them decoded
    static func testCaptureSpeed() async {
        let (w, h) = (3840, 2160)
        guard let page = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = page.data
        else { return record("capture speed: a test image", false) }
        page.setFillColor(CGColor(gray: 1, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "The quick brown fox jumps over the lazy dog, 0123456789, and keeps on running past the fold.",
            attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]))
        for row in 0..<48 {
            page.textPosition = CGPoint(x: 80, y: h - 60 - row * 44)
            CTLineDraw(line, page)
        }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 7
        for y in 400..<1600 {
            for x in 2000..<3600 {
                for c in 0..<3 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    bytes[y * page.bytesPerRow + x * 4 + c] = UInt8(seed >> 24)
                }
            }
        }
        guard let image = page.makeImage() else { return record("capture speed: a test image", false) }
        func dress(_ document: CaptureDocument) {
            document.setLook(CaptureLook(padding: 40, backdrop: .sky, corner: 10, shadow: 0.6))
            document.add(CaptureMark(kind: .arrow, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 900, y: 600), color: .red))
            document.add(CaptureMark(kind: .blur, from: CGPoint(x: 40, y: 20), to: CGPoint(x: 700, y: 60), color: .red))
            document.add(CaptureMark(kind: .text("Here"), from: CGPoint(x: 400, y: 400), to: CGPoint(x: 400, y: 400), color: .blue))
        }
        let document = CaptureDocument(base: image, scale: 2)
        dress(document)
        let clock = ContinuousClock()
        func ms(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }
        var rendered: CGImage?
        let first = ms(clock.measure { rendered = document.render() })
        let again = ms(clock.measure { rendered = document.render() })
        guard let rendered else { return record("capture speed: the capture renders", false) }
        var costs = ["render \(first) then \(again) ms"]
        for format in [CaptureExport.Format.png, .jpeg, .heic, .pdf] {
            let start = clock.now
            let result = await CaptureExport(format: format, quality: 0.8).data(for: rendered, scale: 2)
            costs.append("\(format.rawValue) \(ms(clock.now - start)) ms \((result?.data.count ?? 0) / 1000) kB")
        }
        let start = clock.now
        let capped = await CaptureExport(format: .jpeg, quality: 0.8, maxBytes: 500_000).data(for: rendered, scale: 2)
        costs.append("JPEG under 500 kB \(ms(clock.now - start)) ms \((capped?.data.count ?? 0) / 1000) kB q \(capped?.quality ?? 0)")
        record("capture speed: a dressed, marked 4k capture renders in under 300 ms", max(first, again) < 300, costs.joined(separator: ", "))

        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-capturespeed-\(UUID().uuidString)"))
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = board
        let tab = CapturePage(webView: lab.page(selected: true))
        var made: [URL] = []
        defer {
            CaptureLibrary.pasteboard = clipboard
            board.releaseGlobally()
            CaptureEditor.open.forEach { $0.window.close() }
            made.forEach { try? FileManager.default.removeItem(at: $0) }
            lab.close(tab.webView)
        }
        await load(tab, html: """
            <html><body style="margin:0"><canvas id="c"></canvas><script>
            const c = document.getElementById("c"), r = devicePixelRatio;
            c.width = innerWidth * r; c.height = innerHeight * r; c.style.width = innerWidth + "px"; c.style.height = innerHeight + "px";
            const g = c.getContext("2d"), d = g.createImageData(c.width, c.height); let s = 7;
            for (let i = 0; i < d.data.length; i++) { s = (s * 1664525 + 1013904223) >>> 0; d.data[i] = i % 4 == 3 ? 255 : s >>> 24; }
            g.putImageData(d, 0, 0);
            </script></body></html>
            """, at: "https://capture.selftest.example/noise")
        await settle { tab.webView.window != nil && !tab.webView.bounds.isEmpty }
        /// the longest main-thread wait while `work` runs, and the longest of those that ended before `opened` held
        func longestWait(until opened: @escaping @MainActor () -> Bool = { false }, during work: () async -> Void) async -> (before: Duration, all: Duration) {
            let beat = Task { @MainActor in
                var (last, before, longest) = (ContinuousClock.now, Duration.zero, Duration.zero)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2))
                    let now = ContinuousClock.now
                    if !opened() { before = max(before, now - last) }
                    (longest, last) = (max(longest, now - last), now)
                }
                return (before, longest)
            }
            try? await Task.sleep(for: .milliseconds(20))
            await work()
            beat.cancel()
            return await beat.value
        }
        // a wait that ends with the editor open holds its window's first layout, not the capture's work
        var (waits, overall, encodes, size) = ([Duration](), [Duration](), [Duration](), "")
        var taken: CaptureDocument?
        for _ in 0..<3 {
            let opened = CaptureEditor.open.count
            var editor: CaptureEditor?
            let (before, longest) = await longestWait(until: { CaptureEditor.open.count != opened }) {
                editor = await PageCaptureFlow.take(.visible, of: tab)
            }
            (waits, overall) = (waits + [before], overall + [longest])
            guard let editor else { break }
            made.append(editor.file)
            let base = editor.document.base
            taken = editor.document
            size = "\(base.width)×\(base.height)"
            encodes.append(clock.measure { _ = CaptureLibrary.encoded(base, scale: editor.document.scale) })
            editor.window.close()
        }
        let (wait, encode) = (waits.min() ?? .zero, encodes.min() ?? .zero)
        record(
            "capture speed: until its editor opens, taking a capture leaves the main thread free while its PNG is encoded",
            encodes.count == 3 && wait < encode / 2,
            "\(size) noise, PNG encode \(ms(encode)) ms, longest main-thread wait before the editor opens \(ms(wait)) ms, with it \(ms(overall.min() ?? .zero)) ms")

        let temp = FileManager.default.temporaryDirectory
        let crowded = temp.appending(path: "artemis-selftest-crowded-\(UUID().uuidString)"), exports = CaptureEditor.exports(in: crowded)
        try? FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: crowded) }
        for index in 0..<5000 { FileManager.default.createFile(atPath: exports.appending(path: "\(index)").path, contents: nil) }
        var (holds, listings, entries) = ([Duration](), [Duration](), 0)
        for _ in 0..<3 {
            holds.append(await longestWait { await CaptureEditor.sweep(in: crowded) }.all)
            listings.append(clock.measure { entries = ((try? FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)) ?? []).count })
        }
        let (hold, listing) = (holds.min() ?? .zero, listings.min() ?? .zero)
        record(
            "capture speed: sweeping the leftover exports a crash left leaves the main thread free",
            hold < max(listing / 2, .milliseconds(10)),
            "\(entries) entries in the exports folder, listing them \(ms(listing)) ms, longest main-thread wait while sweeping them \(ms(hold)) ms")

        let marked = CaptureEditor(image: image, scale: 2, file: temp.appending(path: "capture-speed-\(UUID().uuidString).png"), source: nil, isTemporary: true, copied: false)
        made.append(marked.file)
        dress(marked.document)
        try? await Task.sleep(for: .milliseconds(500))
        var (copies, renders, same) = ([Duration](), [Duration](), true)
        for _ in 0..<3 {
            copies.append(await longestWait { await marked.copyImage() }.all)
            var whole: CGImage?
            renders.append(clock.measure { whole = marked.document.render() })
            var expected: Data?
            if let whole { expected = await CaptureExport().data(for: whole, scale: 2)?.data }
            same = same && expected != nil && board.data(forType: .png) == expected
        }
        let (copy, render) = (copies.min() ?? .zero, renders.min() ?? .zero)
        record(
            "capture speed: copying a dressed, marked 4k capture leaves the main thread free while its look is drawn",
            copy < render / 2,
            "render \(ms(render)) ms, longest main-thread wait while copying it \(ms(copy)) ms")
        record("capture speed: a dressed capture copies the very pixels it renders", same)

        let pages = 5
        guard let sheet = CGContext(
            data: nil, width: image.width, height: image.height * pages, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return record("capture speed: a long capture", false) }
        for page in 0..<pages { sheet.draw(image, in: CGRect(x: 0, y: page * image.height, width: image.width, height: image.height)) }
        let library = temp.appending(path: "capture-speed-\(UUID().uuidString).png")
        made.append(library)
        if let long = sheet.makeImage() { try? await CaptureExport().data(for: long, scale: 2)?.data.write(to: library) }
        func decoded() -> CGImage? {
            CGImageSourceCreateWithURL(library as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
        }
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace
        var (matches, opens, shows) = ([Duration](), [Duration](), [Duration]())
        for _ in 0..<3 {
            guard let spare = decoded(), let fresh = decoded(), let screen,
                let matched = CGContext(
                    data: nil, width: spare.width, height: spare.height, bitsPerComponent: 8, bytesPerRow: 0, space: screen,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return record("capture speed: the long capture decodes", false) }
            matches.append(clock.measure { matched.draw(spare, in: CGRect(x: 0, y: 0, width: spare.width, height: spare.height)) })
            opens.append(await longestWait {
                _ = CaptureEditor(image: fresh, scale: 2, file: library, source: nil, copied: false)
                try? await Task.sleep(for: .milliseconds(800))
            }.all)
            CaptureEditor.open.filter { $0.file == library }.forEach { $0.window.close() }
            shows.append(await longestWait {
                await CaptureEditor.show(library, source: nil, isScreenshot: false)
                try? await Task.sleep(for: .milliseconds(800))
            }.all)
            CaptureEditor.open.filter { $0.file == library }.forEach { $0.window.close() }
        }
        let (match, opened, shown) = (matches.min() ?? .zero, opens.min() ?? .zero, shows.min() ?? .zero)
        record(
            "capture speed: a long capture opened from the Library is matched to the screen off the main thread",
            shown < opened - match / 2,
            "\(image.width)x\(image.height * pages), matching it to the screen \(ms(match)) ms, longest main-thread wait opening it "
                + "as decoded \(ms(opened)) ms, from the Library \(ms(shown)) ms")

        /// what `document` draws onto a bitmap in the screen's colour space, fitted 760 wide and at 1:1, told it is `space`
        func drawn(_ document: CaptureDocument, onto space: CGColorSpace?) -> [Data] {
            let (wide, high) = (CGFloat(document.base.width), CGFloat(document.base.height))
            let sizes = [(760 / wide, CGSize(width: 760, height: (760 * high / wide).rounded())), (1, CGSize(width: min(wide, 1200), height: min(high, 800)))]
            return sizes.compactMap { fit, size in
                guard let screen,
                    let context = CGContext(
                        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: screen,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return nil }
                context.interpolationQuality = .medium
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: fit, y: -fit)
                document.draw(in: context, screen: space)
                return context.data.map { Data(bytes: $0, count: context.bytesPerRow * Int(size.height)) }
            }
        }
        var long: CaptureDocument?
        if let fresh = decoded() {
            long = CaptureDocument(base: fresh, scale: 2)
            long?.matched = await CaptureDocument.matched(fresh, to: screen)
        }
        let documents = [taken, long].compactMap { $0 }
        record(
            "capture speed: a capture matched to the screen draws there the very pixels it draws unmatched",
            screen != nil && documents.count == 2
                && documents.allSatisfy { $0.matched?.colorSpace == screen && drawn($0, onto: screen) == drawn($0, onto: nil) },
            "\(documents.filter { $0.matched != nil }.count) of \(documents.count) matched, the taken one by its capture")
    }
}
#endif
