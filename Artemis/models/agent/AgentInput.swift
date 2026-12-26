// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// real mouse and key events handed straight to a web view in a window: pages see them as trusted, and
/// Artemis's own gesture watch never does, so they open no download, permission or popup Artemis gates
@MainActor
enum AgentInput {
    struct Unavailable: Error {}

    private static var eventNumber = 0

    /// whether input at `point`, in the page's own coordinates in CSS pixels, or with none the keys, would reach a web
    /// frame with only web frames around it; false where that can't be told
    static func staysOnWeb(at point: CGPoint? = nil, in webView: WKWebView) async -> Bool {
        guard let paths = await PageTranslation.framePaths(in: webView) else { return false }
        guard let point else {
            guard paths.allSatisfy({ $0.last?.responds(to: NSSelectorFromString("_isFocused")) == true }) else { return false }
            // with no frame focused, the keys go to the page's own
            return isWeb(paths.first { $0.last?.value(forKey: "_isFocused") as? Bool == true } ?? paths[0])
        }
        guard webView.responds(to: NSSelectorFromString("_hitTestAtPoint:inFrameCoordinateSpace:completionHandler:")) else { return false }
        let spot = CGPoint(x: point.x * webView.pageZoom, y: point.y * webView.pageZoom)
        let hit: WKFrameInfo? = await withCheckedContinuation { done in
            unsafeBitCast(webView, to: WKWebViewHitTestSPI.self)._hitTest(at: spot, in: nil) { node, _ in
                done.resume(returning: node?.value(forKey: "frame") as? WKFrameInfo)
            }
        }
        guard let hit, let path = paths.first(where: { $0.last.map { isSame($0, hit) } == true }) else { return false }
        return isWeb(path + [hit])
    }

    /// whether a script may act in `frame`, by where `webView` shows it now; false where that can't be told
    static func isPagePart(_ frame: WKFrameInfo, of webView: WKWebView) async -> Bool {
        guard let path = await PageTranslation.framePaths(in: webView)?.first(where: { $0.last.map { isSame($0, frame) } == true }) else { return false }
        return isPagePart(path + [frame])
    }

    enum FrameOwner {
        /// `inherited` is a sandboxed srcdoc or data frame, whose owner is the frame around it
        case web, inherited, other

        init(origin: String, scheme: String?) {
            if [origin, scheme ?? ""].contains(where: { ["http", "https"].contains($0.lowercased()) }) {
                self = .web
            } else {
                self = origin.isEmpty && ["about", "data"].contains(scheme?.lowercased()) ? .inherited : .other
            }
        }
    }

    /// `path` is a frame's owner after those of the frames it sits in, outermost first
    static func isPagePart(_ path: [FrameOwner]) -> Bool { path.first == .web && !path.contains(.other) }

    static func isPagePart(_ path: [WKFrameInfo]) -> Bool { isPagePart(path.map(owner(of:))) }

    private static func isWeb(_ path: [WKFrameInfo]) -> Bool { path.allSatisfy { owner(of: $0) == .web } }

    private static func owner(of frame: WKFrameInfo) -> FrameOwner {
        .init(origin: frame.securityOrigin.protocol, scheme: frame.request.url?.scheme)
    }

    private static func isSame(_ one: WKFrameInfo, _ other: WKFrameInfo) -> Bool {
        one.responds(to: NSSelectorFromString("_isSameFrame:")) && unsafeBitCast(one, to: WKFrameInfoSPI.self)._isSameFrame(other)
    }

    /// `point` is in the page's viewport, CSS pixels
    static func move(to point: CGPoint, in webView: WKWebView) throws {
        let window = try window(of: webView)
        webView.mouseMoved(with: try mouse(.mouseMoved, at: point, in: webView, window))
    }

    static func click(at point: CGPoint, count: Int, in webView: WKWebView) throws {
        let window = try window(of: webView)
        for n in 1...count {
            webView.mouseDown(with: try mouse(.leftMouseDown, at: point, in: webView, window, count: n))
            webView.mouseUp(with: try mouse(.leftMouseUp, at: point, in: webView, window, count: n))
        }
    }

    static func insert(_ text: String, in webView: WKWebView) throws {
        try responding(webView) {
            if let client = webView as? NSTextInputClient {
                client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                webView.insertText(text)
            }
        }
    }

    /// select all, undo and redo by their menu actions, up this web view's own responder chain only; never the clipboard's
    static func command(_ key: String, shift: Bool, in webView: WKWebView) throws -> Bool {
        let action = switch (key.lowercased(), shift) {
        case ("a", false): "selectAll:"
        case ("z", false): "undo:"
        case ("z", true): "redo:"
        default: ""
        }
        guard !action.isEmpty else { return false }
        try responding(webView) { _ = webView.tryToPerform(Selector(action), with: nil) }
        return true
    }

    static func press(_ key: String, shift: Bool, in webView: WKWebView) throws {
        let codes: [String: (UInt16, Int)] = [
            "Enter": (36, 13), "Tab": (48, 9), "Escape": (53, 27), "Backspace": (51, 127),
            "ArrowLeft": (123, NSLeftArrowFunctionKey), "ArrowRight": (124, NSRightArrowFunctionKey),
            "ArrowDown": (125, NSDownArrowFunctionKey), "ArrowUp": (126, NSUpArrowFunctionKey),
            "Home": (115, NSHomeFunctionKey), "End": (119, NSEndFunctionKey),
            "PageUp": (116, NSPageUpFunctionKey), "PageDown": (121, NSPageDownFunctionKey),
        ]
        let window = try window(of: webView)
        let (code, scalar) = codes[key] ?? (0, 0)
        let characters = codes[key] == nil ? key : UnicodeScalar(scalar).map { String($0) } ?? ""
        try responding(webView) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                else { continue }
                if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
            }
        }
    }

    private static func window(of webView: WKWebView) throws -> NSWindow {
        guard let window = webView.window else { throw Unavailable() }
        return window
    }

    /// the web view takes the keys for `body`, then the focus goes back where it was
    private static func responding(_ webView: WKWebView, _ body: () -> Void) throws {
        let window = try window(of: webView)
        let previous = window.firstResponder
        if previous !== webView { window.makeFirstResponder(webView) }
        body()
        if previous !== webView, let previous { window.makeFirstResponder(previous) }
    }

    private static func mouse(
        _ type: NSEvent.EventType, at point: CGPoint, in webView: WKWebView, _ window: NSWindow, count: Int = 0
    ) throws -> NSEvent {
        let zoom = webView.pageZoom
        let local = NSPoint(x: point.x * zoom, y: webView.isFlipped ? point.y * zoom : webView.bounds.height - point.y * zoom)
        eventNumber += 1
        guard let event = NSEvent.mouseEvent(
            with: type, location: webView.convert(local, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: count,
            pressure: type == .leftMouseDown ? 1 : 0)
        else { throw Unavailable() }
        return event
    }
}

/// `point` is in the page's coordinates times its zoom, wherever it is scrolled; the node's `frame` is the one it is in,
/// at any depth and through closed shadow roots
@objc private protocol WKWebViewHitTestSPI {
    @objc(_hitTestAtPoint:inFrameCoordinateSpace:completionHandler:)
    func _hitTest(at point: CGPoint, in frame: WKFrameInfo?, _ completionHandler: @escaping (AnyObject?, NSError?) -> Void)
}

@objc private protocol WKFrameInfoSPI {
    func _isSameFrame(_ frame: WKFrameInfo) -> Bool
}
