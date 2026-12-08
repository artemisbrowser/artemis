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
    /// `addonshots`: each add-on in use on a demo site. each "shot <id> x y w h" line (screen points, top-left origin)
    /// holds until tools/addons/shots.sh has captured that rect and deleted the token file named <id>
    static func stageAddonShots(manager: TabManager) async {
        let files = FileManager.default, defaults = UserDefaults.standard
        let tokens = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "addonshots")
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("addon shots: a browser window", false) }
        try? files.createDirectory(at: tokens, withIntermediateDirectories: true)
        let keys = [AgentTask.enabledKey, Intelligence.askPageKey, Intelligence.engineKey(Intelligence.askPageKey)]
        let (was, engines, catalogue, home) = (keys.map { defaults.object(forKey: $0) }, IntelligenceEngine.all, Addons.catalogueURL, manager.currentSpace)
        let space = manager.createSpace(
            name: "Kitchen", icon: "fork.knife", appearance: SpacePreset.all[0].appearance, profileID: manager.currentProfile.id)
        defer {
            for (key, value) in zip(keys, was) { defaults.set(value, forKey: key) }
            (IntelligenceEngine.all, Addons.catalogueURL) = (engines, catalogue)
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
        }
        // the store's add-ons come from inside the lab, never the network
        Addons.catalogueURL = URL(string: "http://127.0.0.1:9/catalogue.json")
        let blank = manager.selectedTab
        var tabs: [BrowserTab] = []
        for (html, url) in ShotPages.all.reversed() {
            let tab = manager.newTab(url: nil, select: true, opensBar: false)
            await load(tab, html: html, at: url)
            tabs.insert(tab, at: 0)
        }
        if let blank { manager.close(blank) }
        manager.isCommandBarVisible = false
        let (recipe, seasons) = (tabs[0], tabs[1])
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 508).rounded(), y: (area.midY - 320).rounded(), width: 1016, height: 641), display: true)
        // inside the rounded corners: window content only
        let rect = window.frame.insetBy(dx: 8, dy: 8)
        func front(_ tab: BrowserTab) async {
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
        }
        func shot(_ name: String, _ ready: Bool, of rect: NSRect = rect) async {
            record("addon shots: \(name) is staged", ready)
            try? await Task.sleep(for: .seconds(2))
            let token = tokens.appending(path: name)
            files.createFile(atPath: token.path, contents: nil)
            emit("shot \(name) \(Int(rect.minX)) \(Int(NSScreen.screens[0].frame.maxY - rect.maxY)) \(Int(rect.width)) \(Int(rect.height))")
            await settle(.seconds(180)) { !files.fileExists(atPath: token.path) }
        }
        func shot(_ id: Addons.ID, _ ready: Bool, of rect: NSRect = rect) async { await shot(id.rawValue, ready, of: rect) }

        await front(seasons)
        let app = WebApps.shared.install(URL(string: ShotPages.all[2].url)!, name: "Pantry", from: space, icon: nil)
        ScoutWindow.open(app)
        let appWindow = WebApps.shared.window(of: app)
        func appPage() -> BrowserTab? { BrowserWindows.shared.manager(for: appWindow)?.selectedTab }
        // the app's own load of the unresolvable host must fail first, or it lands over the demo page
        await settle(.seconds(15)) { appPage()?.loadError != nil }
        if let page = appPage() { await load(page, html: ShotPages.all[2].html, at: ShotPages.all[2].url) }
        appWindow?.setFrame(NSRect(x: rect.maxX - 668, y: rect.minY + 28, width: 640, height: 480), display: true)
        appWindow?.makeKeyAndOrderFront(nil)
        await shot(.webApps, appPage()?.title == "Weekend market · Pantry")
        WebApps.shared.remove(app)

        await front(recipe)
        await Addons.shared.install(.devTools)
        let toggle = AddonPlugins.shared.commands.first { $0.owner == .devTools }?.command.run
        toggle?(recipe.webView)
        try? await Task.sleep(for: .seconds(3))
        await shot(.devTools, toggle != nil)
        toggle?(recipe.webView)
        Addons.shared.uninstall(.devTools)

        await front(recipe)
        let summary = "A vegetarian tart for six: a blind-baked shortcrust case filled with leeks, peas, spinach and soft herbs, "
            + "set in an egg and crème fraîche custard. It takes about 70 minutes and is good warm or at room temperature."
        let reply = try? JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": #"{"summary": "\#(summary)", "action": "none"}"#]]]
        ])
        if let served = serveLoopback(String(decoding: reply ?? Data(), as: UTF8.self), type: "application/json") {
            let engine = IntelligenceEngine(
                name: "Demo", baseURL: URL(string: "http://127.0.0.1:\(served.port)/v1")!, model: "demo", wordBudget: 1500)
            IntelligenceEngine.all = [engine]
            defaults.set(true, forKey: Intelligence.askPageKey)
            defaults.set(engine.id.uuidString, forKey: Intelligence.engineKey(Intelligence.askPageKey))
            manager.opensFindBarAsking = true
            manager.isFindBarVisible = true
            await settle { window.firstResponder is NSTextView }
            let field = window.firstResponder as? NSTextView
            field?.insertText("Summarise this recipe", replacementRange: NSRange(location: NSNotFound, length: 0))
            field?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try? await Task.sleep(for: .seconds(3))
            await shot(.intelligence, field != nil)
            manager.isFindBarVisible = false
            manager.opensFindBarAsking = false
            close(served.socket)
        }

        await front(recipe)
        defaults.set(true, forKey: AgentTask.enabledKey)
        let chat = AgentChat(
            id: UUID(), name: "Market list for the tart", space: space.id, updated: Date(),
            entries: [
                .init(kind: .user, text: "Add what I need for this tart to my weekend market list"),
                .init(kind: .step, text: "Read saltmarsh.example", act: "take_snapshot"),
                .init(kind: .agent, text: "The tart needs eight things. Your list already has **eggs** and **cheese**, so I'll add the other six."),
                .init(kind: .step, text: "Opened pantry.example", act: "open_tab"),
                .init(kind: .step, text: "Fill text field \"Add item\"", act: "fill"),
            ])
        manager.openAgentChat(chat)
        let task = manager.agentTask
        let asking = Task { _ = await task?.ask("Click button \"Save list\"", "pantry.example/lists/weekend", always: true) }
        await shot(.agent, task != nil && manager.isAgentPanelVisible)
        task?.questions.forEach { task?.answer($0, .refuse) }
        await asking.value
        manager.endAgent()
        AgentChats.shared.delete(chat.id, in: BrowserCore.shared.profile(of: space))

        await front(recipe)
        await Addons.shared.install(.boosts)
        if var boost = BoostStore.shared.create(host: "saltmarsh.example") {
            boost.style = BoostStyle(tint: 175, tintAmount: 0.6, dark: true, font: "ui-serif")
            BoostStore.shared.update(boost)
        }
        await load(recipe, html: ShotPages.all[0].html, at: ShotPages.all[0].url)
        manager.boostPane = .style
        manager.toggleBoostPanel()
        await shot(.boosts, manager.isBoostPanelVisible)
        manager.isBoostPanelVisible = false
        BoostStore.shared.boosts.filter { $0.host == "saltmarsh.example" }.forEach(BoostStore.shared.remove)
        Addons.shared.uninstall(.boosts)

        await front(recipe)
        let clipboard = CaptureLibrary.pasteboard
        CaptureLibrary.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-addonshots-\(UUID().uuidString)"))
        if let editor = await PageCaptureFlow.take(.visible, of: recipe) {
            let document = editor.document, w = document.size.width, h = document.size.height
            editor.window.setFrame(rect.insetBy(dx: 30, dy: 10), display: true)
            editor.tool = .select
            document.add([
                CaptureMark(kind: .box, from: CGPoint(x: w * 0.05, y: h * 0.2), to: CGPoint(x: w * 0.45, y: h * 0.34), color: .red),
                CaptureMark(kind: .arrow, from: CGPoint(x: w * 0.62, y: h * 0.5), to: CGPoint(x: w * 0.47, y: h * 0.3), color: .red),
                CaptureMark(kind: .counter, from: CGPoint(x: w * 0.06, y: h * 0.5), to: CGPoint(x: w * 0.06, y: h * 0.5), color: .blue),
                CaptureMark(kind: .counter, from: CGPoint(x: w * 0.06, y: h * 0.6), to: CGPoint(x: w * 0.06, y: h * 0.6), color: .blue),
                CaptureMark(kind: .highlight, from: CGPoint(x: w * 0.09, y: h * 0.47), to: CGPoint(x: w * 0.4, y: h * 0.53), color: .yellow.faded(0.45)),
                CaptureMark(kind: .pixelate, from: CGPoint(x: w * 0.6, y: h * 0.06), to: CGPoint(x: w * 0.95, y: h * 0.13), color: .red),
                CaptureMark(kind: .measure, from: CGPoint(x: w * 0.55, y: h * 0.9), to: CGPoint(x: w * 0.95, y: h * 0.9), color: .green),
            ])
            editor.selection = CGRect(x: w * 0.55, y: h * 0.55, width: w * 0.35, height: h * 0.25).integral
            await settle { editor.selectionAnchor != nil }
            await shot("pane-capture-select", editor.selectionAnchor != nil, of: editor.window.frame)
            editor.apply(.spotlight)
            editor.tool = .arrow
            await shot("pane-capture-spotlight", document.marks.last?.kind == .spotlight, of: editor.window.frame)
            for (tool, name) in [(CaptureTool.arrow, "pane-capture-arrow-options"), (.shape, "pane-capture-shape-options"), (.spotlight, "pane-capture-spotlight-options"), (.measure, "pane-capture-measure-options")] {
                let panel = tool == .shape ? CaptureEditor.Panel.color : .options
                (editor.tool, editor.panel) = (tool, panel)
                if tool == .shape { editor.style.fill = .yellow }
                await settle { NSApp.windows.contains { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") } }
                try? await Task.sleep(for: .milliseconds(400))
                await shot(name, editor.panel == panel, of: editor.window.frame)
            }
            (editor.tool, editor.panel) = (.select, nil)
            let canvas = editor.canvas
            func ruling(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: editor.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
            }
            let over = CGPoint(x: (w * 0.3 + document.origin.x) / document.scale, y: (h * 0.27 + document.origin.y) / document.scale)
            if let moved = NSEvent.mouseEvent(
                with: .mouseMoved, location: canvas.convert(over, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            {
                canvas.mouseMoved(with: moved)
            }
            ruling(.keyDown, 18).map(canvas.keyDown)
            ruling(.keyDown, 123, .shift).map(canvas.keyDown)
            await shot("pane-capture-ruler", canvas.ruler?.end == false, of: editor.window.frame)
            ruling(.keyUp, 18).map(canvas.keyUp)
            (editor.tool, editor.panel) = (.arrow, nil)
            await shot(.capture, true, of: editor.window.frame)
            await editor.redact()
            // a popover is its own window: imaged alone, whatever else is on screen stays out of it
            typealias CreateImage = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
            let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
            for (panel, title) in [(CaptureEditor.Panel.look, "look"), (.export, "export"), (.presets, "presets"), (.scan, "scan")] {
                let before = Set(NSApp.windows.map(\.windowNumber))
                editor.panel = panel
                await settle(.seconds(5)) { NSApp.windows.contains { !before.contains($0.windowNumber) && $0.isVisible } }
                try? await Task.sleep(for: .seconds(1))
                let popover = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }
                let image = popover.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                record("addon shots: pane-capture-\(title) is imaged", (try? png?.write(to: tokens.appending(path: "pane-capture-\(title).png"))) != nil)
                editor.panel = nil
                await settle(.seconds(5)) { popover?.isVisible != true }
            }
            let note = CGContext(
                data: nil, width: 1200, height: 760, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            note?.setFillColor(CGColor(gray: 1, alpha: 1))
            note?.fill(CGRect(x: 0, y: 0, width: 1200, height: 760))
            let noted = [
                "Saltmarsh Kitchen delivery note", "Signed off by Grace Hopper", "Mail ada@example.com or call +44 20 7946 0958",
                "Card 4242 4242 4242 4242", "Download q3-report.pdf from saltmarsh.example.org",
            ]
            for (index, text) in noted.enumerated() {
                note?.textPosition = CGPoint(x: 60, y: 660 - index * 84)
                let font = NSFont.systemFont(ofSize: 34, weight: index == 0 ? .bold : .regular)
                note.map { CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])), $0) }
            }
            if let code = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("https://saltmarsh.example.org/order/41".utf8)])?.outputImage
                .flatMap({ CIContext().createCGImage($0, from: $0.extent) })
            {
                note?.interpolationQuality = .none
                note?.draw(code, in: CGRect(x: 60, y: 50, width: 220, height: 220))
            }
            if let image = note?.makeImage() {
                let file = FileManager.default.temporaryDirectory.appending(path: "artemis-addonshots-\(UUID().uuidString).png")
                let found = CaptureEditor(image: image, scale: 2, file: file, source: nil, isTemporary: true, copied: false)
                found.window.setFrame(rect.insetBy(dx: 30, dy: 10), display: true)
                found.showScan()
                await settle(.seconds(20)) { found.scan != nil && found.exposed.isEmpty }
                await settle { NSApp.windows.contains { $0 != found.window && $0 != editor.window && $0.isVisible && $0.className.contains("Popover") } }
                try? await Task.sleep(for: .seconds(1))
                await shot("pane-capture-scan-found", found.hits.contains { $0.kind == .name }, of: found.window.frame)
                found.window.close()
                try? FileManager.default.removeItem(at: file)
            }
            for (layout, compact) in [("preview", false), ("compact", true)] {
                UserDefaults.standard.set(compact, forKey: CaptureExportPanel.compactKey)
                editor.export = CaptureExport(format: .jpeg, quality: 0.8, maxBytes: 150_000)
                editor.panel = .export
                await settle { labelled("Export Size") != nil }
                try? await Task.sleep(for: .seconds(2))
                let panel = NSApp.windows.first { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") }
                let png = panel.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                    .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                record("addon shots: pane-capture-export-\(layout) is imaged", (try? png?.write(to: tokens.appending(path: "pane-capture-export-\(layout).png"))) != nil)
                editor.panel = nil
                await settle(.seconds(5)) { panel?.isVisible != true }
            }
            UserDefaults.standard.removeObject(forKey: CaptureExportPanel.compactKey)
            editor.export = CaptureExport()
            editor.panel = .presets
            let edits = await tapLabelled("Edit \(CapturePreset.all[0].name)")
            await settle { labelled("Preset Name") != nil }
            try? await Task.sleep(for: .seconds(1))
            let form = NSApp.windows.first { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") }
            let formPNG = form.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            record("addon shots: pane-capture-preset-edit is imaged", edits && (try? formPNG?.write(to: tokens.appending(path: "pane-capture-preset-edit.png"))) != nil)
            editor.panel = nil
            let file = editor.file
            editor.window.close()
            try? await Task.sleep(for: .seconds(1))
            try? files.removeItem(at: file)
        }
        CaptureLibrary.pasteboard.releaseGlobally()
        CaptureLibrary.pasteboard = clipboard

        // the store itself, for checking: "pane-" shots stay out of the asset catalogue
        SettingsView.open(.addons)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        await settle(.seconds(10)) { labelled("About \(Addons.ID.devTools.title)") != nil }
        if let pane = settings() {
            pane.setFrame(NSRect(origin: pane.frame.origin, size: NSSize(width: pane.frame.width, height: 760)), display: true)
            await shot("pane-store", true, of: pane.frame)
            let opened = await tapLabelled("About \(Addons.ID.devTools.title)")
            await settle(.seconds(5)) { pane.attachedSheet != nil }
            await shot("pane-detail", opened && pane.attachedSheet != nil, of: pane.frame)
            _ = await tapLabelled("Done", in: pane.attachedSheet)
            SettingsSpotlight.shared.reveal(.capturesPresets)
            await settle(.seconds(10)) { labelled("New Preset", in: pane) != nil }
            await shot("pane-capture-settings", labelled("New Preset", in: pane) != nil, of: pane.frame)
            SettingsSpotlight.shared.lit = nil
            pane.close()
        }
    }
}
#endif
