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
    /// how Dark turns a page dark
    static let darkKey = "boostDark"
    enum Dark: String { case filter, recolour }
    static var dark: Dark { Dark(rawValue: UserDefaults.standard.string(forKey: darkKey) ?? "") ?? .recolour }
    private static func bundled(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        else { preconditionFailure("\(name).js missing from the app bundle") }
        return source
    }
    private static let recolourSource = bundled("recolour")
    /// Dark by filtering's judge: leaves a page that is already dark, and its dark regions, unfiltered
    private static let judgeSource = bundled("darkjudge")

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

    /// the add-on is installed: Boosts' settings show, and Boosts may apply
    static var isAvailable: Bool { Addons.shared.installed.contains(.boosts) }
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

    /// a Boost's Dark covers `url`; such a page is asked for its own dark scheme first
    static func darkens(_ url: URL?, profile: UUID) -> Bool {
        guard isEnabled, let host = url?.host() else { return false }
        let page = Boost(host: host)
        return BoostStore.shared.boosts.filter { $0.isEnabled && BoostStore.isUsable(host: $0.host) && $0.reaches(profile) && $0.covers(page) }
            .sorted { rank($0).0 > rank($1).0 }
            .lazy.compactMap { $0.style?.dark }.first == true
    }

    static func refresh() {
        for controller in SharedWebContent.all { apply(to: controller) }
        // an open page's main frame takes Dark on or off now; its other frames on their next load
        for tab in BrowserWindows.shared.allManagers.flatMap(\.allTabs) {
            let on = darkens(tab.url, profile: tab.loginProfile)
            guard on != tab.boostDark else { continue }
            tab.boostDark = on
            let source = dark == .recolour ? (on ? recolourSource : "window.__artemisRecolour?.stop()") : on ? judgeSource : nil
            if let source { tab.madeWebView?.evaluateJavaScript(source, in: nil, in: world) }
        }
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

    /// coming from a build that ran every Boost unasked: approves those saved here as they stand, unless this Mac
    /// already keeps approvals. true when there is any Boost. runs inside `Addons.shared`'s init, so it can't refresh
    static func trustEarlier() -> Bool {
        let boosts = BoostStore.shared.saved
        if !boosts.isEmpty, !FileManager.default.fileExists(atPath: trustFile.path) {
            for boost in boosts { trusted[boost.id] = guarded(boost) }
            forget(always: true)
        }
        return !boosts.isEmpty
    }

    /// approvals of Boosts that are gone go with them; those of saved Boosts are written when any did, or `always`
    static func forget(always: Bool = false) {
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

    private static func rank(_ boost: Boost) -> (Int, String) { (boost.host == Boost.everySite ? 0 : boost.host.count, boost.id.uuidString) }

    /// the sheets in cascade order: every site, then site Boosts outermost first, each Boost's quick
    /// style before its own CSS. a change re-adds only the sheets from the first one that differs;
    /// every key names its host, so a Boost moved to another site moves its sheets and script
    private static func apply(to controller: WKUserContentController) {
        guard available, let owner = SharedWebContent.owner(of: controller) else { return }
        var sheets: [(key: String, make: () -> AnyObject)] = []
        var scripts: [String: () -> WKUserScript] = [:]
        let active = (isEnabled ? BoostStore.shared.boosts : []).sorted(by: { rank($0) < rank($1) })
            .filter { $0.isEnabled && BoostStore.isUsable(host: $0.host) && $0.reaches(owner.profile) }
        let styled = active.filter { $0.style != nil }
        let recolours = dark == .recolour
        for boost in active {
            let everySite = boost.host == Boost.everySite
            let include = [everySite ? "*://*/*" : "*://*.\(boost.host)/*"]
            let exclude = everySite ? storePatterns : nil
            // one style sheet per page: each Boost's style takes in what outer ones set, and leaves inner ones' pages
            if var style = boost.style {
                style = styled.filter { $0.covers(boost) && rank($0) < rank(boost) }.reversed().reduce(style) { $0.over($1.style!) }
                let inner = styled.filter { $0.host != boost.host && boost.covers($0) }.map { "*://*.\($0.host)/*" }
                let skip = (exclude ?? []) + inner
                if style.dark == true, recolours {
                    style.dark = nil
                    scripts["dark\(boost.host)\(skip)"] = { script(recolourSource, include, skip, start: true, world: world) }
                } else if style.dark == true {
                    scripts["judge\(boost.host)\(skip)"] = { script(judgeSource, include, skip, start: true, world: world) }
                }
                let css = style.css
                if !css.isEmpty {
                    sheets.append(("style\(boost.id)\(boost.host)\(skip)\n\(css)", { sheet(css, include, skip.isEmpty ? nil : skip, mainFrameOnly: true) }))
                }
            }
            let zaps = boost.zapCSS
            if !zaps.isEmpty {
                sheets.append(("zaps\(boost.id)\(boost.host)\n\(zaps)", { sheet(zaps, include, exclude) }))
            }
            let trusted = isTrusted(boost)
            if !boost.css.isEmpty, trusted {
                sheets.append(("css\(boost.id)\(boost.host)\n\(boost.css)", { sheet(boost.css, include, exclude) }))
            }
            if !boost.js.isEmpty, !everySite, trusted, !owner.isPrivate || boost.inPrivate == true {
                let page = boost.pageAccess == true
                scripts["js\(boost.id)\(boost.host)\(page)\n\(boost.js)"] = { script(boost.js, include, storePatterns, world: page ? .page : world) }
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

    /// author level: the page wins a tie, `!important` beats the page. a style keeps to the main frame,
    /// where Dark's counter-filter on a frame already shows the frame as it is
    private static func sheet(_ css: String, _ include: [String], _ exclude: [String]?, mainFrameOnly: Bool = false) -> AnyObject {
        unsafeBitCast(NSClassFromString("_WKUserStyleSheet"), to: StyleSheetSPI.Type.self).init(
            source: css, forWKWebView: nil, forMainFrameOnly: mainFrameOnly, includeMatchPatternStrings: include,
            excludeMatchPatternStrings: exclude, baseURL: nil, level: 1, contentWorld: world)
    }

    /// a Boost's script runs at document end; Dark's at document start. both run in every frame
    private static func script(_ js: String, _ include: [String], _ exclude: [String], start: Bool = false, world: WKContentWorld)
        -> WKUserScript
    {
        unsafeBitCast(WKUserScript.self, to: UserScriptSPI.Type.self).init(
            source: js, injectionTime: start ? .atDocumentStart : .atDocumentEnd, forMainFrameOnly: false,
            includeMatchPatternStrings: include,
            excludeMatchPatternStrings: exclude, associatedURL: nil,
            contentWorld: world
        ) as! WKUserScript
    }
}

@objc private protocol StyleSheetSPI {
    init(
        source: String, forWKWebView: WKWebView?, forMainFrameOnly: Bool, includeMatchPatternStrings: [String]?,
        excludeMatchPatternStrings: [String]?, baseURL: URL?, level: Int, contentWorld: WKContentWorld?)
}

@objc protocol UserScriptSPI {
    @objc(_initWithSource:injectionTime:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:associatedURL:contentWorld:)
    init(
        source: String, injectionTime: WKUserScriptInjectionTime, forMainFrameOnly: Bool,
        includeMatchPatternStrings: [String]?, excludeMatchPatternStrings: [String]?, associatedURL: URL?,
        contentWorld: WKContentWorld?)
}
