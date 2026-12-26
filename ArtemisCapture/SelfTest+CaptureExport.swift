// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension SelfTest {
    static func testCaptureExport() async {
        let defaults = UserDefaults.standard
        let keys = [CapturePreset.key, CapturePreset.standingKey, CaptureEditor.exportKey, CaptureKeys.exportCompact]
        let saved = keys.map { defaults.object(forKey: $0) }
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-captureexport-\(UUID().uuidString)"))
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
        func rgb(_ image: CGImage?, _ x: Int, _ y: Int) -> [Int] {
            guard let image, let color = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= 12 } }
        // noise, so a lossy format has something to spend bytes on
        var bytes = [UInt8](repeating: 255, count: 800 * 600 * 4), seed: UInt32 = 7
        for i in stride(from: 0, to: bytes.count, by: 4) {
            for c in 0..<3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[i + c] = UInt8(seed >> 24)
            }
        }
        let noise = bytes.withUnsafeMutableBytes {
            CGContext(
                data: $0.baseAddress, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 3200,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let noise else { return record("capture export: a test image", false) }
        func decoded(_ data: Data?) -> (width: Int, height: Int, type: String, dpi: Double)? {
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { return nil }
            return (
                properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0,
                CGImageSourceGetType(source) as String? ?? "", properties[kCGImagePropertyDPIWidth] as? Double ?? 0)
        }

        let writable = CaptureExport.Format.writable
        record(
            "capture export: PNG, JPEG, HEIC and PDF can be written, and no format this Mac can't encode is offered",
            [.png, .jpeg, .heic, .pdf].allSatisfy(writable.contains)
                && writable.allSatisfy { $0 == .pdf || (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains($0.type.identifier) },
            writable.map(\.rawValue).joined(separator: " "))
        for format in writable where format != .pdf {
            let result = await CaptureExport(format: format).data(for: noise, scale: 2)
            let read = decoded(result?.data)
            record(
                "capture export: \(format.rawValue) comes out as \(format.rawValue), whole, at the capture's resolution",
                read.map { $0.width == 800 && $0.height == 600 && $0.type == format.type.identifier && abs($0.dpi - 144) < 1 } == true,
                read.map { "\($0)" } ?? "unreadable")
        }
        let pdf = await CaptureExport(format: .pdf).data(for: noise, scale: 2)
        let page = pdf.flatMap { CGDataProvider(data: $0.data as CFData) }.flatMap { CGPDFDocument($0) }?.page(at: 1)?.getBoxRect(.mediaBox)
        record("capture export: a PDF is one page the capture's size in points", page?.size == CGSize(width: 400, height: 300), "\(String(describing: page))")
        let halved = await CaptureExport(isHalved: true).data(for: noise, scale: 2)
        record(
            "capture export: 1× halves a Retina capture", decoded(halved?.data).map { $0.width == 400 && $0.height == 300 && abs($0.dpi - 72) < 1 } == true,
            "\(halved?.width ?? 0)×\(halved?.height ?? 0)")
        let sided = await CaptureExport(maxSide: 300).data(for: noise, scale: 2)
        record("capture export: a longest side is kept to", sided?.width == 300 && sided?.height == 225, "\(sided?.width ?? 0)×\(sided?.height ?? 0)")
        let free = await CaptureExport(format: .jpeg, quality: 0.9).data(for: noise, scale: 2)
        let budget = (free?.data.count ?? 0) * 6 / 10
        let fitted = await CaptureExport(format: .jpeg, quality: 0.9, maxBytes: budget).data(for: noise, scale: 2)
        record(
            "capture export: a file size limit is met by lowering quality first, keeping every pixel",
            fitted.map { $0.data.count <= budget && $0.data.count > budget / 2 && $0.width == 800 && $0.quality < 0.9 && $0.quality >= CaptureExport.floor } == true,
            "\(free?.data.count ?? 0) → \(fitted?.data.count ?? 0) of \(budget) at \(fitted?.quality ?? 0)")
        let tight = await CaptureExport(format: .jpeg, quality: 0.9, maxBytes: 20_000).data(for: noise, scale: 2)
        record(
            "capture export: past the least quality, the capture is shrunk to fit",
            tight.map { $0.data.count <= 20_000 && $0.width < 800 && $0.width > 16 } == true, "\(tight?.data.count ?? 0) bytes at \(tight?.width ?? 0) wide")
        let lossless = await CaptureExport(maxBytes: 200_000).data(for: noise, scale: 2)
        record(
            "capture export: a lossless format meets a size limit by shrinking",
            lossless.map { $0.data.count <= 200_000 && $0.width < 800 } == true, "\(lossless?.data.count ?? 0) bytes at \(lossless?.width ?? 0) wide")
        var big = [UInt8](repeating: 255, count: 2600 * 2600 * 4)
        big.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        let bigNoise = big.withUnsafeMutableBytes {
            CGContext(
                data: $0.baseAddress, width: 2600, height: 2600, bitsPerComponent: 8, bytesPerRow: 2600 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
        var squeezed: CaptureExport.Result?
        if let bigNoise { squeezed = await CaptureExport(maxBytes: 1000).data(for: bigNoise, scale: 2) }
        record(
            "capture export: a size limit too small for a large capture still writes it, shrunk until it fits",
            squeezed.map { $0.data.count <= 1000 || $0.width <= 16 || $0.height <= 16 } == true, "\(squeezed?.data.count ?? 0) bytes at \(squeezed?.width ?? 0) wide")

        // the look
        let flat = CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        flat?.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        flat?.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        guard let grey = flat?.makeImage() else { return record("capture export: a flat image", false) }
        let sheet = CaptureDocument(base: grey, scale: 2)
        let plain = rgb(grey, 100, 50)
        sheet.setLook(CaptureLook(padding: 20, backdrop: .white, corner: 10))
        let dressed = sheet.render()
        record(
            "capture look: padding grows the capture on every side by its points, and the backdrop fills it",
            dressed?.width == 280 && dressed?.height == 180 && near(rgb(dressed, 5, 5), [255, 255, 255]) && near(rgb(dressed, 140, 90), plain),
            "\(dressed?.width ?? 0)×\(dressed?.height ?? 0) \(rgb(dressed, 5, 5)) \(rgb(dressed, 140, 90))")
        record(
            "capture look: corners round the capture, not the backdrop",
            near(rgb(dressed, 41, 41), [255, 255, 255]) && near(rgb(dressed, 50, 50), plain), "\(rgb(dressed, 41, 41)) \(rgb(dressed, 50, 50))")
        let corner = sheet.render(region: CGRect(x: 0, y: 0, width: 20, height: 20))
        record(
            "capture look: a selection at a rounded corner copies the capture, not the backdrop",
            corner?.width == 20 && near(rgb(corner, 1, 1), plain), "\(rgb(corner, 1, 1)) of \(plain)")
        sheet.add(CaptureMark(kind: .line, from: CGPoint(x: 0, y: 50), to: CGPoint(x: 200, y: 50), color: .black, weight: 1.8))
        record("capture look: marks stay on the capture as it moves into its padding", near(rgb(sheet.render(), 140, 90), [0, 0, 0]), "\(rgb(sheet.render(), 140, 90))")
        sheet.undo()
        sheet.setLook(CaptureLook(padding: 20, backdrop: .white, corner: 10, shadow: 1))
        let shaded = rgb(sheet.render(), 140, 164)
        record("capture look: a shadow falls below the capture onto the padding", shaded.count == 3 && shaded[0] < 245 && shaded[0] > 100, "\(shaded)")
        var look = CaptureLook()
        for step in 1...5 {
            look.brightness = Double(step) / 10
            sheet.setLook(look, merging: "Brightness")
        }
        let bright = rgb(sheet.render(), 100, 50)
        record("capture look: brightness lightens the capture", bright.count == 3 && bright[0] > plain[0] + 15, "\(bright)")
        sheet.undo()
        record("capture look: a slider's whole run is one undo", sheet.look.brightness == 0 && sheet.look.shadow == 1, "\(sheet.look)")
        sheet.setLook(CaptureLook(padding: 10))
        sheet.setLook(CaptureLook(padding: 10, backdrop: .sky, solid: [1, 0, 0]))
        record("capture look: a chosen colour fills the backdrop in place of a gradient", rgb(sheet.render(), 2, 2) == rgb(sheet.render(), 5, 8) && near(rgb(sheet.render(), 2, 2).map { $0 > 200 ? 255 : $0 < 60 ? 0 : $0 }, [255, 0, 0]), "\(rgb(sheet.render(), 2, 2))")
        sheet.setLook(CaptureLook(padding: 10))
        record("capture look: with no backdrop the padding is clear", sheet.render().flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 2, y: 2) }?.alphaComponent == 0)

        // presets
        let starters = CapturePreset.all
        record(
            "capture presets: a few come ready, one of them covering sensitive text",
            starters.count >= 3 && starters.contains { $0.redacts } && CapturePreset.standing == nil, starters.map(\.name).joined(separator: ", "))
        CapturePreset.standing = starters[0]
        record("capture presets: a ready one can be the default before any is saved", CapturePreset.standing?.id == starters[0].id)
        let mine = CapturePreset(
            name: "Selftest", look: CaptureLook(padding: 24, backdrop: .slate, corner: 8),
            export: CaptureExport(format: .jpeg, quality: 0.7, maxSide: 640))
        CapturePreset.all = starters + [mine]
        CapturePreset.standing = mine
        record("capture presets: a made one is kept and can be the default", CapturePreset.all.last == mine && CapturePreset.standing == mine)

        await load(
            tab, html: "<html><title>Export Page</title><body style='margin:0;background:#0a0'></body></html>",
            at: "https://captureexport.selftest.example/")
        await settle { tab.webView.window != nil && !tab.webView.bounds.isEmpty }
        guard let editor = await PageCaptureFlow.take(.rect(CGRect(x: 10, y: 10, width: 300, height: 200)), of: tab) else {
            return record("capture presets: a capture opens", false)
        }
        made.append(editor.file)
        let scale = editor.document.scale
        let copied = CaptureLibrary.pasteboard.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide
        record(
            "capture presets: the default is applied to a capture as it is taken, and the dressed capture is what is copied",
            editor.document.look == mine.look && editor.export == mine.export && copied == Int(300 * scale + 2 * (24 * scale).rounded()),
            "\(editor.document.look) copied \(copied ?? 0) wide")
        let out = await editor.exported()
        let outRead = out.flatMap { try? Data(contentsOf: $0) }
        record(
            "capture export: Share carries the export, not the Library's PNG",
            out.map { $0.pathExtension == "jpeg" || $0.pathExtension == "jpg" } == true && out != editor.file
                && decoded(outRead).map { $0.type == UTType.jpeg.identifier && $0.width == 640 } == true,
            "\(out?.lastPathComponent ?? "none") \(decoded(outRead).map { "\($0)" } ?? "")")
        record(
            "capture export: a shared export is written in Artemis's own folder inside the temporary one",
            out?.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == CaptureEditor.exports().standardizedFileURL.path
                && CaptureEditor.exports().deletingLastPathComponent().standardizedFileURL.path == URL.temporaryDirectory.standardizedFileURL.path)
        await testTidyUp()
        await editor.apply(starters[1])
        record("capture presets: applying one swaps the look and the export", editor.document.look == starters[1].look && editor.export == starters[1].export)
        record(
            "capture export: the settings in hand are kept for the next capture",
            defaults.data(forKey: CaptureEditor.exportKey).flatMap { try? JSONDecoder().decode(CaptureExport.self, from: $0) } == starters[1].export)
        _ = editor.press("k")
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labels(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            return ((ax(e, "accessibilityLabel") as? String).map { [$0] } ?? [])
                + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { labels(in: $0, depth: depth + 1) } ?? [] }
        }
        var found: [String] = []
        await settle {
            found = NSApp.windows.flatMap { $0.contentView.map { labels(in: $0) } ?? [] }
            return ["Padding", "Corners", "Shadow", "Brightness", "Contrast"].allSatisfy(found.contains)
        }
        record(
            "capture look: K opens its sliders", editor.panel == .look && ["Padding", "Corners", "Shadow", "Brightness", "Contrast"].allSatisfy(found.contains),
            "\(found.filter { ["Padding", "Corners", "Shadow", "Brightness", "Contrast"].contains($0) })")
        editor.panel = nil
        func unnamed(in e: NSObject, depth: Int = 0) -> Int {
            guard depth < 60 else { return 0 }
            // the window's own close, minimise and zoom are named by their subrole
            let isButton = (ax(e, "accessibilityRole") as? NSAccessibility.Role) == .button && ax(e, "accessibilitySubrole") == nil
            return (isButton && (ax(e, "accessibilityLabel") as? String ?? "").isEmpty ? 1 : 0)
                + (ax(e, "accessibilityChildren") as? [Any] ?? []).reduce(0) { $0 + (($1 as? NSObject).map { unnamed(in: $0, depth: depth + 1) } ?? 0) }
        }
        let spoken = editor.window.contentView.map { labels(in: $0) } ?? []
        let silent = CaptureTool.allCases.map(\.rawValue).filter { !spoken.contains($0) }
        record(
            "capture: VoiceOver has a name for every tool, every other button in the editor, and the capture itself",
            silent.isEmpty && spoken.contains("Capture") && spoken.count > CaptureTool.allCases.count && editor.window.contentView.map { unnamed(in: $0) } == 0,
            "unnamed tools \(silent), unnamed buttons \(editor.window.contentView.map { unnamed(in: $0) } ?? -1), \(spoken.count) labels")
        // presets are listed, edited and deleted from the pop-up and from Settings
        record("capture presets: each says what it does in a line", mine.summary == "Slate · 24 pt padding · Rounded · JPEG 70% · ≤ 640 px", mine.summary)
        _ = editor.press("j")
        let popUp = { NSApp.windows.first { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") } }
        await settle { popUp().map { labelled("Edit Selftest", in: $0) != nil } == true }
        let listed = CapturePreset.all.filter { preset in
            ["Apply", "Edit", "Delete"].allSatisfy { labelled("\($0) \(preset.name)", in: popUp()) != nil }
        }
        record("capture presets: J lists every preset, each with apply, edit and delete", listed.count == starters.count + 1, "\(listed.map(\.name))")
        let editOpened = await tapLabelled("Edit Selftest", in: popUp())
        await settle { labelled("Preset Name", in: popUp()) != nil }
        let fields = ["Preset Name", "Padding", "Corners", "Quality", "Longest side", "Cover sensitive text"].filter { labelled($0, in: popUp()) != nil }
        record("capture presets: Edit opens the preset's name and every step it takes", editOpened && fields.count == 6, "\(fields)")
        let usedCurrent = await tapLabelled("Use Current", in: popUp())
        await settle { CapturePreset.all.last?.look == starters[1].look }
        let retaken = CapturePreset.all.last
        record(
            "capture presets: Use Current retakes a preset from the capture, keeping its name and its place as the default",
            usedCurrent && retaken?.id == mine.id && retaken?.name == "Selftest" && retaken?.look == editor.document.look
                && retaken?.export == editor.export && CapturePreset.standing?.id == mine.id,
            "\(usedCurrent) \(retaken?.summary ?? "none")")
        let wentBack = await tapLabelled("Presets", in: popUp())
        let deletePressed = await tapLabelled("Delete Selftest", in: popUp())
        /// presses Delete in the question `window` raised, and says whether it was asked
        func confirm(on window: () -> NSWindow?) async -> Bool {
            await settle { window()?.attachedSheet != nil }
            guard let asked = window()?.attachedSheet else { return false }
            _ = labelled("Delete", in: asked)?.perform(Selector(("accessibilityPerformPress")))
            return true
        }
        let confirmed = await confirm(on: popUp)
        await settle { CapturePreset.all.count == starters.count }
        record(
            "capture presets: Delete asks first, then the preset goes and no default is left",
            wentBack && deletePressed && confirmed && CapturePreset.all == starters && CapturePreset.standing == nil,
            "back \(wentBack) pressed \(deletePressed) asked \(confirmed) default \(CapturePreset.standing?.name ?? "none") \(CapturePreset.all.map(\.name))")
        editor.panel = nil
        var widths: [CGFloat] = []
        for compact in [false, true] {
            await settle(.seconds(5)) { popUp() == nil }
            defaults.set(compact, forKey: CaptureKeys.exportCompact)
            editor.panel = .export
            await settle { popUp() != nil && labelled("Export Size") != nil }
            widths.append(popUp()?.frame.width ?? 0)
            editor.panel = nil
        }
        record(
            "capture export: the panel opens with its large preview, and compact once Settings says so",
            widths.count == 2 && widths[1] > 200 && widths[0] > widths[1] + 200, "\(widths)")
        await settle(.seconds(5)) { popUp() == nil }

        let paneBefore = defaults.string(forKey: "settingsPane")
        lab.reveal("capturesPresets")
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        await settle(.seconds(10)) { settings().map { labelled("Edit \(starters[0].name)", in: $0) != nil } == true }
        let rows = starters.filter { labelled("Edit \($0.name)", in: settings()) != nil && labelled("Delete \($0.name)", in: settings()) != nil }
        record("capture presets: Settings lists every preset with edit and delete", rows.count == starters.count, "\(rows.map(\.name))")
        let added = await tapLabelled("New Preset", in: settings())
        await settle { settings()?.attachedSheet.map { labelled("Preset Name", in: $0) != nil } == true }
        record(
            "capture presets: New Preset in Settings adds one and opens its editor",
            added && CapturePreset.all.count == starters.count + 1 && labelled("Quality", in: settings()?.attachedSheet) == nil
                && labelled("Padding", in: settings()?.attachedSheet) != nil,
            "\(CapturePreset.all.map(\.name))")
        _ = await tapLabelled("Done", in: settings()?.attachedSheet)
        await settle { settings()?.attachedSheet == nil }
        let removePressed = await tapLabelled("Delete New Preset", in: settings())
        let removed = await confirm(on: settings)
        await settle { CapturePreset.all.count == starters.count }
        record("capture presets: Settings deletes one after asking", removePressed && removed && CapturePreset.all == starters, "pressed \(removePressed) asked \(removed) \(CapturePreset.all.map(\.name))")
        lab.reveal(nil)
        settings()?.close()
        defaults.set(paneBefore, forKey: "settingsPane")

        CapturePreset.all = starters
        let staged = out?.deletingLastPathComponent()
        editor.window.close()
        await settle { staged.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true }
        record("capture export: a shared export goes when its window does", staged.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    /// two hours old: another app's files, a leftover from before exports had a folder, and an export of ours; and a fresh export
    private static func testTidyUp() async {
        let disk = FileManager.default, temp = URL.temporaryDirectory.appending(path: "artemis-selftest-tidy-\(UUID().uuidString)")
        defer { try? disk.removeItem(at: temp) }
        let ours = CaptureEditor.exports(in: temp), stale = Date(timeIntervalSinceNow: -7200)
        let kept = ["capture-otherapp.mov", "capture-session", "capture-\(UUID().uuidString)", "capture-drags/one"].map { temp.appending(path: $0) }
        let (old, fresh) = (ours.appending(path: "old"), ours.appending(path: "fresh"))
        do {
            for folder in kept.dropFirst() + [old, fresh] {
                try disk.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: folder.appending(path: "x.png"))
            }
            try Data("x".utf8).write(to: kept[0])
            for file in kept + [old, temp.appending(path: "capture-drags")] { try disk.setAttributes([.modificationDate: stale], ofItemAtPath: file.path) }
        } catch { return record("capture export: the tidy-up's folder is laid out", false, "\(error)") }
        await CaptureEditor.sweep(in: temp)
        let lost = kept.filter { !disk.fileExists(atPath: $0.path) }.map(\.lastPathComponent)
        record("capture export: the tidy-up leaves other apps' files alone, whatever they are called", lost.isEmpty, "lost \(lost)")
        record(
            "capture export: the tidy-up takes our own export an hour old and keeps a fresh one",
            !disk.fileExists(atPath: old.path) && disk.fileExists(atPath: fresh.appending(path: "x.png").path))
    }
}
#endif
