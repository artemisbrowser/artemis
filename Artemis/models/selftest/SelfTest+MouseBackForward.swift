// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// mouse buttons 4 and 5 on a page in an offscreen window, posted through NSApp as a real press is
    static func testMouseBackForward() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "selftest-mousebuttons-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = ["a", "b", "c"].map { name in
            let page = folder.appending(path: "\(name).html")
            try? Data("""
                <html><title>\(name)</title><body style="height:100vh;margin:0" \
                onmouseup="document.title='\(name) up '+event.button"></body></html>
                """.utf8).write(to: page)
            return page
        }
        let tab = BrowserTab()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        tab.webView.frame = window.contentLayoutRect
        window.contentView = tab.webView
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for page in pages {
            tab.webView.loadFileURL(page, allowingReadAccessTo: folder)
            await settle { tab.webView.url == page && !tab.webView.isLoading }
        }
        var buttons: [Int] = []
        func press(_ button: Int64) async {
            for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                guard let made = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 200, y: 150), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .otherMouseUp ? 0 : 1)?.cgEvent
                else { continue }
                made.setIntegerValueField(.mouseEventButtonNumber, value: button)
                guard let event = NSEvent(cgEvent: made) else { continue }
                buttons.append(event.buttonNumber)
                NSApp.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(300))
            await settle { !tab.webView.isLoading }
        }
        let name = { tab.webView.url?.deletingPathExtension().lastPathComponent ?? "none" }

        await press(3)
        let back = name()
        await press(4)
        let forward = name()
        await press(4)
        let end = name(), title = tab.webView.title ?? ""
        await press(2)
        let middle = name()
        record(
            "mousebuttons: button 4 goes back one page and button 5 forward one, and the page still sees the release",
            back == "b" && forward == "c" && end == "c" && title == "c up 4" && middle == "c",
            "back \(back), forward \(forward), at the end \(end) titled \(title), middle \(middle), buttons \(buttons)")
    }

    /// a drag from the page onto the sidebar ends for the page; a press on the sidebar never starts one there
    static func testReleaseOverSidebar() async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let tab = BrowserTab(), content = NSView(frame: window.contentLayoutRect)
        let sidebar = PassthroughHostingView(rootView: AnyView(Color.gray))
        tab.webView.frame = content.bounds
        sidebar.frame = NSRect(x: 0, y: 0, width: 150, height: 300)
        content.addSubview(tab.webView)
        content.addSubview(sidebar)
        window.contentView = content
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await load(tab, html: """
            <body style="height:100vh;margin:0"><script>window.seen = [];
            for (const kind of ['mousedown', 'mouseup']) addEventListener(kind, e => seen.push(kind + e.button))</script>
            """)
        let page = NSPoint(x: 300, y: 150), side = NSPoint(x: 60, y: 150)
        /// what the page heard of `button` pressed at one point and let go at another, sent as AppKit does to the pressed view
        func heard(_ button: Int64, from start: NSPoint, to end: NSPoint) async -> String {
            _ = try? await tab.webView.evaluateJavaScript("seen = []; 0")
            let left = button == 0
            let steps: [(NSEvent.EventType, NSPoint)] = [
                (left ? .leftMouseDown : .otherMouseDown, start), (left ? .leftMouseDragged : .otherMouseDragged, end),
                (left ? .leftMouseUp : .otherMouseUp, end),
            ]
            for (type, point) in steps {
                guard let made = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp || type == .otherMouseUp ? 0 : 1)?.cgEvent
                else { continue }
                made.setIntegerValueField(.mouseEventButtonNumber, value: button)
                guard let event = NSEvent(cgEvent: made) else { continue }
                switch type {
                case .leftMouseDown: tab.webView.mouseDown(with: event)
                case .leftMouseDragged: tab.webView.mouseDragged(with: event)
                case .leftMouseUp: tab.webView.mouseUp(with: event)
                case .otherMouseDown: tab.webView.otherMouseDown(with: event)
                case .otherMouseDragged: tab.webView.otherMouseDragged(with: event)
                default: tab.webView.otherMouseUp(with: event)
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
            return (try? await tab.webView.evaluateJavaScript("seen.join(' ')")) as? String ?? "no page"
        }
        let left = await heard(0, from: page, to: side), middle = await heard(2, from: page, to: side)
        record(
            "mousebuttons: a drag that starts on the page and ends over the sidebar is let go for the page",
            left == "mousedown0 mouseup0" && middle == "mousedown1 mouseup1", "left [\(left)], middle [\(middle)]")
        let offSide = await heard(0, from: side, to: page), offSideMiddle = await heard(2, from: side, to: page)
        let within = await heard(0, from: side, to: side)
        record(
            "mousebuttons: the page hears nothing of a press that starts on the sidebar, wherever it ends",
            offSide.isEmpty && offSideMiddle.isEmpty && within.isEmpty,
            "left [\(offSide)], middle [\(offSideMiddle)], left on the sidebar [\(within)]")
    }
}
#endif
