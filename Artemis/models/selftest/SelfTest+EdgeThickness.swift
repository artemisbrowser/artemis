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
    /// a drag on Settings' edge thickness slider is stored, and the page takes the rim it names
    static func testEdgeThickness(manager: TabManager) async {
        // the flush card's far corners sit in the stage's own, so they must be cut too
        let corners = [0, 8, WindowChrome.range.upperBound].map { inset -> Bool in
            let preview = ImageRenderer(content: WindowEdgePreview(inset: inset, ink: .white).frame(width: 400, height: 170))
            preview.scale = 1
            guard let rep = preview.cgImage.map(NSBitmapImageRep.init(cgImage:)) else { return false }
            let alpha = { (x: Int, y: Int) in rep.colorAt(x: x, y: y)?.alphaComponent ?? -1 }
            let right = rep.pixelsWide - 1 - Int(inset), top = Int(inset)
            return alpha(right, top) < 0.5 && alpha(right, rep.pixelsHigh - 1 - top) < 0.5 && alpha(right, rep.pixelsHigh / 2) == 1
        }
        record("edge thickness: the preview's page keeps round far corners at no rim, a middle one and the thickest", corners == [true, true, true], "\(corners)")
        let defaults = UserDefaults.standard
        let saved = [SettingsView.paneKey, WindowChrome.edgeInsetKey].map { ($0, defaults.object(forKey: $0)) }
        let tab = manager.newTab(url: URL(string: "https://example.com/"), select: true)
        _ = await loadRemote(tab, "https://example.com/")
        defer {
            manager.close(tab)
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        defaults.set(WindowChrome.defaultEdgeInset, forKey: WindowChrome.edgeInsetKey)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        SettingsView.open(.appearance)
        await settle(.seconds(10)) { settings()?.title == SettingsPane.appearance.rawValue }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 30 else { return [] }
            return [e] + ((ax(e, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        // the system slider is drawn by SwiftUI, so only accessibility says where it is
        func track() -> NSRect? {
            settings().flatMap { window in
                elements(window).filter { ax($0, "accessibilityLabel") as? String == "Edge thickness" }
                    .compactMap { (ax($0, "accessibilityFrame") as? NSValue)?.rectValue }
                    .max { $0.width < $1.width }.map { window.convertFromScreen($0) }
            }
        }
        // a frame read while the pane slides in is a place the slider is no longer at
        var seen: NSRect?
        await settle(.seconds(8)) {
            seen = track()
            try? await Task.sleep(for: .milliseconds(400))
            return seen != nil && seen == track()
        }
        guard let window = settings(), let slider = track(), slider.width > 100 else {
            return record("edge thickness: Settings shows its slider", false, "frame \(String(describing: track()))")
        }
        await yieldScreen(emit)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(5)) { NSApp.isActive && window.isKeyWindow }
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let setWindowLocation = dlsym(dlopen(nil, RTLD_NOW), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: SetWindowLocation.self) }
        func stored() -> Double { WindowChrome.edgeInset }
        func rim() -> Double {
            guard let content = tab.webView.window?.contentView else { return -1 }
            return content.frame.width - tab.webView.convert(tab.webView.bounds, to: nil).maxX
        }
        // past either end, so the drag lands on the range's bound whatever the knob's width
        var held: [Double] = []
        func drag(toEnd high: Bool) async {
            let from = NSPoint(x: slider.midX, y: slider.midY), end = NSPoint(x: high ? slider.maxX + 40 : slider.minX - 40, y: slider.midY)
            let path = [from] + (1...6).map { NSPoint(x: from.x + (end.x - from.x) * Double($0) / 6, y: from.y) }
            let types = [CGEventType.leftMouseDown] + path.dropFirst().map { _ in .leftMouseDragged } + [.leftMouseUp]
            for (type, at) in zip(types, path + [end]) {
                if type == .leftMouseUp { held.append(stored()) }
                let onScreen = window.convertPoint(toScreen: at)
                guard let field = CGEventField(rawValue: 51),
                    let cg = CGEvent(
                        mouseEventSource: nil, mouseType: type,
                        mouseCursorPosition: CGPoint(x: onScreen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - onScreen.y), mouseButton: .left)
                else { continue }
                cg.setIntegerValueField(.mouseEventClickState, value: 1)
                cg.setIntegerValueField(field, value: Int64(window.windowNumber))
                setWindowLocation?(cg, CGPoint(x: at.x, y: window.frame.height - at.y))
                if let event = NSEvent(cgEvent: cg) { NSApp.postEvent(event, atStart: false) }
                try? await Task.sleep(for: .milliseconds(30))
            }
            await settle(.seconds(3)) { stored() == (high ? WindowChrome.range.upperBound : WindowChrome.range.lowerBound) }
            try? await Task.sleep(for: .milliseconds(700))
        }
        await drag(toEnd: false)
        let none = (stored(), rim())
        await drag(toEnd: true)
        let thick = (stored(), rim())
        record(
            "edge thickness: dragging the slider to either end stores that rim, and the page draws it",
            none.0 == 0 && abs(none.1) < 1 && thick.0 == WindowChrome.range.upperBound && abs(thick.1 - thick.0) < 1,
            "to None: stored \(none.0), page rim \(none.1); to Thick: stored \(thick.0), page rim \(thick.1); stored before each release \(held), key \(window.isKeyWindow)")
    }
}
#endif
