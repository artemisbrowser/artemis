// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import ImageIO
import SwiftUI

extension Easels: EaselSelfTests {
    func selfTest(_ group: String, in lab: CaptureLab) async {
        switch group {
        case "easelcanvas": await EaselTests(lab: lab, service: self).canvas()
        case "easelprobe": await EaselTests(lab: lab, service: self).probe()
        default: lab.record("easels: the add-on has tests named \(group)", false, "")
        }
    }

    func drop(_ board: NSPasteboard, on canvas: NSView, from source: Any?) -> Bool {
        (canvas as? EaselCanvas)?.drop(board, at: .zero, from: source) ?? false
    }

    func holdPen(_ held: Bool, on canvas: NSView) { (canvas as? EaselCanvas)?.tool = held ? .draw(.ink) : .select }

    func playerFrame(ofItem index: Int, on canvas: NSView) -> CGRect? {
        guard let canvas = canvas as? EaselCanvas, canvas.easel.items.indices.contains(index) else { return nil }
        return canvas.videoArea(canvas.easel.items[index])
    }

    func stageDemo(in folder: URL, pictures: [Data]) -> String? {
        guard let made = create(in: folder), let easel = EaselDocument.open(made.id, in: folder) else { return nil }
        let stored = pictures.map { EaselDocument.store($0, in: easel.assets) }
        func picture(_ index: Int) -> (asset: String, size: CGSize)? { stored.indices.contains(index) ? stored[index] : nil }
        var site = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Artemis, a browser for the Mac", at: CGPoint(x: 0, y: 150))
        site.asset = picture(0)?.asset
        var notes = EaselItem.link(
            URL(string: "https://github.com/artemisbrowser/artemis/releases")!, title: "Releases · artemisbrowser/artemis", at: CGPoint(x: 0, y: 236))
        notes.asset = picture(1)?.asset
        var items: [EaselItem] = [
            .text("Welcome home.", size: .title, at: .zero, width: 300),
            .text("A free sidebar browser for the Mac, with spaces, Peek and split view, and ads blocked from the first page.", at: CGPoint(x: 0, y: 58), width: 290),
            site, notes,
            .text("Moving from Arc", size: .heading, at: CGPoint(x: 0, y: 340)),
            .text("· Bring the Arc sidebar over\n· Export the easels from Arc\n· Try Peek and split view", at: CGPoint(x: 0, y: 374)),
        ]
        if let top = picture(0) { items.append(.image(asset: top.asset, size: top.size, at: CGPoint(x: 340, y: 0))) }
        if let release = picture(1) { items.append(.image(asset: release.asset, size: release.size, at: CGPoint(x: 340, y: 320))) }
        let swoop = (0...24).map { step -> CGPoint in
            let t = CGFloat(step) / 24
            return CGPoint(x: 210 * t, y: 46 + 4 * sin(t * 14))
        }
        items += [
            EaselItem.drawn(.oval, through: [CGPoint(x: -12, y: 330), CGPoint(x: 186, y: 368)], color: .orange, weight: 2),
            EaselItem.drawn(.arrow, through: [CGPoint(x: 250, y: 430), CGPoint(x: 330, y: 400)], color: .blue, weight: 4),
            EaselItem.drawn(.ink, through: swoop, color: .red, weight: 2),
        ].compactMap { $0 }
        easel.change { $0 = items }
        easel.rename("Artemis website")
        easel.save()
        return made.id
    }
}

/// the real host, the tooltips it draws noted with their keycaps
private final class NotedHost: AddonHost, AddonDesign {
    let real: AddonHost
    var tips: [(text: String, keys: [String])] = []

    init(_ real: AddonHost) { self.real = real }

    func add(_ command: PageCommand) { real.add(command) }
    var design: AddonDesign { self }
    var capture: CaptureHost { real.capture }
    var intelligence: IntelligenceHost { real.intelligence }
    var easels: EaselHost { real.easels }

    func tooltip(_ view: AnyView, _ text: String) -> AnyView { tooltip(view, text, keys: []) }
    func tooltip(_ view: AnyView, _ text: String, keys: [String]) -> AnyView {
        tips.append((text, keys))
        return real.design.tooltip(view, text, keys: keys)
    }
    func segments(_ title: String, selection: Binding<Int>, labels: [String], width: CGFloat?) -> AnyView {
        real.design.segments(title, selection: selection, labels: labels, width: width)
    }
    func infoButton(_ text: String) -> AnyView { real.design.infoButton(text) }
    func colorSwatch(_ color: Binding<Color>) -> AnyView { real.design.colorSwatch(color) }
    func trafficLights() -> AnyView { real.design.trafficLights() }
    var trafficLightsSize: CGSize { real.design.trafficLightsSize }
    func dragStrip() -> AnyView { real.design.dragStrip() }
    func settingsRow(_ title: String, info: String, setting: String, control: AnyView) -> AnyView {
        real.design.settingsRow(title, info: info, setting: setting, control: control)
    }
}

struct EaselTests {
    let lab: CaptureLab
    let service: Easels
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("easel-selftest-\(UUID().uuidString)", isDirectory: true)

    private func record(_ name: String, _ ok: Bool, _ detail: String = "") { lab.record("easelcanvas: " + name, ok, detail) }

    /// a document still open would go on failing to save once its folder is gone
    private func clear() {
        for made in service.easels(in: folder) { EaselDocument.forget(made.id, in: folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    /// a canvas on a new easel, in a window that is never shown
    private func stage() -> (EaselCanvas, NSWindow)? {
        guard let made = service.create(in: folder), let canvas = service.canvas(made.id, in: folder) as? EaselCanvas else { return nil }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(canvas)
        canvas.pasteboard = NSPasteboard.withUniqueName()
        return (canvas, window)
    }

    /// `at` in canvas points
    private func mouseEvent(_ type: NSEvent.EventType, _ at: CGPoint, on canvas: EaselCanvas, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: canvas.convert(canvas.toView(at), to: nil), modifierFlags: flags, timestamp: 0,
            windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private func mouse(_ type: NSEvent.EventType, _ at: CGPoint, on canvas: EaselCanvas, flags: NSEvent.ModifierFlags = []) {
        guard let event = mouseEvent(type, at, on: canvas, flags: flags) else { return }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    private func drag(_ canvas: EaselCanvas, from: CGPoint, by steps: [CGSize], flags: NSEvent.ModifierFlags = []) {
        mouse(.leftMouseDown, from, on: canvas)
        var at = from
        for step in steps {
            at = CGPoint(x: at.x + step.width, y: at.y + step.height)
            mouse(.leftMouseDragged, at, on: canvas, flags: flags)
        }
        mouse(.leftMouseUp, at, on: canvas)
    }

    private func menu(at: CGPoint, on canvas: EaselCanvas) -> NSMenu? { mouseEvent(.rightMouseDown, at, on: canvas).flatMap { canvas.menu(for: $0) } }

    @discardableResult private func choose(_ title: String, in menu: NSMenu?) -> Bool {
        guard let menu, let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// pictures are stored off the main thread; waits up to 5 s for `easel` to hold `count` items
    private func settle(_ easel: EaselDocument, count: Int) async {
        for _ in 0..<100 where easel.items.count < count { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// pictures are decoded off the main thread; waits up to 5 s for `canvas` to hold `asset` at least `side` pixels long
    private func decoded(_ asset: String, side: CGFloat, on canvas: EaselCanvas) async -> NSImage? {
        for _ in 0..<100 {
            if let image = canvas.picture(asset, side: side), max(image.size.width, image.size.height) >= side { return image }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return canvas.picture(asset, side: side)
    }

    /// a pan moves the items as one picture that matches them at 4, 10 and 25 %, and at rest draws them directly again
    private func movingScene() async {
        guard let (canvas, window) = stage() else { return record("a canvas to pan", false) }
        defer { window.close() }
        canvas.easel.change { items in
            for i in 0..<60 {
                let at = CGPoint(x: CGFloat(i % 10) * 400, y: CGFloat(i / 10) * 320)
                items.append(i % 2 == 0 ? .text("notes on the page, written small", at: at) : .drawn(.ink, through: [at, CGPoint(x: at.x + 300, y: at.y + 200)], color: .blue, weight: 6)!)
            }
        }
        canvas.slowItems = .zero
        func pixels() -> [UInt8] {
            let scale = window.backingScaleFactor
            guard let bitmap = CGContext(
                data: nil, width: Int(canvas.bounds.width * scale), height: Int(canvas.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                let data = bitmap.data
            else { return [] }
            bitmap.translateBy(x: 0, y: CGFloat(bitmap.height))
            bitmap.scaleBy(x: scale, y: -scale)
            let was = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            canvas.effectiveAppearance.performAsCurrentDrawingAppearance { canvas.draw(canvas.bounds) }
            NSGraphicsContext.current = was
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: bitmap.bytesPerRow * bitmap.height))
        }
        func scroll(_ by: Int32) {
            if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: by, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                canvas.scrollWheel(with: event)
            }
        }
        // pixels where either frame shows more than the bare background, and those of them visibly apart
        func compare(_ still: [UInt8], _ moving: [UInt8]) -> (drawn: Int, apart: Int) {
            let ground = Array(still.prefix(4))
            var drawn = 0, apart = 0
            for i in stride(from: 0, to: min(still.count, moving.count) - 3, by: 4) where !still[i..<i + 4].elementsEqual(ground) || !moving[i..<i + 4].elementsEqual(ground) {
                drawn += 1
                if (0..<4).contains(where: { abs(Int(still[i + $0]) - Int(moving[i + $0])) > 48 }) { apart += 1 }
            }
            return (drawn, apart)
        }
        // after frames at rest time the items, each gesture builds the picture, then moves inside it, moves the items, or moves past it
        var ok = true, notes: [String] = []
        let gestures: [(String, () -> Void)] = [
            ("within", { scroll(4) }),
            ("items moved", { canvas.easel.change { items in for i in items.indices { items[i].frame.origin.x += 150 } } }),
            ("past it", { scroll(-200) }),
        ]
        for zoom: CGFloat in [0.04, 0.1, 0.25] {
            for (gesture, then) in gestures {
                // centred on the items, so a pan has room to leave the picture
                canvas.zoomToFit()
                canvas.setZoom(zoom)
                canvas.dropScene()
                _ = (pixels(), pixels(), pixels())
                let frames = canvas.sceneFrames, builds = canvas.sceneBuilds, patches = canvas.scenePatches
                scroll(1)
                _ = pixels()
                then()
                let moving = pixels(), used = canvas.sceneFrames - frames, built = canvas.sceneBuilds - builds, patched = canvas.scenePatches - patches
                try? await Task.sleep(for: .milliseconds(400))
                let still = pixels(), rested = canvas.sceneFrames - frames - used, (drawn, apart) = compare(still, moving)
                canvas.slowItems = .seconds(60)
                let direct = compare(pixels(), still).apart
                canvas.slowItems = .zero
                ok = ok && used == 2 && built == (gesture == "within" ? 1 : 2) && patched == (gesture == "past it" ? 1 : 0) && rested == 1 && canvas.sceneHeld
                    && drawn > 0 && apart == 0 && direct == 0
                notes.append(
                    "\(Int(zoom * 100)) % \(gesture): from the picture \(used), drawn \(built), patched \(patched), after the rest \(rested), held \(canvas.sceneHeld), "
                        + "\(apart) of \(drawn) apart, \(direct) apart from a direct draw")
            }
        }
        record(
            "a pan moves the sheet as one picture at 4, 10 and 25 %, and at rest keeps showing it, as the items look drawn directly", ok,
            notes.joined(separator: "; "))

        // stopped between device pixels, the view comes to rest on the picture's, under a pixel from where it stopped
        canvas.zoomToFit()
        canvas.setZoom(0.1)
        canvas.dropScene()
        _ = (pixels(), pixels(), pixels())
        scroll(1)
        _ = pixels()
        let z = canvas.zoom, before = canvas.origin
        canvas.setZoom(z * 1.3, about: CGPoint(x: 37, y: 53))
        canvas.setZoom(z, about: CGPoint(x: 211, y: 97))
        let px = window.backingScaleFactor * z, stopped = canvas.origin, off = (stopped.x - before.x) * px, between = abs(off - off.rounded()) > 0.05
        _ = pixels()
        let restFrames = canvas.sceneFrames
        try? await Task.sleep(for: .milliseconds(400))
        let restStill = pixels(), restPictured = canvas.sceneFrames == restFrames + 1
        let nudge = max(abs(canvas.origin.x - stopped.x), abs(canvas.origin.y - stopped.y)) * px
        canvas.slowItems = .seconds(60)
        let (restDrawn, restApart) = compare(pixels(), restStill)
        canvas.slowItems = .zero
        record(
            "a pan that stops between device pixels comes to rest on the picture's, under a pixel away, and the still frame is the picture, as the items look drawn directly",
            between && restPictured && nudge <= 0.51 && restDrawn > 0 && restApart == 0,
            String(format: "stopped %.2f px off the grid; still frame from the picture %@; moved %.2f px; ", off - off.rounded(), "\(restPictured)", nudge)
                + "\(restApart) of \(restDrawn) apart from a direct draw")

        // the same against the sheet's edge, where the clamp holds the view off the picture's grid; at 4 % the items show there
        canvas.zoomToFit()
        canvas.setZoom(0.04)
        canvas.dropScene()
        scroll(1_000_000)
        let ez = canvas.zoom, epx = window.backingScaleFactor * ez, edge = canvas.origin.y
        scroll(-50)
        canvas.setZoom(ez * 1.3, about: CGPoint(x: 37, y: 53))
        canvas.setZoom(ez, about: CGPoint(x: 211, y: 97))
        _ = (pixels(), pixels())
        let grid = canvas.origin.y
        scroll(1_000_000)
        _ = pixels()
        let pinned = canvas.origin.y == edge, edgeOff = (edge - grid) * epx, edgeFrames = canvas.sceneFrames
        try? await Task.sleep(for: .milliseconds(400))
        let edgeStill = pixels(), edgePictured = canvas.sceneFrames == edgeFrames + 1, stayed = canvas.origin.y == edge
        canvas.slowItems = .seconds(60)
        let (edgeDrawn, edgeApart) = compare(pixels(), edgeStill)
        canvas.slowItems = .zero
        record(
            "a pan pressed against the sheet's edge off the picture's pixels comes to rest on them inside the edge, and the still frame is the picture",
            pinned && abs(edgeOff - edgeOff.rounded()) > 0.05 && edgePictured && !stayed && edgeDrawn > 0 && edgeApart == 0,
            String(format: "at the edge %@, %.2f px off the grid; still frame from the picture %@; left the edge by %.2f px; ", "\(pinned)", edgeOff - edgeOff.rounded(), "\(edgePictured)", abs(canvas.origin.y - edge) * epx)
                + "\(edgeApart) of \(edgeDrawn) apart from a direct draw")
        canvas.zoomToFit()

        // on screen, a slow sheet renders the picture at rest and a gesture's first frame comes from it; fast, hidden or off screen it holds none
        window.orderFrontRegardless()
        for _ in 0..<100 where !window.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        let visible = window.occlusionState.contains(.visible)
        // AppKit's own draw is the last at rest, so the picture takes its scale from a window's context; `whole` waits for the sheet's too
        func rested(whole: Bool = false) async -> Bool {
            _ = (pixels(), pixels())
            canvas.display()
            for _ in 0..<75 where !canvas.sceneHeld || whole && canvas.sheetBytes == 0 { try? await Task.sleep(for: .milliseconds(20)) }
            return canvas.sceneHeld && (!whole || canvas.sheetBytes > 0)
        }
        canvas.setZoom(0.1)
        canvas.dropScene()
        let held = await rested(whole: true), bytes = canvas.sceneBytes, frames = canvas.sceneFrames, builds = canvas.sceneBuilds
        // at the window's pixel scale, with its 160-point margins; the whole sheet within the view's pixels
        let scale = window.backingScaleFactor, sharp = CGFloat(bytes) >= (canvas.bounds.width + 320) * (canvas.bounds.height + 320) * scale * scale * 4
        let sheetBytes = canvas.sheetBytes, capped = CGFloat(sheetBytes) <= ((canvas.bounds.width * scale).rounded(.up) * 4 + 64) * (canvas.bounds.height * scale).rounded(.up)
        scroll(1)
        let moving = pixels(), first = canvas.sceneFrames == frames + 1 && canvas.sceneBuilds == builds
        try? await Task.sleep(for: .milliseconds(400))
        let (drawn, apart) = compare(pixels(), moving), again = await rested(whole: true)
        canvas.slowItems = .seconds(60)
        scroll(1)
        _ = pixels()
        try? await Task.sleep(for: .milliseconds(400))
        let fast = await !rested() && canvas.sheetBytes == 0
        canvas.slowItems = .zero
        _ = await rested(whole: true)
        canvas.isHidden = true
        _ = pixels()
        try? await Task.sleep(for: .milliseconds(600))
        let hidden = !canvas.sceneHeld && canvas.sheetBytes == 0
        canvas.isHidden = false
        let shown = await rested(whole: true)
        window.orderOut(nil)
        for _ in 0..<50 where canvas.sceneHeld || canvas.sheetBytes > 0 { try? await Task.sleep(for: .milliseconds(20)) }
        let away = !canvas.sceneHeld && canvas.sheetBytes == 0
        record(
            "a slow sheet on screen renders its moving picture and the whole sheet's at rest, so a gesture's first frame comes from it; fast, hidden or off screen it holds neither",
            held && sharp && capped && first && drawn > 0 && apart == 0 && again && fast && hidden && shown && away,
            "visible \(visible); held \(bytes) bytes at \(Int(canvas.bounds.width))x\(Int(canvas.bounds.height)) pt, \(scale)x, sharp \(sharp); the whole sheet \(sheetBytes) bytes, "
                + "within the view's pixels \(capped); first frame from it \(first); \(apart) of \(drawn) apart; again \(again); fast holds none \(fast); hidden \(hidden); shown again \(shown); off screen \(away)")

        canvas.zoomToFit()
        canvas.setZoom(0.25)
        _ = (pixels(), pixels(), pixels())
        canvas.tool = .draw(.ink)
        let pen = canvas.toCanvas(CGPoint(x: 200, y: 200)), penFrames = canvas.sceneFrames
        func along(_ n: Int) -> CGPoint { CGPoint(x: pen.x + CGFloat(n) * 8 / canvas.zoom, y: pen.y + CGFloat(n % 3) * 4 / canvas.zoom) }
        mouse(.leftMouseDown, pen, on: canvas)
        var sketched: [UInt8] = []
        for n in 1...10 {
            mouse(.leftMouseDragged, along(n), on: canvas)
            sketched = pixels()
        }
        let fromPicture = canvas.sceneFrames - penFrames
        canvas.slowItems = .seconds(60)
        let (penDrawn, penApart) = compare(pixels(), sketched)
        canvas.slowItems = .zero
        mouse(.leftMouseUp, along(10), on: canvas)
        canvas.easel.undo()
        canvas.tool = .select
        record(
            "a pen stroke over a slow sheet draws the rest from its picture, the stroke on top, as it looks drawn directly",
            fromPicture == 10 && penDrawn > 0 && penApart == 0,
            "from the picture \(fromPicture) of 10 moves; \(penApart) of \(penDrawn) apart from the frame drawn directly")

        // lifted at rest, the stroke goes over the held picture, and the next frame comes from it
        canvas.zoomToFit()
        canvas.setZoom(0.25)
        canvas.dropScene()
        // the records above leave the window off screen, and only a showing sheet renders at rest
        window.orderFrontRegardless()
        for _ in 0..<100 where !window.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        _ = pixels()
        let heldBefore = await rested(whole: true)
        canvas.tool = .draw(.ink)
        mouse(.leftMouseDown, pen, on: canvas)
        for n in 1...10 { mouse(.leftMouseDragged, along(n), on: canvas) }
        mouse(.leftMouseUp, along(10), on: canvas)
        let liftFrames = canvas.sceneFrames, heldAfter = canvas.sceneHeld && canvas.sheetBytes > 0, lifted = pixels(), liftPictured = canvas.sceneFrames == liftFrames + 1
        canvas.slowItems = .seconds(60)
        let (liftDrawn, liftApart) = compare(pixels(), lifted)
        canvas.slowItems = .zero
        canvas.easel.undo()
        canvas.tool = .select
        record(
            "a pen stroke lifted inside a slow sheet at rest goes over its pictures, and the next frame comes from them, as it looks drawn directly",
            heldBefore && heldAfter && liftPictured && liftDrawn > 0 && liftApart == 0,
            "both pictures held before \(heldBefore), after \(heldAfter); next frame from the picture \(liftPictured); \(liftApart) of \(liftDrawn) apart from a direct draw")

        // ⌘-scroll about the view's centre; each frame of a new picture draws one item while a held one stands in
        window.orderFrontRegardless()
        for _ in 0..<100 where !window.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        let centre = window.convertPoint(toScreen: canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil))
        func zoom(_ by: Int32) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0) else { return }
            event.flags = .maskCommand
            event.location = CGPoint(x: centre.x, y: (NSScreen.screens.first?.frame.height ?? 0) - centre.y)
            if let scroll = NSEvent(cgEvent: event) { canvas.scrollWheel(with: scroll) }
        }
        // 16-point blocks inked in `still` that `moving` leaves bare
        func bare(_ still: [UInt8], _ moving: [UInt8]) -> Int {
            let side = Int(16 * scale), high = Int(canvas.bounds.height * scale), row = still.count / max(high, 1), ground = Array(still.prefix(4))
            func inked(_ frame: [UInt8], _ x: Int, _ y: Int, by: Int) -> Bool {
                for py in y..<min(y + side, high) {
                    for i in stride(from: py * row + x * 4, to: py * row + min(x + side, row / 4) * 4, by: 4) where (0..<4).contains(where: { abs(Int(frame[i + $0]) - Int(ground[$0])) > by }) {
                        return true
                    }
                }
                return false
            }
            var count = 0
            for y in stride(from: 0, to: high, by: side) {
                for x in stride(from: 0, to: row / 4, by: side) where inked(still, x, y, by: 48) && !inked(moving, x, y, by: 0) { count += 1 }
            }
            return count
        }
        canvas.slice = .zero
        var zoomOk = true, zoomNotes: [String] = []
        // the whole sheet's picture is at about 0.2: in to 0.56 the old picture stands in, out to 0.11 the sheet's draws alone,
        // out to 0.55 it stands in, as it does when the zoom was drawn once and holds no moving picture
        let cases: [(from: CGFloat, by: Int32, rests: Bool, stands: Bool)] = [(0.25, 80, true, true), (0.25, -80, true, false), (1, -60, true, true), (1, -60, false, true)]
        for (from, by, rests, stands) in cases {
            canvas.zoomToFit()
            canvas.setZoom(from)
            canvas.dropScene()
            if rests { _ = await rested(whole: true) } else { _ = pixels() }
            let ready = canvas.sceneHeld == rests && canvas.sheetBytes > 0
            let ins = canvas.standIns, builds = canvas.sceneBuilds, pictured = canvas.sceneFrames
            zoom(by)
            var frames = [pixels()]
            while canvas.standIns - ins == frames.count, frames.count < 100 { frames.append(pixels()) }
            let stood = canvas.standIns - ins, built = canvas.sceneBuilds - builds, used = canvas.sceneFrames - pictured
            try? await Task.sleep(for: .milliseconds(400))
            canvas.slowItems = .seconds(60)
            let still = pixels()
            canvas.slowItems = .zero
            let (drawn, apart) = compare(still, frames[frames.count - 1]), blank = frames.map { bare(still, $0) }.max() ?? 0
            // the new picture, once drawn, matches a direct draw; the sheet's own only has to leave nothing bare
            zoomOk = zoomOk && ready && (stands ? stood > 1 && built == 1 && apart == 0 : stood == 0 && built == 0) && used == frames.count && drawn > 0 && blank == 0
            zoomNotes.append(String(format: "%.2f to %.2f%@: ", from, canvas.zoom, rests ? "" : " drawn once") + "ready \(ready), \(stood) frames stood in, drawn \(built), from a picture \(used)/\(frames.count), \(apart) of \(drawn) apart, \(blank) inked blocks bare")
        }
        canvas.slice = .milliseconds(6)

        // held pictures draw clipped to whole device pixels: a sheet edge in view leaves no seam, and a frame at the picture's own zoom matches a direct draw
        // never the look a draw outside AppKit starts with, so a picture or frame drawn in that one shows as apart
        window.appearance = NSAppearance(named: NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .aqua : .darkAqua)
        canvas.zoomToFit()
        canvas.setZoom(0.25)
        canvas.dropScene()
        _ = await rested(whole: true)
        zoom(-80)
        let shrunk = pixels(), shrunkFrom = canvas.lastHeld.which
        // past the gesture's rest, a slow sheet draws its items directly
        canvas.slowItems = .seconds(60)
        try? await Task.sleep(for: .milliseconds(400))
        let direct = pixels(), directFrom = canvas.lastHeld.which
        canvas.slowItems = .zero
        // the 5 device pixels across each sheet edge in view, where the direct draw shows bare background
        let wide = Int(canvas.bounds.width * scale), high = Int(canvas.bounds.height * scale), row = direct.count / max(high, 1), ground = Array(direct.prefix(4))
        var edgesInView = 0, seam = 0
        if let area = canvas.sheetArea {
            let px = scale * canvas.zoom, x0 = (area.minX - canvas.origin.x) * px, x1 = (area.maxX - canvas.origin.x) * px
            let y0 = (area.minY - canvas.origin.y) * px, y1 = (area.maxY - canvas.origin.y) * px
            var band: [(Int, Int)] = []
            for x in [x0, x1] where x > 3 && x < CGFloat(wide - 3) {
                edgesInView += 1
                for y in stride(from: max(Int(y0), 0), to: min(Int(y1), high), by: 1) { for dx in -2...2 { band.append((Int(x) + dx, y)) } }
            }
            for y in [y0, y1] where y > 3 && y < CGFloat(high - 3) {
                edgesInView += 1
                for x in stride(from: max(Int(x0), 0), to: min(Int(x1), wide), by: 1) { for dy in -2...2 { band.append((x, Int(y) + dy)) } }
            }
            for (x, y) in band where direct[y * row + x * 4..<y * row + x * 4 + 4].elementsEqual(ground) {
                let i = y * row + x * 4
                seam = max(seam, (0..<4).map { abs(Int(shrunk[i + $0]) - Int(direct[i + $0])) }.max() ?? 0)
            }
        }
        let edgeZoom = canvas.zoom
        canvas.zoomToFit()
        canvas.setZoom(0.25)
        canvas.dropScene()
        _ = await rested()
        let own = pixels(), ownFrom = canvas.lastHeld.which
        canvas.slowItems = .seconds(60)
        let ownDirect = pixels(), ownDirectFrom = canvas.lastHeld.which
        canvas.slowItems = .zero
        let (ownDrawn, ownApart) = compare(ownDirect, own), ownLevels = zip(own, ownDirect).map { abs(Int($0) - Int($1)) }.max() ?? 0
        record(
            "a held picture clipped to whole device pixels shows no seam at a sheet edge in view, and at its own zoom matches a direct draw",
            shrunkFrom == "sheet" && directFrom == "direct" && edgesInView > 0 && seam <= 16 && ownFrom == "scene" && ownDirectFrom == "direct" && ownDrawn > 0 && ownApart == 0,
            String(format: "zoomed out to %.2f", edgeZoom) + " from \(shrunkFrom), \(edgesInView) sheet edges in view, across them on bare background up to \(seam) levels from a direct draw (\(directFrom)), limit 16; "
                + "own zoom from \(ownFrom), \(ownApart) of \(ownDrawn) apart from a direct draw (\(ownDirectFrom)), up to \(ownLevels) levels")
        _ = await rested(whole: true)
        canvas.removeFromSuperview()
        let closed = !canvas.sceneHeld && canvas.sheetBytes == 0
        record(
            "a ⌘-zoom past the picture draws from a held one, never bare, while the new one is drawn a slice a frame, which matches a direct draw; closed, it holds neither",
            zoomOk && closed, zoomNotes.joined(separator: "; ") + "; closed holds none \(closed)")
    }

    /// the quick bounds in `contains` never turn away a point the stroke itself is hit at
    private func hitBounds() {
        var wide = EaselItem.drawn(.ink, through: [CGPoint(x: 100, y: 100), CGPoint(x: 140, y: 120)], color: .ink, weight: 6)
        wide?.points = [CGPoint(x: -0.5, y: 0), CGPoint(x: 1.5, y: 2), CGPoint(x: 1, y: -1)]
        let items = [
            EaselItem.drawn(.arrow, through: [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100)], color: .ink, weight: 8),
            EaselItem.drawn(.line, through: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)], color: .ink, weight: 2), wide,
        ].compactMap { $0 }
        var missed: [String] = []
        for item in items {
            let stroked = item.path.cgPath.copy(strokingWithWidth: (item.weight ?? 2) + 8, lineCap: .round, lineJoin: .round, miterLimit: 10)
            for x in stride(from: CGFloat(20), through: 380, by: 1.5) {
                for y in stride(from: CGFloat(20), through: 220, by: 1.5) where stroked.contains(CGPoint(x: x, y: y)) && !item.contains(CGPoint(x: x, y: y), slop: 4) {
                    missed.append("\(item.kind) \(x),\(y)")
                }
            }
        }
        record("a stroke, an arrow head or a point past the frame is still hit where its stroke is", missed.isEmpty, "\(missed.count) missed, first \(missed.prefix(3))")
    }

    /// the debounced save writes off the main thread; Quit and delete still see every edit land, or none
    /// a clear square picture stored in `assets`
    private func blank(_ side: Int, in assets: URL) -> String {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]).flatMap { EaselDocument.store($0, in: assets)?.asset } ?? "none"
    }

    /// the easel's folder refuses writes, then takes them again
    private func failing() async {
        guard let (canvas, window) = stage() else { return record("a canvas to fail a save on", false) }
        defer { window.close() }
        let easel = canvas.easel, directory = folder.appendingPathComponent(easel.id), every = EaselDocument.retryEvery
        var told: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: Notification.Name("ArtemisEasels.saves"), object: nil, queue: nil) { note in
            let reason = note.userInfo?["failure"] as? String ?? "saved"
            MainActor.assumeIsolated { told.append(reason) }
        }
        defer {
            NotificationCenter.default.removeObserver(watch)
            EaselDocument.retryEvery = every
        }
        func allow(_ writes: Bool) {
            try? FileManager.default.setAttributes([.posixPermissions: writes ? 0o755 : 0o555], ofItemAtPath: directory.path)
        }
        func onDisk() -> Bool {
            (try? String(contentsOf: directory.appendingPathComponent("easel.json"), encoding: .utf8))?.contains("kept through") == true
        }
        EaselDocument.retryEvery = 0.3
        allow(false)
        easel.change { $0.append(.text("kept through", at: .zero)) }
        for _ in 0..<150 where told.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        let failed = told.first, early = onDisk()
        allow(true)
        for _ in 0..<150 where !(onDisk() && told.last == "saved") { try? await Task.sleep(for: .milliseconds(20)) }
        record(
            "a save that fails is said, then tried again with no new edit until it lands", failed == "other" && !early && onDisk() && told.last == "saved",
            "told \(told), on disk \(onDisk())")

        // a sheet attaches only to a window that is up
        window.setFrameOrigin(CGPoint(x: -20_000, y: 0))
        window.orderBack(nil)
        canvas.export(Data("x".utf8), to: folder.appendingPathComponent("nowhere/easel.png"))
        let sheet = window.attachedSheet
        record("an export that can't be written says so", sheet != nil)
        if let sheet { window.endSheet(sheet) }
    }

    private func clearing() async {
        guard let made = service.create(in: folder), let easel = EaselDocument.open(made.id, in: folder) else { return record("an easel to close", false) }
        let assets = easel.assets, note = assets.appendingPathComponent("mine.png")
        let used = blank(43, in: assets), dropped = blank(44, in: assets)
        func there(_ asset: String) -> Bool { FileManager.default.fileExists(atPath: assets.appendingPathComponent(asset).path) }
        try? Data("mine".utf8).write(to: note)
        /// a canvas on `easel` opens, `edit` runs, then the canvas closes with everything saved
        func visit(_ easel: EaselDocument?, _ edit: (EaselDocument) -> Void = { _ in }) {
            guard let easel else { return }
            let canvas = EaselCanvas(easel), holder = NSView()
            holder.addSubview(canvas)
            edit(easel)
            service.flushAll()
            canvas.removeFromSuperview()
        }
        func reopened() -> EaselDocument? {
            EaselDocument.forget(made.id, in: folder)
            return EaselDocument.open(made.id, in: folder)
        }
        let pictures = [used, dropped].map { EaselItem.image(asset: $0, size: CGSize(width: 40, height: 40), at: .zero) }
        visit(easel) { easel in
            easel.change { $0 += pictures }
            easel.change { $0.removeLast() }
        }
        let undoable = there(dropped)
        let newer = EaselItem(kind: "from a newer Artemis", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        visit(reopened()) { $0.change { $0.append(newer) } }
        let unsure = there(dropped)
        visit(reopened()) { $0.change { $0.removeAll { $0.id == newer.id } } }
        let steps = there(dropped)
        visit(reopened())
        record(
            "a closed easel clears the pictures neither it nor its steps use, and no file it didn't store",
            undoable && unsure && steps && !there(dropped) && there(used) && FileManager.default.fileExists(atPath: note.path),
            "kept for undo \(undoable), kept beside an unknown item \(unsure) and its step \(steps), then cleared \(!there(dropped)), the used one kept \(there(used))")
    }

    /// names are remembered by each file's date, size and number, and dropped with their easels
    private func names() {
        let files = FileManager.default, some = files.temporaryDirectory.appendingPathComponent("easel-names-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: some) }
        func json(_ id: String) -> URL { some.appendingPathComponent("\(id)/easel.json") }
        func put(_ id: String, _ name: String, items: String = "[]", dated date: Date) {
            try? files.createDirectory(at: some.appendingPathComponent(id), withIntermediateDirectories: true)
            try? Data(#"{"version":1,"name":"\#(name)","items":\#(items)}"#.utf8).write(to: json(id), options: .atomic)
            try? files.setAttributes([.modificationDate: date], ofItemAtPath: json(id).path)
        }
        func listed() -> [String: String] { Dictionary(uniqueKeysWithValues: service.easels(in: some).map { ($0.id, $0.name) }) }
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        for id in ["a", "b", "c"] { put(id, "first", dated: day) }
        let before = listed()
        put("a", "other", dated: day)
        put("b", "restored", dated: day.addingTimeInterval(-86_400))
        let after = listed()
        record(
            "an easel's file replaced by one as old and as long, or by an older one, is listed by its new name",
            before == ["a": "first", "b": "first", "c": "first"] && after == ["a": "other", "b": "restored", "c": "first"], "\(before), then \(after)")
        try? files.removeItem(at: json("c").deletingLastPathComponent())
        let left = listed()
        record(
            "the name of an easel that is gone is forgotten",
            left.count == 2 && Set(EaselDocument.names[some.path]?.keys.map { $0 } ?? []) == ["a", "b"], "\(EaselDocument.names[some.path]?.count ?? 0) kept")
    }

    private func saving() async {
        guard let (canvas, window) = stage() else { return record("a canvas to save from", false) }
        defer { window.close() }
        let easel = canvas.easel, directory = folder.appendingPathComponent(easel.id)
        func onDisk(_ text: String) -> Bool {
            let file = (try? Data(contentsOf: directory.appendingPathComponent("easel.json"))).flatMap { try? JSONDecoder().decode(EaselFile.self, from: $0) }
            return file?.items.contains { $0.text == text } == true
        }
        func edit(_ text: String) { easel.change { $0.append(.text(text, at: .zero)) } }
        func until(_ text: String) async { for _ in 0..<250 where !onDisk(text) { try? await Task.sleep(for: .milliseconds(20)) } }
        /// a debounced write of `first` held on the queue, then `second` edited in
        func held(_ first: String, then second: String) async -> @Sendable () -> Void {
            let release = EaselDocument.holdWrites()
            edit(first)
            try? await Task.sleep(for: .milliseconds(1200))
            edit(second)
            return release
        }
        func release(_ open: @escaping @Sendable () -> Void) { DispatchQueue.global().asyncAfter(deadline: .now() + 0.3, execute: open) }

        edit("mid-pause")
        service.flushAll()
        record("Quit in the pause after an edit saves that edit", onDisk("mid-pause"))

        release(await held("a1", then: "a2"))
        service.flushAll()
        await until("a1")
        let before = onDisk("a2")
        let landed = await held("b1", then: "b2")
        let next = EaselDocument.holdWrites()
        landed()
        await until("b1")
        try? await Task.sleep(for: .milliseconds(50))
        release(next)
        service.flushAll()
        let after = onDisk("b2")
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "an edit made while the one before it is being written is saved by Quit, before or after that write lands", before && after,
            "before \(before), after \(after)")

        let assets = easel.assets
        func there(_ asset: String) -> Bool { FileManager.default.fileExists(atPath: assets.appendingPathComponent(asset).path) }
        let old = blank(40, in: assets), new = blank(41, in: assets)
        let live = EaselItem.image(asset: old, size: CGSize(width: 40, height: 40), at: .zero)
        easel.change { $0.append(live) }
        service.flushAll()
        easel.refreshed(live.id) { $0.asset = new }
        let unsaved = there(old)
        service.flushAll()
        let quit = !there(old) && there(new)
        let third = blank(42, in: assets), open = EaselDocument.holdWrites()
        easel.refreshed(live.id) { $0.asset = third }
        try? await Task.sleep(for: .milliseconds(1200))
        let writing = there(new)
        open()
        for _ in 0..<150 where there(new) { try? await Task.sleep(for: .milliseconds(20)) }
        record(
            "a refreshed picture's old file stays until the easel naming the new one is on disk, then goes",
            old != "none" && unsaved && quit && writing && !there(new) && there(third),
            "kept before a save \(unsaved), gone after Quit's \(quit), kept while writing \(writing), gone after \(!there(new))")

        release(await held("deleted", then: "deleted too"))
        EaselDocument.forget(easel.id, in: folder)
        try? FileManager.default.removeItem(at: directory)
        try? await Task.sleep(for: .milliseconds(500))
        record("an easel deleted while it is being written stays deleted", !FileManager.default.fileExists(atPath: directory.path))
    }

    /// 300 easels in a folder of their own, each 20 links and 20 strokes of 100 points: what listing them costs
    private func listCost(_ note: (String, String, Bool) -> Void) async {
        let files = FileManager.default, many = files.temporaryDirectory.appendingPathComponent("easel-many-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: many) }
        var file = EaselFile(name: "One of many")
        file.items = (0..<40).compactMap { i in
            let at = CGPoint(x: CGFloat(i % 8) * 400, y: CGFloat(i / 8) * 320)
            guard i % 2 == 0 else { return .link(URL(string: "https://example.com/page/\(i)")!, title: "A page about \(i)", at: at) }
            return .drawn(.ink, through: (0..<100).map { CGPoint(x: at.x + CGFloat($0) * 1.7, y: at.y + 60 + 40 * sin(CGFloat($0) * 0.31)) }, color: .ink, weight: 2)
        }
        guard let data = try? JSONEncoder().encode(file) else { return }
        for _ in 0..<300 {
            let at = many.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
            try? files.createDirectory(at: at, withIntermediateDirectories: true)
            try? data.write(to: at.appendingPathComponent("easel.json"))
        }
        func times(_ work: () -> Int) -> String {
            var counts = Set<Int>()
            let runs = (0..<5).map { _ in ContinuousClock().measure { counts.insert(work()) } }.map { Double($0.components.attoseconds) / 1e15 + Double($0.components.seconds) * 1000 }
            return "first \(Int(runs[0])), then \(runs.dropFirst().map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms for \(counts)"
        }
        note("listing 300 easels of \(data.count / 1024) KB, main thread", times { service.easels(in: many).count }, true)
    }

    /// times, never fails: a 500-item sheet drawn at four zooms, the dot grid, a press on nothing, and decodes over a zoom sweep
    func probe() async {
        defer { clear() }
        func note(_ name: String, _ detail: String, _ ok: Bool = true) { lab.record("easelprobe: " + name, ok, detail) }
        func milli(_ duration: Duration) -> Double { Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15 }
        func ms(_ samples: [Duration]) -> String {
            let sorted = samples.map(milli).sorted()
            guard let worst = sorted.last else { return "no samples" }
            return String(format: "p50 %.2f, p95 %.2f, max %.2f ms", sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], worst)
        }
        func settle(_ canvas: EaselCanvas) async {
            var waited = 0
            while canvas.decodesPending, waited < 500 {
                try? await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
        }
        func pan(_ canvas: EaselCanvas, by: Int32) -> (Duration, moved: Bool) {
            guard let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: by, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:))
            else { return (.zero, false) }
            let was = canvas.origin
            return (ContinuousClock().measure { canvas.scrollWheel(with: scroll) }, canvas.origin != was)
        }
        await listCost(note)
        guard let (sheet, sheetWindow) = stage(), let (dots, dotsWindow) = stage(), let (sweep, sweepWindow) = stage()
        else { return note("three canvases", "none", false) }
        defer { [sheetWindow, dotsWindow, sweepWindow].forEach { $0.close() } }
        // draw(_:) alone, at the window's scale, into the BGRA layout a layer-backed view draws into; no subviews
        let scale = sheetWindow.backingScaleFactor
        guard let bitmap = CGContext(
            data: nil, width: Int(sheet.bounds.width * scale), height: Int(sheet.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return note("a bitmap to draw into", "none", false) }
        bitmap.translateBy(x: 0, y: CGFloat(bitmap.height))
        bitmap.scaleBy(x: scale, y: -scale)
        let flipped = NSGraphicsContext(cgContext: bitmap, flipped: true)
        func draw(_ canvas: EaselCanvas) -> Duration {
            let was = NSGraphicsContext.current
            NSGraphicsContext.current = flipped
            bitmap.saveGState()
            defer { bitmap.restoreGState(); NSGraphicsContext.current = was }
            return ContinuousClock().measure { canvas.draw(canvas.bounds) }
        }
        func inView(_ canvas: EaselCanvas) -> Int {
            let area = CGRect(origin: canvas.toCanvas(.zero), size: CGSize(width: canvas.bounds.width / canvas.zoom, height: canvas.bounds.height / canvas.zoom))
            return canvas.easel.items.filter { $0.frame.intersects(area) }.count
        }

        // 150 notes, 150 link cards, 100 pictures over 30 files of 800-1583 px, 100 ink strokes of 300 points; one per 400 x 320 cell
        let stored = (0..<30).compactMap { EaselDocument.store(png(800 + 27 * $0), in: sheet.easel.assets) }
        let words = String(repeating: "notes on the page ", count: 10)
        let items: [EaselItem] = (0..<EaselDocument.maxItems).compactMap { i -> EaselItem? in
            let at = CGPoint(x: CGFloat(i % 25) * 400, y: CGFloat(i / 25) * 320)
            switch i % 10 {
            case 0...2: return EaselItem.text(words, at: at)
            case 3...5: return EaselItem.link(URL(string: "https://example.com/page/\(i)")!, title: "A page about \(i)", at: at)
            case 6...7: return stored.isEmpty ? nil : EaselItem.image(asset: stored[i % stored.count].asset, size: stored[i % stored.count].size, at: at)
            default:
                let points = (0..<300).map { k in
                    CGPoint(x: at.x + CGFloat(k) * 0.6 + 20 * sin(CGFloat(k + i) * 0.3), y: at.y + 60 + 40 * cos(CGFloat(k) * 0.17 + CGFloat(i)))
                }
                return EaselItem.drawn(.ink, through: points, color: .ink, weight: 2)
            }
        }
        sheet.easel.change { $0 = items }
        let saves = (0..<5).map { _ in ContinuousClock().measure { _ = sheet.easel.save() } }
        let saved = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(sheet.easel.id).appendingPathComponent("easel.json").path))?[.size] as? Int
        note("a save that waits for its write (Quit, New Easel) of the 500-item sheet", "\(ms(saves)), \((saved ?? 0) / 1024) KB")
        // each edit's longest gap, and how long after the edit that gap began
        var stalls: [Duration] = [], each: [String] = []
        for edit in 0..<3 {
            sheet.easel.change { $0[0].text = "edit \(edit)" }
            let start = ContinuousClock.now
            var last = start, longest = Duration.zero, began = Duration.zero
            while last < start + .milliseconds(1200) {
                try? await Task.sleep(for: .milliseconds(2))
                let now = ContinuousClock.now
                if now - last > longest { (longest, began) = (now - last, last - start) }
                last = now
            }
            stalls.append(longest)
            each.append(String(format: "%.1f at %.0f", milli(longest), milli(began)))
        }
        note("the main thread's longest stall in the 1.2 s after an edit to the 500-item sheet, which saves it", "\(ms(stalls)); each: \(each.joined(separator: ", ")) ms in")
        sheet.zoomToFit()
        // on screen, so a slow sheet renders its moving picture at rest; only the probe draws
        sheetWindow.isAutodisplay = false
        sheetWindow.orderFrontRegardless()
        for _ in 0..<100 where !sheetWindow.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        defer { sheetWindow.orderOut(nil) }
        for zoom: CGFloat in [0.04, 0.1, 0.25, 0.5, 1] {
            // the same pan drawn only directly, then as the gate picks; each from cold caches and a draw at another zoom
            for direct in [true, false] {
                let parent = sheet.superview
                sheet.removeFromSuperview()
                parent?.addSubview(sheet)
                sheet.slowItems = direct ? .seconds(60) : .milliseconds(16)
                sheet.zoomToFit()
                _ = draw(sheet)
                sheet.setZoom(zoom)
                _ = draw(sheet)
                await settle(sheet)
                // the frames a decode landing redraws, then the rest render's turn
                _ = (draw(sheet), draw(sheet))
                let restRenders = sheet.restRenders.count
                try? await Task.sleep(for: .milliseconds(500))
                let restBytes = sheet.sceneBytes
                // one way, a frame each 16 ms, so the moving picture is outrun and decodes land as they would
                var draws: [Duration] = [], builds: [Duration] = [], patches: [Duration] = [], pans: [Duration] = [], moved = 0
                let scened = sheet.sceneFrames
                for _ in 0..<30 {
                    let (took, panned) = pan(sheet, by: -15)
                    pans.append(took)
                    moved += panned ? 1 : 0
                    let built = sheet.sceneBuilds, patched = sheet.scenePatches, frame = draw(sheet)
                    if sheet.scenePatches > patched { patches.append(frame) } else if sheet.sceneBuilds > built { builds.append(frame) } else { draws.append(frame) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                try? await Task.sleep(for: .milliseconds(300))
                let rest = (0..<5).map { _ in draw(sheet) }
                if direct {
                    note(
                        "a 500-item sheet drawn only directly while panning at \(Int(zoom * 100)) %",
                        "moved \(moved)/30, \(draws.filter { $0 > .milliseconds(16) }.count)/30 over 16 ms; draw \(ms(draws)); at rest \(ms(rest))")
                } else {
                    note(
                        "a 500-item sheet drawn while panning at \(Int(zoom * 100)) %",
                        "zoom \(sheet.zoom), \(inView(sheet)) of \(items.count) in view, \(bitmap.width)x\(bitmap.height) px, moved \(moved)/30, \(sheet.sceneFrames - scened)/30 from the moving picture; draw \(ms(draws)); rendered at rest \(sheet.restRenders.count - restRenders)x, \(ms(Array(sheet.restRenders.dropFirst(restRenders)))), holding \(restBytes) bytes; moving picture drawn \(builds.count)x, \(ms(builds)); patched \(patches.count)x, \(ms(patches)); pan event \(ms(pans)); at rest \(ms(rest))")
                }
            }
        }

        sheet.setZoom(1)
        let empty = CGPoint(x: 12 * 400 + 390, y: 10 * 320 + 310)
        var presses: [Duration] = []
        for _ in 0..<50 {
            presses.append(ContinuousClock().measure { mouse(.leftMouseDown, empty, on: sheet) })
            mouse(.leftMouseUp, empty, on: sheet)
        }
        note("a press on nothing among 500 items", "\(ms(presses)), hit \(sheet.selection.count)")

        dots.easel.change { $0 = [EaselItem.text("dot", at: .zero)] }
        for zoom: CGFloat in [0.45, 0.5, 1] {
            dots.setZoom(zoom)
            let frames = (0..<30).map { _ in draw(dots) }
            note("the dot grid drawn at \(Int(zoom * 100)) %\(zoom < 0.5 ? ", where it is off" : "")", "zoom \(dots.zoom); frame \(ms(frames))")
        }

        // stacked, so every picture stays in view while the sweep zooms about their shared centre
        // a canvas reads its pictures from its own easel's folder
        let swept = stored.compactMap { sheet.easel.pictureFile($0.asset).flatMap { try? Data(contentsOf: $0) }.flatMap { EaselDocument.store($0, in: sweep.easel.assets) } }
        sweep.easel.change { $0 = swept.map { EaselItem.image(asset: $0.asset, size: $0.size, at: .zero) } }
        sweep.zoomToFit()
        var steps: [String] = []
        let before = sweep.decodesStarted, started = ContinuousClock.now
        for step in 0...21 {
            let was = sweep.decodesStarted
            sweep.setZoom(min(4, 0.04 * pow(1.25, CGFloat(step))), about: sweep.toView(CGPoint(x: 180, y: 90)))
            _ = draw(sweep)
            await settle(sweep)
            steps.append(String(format: "%.2f:%d", sweep.zoom, sweep.decodesStarted - was))
        }
        note(
            "decodes of 30 stacked pictures of 800-1583 px over a zoom sweep up to 400 %",
            "\(sweep.decodesStarted - before) decodes in \(ms([ContinuousClock.now - started])); zoom:decodes \(steps.joined(separator: " "))")

        // 200 ink strokes of 150 points over 2000 x 1200, opened from disk in a window on screen; a frame is an event's
        // handling plus the draw after it, one every 8 ms, and each gesture follows a rest
        guard let (inked, inkedWindow) = stage() else { return note("a fourth canvas", "none", false) }
        defer { inkedWindow.close() }
        inkedWindow.isAutodisplay = false
        inkedWindow.orderFrontRegardless()
        for _ in 0..<100 where !inkedWindow.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        inked.easel.change {
            $0 = (0..<200).compactMap { i -> EaselItem? in
                let at = CGPoint(x: CGFloat(i % 20) * 100, y: CGFloat(i / 20) * 120)
                return EaselItem.drawn(
                    .ink, through: (0..<150).map { k in CGPoint(x: at.x + CGFloat(k) * 0.8 + 12 * sin(CGFloat(k + i) * 0.3), y: at.y + 50 + 30 * cos(CGFloat(k) * 0.17 + CGFloat(i))) },
                    color: .ink, weight: 3)
            }
        }
        inked.easel.save()
        let inkedID = inked.easel.id
        EaselDocument.forget(inkedID, in: folder)
        inked.removeFromSuperview()
        let opening = ContinuousClock.now
        guard let ink = service.canvas(inkedID, in: folder) as? EaselCanvas else { return note("the 200-stroke easel opens", "none", false) }
        ink.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        inkedWindow.contentView?.addSubview(ink)
        ink.zoomToFit()
        let firstDraw = draw(ink)
        let opened = ContinuousClock.now - opening
        func paced(_ count: Int, _ step: (Int) -> Void) async -> [Duration] {
            var frames: [Duration] = []
            for n in 0..<count {
                frames.append(ContinuousClock().measure { step(n) } + draw(ink))
                try? await Task.sleep(for: .milliseconds(8))
            }
            return frames
        }
        // past the gesture's 0.15 s rest, then a frame there and its renders at rest, 0.3 s apart
        @discardableResult func rest() async -> Duration {
            try? await Task.sleep(for: .milliseconds(200))
            let took = draw(ink)
            try? await Task.sleep(for: .milliseconds(1000))
            return took
        }
        func over(_ frames: [Duration]) -> String { "\(frames.filter { $0 > .microseconds(16_700) }.count)/\(frames.count) over 16.7 ms" }
        // one frame of the probe's screen; the easel at 100 %, drawing directly in about 12.5 ms, is over it and within 16 ms on one faster than 60 Hz
        let frame = Duration.seconds(1) / max(inkedWindow.screen?.maximumFramesPerSecond ?? 60, 1), banded = frame < .milliseconds(16)
        let frameMs = String(format: "%.1f ms", Double(frame.components.attoseconds) / 1e15)
        func overFrame(_ frames: [Duration]) -> Int { frames.filter { $0 > frame }.count }
        let after = await paced(30) { _ in }
        note(
            "a 200-stroke easel opened from disk",
            "\(ink.easel.items.count) items, zoom \(String(format: "%.2f", ink.zoom)), \(inView(ink)) in view; read, fit and first draw \(ms([opened])), first draw \(ms([firstDraw])); then \(ms(after))")

        for zoom: CGFloat in [0, 1] {
            if zoom == 0 { ink.zoomToFit() } else { ink.setZoom(zoom) }
            let direct = await rest()
            ink.tool = .draw(.ink)
            let from = ink.toCanvas(CGPoint(x: 100, y: 300))
            func along(_ n: Int) -> CGPoint { CGPoint(x: from.x + CGFloat(n) * 5 / ink.zoom, y: from.y + 40 * sin(CGFloat(n) * 0.1) / ink.zoom) }
            let press = ContinuousClock().measure { mouse(.leftMouseDown, from, on: ink) }
            let pictures = ink.sceneFrames
            let moves = await paced(120) { mouse(.leftMouseDragged, along($0), on: ink) }
            let pictured = ink.sceneFrames - pictures, band = zoom == 1 && banded
            let lift = ContinuousClock().measure { mouse(.leftMouseUp, along(119), on: ink) } + draw(ink)
            let drawn = ink.easel.items.count
            ink.easel.undo()
            ink.tool = .select
            note(
                "a pen stroke of 120 moves over a 200-stroke easel at \(zoom == 0 ? "fit" : "100 %")",
                "zoom \(String(format: "%.2f", ink.zoom)), \(inView(ink)) in view, \(drawn) items after; drawn directly at rest \(ms([direct])); "
                    + "from the picture \(pictured)/120, \(overFrame(moves))/120 over one frame of the screen, \(frameMs); frame \(ms(moves)), \(over(moves)); "
                    + "press \(ms([press])), lift and draw \(ms([lift]))" + (band ? "; over one frame and within 16 ms, so its two first and its picture's frames may be over" : ""),
                !band || pictured >= 117 && overFrame(moves) <= 3)
        }

        for zoom: CGFloat in [0.5, 1] {
            ink.setZoom(zoom)
            let direct = await rest()
            var moved = 0, patches: [Int] = []
            let pictures = ink.sceneFrames
            let frames = await paced(60) { n in
                patches.append(ink.scenePatches)
                moved += pan(ink, by: n < 30 ? -15 : 15).moved ? 1 : 0
            }
            patches.append(ink.scenePatches)
            // a frame that drew the picture's new edge, once per 160 points of pan, is counted apart
            let edged = frames.indices.filter { patches[$0 + 1] > patches[$0] }.map { frames[$0] }
            let held = frames.indices.filter { patches[$0 + 1] == patches[$0] }.map { frames[$0] }
            let pictured = ink.sceneFrames - pictures, band = zoom == 1 && banded
            note(
                "a 200-stroke easel panned at \(Int(zoom * 100)) %",
                "\(inView(ink)) in view, moved \(moved)/60; drawn directly at rest \(ms([direct])); from the picture \(pictured)/60, "
                    + "\(overFrame(held))/\(held.count) from the held picture over one frame of the screen, \(frameMs); "
                    + "\(edged.count) drew its new edge, \(ms(edged)); frame \(ms(frames)), \(over(frames))",
                !band || pictured >= 57 && overFrame(held) <= 3)
        }

        // at 100 %, over one frame and within 16 ms: what it holds at rest, and the paths that free it
        let direct = await rest()
        let held = (ink.sceneBytes, ink.sheetBytes)
        inkedWindow.orderOut(nil)
        for _ in 0..<50 where ink.sceneHeld || ink.sheetBytes > 0 { try? await Task.sleep(for: .milliseconds(20)) }
        let hidden = !ink.sceneHeld && ink.sheetBytes == 0
        inkedWindow.orderFrontRegardless()
        for _ in 0..<100 where !inkedWindow.occlusionState.contains(.visible) { try? await Task.sleep(for: .milliseconds(20)) }
        await rest()
        let shown = ink.sceneHeld
        ink.removeFromSuperview()
        let closed = !ink.sceneHeld && ink.sheetBytes == 0
        inkedWindow.contentView?.addSubview(ink)
        note(
            "a 200-stroke easel at 100 %, drawn directly over one frame of the screen and within 16 ms, holds its pictures at rest; hidden or closed it holds none",
            "drawn directly at rest \(ms([direct])), one frame \(frameMs); the moving picture \(held.0) bytes, the whole sheet's \(held.1); "
                + "hidden holds none \(hidden); shown again \(shown); closed holds none \(closed)",
            !banded || held.0 > 0 && hidden && shown && closed)

        // a pan whose first event lands 270-370 ms after the sharp frame, across the pictures drawn from 0.3 s
        for zoom: CGFloat in [0, 1] {
            if zoom == 0 { ink.zoomToFit() } else { ink.setZoom(zoom) }
            await rest()
            _ = await paced(4) { n in _ = pan(ink, by: n % 2 == 0 ? 15 : -15) }
            let renders = ink.restRenders.count
            var waits: [Duration] = [], firsts: [Duration] = []
            for offset in stride(from: 270, through: 370, by: 10) {
                try? await Task.sleep(for: .milliseconds(200))
                _ = draw(ink)
                let deadline = DispatchTime.now() + .milliseconds(offset)
                waits.append(
                    await withCheckedContinuation { (done: CheckedContinuation<Duration, Never>) in
                        let timer = DispatchSource.makeTimerSource(queue: .main)
                        timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
                        timer.setEventHandler {
                            timer.cancel()
                            let late = Int64(bitPattern: DispatchTime.now().uptimeNanoseconds &- deadline.uptimeNanoseconds)
                            done.resume(returning: .nanoseconds(max(late, 0)))
                        }
                        timer.resume()
                    })
                firsts.append(pan(ink, by: offset % 20 == 0 ? -15 : 15).0 + draw(ink))
            }
            let rendered = Array(ink.restRenders.dropFirst(renders))
            note(
                "a pan whose first event lands while a 200-stroke easel at \(zoom == 0 ? "fit" : "100 %") draws its pictures at rest waits at most one frame of the screen",
                "\(waits.count) pans 270-370 ms after the sharp frame; waited \(ms(waits)), one frame \(frameMs); "
                    + "their first frame \(ms(firsts)); pictures finished at rest \(rendered.count)\(rendered.isEmpty ? "" : ", " + ms(rendered))",
                (waits.max() ?? .zero) <= frame)
        }

        // ⌘-scroll about the view's centre, 30 steps in then 30 out, three times
        let centre = inkedWindow.convertPoint(toScreen: ink.convert(CGPoint(x: 400, y: 300), to: nil))
        func zoomBy(_ by: Int32) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0) else { return }
            event.flags = .maskCommand
            event.location = CGPoint(x: centre.x, y: (NSScreen.screens.first?.frame.height ?? 0) - centre.y)
            if let scroll = NSEvent(cgEvent: event) { ink.scrollWheel(with: scroll) }
        }
        for run in 1...3 {
            ink.zoomToFit()
            let fit = ink.zoom
            await rest()
            let heldAtStart = ink.sceneHeld, sheetBytes = ink.sheetBytes
            var inViews: [Int] = [], peak = fit, builds: [Int] = [], pictured: [Int] = [], stood: [Int] = [], events: [Duration] = [], pictureDraws: [Duration] = [], slowDraws: [String] = []
            let zooms = await paced(60) { n in
                if n > 0, ink.lastHeld.which != "direct" {
                    pictureDraws.append(ink.lastHeld.took)
                    if ink.lastHeld.took > .milliseconds(8) { slowDraws.append("\(n - 1) \(ink.lastHeld.which) " + String(format: "%.1f ms", milli(ink.lastHeld.took))) }
                }
                builds.append(ink.sceneBuilds)
                pictured.append(ink.sceneFrames)
                stood.append(ink.standIns)
                events.append(ContinuousClock().measure { zoomBy(n < 30 ? 8 : -8) })
                inViews.append(inView(ink))
                peak = max(peak, ink.zoom)
            }
            builds.append(ink.sceneBuilds)
            pictured.append(ink.sceneFrames)
            stood.append(ink.standIns)
            if ink.lastHeld.which != "direct" { pictureDraws.append(ink.lastHeld.took) }
            let kinds = zooms.indices.map {
                stood[$0 + 1] > stood[$0] ? "stand-in" : builds[$0 + 1] > builds[$0] ? "rendered" : pictured[$0 + 1] > pictured[$0] ? "picture" : "direct"
            }
            let byKind = ["picture", "stand-in", "rendered", "direct"].map { kind in
                let frames = zooms.indices.filter { kinds[$0] == kind }.map { zooms[$0] }
                return "\(kind) \(frames.count)\(frames.isEmpty ? "" : " " + ms(frames))"
            }
            let slow = zooms.indices.filter { zooms[$0] > .microseconds(16_700) }.map { "\($0) \(kinds[$0]) " + String(format: "%.1f ms", Double(zooms[$0].components.attoseconds) / 1e15) }
            note(
                "a 200-stroke easel zoomed with ⌘-scroll, run \(run) of 3",
                String(format: "zoom %.2f to %.2f and back to %.2f, ", fit, peak, ink.zoom)
                    + "\(inViews.min() ?? 0)-\(inViews.max() ?? 0) in view, picture held at the start \(heldAtStart), the whole sheet's \(sheetBytes) bytes; frame \(ms(zooms)), \(over(zooms)); "
                    + "event \(ms(events)); held pictures drawn \(ms(pictureDraws)), over 8 ms: \(slowDraws.joined(separator: ", ")); by kind: \(byKind.joined(separator: "; ")); over: \(slow.joined(separator: ", ")); "
                    + "\(overFrame(zooms))/60 over one frame of the screen, \(frameMs), noted only; "
                    + "limit 4 of 60: a held picture drawn shrunk or enlarged costs a few ms; a frame starting a new picture runs near one; of 40 or more held pictures drawn, at most 6 over 8 ms",
                slow.count <= 4 && pictureDraws.count >= 40 && slowDraws.count <= 6)
        }
    }

    private func crc32(_ bytes: Data) -> UInt32 {
        ~bytes.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        }
    }

    private func png(_ side: Int, high: Int? = nil) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: high ?? side / 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    /// a paste lands beside the copied items where they were in view, and in the middle of the view where they weren't
    private func pasting() {
        guard let (from, fromWindow) = stage(), let (into, intoWindow) = stage() else { return record("two easels to paste between", false) }
        defer {
            fromWindow.close()
            intoWindow.close()
        }
        let origins = { (canvas: EaselCanvas) in canvas.easel.items.suffix(2).map(\.frame.origin) }
        let apart = { (at: [CGPoint]) in at.count == 2 ? CGSize(width: at[1].x - at[0].x, height: at[1].y - at[0].y) : .zero }
        from.easel.change { $0 = [.text("one", at: CGPoint(x: 5000, y: 4000)), .text("two", at: CGPoint(x: 5200, y: 4100))] }
        from.selection = Set(from.easel.items.map(\.id))
        from.copyItems()
        into.pasteboard = from.pasteboard
        into.paste()
        let group = into.easel.items.reduce(CGRect.null) { $0.union($1.frame) }, middle = into.toView(CGPoint(x: group.midX, y: group.midY))
        let landed = origins(into)
        record(
            "items copied from a place out of view paste in the middle of the view, as far apart as they were",
            landed.count == 2 && abs(middle.x - 400) <= 1 && abs(middle.y - 300) <= 1 && apart(landed) == CGSize(width: 200, height: 100),
            "middle at \(middle), apart \(apart(landed))")
        into.selection = Set(into.easel.items.map(\.id))
        into.copyItems()
        into.paste()
        record(
            "and from a place in view, 16 points beside it",
            into.easel.items.count == 4 && origins(into) == landed.map { CGPoint(x: $0.x + 16, y: $0.y + 16) }, "\(landed) → \(origins(into))")
    }

    func canvas() async {
        defer { clear() }
        let sayLost = EaselDocument.sayLost
        var losses: [[Int]] = []
        EaselDocument.sayLost = { losses.append([$0, $1]) }
        defer { EaselDocument.sayLost = sayLost }
        let realHost: AddonHost = Easels.host
        let noted = NotedHost(realHost)
        Easels.host = noted
        let chrome = EaselChrome()
        for bar in [AnyView(EaselTools(model: chrome)), AnyView(EaselZoom(model: chrome)), AnyView(EaselShare(model: chrome)), AnyView(EaselInks(model: chrome))] {
            _ = NSHostingView(rootView: bar).fittingSize
        }
        Easels.host = realHost
        record(
            "the bars' tooltips show a shortcut as keycaps, never in brackets",
            !noted.tips.isEmpty && !noted.tips.contains { $0.text.contains("(") }
                && noted.tips.contains { $0.text == "Select" && $0.keys == ["V"] } && noted.tips.contains { $0.text == "Undo" && $0.keys == ["⌘", "Z"] },
            noted.tips.map { "\($0.text) \($0.keys.joined())" }.joined(separator: ", "))

        names()
        await saving()
        await clearing()
        await failing()
        hitBounds()
        await movingScene()
        guard let (canvas, window) = stage() else { return record("a new easel gives a canvas", false) }
        defer { window.close() }
        let easel = canvas.easel
        let json = folder.appendingPathComponent(easel.id).appendingPathComponent("easel.json")

        canvas.tool = .draw(.box)
        drag(canvas, from: CGPoint(x: 60, y: 50), by: [CGSize(width: 40, height: 20), CGSize(width: 30, height: 10)])
        canvas.tool = .select
        let firstAt = easel.items.first.map { canvas.toView($0.frame.origin) }
        let firstView = EaselCanvas(easel)
        firstView.frame = canvas.frame
        let firstAgain = easel.items.first.map { firstView.toView($0.frame.origin) }
        record(
            "a first item stays where it was drawn, and opens there again",
            easel.items.count == 1 && firstAt == CGPoint(x: 60, y: 50) && firstAgain == firstAt && firstView.zoom == 1, "drawn \(String(describing: firstAt)), reopened \(String(describing: firstAgain))")
        easel.change { $0 = [.text("top", at: .zero), .text("foot", at: CGPoint(x: 0, y: 540))] }
        let end = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)
        end.map(canvas.keyDown)
        let pastFoot = canvas.toCanvas(CGPoint(x: 0, y: canvas.bounds.maxY)).y - (canvas.content?.maxY ?? 0)
        let linkedEasel = service.create(in: folder)
        let linkedIn = linkedEasel.map { service.addLink(URL(string: "https://artemisbrowser.app/")!, to: $0.id, in: folder) } ?? false
        let linkedAt = linkedEasel.flatMap { EaselDocument.open($0.id, in: folder)?.items.first?.frame.origin }
        record(
            "content just shorter than the view still scrolls a margin past it, and the app lands a first item clear of the corner",
            abs(pastFoot - EaselCanvas.margin) < 1 && linkedIn && linkedAt == CGPoint(x: 60, y: 60),
            "\(pastFoot) past the foot, link at \(String(describing: linkedAt))")
        easel.change { $0 = [] }

        let a = EaselItem.text("Alpha", at: CGPoint(x: 100, y: 100)), b = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Artemis", at: CGPoint(x: 100, y: 300))
        canvas.add([a])
        canvas.add([b])
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 30, height: 0), CGSize(width: 30, height: 10), CGSize(width: 40, height: 30)], flags: .command)
        let moved = easel.items[0].frame.origin
        easel.undo()
        record("a drag of three moves is one undo step", moved == CGPoint(x: 200, y: 140) && easel.items[0].frame.origin == a.frame.origin && easel.items.count == 2, "\(moved)")
        easel.redo()
        record("redo puts the drag back", easel.items[0].frame.origin == moved)
        easel.undo()

        // dropped 3 points off the link's left edge, with nothing held, it lands on it
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 3, height: 60)])
        record("a move snaps to another item's edge", easel.items[0].frame.minX == b.frame.minX && easel.items[0].frame.minY == 160, "\(easel.items[0].frame)")
        easel.undo()

        canvas.selection = []
        let onText = menu(at: CGPoint(x: a.frame.midX, y: a.frame.midY), on: canvas), textTitles = onText?.items.map(\.title) ?? []
        record(
            "right-click on an unselected item selects it and offers Cut, Copy, Paste, Duplicate, Delete, Bring to Front, Send to Back",
            canvas.selection == [a.id] && ["Cut", "Copy", "Paste", "Duplicate", "Delete", "Bring to Front", "Send to Back", "Title", "Heading", "Body"].allSatisfy(textTitles.contains)
                && onText?.item(withTitle: "Body")?.state == .on && !textTitles.contains("Open Link"), textTitles.joined(separator: ", "))
        choose("Heading", in: onText)
        let heading = easel.items[0]
        easel.undo()
        record(
            "Heading from the menu resizes the text, one undo step", heading.size == .heading && heading.frame.height > a.frame.height && easel.items[0] == a,
            "\(heading.frame.height)")
        let onLink = CGPoint(x: b.frame.midX, y: b.frame.midY)
        choose("Copy Link", in: menu(at: onLink, on: canvas))
        record("a link's menu copies its address", canvas.pasteboard.string(forType: .string) == b.url?.absoluteString, canvas.pasteboard.string(forType: .string) ?? "nil")
        choose("Send to Back", in: menu(at: onLink, on: canvas))
        let backed = easel.items.first?.id
        easel.undo()
        record("Send to Back from the menu restacks, one undo step", backed == b.id && easel.items == [a, b])
        choose("Delete", in: menu(at: onLink, on: canvas))
        let deleted = easel.items == [a]
        easel.undo()
        record("Delete from the menu removes the item and undo brings it back", deleted && easel.items == [a, b])
        canvas.selection = [a.id]
        let empty = CGPoint(x: 700, y: 50), onCanvas = menu(at: empty, on: canvas), canvasTitles = onCanvas?.items.map(\.title) ?? []
        record(
            "right-click on empty canvas clears the selection and offers Paste, Select All, Add Pictures…, Use Alignment Guides",
            canvas.selection.isEmpty && ["Paste", "Select All", "Add Pictures…", "Use Alignment Guides"].allSatisfy(canvasTitles.contains)
                && onCanvas?.item(withTitle: "Use Alignment Guides")?.state == .on, canvasTitles.joined(separator: ", "))
        choose("Use Alignment Guides", in: onCanvas)
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 3, height: 60)])
        let unsnapped = easel.items[0].frame.minX
        easel.undo()
        choose("Use Alignment Guides", in: menu(at: empty, on: canvas))
        record(
            "with alignment guides off, a move doesn't snap", unsnapped == 103 && menu(at: empty, on: canvas)?.item(withTitle: "Use Alignment Guides")?.state == .on,
            "\(unsnapped)")
        canvas.selection = []

        canvas.edit(a.id)
        for typed in ["Alpha b", "Alpha be", "Alpha bet"] {
            (canvas.subviews.compactMap { $0 as? NSTextView }.first)?.string = typed
            canvas.textDidChange(Notification(name: NSText.didChangeNotification))
        }
        let offered = canvas.model.canUndo
        canvas.endEditing()
        let typed = easel.items[0].text
        easel.undo()
        record("a run of typing is one undo step", typed == "Alpha bet" && easel.items[0].text == "Alpha", "\(typed ?? "nil") → \(easel.items[0].text ?? "nil")")
        let steps = { [canvas.model.canUndo, canvas.model.canRedo] }
        let shut = steps()
        canvas.edit(a.id)
        let open = steps()
        canvas.endEditing()
        record(
            "the bar's Undo and Redo are off while a text box is open, and back once it closes",
            !offered && shut == [true, true] && open == [false, false] && steps() == shut, "typing \(offered), before \(shut), open \(open), after \(steps())")

        canvas.selection = [a.id, b.id]
        canvas.copyItems()
        canvas.paste()
        record("copied items paste as new items beside the old", easel.items.count == 4 && Set(easel.items.map(\.id)).count == 4)
        canvas.deleteSelection()
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString(" https://artemisbrowser.app/releases ", forType: .string)
        canvas.paste()
        canvas.pasteboard.setString("two words", forType: .string)
        canvas.paste()
        record("a pasted address is a link and other text is text", easel.items.suffix(2).map(\.kind) == ["link", "text"] && easel.items.last?.frame.height ?? 0 > 10)
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setData(png(6000), forType: .png)
        let unpasted = easel.items.count
        canvas.paste()
        await settle(easel, count: unpasted + 1)
        let asset = easel.items.last?.asset ?? "", stored = easel.pictureFile(asset).flatMap { try? Data(contentsOf: $0) }.flatMap(NSBitmapImageRep.init(data:))
        record(
            "a pasted picture is stored by its hash, in at most \(EaselDocument.maxPixels) pixels and its own shape",
            asset.hasSuffix(".png") && asset.count == 68 && (stored.map { $0.pixelsWide * $0.pixelsHigh } ?? .max) <= EaselDocument.maxPixels
                && stored?.pixelsWide == 5792 && stored?.pixelsHigh == 2896,
            "\(asset.prefix(12)) \(stored?.pixelsWide ?? 0)×\(stored?.pixelsHigh ?? 0)")
        let tallPicture = EaselDocument.store(png(1000, high: 16_000), in: easel.assets).flatMap { easel.pictureFile($0.asset) }
            .flatMap { try? Data(contentsOf: $0) }.flatMap(NSBitmapImageRep.init(data:))
        record(
            "a page-tall picture keeps its whole height, up to \(EaselDocument.maxSide) px",
            tallPicture?.pixelsWide == 1000 && tallPicture?.pixelsHigh == 16_000, "\(tallPicture?.pixelsWide ?? 0)×\(tallPicture?.pixelsHigh ?? 0)")
        // a picture no card shows, so the canvas hasn't decoded it
        let loose = EaselDocument.store(png(3000), in: easel.assets)?.asset ?? ""
        let first = canvas.picture(loose, side: 300)
        let fitted = await decoded(loose, side: 300, on: canvas)?.size
        let meanwhile = canvas.picture(loose, side: 3000)?.size, full = await decoded(loose, side: 3000, on: canvas)?.size
        record(
            "a picture not yet decoded draws its placeholder, and a bigger decode the copy at hand",
            first == nil && meanwhile == CGSize(width: 512, height: 256), "\(meanwhile ?? .zero) while the 3000 px copy decodes")
        record(
            "a picture is decoded at the size its card needs", fitted == CGSize(width: 512, height: 256) && full == CGSize(width: 3000, height: 1500),
            "\(fitted ?? .zero), \(full ?? .zero)")
        let pictureCard = easel.items.last!
        _ = await decoded(asset, side: 720, on: canvas)
        let drawn = canvas.picture(for: pictureCard, side: 720)
        var refreshed = pictureCard
        refreshed.asset = EaselDocument.store(png(2000), in: easel.assets)?.asset
        record("a card given a new picture draws the old one until the new one decodes", drawn != nil && canvas.picture(for: refreshed, side: 720) === drawn)
        // nine of about 32 MB each, which no card shows
        let unseen = (0..<9).compactMap { EaselDocument.store(png(4096 - 2 * $0), in: easel.assets)?.asset }
        for asset in unseen { _ = await decoded(asset, side: 4096, on: canvas) }
        let kept = unseen.filter { canvas.picture($0, side: 4096) != nil }.count
        record(
            "past 256 MB the canvas lets go of pictures no card on screen shows, and keeps the rest",
            kept < unseen.count && canvas.picture(for: pictureCard, side: 720) != nil, "\(kept) of \(unseen.count) unseen kept")
        let picture = easel.items.last!
        canvas.selection = [picture.id]
        drag(canvas, from: CGPoint(x: picture.frame.maxX, y: picture.frame.maxY), by: [CGSize(width: 90, height: 5)])
        let sized = easel.items.last!.frame
        record("a picture resized by a corner keeps its shape", abs(sized.width / sized.height - 2) < 0.01 && abs(sized.width - picture.frame.width - 90) < 1, "\(sized.size)")

        if let (linkCanvas, linkWindow) = stage() {
            linkCanvas.add([.link(URL(string: "https://example.com/")!, title: "A page", at: CGPoint(x: 40, y: 40))])
            // a y-up bitmap places shadows as a window does, and cacheDisplay doesn't; an export draws the back directly
            let size = linkCanvas.bounds.size, light = NSAppearance(named: .aqua)!
            var cachedBacks = 0
            let renders = [false, true].compactMap { exporting -> Data? in
                guard let bitmap = CGContext(
                    data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return nil }
                bitmap.translateBy(x: 0, y: size.height)
                bitmap.scaleBy(x: 1, y: -1)
                linkCanvas.exporting = exporting
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
                light.performAsCurrentDrawingAppearance { linkCanvas.draw(linkCanvas.bounds) }
                NSGraphicsContext.restoreGraphicsState()
                linkCanvas.exporting = false
                if !exporting { cachedBacks = linkCanvas.backs.count }
                return bitmap.makeImage()?.dataProvider?.data as Data?
            }
            let worst = renders.count == 2 && renders[0].count == renders[1].count
                ? zip(renders[0], renders[1]).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } : 255
            record(
                "a link card drawn from its cached back looks as drawn directly", cachedBacks == 1 && worst <= 6,
                "\(cachedBacks) cached, largest channel difference \(worst)")
            linkCanvas.removeFromSuperview()
            linkWindow.close()
        }

        pasting()
        guard let (other, otherWindow) = stage() else { return record("a second easel gives a canvas", false) }
        defer { otherWindow.close() }
        other.pasteboard = canvas.pasteboard
        canvas.selection = [picture.id]
        canvas.copyItems()
        let sayFull = EaselDocument.sayFull
        var refusals = 0
        EaselDocument.sayFull = { refusals += 1 }
        defer { EaselDocument.sayFull = sayFull }
        other.easel.change { $0 = (0..<EaselDocument.maxItems).map { .text("\($0)", at: CGPoint(x: 0, y: CGFloat($0) * 30)) } }
        other.paste()
        let crowded = (try? FileManager.default.contentsOfDirectory(atPath: other.easel.assets.path))?.count ?? 0
        record("a paste into a full easel stores none of its pictures", crowded == 0 && other.easel.items.count == EaselDocument.maxItems, "\(crowded) files")
        let afterPaste = refusals
        other.add([.text("one more", at: .zero)])
        let afterDrop = refusals
        _ = service.addLink(URL(string: "https://artemisbrowser.app/")!, to: other.easel.id, in: folder)
        record("a full easel says so once for a paste, a drop and a link", (afterPaste, afterDrop, refusals) == (1, 2, 3), "\(afterPaste), \(afterDrop), \(refusals)")
        other.easel.undo()
        canvas.deleteSelection()
        other.paste()
        let pastedAtOnce = other.easel.items.count
        await settle(other.easel, count: 1)
        record("a picture from another easel is stored after the paste returns", pastedAtOnce == 0, "\(pastedAtOnce) at once")
        let pasted = other.easel.items.last, pastedFile = pasted?.asset.flatMap(other.easel.pictureFile)
        let arrived = await decoded(pasted?.asset ?? "", side: 720, on: other)
        record(
            "a picture cut from one easel pastes into another with its file",
            pasted?.kind == "image" && pastedFile.map { FileManager.default.fileExists(atPath: $0.path) } == true && arrived != nil,
            pasted?.asset ?? "nothing pasted")
        easel.undo()

        let viewer = EaselCanvas(easel)
        window.contentView?.addSubview(viewer)
        _ = await decoded(picture.asset ?? "", side: 720, on: viewer)
        weak var viewerPicture: NSImage?
        autoreleasepool { viewerPicture = viewer.picture(picture.asset ?? "", side: 720) }
        let wasDecoded = viewerPicture != nil
        viewer.removeFromSuperview()
        record("a closed canvas lets go of its pictures", wasDecoded && viewerPicture == nil, "decoded \(wasDecoded)")

        let sideways = NSMutableData()
        if let photo = NSBitmapImageRep(data: png(40))?.cgImage, let writer = CGImageDestinationCreateWithData(sideways, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(writer, photo, [kCGImagePropertyOrientation: 6] as CFDictionary)
            CGImageDestinationFinalize(writer)
        }
        let upright = EaselDocument.store(sideways as Data, in: easel.assets)
        record("a photo taken sideways comes in upright", upright?.size == CGSize(width: 20, height: 40), "\(upright?.size ?? .zero)")

        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("https://artemisbrowser.app/download", forType: .URL)
        item.setString("Download Artemis", forType: NSPasteboard.PasteboardType("public.url-name"))
        board.writeObjects([item])
        let landed = canvas.drop(board, at: CGPoint(x: 900, y: 40), from: nil), card = easel.items.last
        record(
            "a dropped link makes a card where it lands, with its title",
            landed && card?.kind == "link" && card?.title == "Download Artemis" && card?.frame.origin == CGPoint(x: 900, y: 40), "\(card?.title ?? "nil")")
        let file = folder.appendingPathComponent("dropped.png")
        try? png(64).write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL, folder.appendingPathComponent("notes.txt") as NSURL])
        let undropped = easel.items.count
        let took = canvas.drop(board, at: CGPoint(x: 900, y: 200), from: nil), right = easel.items.count
        await settle(easel, count: undropped + 1)
        record(
            "a dropped picture file is read after the drop returns, then lands as a picture",
            took && right == undropped && easel.items.last?.kind == "image", "\(right - undropped) at once")
        if let (gone, goneWindow) = stage() {
            let goneFolder = gone.easel.assets.deletingLastPathComponent()
            gone.addPictures(from: [file], at: .zero)
            EaselDocument.forget(gone.easel.id, in: folder)
            try? FileManager.default.removeItem(at: goneFolder)
            try? await Task.sleep(for: .milliseconds(1500))
            goneWindow.close()
            record("a picture landing after its easel was deleted leaves nothing behind", !FileManager.default.fileExists(atPath: goneFolder.path))
        }
        board.clearContents()
        record("a drop with nothing usable is refused", !canvas.drop(board, at: .zero, from: nil))
        board.setString("moved onto itself", forType: .string)
        record("a canvas doesn't take its own drag", !canvas.drop(board, at: .zero, from: canvas))
        easel.undo()
        easel.undo()

        canvas.selection = []
        let all = easel.items.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -EaselCanvas.exportBorder, dy: -EaselCanvas.exportBorder).integral
        let page = canvas.pdf().flatMap { CGDataProvider(data: $0 as CFData) }.flatMap(CGPDFDocument.init)
        let box = page?.page(at: 1)?.getBoxRect(.mediaBox) ?? .zero
        record("the PDF is one page the size of the content", page?.numberOfPages == 1 && box.size == all.size, "\(box.size) for \(all.size)")
        let jpeg = NSBitmapImageRep(data: png(800)).flatMap { $0.representation(using: .jpeg, properties: [:]) }
        if let stored = jpeg.flatMap({ EaselDocument.store($0, in: easel.assets) }) {
            canvas.add([EaselItem.image(asset: stored.asset, size: stored.size, at: CGPoint(x: 100, y: 1200))])
            let dct = canvas.pdf().map { String(decoding: $0, as: UTF8.self).contains("/DCTDecode") } ?? false
            record("a JPEG picture goes into the PDF as JPEG", dct, String(stored.asset.suffix(4)))
            easel.undo()
        } else { record("a JPEG picture goes into the PDF as JPEG", false, "not stored") }

        // what comes in is capped: bytes, stated pixels, a link's title
        let small = png(400), intake = FileManager.default.temporaryDirectory.appendingPathComponent("easel-intake-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: intake, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: intake) }
        let fits = intake.appendingPathComponent("fits.png"), over = intake.appendingPathComponent("over.png")
        try? small.write(to: fits)
        try? small.write(to: over)
        if let handle = try? FileHandle(forWritingTo: over) {
            try? handle.truncate(atOffset: UInt64(EaselDocument.maxBytes + 1))
            try? handle.close()
        }
        let present = easel.items.count
        losses = []
        canvas.addPictures(from: [over], at: CGPoint(x: 100, y: 1600))
        canvas.addPictures(from: [fits], at: CGPoint(x: 100, y: 1600))
        await settle(easel, count: present + 1)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "a dropped picture file over 64 MiB is refused as an unreadable one is; one within it lands",
            easel.items.count == present + 1, "\(easel.items.count - present) landed")
        if easel.items.count > present { easel.undo() }
        let alone = losses
        canvas.addPictures(from: [over, fits], at: CGPoint(x: 100, y: 1600))
        await settle(easel, count: present + 1)
        if easel.items.count > present { easel.undo() }
        let strange = NSPasteboard.withUniqueName(), usual = canvas.pasteboard
        let absent = EaselItem.image(asset: String(repeating: "0", count: 64) + ".png", size: CGSize(width: 40, height: 40), at: .zero)
        strange.clearContents()
        strange.setData((try? JSONEncoder().encode([absent])) ?? Data(), forType: EaselCanvas.pasteType)
        canvas.pasteboard = strange
        canvas.paste()
        for _ in 0..<40 where losses.count < 3 { try? await Task.sleep(for: .milliseconds(50)) }
        canvas.pasteboard = usual
        strange.releaseGlobally()
        record(
            "pictures that can't be added are said, with how many of how many, and those that can be land",
            alone == [[1, 1]] && losses == [[1, 1], [1, 2], [1, 1]] && easel.items.count == present, "\(losses)")
        // 16000×16000 one-bit grey, all zero: about 31 KB on disk, 1 GB once decoded to RGBA
        let side: UInt32 = 16_000, rows = Data(count: Int(side) * (1 + Int(side) / 8))
        let be = { (value: UInt32) in Data(withUnsafeBytes(of: value.bigEndian, Array.init)) }
        let chunk = { (type: String, body: Data) in
            be(UInt32(body.count)) + Data(type.utf8) + body + be(crc32(Data(type.utf8) + body))
        }
        let deflated = (try? (rows as NSData).compressed(using: .zlib) as Data) ?? Data()
        // Adler-32 of zero bytes: a = 1, b = length mod 65521
        let idat = Data([0x78, 0x9C]) + deflated + be(UInt32(rows.count % 65521) << 16 | 1)
        let vast = small.prefix(8) + chunk("IHDR", be(side) + be(side) + Data([1, 0, 0, 0, 0]))
            + chunk("IDAT", idat) + chunk("IEND", Data())
        let stated = CGImageSourceCreateWithData(vast as CFData, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyPixelWidth] as? Int
        record(
            "a picture stating more than 250 million pixels is refused before it is decoded",
            stated == Int(side) && EaselDocument.store(vast, in: easel.assets) == nil
                && EaselDocument.store(small, in: easel.assets) != nil,
            "stated \(stated ?? 0), \(vast.count) bytes")
        let titled = NSPasteboard.withUniqueName()
        titled.clearContents()
        titled.writeObjects([URL(string: "https://example.com/")! as NSURL])
        titled.setString("\u{202E}moc.elpmaxe\n" + String(repeating: "t", count: 400), forType: NSPasteboard.PasteboardType("public.url-name"))
        canvas.take(titled, at: CGPoint(x: 100, y: 1600))
        let title = easel.items.last?.title ?? ""
        record(
            "a link's title keeps at most 200 characters, without bidi marks or line breaks",
            easel.items.last?.known == .link && title.unicodeScalars.count == 200 && !title.contains("\n")
                && !title.unicodeScalars.contains { $0.value == 0x202E },
            "\(title.unicodeScalars.count) scalars")
        easel.undo()
        titled.releaseGlobally()
        let earlier = canvas.shareFile(), latest = canvas.shareFile()
        record(
            "sharing leaves one picture file at most",
            latest.map { (try? FileManager.default.contentsOfDirectory(atPath: $0.deletingLastPathComponent().path)) == [$0.lastPathComponent] } == true
                && earlier?.deletingLastPathComponent() == latest?.deletingLastPathComponent())
        let shot = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        let paper = shot?.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB), ink = shot.map { rep in
            (0..<rep.pixelsWide).contains { rep.colorAt(x: $0, y: Int((a.frame.midY - all.minY) * 2))?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1 < 0.5 }
        }
        record(
            "the PNG is the content at 2x, dark text on white",
            shot?.pixelsWide == Int(all.width * 2) && shot?.pixelsHigh == Int(all.height * 2) && paper?.brightnessComponent ?? 0 > 0.98 && ink == true,
            "\(shot?.pixelsWide ?? 0)×\(shot?.pixelsHigh ?? 0)")
        canvas.selection = [a.id]
        let one = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        record("with a selection, only it is exported", one?.pixelsWide == Int((a.frame.width + 2 * EaselCanvas.exportBorder).rounded(.up) * 2), "\(one?.pixelsWide ?? 0)")
        canvas.copyPicture()
        record("Copy as Picture puts a PNG on the pasteboard", canvas.pasteboard.data(forType: .png)?.isEmpty == false)

        canvas.selection = []
        let before = easel.items.count
        canvas.tool = .draw(.ink)
        canvas.setInk(.red, weight: 4)
        mouse(.leftMouseDown, CGPoint(x: 1500, y: 100), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 1500, y: 100), on: canvas)
        let clicked = easel.items.count
        drag(canvas, from: CGPoint(x: 1500, y: 100), by: [CGSize(width: 20, height: 10), CGSize(width: 20, height: -30), CGSize(width: 40, height: 60)])
        let stroke = easel.items.last
        easel.undo()
        record(
            "a pen stroke is one undo step, in the chosen colour and weight",
            clicked == before && stroke?.kind == "ink" && stroke?.points?.count == 4 && stroke?.frame == CGRect(x: 1500, y: 80, width: 80, height: 60)
                && stroke?.color == "red" && stroke?.weight == 4 && easel.items.count == before && canvas.tool == .draw(.ink), "\(stroke?.frame ?? .zero)")
        canvas.tool = .draw(.arrow)
        drag(canvas, from: CGPoint(x: 1700, y: 300), by: [CGSize(width: -50, height: -20), CGSize(width: -50, height: -20)])
        let arrow = easel.items.last
        record(
            "an arrow points the way it was dragged, and the tool goes back to Select",
            arrow?.kind == "arrow" && arrow?.points == [CGPoint(x: 1, y: 1), .zero] && arrow?.frame == CGRect(x: 1600, y: 260, width: 100, height: 40)
                && canvas.tool == .select && canvas.selection == [arrow?.id], "\(arrow?.points ?? [])")
        canvas.setInk(.blue)
        record("a colour picked with a drawing selected recolours it", easel.items.last?.color == "blue" && easel.items.last?.weight == 4)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code)
                else { continue }
                type == .keyDown ? canvas.keyDown(with: event) : canvas.keyUp(with: event)
            }
        }
        key(124)
        key(125, .shift)
        let nudged = easel.items.last?.frame.origin
        easel.undo()
        record(
            "arrow keys nudge by 1 point, by 10 with Shift, one undo step a press",
            nudged == CGPoint(x: 1601, y: 270) && easel.items.last?.frame.origin == CGPoint(x: 1601, y: 260), "\(nudged ?? .zero)")
        let deep = EaselItem.text("deep", at: CGPoint(x: 100, y: 3000))
        canvas.add([deep])
        let tall = canvas.content ?? .zero
        key(125, .command)
        let bottom = canvas.toCanvas(CGPoint(x: 0, y: canvas.bounds.maxY)).y
        key(126, .command)
        let top = canvas.toCanvas(.zero).y
        record(
            "⌘↓ and ⌘↑ jump to the bottom and top of the content",
            abs(bottom - tall.maxY - EaselCanvas.margin) < 1 && abs(top - tall.minY + EaselCanvas.margin) < 1 && easel.items.last?.frame == deep.frame,
            "\(bottom), \(top) for \(tall)")
        easel.undo()
        canvas.tool = .draw(.box)
        drag(canvas, from: CGPoint(x: 1500, y: 400), by: [CGSize(width: 120, height: 80)])
        let outline = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        func dot(_ x: CGFloat, _ y: CGFloat) -> NSColor? { outline?.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.deviceRGB) }
        let edge = dot(EaselCanvas.exportBorder + 60, EaselCanvas.exportBorder), middle = dot(EaselCanvas.exportBorder + 60, EaselCanvas.exportBorder + 40)
        record(
            "a box is drawn as an outline in its colour",
            easel.items.last?.kind == "box" && (edge?.blueComponent ?? 0) > 0.8 && (edge?.redComponent ?? 1) < 0.3 && (middle?.brightnessComponent ?? 0) > 0.98,
            "edge \(edge?.description ?? "nil")")
        let shape = easel.items.last!
        func centre() -> NSColor? {
            canvas.png().flatMap(NSBitmapImageRep.init(data:))?
                .colorAt(x: Int((EaselCanvas.exportBorder + 60) * 2), y: Int((EaselCanvas.exportBorder + 40) * 2))?.usingColorSpace(.deviceRGB)
        }
        choose("Fill", in: menu(at: CGPoint(x: 1560, y: 400), on: canvas))
        let tinted = centre()
        record(
            "Fill from the menu fills a box at 75 % of its colour",
            (tinted?.blueComponent ?? 0) > 0.8 && (0.1...0.45).contains(tinted?.redComponent ?? 0), "\(tinted?.description ?? "nil")")
        canvas.selection = []
        mouse(.leftMouseDown, CGPoint(x: 1560, y: 440), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 1560, y: 440), on: canvas)
        record("a filled box is picked anywhere inside", canvas.selection == [shape.id])
        easel.save()
        let written = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let savedShape = (written?["items"] as? [[String: Any]])?.last
        record(
            "a filled box saves as filled and the file stays version 1", savedShape?["filled"] as? Bool == true && written?["version"] as? Int == 1,
            "\(savedShape?["filled"] ?? "no filled key")")
        easel.undo()
        record("Fill is one undo step", (tinted?.blueComponent ?? 0) > 0.8 && centre()?.brightnessComponent ?? 0 > 0.98)
        for _ in 0..<4 { easel.undo() }
        canvas.selection = []
        canvas.tool = .select
        let circled = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Circled", at: CGPoint(x: 2000, y: 100))
        let loop = (0...32).map { step in
            let turn = CGFloat(step) / 16 * .pi
            return CGPoint(x: circled.frame.midX + (circled.frame.width / 2 + 30) * cos(turn), y: circled.frame.midY + (circled.frame.height / 2 + 30) * sin(turn))
        }
        let level = EaselItem.drawn(.arrow, through: [CGPoint(x: 2000, y: 400), CGPoint(x: 2200, y: 400)], color: .blue, weight: 8)!
        canvas.add([circled, EaselItem.drawn(.ink, through: loop, color: .red, weight: 2)!, level])
        func click(_ at: CGPoint) -> Set<UUID> {
            canvas.selection = []
            mouse(.leftMouseDown, at, on: canvas)
            mouse(.leftMouseUp, at, on: canvas)
            return canvas.selection
        }
        let inside = click(CGPoint(x: circled.frame.midX, y: circled.frame.midY)), above = click(CGPoint(x: 2100, y: 397))
        record("a drawing is picked by its stroke, so what it circles stays clickable", inside == [circled.id] && above == [level.id])
        canvas.selection = [level.id]
        drag(canvas, from: CGPoint(x: 2200, y: 400), by: [CGSize(width: 50, height: 0)])
        let stretched = easel.items.last?.frame
        record("a straight line stretched by its end stays where it was drawn", stretched == CGRect(x: 2000, y: 400, width: 250, height: 1), "\(stretched ?? .zero)")
        easel.undo()
        easel.undo()

        var unknown = EaselItem.text("", at: .zero)
        unknown.kind = "hologram"
        easel.change { $0.append(unknown) }
        easel.save()
        let saved = easel.items
        service.delete("none", in: folder)
        EaselDocument.forget(easel.id, in: folder)
        let reopened = EaselDocument.open(easel.id, in: folder)
        record("an easel reads back as it was saved, unknown kinds included", reopened?.items == saved && saved.count == 6 && saved.last?.kind == "hologram", "\(reopened?.items.count ?? -1) of \(saved.count)")

        try? Data(#"{"version":1,"name":"Bare"}"#.utf8).write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        let bare = EaselDocument.open(easel.id, in: folder)
        record("a file with no items opens empty", bare?.file.name == "Bare" && bare?.items.isEmpty == true)
        let future = Data(#"{"version":99,"name":"Later","items":[],"extra":1}"#.utf8)
        try? future.write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        record("a file from a newer version isn't opened or rewritten", EaselDocument.open(easel.id, in: folder) == nil && (try? Data(contentsOf: json)) == future)

        EaselDocument.forget(easel.id, in: folder)
        var distant = EaselFile(name: "Far")
        distant.items = [.text("far", at: CGPoint(x: 5000, y: 5000))]
        try? JSONEncoder().encode(distant).write(to: json)
        if let far = service.canvas(easel.id, in: folder) as? EaselCanvas {
            far.setFrameSize(CGSize(width: 800, height: 600))
            let middle = far.toCanvas(CGPoint(x: 400, y: 300)), item = far.easel.items[0].frame
            record("an easel opens on its content", abs(middle.x - item.midX) < 1 && abs(middle.y - item.midY) < 1, "\(middle)")
        } else {
            record("an easel opens on its content", false, "no canvas")
        }

        let webView: AnyClass? = NSClassFromString("WKWebView")
        func playerShown() -> Bool { canvas.subviews.contains { view in webView.map { view.isKind(of: $0) } ?? false } }
        /// the poster's video area is black a quarter of the way across, in a PNG of `item` alone at 2x
        func darkPoster(_ png: Data?, _ item: EaselItem) -> Bool {
            let x = EaselCanvas.exportBorder + item.frame.width / 4, y = EaselCanvas.exportBorder + 28 + (item.frame.height - 28) / 2
            let dot = png.flatMap(NSBitmapImageRep.init(data:))?.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.deviceRGB)
            return dot.map { $0.brightnessComponent < 0.1 } ?? false
        }
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString("https://www.youtube.com/watch?v=dQw4w9WgXcQ", forType: .string)
        canvas.paste()
        let video = easel.items.last
        record(
            "a pasted YouTube address is a 16:9 video card that loads nothing",
            video?.kind == "link" && video?.frame.size == CGSize(width: 320, height: 208) && video.map { darkPoster(canvas.png(), $0) } == true && !playerShown(),
            "\(video?.kind ?? "nil") \(video?.frame.size ?? .zero)")
        if let video {
            let title = CGPoint(x: video.frame.midX, y: video.frame.minY + 10), poster = CGPoint(x: video.frame.minX + 60, y: video.frame.maxY - 40)
            canvas.selection = []
            mouse(.leftMouseDown, title, on: canvas)
            mouse(.leftMouseUp, title, on: canvas)
            let titleSelects = canvas.selection == [video.id] && !playerShown()
            drag(canvas, from: poster, by: [CGSize(width: 20, height: 0), CGSize(width: 20, height: 0)])
            let dragged = easel.items.first { $0.id == video.id }?.frame.origin != video.frame.origin && !playerShown()
            key(51)
            let removed = !easel.items.contains { $0.id == video.id } && !playerShown()
            record(
                "a drag from a video card's picture moves it without playing, a click on its title strip selects it, and Delete removes it",
                titleSelects && dragged && removed, "strip selects \(titleSelects), dragged \(dragged), removed \(removed)")
            easel.undo()
            easel.undo()
        }

        /// `text` pasted into a new text box, then a click elsewhere; the box as it is after
        func pasteIntoTextBox(_ text: String) -> (item: EaselItem?, typed: String) {
            canvas.tool = .text
            mouse(.leftMouseDown, CGPoint(x: 4000, y: 4000), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: 4000, y: 4000), on: canvas)
            let id = easel.items.last?.id, field = canvas.subviews.lazy.compactMap { $0 as? NSTextView }.first
            canvas.pasteboard.clearContents()
            canvas.pasteboard.setString(text, forType: .string)
            _ = field?.readSelection(from: canvas.pasteboard)
            canvas.textDidChange(Notification(name: NSText.didChangeNotification))
            let typed = field?.string ?? "no field"
            mouse(.leftMouseDown, CGPoint(x: 4000, y: 4400), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: 4000, y: 4400), on: canvas)
            return (easel.items.first { $0.id == id }, typed)
        }
        let watch = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        let (boxed, boxedText) = pasteIntoTextBox(watch)
        let playable = boxed.flatMap { canvas.videoArea($0) } != nil && boxed?.frame.size == CGSize(width: 320, height: 208)
        easel.undo()
        let unboxed = easel.items.first { $0.id == boxed?.id }
        record(
            "a YouTube address pasted into a text box is a video card once editing ends, and one undo gives the text back",
            playable && boxed?.url?.absoluteString == watch && unboxed?.kind == "text" && unboxed?.text == watch,
            "pasted \(boxedText), then \(boxed?.kind ?? "nil") \(boxed?.frame.size ?? .zero), undone \(unboxed?.kind ?? "nil")")
        let (site, _) = pasteIntoTextBox(" https://artemisbrowser.app/ \n")
        let (words, _) = pasteIntoTextBox("see https://artemisbrowser.app/")
        record(
            "a text box holding only an address is a link card once editing ends, and one with words too stays text",
            site?.kind == "link" && site?.frame.size == CGSize(width: 280, height: 72) && words?.kind == "text",
            "\(site?.kind ?? "nil") \(site?.frame.size ?? .zero), \(words?.kind ?? "nil")")
        if let id = unboxed?.id { canvas.edit(id) }
        mouse(.leftMouseDown, CGPoint(x: 4000, y: 4400), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 4000, y: 4400), on: canvas)
        let untouched = easel.items.first { $0.id == unboxed?.id }
        record(
            "an address note opened and closed without a change stays text",
            unboxed != nil && untouched?.kind == "text" && untouched?.text == watch, "\(untouched?.kind ?? "nil")")
        easel.change { $0.removeAll { [unboxed?.id, site?.id, words?.id].contains($0.id) } }

        canvas.tool = .text
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString(watch, forType: .string)
        canvas.paste()
        let pastedCard = easel.items.last, pastedTool = canvas.tool, beforeClick = easel.items.count
        if let strip = pastedCard.map({ CGPoint(x: $0.frame.midX, y: $0.frame.minY + 10) }) {
            mouse(.leftMouseDown, strip, on: canvas)
            mouse(.leftMouseUp, strip, on: canvas)
        }
        let boxedOnClick = easel.items.count != beforeClick || canvas.subviews.contains { $0 is NSTextView }
        canvas.endEditing()
        canvas.tool = .text
        let dropped = canvas.drop(canvas.pasteboard, at: CGPoint(x: 5000, y: 5000), from: nil)
        record(
            "a link pasted or dropped with the Text tool on turns on the Select tool, so a click on its card makes no text box",
            pastedCard?.kind == "link" && pastedTool == .select && !boxedOnClick && dropped && canvas.tool == .select,
            "pasted \(pastedTool), click boxed \(boxedOnClick), dropped \(dropped) \(canvas.tool)")
        easel.change { $0.removeAll { $0.url?.absoluteString == watch } }

        final class Shown { var menu: NSMenu?, titles: [String] = [] }
        /// the titles of the menu a click opens on a text box being typed in, sent through the window as AppKit would
        /// the menu a click of `type` opens on a box being typed in, whether the typing outlived it, and the box's
        /// text after that menu's Paste, if it was enabled
        func typingMenu(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> (titles: [String], typing: Bool, pasted: String?) {
            let typedBox = EaselItem.text("Right-click me", at: canvas.toCanvas(CGPoint(x: 400, y: 300)))
            canvas.add([typedBox])
            canvas.edit(typedBox.id)
            defer {
                canvas.endEditing()
                easel.change { $0.removeAll { $0.id == typedBox.id } }
            }
            let spot = CGPoint(x: typedBox.frame.midX, y: typedBox.frame.midY), shown = Shown()
            let began = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard shown.menu == nil, let menu = note.object as? NSMenu else { return }
                    shown.menu = menu
                    shown.titles = menu.items.map(\.title)
                    DispatchQueue.main.async { menu.cancelTracking() }
                }
            }
            // runs in the menu's nested run loop, or ends a text view's click tracking if no menu came
            let giveUp = Timer(timeInterval: 3, repeats: false) { _ in
                MainActor.assumeIsolated {
                    shown.menu?.cancelTracking()
                    if shown.menu == nil, let up = mouseEvent(.leftMouseUp, spot, on: canvas) { window.postEvent(up, atStart: true) }
                }
            }
            RunLoop.main.add(giveUp, forMode: .common)
            canvas.pasteboard.clearContents()
            canvas.pasteboard.setString("pasted in", forType: .string)
            if canvas.subviews.contains(where: { $0 is NSTextView }), let event = mouseEvent(type, spot, on: canvas, flags: flags) { window.sendEvent(event) }
            giveUp.invalidate()
            NotificationCenter.default.removeObserver(began)
            let typing = canvas.subviews.contains { $0 is NSTextView }
            if let menu = shown.menu, let paste = menu.items.firstIndex(where: { $0.title == "Paste" && $0.isEnabled }) { menu.performActionForItem(at: paste) }
            return (shown.titles.filter { !$0.isEmpty }, typing, easel.items.first { $0.id == typedBox.id }?.text)
        }
        window.orderFront(nil)
        let rightClicked = typingMenu(.rightMouseDown), controlClicked = typingMenu(.leftMouseDown, .control)
        window.orderOut(nil)
        let boxMenu = ["Title", "Heading", "Body", "Duplicate", "Delete"]
        let shaped = { (titles: [String]) in
            titles.prefix(3) == ["Cut", "Copy", "Paste"] && titles.filter { $0 == "Paste" }.count == 1 && boxMenu.allSatisfy(titles.contains)
        }
        record(
            "a right-click or control-click on a text box being typed in opens Cut, Copy and Paste for its text, then the box's menu, and the typing goes on",
            shaped(rightClicked.titles) && shaped(controlClicked.titles) && rightClicked.typing && controlClicked.typing,
            "right-click: \(rightClicked.titles.joined(separator: ", ")), typing \(rightClicked.typing); "
                + "control-click: \(controlClicked.titles.joined(separator: ", ")), typing \(controlClicked.typing)")
        record(
            "Paste from that menu lands in the box", rightClicked.pasted == "pasted in" && controlClicked.pasted == "pasted in",
            "\(rightClicked.pasted ?? "nil"), \(controlClicked.pasted ?? "nil")")

        /// the tool bar's and zoom pill's capsules, without their hosting views' 12-point margins
        func capsules(at width: CGFloat) -> (bar: CGRect, pill: CGRect)? {
            canvas.setFrameSize(CGSize(width: width, height: 600))
            guard let bar = canvas.subviews.first(where: { $0 is NSHostingView<EaselTools> }), let pill = canvas.subviews.first(where: { $0 is NSHostingView<EaselZoom> })
            else { return nil }
            return (bar.frame.insetBy(dx: 12, dy: 12), pill.frame.insetBy(dx: 12, dy: 12))
        }
        let narrow = capsules(at: 420), wide = capsules(at: 800)
        // a linked split pane's link badge: a 31-point square in its top-left corner
        let badge = CGRect(x: 0, y: 0, width: 31, height: 31)
        record(
            "in a narrow pane the zoom pill keeps off the tool bar and a split pane's link badge, and in a wide one it sits beside the bar at the bottom",
            narrow.map { !$0.bar.intersects($0.pill) && !badge.intersects($0.pill) && $0.pill.minY < $0.bar.minY && canvas.bounds.contains($0.pill) } == true
                && wide.map { !$0.bar.intersects($0.pill) && $0.pill.maxY == $0.bar.maxY } == true,
            "narrow \(narrow.map { "\($0.bar) \($0.pill)" } ?? "nil"), wide \(wide.map { "\($0.bar) \($0.pill)" } ?? "nil")")

        let oldID = UUID()
        try? Data(
            #"{"version":1,"name":"Old","items":[{"id":"\#(oldID.uuidString)","kind":"link","frame":[[0,0],[280,72]],"url":"https:\/\/youtu.be\/dQw4w9WgXcQ"}]}"#.utf8
        ).write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        let old = EaselDocument.open(easel.id, in: folder)
        old?.save()
        let resaved = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let oldItem = (resaved?["items"] as? [[String: Any]])?.first
        let oldPoster = (service.canvas(easel.id, in: folder) as? EaselCanvas).flatMap { $0.png() }
        record(
            "an old file's YouTube link opens as a video card and saves as version 1",
            old?.items.count == 1 && old?.items.first?.kind == "link" && old.map { darkPoster(oldPoster, $0.items[0]) } == true
                && resaved?["version"] as? Int == 1 && Set(oldItem?.keys.map { $0 } ?? []) == ["id", "kind", "frame", "url"]
                && oldItem?["id"] as? String == oldID.uuidString,
            "\(oldItem?.keys.sorted() ?? [])")

        guard let (wide, wideWindow) = stage() else { return record("a second easel gives a canvas", false) }
        defer { wideWindow.close() }
        wide.add([.text("west", at: CGPoint(x: -1200, y: 0)), .text("east", at: CGPoint(x: 1800, y: 900))])
        wide.zoomToFit()
        let shown = wide.easel.items.map { CGRect(origin: wide.toView($0.frame.origin), size: CGSize(width: $0.frame.width * wide.zoom, height: $0.frame.height * wide.zoom)) }
        record("Zoom to Fit shows every item", shown.allSatisfy { wide.bounds.contains($0) } && wide.zoom < 1, "zoom \(wide.zoom)")
        wide.setZoom(1)
        for _ in 0..<40 {
            if let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -4000, wheel2: -4000, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                wide.scrollWheel(with: scroll)
            }
        }
        let corner = wide.toCanvas(CGPoint(x: wide.bounds.maxX, y: wide.bounds.maxY)), content = wide.content ?? .zero
        let roam = { (span: CGFloat) in max(EaselCanvas.margin, (EaselCanvas.sheet - span) / 2) }
        record(
            "panning roams a sheet centred on the content, and stops at its edge",
            abs(corner.x - content.maxX - roam(content.width)) < 1 && abs(corner.y - content.maxY - roam(content.height)) < 1, "\(corner) for \(content)")
        wide.pasteboard.clearContents()
        wide.pasteboard.setString("far note", forType: .string)
        wide.paste()
        let farNote = wide.easel.items.last.map { wide.toView($0.frame.origin) } ?? .zero
        record("pasting far from the content lands in view", wide.easel.items.count == 3 && wide.bounds.contains(farNote), "\(farNote)")
        var sitePage = EaselItem.image(asset: "page.png", size: CGSize(width: 1440, height: 13_332), at: .zero)
        sitePage.frame.size = CGSize(width: 1440, height: 13_332)
        wide.easel.change { $0 = [sitePage] }
        wide.zoomToFit()
        let siteShown = CGRect(origin: wide.toView(.zero), size: CGSize(width: 1440 * wide.zoom, height: 13_332 * wide.zoom))
        record(
            "Zoom to Fit shows a capture of artemisbrowser.app top to bottom",
            wide.bounds.contains(siteShown.insetBy(dx: 0.5, dy: 0.5)), "zoom \(wide.zoom), \(siteShown) in \(wide.bounds)")
        let beside = EaselItem.image(asset: "beside.png", size: CGSize(width: 360, height: 240), at: CGPoint(x: 1600, y: 0))
        wide.easel.change { $0.append(beside) }
        wide.selection = [beside.id]
        drag(wide, from: CGPoint(x: 1690, y: 60), by: [CGSize(width: 40 / wide.zoom, height: 0)])
        let besideMoved = wide.easel.items.last?.frame ?? .zero
        record(
            "at that zoom a selected picture moves when dragged, without resizing",
            besideMoved.size == beside.frame.size && besideMoved.minX > 1700, "\(besideMoved) at zoom \(wide.zoom)")
        wide.setZoom(100)
        record("zoom stops at 400 %", wide.zoom == 4)

        wide.easel.change { $0 = (0..<EaselDocument.maxItems).map { EaselItem.text("n", at: CGPoint(x: $0, y: 0)) } }
        wide.add([.text("one too many", at: .zero)])
        record("an easel holds at most \(EaselDocument.maxItems) items", wide.easel.items.count == EaselDocument.maxItems)

        // last in the group: an unbounded build traps here and ends the run
        let farTitle = "an easel saved with far-off frames opens and exports without crashing"
        guard let offEasel = service.create(in: folder) else { return record(farTitle, false, "no easel") }
        var offFile = EaselFile(name: "Far Off")
        offFile.items = [.text("west", at: CGPoint(x: -1e308, y: 0)), .text("east", at: CGPoint(x: 1e308, y: 0))]
        try? JSONEncoder().encode(offFile).write(to: folder.appendingPathComponent(offEasel.id).appendingPathComponent("easel.json"))
        guard let opened = service.canvas(offEasel.id, in: folder) as? EaselCanvas else { return record(farTitle, false, "it didn't open") }
        opened.setFrameSize(CGSize(width: 800, height: 600))
        let frames = opened.easel.items.map(\.frame)
        let held = frames.count == 2 && frames.allSatisfy {
            abs($0.minX) <= 1_000_000 && abs($0.minY) <= 1_000_000 && (1...100_000).contains($0.width) && (1...100_000).contains($0.height)
        }
        var farLive = EaselFile(name: "Far Live"), farShot = EaselItem.text("live", at: .zero)
        farShot.live = EaselLive(
            source: EaselLiveSource(selector: "p", crop: CGRect(x: 0, y: 0, width: 1e308, height: 10), width: 800, fallback: CGRect(x: -1e308, y: 0, width: 1e308, height: 1e308)),
            every: 0, refreshed: Date())
        farLive.items = [farShot]
        let liveRects = (try? JSONEncoder().encode(farLive)).flatMap { try? JSONDecoder().decode(EaselFile.self, from: $0) }?.items.first?.live
            .map { [$0.source.crop, $0.source.fallback] }
        let liveHeld = liveRects?.allSatisfy { abs($0.minX) <= 1_000_000 && $0.width <= 100_000 && $0.height <= 100_000 } == true
        let offPNG = opened.png(), offPDF = opened.pdf()
        let pictured = offPNG.map { NSBitmapImageRep(data: $0).map { $0.pixelsWide > 0 && $0.pixelsHigh > 0 } ?? false } ?? true
        let paged = offPDF.map { NSPDFImageRep(data: $0).map { [$0.bounds.width, $0.bounds.height].allSatisfy(\.isFinite) } ?? false } ?? true
        record(
            farTitle, held && liveHeld && pictured && paged && opened.zoom.isFinite && opened.origin.x.isFinite && opened.origin.y.isFinite,
            "\(frames), live \(liveRects.map { "\($0)" } ?? "unread"), PNG \(offPNG?.count ?? -1) bytes, PDF \(offPDF?.count ?? -1) bytes, zoom \(opened.zoom), origin \(opened.origin)")
    }
}
#endif
