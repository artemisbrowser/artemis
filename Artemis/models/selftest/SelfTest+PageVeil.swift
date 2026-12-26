// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// switched on, the card's changes of width hold the page at its size under a blurred picture, then resize it once
    /// and clear the picture. switched off, as a whole or one by one, no picture is taken and no layer is added
    static func testPageVeil(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let served = serveLoopback("<html><body style='background:#3080c0'><h1>page</h1></body></html>")
        else { return record("page veil: the browser has a window and the page is served", false) }
        let defaults = UserDefaults.standard
        let keys = [PageBlur.enabledKey, "sidebarWidth"] + PageBlur.allCases.map(\.key)
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        let frame = window.frame
        manager.isCommandBarVisible = false
        manager.isLibraryOpen = false
        becomeKey(window)
        let previous = manager.selectedTabID, wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let tab = manager.newTab(select: true, opensBar: false)
        let url = URL(string: "http://127.0.0.1:\(served.port)/veil")!
        tab.webView.load(URLRequest(url: url))
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.endAgent()
            manager.isLibraryOpen = false
            manager.isSidebarCollapsed = wasCollapsed
            manager.close(tab)
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            window.setFrame(frame, display: true)
        }
        for key in keys { defaults.removeObject(forKey: key) }
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1400, height: frame.height), display: true)
        await settle { tab.url == url && !tab.isLoading }
        try? await Task.sleep(for: .seconds(1))
        guard let host = tab.webView.superview as? WebHostView else {
            return record("page veil: the page is in the window", false)
        }
        func veil() -> NSView? { host.subviews.first { "\(type(of: $0))" == "Veil" } }
        struct Seen { var widths = 0, pictures = 0, peak: CGFloat = 0, layers = false, rests = false }
        func watch(_ act: @escaping @MainActor () async -> Void) async -> Seen {
            var seen = Seen(), last = tab.webView.frame.width
            let pictures = WebHostView.pictures, started = CACurrentMediaTime()
            var isDone = false
            let acting = Task { await act(); isDone = true }
            while !isDone || CACurrentMediaTime() - started < 1.6 {
                if tab.webView.frame.width != last { (seen.widths, last) = (seen.widths + 1, tab.webView.frame.width) }
                if let veil = veil() {
                    seen.layers = true
                    seen.peak = max(seen.peak, CGFloat(veil.layer?.presentation()?.opacity ?? 0))
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            await acting.value
            seen.pictures = WebHostView.pictures - pictures
            seen.rests = veil() == nil && last == host.bounds.width.rounded(.down)
            return seen
        }
        func handles(in view: NSView) -> [NSView] {
            ("\(type(of: view))".contains("HandleView") ? [view] : []) + view.subviews.flatMap(handles)
        }
        func drag() async {
            guard let grip = handles(in: root).min(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
            else { return }
            let start = grip.convert(grip.bounds, to: nil).midX
            for (type, travel) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, 20), (.leftMouseDragged, 40), (.leftMouseUp, 40)] {
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: start + CGFloat(travel), y: 300), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                ).map { type == .leftMouseDown ? grip.mouseDown(with: $0) : type == .leftMouseUp ? grip.mouseUp(with: $0) : grip.mouseDragged(with: $0) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        /// one of the three changes of width, put back unseen
        func change(_ kind: PageBlur) async -> Seen {
            let seen = await watch {
                switch kind {
                case .edgeDrag: await drag()
                case .sidebarSlide: manager.isSidebarCollapsed = true
                case .panelSlide: manager.showAgent()
                }
            }
            switch kind {
            case .edgeDrag: defaults.removeObject(forKey: "sidebarWidth")
            case .sidebarSlide: manager.isSidebarCollapsed = false
            case .panelSlide: manager.endAgent()
            }
            try? await Task.sleep(for: .seconds(1))
            return seen
        }

        for kind in PageBlur.allCases {
            let seen = await change(kind)
            record(
                "page veil: off by default, \(kind.rawValue) takes no picture and adds no layer",
                seen.pictures == 0 && !seen.layers && seen.widths > 0 && seen.rests, "\(seen)")
        }
        defaults.set(true, forKey: PageBlur.enabledKey)
        for kind in PageBlur.allCases {
            let on = await change(kind)
            record(
                "page veil: switched on, \(kind.rawValue) goes over a blurred page that resizes once",
                on.widths == 1 && on.peak > 0.9 && on.pictures == 1 && on.rests, "\(on)")
            defaults.set(false, forKey: kind.key)
            let off = await change(kind)
            defaults.removeObject(forKey: kind.key)
            record(
                "page veil: \(kind.rawValue)'s own switch turns its blur off alone",
                off.pictures == 0 && !off.layers && off.rests, "\(off)")
        }
        for opens in [true, false] {
            let seen = await watch { manager.isLibraryOpen = opens }
            record(
                "page veil: the Library \(opens ? "opens" : "closes") without a blur",
                seen.pictures == 0 && !seen.layers && seen.widths == 0, "\(seen)")
        }
        let turned = await watch {
            manager.isSidebarCollapsed = true
            try? await Task.sleep(for: .milliseconds(150))
            manager.isSidebarCollapsed = false
        }
        record("page veil: a slide turned round ends with the page clear and at its size", turned.rests, "\(turned)")
        manager.isSidebarCollapsed = true
        try? await Task.sleep(for: .milliseconds(120))
        manager.selectedTabID = previous
        try? await Task.sleep(for: .seconds(1))
        manager.selectedTabID = tab.id
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "page veil: a tab left mid-slide comes back clear and at its size",
            veil() == nil && tab.webView.frame.width == host.bounds.width.rounded(.down),
            "page \(tab.webView.frame.width) of \(host.bounds.width)")
    }
}
#endif
