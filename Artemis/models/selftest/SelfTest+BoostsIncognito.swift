// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a Boost made in incognito and switched, from the site panel, the command bar or Settings, never has its site's
    /// name in boosts.json, sync or a backup; the editor's Save or a normal window's panel keeps it, with its approval
    static func testBoostsIncognito(manager: TabManager) async {
        let hadBoosts = Addons.shared.installed.contains(.boosts)
        defer { if !hadBoosts { Addons.shared.uninstall(.boosts) } }
        await Addons.shared.install(.boosts)
        let store = BoostStore.shared, file = AppStorageLocation.file("boosts.json"), trustFile = AppStorageLocation.file("boost-trust.json")
        guard BoostInjection.isAvailable, let incognito = await Scripting.openWindow(incognito: true),
            let window = BrowserWindows.shared.window(of: incognito)
        else { return record("boosts incognito: Boosts are installed and an incognito window opens", false, "installed \(BoostInjection.isAvailable)") }
        func make(_ name: String) -> Boost {
            let boost = Boost(host: "\(name).incognito.selftest.example", css: "p { color: red }", isEnabled: true)
            store.put(boost, unsaved: true)
            BoostInjection.trust(boost)
            return boost
        }
        func leaks(_ boost: Boost) -> [String] {
            var found: [String] = []
            for url in [file, file.appendingPathExtension("bak")] where (try? String(contentsOf: url, encoding: .utf8))?.contains(boost.host) == true {
                found.append(url.lastPathComponent)
            }
            let backup = (try? JSONEncoder().encode(BackupArchive.make(from: manager))).map { String(decoding: $0, as: UTF8.self) }
            if backup?.contains(boost.host) != false { found.append("backup") }
            return found
        }
        func approvedOnDisk(_ boost: Boost) -> Bool {
            AppStorageLocation.loadDurable([UUID: String].self, from: trustFile)?[boost.id] != nil
        }
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 40 else { return [] }
            return [e] + (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }

        let tab = incognito.newTab(url: nil, select: true)
        func visit(_ boost: Boost) async {
            tab.webView.loadHTMLString("<title>page</title><p>page", baseURL: URL(string: "https://\(boost.host)/"))
            await settle { tab.url?.host() == boost.host && !tab.webView.isLoading }
        }
        func isOff(_ boost: Boost) -> Bool { store.boosts.first { $0.id == boost.id }?.isEnabled == false }

        let panelled = make("panel")
        await visit(panelled)
        let hosting = NSHostingView(rootView: SiteSettingsPanel(tab: tab).environment(ExtensionManager.shared).environment(incognito))
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        panel.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        panel.orderFront(nil)
        func boostSwitch() -> NSObject? {
            elements(hosting).first {
                ax($0, "accessibilityLabel") as? String == "Boost" && ax($0, "accessibilityRole") as? String == NSAccessibility.Role.checkBox.rawValue
            }
        }
        await settle { boostSwitch() != nil }
        let found = boostSwitch()
        _ = found?.perform(Selector(("accessibilityPerformPress")))
        await settle { isOff(panelled) }
        panel.orderOut(nil)
        panel.contentView = nil
        record(
            "boosts incognito: the site panel's switch leaves the Boost out of boosts.json, sync and a backup",
            isOff(panelled) && leaks(panelled).isEmpty && !approvedOnDisk(panelled), "switch \(found != nil) off \(isOff(panelled)) \(leaks(panelled))")

        let barred = make("bar")
        await visit(barred)
        let toggle = CommandBarEngine(manager: incognito).items(input: "", scope: .actions, textHits: [], suggestions: [])
            .lazy.compactMap { item -> CommandAction? in
                if case .action(let action) = item.kind, action.id == "boost-toggle" { return action }
                return nil
            }.first
        toggle?.run()
        record(
            "boosts incognito: the command bar's switch leaves the Boost out of boosts.json, sync and a backup",
            isOff(barred) && leaks(barred).isEmpty && !approvedOnDisk(barred), "action \(toggle != nil) off \(isOff(barred)) \(leaks(barred))")

        let switched = make("settings"), saved = make("saved"), restyled = make("restyled")
        store.setEnabled(switched, false)
        record(
            "boosts incognito: Settings' switch leaves the Boost out of boosts.json, sync and a backup",
            isOff(switched) && leaks(switched).isEmpty && !approvedOnDisk(switched), "\(leaks(switched))")
        store.save(saved)
        store.edit(restyled, unsaved: false) { $0.style = BoostStyle(brightness: 0.8) }

        window.close()
        await settle { incognito.privateSpace == nil }
        record(
            "boosts incognito: once the window closes, a Boost only switched is gone, and still in no file, sync or backup",
            [panelled, barred, switched].allSatisfy { gone in !store.boosts.contains { $0.id == gone.id } && leaks(gone).isEmpty && !approvedOnDisk(gone) },
            "\(leaks(panelled)) \(leaks(barred)) \(leaks(switched))")
        let onDisk = AppStorageLocation.loadRows([Boost].self, from: file) ?? []
        for (boost, what) in [(saved, "saved in Settings' editor"), (restyled, "changed in a normal window's Boost panel")] {
            let kept = store.boosts.first { $0.id == boost.id }
            record(
                "boosts incognito: one \(what) is kept once the window closes, on disk with its approval",
                kept.map(BoostInjection.isTrusted) == true && onDisk.contains { $0.id == boost.id } && approvedOnDisk(boost),
                "held \(kept != nil) approved \(approvedOnDisk(boost))")
            store.remove(boost)
        }
    }
}
#endif
