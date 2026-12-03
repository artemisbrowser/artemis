// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// raised when the kit gains API; the app skips a plug-in built against a higher one
public let artemisKitAPI = 2

/// a plug-in's main class, returned by its `@_cdecl("artemisAddon") public func … -> AnyClass`. the app
/// makes one when the add-on is added or at launch, and calls `stop` when it is removed
@MainActor open class ArtemisAddon: NSObject {
    public required override init() { super.init() }

    open func start(_ host: AddonHost) {}

    open func stop() {}

    /// true keeps the page's web view awake (never hibernated)
    open func holds(_ page: WKWebView) -> Bool { false }

    /// the page just went behind a space lock: close anything showing its content
    open func locked(_ page: WKWebView) {}
}

@MainActor public protocol AddonHost: AnyObject {
    /// a command on the focused page, in the View menu and ⌘T; dropped when the add-on is removed
    func add(_ command: PageCommand)
}

@MainActor public struct PageCommand {
    public struct Key {
        public let key: Character
        public let modifiers: NSEvent.ModifierFlags

        public init(_ key: Character, _ modifiers: NSEvent.ModifierFlags = []) {
            self.key = key
            self.modifiers = modifiers
        }
    }

    public let id: String
    public let symbol: String
    public let keywords: [String]
    /// the first is shown in the menu; the rest are extra shortcuts
    public let keys: [Key]
    /// nil while the page has no web view yet
    public let title: (WKWebView?) -> String
    public let run: (WKWebView) -> Void

    public init(
        id: String, symbol: String, keywords: [String] = [], keys: [Key] = [],
        title: @escaping (WKWebView?) -> String, run: @escaping (WKWebView) -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.keywords = keywords
        self.keys = keys
        self.title = title
        self.run = run
    }
}

/// the web-apps add-on's half: each web app's launcher in Applications, a small native app holding its Dock tile,
/// badge and ⌘-Tab entry that hands every activation to this browser. a launcher is named by the app's `id`
@MainActor public protocol WebAppLaunchers: AnyObject {
    /// writes or rewrites the launcher at `bundle`; it keeps the `ArtemisAppID` Info.plist key the browser reads
    func write(_ bundle: URL, id: UUID, name: String, icon: NSImage)
    /// false for one an older build wrote, which `write` brings up to date
    func isCurrent(_ bundle: URL) -> Bool
    func icon(of bundle: URL) -> NSImage?
    func launch(_ bundle: URL)
    func quit(_ id: UUID)
    func isRunning(_ id: UUID) -> Bool
    /// nil or empty clears it
    func badge(_ id: UUID, _ label: String?)
    func iconChanged(_ id: UUID)
    /// told of a launcher quit from the Dock or with ⌘Q
    var quitFromDock: ((UUID) -> Void)? { get set }
}
