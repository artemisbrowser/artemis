// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// whole-page translation through the framework itself, on a pair already installed so
    /// nothing can offer a download
    static func testTranslatePage(manager: TabManager) async {
        let rules = manager.currentProfile.translationRules
        let german = Locale.Language(identifier: "de")
        guard await LanguageAvailability().status(from: german, to: rules.target) == .installed else {
            return note(
                "translate page: German to \(PageTranslation.name(of: rules.target)) isn't installed on this Mac, so the live checks were skipped")
        }
        let savedLanguages = rules.languages
        let savedSites = rules.sites
        for code in savedLanguages { rules.setAlways(code, false) }
        for site in savedSites { rules.setNever(site, false) }
        let previous = manager.selectedTabID
        // selected only once it has a page: a blank selected tab opens the ⌘T bar
        let tab = manager.newTab(select: false)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
            for code in rules.languages { rules.setAlways(code, false) }
            for site in rules.sites { rules.setNever(site, false) }
            for code in savedLanguages { rules.setAlways(code, true) }
            for site in savedSites { rules.setNever(site, true) }
        }

        let site = URL(string: "https://translate.selftest.example/")!
        func open(_ html: String, in tab: BrowserTab = tab, at url: URL = site) async {
            tab.webView.loadHTMLString(html, baseURL: url)
            try? await Task.sleep(for: .milliseconds(100))
            await settle(.seconds(6)) { !tab.webView.isLoading }
        }
        func text(_ script: String, in tab: BrowserTab = tab) async -> String {
            (try? await tab.webView.evaluateJavaScript(script)) as? String ?? "nil"
        }
        func translated(_ tab: BrowserTab = tab) async -> Bool {
            await settle(.seconds(20)) { if case .translated = tab.pageTranslation { true } else { false } }
            if case .translated = tab.pageTranslation { return true }
            return false
        }
        /// a page that translates itself would have started by now
        func staysIdle(_ tab: BrowserTab = tab) async -> Bool {
            try? await Task.sleep(for: .milliseconds(1500))
            return tab.pageTranslation == .idle
        }
        func inFrame(_ id: String) async -> String {
            for case let frame? in await PageTranslation.frames(in: tab.webView) where !frame.isMainFrame {
                let found = try? await tab.webView.callAsyncJavaScript(
                    "return document.getElementById(id)?.textContent ?? null", arguments: ["id": id],
                    in: frame, contentWorld: .page)
                if let found = found as? String { return found }
            }
            return "nil"
        }

        let page = """
            <html lang=de><head><title>Willkommen auf unserer Seite</title></head><body>
            <h1 id=h>Das Wetter ist heute sehr schön.</h1>
            <p id=p>Wir gehen morgen zusammen in den Park.</p>
            <input id=i placeholder="Suchen Sie hier nach Büchern">
            <img id=g alt="Ein großer roter Apfel" src="data:,">
            <button id=b title="Klicken Sie hier, um fortzufahren">Weiter</button>
            <input id=s type=submit value="Absenden">
            <p id=n translate=no>Das bleibt so, wie es ist.</p>
            <iframe srcdoc="<p id=q>Der Hund schläft unter dem Tisch.</p>"></iframe>
            <iframe src="data:text/html;charset=utf-8,<p id=r>Die Katze trinkt gerne Milch.</p>"></iframe>
            </body></html>
            """
        await open(page)
        manager.selectedTabID = tab.id
        record("translate page: without a rule, a page in another language is left alone", await staysIdle())

        await tab.toggleTranslation()
        let done = await translated()
        record("translate page: the page translates on device", done, "\(tab.pageTranslation)")
        let to = tab.pageTranslation.languages?.to ?? rules.target
        let listed = await PageTranslation.targetLanguages().first { PageTranslation.sameTarget($0, to) }
        record(
            "translate page: the panel names the target as the picker lists it",
            listed.map(PageTranslation.name(of:)) == PageTranslation.name(of: to),
            "status \(PageTranslation.name(of: to)), picker \(listed.map(PageTranslation.name(of:)) ?? "unlisted")")
        let h = await text("document.getElementById('h').textContent").lowercased()
        record("translate page: text is translated", h.contains("weather"), h)
        let attributes = await text("""
            ['i:placeholder','g:alt','b:title','s:value'].map(k => { const [id, a] = k.split(':');
              return document.getElementById(id).getAttribute(a) }).join('|')
            """)
        let parts = attributes.lowercased().split(separator: "|").map(String.init)
        record(
            "translate page: placeholder, alt, title and button values are translated",
            parts.count == 4 && parts[0].contains("book") && parts[1].contains("apple")
                && parts[2].contains("click") && parts[3] != "absenden", attributes)
        await settle { tab.title.lowercased().contains("welcome") }
        record("translate page: the document title and the tab's title follow", tab.title.lowercased().contains("welcome"), tab.title)
        let kept = await text("document.getElementById('n').textContent")
        record("translate page: translate=no is respected", kept == "Das bleibt so, wie es ist.", kept)
        let sameOrigin = await inFrame("q").lowercased()
        record("translate page: a same-origin frame is translated", sameOrigin.contains("dog"), sameOrigin)
        let crossOrigin = await inFrame("r").lowercased()
        record("translate page: a cross-origin frame is translated", crossOrigin.contains("cat"), crossOrigin)

        // what the site adds or changes afterwards
        _ = await text("""
            (() => {
              const p = document.createElement('p'); p.id = 'm'; p.textContent = 'Der Zug kommt um acht Uhr an.';
              document.body.append(p);
              document.getElementById('h').textContent = 'Ich habe einen kleinen Garten.';
              document.getElementById('i').placeholder = 'Geben Sie Ihren Namen ein';
              return 'ok';
            })()
            """)
        await settle(.seconds(10)) { await text("document.getElementById('m').textContent").lowercased().contains("train") }
        let late = await text("document.getElementById('m').textContent")
        record("translate page: text added after translating is translated too", late.lowercased().contains("train"), late)
        let rewritten = "document.getElementById('h').textContent + '|' + document.getElementById('i').placeholder"
        await settle(.seconds(10)) {
            let now = await text(rewritten)
            return !now.contains("Garten") && !now.contains("Namen")
        }
        let changed = await text(rewritten)
        record(
            "translate page: so is text and an attribute the site rewrites",
            changed.lowercased().contains("garden") && changed.lowercased().contains("name")
                && !changed.contains("Namen"), changed)

        tab.showOriginal()
        let original = """
            ['h','p','m','n'].map(id => document.getElementById(id).textContent)
              .concat([document.getElementById('i').placeholder, document.getElementById('g').alt,
                document.getElementById('b').title, document.getElementById('s').value, document.title]).join('|')
            """
        let expected = [
            "Ich habe einen kleinen Garten.", "Wir gehen morgen zusammen in den Park.", "Der Zug kommt um acht Uhr an.",
            "Das bleibt so, wie es ist.", "Geben Sie Ihren Namen ein", "Ein großer roter Apfel",
            "Klicken Sie hier, um fortzufahren", "Absenden", "Willkommen auf unserer Seite",
        ].joined(separator: "|")
        await settle { await text(original) == expected }
        let restored = await text(original)
        record("translate page: Show Original restores everything, late text included", restored == expected, restored)
        let frames = await inFrame("q") + "|" + inFrame("r")
        record(
            "translate page: and every frame",
            frames == "Der Hund schläft unter dem Tisch.|Die Katze trinkt gerne Milch.", frames)
        _ = await text("""
            (() => {
              const p = document.createElement('p'); p.id = 'z'; p.textContent = 'Das Brot ist frisch.';
              document.body.append(p); return 'ok';
            })()
            """)
        try? await Task.sleep(for: .milliseconds(1200))
        let after = await text("document.getElementById('z').textContent")
        record("translate page: nothing is translated once the original is back", after == "Das Brot ist frisch.", after)

        // a translator ended on failure, which stops it before Show Original asks for the restore
        weak var released: PageTranslator?
        do {
            let translator = PageTranslator(webView: tab.webView, from: german, to: to)
            released = translator
            translator.start()
            await settle(.seconds(20)) { await text("document.getElementById('z').textContent").lowercased().contains("bread") }
            translator.stop(restoring: false)
            translator.stop(restoring: true)
        }
        await settle { await text("document.getElementById('z').textContent") == "Das Brot ist frisch." }
        let afterFailure = await text("document.getElementById('z').textContent")
        record(
            "translate page: a translator already stopped still restores the page when asked",
            afterFailure == "Das Brot ist frisch.", afterFailure)
        await settle(.seconds(2)) { released == nil }
        record("translate page: a stopped translator is let go while its frames still wait for text", released == nil)

        weak var dropped: PageTranslator?
        do {
            let translator = PageTranslator(webView: tab.webView, from: german, to: to)
            dropped = translator
            translator.start()
        }
        await settle(.seconds(8)) { await text("document.getElementById('z').textContent").lowercased().contains("bread") }
        let untouched = await text("document.getElementById('z').textContent")
        record(
            "translate page: a translator let go before it starts never translates the page",
            dropped == nil && untouched == "Das Brot ist frisch.", untouched)
        if untouched != "Das Brot ist frisch." {
            _ = try? await tab.webView.callAsyncJavaScript(PageTranslation.restore, contentWorld: PageTranslation.world)
        }

        let closing = manager.newTab(select: false)
        await open(page, in: closing)
        await closing.toggleTranslation()
        let wasRunning = closing.pageTranslation.isActive
        manager.close(closing)
        record(
            "translate page: closing a translating tab ends its translation",
            wasRunning && closing.pageTranslation == .idle, "\(closing.pageTranslation)")

        // rules exist only once made, and only a page load in their language obeys them
        await tab.toggleTranslation()
        _ = await translated()
        tab.setAlwaysTranslates(german, true)
        record("translate page: Always translate German is saved for the profile", rules.alwaysTranslates(german))
        let other = """
            <html lang=de><body><p id=o>Meine Großmutter backt jeden Sonntag einen Kuchen.</p></body></html>
            """
        await open(other)
        let auto = await translated()
        let cake = await text("document.getElementById('o').textContent")
        record(
            "translate page: under the rule, the next German page translates itself",
            auto && cake.lowercased().contains("cake"), "\(tab.pageTranslation) \(cake)")
        await open("""
            <html lang=es><body><p>Mi abuela hace un pastel todos los domingos por la tarde.</p></body></html>
            """)
        record("translate page: a page in another language is not touched by it", await staysIdle())
        tab.setNeverTranslatesSite(true)
        await open(other)
        record("translate page: Never translate this site wins over the language rule", await staysIdle())
        tab.setNeverTranslatesSite(false)

        // incognito obeys the profile's rules and never adds to them
        let incognito = makeIncognito(from: manager)
        if let ghost = incognito.currentSpace.tabs.first {
            await open(other, in: ghost)
            let obeyed = await translated(ghost)
            record("translate page: an incognito page obeys the rules", obeyed, "\(ghost.pageTranslation)")
            ghost.setAlwaysTranslates(Locale.Language(identifier: "es"), true)
            ghost.setNeverTranslatesSite(true)
            await ghost.translatePage(to: Locale.Language(identifier: "fr"))
            record(
                "translate page: and saves none",
                rules.languages == ["de"] && rules.sites.isEmpty
                    && PageTranslation.sameTarget(rules.target, PageTranslation.systemTarget),
                "languages=\(rules.languages) sites=\(rules.sites) target=\(rules.target.minimalIdentifier)")
            ghost.showOriginal()
        } else {
            record("translate page: an incognito page obeys the rules", false, "no incognito tab")
        }
        incognito.windowWillClose()
        rules.setAlways("de", false)

        // a long page: 20,000 paragraphs over a few sentences, so the work is the page's, not the model's.
        // the page's stall is how long a script waits for its turn, which timer throttling can't hide.
        // the same wait is taken before translating, so a stall of the page's own shows as its own
        final class Stalls { var app = Duration.zero, page = Duration.zero, pageAt = Duration.zero, from = ContinuousClock.now }
        let stalls = Stalls()
        await open("""
            <html lang=de><body><script>
            const s = ['Der Himmel ist blau.', 'Die Kinder spielen im Garten.', 'Ich trinke gern Kaffee.',
              'Das Buch liegt auf dem Tisch.', 'Wir fahren morgen nach Berlin.', 'Es regnet seit drei Tagen.',
              'Mein Bruder arbeitet in einer Bank.', 'Die Blumen riechen sehr gut.'];
            for (let i = 0; i < 20000; i++) {
              const p = document.createElement('p'); p.textContent = s[i % s.length]; document.body.append(p);
            }
            </script></body></html>
            """)
        let appMeter = Task {
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                let now = ContinuousClock.now
                stalls.app = max(stalls.app, now - last - .milliseconds(5))
                last = now
            }
        }
        let pageMeter = Task {
            while !Task.isCancelled {
                let asked = ContinuousClock.now
                _ = try? await tab.webView.evaluateJavaScript("0")
                if ContinuousClock.now - asked > stalls.page {
                    stalls.page = ContinuousClock.now - asked
                    stalls.pageAt = asked - stalls.from
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try? await Task.sleep(for: .seconds(2))
        let quiet = stalls.page
        stalls.page = .zero
        stalls.app = .zero
        stalls.from = ContinuousClock.now
        await tab.toggleTranslation()
        await settle(.seconds(60)) { if case .translated = tab.pageTranslation { true } else { false } }
        let took = ContinuousClock.now - stalls.from
        appMeter.cancel()
        pageMeter.cancel()
        let last = await text("document.body.lastElementChild.textContent").lowercased()
        let visibility = await text("document.visibilityState")
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        let measured = String(
            format: "%.2fs, app main worst %.0fms, page worst %.0fms at +%.2fs (%.0fms before translating), last \"%@\", %@",
            ms(took) / 1000, ms(stalls.app), ms(stalls.page), ms(stalls.pageAt) / 1000, ms(quiet), last, visibility)
        // WebKit throttles a hidden page, so its stalls time the throttling
        if visibility == "visible" {
            record(
                "translate page: a 20,000-paragraph page translates to its end without stalling",
                last.contains("flowers") && ms(stalls.app) < 100 && ms(stalls.page) < 100, measured)
        } else {
            note("translate page: skipped the 20,000-paragraph stall budget — \(measured)")
        }
        tab.showOriginal()
    }

    /// Several windows over one model: they share the spaces and the tabs, and
    /// each keeps its own idea of which page it is showing.
    static func testWindows(manager: TabManager) async {
        let space = manager.currentSpace
        let first = manager.newTab(url: URL(string: "https://example.com/")!, select: true)
        let second = manager.newTab(url: URL(string: "https://example.org/")!, select: false)

        let other = TabManager(kind: .main, startingOn: space.id)
        // a manager only joins the registry when its window does
        var window: NSWindow? = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window?.isReleasedWhenClosed = false
        weak var closing = window
        if let window { BrowserWindows.shared.register(other, for: window) }

        record("windows: a second window shares the spaces", other.spaces.count == manager.spaces.count)
        record(
            "windows: and the tabs in them",
            other.currentSpace.tabs.contains { $0.id == first.id })

        manager.selectedTabID = first.id
        other.selectedTabID = second.id
        record(
            "windows: each window keeps its own page",
            manager.selectedTab?.id == first.id && other.selectedTab?.id == second.id,
            "browser=\(manager.selectedTab?.id.uuidString ?? "nil") "
                + "other=\(other.selectedTab?.id.uuidString ?? "nil")")
        record(
            "windows: the space remembers the last choice, for the next window",
            space.selectedTabID == second.id)

        let third = TabManager(kind: .main, startingOn: space.id)
        record("windows: a new window opens on that page", third.selectedTab?.id == second.id)

        let pick = manager.newTab(url: URL(string: "https://favourite.windows.selftest.example/")!, select: false)
        manager.toggleEssential(pick)
        let fourth = TabManager(kind: .main, startingOn: space.id)
        record(
            "windows: a favourite one window shows leaves another on the same space on its own tab, and a new window opens on it",
            manager.activeEssentialID == pick.id && other.activeEssentialID == nil && other.selectedTab?.id == second.id
                && fourth.activeEssentialID == pick.id)
        manager.removeEssential(pick)
        record(
            "windows: removing it takes the window back to its own page, and the space forgets it",
            manager.activeEssentialID == nil && space.selectedEssentialID == nil && manager.selectedTab?.id == first.id)

        func owned(_ name: String) -> URL { URL(string: "https://owner.selftest.example/\(name)")! }
        let owner = second.manager
        second.onOpenLink?(owned("front"), .foregroundTab)
        let opened = other.selectedTab
        record(
            "windows: a page answers to the window showing it, not the one that made it",
            owner === other && opened?.lastAttemptedURL == owned("front") && manager.selectedTab?.id == first.id)
        if let opened { manager.close(opened) }
        other.selectedTabID = second.id
        let stray = other.newTab(url: owned("stray"), select: false)

        manager.close(second)
        record(
            "windows: closing a tab moves every window off it",
            other.selectedTab?.id != second.id && manager.selectedTab?.id != second.id)

        // a page on screen in another window is never swept up as idle
        manager.selectedTabID = first.id
        other.selectedTabID = other.currentSpace.tabs.first?.id
        record(
            "windows: what another window shows counts as on screen",
            manager.onScreenTabIDs.contains(first.id))

        let panes: [BrowserTab] = (0..<4).map {
            manager.newTab(url: URL(string: "https://pane.windows.selftest.example/\($0)")!, select: false)
        }
        manager.createSplit(panes, anchor: panes[0])
        manager.selectedTabID = panes[1].id
        other.selectedTabID = first.id
        manager.close(panes[1])
        let paneShown = manager.selectedTab?.id
        record(
            "windows: closing a pane of a window's split keeps that window in the split, not on the tab another window picked",
            paneShown.map { [panes[0].id, panes[2].id, panes[3].id].contains($0) } == true && other.selectedTab?.id == first.id,
            manager.selectedTab?.displayTitle ?? "nil")
        manager.selectedTabID = panes[0].id
        other.selectedTabID = first.id
        other.close(panes[0])
        record(
            "windows: a pane closed from another window keeps the window showing it in its split",
            manager.selectedTab?.id == panes[2].id && other.selectedTab?.id == first.id,
            manager.selectedTab?.displayTitle ?? "nil")
        // panes 2 and 3 are left, a pair
        manager.selectedTabID = panes[3].id
        other.selectedTabID = first.id
        manager.close(panes[3])
        record(
            "windows: closing a pane of a two-pane split keeps that window on the other pane, not on the tab another window picked",
            manager.selectedTab?.id == panes[2].id && other.selectedTab?.id == first.id,
            manager.selectedTab?.displayTitle ?? "nil")
        for pane in panes where manager.currentSpace.tabs.contains(where: { $0 === pane }) { manager.close(pane) }
        manager.selectedTabID = first.id

        // deleting a space reindexes every window's pager, and moves any window still on it
        let persisted = manager.core.persistedSpaceID
        let doomed = Space(name: "Doomed", icon: "circle.fill")
        let kept = Space(name: "Kept", icon: "circle.fill")
        let doomedTab = BrowserTab(restoring: owned("doomed"), pinned: false)
        doomed.tabs = [doomedTab]
        doomed.normalizeTree()
        manager.spaces += [doomed, kept]
        other.selectSpace(kept, animatePosition: false)
        other.spacePagePosition = Double(manager.spaces.count - 1)
        var decided: PermissionDecision?
        manager.requestPermission([.camera], origin: "https://doomed.owner.selftest.example", tab: doomedTab) {
            decided = $0
        }
        func onItsSlot(_ m: TabManager) -> Bool {
            manager.spaces.firstIndex { $0.id == m.selectedSpaceID }.map { Double($0) == m.spacePagePosition } ?? false
        }
        manager.deleteSpace(doomed)
        record(
            "windows: deleting a space keeps another window's pager on its own space",
            other.selectedSpaceID == kept.id && onItsSlot(other), "position \(other.spacePagePosition)")
        record(
            "windows: and answers what its tabs were asking",
            decided == .deny && !manager.permissionQueue.contains { $0.tabID == doomedTab.id })

        // ⌘⇧K spares the page each window shows, not only the space's last choice
        let mine = BrowserTab(restoring: owned("mine"), pinned: false)
        let theirs = BrowserTab(restoring: owned("theirs"), pinned: false)
        kept.tabs = [mine, theirs, BrowserTab(restoring: owned("idle"), pinned: false)]
        kept.normalizeTree()
        manager.selectSpace(kept, animatePosition: false)
        manager.selectedTabID = mine.id
        other.selectedTabID = theirs.id
        manager.clearTodayTabs()
        record(
            "windows: ⌘⇧K keeps the page each window shows",
            kept.tabs.map(\.id) == [mine.id, theirs.id], "\(kept.tabs.count) left")
        if manager.closedTabs.first?.url == owned("idle") { manager.removeFirstForTesting() }
        manager.selectSpace(space, animatePosition: false)
        manager.core.persistedSpaceID = kept.id
        manager.deleteSpace(kept)
        record(
            "windows: a window on a deleted space moves to one that exists, and so does the next launch",
            onItsSlot(other) && other.selectedSpaceID != kept.id
                && manager.core.persistedSpaceID == other.selectedSpaceID)
        other.selectSpace(space, animatePosition: false)
        manager.core.persistedSpaceID = persisted

        window?.close()
        window = nil
        try? await Task.sleep(for: .milliseconds(200))
        record(
            "windows: a closed window leaves the registry and is let go",
            closing == nil && !BrowserWindows.shared.allManagers.contains { $0 === other })
        stray.onOpenLink?(owned("behind"), .backgroundTab)
        let behind = manager.currentSpace.tabs.first { $0.lastAttemptedURL == owned("behind") }
        record(
            "windows: a closed window's tabs answer to the one still open",
            stray.manager === manager && behind != nil)
        for tab in [stray, behind].compactMap({ $0 }) { manager.close(tab) }
        manager.close(first)
    }

    /// A Scout window drives its own manager over a space private to it, so
    /// every browser command lands on the page in front of you instead of on the
    /// browser window's tab.
    static func testScoutWindow(manager: TabManager) async {
        let scout = TabManager(kind: .scout)
        let tab = scout.openScoutSpace(on: URL(string: "https://example.com")!)
        record("scout: the window has its own space", scout.privateSpace != nil)
        record("scout: holding the page it was opened on", scout.selectedTab === tab)
        record(
            "scout: its space is private to it",
            !manager.spaces.contains { $0.id == scout.privateSpace?.id })
        record(
            "scout: the page is reachable from the browser's tab list",
            manager.allTabs.contains { $0 === tab },
            "a shared script-message handler has to be able to map it back")
        record(
            "scout: its web view maps back to it",
            manager.tab(hosting: tab.webView) === tab)
        record(
            "scout: it is never persisted",
            !manager.sessionSnapshot().spaces.contains { space in
                space.tabs.contains { $0.id == tab.id }
            })
        record(
            "scout: the browser window keeps its own selection",
            manager.selectedTab !== tab)

        // closing the window takes the space and the page with it
        scout.windowWillClose()
        record("scout: closing the window discards its space", scout.privateSpace == nil)

        let window = ScoutWindow.open(URL(string: "https://example.com")!)
        try? await Task.sleep(for: .milliseconds(800))
        record(
            "scout: the lights live in its toolbar",
            lightsMounted(window))
        // with the display asleep or the screen locked, macOS steps no window animation
        func screenOff() -> Bool {
            CGDisplayIsAsleep(CGMainDisplayID()) != 0
                || (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        }
        if window.alphaValue == 1 || !screenOff() {
            record("scout: it has faded all the way in", window.alphaValue == 1, "alpha \(window.alphaValue)")
        } else {
            note("scout: skipped the fade-in — the display is asleep or locked, so macOS doesn't animate the window")
        }
        let scoutManager = BrowserWindows.shared.manager(for: window)
        let focus = "registered=\(scoutManager != nil) key=\(window.isKeyWindow) active=\(NSApp.isActive)"
        // AppKit can refuse the activation while someone uses another app, so the
        // Scout taking focus is posted rather than waited on
        becomeKey(window)
        record(
            "scout: extensions act on its page",
            scoutManager != nil && ExtensionManager.shared.currentTab === scoutManager?.selectedTab, focus)
        record(
            "scout: and see it as the window they're in",
            (ExtensionManager.shared.browserWindow as? ExtensionWindow)?.scope === scoutManager, focus)
        window.performClose(nil)
        record("scout: a close plays the exit before the window goes", window.isVisible)
        try? await Task.sleep(for: .milliseconds(Int(Motion.exitDuration * 1000) + 400))
        if !window.isVisible || !screenOff() {
            record("scout: and then it goes", !window.isVisible)
        } else {
            note("scout: skipped the exit — the display is asleep or locked, so macOS doesn't animate the window")
            window.close()
        }
        BrowserWindows.shared.window(of: manager).map(becomeKey)
    }
}
#endif
