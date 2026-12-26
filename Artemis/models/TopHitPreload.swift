// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

/// the command bar's top hit starts loading unseen the moment the bar picks it; plain Return shows that page
extension TabManager {
    static let preloadsTopHitKey = "preloadsTopHit"
    /// off until switched on, except in a build with no channel
    static let preloadsTopHitDefault = Updates.buildChannel == nil

    static var preloadsTopHit: Bool {
        UserDefaults.standard.object(forKey: preloadsTopHitKey) as? Bool ?? preloadsTopHitDefault
    }

    /// a page held this long unseen is let go
    static let topHitPatience: TimeInterval = 30

    /// load `host`'s page unseen in place of whatever was held; nil lets go
    func holdTopHit(_ host: String?) {
        if let host, heldTopHit?.host == host { return }
        dropTopHit()
        guard let host, let url = URLInput.directURL(host), url.scheme?.hasPrefix("http") == true,
            Self.preloadsTopHit, kind == .main, privateSpace == nil, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            !SpaceLock.shared.isLocked(currentSpace)
        else { return }
        let store = dataStore(for: currentSpace)
        guard store.isPersistent else { return }
        Self.watchTopHitPressure()
        weak var made: BrowserTab?
        let tab = BrowserTab(holdingIn: store) { [weak self] in
            if let self, let made, heldTopHit?.tab === made { dropTopHit() }
        }
        made = tab
        tab.webView.setFrameSize(pageSize)
        let expiry = Timer.scheduledTimer(withTimeInterval: Self.topHitPatience, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropTopHit() }
        }
        heldTopHit = (host, url, tab, expiry)
        // before the load: an extension can't answer a content script whose tab it was never told of
        ExtensionManager.shared.tabDidOpen(tab)
        tab.load(url)
    }

    func dropTopHit() {
        guard let held = heldTopHit else { return }
        heldTopHit = nil
        held.expiry.invalidate()
        held.tab.retire()
        ExtensionManager.shared.tabDidClose(held.tab)
    }

    /// shows the held page as a new tab when it is `url`'s, still on its site, not failed, and in the jar of an
    /// open space here; false otherwise
    func adoptTopHit(_ url: URL) -> Bool {
        guard let held = heldTopHit, Self.samePage(held.url, url), held.tab.loadError == nil,
            Self.sameSite(held.tab.url?.host(), held.url.host()),
            privateSpace == nil, !SpaceLock.shared.isLocked(currentSpace), held.tab.dataStore === dataStore(for: currentSpace)
        else {
            dropTopHit()
            return false
        }
        heldTopHit = nil
        held.expiry.invalidate()
        wire(held.tab)
        insert(held.tab, into: currentSpace, select: true, announce: false)
        held.tab.endHold()
        return true
    }

    /// a site's root, however it was spelled
    private static func samePage(_ a: URL, _ b: URL) -> Bool {
        a.scheme == b.scheme && a.host()?.lowercased() == b.host()?.lowercased() && a.port == b.port
            && [a, b].allSatisfy { ($0.path().isEmpty || $0.path() == "/") && $0.query() == nil }
    }

    /// the committed host shares the picked one's registrable domain; nothing committed yet passes
    private static func sameSite(_ committed: String?, _ picked: String?) -> Bool {
        guard let committed = committed?.lowercased() else { return true }
        guard let picked = picked?.lowercased() else { return false }
        return (PasswordStore.registrableDomain(committed) ?? committed) == (PasswordStore.registrableDomain(picked) ?? picked)
    }

    private static var topHitPressure: DispatchSourceMemoryPressure?

    private static func watchTopHitPressure() {
        guard topHitPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { for manager in BrowserWindows.shared.allManagers { manager.dropTopHit() } }
        }
        source.resume()
        topHitPressure = source
    }
}
