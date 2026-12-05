// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import CoreGraphics
import WebKit

/// offscreen window that hosts unmounted web views during native input without stealing focus
private final class OffscreenAgentWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// dispatches real AppKit pointer, wheel and keyboard events directly to a `WKWebView`
/// without moving the cursor, activating the app, or stealing key focus
final class AgentInput {
    static let shared = AgentInput()

    enum MouseButton {
        case left, right, middle
    }

    enum DispatchError: Error {
        case unavailable
    }

    private var eventNumber = 1

    private init() {}

    private func nextEventNumber() -> Int {
        eventNumber += 1
        return eventNumber
    }

    private func makeOffscreenWindow(size: CGSize) -> OffscreenAgentWindow {
        let window = OffscreenAgentWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        return window
    }

    /// runs `body` with a window backing `webView`, transiently hosting unmounted views offscreen
    func withWindow<T>(
        for webView: WKWebView, settle: Duration? = nil, _ body: (NSWindow) async throws -> T
    ) async throws -> T {
        if let existing = webView.window {
            return try await body(existing)
        }
        guard webView.superview == nil else {
            throw DispatchError.unavailable
        }
        let targetSize = webView.frame.size.width >= 64 && webView.frame.size.height >= 64
            ? webView.frame.size : BrowserTab.unseenSize
        let window = makeOffscreenWindow(size: targetSize)
        guard let content = window.contentView else {
            throw DispatchError.unavailable
        }
        webView.frame = NSRect(origin: .zero, size: targetSize)
        content.addSubview(webView)
        webView.layoutSubtreeIfNeeded()
        do {
            let result = try await body(window)
            if let settle { try? await Task.sleep(for: settle) }
            webView.removeFromSuperview()
            window.close()
            return result
        } catch {
            webView.removeFromSuperview()
            window.close()
            throw error
        }
    }

    /// resizes an unmounted web view, or updates its window content size when mounted
    func setViewportSize(_ size: CGSize, on webView: WKWebView) {
        let clamped = CGSize(
            width: max(320, min(size.width, 4096)),
            height: max(200, min(size.height, 4096)))
        if webView.window == nil || webView.window is OffscreenAgentWindow {
            webView.frame = NSRect(origin: .zero, size: clamped)
            webView.layoutSubtreeIfNeeded()
        } else if let window = webView.window {
            window.setContentSize(clamped)
        }
    }

    // MARK: - Pointer

    func move(
        to viewportPoint: CGPoint, in webView: WKWebView, modifiers: NSEvent.ModifierFlags = []
    ) async throws {
        try await withWindow(for: webView, settle: .milliseconds(25)) { window in
            let pt = self.windowPoint(for: viewportPoint, in: webView)
            if let event = self.mouseEvent(.mouseMoved, at: pt, in: window, modifiers: modifiers) {
                webView.mouseMoved(with: event)
            }
        }
    }

    func click(
        at viewportPoint: CGPoint, in webView: WKWebView, button: MouseButton = .left,
        clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []
    ) async throws {
        try await withWindow(for: webView, settle: .milliseconds(50)) { window in
            let pt = self.windowPoint(for: viewportPoint, in: webView)
            if let move = self.mouseEvent(.mouseMoved, at: pt, in: window, modifiers: modifiers) {
                webView.mouseMoved(with: move)
            }
            let (downType, upType) = self.buttonTypes(for: button)
            for count in 1...max(1, clickCount) {
                if let down = self.mouseEvent(
                    downType, at: pt, in: window, modifiers: modifiers, clickCount: count, pressure: 1)
                {
                    self.dispatchMouse(down, to: webView, button: button, isDown: true)
                }
                if let up = self.mouseEvent(
                    upType, at: pt, in: window, modifiers: modifiers, clickCount: count, pressure: 0)
                {
                    self.dispatchMouse(up, to: webView, button: button, isDown: false)
                }
            }
        }
    }

    func mouseDown(
        at viewportPoint: CGPoint, in webView: WKWebView, button: MouseButton = .left,
        clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []
    ) async throws {
        try await withWindow(for: webView, settle: .milliseconds(25)) { window in
            let pt = self.windowPoint(for: viewportPoint, in: webView)
            let (downType, _) = self.buttonTypes(for: button)
            if let down = self.mouseEvent(
                downType, at: pt, in: window, modifiers: modifiers, clickCount: clickCount, pressure: 1)
            {
                self.dispatchMouse(down, to: webView, button: button, isDown: true)
            }
        }
    }

    func mouseUp(
        at viewportPoint: CGPoint, in webView: WKWebView, button: MouseButton = .left,
        clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []
    ) async throws {
        try await withWindow(for: webView, settle: .milliseconds(40)) { window in
            let pt = self.windowPoint(for: viewportPoint, in: webView)
            let (_, upType) = self.buttonTypes(for: button)
            if let up = self.mouseEvent(
                upType, at: pt, in: window, modifiers: modifiers, clickCount: clickCount, pressure: 0)
            {
                self.dispatchMouse(up, to: webView, button: button, isDown: false)
            }
        }
    }

    func drag(
        from start: CGPoint, to end: CGPoint, steps: Int = 6, in webView: WKWebView
    ) async throws {
        let count = max(1, min(steps, 60))
        try await withWindow(for: webView, settle: .milliseconds(40)) { window in
            let startPt = self.windowPoint(for: start, in: webView)
            if let move = self.mouseEvent(.mouseMoved, at: startPt, in: window) {
                webView.mouseMoved(with: move)
            }
            if let down = self.mouseEvent(.leftMouseDown, at: startPt, in: window, clickCount: 1, pressure: 1) {
                webView.mouseDown(with: down)
            }
            for step in 1...count {
                let t = CGFloat(step) / CGFloat(count)
                let curr = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                let pt = self.windowPoint(for: curr, in: webView)
                if let dragged = self.mouseEvent(.leftMouseDragged, at: pt, in: window, pressure: 1) {
                    webView.mouseDragged(with: dragged)
                }
            }
            let endPt = self.windowPoint(for: end, in: webView)
            if let up = self.mouseEvent(.leftMouseUp, at: endPt, in: window, clickCount: 1, pressure: 0) {
                webView.mouseUp(with: up)
            }
        }
    }

    // MARK: - Wheel Scroll

    func scrollWheel(
        at viewportPoint: CGPoint, deltaX: Double, deltaY: Double, in webView: WKWebView
    ) async throws {
        try await withWindow(for: webView, settle: .milliseconds(35)) { window in
            let pt = self.windowPoint(for: viewportPoint, in: webView)
            if let move = self.mouseEvent(.mouseMoved, at: pt, in: window) {
                webView.mouseMoved(with: move)
            }
            // pixel wheel deltas: negative wheel1 scrolls down (increasing scrollTop)
            let wheelY = Int32(clamping: Int((-deltaY).rounded()))
            let wheelX = Int32(clamping: Int((-deltaX).rounded()))
            guard let cgEvent = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: wheelY, wheel2: wheelX, wheel3: 0)
            else { throw DispatchError.unavailable }
            let screenPt = window.convertPoint(toScreen: pt)
            if let primaryHeight = NSScreen.screens.first?.frame.height {
                cgEvent.location = CGPoint(x: screenPt.x, y: primaryHeight - screenPt.y)
            }
            guard let nsEvent = NSEvent(cgEvent: cgEvent) else { throw DispatchError.unavailable }
            webView.scrollWheel(with: nsEvent)
        }
    }

    // MARK: - Keyboard and Text

    private func withFirstResponder(_ webView: WKWebView, in window: NSWindow, _ body: () throws -> Void) rethrows {
        let previous = window.firstResponder
        let restore = !(window is OffscreenAgentWindow) && previous !== webView && (previous is NSText)
        if window.firstResponder !== webView { window.makeFirstResponder(webView) }
        defer {
            if restore, let previous { window.makeFirstResponder(previous) }
        }
        try body()
    }

    func insertText(_ text: String, in webView: WKWebView) async throws {
        try await withWindow(for: webView, settle: .milliseconds(35)) { window in
            self.withFirstResponder(webView, in: window) {
                if let client = webView as? NSTextInputClient {
                    client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                } else {
                    webView.insertText(text)
                }
            }
        }
    }

    func selectAllAndClear(in webView: WKWebView) async throws {
        try await withWindow(for: webView, settle: .milliseconds(25)) { window in
            self.withFirstResponder(webView, in: window) {
                webView.selectAll(nil)
                webView.deleteBackward(nil)
            }
        }
    }

    func pressKey(_ key: String, modifiers: [String], in webView: WKWebView) async throws {
        let flags = Self.modifierFlags(from: modifiers)
        try await withWindow(for: webView, settle: .milliseconds(45)) { window in
            try self.withFirstResponder(webView, in: window) {
                if flags.contains(.command), self.performCommandShortcut(key: key, flags: flags, on: webView) {
                    return
                }
                let spec = Self.keySpec(for: key, shift: flags.contains(.shift))
                let ts = ProcessInfo.processInfo.systemUptime
                guard let down = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ts,
                    windowNumber: window.windowNumber, context: nil,
                    characters: spec.characters, charactersIgnoringModifiers: spec.unmodified,
                    isARepeat: false, keyCode: spec.keyCode),
                    let up = NSEvent.keyEvent(
                        with: .keyUp, location: .zero, modifierFlags: flags, timestamp: ts + 0.005,
                        windowNumber: window.windowNumber, context: nil,
                        characters: spec.characters, charactersIgnoringModifiers: spec.unmodified,
                        isARepeat: false, keyCode: spec.keyCode)
                else { throw DispatchError.unavailable }
                webView.keyDown(with: down)
                webView.keyUp(with: up)
            }
        }
    }

    func keyDown(_ key: String, modifiers: [String], in webView: WKWebView) async throws {
        let flags = Self.modifierFlags(from: modifiers)
        try await withWindow(for: webView, settle: .milliseconds(25)) { window in
            try self.withFirstResponder(webView, in: window) {
                let spec = Self.keySpec(for: key, shift: flags.contains(.shift))
                guard let down = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: spec.characters, charactersIgnoringModifiers: spec.unmodified,
                    isARepeat: false, keyCode: spec.keyCode)
                else { throw DispatchError.unavailable }
                webView.keyDown(with: down)
            }
        }
    }

    func keyUp(_ key: String, modifiers: [String], in webView: WKWebView) async throws {
        let flags = Self.modifierFlags(from: modifiers)
        try await withWindow(for: webView, settle: .milliseconds(25)) { window in
            try self.withFirstResponder(webView, in: window) {
                let spec = Self.keySpec(for: key, shift: flags.contains(.shift))
                guard let up = NSEvent.keyEvent(
                    with: .keyUp, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: spec.characters, charactersIgnoringModifiers: spec.unmodified,
                    isARepeat: false, keyCode: spec.keyCode)
                else { throw DispatchError.unavailable }
                webView.keyUp(with: up)
            }
        }
    }

    // MARK: - Helpers

    private func windowPoint(for viewportPoint: CGPoint, in webView: WKWebView) -> NSPoint {
        let zoom = webView.pageZoom
        let vx = viewportPoint.x * zoom
        let vy = viewportPoint.y * zoom
        let viewPoint = webView.isFlipped
            ? NSPoint(x: vx, y: vy)
            : NSPoint(x: vx, y: webView.bounds.height - vy)
        return webView.convert(viewPoint, to: nil)
    }

    private func buttonTypes(for button: MouseButton) -> (NSEvent.EventType, NSEvent.EventType) {
        switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle: (.otherMouseDown, .otherMouseUp)
        }
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow,
        modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 0, pressure: Float = 0
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: nextEventNumber(), clickCount: clickCount, pressure: pressure)
    }

    private func dispatchMouse(_ event: NSEvent, to webView: WKWebView, button: MouseButton, isDown: Bool) {
        switch (button, isDown) {
        case (.left, true): webView.mouseDown(with: event)
        case (.left, false): webView.mouseUp(with: event)
        case (.right, true): webView.rightMouseDown(with: event)
        case (.right, false): webView.rightMouseUp(with: event)
        case (.middle, true): webView.otherMouseDown(with: event)
        case (.middle, false): webView.otherMouseUp(with: event)
        }
    }

    private func performCommandShortcut(key: String, flags: NSEvent.ModifierFlags, on webView: WKWebView) -> Bool {
        guard !flags.contains(.control), !flags.contains(.option) else { return false }
        switch key.lowercased() {
        case "a" where !flags.contains(.shift):
            webView.selectAll(nil)
            return true
        case "c" where !flags.contains(.shift):
            return NSApp.sendAction(Selector(("copy:")), to: webView, from: nil)
        case "v" where !flags.contains(.shift):
            return NSApp.sendAction(Selector(("paste:")), to: webView, from: nil)
        case "x" where !flags.contains(.shift):
            return NSApp.sendAction(Selector(("cut:")), to: webView, from: nil)
        case "z":
            let selector = flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
            return NSApp.sendAction(selector, to: webView, from: nil)
        default:
            return false
        }
    }

    static func modifierFlags(from names: [String]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for raw in names {
            switch raw.lowercased() {
            case "shift": flags.insert(.shift)
            case "control", "ctrl": flags.insert(.control)
            case "alt", "option": flags.insert(.option)
            case "meta", "command", "cmd": flags.insert(.command)
            default: break
            }
        }
        return flags
    }

    /// parses Playwright-style chord strings like `"Meta+A"` or `"Shift+Tab"` into `(key, modifiers)`
    static func parseChord(_ raw: String, extraModifiers: [String] = []) -> (key: String, modifiers: [String]) {
        guard raw.contains("+"), raw != "+" else { return (raw, extraModifiers) }
        let parts = raw.split(separator: "+").map(String.init)
        guard let last = parts.last, parts.count > 1 else { return (raw, extraModifiers) }
        return (last, extraModifiers + parts.dropLast())
    }

    private static func keySpec(for key: String, shift: Bool) -> (keyCode: UInt16, characters: String, unmodified: String) {
        switch key {
        case "Enter", "Return": return (36, "\r", "\r")
        case "Tab": return (48, "\t", "\t")
        case "Space", " ": return (49, " ", " ")
        case "Backspace": return (51, "\u{7F}", "\u{7F}")
        case "Escape", "Esc": return (53, "\u{1B}", "\u{1B}")
        case "Delete": return (117, String(UnicodeScalar(NSDeleteFunctionKey)!), String(UnicodeScalar(NSDeleteFunctionKey)!))
        case "ArrowLeft": return (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!), String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        case "ArrowRight": return (124, String(UnicodeScalar(NSRightArrowFunctionKey)!), String(UnicodeScalar(NSRightArrowFunctionKey)!))
        case "ArrowDown": return (125, String(UnicodeScalar(NSDownArrowFunctionKey)!), String(UnicodeScalar(NSDownArrowFunctionKey)!))
        case "ArrowUp": return (126, String(UnicodeScalar(NSUpArrowFunctionKey)!), String(UnicodeScalar(NSUpArrowFunctionKey)!))
        case "Home": return (115, String(UnicodeScalar(NSHomeFunctionKey)!), String(UnicodeScalar(NSHomeFunctionKey)!))
        case "End": return (119, String(UnicodeScalar(NSEndFunctionKey)!), String(UnicodeScalar(NSEndFunctionKey)!))
        case "PageUp": return (116, String(UnicodeScalar(NSPageUpFunctionKey)!), String(UnicodeScalar(NSPageUpFunctionKey)!))
        case "PageDown": return (121, String(UnicodeScalar(NSPageDownFunctionKey)!), String(UnicodeScalar(NSPageDownFunctionKey)!))
        case "F1": return (122, String(UnicodeScalar(NSF1FunctionKey)!), String(UnicodeScalar(NSF1FunctionKey)!))
        case "F2": return (120, String(UnicodeScalar(NSF2FunctionKey)!), String(UnicodeScalar(NSF2FunctionKey)!))
        case "F3": return (99, String(UnicodeScalar(NSF3FunctionKey)!), String(UnicodeScalar(NSF3FunctionKey)!))
        case "F4": return (118, String(UnicodeScalar(NSF4FunctionKey)!), String(UnicodeScalar(NSF4FunctionKey)!))
        case "F5": return (96, String(UnicodeScalar(NSF5FunctionKey)!), String(UnicodeScalar(NSF5FunctionKey)!))
        case "F6": return (97, String(UnicodeScalar(NSF6FunctionKey)!), String(UnicodeScalar(NSF6FunctionKey)!))
        case "F7": return (98, String(UnicodeScalar(NSF7FunctionKey)!), String(UnicodeScalar(NSF7FunctionKey)!))
        case "F8": return (100, String(UnicodeScalar(NSF8FunctionKey)!), String(UnicodeScalar(NSF8FunctionKey)!))
        case "F9": return (101, String(UnicodeScalar(NSF9FunctionKey)!), String(UnicodeScalar(NSF9FunctionKey)!))
        case "F10": return (109, String(UnicodeScalar(NSF10FunctionKey)!), String(UnicodeScalar(NSF10FunctionKey)!))
        case "F11": return (103, String(UnicodeScalar(NSF11FunctionKey)!), String(UnicodeScalar(NSF11FunctionKey)!))
        case "F12": return (111, String(UnicodeScalar(NSF12FunctionKey)!), String(UnicodeScalar(NSF12FunctionKey)!))
        default:
            let lower = key.lowercased()
            let code = ansiKeyCodes[lower] ?? 0
            let chars = shift ? key.uppercased() : key
            return (code, chars, lower)
        }
    }

    private static let ansiKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "`": 50,
    ]
}
