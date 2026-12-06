// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import WebKit

/// each enabled Boost as a user style sheet and a user script in the shared controllers, which WebKit
/// matches to the Boost's host and its subdomains: in place before first paint, out without a reload.
/// items leave one at a time; `removeAllUserScripts` would take extension content scripts with them
@MainActor
enum BoostInjection {
    /// Settings' global switch: off, no Boost applies anywhere
    static let enabledKey = "boostsEnabled"
    /// how the address bar marks a page an enabled Boost covers
    static let indicatorKey = "boostIndicator"
    enum Indicator: String, CaseIterable { case dot, bolt, tint }

    static let world = WKContentWorld.world(name: "Artemis.Boosts")
    private static let addSheet = NSSelectorFromString("_addUserStyleSheet:")
    private static let removeSheet = NSSelectorFromString("_removeUserStyleSheet:")
    private static let removeScript = NSSelectorFromString("_removeUserScript:")
    /// every SPI below, or Boosts stay off: no half-applied state
    private static let available =
        NSClassFromString("_WKUserStyleSheet")?.instancesRespond(to: NSSelectorFromString(
            "initWithSource:forWKWebView:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:baseURL:level:contentWorld:"))
        == true
        && WKUserScript.instancesRespond(to: NSSelectorFromString(
            "_initWithSource:injectionTime:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:associatedURL:contentWorld:"))
        && [addSheet, removeSheet, removeScript].allSatisfy(WKUserContentController.instancesRespond(to:))
    /// a script never runs where it could drive extension installs
    private static let storePatterns = ["chromewebstore.google.com", "chrome.google.com", "addons.mozilla.org"]
        .flatMap { ["*://\($0)/*", "*://*.\($0)/*"] }
    private static let trustFile = AppStorageLocation.file("boost-trust.json")

    /// what each controller holds, keyed by the source it was made from
    private static let installed = NSMapTable<WKUserContentController, Held>.weakToStrongObjects()
    /// Boost id → SHA-256 of the script this Mac's owner wrote or approved. never exported,
    /// backed up or synced: a script that arrives from elsewhere stays off until approved here
    private static var trusted: [UUID: String] =
        AppStorageLocation.loadDurable([UUID: String].self, from: trustFile) ?? [:]

    /// local builds only until the design is signed off; the self-test plays a channel build
    static var offered = Updates.buildChannel == nil
    /// offered and its add-on installed: Boosts' settings show, and Boosts may apply
    static var isAvailable: Bool { offered && Addons.shared.installed.contains(.boosts) }
    /// available and on in Settings
    static var isEnabled: Bool {
        isAvailable && UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static func start() {
        BoostStore.shared.onChange = {
            forget()
            refresh()
        }
        Addons.shared.onChange(.boosts) {
            if !isAvailable { BoostZap.stop() }
            refresh()
        }
        SharedWebContent.everywhere(apply)
    }

    static func refresh() {
        for controller in SharedWebContent.all { apply(to: controller) }
    }

    /// a Boost's own CSS and script apply only as this Mac's owner last approved them
    static func isTrusted(_ boost: Boost) -> Bool {
        guarded(boost).map { trusted[boost.id] == $0 } ?? true
    }

    /// the owner wrote or approved what `boost` guards as it stands now
    static func trust(_ boost: Boost) {
        let digest = guarded(boost)
        guard trusted[boost.id] != digest else { return }
        trusted[boost.id] = digest
        forget(always: true)
        refresh()
    }

    /// approvals of Boosts that are gone go with them
    private static func forget(always: Bool = false) {
        let live = Set(BoostStore.shared.boosts.map(\.id))
        let kept = trusted.filter { live.contains($0.key) }
        guard always || kept.count != trusted.count else { return }
        trusted = kept
        let saved = trusted.filter { !BoostStore.shared.unsaved.contains($0.key) }
        if let data = try? JSONEncoder().encode(saved) { AppStorageLocation.writeDurableNow(data, to: trustFile) }
    }

    /// digest of the text that needs approval with where it was approved to apply
    private static func guarded(_ boost: Boost) -> String? {
        let everySite = boost.host == Boost.everySite
        let js = everySite ? "" : boost.js
        guard !boost.css.isEmpty || !js.isEmpty else { return nil }
        return digest(
            [
                boost.host, boost.profile?.uuidString ?? "", "\(boost.inPrivate == true)", "\(boost.pageAccess == true)",
                "css", boost.css, "js", js,
            ].joined(separator: "\u{0}"))
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// the sheets in cascade order: every site, then site Boosts outermost first, each Boost's quick
    /// style before its own CSS. a change re-adds only the sheets from the first one that differs
    private static func apply(to controller: WKUserContentController) {
        guard available, let owner = SharedWebContent.owner(of: controller) else { return }
        func rank(_ boost: Boost) -> (Int, String) { (boost.host == Boost.everySite ? 0 : boost.host.count, boost.id.uuidString) }
        var sheets: [(key: String, make: () -> AnyObject)] = []
        var scripts: [String: () -> WKUserScript] = [:]
        for boost in (isEnabled ? BoostStore.shared.boosts : []).sorted(by: { rank($0) < rank($1) })
        where boost.isEnabled && BoostStore.isUsable(host: boost.host) && boost.reaches(owner.profile) {
            let everySite = boost.host == Boost.everySite
            let include = [everySite ? "*://*/*" : "*://*.\(boost.host)/*"]
            let exclude = everySite ? storePatterns : nil
            let quick = boost.quickCSS
            if !quick.isEmpty {
                sheets.append(("quick\(boost.id)\n\(quick)", { sheet(quick, include, exclude) }))
            }
            let trusted = isTrusted(boost)
            if !boost.css.isEmpty, trusted {
                sheets.append(("css\(boost.id)\n\(boost.css)", { sheet(boost.css, include, exclude) }))
            }
            if !boost.js.isEmpty, !everySite, trusted, !owner.isPrivate || boost.inPrivate == true {
                let page = boost.pageAccess == true
                scripts["js\(boost.id)\(page)\n\(boost.js)"] = { script(boost.js, include, page: page) }
            }
        }
        let held = installed.object(forKey: controller) ?? Held()
        let kept = zip(held.sheets, sheets).prefix { $0.0.key == $0.1.key }.count
        for old in held.sheets[kept...] { controller.perform(removeSheet, with: old.item) }
        held.sheets = Array(held.sheets[..<kept]) + sheets[kept...].map { ($0.key, $0.make()) }
        for new in held.sheets[kept...] { controller.perform(addSheet, with: new.item) }
        for (key, old) in held.scripts where scripts[key] == nil {
            controller.perform(removeScript, with: old)
            held.scripts[key] = nil
        }
        for (key, make) in scripts where held.scripts[key] == nil {
            let new = make()
            controller.addUserScript(new)
            held.scripts[key] = new
        }
        installed.setObject(held, forKey: controller)
    }

    private final class Held {
        var sheets: [(key: String, item: AnyObject)] = []
        var scripts: [String: WKUserScript] = [:]
    }

    /// author level: the page wins a tie, `!important` beats the page
    private static func sheet(_ css: String, _ include: [String], _ exclude: [String]?) -> AnyObject {
        unsafeBitCast(NSClassFromString("_WKUserStyleSheet"), to: StyleSheetSPI.Type.self).init(
            source: css, forWKWebView: nil, forMainFrameOnly: false, includeMatchPatternStrings: include,
            excludeMatchPatternStrings: exclude, baseURL: nil, level: 1, contentWorld: world)
    }

    private static func script(_ js: String, _ include: [String], page: Bool) -> WKUserScript {
        unsafeBitCast(WKUserScript.self, to: UserScriptSPI.Type.self).init(
            source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false,
            includeMatchPatternStrings: include,
            excludeMatchPatternStrings: storePatterns, associatedURL: nil,
            contentWorld: page ? .page : world
        ) as! WKUserScript
    }
}

@objc private protocol StyleSheetSPI {
    init(
        source: String, forWKWebView: WKWebView?, forMainFrameOnly: Bool, includeMatchPatternStrings: [String]?,
        excludeMatchPatternStrings: [String]?, baseURL: URL?, level: Int, contentWorld: WKContentWorld?)
}

@objc private protocol UserScriptSPI {
    @objc(_initWithSource:injectionTime:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:associatedURL:contentWorld:)
    init(
        source: String, injectionTime: WKUserScriptInjectionTime, forMainFrameOnly: Bool,
        includeMatchPatternStrings: [String]?, excludeMatchPatternStrings: [String]?, associatedURL: URL?,
        contentWorld: WKContentWorld?)
}
