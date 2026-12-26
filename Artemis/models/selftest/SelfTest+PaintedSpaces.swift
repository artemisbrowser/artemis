// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// Spaces at the end of the strip, each with its own look and one page painted its own colour, for tests of a switch
    @MainActor struct PaintedSpaces {
        static let paints: [SIMD3<Double>] = [
            SIMD3(0xe0, 0x30, 0x30), SIMD3(0x30, 0x80, 0xc0), SIMD3(0x30, 0xa0, 0x50), SIMD3(0xc0, 0xa0, 0x20), SIMD3(0x80, 0x40, 0xa0),
        ]
        let manager: TabManager
        let window: NSWindow
        private(set) var spaces: [Space] = []
        private(set) var tabs: [BrowserTab] = []
        private let start: Space, previous: BrowserTab.ID?, wasCollapsed: Bool, socket: Int32

        /// makes and shows each space once, `script` run in its page; nil when the window isn't up
        init?(_ name: String, count: Int, script: String = "", manager: TabManager) async {
            let page = """
                <html><body><script>document.body.style.background = '#' + location.pathname.slice(1)
                document.title = 'Page ' + location.pathname.slice(1); \(script)</script></body></html>
                """
            guard let window = BrowserWindows.shared.window(of: manager), let served = serveLoopback(page) else { return nil }
            (self.manager, self.window, socket) = (manager, window, served.socket)
            (start, previous, wasCollapsed) = (manager.currentSpace, manager.selectedTabID, manager.isSidebarCollapsed)
            manager.isSidebarCollapsed = false
            manager.isCommandBarVisible = false
            becomeKey(window)
            for n in 0..<count {
                let space = Space(name: "\(name) \(n + 1)", icon: "circle.fill", appearance: SpacePreset.all[n].appearance)
                manager.spaces.append(space)
                spaces.append(space)
                let tab = manager.newTab(select: false, in: space, opensBar: false)
                tabs.append(tab)
                let url = URL(string: "http://127.0.0.1:\(served.port)/\(Self.hex(n))")!
                tab.webView.load(URLRequest(url: url))
                await settle { tab.url == url && !tab.isLoading }
                manager.selectSpace(space)
                manager.selectedTabID = tab.id
                await land(on: n)
            }
        }

        func remove() {
            shutdown(socket, SHUT_RDWR)
            close(socket)
            manager.selectSpace(start)
            for space in spaces { manager.deleteSpace(space) }
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
            manager.isSidebarCollapsed = wasCollapsed
        }

        /// the page's paint, which its title ends with
        static func hex(_ n: Int) -> String {
            String(format: "%02x%02x%02x", Int(paints[n].x), Int(paints[n].y), Int(paints[n].z))
        }

        /// lands on a space by a click's switch, its page drawn and holding the keyboard, everything at rest
        func land(on n: Int) async {
            manager.selectSpace(spaces[n])
            await settle { shows(n) && window.firstResponder === tabs[n].webView }
            try? await Task.sleep(for: .milliseconds(800))
        }

        // MARK: what is on screen

        /// the RGBA bytes on screen of `rect`, in window points
        func pixels(_ rect: CGRect, of window: NSWindow? = nil) -> [UInt8] {
            typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let window = window ?? self.window, screen = window.convertToScreen(rect)
            let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
            let flipped = CGRect(x: screen.minX, y: NSScreen.screens[0].frame.maxY - screen.maxY, width: rect.width, height: rect.height)
            guard let image = createImage?(flipped, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue() else { return [] }
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return bytes
        }

        func shot(of window: NSWindow? = nil) -> [UInt8] {
            pixels(CGRect(origin: .zero, size: (window ?? self.window).frame.size), of: window)
        }

        /// the share of two shots' pixels that differ by more than 12/255 in a channel, from every seventh pixel
        static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 1 }
            let spots = stride(from: 0, to: a.count, by: 28)
            let off = spots.count { at in (0..<3).contains { abs(Int(a[at + $0]) - Int(b[at + $0])) > 12 } }
            return Double(off) / Double((a.count + 27) / 28)
        }

        /// how much of the window at rest differs from the same space landed on afresh by way of `other`, and from `other`
        func leftover(awayTo other: Int) async -> (left: Double, control: Double) {
            let space = manager.currentSpace, seen = shot()
            await land(on: other)
            let control = Self.difference(seen, shot())
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(1200))
            return (Self.difference(seen, shot()), control)
        }

        /// the colour on screen in the middle of the card
        func colour() -> SIMD3<Double> {
            guard let card = manager.pageStack else { return .zero }
            let r = card.convert(card.bounds, to: nil)
            let bytes = pixels(CGRect(x: r.midX.rounded(), y: r.midY.rounded(), width: 2, height: 2))
            return bytes.count < 4 ? .zero : SIMD3(Double(bytes[0]), Double(bytes[1]), Double(bytes[2]))
        }

        func shows(_ n: Int) -> Bool {
            let off = colour() - Self.paints[n]
            return (off * off).sum() < 40 * 40
        }

        // MARK: the accessibility tree

        static func ax(_ node: NSObject, _ key: String) -> Any? { node.responds(to: Selector(key)) ? node.value(forKey: key) : nil }

        /// every accessibility node under `root`, web views included and what is in them not
        static func nodes(_ root: NSObject, depth: Int = 0) -> [NSObject] {
            guard depth < 60, !(root is WKWebView) else { return [root] }
            let children = (ax(root, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
            return [root] + children.flatMap { nodes($0, depth: depth + 1) }
        }

        static func frame(_ node: NSObject) -> CGRect { (ax(node, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero }

        /// a space's dot at the sidebar's foot; the header of the same name is wider
        func dot(_ n: Int) -> NSObject? {
            sidebar().flatMap { Self.nodes($0).first {
                Self.ax($0, "accessibilityLabel") as? String == spaces[n].name && (1..<60).contains(Self.frame($0).width)
            } }
        }

        /// the hosting view of a window's sidebar
        func sidebar(of window: NSWindow? = nil) -> NSView? {
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            return (window ?? self.window).contentView.map(views)?.first { $0 is PassthroughHostingView<AnyView> }
        }

        // MARK: input

        /// a real click in the middle of a space's dot
        func click(_ n: Int) {
            guard let spot = dot(n).map(Self.frame) else { return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: CGPoint(x: spot.midX, y: spot.midY)), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }

        /// a key pressed and let go, through the app's own monitors and menus
        func type(_ key: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: (window ?? self.window).windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
                ).map { NSApp.sendEvent($0) }
            }
        }

        /// ⌃ and the digit of a space, which must be among the strip's first nine
        func pressDigit(of n: Int, in window: NSWindow? = nil) {
            let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            guard let at = manager.spaces.firstIndex(where: { $0 === spaces[n] }), at < codes.count else { return }
            type("\(at + 1)", code: codes[at], .control, in: window)
        }

        /// two fingers over the sidebar for 320 ms a leg, each leg a share of its width, rightwards when positive;
        /// returns as they lift
        func swipe(_ legs: [CGFloat], in window: NSWindow? = nil) async {
            let window = window ?? self.window
            guard let sidebar = sidebar(of: window) else { return }
            await trackpadSwipe(
                moves: legs.flatMap { Array(repeating: Int32(($0 * sidebar.bounds.width / 20).rounded()), count: 20) },
                over: sidebar, in: window, every: .milliseconds(16), settle: .zero)
        }
    }
}
#endif
