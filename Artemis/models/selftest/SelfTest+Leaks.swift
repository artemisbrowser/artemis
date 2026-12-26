// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    private final class Held {
        let label: String
        weak var object: AnyObject?
        init(_ label: String, _ object: AnyObject?) { (self.label, self.object) = (label, object) }
    }

    /// `refs` all released within 10 s of the close that should have taken them
    private static func expectGone(_ name: String, _ refs: [Held]) async {
        await settle(.seconds(10)) { refs.allSatisfy { $0.object == nil } }
        let held = refs.filter { $0.object != nil }.map(\.label)
        record(name, !refs.isEmpty && held.isEmpty, held.isEmpty ? "" : "still held: \(held.joined(separator: ", "))")
    }

    private static func pageRefs(_ tab: BrowserTab, _ label: String) -> [Held] {
        [Held("\(label) tab", tab), Held("\(label) web view", tab.webView)]
    }

    /// closing a window lets go of everything that was only its own
    static func testLeaks(manager: TabManager) async {
        guard
            let server = LiveLoopback(reply: { path, _ in
                let file = path.hasPrefix("/file")
                let body = Data((file ? "leak" : "<!doctype html><title>leak</title><p>leak").utf8)
                let type = file ? "application/octet-stream\r\nContent-Disposition: attachment; filename=leak.bin" : "text/html"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            })
        else { return record("leaks: a loopback server starts", false) }
        defer { server.close() }
        func page(_ site: String) -> URL { URL(string: "http://\(site).localhost:\(server.port)/")! }
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }

        var refs: [Held] = []
        var peeks: [[Held]] = []
        for round in 0..<3 {
            manager.peek(page("leak-peek\(round)"))
            guard let peek = manager.peekTab else { break }
            await peek.settle()
            try? await Task.sleep(for: .milliseconds(300))
            peeks.append(pageRefs(peek, "peek \(round)"))
            manager.closePeek()
        }
        // AppKit's focus ring and SwiftUI each keep the last closed page's shell, never its process
        await expectGone("leaks: dismissed Peeks take their pages with them", peeks.count == 3 ? peeks.dropLast().flatMap { $0 } : [])

        var splits: [[Held]] = []
        for round in 0..<3 {
            let left = manager.newTab(url: page("leak-pane\(round)a"), select: true)
            let right = manager.newTab(url: page("leak-pane\(round)b"), select: false)
            await left.settle()
            await right.settle()
            guard manager.createSplit([left, right]) != nil else { break }
            try? await Task.sleep(for: .milliseconds(300))
            splits.append(pageRefs(left, "split \(round) left") + pageRefs(right, "split \(round) right"))
            manager.close(right)
            manager.close(left)
        }
        await expectGone("leaks: closed split panes take their pages with them", splits.count == 3 ? splits.dropLast().flatMap { $0 } : [])

        for round in 0..<3 {
            let window = ScoutWindow.open(page("leak-scout\(round)"))
            await settle { BrowserWindows.shared.manager(for: window) != nil }
            let scout = BrowserWindows.shared.manager(for: window)
            if let tab = scout?.selectedTab { await tab.settle() }
            try? await Task.sleep(for: .milliseconds(300))
            // a menu opened over the Scout builds its items while that window has focus
            NSApp.mainMenu.map(AppDelegate.refresh)
            refs += [Held("scout manager \(round)", scout), Held("scout window \(round)", window)]
                + (scout?.selectedTab.map { pageRefs($0, "scout \(round)") } ?? [])
            window.performClose(nil)
            await settle { !window.isVisible }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await expectGone("leaks: a closed Scout window takes its manager and page with it", refs)

        do {
            let other = await Scripting.openWindow(incognito: false)
            let window = other.flatMap { BrowserWindows.shared.window(of: $0) }
            try? await Task.sleep(for: .milliseconds(500))
            refs = window == nil ? [] : [Held("second window manager", other), Held("second window", window)]
            window?.performClose(nil)
        }
        await expectGone("leaks: a second browser window closed takes its manager with it", refs)

        // a covered window drops the handlers a visible one keeps
        NSApp.activate(ignoringOtherApps: true)
        BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(600))
        do {
            let home = manager.currentSpace
            var made: [Space] = []
            for round in 0..<3 {
                made.append(manager.createSpace(
                    name: "Leak \(round)", icon: "star", appearance: SpaceAppearance(), profileID: Profile.defaultID))
                await manager.newTab(url: page("leak-space\(round)"), select: true).settle()
                try? await Task.sleep(for: .milliseconds(700))
            }
            manager.selectSpace(home)
            try? await Task.sleep(for: .milliseconds(900))
            refs = made.enumerated().flatMap { round, space in
                [Held("space \(round)", space)] + space.tabs.flatMap { pageRefs($0, "space \(round)") }
            }
            for space in made { manager.deleteSpace(space) }
            manager.forgetClosed { _, _ in true }
            manager.clearAllUndo()
        }
        await expectGone("leaks: deleted spaces take their pages with them", refs)

        do {
            let incognito = await Scripting.openWindow(incognito: true)
            let window = incognito.flatMap { BrowserWindows.shared.window(of: $0) }
            var pages: [BrowserTab] = []
            if let incognito {
                pages.append(incognito.newTab(url: page("leak-private-a"), select: true))
                pages.append(incognito.newTab(url: page("leak-private-b"), select: false))
                for tab in pages { await tab.settle() }
                incognito.peek(page("leak-private-peek"))
                if let peek = incognito.peekTab { await peek.settle() }
                try? await Task.sleep(for: .milliseconds(300))
                if let peek = incognito.peekTab { pages.append(peek) }
            }
            let store = pages.first?.webView.configuration.websiteDataStore
            refs = window == nil
                ? []
                : [Held("incognito manager", incognito), Held("incognito window", window), Held("incognito store", store)]
                    + pages.enumerated().flatMap { pageRefs($1, "incognito \($0)") }
            window?.performClose(nil)
        }
        await expectGone("leaks: a closed incognito window takes its pages and store with it", refs)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leaks-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let incognito = await Scripting.openWindow(incognito: true)
            let window = incognito.flatMap { BrowserWindows.shared.window(of: $0) }
            let tab = incognito?.newTab(url: page("leak-private-download"), select: true)
            await tab?.settle()
            var finished = false
            if let tab {
                let download = await tab.webView.startDownload(using: URLRequest(url: page("leak-private-download").appendingPathComponent("file")))
                DownloadManager.shared.register(download, into: folder, isPrivate: tab.isPrivate)
                await settle(.seconds(10)) { DownloadManager.shared.items.first?.state == .finished }
                finished = DownloadManager.shared.items.first?.state == .finished
            }
            refs = window == nil || !finished
                ? [] : [Held("download's incognito store", tab?.webView.configuration.websiteDataStore)]
            window?.performClose(nil)
        }
        await expectGone("leaks: a finished incognito download lets its store go with the window", refs)
        if let item = DownloadManager.shared.items.first(where: { $0.isPrivate }) { DownloadManager.shared.remove(item) }
    }
}
#endif
