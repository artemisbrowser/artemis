// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import WebKit

@objc private protocol WKWebViewInspectorSPI {
    var _inspector: AnyObject? { get }
}

/// `_WKInspector`, the inspector controller
@objc private protocol WKInspectorSPI {
    func show()
    func close()
    func attach()
    var isVisible: Bool { get }
}

@_cdecl("artemisAddon") public func artemisAddon() -> AnyClass { DevTools.self }

/// the Web Inspector (⌥⌘I, F12). a page is inspectable, Safari's Develop menu included, only
/// while its inspector is open here
final class DevTools: ArtemisAddon {
    private var open: [WeakPage] = []

    override func start(_ host: AddonHost) {
        host.add(
            PageCommand(
                id: "inspector", symbol: "curlybraces", keywords: ["devtools", "developer", "debug", "console"],
                keys: [.init("i", [.command, .option]), .init(Character(UnicodeScalar(0xF70F)!))],
                title: { $0.flatMap(Self.inspector)?.isVisible == true ? "Close Web Inspector" : "Show Web Inspector" },
                run: { [weak self] in self?.toggle($0) }))
    }

    override func stop() {
        for page in open.compactMap(\.page) { close(page) }
    }

    override func holds(_ page: WKWebView) -> Bool { Self.inspector(page)?.isVisible == true }

    override func locked(_ page: WKWebView) { close(page) }

    private static func inspector(_ page: WKWebView) -> WKInspectorSPI? {
        guard page.responds(to: Selector(("_inspector"))),
            let inspector = unsafeBitCast(page, to: WKWebViewInspectorSPI.self)._inspector
        else { return nil }
        return unsafeBitCast(inspector, to: WKInspectorSPI.self)
    }

    private func toggle(_ page: WKWebView) {
        guard let inspector = Self.inspector(page) else { return }
        if inspector.isVisible { return close(page) }
        page.isInspectable = true
        // attached before it shows, it opens docked under the page and never as a window of its own
        inspector.attach()
        inspector.show()
        open = open.filter { $0.page != nil && $0.page !== page } + [WeakPage(page: page)]
    }

    private func close(_ page: WKWebView) {
        if let inspector = Self.inspector(page), inspector.isVisible { inspector.close() }
        page.isInspectable = false
    }
}

private struct WeakPage {
    weak var page: WKWebView?
}
